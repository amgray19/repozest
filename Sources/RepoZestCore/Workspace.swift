import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession off Apple platforms
#endif

/// profiles.json as the Mac app writes it.
public struct StoredProfiles: Codable, Sendable { public var profiles: [Profile]; public var defaultID: UUID? }

/// The fields of one repos.json entry that the engine side reads. The app keeps more; the file keeps them too.
public struct StoredRepo: Decodable, Sendable { public var path: String; public var profile: UUID?; public var scope: Scope?; public var method: String?; public var dirtyAction: String?; public var autoClean: Bool?; public var include: Bool?; public var hook: Bool? }

/// The backup settings the app saves in its defaults suite.
public struct StoredSettings: Codable, Sendable {
    public var backupFolder: String?
    public var backupsEnabled: Bool
    public var backupMode: String
    public var keepBackups: Int
    /// "Also Treat as AI": text that marks an author or co-author as an AI tool.
    public var extraAI: [String] = []
    public var scanHidden = false
    /// "Use RepoZest's list of new AI tools", and the identities last read from it.
    public var useRemoteAI = true
    public var remoteAI: [String] = []
    /// "Clean unpushed commits on a schedule" for every repository that doesn't say otherwise.
    public var autoCleanAll = false
    /// "Keep it clean as you commit" for every repository that doesn't say otherwise.
    public var hookAll = false
}

/// What the status line and log of a clean or combine show, as it runs. Empty by default.
public struct CleanEvents: Sendable {
    public var say: Log = { _ in }
    public var status: Log = { _ in }
    /// Bytes of the backup written so far, and the folder size as an estimate of the total. Nil: no progress is measured.
    public var bytes: (@Sendable (Int64, Int64?) -> Void)?
    /// Called once the undo point is saved, just before history changes; a stop is honored only until then. Throwing refuses to go on.
    public var pointOfNoReturn: @Sendable () throws -> Void = {}
    public init(say: @escaping Log = { _ in }, status: @escaping Log = { _ in }, bytes: (@Sendable (Int64, Int64?) -> Void)? = nil,
                pointOfNoReturn: @escaping @Sendable () throws -> Void = {}) {
        self.say = say; self.status = status; self.bytes = bytes; self.pointOfNoReturn = pointOfNoReturn
    }
}

/// A push that didn't go through, with the kind a client acts on.
public struct PushFailure: Error, LocalizedError, Sendable {
    public let code: String, message: String
    public var errorDescription: String? { message }
    public init(_ result: PushResult, _ message: String? = nil) {
        let text: String
        switch result {
        case .tooLarge: code = "tooLarge"; text = "A file is too large for GitHub. GitHub rejects files over 100 MB."
        case .protected: code = "protected"; text = "Branch protection blocked the push."
        case .auth: code = "auth"; text = "Git couldn't sign in to GitHub."
        case .failed(let m): code = "pushFailed"; text = m
        case .ok: code = "pushFailed"; text = "Push failed."
        }
        self.message = message ?? text
    }
}

public struct CleanOutcome: Sendable { public var path: String; public var inspection: Inspection; public var pushed: Bool; public var cleaned = true }

