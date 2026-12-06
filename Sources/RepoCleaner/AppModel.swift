import AppKit
import RepoCleanerCore
import SwiftUI

enum DirtyAction: String, CaseIterable, Identifiable {
    case skip, asIs, commit
    var id: Self { self }
    var title: String {
        switch self {
        case .skip: "Skip this repository"
        case .asIs: "Force-push as is, without cleaning"
        case .commit: "Commit everything, then clean"
        }
    }
}

enum RepoStatus: Equatable {
    case inspecting, ready, working(String), done(String), skipped(String)
    case tooLarge, protected, auth, failed(String)   // push failures: retryable
    case remoteAhead(RemoteGap, [String])            // origin has commits this copy lacks; never pushed over
    case error(String)                               // anything else: a retry never pushes these
    var pushFailed: Bool { switch self { case .tooLarge, .protected, .auth, .failed: true; default: false } }
    var isWorking: Bool { if case .working = self { true } else { false } }
}

struct Verification: Equatable {
    var trailers: Int, toClaim: Int, kept: Int
    var ok: Bool { trailers == 0 && toClaim == 0 }
}

struct Repo: Identifiable {
    let id: String   // repository root
    var info = Inspection()
    var includeOverride: Bool?
    var dirtyAction = DirtyAction.skip
    var status = RepoStatus.inspecting
    var verification: Verification?
    var name: String { (id as NSString).lastPathComponent }
}

struct Candidate: Identifiable {
    let id: String
    let info: Inspection
    var pick = true
    var name: String { (id as NSString).lastPathComponent }
}

enum Job { case push, asIs, clean(commit: Bool), takeRemote }

@Observable final class AppModel {
    static let shared = AppModel()

    var repos: [Repo] = []
    var selection: Repo.ID?
    var identity = Identity()
    var autoPush = false
    var pushOnly = false
    private(set) var running = false
    private(set) var stopRequested = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var log = ""
    var showConsole = false
    private(set) var scanning: String?
    var candidates: [Candidate] = []
    var showScan = false
    private(set) var setupItems: [SetupItem] = []
    var showSetup = false

    var backupFolder: String { didSet { UserDefaults.standard.set(backupFolder, forKey: "backupFolder") } }
    var aliases: [String] { didSet { UserDefaults.standard.set(aliases, forKey: "aliases") } }
    var extraAI: [String] { didSet { UserDefaults.standard.set(extraAI, forKey: "extraAIPatterns") } }
    var scanHidden: Bool { didSet { UserDefaults.standard.set(scanHidden, forKey: "scanHidden") } }

    @ObservationIgnored private let logSink: AsyncStream<String>.Continuation

