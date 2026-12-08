import Foundation

/// profiles.json as the Mac app writes it.
public struct StoredProfiles: Codable, Sendable { public var profiles: [Profile]; public var defaultID: UUID? }

/// The fields of one repos.json entry that the engine side reads. The app keeps more; the file keeps them too.
public struct StoredRepo: Decodable, Sendable { public var path: String; public var profile: UUID?; public var scope: Scope?; public var method: String? }

/// The backup settings the app saves in its defaults suite.
public struct StoredSettings: Codable, Sendable {
    public var backupFolder: String?
    public var backupsEnabled: Bool
    public var backupMode: String
    public var keepBackups: Int
}

/// What the status line and log of a clean or combine show, as it runs. Empty by default.
public struct CleanEvents: Sendable {
    public var say: Log = { _ in }
    public var status: Log = { _ in }
    /// Bytes of the backup written so far, and the folder size as an estimate of the total. Nil: no progress is measured.
    public var bytes: (@Sendable (Int64, Int64?) -> Void)?
    public init(say: @escaping Log = { _ in }, status: @escaping Log = { _ in }, bytes: (@Sendable (Int64, Int64?) -> Void)? = nil) {
        self.say = say; self.status = status; self.bytes = bytes
    }
}

public struct CleanOutcome: Sendable { public var path: String; public var inspection: Inspection; public var pushed: Bool }

/// The saved profiles, list, and settings, and the flows built on them, shared by the `repozest` commands and `repozest serve`.
/// Reads the same profiles.json, repos.json, and defaults suite as the app. UserDefaults is thread-safe, hence unchecked.
public struct Workspace: @unchecked Sendable {
    public let dataFolder: URL
    let defaults: UserDefaults
    public let filterRepo: String
    let warn: Log
    public private(set) var profiles: StoredProfiles?
    public private(set) var repos: [StoredRepo] = []
    public var progressInterval = Duration.seconds(1)
    /// Test seam: runs after the backup and before the undo point, where a cancel can be made to land deterministically.
    var afterBackupForTests: (@Sendable () async -> Void)?

    static let notYours = "The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone."

    public init(dataFolder: URL, defaults: UserDefaults, filterRepo: String, warn: @escaping Log) {
        self.dataFolder = dataFolder; self.defaults = defaults; self.filterRepo = filterRepo; self.warn = warn
        reload()
    }

    /// The text the CLI prints for a failure.
    public static func message(_ error: Error) -> String { (error as? Failure)?.message ?? error.localizedDescription }

    var profilesURL: URL { dataFolder.appendingPathComponent("profiles.json") }
    var reposURL: URL { dataFolder.appendingPathComponent("repos.json") }

    public mutating func reload() {
        profiles = nil; repos = []
        if let data = try? Data(contentsOf: profilesURL) {
            do { profiles = try JSONDecoder().decode(StoredProfiles.self, from: data) } catch {
                warn("Warning: \(profilesURL.path) is unreadable, so the global Git identity is used instead of your profiles.\n")
            }
        }
        guard let data = try? Data(contentsOf: reposURL) else { return }
        guard let entries = try? JSONDecoder().decode([Lossy<StoredRepo>].self, from: data) else {
            warn("Warning: \(reposURL.path) is unreadable, so the app's list, profile choices, and scopes are not used.\n")
            return
        }
        repos = entries.compactMap(\.value)
        if repos.count < entries.count {
            let n = entries.count - repos.count
            warn("Warning: \(plural(n, "entry", "entries")) in \(reposURL.path) couldn't be read and \(n == 1 ? "is" : "are") skipped.\n")
        }
    }

    public var settings: StoredSettings {
        StoredSettings(backupFolder: defaults.string(forKey: "backupFolder").flatMap { $0.isEmpty ? nil : $0 },
                       backupsEnabled: defaults.object(forKey: "backupsEnabled") as? Bool ?? true,
                       backupMode: (BackupMode(rawValue: defaults.string(forKey: "backupMode") ?? "") ?? .archive).rawValue,
                       keepBackups: defaults.integer(forKey: "keepBackups"))
    }

    func profile(for path: String) async -> Profile {
        let override = repos.first { $0.path == path }?.profile
        if let s = profiles, let p = Profile.resolve(path, in: s.profiles, defaultID: s.defaultID, override: override) { return p }
        return Profile(label: "Personal", identity: await Engine.identity())
    }

    /// `backups: false` is the CLI's --no-backup; true still honors the saved on/off setting.
    public func engine(for path: String, backups: Bool = true, log: @escaping Log) async -> (Engine, Profile) {
        let p = await profile(for: path), s = settings
        var e = Engine(backupBase: backups && s.backupsEnabled ? s.backupFolder : nil, filterRepo: filterRepo,
                       rules: p.rules(extraAI: (defaults.stringArray(forKey: "extraAIPatterns") ?? []) + ((defaults.object(forKey: "useRemoteAI") as? Bool ?? true) ? defaults.stringArray(forKey: "remoteAI") ?? [] : [])),
                       backupMode: BackupMode(rawValue: s.backupMode) ?? .archive, log: log)
        e.keepBackups = s.keepBackups
        e.scope = repos.first { $0.path == path }?.scope ?? Scope()
        return (e, p)
    }

    public func root(_ path: String, log: @escaping Log) async throws -> String {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let r = await engine(for: full, log: log).0.root(of: full) else { throw Failure("\(path) is not a Git repository") }
        return r
    }

    // MARK: repos.json

