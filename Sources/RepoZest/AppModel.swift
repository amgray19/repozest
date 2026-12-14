import AppKit
import RepoZestCore
import SwiftUI

/// Rewrite history and force-push, or add a .mailmap and push normally (nothing anyone has cloned changes).
enum CleanMethod: String, CaseIterable, Identifiable, Codable {
    case rewrite, mailmap
    var id: Self { self }
    var title: String { self == .rewrite ? String(localized: "Rewrite history") : String(localized: "Add a .mailmap (no force-push)") }
}

enum DirtyAction: String, CaseIterable, Identifiable, Codable {
    case skip, stash, asIs, commit
    var id: Self { self }
    var title: String {
        switch self {
        case .skip: String(localized: "Skip this repository")
        case .stash: String(localized: "Set changes aside, clean, then put them back")
        case .asIs: String(localized: "Force-push as is, without cleaning")
        case .commit: String(localized: "Commit everything, then clean")
        }
    }
}

enum RepoStatus: Equatable {
    /// Compared by value (the Trash step, the collaborator note), so every site uses this one string.
    static let pushed = String(localized: "Pushed")
    static let pushedAsIs = String(localized: "Pushed as is")
    static let leftUnpushed = String(localized: "Left as is, not pushed")
    case inspecting, ready, working(String), done(String), skipped(String)
    case tooLarge, protected, auth, failed(String)   // push failures: retryable
    case remoteAhead(RemoteGap, [String])            // origin has commits this copy lacks; never pushed over
    case error(String)                               // anything else: a retry never pushes these
    var pushFailed: Bool { switch self { case .tooLarge, .protected, .auth, .failed: true; default: false } }
    var isWorking: Bool { if case .working = self { true } else { false } }
}

struct Verification: Equatable {
    var trailers: Int, toClaim: Int, kept: Int, footers = 0
    var ok: Bool { trailers == 0 && toClaim == 0 && footers == 0 }
}

struct Repo: Identifiable {
    let id: String   // repository root
    var info = Inspection()
    var includeOverride: Bool?
    var dirtyAction = DirtyAction.skip
    var status = RepoStatus.inspecting
    var verification: Verification?
    var profileOverride: Profile.ID?
    /// `.no` means the remote refuses this Mac's pushes: someone else's project. Never cleaned or pushed.
    var access = WriteAccess.unknown
    /// Set when another copy in the list shares this remote and this one trails it: that copy's path.
    var olderThan: String?
    var scope = Scope()
    var method = CleanMethod.rewrite
    /// When the last clean's local undo point was saved, if it is still within 7 days.
    var undoDate: Date?
    /// `undoDate` unless the point has aged past `Engine.undoDays` while the app stayed open.
    var liveUndoDate: Date? {
        undoDate.flatMap { Engine.undoPointExpired($0) ? nil : $0 }
    }
    var hook = HookState.none
    /// Secrets found by a scan; the ticked ones are removed in the next clean.
    var secrets: [SecretFinding]?
    var removeSecrets: Set<SecretFinding.ID> = []
    var largeFiles: [LargeFile] = []
    /// What GitHub says about the remote, when signed in.
    var github: GitHubRepo?
    /// This repository's own choice for scheduled cleaning and the commit hook; nil follows the setting for every repository.
    var autoCleanOverride: Bool?
    /// Cloned from GitHub only to be cleaned: moved to the Trash once it's cleaned and pushed.
    var trashAfterPush = false
    var hookOverride: Bool?
    var name: String { (id as NSString).lastPathComponent }
    var notYours: Bool { access == .no }
    /// Whether this session has asked the remote if this Mac may push.
    var probed = false
    var cleanVerified: Bool { verification?.ok == true && info.isClean }
    var needsYou: Bool {
        switch status { case .error, .remoteAhead: true; default: status.pushFailed }
    }
}

struct Candidate: Identifiable {
    let id: String
    let info: Inspection
    var pick = true
    var olderThan: String?
    var name: String { (id as NSString).lastPathComponent }
}

enum Job { case push, asIs, clean(commit: Bool), takeRemote, combine }

struct PendingRun: Identifiable {
    let id = UUID()
    let jobs: [(repo: String, job: Job)]
    var pushes: Bool { jobs.contains { switch $0.job { case .takeRemote, .combine: false; default: true } } }
    var cleans: Bool { jobs.contains { if case .clean = $0.job { true } else { false } } }
    /// What the run does for safety, by each repository's method; the sheet and `process` read the same rules.
    @MainActor func safety(_ model: AppModel) -> RunSafety { RunSafety(entries(model)) }
    @MainActor func entries(_ model: AppModel) -> [RunSafety.Entry] {
        jobs.map { item in
            let step: RunSafety.Step
            switch item.job { case .push: step = .push; case .asIs: step = .asIs; case .clean: step = .clean; case .takeRemote: step = .takeRemote; case .combine: step = .combine }
            return .init(step: step, mailmap: model.repo(item.repo)?.method == .mailmap)
        }
    }
}

struct RunResult: Identifiable {
    let id: String
    let status: RepoStatus
    var before = Analysis()
    var verification: Verification?
    var backup: String?
    var secretsRemoved = 0
    var started = Date(), finished = Date()
    var name: String { (id as NSString).lastPathComponent }
}

enum RepoFilter: Hashable {
    case all, needsCleaning, problems, done, notYours, older, profile(Profile.ID)
}

enum RepoSort: String, CaseIterable, Identifiable {
    case name, status, lastCommit
    var id: Self { self }
    var title: String { switch self { case .name: String(localized: "Name"); case .status: String(localized: "Status"); case .lastCommit: String(localized: "Last Commit") } }
}

/// What survives a quit: the choices, never git state (that is re-read on launch).
struct SavedRepo: Codable, Equatable {
    var path: String
    var include: Bool?
    var dirtyAction: DirtyAction
    var profile: Profile.ID?
    var scope: Scope?
    var method: CleanMethod?
    var autoClean: Bool?
    var hook: Bool?
    var trashAfterPush: Bool?
}

/// One saved entry that doesn't decode (a value from a newer RepoZest) is dropped alone, not with the whole list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct SavedProfiles: Codable {
    var profiles: [Profile]
    var defaultID: Profile.ID?
}

@Observable final class AppModel {
    static let shared = AppModel()