    private init() {
        let d = UserDefaults.standard
        backupFolder = d.string(forKey: "backupFolder") ?? ""
        aliases = d.stringArray(forKey: "aliases") ?? []
        extraAI = d.stringArray(forKey: "extraAIPatterns") ?? []
        scanHidden = d.bool(forKey: "scanHidden")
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

    var rules: Rules { Rules(identity: identity, aliases: aliases, extraAI: extraAI) }
    var engine: Engine {
        let sink = logSink
        return Engine(backupBase: backupFolder.isEmpty ? nil : backupFolder, filterRepo: Self.filterRepoPath, rules: rules) { sink.yield($0) }
    }

    // shortcut: the console keeps the last ~300k characters; write a log file if full history is ever needed
    func append(_ s: String) { log += s; if log.utf8.count > 400_000 { log = String(log.suffix(300_000)) } }
    func clearLog() { log = "" }

    // MARK: State

    func repo(_ id: Repo.ID?) -> Repo? { repos.first { $0.id == id } }
    func update(_ id: String, _ change: (inout Repo) -> Void) {
        if let i = repos.firstIndex(where: { $0.id == id }) { change(&repos[i]) }
    }
    private func setStatus(_ id: String, _ s: String) { update(id) { $0.status = .working(s) } }

    func included(_ r: Repo) -> Bool {
        r.includeOverride ?? (pushOnly || (!r.info.isClean && r.info.latestBackup == nil))
    }
    func setIncluded(_ id: String, _ on: Bool) { update(id) { $0.includeOverride = on } }

    var failed: [Repo] { repos.filter(\.status.pushFailed) }
    var runnable: Int { repos.filter { job(for: $0) != nil }.count }

    var subtitle: String {
        if let scanning { return scanning }
        if running { return "Working on \(min(done + 1, total)) of \(total)" + (stopRequested ? ", stopping after this one" : "") }
        if repos.isEmpty { return "No repositories" }
        return "\(plural(repos.count, "repository", "repositories")), \(runnable) ready"
    }

    // MARK: Launch and setup

    func launch() async {
        identity = await Engine.identity()
        await checkSetup(showIfNeeded: true)
    }

    func checkSetup(showIfNeeded: Bool = false) async {
        setupItems = await engine.setup()
        if showIfNeeded, setupItems.contains(where: { !$0.ok }) { showSetup = true }
    }

    func saveIdentity(_ id: Identity) async throws {
        try await Engine.save(id)
        identity = await Engine.identity()
        await checkSetup()
        refresh()
    }

    func installCommandLineTools() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["--install"]
        try? p.run()
    }

    func chooseBackupFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Use Folder"
        p.message = "Choose where RepoCleaner saves a backup of each repository before rewriting it."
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
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    func add(_ urls: [URL]) {
        Task {
            for url in urls {
                guard let root = await engine.root(of: url.path) else { alert("Not a Git repository", url.path); continue }
                if !repos.contains(where: { $0.id == root }) { repos.append(Repo(id: root)) }
                if selection == nil { selection = root }
                await inspect(root)
            }
        }
    }

    func inspect(_ id: String) async {
        do {
            let info = try await engine.inspect(id)
            update(id) { $0.info = info; if $0.status == .inspecting { $0.status = .ready } }
        } catch { update(id) { $0.status = .error(message(error)) } }
    }

    func refresh() {
        guard !running else { return }
        Task {
            identity = await Engine.identity()
            for r in repos {
                update(r.id) { $0.status = .inspecting; $0.verification = nil }
                await inspect(r.id)
            }
        }
    }

    /// "This is me": the address joins your other addresses and every repo is re-read.
    func claim(_ email: String) {
        guard Rules.isAddress(email), !rules.isMine(email) else { return }
        aliases.append(email)
        refresh()
    }

    func remove(_ id: String) {
        guard !running else { return }
        repos.removeAll { $0.id == id }
        if selection == id { selection = repos.first?.id }
    }