    /// Adds entries the way the app reads them (it needs dirtyAction), leaving every other entry byte for byte as the app wrote it.
    public mutating func add(_ roots: [String]) throws {
        var entries = try rawEntries()
        for r in roots where !entries.contains(where: { ($0 as? [String: Any])?["path"] as? String == r }) {
            entries.append(["path": r, "dirtyAction": "skip"])
        }
        try save(entries)
    }

    public mutating func remove(_ paths: [String]) throws {
        let gone = Set(paths + paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        try save(try rawEntries().filter { !gone.contains(($0 as? [String: Any])?["path"] as? String ?? "") })
    }

    /// An unreadable file is an error, never an empty list: saving over it would lose what the app can still recover.
    private func rawEntries() throws -> [Any] {
        guard let data = try? Data(contentsOf: reposURL) else { return [] }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw Failure("\(reposURL.path) is unreadable, so the list was not changed.")
        }
        return list
    }

    private mutating func save(_ entries: [Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: entries)
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        try Tool.exclusive { try data.write(to: reposURL, options: .atomic) }
        reload()
    }

    // MARK: Flows

    /// A backup when backups are on, and always a local undo point, before history changes.
    func safetyCopy(_ r: String, _ e: Engine, _ events: CleanEvents) async throws {
        if e.backupBase != nil {
            events.status("Backing up")
            let poll = events.bytes.map { report in
                Task {
                    let total = await Engine.backupSize(r)
                    report(0, total > 0 ? total : nil)
                    while !Task.isCancelled {
                        try? await Task.sleep(for: progressInterval)
                        if let done = await e.backupProgress(r) { report(done, total > 0 ? total : nil) }
                    }
                }
            }
            defer { poll?.cancel() }
            try await e.backup(r)
        } else {
            events.say("No backup folder: relying on the 7-day undo point.")
        }
        await afterBackupForTests?()
        try Task.checkCancellation()   // a stop during the backup must not go on to change history
        events.status("Saving an undo point")
        try await e.saveUndo(r)
    }

    /// Back up, save an undo point, clean, verify, and with `push` force-push: what `repozest clean` does.
    /// `confirmPush` is asked for the repository's name before the force-push; nil goes ahead.
    public func clean(_ path: String, push: Bool, backups: Bool, confirmPush: (@Sendable (String) async -> Bool)? = nil,
                      log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> CleanOutcome {
        let r = try await root(path, log: log)
        let (e, p) = await engine(for: r, backups: backups, log: log)
        guard p.identity.isSet else { throw Failure("The \(p.label) profile has no name and email. Set them in the RepoZest app.") }
        events.say("Profile \(p.label): commits become \(p.identity.line)")
        events.status("Checking the remote")
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        do { try await e.checkRemoteNotAhead(r) } catch let gap as RemoteAhead where gap.gap == .behind {
            events.say("Catching up with the remote first."); try await e.takeRemote(r); try await e.checkRemoteNotAhead(r)
        }
        // The app's How to Clean choice: a .mailmap and a normal push, never a rewrite or force-push.
        if repos.first(where: { $0.path == r })?.method == "mailmap" {
            events.status("Writing .mailmap")
            let n = try await e.writeMailmap(r)
            events.say(n == 0 ? ".mailmap already credits every address." : "Added \(plural(n, "line", "lines")) to .mailmap and committed it.")
            if p.setRepoEmail { try await e.setLocalIdentity(r) }
            let i = try await e.inspect(r)
            guard push, !i.origin.isEmpty else { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false) }
            try Task.checkCancellation()
            events.status("Pushing")
            let result = try await e.push(r, force: false)
            guard result == .ok else { throw Failure("Push failed: \(result)") }
            events.say("Pushed.")
            return CleanOutcome(path: r, inspection: i, pushed: true)
        }
        try await safetyCopy(r, e, events)
        events.status("Cleaning history")
        try await e.rewrite(r)
        if p.signCommits, await e.canSign(r) { events.status("Signing commits"); try await e.resign(r) }
        events.status("Checking the result")
        let i = try await e.inspect(r)
        guard i.isClean else { throw Failure("Verification failed, so nothing was pushed. Run repozest undo \(r) to put it back.") }
        if p.setRepoEmail { try await e.setLocalIdentity(r) }
        events.say("Verified clean. \(plural(i.analysis.kept, "other person keeps", "other people keep")) their credit.")
        guard push, !i.origin.isEmpty else { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false) }
        let big = try await e.largeFiles(r)
        if !big.isEmpty { throw Failure("Not pushed: \(big.map(\.path).joined(separator: ", ")) exceed GitHub's 100 MB limit.") }
        if let confirmPush, !(await confirmPush((r as NSString).lastPathComponent)) { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false) }
        try Task.checkCancellation()
        events.status("Pushing")
        let result = try await e.push(r)
        guard result == .ok else { throw Failure("Push failed: \(result)") }
        events.say("Pushed.")
        return CleanOutcome(path: r, inspection: i, pushed: true)
    }

    /// `confirm` is asked with the undo point's date; nil goes ahead. Returns false when declined.
    @discardableResult
    public func undo(_ path: String, confirm: (@Sendable (Date) async -> Bool)? = nil, log: @escaping Log) async throws -> Bool {
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, log: log)
        guard let point = await e.undoPoint(r) else { throw Failure("No undo point from the last \(Engine.undoDays) days.") }
        if let confirm, !(await confirm(point.date)) { return false }
        try await e.undo(r)
        return true
    }

    /// The branches combined, behind the same safety copy a clean takes.
    public func combine(_ path: String, backups: Bool, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> [String] {
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, backups: backups, log: log)
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        try await safetyCopy(r, e, events)
        events.status("Combining with the remote")
        return try await e.combineWithRemote(r)
    }
}