    var repos: [Repo] = [] { didSet { scheduleSave() } }
    var selection: Repo.ID?
    var profiles: [Profile] = [] { didSet { saveProfiles() } }
    var defaultProfileID: Profile.ID? { didSet { saveProfiles() } }
    var search = ""
    var filter = RepoFilter.all
    var sort: RepoSort { didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sort") } }
    var pendingRun: PendingRun?
    var lastRun: [RunResult] = []
    var showResults = false
    var autoPush = false
    var pushOnly = false
    var running = false
    private(set) var stopRequested = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var log = ""
    private(set) var logTail = ""
    private(set) var hasLog = false
    var showConsole = false
    var scanning: String?
    var scanFailed = 0
    var secretsScanning: Set<String> = []
    var candidates: [Candidate] = []
    var showScan = false
    private(set) var setupItems: [SetupItem] = []
    var showSetup = false

    var backupFolder: String { didSet { UserDefaults.standard.set(backupFolder, forKey: "backupFolder") } }
    var backupMode: BackupMode { didSet { UserDefaults.standard.set(backupMode.rawValue, forKey: "backupMode") } }
    var extraAI: [String] { didSet { UserDefaults.standard.set(extraAI, forKey: "extraAIPatterns") } }
    /// AI identities from RepoZest's published list, checked and refreshed daily.
    var remoteAI: [String] { didSet { UserDefaults.standard.set(remoteAI, forKey: "remoteAI") } }
    /// Every repository gets the commit hook unless it opts out; added repositories get it too.
    var hookAll: Bool { didSet { UserDefaults.standard.set(hookAll, forKey: "hookAll"); applyHookAll(was: oldValue) } }
    /// Every repository cleans unpushed commits on a schedule unless it opts out.
    var autoCleanAll: Bool { didSet { UserDefaults.standard.set(autoCleanAll, forKey: "autoCleanAll") } }
    func autoCleans(_ r: Repo) -> Bool { r.autoCleanOverride ?? autoCleanAll }
    var useRemoteAI: Bool {
        didSet {
            UserDefaults.standard.set(useRemoteAI, forKey: "useRemoteAI"); refresh()
            if useRemoteAI, !oldValue { Task { await refreshAIList() } }   // the daily check skipped while it was off
        }
    }
    var allAI: [String] { extraAI + (useRemoteAI ? remoteAI : []) }
    var scanHidden: Bool { didSet { UserDefaults.standard.set(scanHidden, forKey: "scanHidden") } }
    /// Off means local undo points are the only safety copy.
    var backupsEnabled: Bool { didSet { UserDefaults.standard.set(backupsEnabled, forKey: "backupsEnabled"); Task { await checkSetup() } } }
    var keepBackups: Int { didSet { UserDefaults.standard.set(keepBackups, forKey: "keepBackups") } }
    var showPreview: Repo.ID?
    var showAddresses = false
    var showGitHubRepos = false
    var notificationsEnabled: Bool { didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notifications") } }
    /// Keeps RepoZest in the menu bar, running after its window closes.
    var menuBar: Bool { didSet { UserDefaults.standard.set(menuBar, forKey: "menuBar") } }
    /// Hours between background re-checks of the list; zero is off.
    var watchHours: Int { didSet { UserDefaults.standard.set(watchHours, forKey: "watchHours"); startWatcher() } }
    var autoUpdate: Bool { didSet { UserDefaults.standard.set(autoUpdate, forKey: "autoUpdate") } }
    var lastWatch: Date?
    // Repo IDs already announced as failing, so a repeat failure doesn't notify again.
    @ObservationIgnored var notifiedFailures: Set<String> = []
    @ObservationIgnored var notifiedCleanFailures: Set<String> = []
    var cliRevision = 0
    @ObservationIgnored var watcher: Task<Void, Never>?
    /// Opens the main window from anywhere, including the menu bar after the window was closed.
    @ObservationIgnored var openMain: (() -> Void)?
    /// Signed-in GitHub account, and where its token came from (RepoZest's Keychain item or the GitHub CLI).
    var githubLogin: String?
    var githubSource: String?
    @ObservationIgnored var githubToken: String?
    @ObservationIgnored var githubEmails: (emails: Set<String>, complete: Bool)?

    @ObservationIgnored private let logSink: AsyncStream<String>.Continuation

    private init() {
        let d = Migration.migrated()   // before any setting is read
        backupFolder = d.string(forKey: "backupFolder") ?? ""
        backupMode = BackupMode(rawValue: d.string(forKey: "backupMode") ?? "") ?? .archive
        sort = RepoSort(rawValue: d.string(forKey: "sort") ?? "") ?? .name
        extraAI = d.stringArray(forKey: "extraAIPatterns") ?? []
        remoteAI = d.stringArray(forKey: "remoteAI") ?? []
        useRemoteAI = d.object(forKey: "useRemoteAI") as? Bool ?? true
        hookAll = d.bool(forKey: "hookAll")
        autoCleanAll = d.bool(forKey: "autoCleanAll")
        scanHidden = d.bool(forKey: "scanHidden")
        backupsEnabled = d.object(forKey: "backupsEnabled") as? Bool ?? true
        keepBackups = d.integer(forKey: "keepBackups")
        notificationsEnabled = d.object(forKey: "notifications") as? Bool ?? true
        menuBar = d.bool(forKey: "menuBar")
        watchHours = d.integer(forKey: "watchHours")
        autoUpdate = d.object(forKey: "autoUpdate") as? Bool ?? true
        // One ordered stream, so output from background processes lands in the console in sequence.
        let (stream, sink) = AsyncStream.makeStream(of: String.self)
        logSink = sink
        Task { for await s in stream { self.append(s) } }
    }

    static var filterRepoPath: String {
        if let p = Bundle.main.path(forResource: "git-filter-repo", ofType: nil) { return p }
        #if DEBUG
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/git-filter-repo").path
        #else
        return ""
        #endif
    }

    // MARK: Profiles

    var defaultProfile: Profile {
        profiles.first { $0.id == defaultProfileID } ?? profiles.first ?? Profile(label: "Personal", identity: Identity())
    }
    /// The default profile's identity: what Setup checks and what the global Git config holds.
    var identity: Identity { defaultProfile.identity }

    func profile(forPath path: String) -> Profile {
        Profile.resolve(path, in: profiles, defaultID: defaultProfileID, override: repo(path)?.profileOverride) ?? defaultProfile
    }

    func updateProfile(_ p: Profile) {
        guard let i = profiles.firstIndex(where: { $0.id == p.id }) else { return }
        profiles[i] = p
        refresh()
    }

    /// Saves an edited profile. The default profile's identity is also written to the global Git config.
    func saveProfile(_ p: Profile) async throws {
        guard let old = profiles.first(where: { $0.id == p.id }) else { return }
        if p.id == defaultProfile.id, p.identity != old.identity, p.identity.isSet { try await Engine.save(p.identity) }
        updateProfile(p)
        await checkSetup()
    }

    func addProfile() -> Profile.ID {
        let p = Profile(label: "New Profile", identity: Identity())
        profiles.append(p)
        return p.id
    }

    func deleteProfile(_ id: Profile.ID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if defaultProfileID == id { defaultProfileID = profiles.first?.id }
        for i in repos.indices where repos[i].profileOverride == id { repos[i].profileOverride = nil }
        refresh()
    }

    func setProfile(_ profile: Profile.ID?, for repoID: String) {
        update(repoID) { $0.profileOverride = profile }
        Task { update(repoID) { if !$0.status.isWorking { $0.status = .inspecting } }; await inspect(repoID) }
    }

    // MARK: Engines

    /// The engine for no repo in particular: backups, setup, finding repos.
    var engine: Engine { engine(rules: defaultProfile.rules(extraAI: allAI)) }
    func engine(for path: String) -> Engine {
        var e = engine(rules: profile(forPath: path).rules(extraAI: allAI))
        e.scope = repo(path)?.scope ?? Scope()
        return e
    }
    func rules(for path: String) -> Rules { profile(forPath: path).rules(extraAI: allAI) }
    private func engine(rules: Rules) -> Engine {
        let sink = logSink
        var e = Engine(backupBase: backupFolder.isEmpty ? nil : backupFolder, filterRepo: Self.filterRepoPath, rules: rules,
                       backupMode: backupMode) { sink.yield($0) }
        e.keepBackups = keepBackups
        return e
    }

    // MARK: Saving

    @ObservationIgnored private(set) var loaded = false
    @ObservationIgnored private var lastSaved: [SavedRepo] = []
    /// Saved repositories on a drive that isn't connected: kept, choices and all, for when it is.
    @ObservationIgnored private var offline: [SavedRepo] = []
    @ObservationIgnored private var saveScheduled = false

    /// Every change to the list in one turn of the run loop costs one save and one Finder status write.
    private func scheduleSave() {
        guard loaded, !saveScheduled else { return }
        saveScheduled = true
        Task { saveScheduled = false; saveRepos(); writeFinderStatus(); updateBadge() }
    }

    /// The Dock badge counts failed pushes, whatever changed them: a run, Check All Again, or Remove from List.
    private func updateBadge() {
        let n = failed.count, label = n > 0 ? "\(n)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    /// `-dataFolder <path>` on the command line keeps a test copy's list and profiles away from the real ones.
    static var supportFolder: URL {
        if let test = UserDefaults(suiteName: nil)?.volatileDomain(forName: UserDefaults.argumentDomain)["dataFolder"] as? String {
            return URL(fileURLWithPath: test)
        }
        Migration.fromRepoCleaner()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RepoZest")
    }

    @ObservationIgnored private var saveFailureShown = false
    /// Saved files that couldn't be read or set aside: never written over this session.
    @ObservationIgnored private var unsafeToSave: Set<String> = []

    @discardableResult
    private func write<T: Encodable>(_ value: T, to name: String) -> Bool {
        guard !unsafeToSave.contains(name) else { return false }
        let folder = Self.supportFolder, url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            NSLog("RepoZest could not save \(name): \(error)")
            append("ERROR: couldn't save \(name): \(message(error))\n")
            if !saveFailureShown {
                saveFailureShown = true
                let why = message(error)
                Task { alert(String(localized: "RepoZest couldn't save your choices"), String(localized: "\(why)\n\nChanges to the list and profiles are lost at quit until saving works again. Check free disk space and that \(folder.path) is writable.")) }
            }
            return false
        }
    }

    /// A file that exists but doesn't decode (hand-edited, damaged, or from a newer RepoZest) is set aside, never written over.
    private func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = Self.supportFolder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch { keepUnreadable(name, move: true, message(error)); return nil }
    }

    /// Keeps a copy of a saved file RepoZest couldn't fully read, as <name>.unreadable-<date>, and says so.
    private func keepUnreadable(_ name: String, move: Bool, _ why: String) {
        let url = Self.supportFolder.appendingPathComponent(name)
        let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
        let kept = url.deletingLastPathComponent().appendingPathComponent("\(name).unreadable-\(stamp)")
        do {
            if move { try FileManager.default.moveItem(at: url, to: kept) } else { try FileManager.default.copyItem(at: url, to: kept) }
        } catch {
            unsafeToSave.insert(name)
            append("ERROR: couldn't read \(name) (\(why)) or keep a copy of it (\(message(error))), so it won't be saved over this session.\n")
            Task { alert(String(localized: "RepoZest couldn't read \(name)"), String(localized: "\(why)\n\nIt is left untouched in \(url.deletingLastPathComponent().path), and changes made this session aren't saved to it.")) }
            return
        }
        append("Couldn't read \(name) (\(why)). A copy was kept as \(kept.path).\n")
        Task { alert(String(localized: "RepoZest couldn't read \(name)"), String(localized: "\(why)\n\nNothing in it was lost: a copy was kept as \(kept.path).")) }
    }

    @ObservationIgnored private var lastFinderStatus = Data()
    @ObservationIgnored private var finderGroupLogged = false
    @ObservationIgnored private var finderWriteLogged = false
    /// Shared with the sandboxed Finder extension; nil without a team-signed build. A test copy (`-dataFolder`) keeps it in its own folder.
    static var finderFolder: URL? {
        if UserDefaults(suiteName: nil)?.volatileDomain(forName: UserDefaults.argumentDomain)["dataFolder"] != nil { return supportFolder }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "Y9UCS5F3PM.com.leftwardlabs.repozest")
    }