    func scan() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = "Scan"
        p.message = "Choose a folder to search for repositories that still need cleaning."
        p.showsHiddenFiles = scanHidden
        let box = NSButton(checkboxWithTitle: "Include hidden folders (like ~/.claude)", target: nil, action: nil)
        box.state = scanHidden ? .on : .off
        box.sizeToFit()
        let accessory = NSView(frame: box.frame.insetBy(dx: -12, dy: -8))
        box.setFrameOrigin(NSPoint(x: 12, y: 8))
        accessory.addSubview(box)
        p.accessoryView = accessory
        p.isAccessoryViewDisclosed = true
        guard p.runModal() == .OK, let base = p.url else { return }
        scanHidden = box.state == .on
        let hidden = scanHidden, engine = engine, identitySet = identity.isSet
        scanning = "Finding repositories…"
        Task {
            let paths = await Engine.findReposInBackground(under: base, hidden: hidden)
            var found: [Candidate] = [], notMine = 0
            // shortcut: checks repos one at a time; parallelize if scans of 100+ repos feel slow
            for (i, path) in paths.enumerated() {
                scanning = "Checking \(i + 1) of \(paths.count)…"
                let root = await engine.root(of: path) ?? path
                guard !repos.contains(where: { $0.id == root }), !found.contains(where: { $0.id == root }),
                      let info = try? await engine.inspect(root, withStatus: false), !info.isClean else { continue }
                // A repo with none of your commits is someone else's project or a tool install: never offer to rewrite it.
                if identitySet, !info.analysis.hasYours { notMine += 1; continue }
                // Shared history (often someone else's project you committed to) starts unticked.
                found.append(Candidate(id: root, info: info, pick: info.analysis.kept == 0))
            }
            append("Scanned \(base.path): \(paths.count) found, \(found.count) need cleaning, \(notMine) with none of your commits left out.\n")
            scanning = nil
            candidates = found
            showScan = true
        }
    }

    func addCandidates() {
        let picked = candidates.filter { c in c.pick && !repos.contains { $0.id == c.id } }
        repos += picked.map { Repo(id: $0.id) }
        if selection == nil { selection = picked.first?.id }
        showScan = false
        Task { for c in picked { await inspect(c.id) } }   // full check, now that the user chose them
    }

    // MARK: Running

    func job(for r: Repo, forced: Bool = false) -> Job? {
        guard forced || included(r), r.status != .inspecting else { return nil }
        return pushOnly ? .push : cleanJob(for: r)
    }

    func cleanJob(for r: Repo) -> Job? {
        guard r.info.dirty else { return .clean(commit: false) }
        switch r.dirtyAction {
        case .skip: return nil
        case .asIs: return .asIs
        case .commit: return .clean(commit: true)
        }
    }

    func run(only ids: [String]? = nil, job forcedJob: Job? = nil, confirm: Bool? = nil) {
        guard !running else { return }
        let targets = ids.map { ids in repos.filter { ids.contains($0.id) } } ?? repos
        let jobs = targets.compactMap { r in (forcedJob ?? job(for: r, forced: ids != nil)).map { (r.id, $0) } }
        guard !jobs.isEmpty else { return }
        if jobs.contains(where: { if case .clean = $0.1 { true } else { false } }) {
            guard identity.isSet else { alert("Set your Git identity first", "Cleaned commits need a name and email. Set them in Settings."); return }
            if let problem = engine.backupProblem { alert("Backups aren't available", problem); return }
        }
        let auto = confirm.map { !$0 } ?? autoPush
        running = true; stopRequested = false; done = 0; total = jobs.count
        Task {
            for (id, job) in jobs {
                if stopRequested { break }
                await process(id, job, auto)
                done += 1
            }
            running = false; stopRequested = false
            finished()
        }
    }

    func stop() { stopRequested = true }
    func cleanNow(_ id: String) { if let r = repo(id), let j = cleanJob(for: r) { run(only: [id], job: j) } }
    func pushNow(_ id: String) { run(only: [id], job: .push) }
    func takeRemote(_ id: String) {
        if case .remoteAhead(.alreadyRewritten, _) = repo(id)?.status {
            if let problem = engine.backupProblem { alert("Backups aren't available", problem); return }
            guard alert("Use the remote's version of \((id as NSString).lastPathComponent)?",
                        "This copy is backed up first, then its branches are moved to the remote's cleaned history. The files stay the same.",
                        confirm: "Use Remote Version") else { return }
        }
        run(only: [id], job: .takeRemote, confirm: false)
    }
    func openInTerminal(_ id: String) {
        NSWorkspace.shared.open([URL(fileURLWithPath: id)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
    func retryFailed() { run(only: failed.map(\.id), job: .push, confirm: false) }

    private func process(_ id: String, _ job: Job, _ auto: Bool) async {
        let engine = engine
        let name = (id as NSString).lastPathComponent
        append("\n===== \(name) =====\n")
        update(id) { $0.verification = nil }
        do {
            switch job {
            case .takeRemote:
                setStatus(id, "Checking the remote")
                // The check is expected to report the gap here; only a reset to a cleaned remote needs a backup first.
                do { try await engine.checkRemoteNotAhead(id) } catch let gap as RemoteAhead {
                    if gap.gap == .alreadyRewritten { setStatus(id, "Backing up"); try await engine.backup(id) }
                }
                setStatus(id, "Updating from the remote"); try await engine.takeRemote(id)
                let info = try await engine.inspect(id)
                update(id) { $0.info = info; $0.includeOverride = nil; $0.status = .ready }
                append("This copy now matches the remote.\n")
                return
            case .push: break
            case .asIs:
                setStatus(id, "Checking the remote"); try await engine.checkRemoteNotAhead(id)
            case .clean(let commit):
                setStatus(id, "Checking the remote"); try await engine.checkRemoteNotAhead(id)
                if commit { setStatus(id, "Committing changes"); try await engine.commitAll(id) }
                setStatus(id, "Backing up"); try await engine.backup(id)
                setStatus(id, "Rewriting history"); try await engine.rewrite(id)
                setStatus(id, "Verifying")
                let a = try await engine.inspect(id).analysis
                let v = Verification(trailers: a.trailers, toClaim: a.toClaim, kept: a.kept)
                update(id) { $0.verification = v }
                append("Verified: \(v.trailers) AI co-author trailers remain, \(v.toClaim) commits still not yours, \(v.kept) other contributors kept.\n")
                guard v.ok else { throw Failure("Verification failed, so nothing was pushed. The backup is safe.") }
            }
            let info = try await engine.inspect(id)
            update(id) { $0.info = info; $0.includeOverride = nil }
            guard !info.origin.isEmpty else { update(id) { $0.status = .done("Cleaned on this Mac") }; return }
            if !auto, !alert("Force-push \(name)?", "This replaces every branch and tag on \(redact(info.origin)) with your local copy.",
                             confirm: "Force-Push", destructive: true) {
                update(id) { $0.status = .skipped("Push skipped") }
                return
            }
            try await push(id, engine)
        } catch let gap as RemoteAhead {
            append("STOPPED: \(message(gap))\n")
            update(id) { $0.status = .remoteAhead(gap.gap, gap.branches) }
        } catch {
            append("ERROR: \(message(error))\n")
            update(id) { $0.status = .error(message(error)) }
        }
    }

    private func push(_ id: String, _ engine: Engine) async throws {
        setStatus(id, "Pushing")
        let result = try await engine.push(id)
        update(id) {
            $0.status = switch result {
            case .ok: .done("Pushed")
            case .tooLarge: .tooLarge
            case .protected: .protected
            case .auth: .auth
            case .failed(let m): .failed(m)
            }
        }
    }

    func stripAndRetry(_ id: String) {
        guard !running, let r = repo(id) else { return }
        if let problem = engine.backupProblem { alert("Backups aren't available", problem); return }
        guard alert("Strip large files from \(r.name)?",
                    "RepoCleaner backs it up first, then removes every file over 95 MB from its entire history and pushes again. Only the backup can bring those files back.",
                    confirm: "Strip and Push", destructive: true) else { return }
        let engine = engine
        running = true; done = 0; total = 1
        Task {
            do {
                setStatus(id, "Backing up"); try await engine.backup(id)
                setStatus(id, "Stripping files over 95 MB"); try await engine.stripBigFiles(id)
                let info = try await engine.inspect(id)
                update(id) { $0.info = info }
                try await push(id, engine)
            } catch {
                append("ERROR: \(message(error))\n")
                update(id) { $0.status = .error(message(error)) }
            }
            done = 1; running = false
            finished()
        }
    }

    private func finished() {
        let n = failed.count
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        append("\nRun finished. \(n == 0 ? "No failed pushes." : "\(plural(n, "push", "pushes")) failed.")\n")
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
            a.addButton(withTitle: "Cancel")
        }
        return a.runModal() == .alertFirstButtonReturn
    }
}

func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