/// The saved profiles, list, and settings, and the flows built on them, shared by the `repozest` commands and `repozest serve`.
/// Reads the same profiles.json, repos.json, and defaults suite as the app. UserDefaults is thread-safe, hence unchecked.
public struct Workspace: @unchecked Sendable {
    public let dataFolder: URL
    let defaults: UserDefaults
    public let filterRepo: String
    let warn: Log
    public private(set) var profiles: StoredProfiles?
    public private(set) var repos: [StoredRepo] = []
    /// Set while profiles.json exists but can't be read.
    public private(set) var profilesProblem: String?
    /// Set while repos.json exists but can't be read.
    public private(set) var reposProblem: String?
    public var progressInterval = Duration.seconds(1)
    /// Test seam: runs after the backup and before the undo point, where a cancel can be made to land deterministically.
    var afterBackupForTests: (@Sendable () async -> Void)?
    /// Test seam: runs just after the point of no return, where a late cancel can be made to land deterministically.
    var afterPointForTests: (@Sendable () async -> Void)?
    private var warned = Set<String>()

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
        profiles = nil; repos = []; profilesProblem = nil; reposProblem = nil
        if let data = try? Data(contentsOf: profilesURL) {
            do { profiles = try JSONDecoder().decode(StoredProfiles.self, from: data) } catch {
                profilesProblem = "\(profilesURL.path) is unreadable, so nothing was cleaned: your commits would be credited to the global Git identity. Fix the file, or move it away and set up your profiles again."
                warnOnce("Warning: \(profilesURL.path) is unreadable, so the global Git identity is used instead of your profiles.\n")
            }
        }
        guard let data = try? Data(contentsOf: reposURL) else { return }
        guard let entries = try? JSONDecoder().decode([Lossy<StoredRepo>].self, from: data) else {
            reposProblem = "\(reposURL.path) is unreadable, so your list of repositories can't be shown. Fix the file, or move it away and add your repositories again."
            warnOnce("Warning: \(reposURL.path) is unreadable, so the app's list, profile choices, and scopes are not used.\n")
            return
        }
        repos = entries.compactMap(\.value)
        if repos.count < entries.count {
            let n = entries.count - repos.count
            warnOnce("Warning: \(plural(n, "entry", "entries")) in \(reposURL.path) couldn't be read and \(n == 1 ? "is" : "are") skipped.\n")
        }
    }

    /// A long-running `serve` reloads on every request; each warning is said once.
    private mutating func warnOnce(_ text: String) { if warned.insert(text).inserted { warn(text) } }

    public var settings: StoredSettings {
        StoredSettings(backupFolder: defaults.string(forKey: "backupFolder").flatMap { $0.isEmpty ? nil : $0 },
                       backupsEnabled: defaults.object(forKey: "backupsEnabled") as? Bool ?? true,
                       backupMode: (BackupMode(rawValue: defaults.string(forKey: "backupMode") ?? "") ?? .archive).rawValue,
                       keepBackups: defaults.integer(forKey: "keepBackups"),
                       extraAI: defaults.stringArray(forKey: "extraAIPatterns") ?? [], scanHidden: defaults.bool(forKey: "scanHidden"),
                       useRemoteAI: defaults.object(forKey: "useRemoteAI") as? Bool ?? true, remoteAI: defaults.stringArray(forKey: "remoteAI") ?? [],
                       autoCleanAll: defaults.bool(forKey: "autoCleanAll"), hookAll: defaults.bool(forKey: "hookAll"))
    }

    /// Writes the backup settings the app and CLI read. Nil leaves a value alone; an empty `backupFolder` clears it.
    public func setSettings(backupFolder: String?, backupsEnabled: Bool?, backupMode: String?, keepBackups: Int?,
                            extraAI: [String]? = nil, scanHidden: Bool? = nil, useRemoteAI: Bool? = nil, autoCleanAll: Bool? = nil) throws {
        if let m = backupMode, BackupMode(rawValue: m) == nil { throw Failure("backupMode must be archive or files.") }
        if let k = keepBackups, k < 0 { throw Failure("keepBackups must be 0 or more.") }
        if let f = backupFolder, !f.isEmpty, !Tool.isAbsolute(f) { throw Failure("backupFolder must be a full path.") }
        // A pattern of a character or two would mark real people as tools.
        let patterns = extraAI?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let short = patterns?.first(where: { $0.count < 3 }) { throw Failure("\"\(short)\" is too short: use at least three characters.") }
        if let f = backupFolder { if f.isEmpty { defaults.removeObject(forKey: "backupFolder") } else { defaults.set(f, forKey: "backupFolder") } }
        if let b = backupsEnabled { defaults.set(b, forKey: "backupsEnabled") }
        if let m = backupMode { defaults.set(m, forKey: "backupMode") }
        if let k = keepBackups { defaults.set(k, forKey: "keepBackups") }
        if let patterns { defaults.set(patterns, forKey: "extraAIPatterns") }
        if let h = scanHidden { defaults.set(h, forKey: "scanHidden") }
        if let a = autoCleanAll { defaults.set(a, forKey: "autoCleanAll") }
        // Turning the list on again must not wait a day for the next check.
        if let use = useRemoteAI { if use, !settings.useRemoteAI { defaults.removeObject(forKey: "remoteAIChecked") }; defaults.set(use, forKey: "useRemoteAI") }
        defaults.synchronize()
    }

    func profile(for path: String) async -> Profile {
        let override = repos.first { $0.path == path }?.profile
        if let s = profiles, let p = Profile.resolve(path, in: s.profiles, defaultID: s.defaultID, override: override) { return p }
        return Profile(label: "Personal", identity: await Engine.identity())
    }

    /// `backups: false` is the CLI's --no-backup; true still honors the saved on/off setting.
    public func engine(for path: String, backups: Bool = true, log: @escaping Log) async -> (Engine, Profile) {
        let p = await profile(for: path), s = settings
        var e = Engine(backupBase: s.backupFolder, filterRepo: filterRepo,
                       rules: p.rules(extraAI: (defaults.stringArray(forKey: "extraAIPatterns") ?? []) + ((defaults.object(forKey: "useRemoteAI") as? Bool ?? true) ? defaults.stringArray(forKey: "remoteAI") ?? [] : [])),
                       backupMode: BackupMode(rawValue: s.backupMode) ?? .archive, log: log)
        e.writesBackups = backups && s.backupsEnabled
        e.keepBackups = s.keepBackups
        e.scope = repos.first { $0.path == path }?.scope ?? Scope()
        return (e, p)
    }

    public func root(_ path: String, log: @escaping Log) async throws -> String {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        let e = await engine(for: full, log: log).0
        let r: String
        // Git's own reason (another owner, a damaged config) is kept; only "there is no repository here" is reworded.
        do { r = try await e.topLevel(full) }
        catch let refused as Failure where !refused.message.contains("not a git repository") { throw refused }
        catch { throw Failure("\(path) is not a Git repository") }
        // Git walks up from a folder whose own repository it can't read, and that answer is a different repository.
        // So a listed folder, or a `.git` anywhere between the folder and the top Git answered with, means refuse.
        let below = ((try? await e.git(full, ["rev-parse", "--show-prefix"])) ?? "").split(separator: "/").count
        if below > 0 {
            var folder = URL(fileURLWithPath: full)
            var broken = repos.contains { $0.path == full || $0.path == path }
            for _ in 0..<below {
                if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { broken = true }
                folder.deleteLastPathComponent()
            }
            if broken { throw Failure("\(path) is not a Git repository") }
        }
        return r
    }

    // MARK: repos.json

    /// Adds entries the way the app reads them (it needs dirtyAction), leaving every other entry byte for byte as the app wrote it.
    public mutating func add(_ roots: [String]) throws {
        let lock = try lockRepos()
        defer { lock.release() }
        var entries = try rawEntries()
        for r in roots where !entries.contains(where: { ($0 as? [String: Any])?["path"] as? String == r }) {
            entries.append(["path": r, "dirtyAction": "skip"])
        }
        try save(entries)
    }

    public mutating func remove(_ paths: [String]) throws {
        let gone = Set(paths + paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let lock = try lockRepos()
        defer { lock.release() }
        try save(try rawEntries().filter { !gone.contains(($0 as? [String: Any])?["path"] as? String ?? "") })
    }

    /// The app's engine and the command line share repos.json: one reads, changes, and writes it at a time.
    private func lockRepos() throws -> FileLock {
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        guard let lock = try FileLock(reposURL.path + ".lock", wait: 10) else {
            throw Failure("\(reposURL.path) is in use by another copy of RepoZest. Try again.")
        }
        return lock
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
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: reposURL.path)   // as the app writes it
        #endif
        reload()
    }

    /// Changes the saved choices of one listed repository, leaving every other field of its entry as the app wrote it.
    /// Nil leaves a choice alone; an empty `profile` goes back to automatic.
    public mutating func setRepo(_ root: String, profile: String?, scope: Scope?, method: String?, dirtyAction: String? = nil, autoClean: Bool? = nil) throws {
        let chosen = profile.flatMap { id in profiles?.profiles.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame } }
        if let profile, !profile.isEmpty, chosen == nil { throw Failure("That profile doesn't exist.") }
        if let method, !["rewrite", "mailmap"].contains(method) { throw Failure("method must be rewrite or mailmap.") }
        if let dirtyAction, !["skip", "stash", "asIs", "commit"].contains(dirtyAction) { throw Failure("dirtyAction must be skip, stash, asIs, or commit.") }
        let lock = try lockRepos()
        defer { lock.release() }
        var entries = try rawEntries()
        guard let i = entries.firstIndex(where: { ($0 as? [String: Any])?["path"] as? String == root }), var entry = entries[i] as? [String: Any] else {
            throw Failure("Add this repository first.")
        }
        // Absent keys are the app's own way to say automatic, all branches, and rewrite.
        if profile != nil { entry["profile"] = chosen?.id.uuidString }
        if let scope { entry["scope"] = scope.isAll ? nil : try JSONSerialization.jsonObject(with: JSONEncoder().encode(scope)) }
        if let method { entry["method"] = method == "rewrite" ? nil : method }
        if let dirtyAction { entry["dirtyAction"] = dirtyAction }
        if let autoClean { entry["autoClean"] = autoClean }
        entries[i] = entry
        try save(entries)
    }

    /// "Include in the next run", as the app saves it; nil goes back to the default.
    public mutating func setInclude(_ root: String, _ include: Bool?) throws { try setEntry(root, "include", include) }

    /// This repository's own choice about the commit hook.
    public mutating func setHookChoice(_ root: String, _ on: Bool) throws { try setEntry(root, "hook", on) }

    private mutating func setEntry(_ root: String, _ key: String, _ value: Bool?) throws {
        let lock = try lockRepos()
        defer { lock.release() }
        var entries = try rawEntries()
        guard let i = entries.firstIndex(where: { ($0 as? [String: Any])?["path"] as? String == root }), var entry = entries[i] as? [String: Any] else {
            throw Failure("Add this repository first.")
        }
        guard entry[key] as? Bool != value else { return }
        entry[key] = value
        entries[i] = entry
        try save(entries)
    }

    /// Installs the commit hook where it is wanted and missing (the repository's choice, else the every-repository setting),
    /// never in someone else's project. `everywhere` changes that setting first; turning it off removes the hook from
    /// repositories that were only following it.
    public mutating func applyHooks(everywhere: Bool? = nil, log: @escaping Log) async -> [String] {
        let was = settings.hookAll
        if let everywhere { defaults.set(everywhere, forKey: "hookAll"); defaults.synchronize() }
        let all = settings.hookAll
        var failed: [String] = []
        for saved in repos {
            // Nothing to install or remove, or a folder that isn't there now (an unplugged drive): leave it alone.
            let wanted = saved.hook ?? all, following = saved.hook == nil && was && !all
            guard FileManager.default.fileExists(atPath: saved.path) else { continue }
            do {
                let r = try await root(saved.path, log: log)
                let e = await engine(for: r, log: log).0
                let state = await e.hookState(r)
                if state == .installed, !following { try await e.refreshHook(r) }
                // Turning the setting on: a hook already there was put there by hand, so it stays when the setting goes off.
                if state == .installed, saved.hook == nil, everywhere == true, !was { try setHookChoice(saved.path, true) }
                if state == .none, wanted {
                    if await e.writeAccess(r, unattended: true) != .no { try await e.installHook(r) }
                } else if state == .installed, following {
                    try await e.removeHook(r)
                }
            } catch {
                // A repository that wants no hook and can't be read has nothing to report.
                guard wanted || following else { continue }
                log("\((saved.path as NSString).lastPathComponent): commit hook not changed: \(Self.message(error))\n")
                failed.append(saved.path)
            }
        }
        return failed
    }

    // MARK: the published AI list

    public static let aiListURL = URL(string: "https://raw.githubusercontent.com/amgray19/repozest/main/ai-identities.json")!

    /// Reads RepoZest's published list at most once a day, keeping the last good one when offline. Off means no request at all.
    public func refreshAIList(force: Bool = false, fetch: (@Sendable (URL) async -> Data?)? = nil) async {
        guard settings.useRemoteAI, force || checkIsDue(last: defaults.object(forKey: "remoteAIChecked") as? Date) else { return }
        let get = fetch ?? { url in
            guard let (data, response) = try? await GitHub.session.data(for: URLRequest(url: url, timeoutInterval: 10)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        guard let data = await get(Self.aiListURL), let list = Rules.remoteAI(data) else { return }
        defaults.set(list, forKey: "remoteAI")
        defaults.set(Date(), forKey: "remoteAIChecked")
        defaults.synchronize()
    }

    // MARK: backup speed

    private var speeds: [String: Double] { defaults.dictionary(forKey: "backupSpeeds") as? [String: Double] ?? [:] }

    /// Bytes per second the last backups to this folder took, including the check that reads them back.
    public var backupSpeed: Double? { settings.backupFolder.flatMap { speeds[$0] } }

    func recordBackupSpeed(folder: String, bytes: Int64, seconds: Double) {
        // Small backups are mostly fixed overhead and would make big ones look fast.
        guard bytes > 50_000_000, seconds > 1 else { return }
        var all = speeds
        let measured = Double(bytes) / seconds
        all[folder] = all[folder].map { ($0 + measured) / 2 } ?? measured
        defaults.set(all, forKey: "backupSpeeds")
    }

    // MARK: profiles.json

    /// Saves the whole profile list as the app writes it. An unreadable file is left alone: saving over it would lose profiles.
    public mutating func setProfiles(_ new: [Profile], defaultID: UUID) throws {
        if let data = try? Data(contentsOf: profilesURL), (try? JSONDecoder().decode(StoredProfiles.self, from: data)) == nil {
            throw Failure("\(profilesURL.path) is unreadable, so profiles were not changed.")
        }
        guard !new.isEmpty, new.contains(where: { $0.id == defaultID }) else { throw Failure("Keep at least one profile, with one of them as the default.") }
        guard Set(new.map(\.id)).count == new.count else { throw Failure("Two profiles have the same id.") }
        for p in new {
            guard !p.identity.name.trimmingCharacters(in: .whitespaces).isEmpty, Rules.isAddress(p.identity.email) else {
                throw Failure("The \(p.label) profile needs a name and an email address.")
            }
            if let bad = p.aliases.first(where: { !Rules.isAddress($0) }) { throw Failure("\(bad) is not an email address.") }
        }
        let data = try mergedProfiles(StoredProfiles(profiles: new, defaultID: defaultID))
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        try Tool.exclusive { try data.write(to: profilesURL, options: .atomic) }
        #if !os(Windows)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profilesURL.path)
        #endif
        reload()
    }

    /// The new list laid over the file's own JSON, profile by id, so keys a later build added survive an older one saving.
    private func mergedProfiles(_ new: StoredProfiles) throws -> Data {
        let typed = try JSONEncoder().encode(new)
        guard let old = (try? Data(contentsOf: profilesURL)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
              var out = try JSONSerialization.jsonObject(with: typed) as? [String: Any], let list = out["profiles"] as? [[String: Any]] else { return typed }
        func id(_ p: [String: Any]) -> String { (p["id"] as? String ?? "").uppercased() }
        let kept = Dictionary((old["profiles"] as? [[String: Any]] ?? []).map { (id($0), $0) }) { first, _ in first }
        out["profiles"] = list.map { p -> [String: Any] in
            guard var was = kept[id(p)] else { return p }
            was["sign"] = nil   // the one optional key: left out means off, not "as before"
            var merged = was.merging(p) { $1 }
            if let a = was["identity"] as? [String: Any], let b = p["identity"] as? [String: Any] { merged["identity"] = a.merging(b) { $1 } }
            return merged
        }
        return try JSONSerialization.data(withJSONObject: old.merging(out) { $1 })
    }

    /// "This Is Me": the address joins the profile this repository uses.
    public mutating func claim(_ email: String, in root: String) async throws {
        guard Rules.isAddress(email) else { throw Failure("\(email) is not an email address.") }
        var p = await profile(for: root)
        guard !p.rules(extraAI: []).isMine(email) else { return }
        p.aliases.append(email)
        var all = profiles?.profiles ?? []
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        try setProfiles(all, defaultID: profiles?.defaultID ?? p.id)
    }

    // MARK: Flows

    /// Backups wanted and on with nowhere to put them: refuse, never go on with the undo point alone.
    private func needBackupFolder(_ backups: Bool) throws {
        let s = settings
        if backups, s.backupsEnabled, s.backupFolder == nil { throw Failure("Choose a backup folder in Settings.") }
    }

    /// A backup when backups are on, and always a local undo point, before history changes.
    func safetyCopy(_ r: String, _ e: Engine, _ events: CleanEvents) async throws {
        if e.writesBackups, e.backupBase != nil {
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
            // Awaited, so no progress line can follow the reply to its request.
            let started = Date()
            do { try await e.backup(r) } catch { poll?.cancel(); await poll?.value; throw error }
            if let folder = e.backupBase { recordBackupSpeed(folder: folder, bytes: await Engine.backupSize(r), seconds: Date().timeIntervalSince(started)) }
            poll?.cancel(); await poll?.value
        } else {
            events.say("No backup folder: relying on the 7-day undo point.")
        }
        await afterBackupForTests?()
        try Task.checkCancellation()   // a stop during the backup must not go on to change history
        events.status("Saving an undo point")
        try await e.saveUndo(r)
    }

    /// After this a stop is refused: a killed git here would skip the engine's own cleanup (origin back, rebase abort, checkout).
    func passPointOfNoReturn(_ events: CleanEvents) async throws {
        try events.pointOfNoReturn()
        await afterPointForTests?()
    }

    /// Back up, save an undo point, clean, verify, and with `push` force-push: what `repozest clean` does.
    /// `confirmPush` is asked for the repository's name before the force-push; nil goes ahead.
    /// `useDirtyChoice` acts on the repository's saved choice for uncommitted changes, as the app does; without it
    /// (the command line) a rewrite of a repository with tracked changes is refused.
    public func clean(_ path: String, push: Bool, backups: Bool, useDirtyChoice: Bool = false, secrets: [SecretFinding] = [], confirmPush: (@Sendable (String) async -> Bool)? = nil,
                      log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> CleanOutcome {
        try needBackupFolder(backups)
        let r = try await root(path, log: log)
        let (e, p) = await engine(for: r, backups: backups, log: log)
        let saved = repos.first { $0.path == r }
        var action: String?   // nil: nothing uncommitted, or the caller doesn't act on the choice
        if useDirtyChoice, try await !e.git(r, Engine.trackedChanges).isEmpty { action = saved?.dirtyAction ?? "skip" }
        if action == "skip" { throw Failure(Engine.filesChanged) }
        guard action == "asIs" || p.identity.isSet else { throw Failure("The \(p.label) profile has no name and email. Set them in the RepoZest app.") }
        if action != "asIs" { events.say("Profile \(p.label): commits become \(p.identity.line)") }
        events.status("Checking the remote")
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        // Held from before anything is set aside until it is back, so another process's check leaves it alone.
        let lock = try await e.holdRewrite(r)
        defer { lock.release() }
        let mailmap = saved?.method == "mailmap"
        if action == "asIs" {
            if push, !secrets.isEmpty { throw Failure("Ticked secrets aren't removed by a push as is. Untick them or choose another option for uncommitted changes.") }
            return try await pushAsIs(r, e, push: push, force: !mailmap, confirmPush: confirmPush, events: events)
        }
        if !secrets.isEmpty, mailmap { throw Failure("Removing secrets rewrites history: switch How to Clean to Rewrite history.") }
        var aside = false
        // Its own tasks: a stop must not kill git halfway through moving changes out of the tree or back into it.
        if action == "stash" {
            events.status("Setting your changes aside")
            aside = try await Task { try await e.setAside(r) }.value != nil
        }
        let i: Inspection
        do {
            do { try await e.checkRemoteNotAhead(r) } catch let gap as RemoteAhead where gap.gap == .behind {
                events.say("Catching up with the remote first.")
                try await Task { try await e.takeRemote(r) }.value   // its own task: a stop must not kill git halfway through moving branches
                try await e.checkRemoteNotAhead(r)
            }
            if action == "commit" {
                try Task.checkCancellation()
                events.status("Committing changes")
                try await Task { try await e.commitAll(r) }.value
            }
            // The app's How to Clean choice: a .mailmap and a normal push, never a rewrite or force-push.
            if mailmap {
                try await passPointOfNoReturn(events)   // no undo point here: the commit and push are not stopped halfway
                events.status("Writing .mailmap")
                let n = try await e.writeMailmap(r)
                events.say(n == 0 ? ".mailmap already credits every address." : "Added \(plural(n, "line", "lines")) to .mailmap and committed it.")
                if p.setRepoEmail { try await e.setLocalIdentity(r) }
            } else {
                // Refused before the backup and undo point, not after them.
                guard try await e.git(r, Engine.trackedChanges).isEmpty else { throw Failure(Engine.filesChanged) }
                try await safetyCopy(r, e, events)
                try await passPointOfNoReturn(events)
                events.status("Cleaning history")
                try await e.rewrite(r)
                if !secrets.isEmpty {
                    events.status("Removing secrets")
                    if let warning = try await e.removeSecrets(r, secrets) { events.say("WARNING: \(warning)") }
                    events.say("Removing a key from history doesn't make it safe. Revoke or rotate each one.")
                }
                if p.signCommits, await e.canSign(r) { events.status("Signing commits"); try await e.resign(r) }
                events.status("Checking the result")
                let verified = try await e.inspect(r)
                guard verified.isClean else { throw Failure("Verification failed, so nothing was pushed. Run repozest undo \(r) to put it back.") }
                if p.setRepoEmail { try await e.setLocalIdentity(r) }
                events.say("Verified clean. \(plural(verified.analysis.kept, "other person keeps", "other people keep", english: true)) their credit.")
            }
        } catch {
            if aside {
                // One error must also say where the set-aside changes are.
                do { try await Task { try await e.putBack(r) }.value } catch let back {
                    throw Failure("\(Self.message(error))\n\(Self.message(back))")
                }
            }
            throw error
        }
        if aside {
            events.status("Putting your changes back")
            try await Task { try await e.putBack(r) }.value
            events.say("Your uncommitted changes are back.")
        }
        i = try await e.inspect(r, withStatus: !mailmap || useDirtyChoice)
        guard push, !i.origin.isEmpty else { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false) }
        if !mailmap {
            let big = try await e.largeFiles(r)
            if !big.isEmpty { throw PushFailure(.tooLarge, "Not pushed: \(big.map(\.path).joined(separator: ", ")) exceed GitHub's 100 MB limit.") }
            if let confirmPush, !(await confirmPush((r as NSString).lastPathComponent)) { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false) }
        }
        events.status("Pushing")
        let result = try await mailmap ? e.push(r, force: false) : e.push(r)
        guard result == .ok else { throw PushFailure(result) }
        events.say("Pushed.")
        return CleanOutcome(path: r, inspection: i, pushed: true)
    }

    /// The "Force-push as is, without cleaning" choice: nothing is rewritten, and the uncommitted changes stay where they are.
    /// Commits on the remote that this copy lacks still refuse the push.
    private func pushAsIs(_ r: String, _ e: Engine, push: Bool, force: Bool, confirmPush: (@Sendable (String) async -> Bool)?,
                          events: CleanEvents) async throws -> CleanOutcome {
        let i = try await e.inspect(r)
        func unpushed() -> CleanOutcome { events.say("Not pushed."); return CleanOutcome(path: r, inspection: i, pushed: false, cleaned: false) }
        guard push, !i.origin.isEmpty else { return unpushed() }
        if force { try await e.checkRemoteNotAhead(r) }
        let big = try await e.largeFiles(r)
        if !big.isEmpty { throw PushFailure(.tooLarge, "Not pushed: \(big.map(\.path).joined(separator: ", ")) exceed GitHub's 100 MB limit.") }
        if let confirmPush, !(await confirmPush((r as NSString).lastPathComponent)) { return unpushed() }
        try await passPointOfNoReturn(events)
        events.status("Pushing")
        let result = try await e.push(r, force: force)
        guard result == .ok else { throw PushFailure(result) }
        events.say("Pushed as is. This was not a verified clean.")
        return CleanOutcome(path: r, inspection: i, pushed: true, cleaned: false)
    }

    /// "Push Only": no backup and no rewrite, for a repository already cleaned. A .mailmap repository is pushed
    /// normally, any other with leases, so remote commits this copy lacks still refuse it.
    /// `send` replaces the plain push, for one that has to lift branch protection around it; every check still runs first.
    public func push(_ path: String, log: @escaping Log, events: CleanEvents = CleanEvents(),
                     send: ((Engine, String, Bool) async throws -> PushResult)? = nil) async throws -> CleanOutcome {
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, log: log)
        events.status("Checking the remote")
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        let i = try await e.inspect(r)
        guard !i.origin.isEmpty else { throw Failure("No origin remote.") }
        let force = repos.first { $0.path == r }?.method != "mailmap"
        if force { try await e.checkRemoteNotAhead(r) }
        events.status("Checking file sizes")
        let big = try await e.largeFiles(r)
        if !big.isEmpty { throw PushFailure(.tooLarge, "Not pushed: \(big.map(\.path).joined(separator: ", ")) exceed GitHub's 100 MB limit.") }
        try await passPointOfNoReturn(events)
        events.status("Pushing")
        let result = if let send { try await send(e, r, force) } else { try await e.push(r, force: force) }
        guard result == .ok else { throw PushFailure(result) }
        events.say("Pushed.")
        return CleanOutcome(path: r, inspection: i, pushed: true, cleaned: false)
    }

    /// "Strip Files Over 95 MB": behind the same safety copy a clean takes, then pushed again.
    public func stripLargeFiles(_ path: String, backups: Bool, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> CleanOutcome {
        try needBackupFolder(backups)
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, backups: backups, log: log)
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        guard try await e.git(r, Engine.trackedChanges).isEmpty else { throw Failure(Engine.filesChanged) }
        try await safetyCopy(r, e, events)
        try await passPointOfNoReturn(events)
        events.status("Stripping files over 95 MB")
        try await e.stripBigFiles(r)
        events.status("Pushing")
        let result = try await e.push(r)
        guard result == .ok else { throw PushFailure(result) }
        events.say("Pushed.")
        return CleanOutcome(path: r, inspection: try await e.inspect(r), pushed: true)
    }

    /// `confirm` is asked with the undo point's date; nil goes ahead. Returns false when declined.
    @discardableResult
    public func undo(_ path: String, force: Bool = false, confirm: (@Sendable (Date) async -> Bool)? = nil, log: @escaping Log) async throws -> Bool {
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, log: log)
        guard let point = await e.undoPoint(r) else { throw Failure("No undo point from the last \(Engine.undoDays) days.") }
        if let confirm, !(await confirm(point.date)) { return false }
        try await e.undo(r, force: force)
        return true
    }

    /// "Update from Remote" and "Use Remote Version": only a reset to an already cleaned remote needs a safety copy first.
    public func takeRemote(_ path: String, backups: Bool, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws {
        try needBackupFolder(backups)
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, backups: backups, log: log)
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        events.status("Checking the remote")
        do { try await e.checkRemoteNotAhead(r) } catch let gap as RemoteAhead {
            if gap.gap == .alreadyRewritten { try await safetyCopy(r, e, events) }
        }
        try await passPointOfNoReturn(events)
        events.status("Updating from the remote")
        try await e.takeRemote(r)
        events.say("This copy now matches the remote.")
    }

    /// Cleans commits that aren't pushed yet, on this computer only, in every repository set to do that on a schedule.
    /// A repository with uncommitted changes is left for next time; nothing is pushed.
    public func autoCleanUnpushed(backups: Bool, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> (cleaned: [(path: String, commits: Int)], failed: [String]) {
        try needBackupFolder(backups)
        let all = settings.autoCleanAll
        var cleaned: [(path: String, commits: Int)] = [], failed: [String] = []
        for saved in repos where saved.autoClean ?? all && saved.method != "mailmap" {
            try Task.checkCancellation()
            do {
                let r = try await root(saved.path, log: log)
                let (e, _) = await engine(for: r, backups: backups, log: log)
                if await e.writeAccess(r, unattended: true) == .no { continue }
                guard try await !e.inspect(r).dirty, try await e.cleanUnpushed(r, dryRun: true) > 0 else { continue }
                events.say("===== \((r as NSString).lastPathComponent): cleaning new commits =====")
                try await safetyCopy(r, e, events)
                try Task.checkCancellation()
                await afterPointForTests?()
                // Its own task: a stop must not kill filter-repo halfway through. It still ends the run before the next repository.
                cleaned.append((r, try await Task { try await e.cleanUnpushed(r) }.value))
            } catch is CancellationError { throw CancellationError() } catch {
                log("\(saved.path): new commits not cleaned: \(Self.message(error))\n")
                failed.append(saved.path)
            }
        }
        return (cleaned, failed)
    }

    /// The branches combined, behind the same safety copy a clean takes.
    public func combine(_ path: String, backups: Bool, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> [String] {
        // The replayed commits are written in your name, so the fallback identity won't do.
        if let profilesProblem { throw Failure(profilesProblem) }
        try needBackupFolder(backups)
        let r = try await root(path, log: log)
        let (e, _) = await engine(for: r, backups: backups, log: log)
        if await e.writeAccess(r) == .no { throw Failure(Self.notYours) }
        try await safetyCopy(r, e, events)
        try await passPointOfNoReturn(events)
        events.status("Combining with the remote")
        return try await e.combineWithRemote(r)
    }
}