    /// What the Finder extension badges: every repository in the list, and the ones that need cleaning.
    private func writeFinderStatus() {
        guard loaded else { return }
        let status: [String: [String]] = ["repos": repos.map(\.id).sorted(), "needs": needingClean.map(\.id).sorted()]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: .sortedKeys), data != lastFinderStatus else { return }
        lastFinderStatus = data
        guard let group = Self.finderFolder else {
            if !finderGroupLogged { finderGroupLogged = true; append("No App Group container (ad hoc build): Finder badges are off.\n") }
            return
        }
        do { try data.write(to: group.appendingPathComponent("finder.json"), options: .atomic) } catch {
            lastFinderStatus = Data()   // retried at the next change
            if !finderWriteLogged { finderWriteLogged = true; append("Couldn't update Finder badges, so they may be out of date: \(message(error))\n") }
            return
        }
        // The old copy lived in the data folder, outside the extension's sandbox reach. A test copy keeps its live one there.
        if group.standardizedFileURL != Self.supportFolder.standardizedFileURL {
            try? FileManager.default.removeItem(at: Self.supportFolder.appendingPathComponent("finder.json"))
        }
    }

    private func saveRepos() {
        guard loaded else { return }
        let saved = repos.map { SavedRepo(path: $0.id, include: $0.includeOverride, dirtyAction: $0.dirtyAction, profile: $0.profileOverride,
                                          scope: $0.scope.isAll ? nil : $0.scope, method: $0.method == .rewrite ? nil : $0.method,
                                          autoClean: $0.autoCleanOverride, hook: $0.hookOverride,
                                          trashAfterPush: $0.trashAfterPush ? true : nil) }
            + offline.filter { o in !repos.contains { $0.id == o.path } }
        guard saved != lastSaved else { return }   // status changes alone never touch the disk
        if write(saved, to: "repos.json") { lastSaved = saved }   // a failed save is retried at the next change
    }

    private func saveProfiles() {
        guard loaded else { return }
        write(SavedProfiles(profiles: profiles, defaultID: defaultProfileID), to: "profiles.json")
    }

    /// Profiles from disk, or on first launch one "Personal" profile from the global Git identity and the old aliases list.
    private func loadProfiles() async {
        if let s = read(SavedProfiles.self, from: "profiles.json"), !s.profiles.isEmpty {
            profiles = s.profiles; defaultProfileID = s.defaultID ?? s.profiles.first?.id
            return
        }
        var p = Profile(label: "Personal", identity: await Engine.identity(),
                        aliases: UserDefaults.standard.stringArray(forKey: "aliases") ?? [],
                        folders: [FileManager.default.homeDirectoryForCurrentUser.path])
        p.setRepoEmail = false
        profiles = [p]; defaultProfileID = p.id
    }

    // The console keeps the last ~300k characters; the full history is mirrored to Logs/repozest.log (1 MB, two files).
    @ObservationIgnored let diskLog = RotatingLog(folder: AppModel.supportFolder.appendingPathComponent("Logs"))
    // Appends coalesce: progress output arrives per carriage return, so the log publishes at most every 150 ms.
    @ObservationIgnored private var logBuffer = LogBuffer()
    @ObservationIgnored private var logFlush: Task<Void, Never>?
    func append(_ s: String) {
        logBuffer.append(s)
        hasLog = true
        guard logFlush == nil else { return }
        logFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.flushLog()
        }
    }
    private func flushLog() {
        logFlush = nil
        // The disk copy is written on the same 150 ms beat: one write per flush, not per progress chunk.
        if !logBuffer.pending.isEmpty { diskLog.append(logBuffer.pending) }
        logBuffer.flush()
        log = logBuffer.text; logTail = logBuffer.tail
    }
    /// The whole log including text still waiting on the coalescing timer.
    func fullLog() -> String { logFlush?.cancel(); flushLog(); return log }
    func clearLog() { logFlush?.cancel(); flushLog(); logBuffer.clear(); log = ""; logTail = ""; hasLog = false }

    // MARK: State

    func repo(_ id: Repo.ID?) -> Repo? { repos.first { $0.id == id } }
    func update(_ id: String, _ change: (inout Repo) -> Void) {
        if let i = repos.firstIndex(where: { $0.id == id }) { change(&repos[i]) }
    }
    private func setStatus(_ id: String, _ s: String) { update(id) { $0.status = .working(s) } }

    func included(_ r: Repo) -> Bool {
        if r.notYours { return false }
        if r.olderThan != nil { return r.includeOverride ?? false }
        return r.includeOverride ?? (pushOnly || (!r.info.isClean && r.info.latestBackup == nil))
    }
    func setIncluded(_ id: String, _ on: Bool) { update(id) { $0.includeOverride = on } }

    var failed: [Repo] { repos.filter(\.status.pushFailed) }

    var visibleRepos: [Repo] {
        let q = search.trimmingCharacters(in: .whitespaces)
        var list = repos.filter { r in
            (q.isEmpty || r.name.localizedCaseInsensitiveContains(q) || r.id.localizedCaseInsensitiveContains(q)) && matches(r, filter)
        }
        switch sort {
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .status: list.sort { rank($0) != rank($1) ? rank($0) < rank($1) : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .lastCommit: list.sort { ($0.info.lastCommit ?? .distantPast) > ($1.info.lastCommit ?? .distantPast) }
        }
        return list
    }

    func count(_ f: RepoFilter) -> Int { repos.filter { matches($0, f) }.count }

    private func matches(_ r: Repo, _ f: RepoFilter) -> Bool {
        switch f {
        case .all: true
        case .needsCleaning: r.status == .ready && !r.info.isClean && !r.notYours && r.olderThan == nil
        case .problems: r.needsYou
        case .done: { if case .done = r.status { true } else if case .skipped = r.status { true } else { false } }()
        case .notYours: r.notYours
        case .older: r.olderThan != nil
        case .profile(let id): (Profile.resolve(r.id, in: profiles, defaultID: defaultProfileID, override: r.profileOverride) ?? defaultProfile).id == id
        }
    }

    /// Status order: what needs you first, then what's ready, then what's finished.
    private func rank(_ r: Repo) -> Int {
        if r.needsYou { return 0 }
        if r.status.isWorking || r.status == .inspecting { return 1 }
        if r.notYours || r.olderThan != nil { return 4 }
        if case .done = r.status { return 3 }
        return r.info.isClean ? 3 : 2
    }
    var runnable: Int { repos.filter { job(for: $0) != nil }.count }

    var subtitle: String {
        if let scanning { return scanning }
        // One operation outside a run (undo, restore, hook, scheduled clean) has no count: name its step instead.
        if running, total == 0 {
            for r in repos { if case .working(let step) = r.status { return "\(r.name): \(step)" } }
            return String(localized: "Working…")
        }
        if running {
            return stopRequested ? String(localized: "Working on \(min(done + 1, total)) of \(total), stopping after this one")
                                 : String(localized: "Working on \(min(done + 1, total)) of \(total)")
        }
        if repos.isEmpty { return String(localized: "No repositories") }
        return String(localized: "\(plural(repos.count, "repository", "repositories")), \(runnable) ready")
    }

    // MARK: Launch and setup

    @ObservationIgnored private var launched = Latch()

    /// Runs once per session: the main window's .task reruns each time the window reopens (menu bar mode).
    func launch() async {
        guard launched.open() else { return }
        // Unstructured, so closing the window (which cancels its .task) can't cut launch short.
        await Task { await start() }.value
    }

    private func start() async {
        await loadProfiles()
        let entries = read([Lossy<SavedRepo>].self, from: "repos.json") ?? []
        let saved = entries.compactMap(\.value)
        if saved.count < entries.count {
            keepUnreadable("repos.json", move: false, plural(entries.count - saved.count, "entry couldn't be read", "entries couldn't be read"))
        }
        let fm = FileManager.default
        for s in saved {
            // On a drive that isn't connected (/Volumes/<name> missing): kept, not removed.
            let parts = s.path.split(separator: "/")
            if !fm.fileExists(atPath: s.path), parts.count > 1, parts[0] == "Volumes", !fm.fileExists(atPath: "/Volumes/\(parts[1])") {
                if !offline.contains(where: { $0.path == s.path }) { offline.append(s) }
                append("Drive not connected, kept in the list for when it is: \(s.path)\n"); continue
            }
            guard fm.fileExists(atPath: s.path) else {
                append("Removed from the list, folder no longer exists: \(s.path)\n"); continue
            }
            // A folder opened at launch (Dock, open -a, Finder service) may already be in the list: it still gets its saved choices.
            if !repos.contains(where: { $0.id == s.path }) { repos.append(Repo(id: s.path)) }
            update(s.path) { r in
                r.includeOverride = s.include; r.dirtyAction = s.dirtyAction; r.profileOverride = s.profile
                r.scope = s.scope ?? Scope(); r.method = s.method ?? .rewrite; r.autoCleanOverride = s.autoClean; r.hookOverride = s.hook
                if s.trashAfterPush == true { r.trashAfterPush = true }
            }
        }
        lastSaved = saved.filter { s in repos.contains { $0.id == s.path } || offline.contains(s) }
        // Unreadable entries were copied aside above: one write drops them, so the copy and alert don't repeat every launch.
        if saved.count < entries.count { lastSaved = [] }
        loaded = true
        saveRepos(); saveProfiles()
        selection = selection ?? repos.first?.id
        await checkSetup(showIfNeeded: true)
        await connectGitHub()
        await restoreLiftedProtection()
        startLinkMonitor()
        await refreshAIList()
        startWatcher()
        await inspectAll(repos.map(\.id))
        await checkForUpdatesIfDue()
        // A long menu-bar session still gets the daily checks; each is rate-limited to once a day, so an hourly look is enough.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self else { return }
                await self.refreshAIList()
                await self.checkForUpdatesIfDue()
            }
        }
    }

    private func checkForUpdatesIfDue() async {
        if autoUpdate, checkIsDue(last: UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date) {
            await checkForUpdates(userInitiated: false)
        }
    }

    /// Reads each repo and asks its remote whether this Mac may push, then sorts out duplicate copies.
    func inspectAll(_ ids: [String]) async {
        await forEach(ids) { await self.inspect($0) }
        await markDuplicates()
        await forEach(ids) { await self.loadGitHubInfo([$0]) }
    }

    /// Runs `body` for each id, a few at a time: each one mostly waits on git or the network.
    private func forEach(_ ids: [String], width: Int = 5, _ body: @escaping @Sendable @MainActor (String) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var next = ids.makeIterator()
            for _ in 0..<width { if let id = next.next() { group.addTask { await body(id) } } }
            for await _ in group { if let id = next.next() { group.addTask { await body(id) } } }
        }
    }

    private func probe(_ id: String) async {
        guard let r = repo(id), !r.info.origin.isEmpty else { return }
        let access = await engine(for: id).writeAccess(id)
        // A probe that can't decide (timeout, network) never clears a known Not Yours.
        update(id) { $0.probed = true; if access != .unknown || $0.access != .no { $0.access = access } }
        if access == .no { append("\(r.name): \(redact(r.info.origin)) does not accept pushes from you, so it is marked Not Yours.\n") }
    }

    /// Copies sharing a remote: any copy behind it is marked older than one that isn't.
    private func markDuplicates() async {
        // Everything slow happens first and the old marks stay in place meanwhile: clearing them up front would let a run or
        // auto-clean treat a copy that is behind as live while the network checks are still going.
        let run = duplicateRuns.begin()
        let engines = Dictionary(uniqueKeysWithValues: repos.map { ($0.id, engine(for: $0.id)) })
        let older = await behindCopies(repos.map { ($0.id, $0.info.origin) }) { id in await engines[id]?.staleness(id, online: true) != nil }
        guard duplicateRuns.isCurrent(run) else { return }   // a newer check supersedes this one
        // One step, no await: the whole new assignment replaces the old.
        let marks = marksWithLiveCopy(older, existing: Set(repos.map(\.id)))
        for id in repos.map(\.id) where repo(id)?.olderThan != marks[id] { update(id) { $0.olderThan = marks[id] } }
    }

    /// A copy that was marked older than `id` is no longer behind anything once `id` leaves the list.
    private func forgetMarks(pointingTo id: String) {
        for i in repos.indices where repos[i].olderThan == id { repos[i].olderThan = nil }
    }
    private var duplicateRuns = LatestWins()

    /// Copies among scan results and the list that share a remote, from local refs only: scanned repos are untrusted.
    private func olderCopies(_ found: [Candidate]) async -> [String: String] {
        let engines = Dictionary((found.map(\.id) + repos.map(\.id)).map { ($0, engine(for: $0)) }, uniquingKeysWith: { a, _ in a })
        return await behindCopies(found.map { ($0.id, $0.info.origin) } + repos.map { ($0.id, $0.info.origin) }) { id in
            await engines[id]?.staleness(id, online: false) != nil
        }
    }

    /// Why a clean can't run its safety copy right now, or nil.
    var backupProblem: String? { backupsEnabled ? engine.backupProblem : nil }

    func checkSetup(showIfNeeded: Bool = false) async {
        setupItems = await engine.setup().map { item in
            guard item.kind == .backups, !backupsEnabled else { return item }
            return SetupItem(id: item.id, kind: item.kind, title: item.title, detail: String(localized: "Off. Each clean keeps a local undo point for 7 days instead."), ok: true)
        }
        if showIfNeeded, setupItems.contains(where: { !$0.ok }) { showSetup = true }
    }

    func installCommandLineTools() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["--install"]
        do { try p.run() } catch {
            alert(String(localized: "Couldn't start the installer"), String(localized: "\(message(error))\n\nRun \("xcode-select --install") in Terminal instead."))
        }
    }

    func chooseBackupFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = String(localized: "Use Folder")
        p.message = String(localized: "Choose where RepoZest saves a backup of each repository before rewriting it.")
        guard p.runModal() == .OK, let url = p.url else { return }
        backupFolder = url.path
        Task { await checkSetup(); refresh() }
    }

    // MARK: Adding repositories

    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = String(localized: "Add")
        if p.runModal() == .OK { add(p.urls) }
    }

    func add(_ urls: [URL], trashAfterPush: Bool = false) {
        Task {
            var added: [String] = []
            for url in urls {
                guard let root = await engine.root(of: url.path) else { alert(String(localized: "Not a Git repository"), url.path); continue }
                if !repos.contains(where: { $0.id == root }) {
                    var r = Repo(id: root); r.trashAfterPush = trashAfterPush
                    repos.append(r); added.append(root)
                    offline.removeAll { $0.path == root }   // the live entry replaces a kept one from a disconnected drive
                }
                if selection == nil { selection = root }
            }
            await inspectAll(added)
        }
    }

    func inspect(_ id: String) async {
        guard repo(id)?.status.isWorking != true else { return }   // a run is changing it; it re-reads when done
        do {
            let e = engine(for: id)
            // Changes set aside by a run that was cut short come back; a live run's stay aside (start sets running before any setAside).
            var held: String?
            if !running {
                do { if try await e.recoverAside(id) { append("\((id as NSString).lastPathComponent): your uncommitted changes from a clean that was cut short are back.\n") } }
                catch { held = message(error); append("ERROR: \(message(error))\n") }
            }
            let info = try await e.inspect(id)
            let undo = await e.undoPoint(id)?.date, hook = await e.hookState(id)
            update(id) {
                $0.info = info; $0.undoDate = undo; $0.hook = hook
                // A hook put in by hand, before or outside the every-repository setting, is this repository's own choice.
                if hook == .installed, $0.hookOverride == nil, !hookAll { $0.hookOverride = true }
            }
            // Asked before the repository leaves .inspecting, so nothing runs on or hooks someone else's project.
            if repo(id)?.probed == false { await probe(id) }
            update(id) {
                if let held { $0.status = .error(held) } else if $0.status == .inspecting { $0.status = .ready }
            }
            await applyHook(id)
        } catch {
            append("ERROR: \((id as NSString).lastPathComponent): \(message(error))\n")
            update(id) { if !$0.status.isWorking { $0.status = .error(message(error)) } }
        }
    }

    func refresh() {
        guard !running else { return }
        Task {
            await forEach(repos.map(\.id)) { id in
                guard !self.running else { return }   // a run started mid-refresh: leave its repositories alone
                self.update(id) { $0.status = .inspecting; $0.verification = nil }
                await self.inspect(id)
            }
        }
    }

    func refreshAll() {
        guard !running else { return }
        Task {
            for r in repos { update(r.id) { $0.status = .inspecting; $0.verification = nil; $0.probed = false } }
            await inspectAll(repos.map(\.id))
        }
    }

    /// "This is me": the address joins the repo's profile, and every repo is re-read.
    func claim(_ email: String, in repoID: String) {
        var p = profile(forPath: repoID)
        guard Rules.isAddress(email), !p.rules(extraAI: allAI).isMine(email) else { return }
        p.aliases.append(email)
        updateProfile(p)
    }

    /// Clones made only to be cleaned go to the Trash once their verified clean history is on GitHub. Any backup stays.
    func trashPushedClones(_ ids: [String]) {
        for id in ids {
            guard let r = repo(id), r.trashAfterPush, r.status == .done(RepoStatus.pushed), r.cleanVerified, !r.info.dirty else { continue }
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: id), resultingItemURL: nil)
                repos.removeAll { $0.id == id }
                forgetMarks(pointingTo: id)
                if selection == id { selection = repos.first?.id }
                append("\(r.name): cleaned and pushed, so the local copy was moved to the Trash.\n")
            } catch { append("\(r.name): couldn't move the local copy to the Trash: \(message(error))\n") }
        }
    }

    func remove(_ id: String) {
        guard !running else { return }
        repos.removeAll { $0.id == id }
        forgetMarks(pointingTo: id)
        offline.removeAll { $0.path == id }
        if selection == id { selection = repos.first?.id }
    }

    func scan() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = String(localized: "Scan")
        p.message = String(localized: "Choose a folder to search for repositories that still need cleaning.")
        p.showsHiddenFiles = scanHidden
        let box = NSButton(checkboxWithTitle: String(localized: "Include hidden folders (like ~/.claude)"), target: nil, action: nil)
        box.state = scanHidden ? .on : .off
        box.sizeToFit()
        let accessory = NSView(frame: box.frame.insetBy(dx: -12, dy: -8))
        box.setFrameOrigin(NSPoint(x: 12, y: 8))
        accessory.addSubview(box)
        p.accessoryView = accessory
        p.isAccessoryViewDisclosed = true
        guard p.runModal() == .OK, let base = p.url else { return }
        scanHidden = box.state == .on
        let hidden = scanHidden
        scanning = String(localized: "Finding repositories…")
        Task {
            let paths = await Engine.findReposInBackground(under: base, hidden: hidden)
            // Shared by the checks running a few at a time; results keep the order the paths were found in.
            @MainActor final class Tally { var found: [Int: Candidate] = [:], seen: Set<String> = [], checked = 0, notMine = 0, failed = 0 }
            let tally = Tally(), order = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            await forEach(paths) { path in
                tally.checked += 1
                self.scanning = String(localized: "Checking \(tally.checked) of \(paths.count)…")
                let root = await self.engine.root(of: path) ?? path
                guard !self.repos.contains(where: { $0.id == root }), tally.seen.insert(root).inserted else { return }
                let profile = self.profile(forPath: root)
                let info: Inspection
                do { info = try await self.engine(for: root).inspect(root, withStatus: false) } catch {
                    tally.failed += 1
                    self.append("Couldn't check \(root): \(self.message(error))\n")
                    return
                }
                guard !info.isClean else { return }
                // A repo with none of your commits is someone else's project or a tool install: never offer to rewrite it.
                if profile.identity.isSet, !info.analysis.hasYours { tally.notMine += 1; return }
                // Shared history (often someone else's project you committed to) starts unticked.
                tally.found[order[path] ?? 0] = Candidate(id: root, info: info, pick: info.analysis.kept == 0)
            }
            var found = tally.found.sorted { $0.key < $1.key }.map(\.value)
            let notMine = tally.notMine
            scanFailed = tally.failed
            let older = await olderCopies(found)
            for i in found.indices { if let live = older[found[i].id] { found[i].olderThan = live; found[i].pick = false } }
            append("Scanned \(base.path): \(paths.count) found, \(found.count) need cleaning, \(notMine) with none of your commits left out"
                   + (tally.failed > 0 ? ", \(tally.failed) couldn't be checked (see above).\n" : ".\n"))
            scanning = nil
            candidates = found
            showScan = true
        }
    }

    func addCandidates() {
        let picked = candidates.filter { c in c.pick && !repos.contains { $0.id == c.id } }
        repos += picked.map { Repo(id: $0.id) }
        offline.removeAll { o in picked.contains { $0.id == o.path } }
        if selection == nil { selection = picked.first?.id }
        showScan = false
        Task { await inspectAll(picked.map(\.id)) }   // full check, now that the user chose them
    }

    // MARK: Running

    func job(for r: Repo, forced: Bool = false) -> Job? {
        guard !r.notYours, forced || included(r), r.status != .inspecting else { return nil }
        return pushOnly ? .push : cleanJob(for: r)
    }

    func cleanJob(for r: Repo) -> Job? {
        guard r.info.dirty else { return .clean(commit: false) }
        switch r.dirtyAction {
        case .skip: return nil
        case .stash: return .clean(commit: false)
        case .asIs: return .asIs
        case .commit: return .clean(commit: true)
        }
    }

    func run(only ids: [String]? = nil, job forcedJob: Job? = nil, confirm: Bool? = nil) {
        guard !running else { return }
        let asked = ids.map { ids in repos.filter { ids.contains($0.id) } } ?? repos
        let targets = asked.filter { $0.status != .inspecting }
        // Still being checked, so not run: say which, rather than finishing as if they were done.
        let left = asked.filter { $0.status == .inspecting && !$0.notYours && (ids != nil || $0.includeOverride ?? ($0.olderThan == nil)) }
        if !left.isEmpty {
            alert(String(localized: "Some repositories are still being checked"),
                  String(localized: "Left out of this run: \(Self.firstFew(left.map(\.name))). Run again when the check finishes."))
        }
        let jobs = targets.compactMap { r in (forcedJob ?? job(for: r, forced: ids != nil)).map { (r.id, $0) } }
        guard !jobs.isEmpty else { return }
        let run = PendingRun(jobs: jobs.map { (repo: $0.0, job: $0.1) })
        if run.cleans {
            let unset = jobs.filter { if case .clean = $0.1 { !profile(forPath: $0.0).identity.isSet } else { false } }
            if let first = unset.first {
                alert(String(localized: "Set a name and email first"), String(localized: "The \(profile(forPath: first.0).label) profile, used by \((first.0 as NSString).lastPathComponent), has no Git identity. Set it in Settings > Profiles."))
                return
            }
            if let problem = backupProblem { alert(String(localized: "Backups aren't available"), problem); return }
        }
        let shared = jobs.contains { id, job in
            switch job {
            case .takeRemote, .combine: false
            default: repo(id).map { $0.method == .rewrite && othersHaveCopies($0) } ?? false
            }
        }
        if confirm.map({ !$0 }) ?? (autoPush && !shared) { start(run, push: true) } else { pendingRun = run }
    }

    /// Runs every job without stopping to ask: the confirmation sheet already showed what will happen.
    func start(_ run: PendingRun, push: Bool) {
        // Something else (a scheduled clean) may have started while the sheet was open: say so and keep the sheet.
        guard !running else { alert(String(localized: "RepoZest is busy"), String(localized: "Another task is running. Try again when it finishes.")); return }
        // A scan finishing mid-run would tick findings nobody has seen, and the clean would remove them.
        if run.cleans, run.jobs.contains(where: { secretsScanning.contains($0.repo) }) {
            alert(String(localized: "Still scanning for secrets"), String(localized: "Wait for the scan to finish and review what it found, then run again."))
            return
        }
        pendingRun = nil
        running = true; stopRequested = false; done = 0; total = run.jobs.count
        Task {
            var ran: [String] = []
            report = [:]
            // Settings and profiles as they were when the run was confirmed: changes made mid-run apply to the next run.
            let backups = backupsEnabled
            var setups: [String: (engine: Engine, profile: Profile)] = [:]
            for (id, _) in run.jobs where setups[id] == nil { setups[id] = (engine(for: id), profile(forPath: id)) }
            for (id, job) in run.jobs {
                if stopRequested { break }
                let started = Date()
                await process(id, job, push: push, engine: setups[id]?.engine ?? engine(for: id), profile: setups[id]?.profile ?? profile(forPath: id), backups: backups)
                report[id]?.started = started
                report[id]?.finished = Date()
                ran.append(id)
                done += 1
            }
            running = false; stopRequested = false; total = 0   // zero: no run, so Stop and the count are off for solo work
            lastRun = ran.compactMap { id in
                repo(id).map { r in
                    var result = report[id] ?? RunResult(id: id, status: r.status)
                    result = RunResult(id: id, status: r.status, before: result.before, verification: result.verification, backup: result.backup,
                                       secretsRemoved: result.secretsRemoved, started: result.started, finished: result.finished)
                    return result
                }
            }
            trashPushedClones(ran)
            if ran.count > 1 { showResults = true }
            finished()
        }
    }

    func stop() { stopRequested = true }

    #if DEBUG
    func debugResults() {
        lastRun = repos.enumerated().map { i, r in
            RunResult(id: r.id, status: [RepoStatus.done(RepoStatus.pushed), .remoteAhead(.behind, ["main"]), .skipped(String(localized: "Cleaned, not pushed"))][i % 3])
        }
        for r in lastRun { update(r.id) { $0.status = r.status } }
        showResults = true
    }
    #endif
    func cleanNow(_ id: String) { if let r = repo(id), let j = cleanJob(for: r) { run(only: [id], job: j) } }
    func pushNow(_ id: String) { run(only: [id], job: .push) }
    func takeRemote(_ id: String) {
        if case .remoteAhead(.alreadyRewritten, _) = repo(id)?.status {
            if let problem = backupProblem { alert(String(localized: "Backups aren't available"), problem); return }
            guard alert(String(localized: "Use the remote's version of \((id as NSString).lastPathComponent)?"),
                        backupsEnabled
                            ? String(localized: "This copy is backed up first, then its branches are moved to the remote's cleaned history. The files stay the same.")
                            : String(localized: "Backups are off, so only an undo point is saved first (Undo Last Clean restores it). Then its branches are moved to the remote's cleaned history. The files stay the same."),
                        confirm: String(localized: "Use Remote Version")) else { return }
        }
        run(only: [id], job: .takeRemote, confirm: false)
    }
    func combineWithRemote(_ id: String) {
        if let problem = backupProblem { alert(String(localized: "Backups aren't available"), problem); return }
        guard alert(String(localized: "Combine \((id as NSString).lastPathComponent) with the remote?"),
                    backupsEnabled
                        ? String(localized: "This copy is backed up first. Then your commits that the remote lacks are replayed on top of the remote's, branch by branch, so neither side loses work. If the same lines changed in both places, that branch is put back as it was and you're told which files. Uncommitted changes are set aside and put back. Nothing is pushed.")
                        : String(localized: "Backups are off, so only an undo point is saved first (Undo Last Clean restores it). Then your commits that the remote lacks are replayed on top of the remote's, branch by branch, so neither side loses work. If the same lines changed in both places, that branch is put back as it was and you're told which files. Uncommitted changes are set aside and put back. Nothing is pushed."),
                    confirm: String(localized: "Combine")) else { return }
        run(only: [id], job: .combine, confirm: false)
    }
    /// The fix offered when extra worktrees stop a backup: lists what can safely go, asks, then moves it to the Trash.
    func removeWorktrees(_ id: String) {
        guard !running else { return }
        let engine = engine(for: id), name = (id as NSString).lastPathComponent
        func kept(_ trees: [Worktree]) -> String {
            trees.prefix(8).map { "\(($0.path as NSString).lastPathComponent): \($0.keep ?? "")" }.joined(separator: "\n")
                + (trees.count > 8 ? "\n" + String(localized: "…and \(trees.count - 8) more (see the console).") : "")
        }
        Task {
            do {
                let trees = try await engine.extraWorktrees(id)
                let going = trees.filter { $0.keep == nil }, staying = trees.filter { $0.keep != nil }
                guard !going.isEmpty else {
                    if !trees.isEmpty { alert(String(localized: "No worktree in \(name) can be removed safely"), kept(staying)); return }
                    update(id) { $0.status = .inspecting }; await inspect(id); return
                }
                guard alert(String(localized: "Move \(plural(going.count, "extra worktree", "extra worktrees")) of \(name) to the Trash?"),
                            String(localized: "Branches and commits stay in \(name). Each folder goes to the Trash with everything in it, ignored files such as build output included.")
                            + "\n\n" + going.prefix(8).map(\.path).joined(separator: "\n") + (going.count > 8 ? "\n" + String(localized: "…and \(going.count - 8) more.") : "")
                            + (staying.isEmpty ? "" : "\n\n" + String(localized: "These stay, so the backup will still be refused until you deal with them:\n\(kept(staying))")),
                            confirm: String(localized: "Move to Trash"), destructive: true) else { return }
                // The alert spins the run loop, so a scheduled clean may have started while it was open.
                guard !running else { alert(String(localized: "RepoZest is busy"), String(localized: "Another task is running. Try again when it finishes.")); return }
                running = true
                setStatus(id, String(localized: "Removing extra worktrees"))
                defer { running = false }
                let result = try await engine.removeExtraWorktrees(id)
                for tree in result.removed { append("Moved to the Trash: \(tree.path)\n") }
                append("Moved \(plural(result.removed.count, "worktree", "worktrees", english: true)) to the Trash.\n")
                update(id) { $0.status = result.kept.isEmpty ? .inspecting : .error(Engine.extraWorktreesProblem) }
                if result.kept.isEmpty { await inspect(id) }
            } catch {
                append("ERROR: \(message(error))\n")
                update(id) { $0.status = .error(message(error)) }
            }
        }
    }

    func openInTerminal(_ id: String) {
        NSWorkspace.shared.open([URL(fileURLWithPath: id)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
    func retryFailed() { run(only: failed.map(\.id), job: .push) }

    /// Details for the run report, filled in as each repo runs.
    @ObservationIgnored private var report: [String: RunResult] = [:]
    /// "Wi-Fi", "Ethernet", or nil: the link backups to a network folder travel over.
    var link: String?
    /// How far the backup in progress has got, 0 to 1, per repository: drives the meter in the status card.
    var backupFraction: [String: Double] = [:]

    /// A safety copy before history changes: the backup folder when backups are on, and always a local undo point.
    func safetyCopy(_ id: String, _ engine: Engine, backups: Bool) async throws {
        if backups {
            setStatus(id, String(localized: "Backing up"))
            let total = await Engine.backupSize(id)
            let started = Date()
            let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            // Progress from the growing archive: bytes written so far, and the time left at the speed so far.
            let progress = Task { [weak self] in
                var writing = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let done = await engine.backupProgress(id)
                    guard let self, !Task.isCancelled else { continue }
                    guard let done else {
                        // The archive is written; what remains is reading it back to check it.
                        if writing { writing = false; backupFraction[id] = nil; setStatus(id, String(localized: "Checking the backup")) }
                        continue
                    }
                    writing = true
                    backupFraction[id] = total > 0 ? min(1, Double(done) / Double(total)) : nil
                    guard done > 0 else { continue }
                    let rate = Double(done) / Date().timeIntervalSince(started)
                    let left = max(0, Double(total - done)) / max(rate, 1)
                    setStatus(id, String(localized: "Backing up: \(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of \(totalText). Time left: \(roughDuration(left))"))
                }
            }
            defer { progress.cancel(); backupFraction[id] = nil }
            report[id]?.backup = try await engine.backup(id)
            recordBackupSpeed(bytes: total, seconds: Date().timeIntervalSince(started))
        }
        setStatus(id, String(localized: "Saving an undo point"))
        try await engine.saveUndo(id)
        update(id) { $0.undoDate = Date() }
    }

    private func process(_ id: String, _ job: Job, push: Bool, engine: Engine, profile: Profile, backups: Bool) async {
        let name = (id as NSString).lastPathComponent
        append("\n===== \(name) (\(profile.label): \(profile.identity.line)) =====\n")
        // A push alone changes no history, so it keeps what the last clean verified.
        update(id) { if case .push = job {} else { $0.verification = nil }; $0.largeFiles = [] }
        report[id] = RunResult(id: id, status: .ready, before: repo(id)?.info.analysis ?? Analysis())
        let force = RunSafety.forces(.init(step: .push, mailmap: repo(id)?.method == .mailmap))
        do {
            if repo(id)?.notYours == true { throw Failure(String(localized: "The remote doesn't accept pushes from you, so RepoZest leaves this repository alone.")) }
            switch job {
            case .takeRemote:
                setStatus(id, String(localized: "Checking the remote"))
                // The check is expected to report the gap here; only a reset to a cleaned remote needs a safety copy first.
                do { try await engine.checkRemoteNotAhead(id) } catch let gap as RemoteAhead {
                    if gap.gap == .alreadyRewritten { try await safetyCopy(id, engine, backups: backups) }
                }
                setStatus(id, String(localized: "Updating from the remote")); try await engine.takeRemote(id)
                let info = try await engine.inspect(id)
                update(id) { $0.info = info; $0.includeOverride = nil; $0.status = .ready }
                append("This copy now matches the remote.\n")
                return
            case .combine:
                try await safetyCopy(id, engine, backups: backups)
                setStatus(id, String(localized: "Combining with the remote"))
                let combined = try await engine.combineWithRemote(id)
                let info = try await engine.inspect(id)
                update(id) { $0.info = info; $0.includeOverride = nil; $0.status = .ready }
                append(combined.isEmpty ? "Nothing needed combining.\n"
                       : "\(combined.joined(separator: ", ")) now \(combined.count == 1 ? "holds" : "hold") the remote's commits and yours. Clean to push.\n")
                return
            case .push: break
            case .asIs:
                try await checkRemote(id, engine)
            case .clean(let commit):
                // Held from setting changes aside to putting them back, so another process's check can't take them mid-run.
                let lock = try await engine.holdRewrite(id)
                defer { lock.release() }
                let aside = repo(id)?.dirtyAction == .stash && repo(id)?.info.dirty == true
                if aside { setStatus(id, String(localized: "Setting your changes aside")); _ = try await engine.setAside(id) }
                do {
                try await checkRemote(id, engine)
                if commit { setStatus(id, String(localized: "Committing changes")); try await engine.commitAll(id) }
                if repo(id)?.method == .mailmap {
                    setStatus(id, String(localized: "Writing .mailmap"))
                    let n = try await engine.writeMailmap(id)
                    append(n == 0 ? ".mailmap already credits every address.\n" : "Added \(plural(n, "line", "lines", english: true)) to .mailmap and committed it.\n")
                } else {
                    try await safetyCopy(id, engine, backups: backups)
                    setStatus(id, String(localized: "Rewriting history")); try await engine.rewrite(id)
                    if let r = repo(id), let found = r.secrets {
                        let chosen = found.filter { r.removeSecrets.contains($0.id) }
                        if !chosen.isEmpty {
                            setStatus(id, String(localized: "Removing secrets"))
                            if let warning = try await engine.removeSecrets(id, chosen) { append("WARNING: \(warning)\n") }
                            report[id]?.secretsRemoved = chosen.count
                            update(id) { $0.secrets = nil; $0.removeSecrets = [] }
                        }
                    }
                    if profile.signCommits {
                        if await engine.canSign(id) { setStatus(id, String(localized: "Signing commits")); try await engine.resign(id) }
                        else { append("Not signed: this repository has no signing key (git config user.signingkey).\n") }
                    }
                    setStatus(id, String(localized: "Verifying"))
                    let a = try await engine.inspect(id).analysis
                    let v = Verification(trailers: a.trailers, toClaim: a.toClaim, kept: a.kept, footers: a.footers)
                    update(id) { $0.verification = v }
                    report[id]?.verification = v
                    append("Verified: \(v.trailers) AI co-author trailers and \(v.footers) AI footer lines remain, \(v.toClaim) commits still not yours, \(v.kept) other contributors kept.\n")
                    guard v.ok else { throw Failure(String(localized: "Verification failed, so nothing was pushed. Undo Last Clean puts it back.")) }
                }
                if profile.setRepoEmail { try await engine.setLocalIdentity(id) }
                } catch {
                    if aside {
                        // The card shows this one error, so it must also say where the set-aside changes are.
                        do { try await engine.putBack(id) } catch let back {
                            append("ERROR: \(message(back))\n")
                            throw Failure("\(message(error))\n\(message(back))")
                        }
                    }
                    throw error
                }
                if aside { setStatus(id, String(localized: "Putting your changes back")); try await engine.putBack(id); append("Your uncommitted changes are back.\n") }
            }
            let info = try await engine.inspect(id)
            update(id) { $0.info = info; $0.includeOverride = nil }
            let (local, unpushed) = if case .clean = job {
                force ? (String(localized: "Cleaned on this Mac"), String(localized: "Cleaned, not pushed"))
                      : (String(localized: "Credited with .mailmap on this Mac"), String(localized: "Credited with .mailmap, not pushed"))
            } else {
                (String(localized: "Left as is on this Mac"), RepoStatus.leftUnpushed)
            }
            guard !info.origin.isEmpty else { update(id) { $0.status = .done(local) }; return }
            guard push else { update(id) { $0.status = .skipped(unpushed) }; return }
            setStatus(id, String(localized: "Checking file sizes"))
            let big = try await engine.largeFiles(id)
            if !big.isEmpty {
                append("Not pushed: \(big.map { "\($0.path) (\($0.bytes / 1_048_576) MB)" }.joined(separator: ", ")) exceed GitHub's 100 MB limit.\n")
                update(id) { $0.largeFiles = big; $0.status = .tooLarge }
                return
            }
            let done = if case .clean = job {
                force ? RepoStatus.pushed : String(localized: "Credited with .mailmap and pushed")
            } else {
                force && repo(id)?.cleanVerified == true ? RepoStatus.pushed : RepoStatus.pushedAsIs
            }
            try await self.push(id, engine, force: force, done: done)
        } catch let gap as RemoteAhead {
            append("STOPPED: \(message(gap))\n")
            update(id) { $0.status = .remoteAhead(gap.gap, gap.branches) }
        } catch {
            append("ERROR: \(message(error))\n")
            update(id) { $0.status = .error(message(error)) }
            // Re-read so changes that appeared mid-run show up, with the Uncommitted changes choices.
            await inspect(id)
        }
    }

    /// Refuses to push over remote commits, except that newer commits on a clean tree are pulled in first.
    private func checkRemote(_ id: String, _ engine: Engine) async throws {
        setStatus(id, String(localized: "Checking the remote"))
        do { try await engine.checkRemoteNotAhead(id) }
        catch let gap as RemoteAhead where gap.gap == .behind && repo(id)?.info.dirty == false {
            setStatus(id, String(localized: "Catching up with the remote"))
            try await engine.takeRemote(id)
            append("Caught up with the remote: \(gap.branches.joined(separator: ", ")) fast-forwarded.\n")
            try await engine.checkRemoteNotAhead(id)
        }
    }

    private func push(_ id: String, _ engine: Engine, force: Bool = true, done: String) async throws {
        setStatus(id, String(localized: "Pushing"))
        let result = try await engine.push(id, force: force)
        update(id) {
            $0.status = switch result {
            case .ok: .done(done)
            case .tooLarge: .tooLarge
            case .protected: .protected
            case .auth: .auth
            case .failed(let m): .failed(m)
            }
        }
    }

    func stripAndRetry(_ id: String) {
        // Not Yours repositories are never rewritten or pushed, and only a push that failed on size gets stripped.
        guard !running, let r = repo(id), !r.notYours, r.status == .tooLarge else { return }
        if let problem = backupProblem { alert(String(localized: "Backups aren't available"), problem); return }
        guard alert(String(localized: "Strip large files from \(r.name)?"),
                    backupsEnabled
                        ? String(localized: "RepoZest backs it up first, then removes every file over 95 MB from its entire history and pushes again. Only the backup can bring those files back.")
                        : String(localized: "Backups are off, so only an undo point is saved first. RepoZest then removes every file over 95 MB from its entire history and pushes again. Undo Last Clean can bring those files back for 7 days. After that they are gone."),
                    confirm: String(localized: "Strip and Push"), destructive: true) else { return }
        // The alert spins the run loop, so a scheduled clean may have started while it was open.
        guard !running else { alert(String(localized: "RepoZest is busy"), String(localized: "Another task is running. Try again when it finishes.")); return }
        let engine = engine(for: id)
        running = true   // one repository, no count: Stop stays off, as for other single operations
        Task {
            do {
                try await safetyCopy(id, engine, backups: backupsEnabled)
                setStatus(id, String(localized: "Stripping files over 95 MB")); try await engine.stripBigFiles(id)
                let info = try await engine.inspect(id)
                update(id) { $0.info = info }
                try await push(id, engine, done: repo(id)?.cleanVerified == true ? RepoStatus.pushed : RepoStatus.pushedAsIs)
                trashPushedClones([id])
            } catch {
                append("ERROR: \(message(error))\n")
                update(id) { $0.status = .error(message(error)) }
            }
            running = false
            finished()
        }
    }

    private func finished() {
        let n = failed.count
        updateBadge()
        if !NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
            let needs = lastRun.filter { r in repo(r.id)?.needsYou ?? false }.count
            let outcome = needs > 0 ? plural(needs, "repository needs you.", "repositories need you.")
                : n > 0 ? plural(n, "push failed.", "pushes failed.") : String(localized: "All done.")
            notify(String(localized: "RepoZest run finished"), plural(lastRun.count, "repository ran.", "repositories ran.") + "\n" + outcome)
        }
        append("\nRun finished. \(n == 0 ? "No failed pushes." : "\(plural(n, "push", "pushes", english: true)) failed.")\n")
    }

    // MARK: Finder and alerts

    func reveal(_ id: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)]) }
    func openRemote(_ id: String) { if let url = repo(id).flatMap({ webURL($0.info.origin) }) { NSWorkspace.shared.open(url) } }

    func message(_ e: Error) -> String { (e as? Failure)?.message ?? e.localizedDescription }

    @discardableResult
    func alert(_ title: String, _ text: String, confirm: String? = nil, destructive: Bool = false) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = destructive ? .warning : .informational
        if let confirm {
            a.addButton(withTitle: confirm).hasDestructiveAction = destructive
            a.addButton(withTitle: String(localized: "Cancel"))
        } else {
            a.addButton(withTitle: String(localized: "OK"))
            a.addButton(withTitle: String(localized: "Copy Message"))
        }
        let answer = a.runModal()
        if confirm == nil, answer == .alertSecondButtonReturn { copyText("\(title)\n\n\(text)") }
        return answer == .alertFirstButtonReturn
    }
}

/// Puts text on the clipboard.
func copyText(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

