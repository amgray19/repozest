import Foundation
import Synchronization
#if os(Windows)
import WinSDK
#endif

public struct Inspection: Sendable, Equatable {
    public var origin = ""
    public var dirty = false
    public var analysis = Analysis()
    public var latestBackup: String?
    /// Newest commit on any branch.
    public var lastCommit: Date?
    /// Commits that add or change a Finder .DS_Store file; every clean removes them from history.
    public var finderFiles = 0
    public var isClean: Bool { analysis.trailers == 0 && analysis.toClaim == 0 && analysis.footers == 0 && finderFiles == 0 }
    public init() {}
}

/// How origin differs from a local branch it is ahead of. Ordered from easiest to fix to hardest.
public enum RemoteGap: Int, Sendable, Comparable {
    /// Origin only has newer commits on top: a fast-forward catches up.
    case behind
    /// Same files, different history: origin was already cleaned from another copy, and this copy is older.
    case alreadyRewritten
    /// Both sides have changes the other lacks: a person has to merge them.
    case diverged
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Tags on the remote that differ from the local ones and were never seen by a passing check: someone else may have moved them.
public struct RemoteTagMoved: LocalizedError, Equatable {
    public let tags: [String]
    public var errorDescription: String? {
        String(localized: "These tags differ on the remote, and RepoZest hasn't seen the remote's version, so it won't overwrite them: \(tags.joined(separator: ", ")). To take the remote's tags, run \("git fetch --tags --force origin"). To keep yours, push those tags yourself, then try again.")
    }
}

public struct RemoteAhead: LocalizedError, Equatable {
    public let gap: RemoteGap, branches: [String]
    public var errorDescription: String? {
        let list = branches.joined(separator: ", ")
        return switch gap {
        case .behind: String(localized: "The remote has newer commits on \(list). Update from the remote, then clean.")
        case .alreadyRewritten: String(localized: "The remote already has a cleaned copy of \(list): the same files with rewritten history. This copy is older.")
        case .diverged: String(localized: "\(list) changed both here and on the remote. Combine with the remote, then clean.")
        }
    }
}

/// How a backup is written. An archive is one file, so a network share takes it at full speed; a folder copy
/// costs several round trips per file but can be browsed in Finder.
public enum BackupMode: String, Sendable, CaseIterable {
    case archive, files
}

/// Whether the remote accepts pushes from this Mac, learned from a dry-run push that changes nothing.
public enum WriteAccess: Sendable, Equatable {
    case yes, no, unknown

    public static func classify(code: Int32, output: String) -> WriteAccess {
        if code == 0 { return .yes }
        let denied = ["Permission to ", "403", "not allowed to push", "You are not allowed to push", "Write access to repository not granted",
                      "You can't push", "access denied or repository not exported"]
        return denied.contains(where: output.contains) ? .no : .unknown
    }
}

public enum PushResult: Equatable, Sendable {
    case ok, tooLarge, protected, auth, failed(String)

    /// Rejections that retrying cannot fix; nil means try again.
    public static func classify(_ out: String) -> PushResult? {
        if out.contains("exceeds GitHub's file size limit") { return .tooLarge }
        if out.contains("protected branch hook declined") { return .protected }
        let auth = ["Authentication failed", "Permission denied (publickey)", "could not read Username",
                    "terminal prompts disabled", "Host key verification failed", "Repository not found"]
        return auth.contains(where: out.contains) ? .auth : nil
    }
}

public struct SetupItem: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable { case tools, identity, backups }
    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let ok: Bool
    public init(id: String, kind: Kind, title: String, detail: String, ok: Bool) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail; self.ok = ok
    }
}

/// Which refs a clean touches. Everything by default; leaving tags out keeps release tags pointing at the history they were made from.
public struct Scope: Codable, Sendable, Equatable {
    /// Branch names to clean; nil means every branch.
    public var branches: [String]?
    public var tags = true
    public init(branches: [String]? = nil, tags: Bool = true) { self.branches = branches; self.tags = tags }
    public var isAll: Bool { branches == nil && tags }
    /// What `git log` reads: everything, or only the chosen branches (and tags).
    var revisions: [String] {
        isAll ? ["--all"] : (branches.map { $0.map { "refs/heads/\($0)" } } ?? ["--branches"]) + (tags ? ["--tags"] : [])
    }
}

public struct Engine: Sendable {
    public var backupBase: String?
    public var scope = Scope()
    /// False when backups are off: existing ones are still listed and restored, but no new one is written.
    public var writesBackups = true
    /// Backups kept per repository; older ones are deleted after a new one checks out. Zero keeps all.
    public var keepBackups = 0
    public var filterRepo: String
    public var rules: Rules
    public var retryDelay: Duration
    public var backupMode: BackupMode
    public let log: Log
    /// Limits for one `cat-file --batch` call while scanning for secrets; tests lower them.
    var scanBatchBlobs = 500, scanBatchBytes = 67_108_864
    /// Test seam: runs after filter-repo succeeds inside removeSecrets, to exercise the restore-on-failure path.
    var afterFilterForTests: (@Sendable () throws -> Void)?
    /// Test seam: runs in setAside right after the modes record is created, before anything is written to it.
    var afterModesCreatedForTests: (@Sendable (String) throws -> Void)?
    /// Test seam: runs in putBack once held files are off the disk, to exercise the restore-on-failure path.
    var afterHoldForTests: (@Sendable () throws -> Void)?
    /// Test seam: runs between the remote check and a force-push, where someone else's push can land.
    var beforePushForTests: (@Sendable () async throws -> Void)?

    public init(backupBase: String?, filterRepo: String, rules: Rules, retryDelay: Duration = .seconds(3),
                backupMode: BackupMode = .archive, log: @escaping Log) {
        self.backupBase = backupBase; self.filterRepo = filterRepo; self.rules = rules; self.retryDelay = retryDelay
        self.backupMode = backupMode; self.log = log
    }

    /// Query that must succeed.
    func git(_ repo: String, _ args: [String]) async throws -> String {
        let err = Mutex("")
        let r = try await Tool.run("git", args, in: repo, errors: { s in err.withLock { $0 = s } })
        guard r.code == 0 else {
            throw Failure(String(localized: "git \(args.first ?? "") failed (exit \(String(r.code))) in \((repo as NSString).lastPathComponent)\(Self.cause(redact(err.withLock { $0 })))"))
        }
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// git's own reason from its stderr (already redacted), so a report shows why, not only the exit code.
    /// The fatal/error line, not the last one: hints such as the safe.directory command follow it.
    static func cause(_ stderr: String) -> String {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (lines.last { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? lines.last).map { ": \($0)" } ?? ""
    }

    /// Streamed command that must succeed.
    func must(_ tool: String, _ args: [String], in repo: String? = nil, env: [String: String] = [:], input: Data? = nil, inputFile: String? = nil, shown: String? = nil) async throws {
        log("$ \(shown ?? "\(tool) \(redact(args.joined(separator: " ")))")\n")
        let r = try await Tool.run(tool, args, in: repo, env: env, input: input, inputFile: inputFile, log: log)
        guard r.code == 0 else { throw Failure(String(localized: "\(shown ?? tool) failed (exit \(String(r.code))). The console has the details.")) }
    }

    // MARK: Identity

    public static func identity() async -> Identity {
        func get(_ k: String) async -> String {
            ((try? await Tool.run("git", ["config", "--global", k]))?.out ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return await Identity(name: get("user.name"), email: get("user.email"))
    }

    public static func save(_ id: Identity) async throws {
        // Every caller already checks this; on Windows an empty value would also vanish from git's command line.
        guard id.isSet else { throw Failure(String(localized: "Set your Git name and email first.")) }
        for (k, v) in [("user.name", id.name), ("user.email", id.email)] {
            guard try await Tool.run("git", ["config", "--global", k, v.trimmingCharacters(in: .whitespaces)]).code == 0 else {
                throw Failure(String(localized: "Could not save \(k) to your Git config."))
            }
        }
    }

    // MARK: Finding and inspecting

    /// Git repositories under `base`, not descending into a repo or into folders that never hold one.
    /// The user's Downloads folder: scans of a folder above it skip it, because what lands there is other people's
    /// code and stale copies. Choosing Downloads itself, or a repository inside it, still works.
    public static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath().path

    public static func findRepos(under base: URL, maxDepth: Int = 4, hidden: Bool = false, downloads: String? = Engine.downloads) -> [String] {
        let fm = FileManager.default
        if fm.fileExists(atPath: base.appendingPathComponent(".git").path) { return [base.path] }
        // Hidden caches and tool installs are full of third-party clones.
        let skip: Set<String> = ["Library", "Applications", "node_modules", "venv", "Pods", "DerivedData", "build", "dist", "vendor",
                                 ".Trash", ".cache", ".npm", ".nvm", ".cargo", ".rustup", ".pyenv", ".gradle", ".m2", ".cocoapods",
                                 ".venv", ".build", ".local", ".oh-my-zsh", ".vscode", ".cursor", ".docker", ".expo", ".swiftpm", "plugins"]
        var found: [String] = []
        #if os(Windows)
        walk(base) { url, level, isFolder in
            // Windows hides by file attribute, not by a leading dot: skip both.
            let shown = hidden || !(url.lastPathComponent.hasPrefix(".") || (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true)
            guard isFolder, shown, !skip.contains(url.lastPathComponent), url.lastPathComponent != "$Recycle.Bin",
                  downloads.map({ url.path.caseInsensitiveCompare($0) != .orderedSame }) ?? true else { return false }
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { found.append(url.path); return false }
            return level < maxDepth
        }
        #else
        let options: FileManager.DirectoryEnumerationOptions = hidden ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants]
        guard let e = fm.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { return [] }
        while let url = e.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            if skip.contains(url.lastPathComponent) || url.resolvingSymlinksInPath().path == downloads { e.skipDescendants(); continue }
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { found.append(url.path); e.skipDescendants() }
            else if e.level >= maxDepth { e.skipDescendants() }
        }
        #endif
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    #if os(Windows)
    /// Windows Foundation's directory enumerator stops descending everywhere once skipDescendants is called, so walks
    /// there recurse by hand. `visit` gets each item under `base`, its depth (1 for direct children), and whether it is a
    /// folder (links and junctions are not, so a walk never leaves `base`), and returns whether to go into it.
    static func walk(_ base: URL, _ visit: (URL, Int, Bool) -> Bool) {
        func go(_ dir: URL, _ level: Int) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let url = dir.appendingPathComponent(name)
                let isFolder = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
                    && reparseTag(url.path) == nil
                if visit(url, level, isFolder), isFolder { go(url, level + 1) }
            }
        }
        go(base, 1)
    }

    /// The reparse tag of a symbolic link, junction, or other name surrogate (an entry that points somewhere else), or nil
    /// for an ordinary item. Other reparse points, such as OneDrive's cloud files, hold their own data and count as
    /// ordinary. An item that can't be read counts as a link, so nothing unknown is followed.
    static func reparseTag(_ path: String) -> UInt32? {
        var data = WIN32_FIND_DATAW()
        var p = path.replacingOccurrences(of: "/", with: "\\")
        if Tool.isAbsolute(p), !p.hasPrefix(#"\\"#) { p = #"\\?\"# + p }   // past MAX_PATH, as Foundation reads them
        let h = p.withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &data) }
        guard let h, h != INVALID_HANDLE_VALUE else { return UInt32.max }
        FindClose(h)
        guard data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0, data.dwReserved0 & 0x2000_0000 != 0 else { return nil }
        return data.dwReserved0
    }
    #endif

    public func root(of path: String) async -> String? {
        try? await topLevel(path)
    }

    /// The top of the work tree `path` is in, or git's own reason why there is none.
    func topLevel(_ path: String) async throws -> String {
        try await git(path, ["rev-parse", "--show-toplevel"])
    }

    public func origin(_ repo: String) async -> String {
        (try? await git(repo, ["config", "--get", "remote.origin.url"])) ?? ""
    }

    public func commits(_ repo: String) async throws -> [Commit] { try await commits(repo, rawRevisions: scope.revisions) }

    func commits(_ repo: String, rawRevisions: [String]) async throws -> [Commit] {
        let out = try await git(repo, ["log"] + rawRevisions + ["--format=%x1e%H%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%B"])
        return out.split(separator: "\u{1e}").compactMap { record in
            let f = record.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7 else { return nil }
            return Commit(authorName: f[2], authorEmail: f[3], committerName: f[4], committerEmail: f[5], message: f[6],
                          sha: f[0], date: Date(timeIntervalSince1970: TimeInterval(f[1]) ?? 0))
        }
    }

    /// Commits in scope that add or change a .DS_Store file, for the preview.
    public func finderCommits(_ repo: String) async throws -> Set<String> {
        Set(try await git(repo, ["log"] + scope.revisions + ["--full-history", "--no-merges", "--format=%H", "--", Self.finderGlob])
            .split(separator: "\n").map(String.init))
    }

    /// `withStatus: false` is for repos the user has not chosen yet: `git status` can run the repo's own
    /// filter programs, while log, config and rev-parse run none.
    public func inspect(_ repo: String, withStatus: Bool = true) async throws -> Inspection {
        var i = Inspection()
        let key = await historyKey(repo)
        loadHistoryFile()
        if let key, let hit = Self.history.withLock({ $0[repo] }), hit.key == key {
            i.analysis = hit.analysis; i.finderFiles = hit.finderFiles
        } else {
            i.analysis = rules.analyze(try await commits(repo))
            let finder = (try? await git(repo, ["log"] + scope.revisions + ["--format=%H", "--", Self.finderGlob]))?.split(separator: "\n").count
            i.finderFiles = finder ?? 0
            if let key, let finder { let a = i.analysis; Self.history.withLock { $0[repo] = (key, a, finder) }; saveHistoryFile() }
        }
        i.dirty = withStatus ? !(try await git(repo, Self.trackedChanges)).isEmpty : false
        i.origin = await origin(repo)
        i.latestBackup = latestBackup(repo)
        if withStatus { await trimUndo(repo) }   // an unchosen repository is read-only until the user picks it
        if let t = try? await git(repo, ["log", "--all", "-1", "--format=%ct"]), let s = TimeInterval(t) { i.lastCommit = Date(timeIntervalSince1970: s) }
        return i
    }

    /// The last history results per repo. The two full-history logs are the slow part of inspect, which runs several
    /// times per repo per run, so they are reused while every ref tip, HEAD, the scope, and the rules are unchanged.
    static let history = Mutex([String: (key: String, analysis: Analysis, finderFiles: Int)]())

    /// Where the history results persist across launches; nil keeps them in memory only. The key guards staleness.
    public var historyFile: URL?
    private struct HistoryEntry: Codable { var key: String, analysis: Analysis, finderFiles: Int }
    private struct HistoryEnvelope: Codable { var version: Int, entries: [String: HistoryEntry] }
    /// Bump when `Rules.analyze`, AI-name matching, or `Analysis` change meaning: a file with another version is discarded.
    static let historyVersion = 1
    /// Files already read this process, so each `historyFile` loads once.
    private static let historyLoaded = Mutex(Set<URL>())
    private static let saveQueued = Mutex(false)

    func loadHistoryFile() {
        guard let url = historyFile else { return }
        let first = Self.historyLoaded.withLock { $0.insert(url).inserted }
        guard first, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(HistoryEnvelope.self, from: data), saved.version == Self.historyVersion else { return }
        Self.history.withLock { h in for (r, e) in saved.entries where h[r] == nil { h[r] = (e.key, e.analysis, e.finderFiles) } }
    }

    /// Writes once for a burst of cache misses (the first inspect sweep), so N repos do not cost N writes.
    private func saveHistoryFile() {
        guard historyFile != nil, Self.saveQueued.withLock({ let was = $0; $0 = true; return !was }) else { return }
        Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(for: .seconds(2))
            Self.saveQueued.withLock { $0 = false }
            writeHistoryFile()
        }
    }

    /// Snapshots under the lock, then encodes and writes outside it so callers of `history` never wait on the disk.
    func writeHistoryFile() {
        guard let url = historyFile else { return }
        // Only the copy happens under the lock: a stat on a hung network mount can block for a long time, and every inspect would wait on it.
        let snapshot = Self.history.withLock { $0 }
        // Repos that are gone from disk are left out, so removed repos do not pile up in the file.
        let exists = Self.statForTests.withLock { $0 } ?? { FileManager.default.fileExists(atPath: $0) }
        let out = snapshot.filter { exists($0.key) }
            .mapValues { HistoryEntry(key: $0.key, analysis: $0.analysis, finderFiles: $0.finderFiles) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(HistoryEnvelope(version: Self.historyVersion, entries: out)) { try? Tool.exclusive { try data.write(to: url, options: .atomic) } }
    }

    /// Test seam: stands in for the "is this repo still on disk" stat while the history file is written.
    static let statForTests = Mutex<(@Sendable (String) -> Bool)?>(nil)

    /// Test hook: forget the in-memory results and let the file load again.
    static func resetHistoryForTests() {
        history.withLock { $0 = [:] }
        historyLoaded.withLock { $0 = [] }
    }

    /// The AI-share chart for a repo, reused while `historyKey` is unchanged so reselecting a repo does not re-read the full log.
    public func aiShare(_ repo: String) async throws -> AIShare {
        let key = await historyKey(repo)
        if let key, let hit = Self.shares.withLock({ $0[repo] }), hit.key == key { return hit.share }
        let share = rules.aiShare(try await commits(repo))
        if let key { Self.shares.withLock { $0[repo] = (key, share) } }
        return share
    }

    static let shares = Mutex([String: (key: String, share: AIShare)]())

    /// Changes whenever anything `inspect` reads from history could; nil when the refs can't be read (no caching).
    func historyKey(_ repo: String) async -> String? {
        guard let refs = try? await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)"]) else { return nil }
        let head = (try? await git(repo, ["rev-parse", "--verify", "--quiet", "HEAD"])) ?? ""
        return [refs, head, scope.revisions.joined(separator: " "), rules.identity.line, rules.aliases.joined(separator: "\n"),
                rules.extraAI.joined(separator: "\n"), NSUserName()].joined(separator: "\u{1f}")
    }

    /// Network calls the app makes on its own run in an empty scratch folder with only the remote's address,
    /// so nothing in the repo's config (hooks, credential helpers, proxies, transport programs) is read.
    /// Only ordinary transports are allowed: no ext:: or other remote helpers.
    static let outside = ["-c", "protocol.allow=never", "-c", "protocol.https.allow=always", "-c", "protocol.http.allow=always",
                          "-c", "protocol.ssh.allow=always", "-c", "protocol.git.allow=always", "-c", "protocol.file.allow=always"]

    /// A backup the engine was killed in the middle of is never listed or pruned. The age, from the name's own UTC stamp
    /// (a copy keeps old folder times), leaves alone one that another process is writing now.
    func removeAbandonedPartials(in folder: String) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix("backup-") && name.hasSuffix(".partial") {
            guard let started = BackupInfo.date(named: name),
                  Date().timeIntervalSince(started) > 86_400 else { continue }
            try? FileManager.default.removeItem(atPath: "\(folder)/\(name)")
        }
    }

    func scratch<T>(_ body: (String) async throws -> T) async throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rc-probe-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        return try await body(dir)
    }

    // System config stays: it is the Mac's (Apple Git keeps the Keychain sign-in there), not the repo's.
    // ServerAlive: a connection that stalls after it opens must end too. LC_ALL=C: the output is matched against English messages.
    static let englishEnv = ["LC_ALL": "C"]
    static let probeEnv = ["GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4"]
        .merging(englishEnv) { a, _ in a }
    /// For a check nobody asked for: it never opens a sign-in window, not Git Credential Manager's and not an askpass
    /// program's (an empty GIT_ASKPASS also overrides core.askPass).
    static let unattendedEnv = probeEnv.merging(["GCM_INTERACTIVE": "never", "GIT_ASKPASS": "", "SSH_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never"]) { $1 }
    /// Told each time `writeAccess` is about to contact a remote, with whether it was unattended.
    @TaskLocal static var probeForTests: (@Sendable (Bool) -> Void)?

    /// A remote on a Windows file share (`\\host\share` or `file://host/...`).
    static func isNetworkShare(_ url: String) -> Bool {
        let file = url.lowercased().hasPrefix("file://")   // Git percent-decodes these, so a backslash may be hidden
        var s = (file ? url.removingPercentEncoding ?? url : url).replacingOccurrences(of: "\\", with: "/").lowercased()
        // Fails closed: of rooted paths only `file:///X:/` counts as local, so no share or device spelling has to be known.
        if file { return s.dropFirst(7).range(of: "^/[a-z]:/", options: .regularExpression) == nil }
        return s.hasPrefix("/")
    }

    /// Whether a check nobody asked for may contact this remote. Not a Windows file share: opening one sends the
    /// Windows sign-in to whatever host a downloaded repository's config names.
    static func probesUnasked(_ url: String) -> Bool {
        #if os(Windows)
        !isNetworkShare(url)
        #else
        true
        #endif
    }

    /// A dry-run push of a throwaway commit to a branch name nothing uses: the server checks write access,
    /// and nothing is sent or changed. `unattended`: nobody asked, so no sign-in window and no Windows file share.
    /// What the user starts (clean, push, and the like) may ask to sign in.
    public func writeAccess(_ repo: String, unattended: Bool = false) async -> WriteAccess {
        let url = await origin(repo)
        guard !url.isEmpty, !unattended || Self.probesUnasked(url) else { return .unknown }
        Self.probeForTests?(unattended)
        return (try? await scratch { dir in
            guard try await Tool.run("git", ["init", "-q", "--template=", dir]).code == 0 else { return .unknown }
            let sha = try await Tool.run("git", ["-c", "user.name=RepoZest", "-c", "user.email=probe@invalid", "commit-tree",
                                                "4b825dc642cb6eb9a060e54bf8d69288fbee4904", "-m", "write check"], in: dir)
                .out.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = try await Tool.run("git", Self.outside + ["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=20",
                                       "push", "--dry-run", "--no-verify", "--porcelain", url, "\(sha):refs/heads/repocleaner-write-check"],
                                       in: dir, env: unattended ? Self.unattendedEnv : Self.probeEnv, log: { _ in })
            return WriteAccess.classify(code: r.code, output: r.out)
        }) ?? .unknown
    }

    /// The remote's address in one form, so SSH and HTTPS clones of the same repository compare equal.
    public static func normalizeRemote(_ remote: String) -> String {
        var s = redact(remote.trimmingCharacters(in: .whitespaces)).lowercased()
        s = s.replacingOccurrences(of: #"^(ssh://)?[^@/]+@([^:/]+)[:/]"#, with: "$2/", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^[a-z+]+://"#, with: "", options: .regularExpression)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s
    }

    /// How far this copy trails the remote: nil when it is up to date or ahead. With `online: false` it reads only
    /// local refs. Online, it asks the remote for its branch tips from a scratch folder (no repo config read) and
    /// reports `.behind` when a tip is missing here or not in the matching local branch. Neither way runs a repo program.
    public func staleness(_ repo: String, online: Bool) async -> RemoteGap? {
        let url = await origin(repo)
        guard !url.isEmpty else { return nil }
        func local() async -> RemoteGap? { (try? await remoteGaps(repo))?.values.max() }
        guard online, Self.probesUnasked(url) else { return await local() }
        guard let listing = try? await scratch({ dir in
            try await Tool.run("git", Self.outside + ["ls-remote", "--heads", url], in: dir, env: Self.unattendedEnv)
        }), listing.code == 0 else { return await local() }
        for line in listing.out.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count == 2, parts[1].hasPrefix("refs/heads/") else { continue }
            let sha = String(parts[0]), local = String(parts[1])
            guard (try? await Tool.run("git", ["show-ref", "--verify", "--quiet", local], in: repo))?.code == 0 else { continue }
            if (try? await Tool.run("git", ["merge-base", "--is-ancestor", sha, local], in: repo))?.code != 0 { return .behind }
        }
        return nil
    }

    /// Future commits in this repo carry the profile's identity, whatever the global setting says.
    public func setLocalIdentity(_ repo: String) async throws {
        guard rules.identity.isSet else { throw Failure(String(localized: "Set your Git name and email first.")) }   // as every caller checks
        try await must("git", ["config", "user.name", rules.identity.name], in: repo)
        try await must("git", ["config", "user.email", rules.identity.email], in: repo)
    }

    // MARK: Backups

    /// Why backups can't run right now, or nil when they can.
    public var backupProblem: String? {
        guard let base = backupBase, !base.isEmpty else { return String(localized: "Choose a backup folder in Settings.") }
        // Text only, never URL(fileURLWithPath:): that asks the disk about the path, and a network share that has
        // stopped answering then freezes whoever asked. The sidebar asks on the main thread at launch.
        let parts = base.split(separator: "/")
        if base.hasPrefix("/"), parts.count >= 2, parts[0] == "Volumes" {
            let volume = "/Volumes/\(parts[1])"
            let mounted = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).contains { $0.path == volume }
            if !mounted { return String(localized: "\(parts[1]) is not connected. Connect it in Finder (Go > Connect to Server), then try again.") }
        }
        #if os(Windows)
        if let root = Self.missingRoot(of: base) { return "\(root) is not connected. Connect it, then try again." }
        #endif
        return nil
    }

    public func latestBackup(_ repo: String) -> String? {
        backups(repo).first?.name
    }

    @discardableResult
    public func backup(_ repo: String) async throws -> String {
        if let problem = backupProblem { throw Failure(problem) }
        // A copy of a link holds no history, and the check would follow it back to the original and pass.
        for part in ["", "/objects", "/objects/pack", "/refs", "/refs/heads", "/refs/tags", "/packed-refs"] where Self.isLink("\(repo)/.git\(part)") {
            throw Failure(String(localized: "\(".git" + part) is a link to another place, so a backup would not hold your history. Move the real data there, or clean a separate clone."))
        }
        if let borrowed = try? String(contentsOfFile: "\(repo)/.git/objects/info/alternates", encoding: .utf8),
           !borrowed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw Failure(String(localized: "This repository borrows history from another folder (\(".git/objects/info/alternates")), so a backup would be incomplete. Run \("git repack -a -d"), delete that file, then try again."))
        }
        // A linked worktree or submodule keeps its history elsewhere, so copying the folder would back up nothing.
        let common = try await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        // Finder leaves .DS_Store files in any folder it shows, .git included. One under refs fails git fsck ("badRefName"),
        // and none of them is ever Git's data.
        #if os(Windows)
        var finder: [String] = []   // walk never follows a junction or link out of .git
        Self.walk(URL(fileURLWithPath: common)) { url, _, isFolder in
            if url.lastPathComponent == ".DS_Store" { finder.append(url.path) }
            return isFolder
        }
        #else
        let finder = (FileManager.default.enumerator(atPath: common)?.compactMap { $0 as? String } ?? [])
            .filter { ($0 as NSString).lastPathComponent == ".DS_Store" }.map { "\(common)/\($0)" }
        #endif
        for file in finder { try? FileManager.default.removeItem(atPath: file) }
        if !finder.isEmpty { log("Removed \(plural(finder.count, "Finder .DS_Store file", "Finder .DS_Store files", english: true)) from inside .git.\n") }
        let own = URL(fileURLWithPath: repo).appendingPathComponent(".git").resolvingSymlinksInPath().path
        let trees = try await git(repo, ["worktree", "list", "--porcelain"]).components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }
        guard URL(fileURLWithPath: common).resolvingSymlinksInPath().path == own else {
            let main = (common as NSString).lastPathComponent == ".git" ? (common as NSString).deletingLastPathComponent : nil
            throw Failure(main.map { String(localized: "This is a linked worktree of \($0). Add that folder instead.") }
                          ?? String(localized: "This is a submodule: its history is inside its parent repository, so it can't be backed up. Clean a separate clone of it."))
        }
        guard trees.count == 1 else { throw Failure(Self.extraWorktreesProblem) }
        let name = (repo as NSString).lastPathComponent
        let parent = backupFolder(repo)!
        // A backup folder inside the repository would put every backup, and the one being written, into the next one.
        let inside = Tool.canonicalPath(parent), root = Tool.canonicalPath(repo)
        guard inside != root, !inside.hasPrefix(root + "/") else {
            throw Failure(String(localized: "The backup folder is inside this repository. Choose a backup folder outside it in Settings > Backups."))
        }
        removeAbandonedPartials(in: parent)
        let ext = backupMode == .archive ? ".tar" : ""
        var dest = "\(parent)/backup-\(Self.stamp())"
        while FileManager.default.fileExists(atPath: dest + ext) { dest += "-1" }
        dest += ext
        let partial = dest + ".partial"   // renamed only after the copy succeeds
        let skip = try await skippedFolders(repo)
        let undoSkips = await undoFolderPaths(repo)
        do {
            switch backupMode {
            case .archive:
                #if os(Windows)
                // Git's tar stores a junction as a symbolic link, so the archive would hold a link out of the repository in place of the folder.
                // Best effort: a junction made after this look and before tar reads the folder is still stored that way.
                var linked: String? = Self.reparseTag(repo).flatMap { $0 != 0xA000_000C ? repo : nil }
                Self.walk(URL(fileURLWithPath: repo)) { url, level, isFolder in
                    if linked != nil || skip.contains(url.pathComponents.suffix(level).joined(separator: "/")) { return false }
                    if let tag = Self.reparseTag(url.path), tag != 0xA000_000C { linked = url.path; return false }   // 0xA000000C: symbolic link
                    return isFolder
                }
                if let linked {
                    throw Failure(linked == repo
                        ? "\(linked) is a junction or another kind of link, not a real folder. Add the real folder instead."
                        : "\(linked) is a junction or another kind of link that a backup can't keep as it is. Remove it, or replace it with a symbolic link, then try again.")
                }
                #endif
                #if os(Windows)
                try Self.checkArchivable(repo)
                #endif
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                // Uncompressed: Git objects are already compressed, and one sequential file is what makes it fast.
                // The undo bundles are a second copy of the history: leave them out.
                let member = Self.tarLiteral(name)
                let excluded = (skip + undoSkips).map { "./\(member)/\(Self.tarLiteral($0))" }
                #if os(Windows)
                try await nameList(excluded) { excludes in
                    try await nameList(["./" + name]) { members in
                        try await archive(repo, ["-X", excludes, "--verbatim-files-from", "-T", members], in: (repo as NSString).deletingLastPathComponent, to: partial)
                    }
                }
                #else
                try await archive(repo, excluded.flatMap { ["--exclude", $0] }
                                  + ["-C", (repo as NSString).deletingLastPathComponent, "./" + name], to: partial)   // "./": a folder named -x or @x is never an option
                #endif
            case .files:
                try FileManager.default.createDirectory(atPath: partial, withIntermediateDirectories: true)
                #if os(Windows)
                log("$ copy \(repo) to \(partial)\n")
                try Self.copyFolder(repo, to: partial, skippingFromRoot: Set(skip + undoSkips))   // no rsync on Windows
                #else
                // rsync reads a backslash as an escape only in a pattern that has a wildcard.
                let literal = skip.map { $0.contains(where: { "*?[".contains($0) }) ? Self.tarLiteral($0) : $0 }
                try await must("rsync", ["-a"] + (literal + undoSkips.map { $0.contains(where: { "*?[".contains($0) }) ? Self.tarLiteral($0) : $0 }).map { "--exclude=/\($0)" } + [repo + "/", partial + "/"])
                #endif
            }
            try FileManager.default.moveItem(atPath: partial, toPath: dest)
        } catch {
            // A .partial is never listed, so pruning never removes it: a failed copy (a full disk, a dropped share) goes now.
            try? FileManager.default.removeItem(atPath: partial)
            throw error
        }
        // Backups are ordered by mtime. rsync -a copies the source folder's old one, and after a clock that moved back older
        // backups look newer: this one is dated after all of them.
        let newest = backups(repo).filter { $0.path != dest }
            .compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.max()
        Self.setModified(max(Date(), newest?.addingTimeInterval(1) ?? .distantPast), at: dest)
        log("Backup saved: \(dest)\n")
        // A backup that fails the check must not be listed for restore or count toward the keep limit.
        do { try await verifyBackup(dest, of: repo) }
        catch { try? FileManager.default.removeItem(atPath: dest); throw error }
        pruneBackups(repo, keep: keepBackups, sparing: (dest as NSString).lastPathComponent)
        return dest
    }

    static func isLink(_ path: String) -> Bool {
        #if os(Windows)
        return FileManager.default.fileExists(atPath: path) && reparseTag(path) != nil
        #else
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink
        #endif
    }

    #if os(Windows)
    /// Tar runs inside the repository's parent folder, and Windows won't start a program in a longer one.
    static func checkArchivable(_ repo: String) throws {
        if (repo as NSString).deletingLastPathComponent.utf16.count > 258 {
            throw Failure("The path to \(repo) is too long for an archive backup. Choose File by file in Settings > Backups.")
        }
    }

    /// Git's tar re-reads its own command line and mangles an unquoted argument holding ' or {a,b}, so names go to it in
    /// a UTF-8 list file (in the user's temp folder). The space in the file's name gets its own path quoted.
    func nameList<T>(_ names: [String], _ body: (String) async throws -> T) async throws -> T {
        try await scratch { dir in
            let file = "\(dir)/tar names"
            try Tool.exclusive { try names.map { $0 + "\n" }.joined().write(toFile: file, atomically: false, encoding: .utf8) }
            return try await body(file)
        }
    }
    #endif

    /// Unpacks `member` of the tar file into the folder `dir`.
    func extract(_ archive: String, _ member: String, into dir: String, shown: String) async throws {
        #if os(Windows)
        // The archive on stdin and the folder as the working directory keep both paths off the command line.
        try await nameList([member]) { list in
            try await must("tar", ["-xf", "-", "--verbatim-files-from", "-T", list], in: dir, inputFile: archive, shown: shown)
        }
        #else
        try await must("tar", ["-xf", archive, "-C", dir, member], shown: shown)
        #endif
    }

    /// `s` as a tar member or exclude pattern that matches only itself.
    static func tarLiteral(_ s: String) -> String {
        #if os(Windows)
        s   // --no-wildcards (Tool.tarOptions): an escaped name would match nothing
        #else
        s.replacingOccurrences(of: #"([\\\[\]*?])"#, with: #"\\$1"#, options: .regularExpression)
        #endif
    }

    /// Work-tree folders a backup leaves out, relative to the repository: dependency folders with nothing tracked in
    /// them. Nothing under a .git is ever left out (a branch may be named venv).
    func skippedFolders(_ repo: String) async throws -> [String] {
        let names: Set<String> = ["node_modules", ".venv", "venv"]
        var tracked = Set<String>()   // every tracked path and each folder above it
        for path in try await git(repo, ["ls-files", "-z"]).split(separator: "\0") {
            var p = String(path)
            while !p.isEmpty, tracked.insert(p).inserted { p = (p as NSString).deletingLastPathComponent }
        }
        var found: [String] = []
        /// Whether to look inside the folder at `rel`.
        func look(_ rel: String) -> Bool {
            let name = (rel as NSString).lastPathComponent
            if name == ".git" || FileManager.default.fileExists(atPath: "\(repo)/\(rel)/.git") { return false }   // a nested repository stays whole
            if names.contains(name), !tracked.contains(rel) { found.append(rel); return false }
            return true
        }
        #if os(Windows)
        let root = URL(fileURLWithPath: repo)
        let depth = root.pathComponents.count
        Self.walk(root) { url, _, isFolder in isFolder && look(url.pathComponents.dropFirst(depth).joined(separator: "/")) }
        #else
        let items = FileManager.default.enumerator(atPath: repo)
        while let rel = items?.nextObject() as? String {
            if items?.fileAttributes?[.type] as? FileAttributeType == .typeDirectory, !look(rel) { items?.skipDescendants() }
        }
        #endif
        return found
    }

    // MARK: Changing history

    /// Finder's per-folder view settings: never part of a project.
    static let finderGlob = ":(glob)**/.DS_Store"

    public func commitAll(_ repo: String) async throws {
        try await must("git", ["add", "-A", "--", ".", ":(glob,exclude)**/.DS_Store"], in: repo)
        // Nothing staged means there's nothing to save; git commit would fail.
        guard try await Tool.run("git", Tool.gitHardening + ["diff", "--cached", "--quiet"], in: repo).code != 0 else { return }
        try await must("git", ["commit", "-m", "Save uncommitted changes before history cleanup"], in: repo)
    }

    /// A force-push silently discards remote commits we never pulled, so refuse up front.
    public func checkRemoteNotAhead(_ repo: String) async throws {
        guard await !origin(repo).isEmpty else { return }
        try await must("git", ["fetch", "--prune", "--no-tags", "origin"], in: repo)
        let (gaps, _, seen) = try await claimedGaps(repo)   // branches cleaned here and not pushed yet are left out
        if let worst = gaps.values.max() { throw RemoteAhead(gap: worst, branches: gaps.filter { $0.value == worst }.keys.sorted()) }
        let tags = scope.tags ? try await remoteTags(repo) : []
        try checkSeen(tags, seen)
        try await recordRemoteTips(repo, tags: tags)
    }

    /// Branches whose gap is only this app's own rewrite: origin still sits at the tip the last passing check saw, and the undo
    /// points taken just before the cleans trace the local branch back to that tip. A point either had no such branch (the clean made
    /// it from the remote one) or held a branch with that tip behind it; a point taken after an earlier clean held that clean's result,
    /// so it counts only when an older point's post-clean record (`.tips`) leads to it. Without that proof (a branch made or rebuilt
    /// by hand since) the gap stays a refusal, and so does a missing undo point.
    func ownRewrites(_ repo: String, _ gaps: [String: RemoteGap], seen: [String: String]) async throws -> Set<String> {
        guard !gaps.isEmpty else { return [] }
        func parse(_ text: String?) -> [String: String] {
            var m: [String: String] = [:]
            for line in (text ?? "").split(separator: "\n") {
                let f = line.split(separator: " ", maxSplits: 1).map(String.init)
                if f.count == 2 { m[f[1]] = f[0] }
            }
            return m
        }
        var points: [(heads: [String: String], after: [String: String], has: Set<String>)] = []   // newest first
        for point in await proofPoints(repo) {
            guard let list = try? await git(repo, ["bundle", "list-heads", point.path]) else { continue }
            let has = (try? String(contentsOfFile: point.path + ".has", encoding: .utf8)) ?? ""
            points.append((parse(list), parse(try? String(contentsOfFile: point.path + ".tips", encoding: .utf8)),
                           Set(has.split(separator: "\n").map(String.init))))
        }
        func isAncestor(_ a: String, _ d: String) async throws -> Bool {
            if a == d { return true }   // equal tips need no objects: a later clean deletes the earlier result's commits
            return try await Tool.run("git", Tool.gitHardening + ["merge-base", "--is-ancestor", a, d], in: repo).code == 0
        }
        var own = Set<String>()
        for (b, gap) in gaps where gap != .behind {
            guard let tip = try? await git(repo, ["rev-parse", "refs/remotes/origin/\(b)"]), tip == seen[b] else { continue }
            let ref = "refs/heads/\(b)"
            var i = 0, proved = false
            walk: while i < points.count {
                guard let before = points[i].heads[ref] else { proved = true; break }
                if points[i].has.contains("\(tip) \(ref)") { proved = true; break }
                if try await isAncestor(tip, before) { proved = true; break }
                // This point began from an earlier clean's result if that point's finished record leads to this branch tip.
                for j in (i + 1)..<max(points.count, i + 1) {
                    if let result = points[j].after[ref], try await isAncestor(result, before) { i = j; continue walk }
                }
                break
            }
            // The proof is about the branch as the clean left it: the branch now must still descend from that result (the newest
            // finished record in the chain), or it was replaced by hand since. No record, no proof.
            guard proved, let result = points[...min(i, points.count - 1)].lazy.compactMap({ $0.after[ref] }).first,
                  let now = try? await git(repo, ["rev-parse", "--verify", "--quiet", ref]), try await isAncestor(result, now) else { continue }
            own.insert(b)
        }
        return own
    }

    /// Origin's branch tips as of the last check that passed, kept in .git (filter-repo rewrites refs, not files there).
    /// A later force-push may replace a remote branch only while it still sits at that tip.
    func remoteTipsFile(_ repo: String) async throws -> String {
        let path = try await git(repo, ["rev-parse", "--git-path", "repozest-remote-tips"])
        return Tool.isAbsolute(path) ? path : "\(repo)/\(path)"
    }

    func recordRemoteTips(_ repo: String, tags: [RemoteTag]) async throws {
        let branches = try await git(repo, ["for-each-ref", "--format=%(refname:lstrip=3) %(objectname)", "refs/remotes/origin"])
        let tips = ([branches] + tags.map { "\($0.ref) \($0.remote)" }).joined(separator: "\n")
        let file = try await remoteTipsFile(repo)
        try Tool.exclusive { try tips.write(toFile: file, atomically: true, encoding: .utf8) }
    }

    /// The last passing check's record: branch name or full tag ref, to the remote's tip then.
    func seenTips(_ repo: String) async throws -> [String: String] {
        var seen: [String: String] = [:]
        for line in ((try? String(contentsOfFile: try await remoteTipsFile(repo), encoding: .utf8)) ?? "").split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1)
            if f.count == 2 { seen[String(f[0])] = String(f[1]) }
        }
        return seen
    }

    /// A tag that exists both here and on origin.
    struct RemoteTag { let ref: String, local: String, remote: String }

    func remoteTags(_ repo: String) async throws -> [RemoteTag] {
        func refs(_ text: String, _ separator: Character) -> [(sha: String, ref: String)] {
            text.split(separator: "\n").compactMap { line in
                let f = line.split(separator: separator, maxSplits: 1)
                return f.count == 2 ? (String(f[0]), String(f[1])) : nil
            }
        }
        let here = try await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/tags"])
        guard !here.isEmpty else { return [] }
        let local = Dictionary(refs(here, " ").map { ($0.ref, $0.sha) }, uniquingKeysWith: { a, _ in a })
        return refs(try await git(repo, ["ls-remote", "--tags", "--refs", "origin"]), "\t")
            .compactMap { t in local[t.ref].map { RemoteTag(ref: t.ref, local: $0, remote: t.sha) } }
    }

    private func checkSeen(_ tags: [RemoteTag], _ seen: [String: String]) throws {
        let moved = tags.filter { $0.remote != $0.local && $0.remote != seen[$0.ref] }
        guard moved.isEmpty else { throw RemoteTagMoved(tags: moved.map { String($0.ref.dropFirst("refs/tags/".count)) }.sorted()) }
    }

    /// Before a force-push: refuses when origin has commits the local branch lacks, unless that branch is still exactly
    /// where the last passing check saw it (the gap is then this app's own rewrite, not someone else's work), and the same
    /// for tags. Returns a lease for each remote ref the push must overwrite, so git refuses if it moves after this check.
    func checkForcePushSafe(_ repo: String) async throws -> [String] {
        try await must("git", ["fetch", "--prune", "--no-tags", "origin"], in: repo)
        let (moved, _, seen) = try await claimedGaps(repo)
        if let worst = moved.values.max() { throw RemoteAhead(gap: worst, branches: moved.filter { $0.value == worst }.keys.sorted()) }
        var leases: [String] = []
        let remote = try await git(repo, ["for-each-ref", "--format=%(refname:lstrip=3) %(objectname)", "refs/remotes/origin"])
        for line in remote.split(separator: "\n") {
            let f = line.split(separator: " ").map(String.init)
            guard f.count == 2, f[0] != "HEAD",
                  let local = try? await git(repo, ["rev-parse", "--verify", "--quiet", "refs/heads/\(f[0])"]), local != f[1] else { continue }
            leases.append("--force-with-lease=refs/heads/\(f[0]):\(f[1])")
        }
        if scope.tags {
            let tags = try await remoteTags(repo)
            try checkSeen(tags, seen)
            leases += tags.filter { $0.remote != $0.local }.map { "--force-with-lease=\($0.ref):\($0.remote)" }
        }
        return leases
    }

    /// The one reading of the remote every check and every move of local branches goes by: `gaps` are the branches where origin
    /// differs, minus `own`, the ones whose gap is only this app's own unpushed rewrite. Call after a fetch.
    func claimedGaps(_ repo: String) async throws -> (gaps: [String: RemoteGap], own: Set<String>, seen: [String: String]) {
        let raw = try await remoteGaps(repo)
        let seen = try await seenTips(repo)
        let own = try await ownRewrites(repo, raw, seen: seen)
        return (raw.filter { !own.contains($0.key) }, own, seen)
    }

    /// Branches where origin has commits the local branch lacks, and how they differ. Call after a fetch.
    func remoteGaps(_ repo: String) async throws -> [String: RemoteGap] {
        var gaps: [String: RemoteGap] = [:]
        let refs = try await git(repo, ["for-each-ref", "--format=%(refname:lstrip=3)", "refs/remotes/origin"])
        for b in refs.split(separator: "\n").map(String.init) where b != "HEAD" {
            let local = "refs/heads/\(b)", remote = "refs/remotes/origin/\(b)"
            // Remote-only branches are fine: filter-repo turns them into local branches and rewrites them.
            guard try await Tool.run("git", Tool.gitHardening + ["show-ref", "--verify", "--quiet", local], in: repo).code == 0 else { continue }
            func ancestor(_ a: String, _ d: String) async throws -> Bool {
                try await Tool.run("git", Tool.gitHardening + ["merge-base", "--is-ancestor", a, d], in: repo).code == 0
            }
            if try await ancestor(remote, local) { continue }
            if try await ancestor(local, remote) { gaps[b] = .behind }
            // Tree IDs, not git diff: diff can run a repo-configured external diff or textconv program.
            else if try await git(repo, ["rev-parse", "\(local)^{tree}"]) == git(repo, ["rev-parse", "\(remote)^{tree}"]) { gaps[b] = .alreadyRewritten }
            else { gaps[b] = .diverged }
        }
        return gaps
    }

    /// Moves local branches to origin's: a fast-forward when behind, a reset when origin holds the same files
    /// under rewritten history. Refuses diverged branches and uncommitted work. Back up first for a reset.
    /// A branch this app cleaned and has not pushed is left alone: only `discardingCleans` moves it to origin's version, and then an
    /// undo point is saved first, whatever else the caller does.
    public func takeRemote(_ repo: String, discardingCleans: Bool = false) async throws {
        try await must("git", ["fetch", "--prune", "--no-tags", "origin"], in: repo)
        let claimed = try await claimedGaps(repo)
        var gaps = claimed.gaps
        let copied = await hasUnusedUndoPoint(repo)   // the safety copy taken before a reset to a cleaned remote
        if discardingCleans {
            let raw = try await remoteGaps(repo)
            for b in claimed.own { gaps[b] = raw[b] }
            if !claimed.own.isEmpty { try await saveUndo(repo) }
        }
        if let b = gaps.first(where: { $0.value == .diverged })?.key {
            throw RemoteAhead(gap: .diverged, branches: [b])
        }
        let current = try await Tool.run("git", Tool.gitHardening + ["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo).out
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for (b, gap) in gaps.sorted(by: { $0.key < $1.key }) {
            if b == current {
                // Untracked files are safe: merge and reset --keep refuse to overwrite one.
                guard try await git(repo, Self.trackedChanges).isEmpty else {
                    throw Failure(String(localized: "Uncommitted changes, so \(b) was not updated. Commit or stash them first."))
                }
                try await must("git", gap == .behind ? ["merge", "--ff-only", "refs/remotes/origin/\(b)"] : ["reset", "--keep", "refs/remotes/origin/\(b)"], in: repo)
            } else {
                try await must("git", ["update-ref", "refs/heads/\(b)", "refs/remotes/origin/\(b)"], in: repo)
            }
        }
        // A cleaned remote's tags point at its rewritten commits: take them too.
        // With an unpushed clean of our own kept, no existing tag is overwritten: the clean moved some, and they must stay on its commits.
        if gaps.values.contains(.alreadyRewritten) {
            let keepOwn = !claimed.own.isEmpty && !discardingCleans
            if keepOwn {
                // Only tags this copy lacks: `fetch --tags` without --force would refuse (and fail on) every tag that differs.
                let have = Set(try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/tags"]).split(separator: "\n").map(String.init))
                let new = try await git(repo, ["ls-remote", "--tags", "--refs", "origin"]).split(separator: "\n")
                    .compactMap { $0.split(separator: "\t").last.map(String.init) }.filter { !have.contains($0) }
                if !new.isEmpty { try await must("git", ["fetch", "--no-tags", "origin"] + new.map { "\($0):\($0)" }, in: repo) }
            } else {
                try await must("git", ["fetch", "--tags", "--force", "origin"], in: repo)
            }
        }
        // Undo can then tell this move from later work.
        if (discardingCleans && !claimed.own.isEmpty) || (copied && gaps.values.contains(.alreadyRewritten)) { await recordUndoTips(repo) }
    }

    /// For every branch that changed both here and on origin: replays this copy's own commits on top of origin's, so
    /// neither side loses work. "Own" means the commits after the newest local commit that has a twin on origin's branch:
    /// same files, author date, and subject. That is the common ancestor when the histories are related, and the same point
    /// under a rewritten history when they aren't. Files alone are not enough: a revert has the files of an older commit. A conflict puts that branch back as it was and stops. Saves an undo point first; returns the
    /// branches it combined.
    @discardableResult
    public func combineWithRemote(_ repo: String) async throws -> [String] {
        try await must("git", ["fetch", "--prune", "--no-tags", "origin"], in: repo)
        let branches = try await claimedGaps(repo).gaps.filter { $0.value == .diverged }.keys.sorted()
        guard !branches.isEmpty else { return [] }
        let start = try await Tool.run("git", Tool.gitHardening + ["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo).out
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !start.isEmpty else { throw Failure(String(localized: "No branch is checked out (detached HEAD), so nothing was combined. Check out a branch first.")) }
        let lock = try await holdRewrite(repo)
        defer { lock.release() }
        // Uncommitted work is set aside for the replay and put back after, whether it succeeds or not.
        let aside = try await setAside(repo) != nil
        if aside { log("Your uncommitted changes are set aside while the branches are combined.\n") }
        func text(_ e: Error) -> String { (e as? Failure)?.message ?? e.localizedDescription }
        let done: [String]
        do { done = try await replay(repo, branches, from: start) } catch {
            if aside { do { try await putBack(repo) } catch let stuck { throw Failure("\(text(error))\n\(text(stuck))") } }
            throw error
        }
        if aside {
            do { try await putBack(repo) } catch { throw Failure(String(localized: "Combined \(done.joined(separator: ", ")).") + "\n" + text(error)) }
            log("Your uncommitted changes are back.\n")
        }
        return done
    }

    /// The replay itself, on a clean tree. Leaves `start` checked out on every path.
    private func replay(_ repo: String, _ branches: [String], from start: String) async throws -> [String] {
        // The replay moves branches: Undo Last Clean puts them back. The caller's safety copy, just taken, already does that,
        // and a second point would have Undo offered twice.
        if await !hasUnusedUndoPoint(repo) { try await saveUndo(repo) }
        // Recorded on every way out, so Undo can tell the replay from work committed after it.
        do {
            let done = try await replayBranches(repo, branches, from: start)
            await recordUndoTips(repo)
            return done
        } catch {
            await recordUndoTips(repo)
            throw error
        }
    }

    private func replayBranches(_ repo: String, _ branches: [String], from start: String) async throws -> [String] {
        var done: [String] = []
        func back() async { _ = try? await Tool.run("git", ["switch", "--quiet", "--", start], in: repo) }
        for b in branches {
            let remote = "refs/remotes/origin/\(b)"
            let theirs = Set(try await git(repo, ["log", "--format=%T %at %s", remote]).split(separator: "\n").map(String.init))
            let mine = try await git(repo, ["log", "--topo-order", "--format=%H %T %at %s", "refs/heads/\(b)"]).split(separator: "\n")
                .map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
            let combined = done.isEmpty ? "" : "\n" + String(localized: "Already combined: \(done.joined(separator: ", ")).")
            guard let shared = mine.first(where: { $0.count == 2 && theirs.contains($0[1]) })?[0] else {
                await back()
                throw Failure(String(localized: "\(b) here and \(b) on the remote never held the same files, so they can't be combined automatically.\(combined)"))
            }
            // The newest local commit already matches an older remote commit (work here was undone again): replaying
            // nothing would drop those commits from the branch without a word.
            guard mine.first?[0] != shared else {
                await back()
                throw Failure(String(localized: "\(b) here holds the same files as an earlier commit on the remote, so there is nothing of yours to replay. Update that branch from the remote in Terminal or your Git app.\(combined)"))
            }
            let count = mine.firstIndex { $0[0] == shared } ?? 0
            log("\(b): replaying \(plural(count, "commit", "commits", english: true)) of yours after \(shared.prefix(8)) on top of the remote.\n")
            log("$ git rebase --rebase-merges --onto origin/\(b) \(shared.prefix(8)) \(b)\n")
            // No hooks, editor, or signing: this runs unattended, and other people's commits in the range are not ours to sign.
            // An empty folder is the one hooks path that means "no hooks" on every platform (Windows git may not map /dev/null).
            // The replayed commits get the profile's identity as committer: Git may have none of its own configured.
            var env = ["GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true"]
            if rules.identity.isSet { env["GIT_COMMITTER_NAME"] = rules.identity.name; env["GIT_COMMITTER_EMAIL"] = rules.identity.email }
            let noHooks = FileManager.default.temporaryDirectory.appendingPathComponent("rz-nohooks-\(UUID().uuidString)").path
            try FileManager.default.createDirectory(atPath: noHooks, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: noHooks) }
            let r = try await Tool.run("git", ["-c", "core.hooksPath=\(noHooks)", "-c", "core.editor=true", "-c", "commit.gpgsign=false", "rebase", "--no-gpg-sign", "--rebase-merges", "--onto", remote, shared, "--", b],   // "--": a branch named like an option is still a branch
                                       in: repo, env: env, log: log)
            guard r.code == 0 else {
                let files = ((try? await git(repo, ["diff", "--name-only", "--diff-filter=U"])) ?? "").split(separator: "\n").prefix(5).joined(separator: ", ")
                _ = try? await Tool.run("git", ["rebase", "--abort"], in: repo, log: log)
                await back()
                // A cleaned copy shares no commit with an uncleaned remote, and git merge refuses unrelated histories.
                let related = (try? await Tool.run("git", ["merge-base", remote, "refs/heads/\(b)"], in: repo))?.code == 0
                let fix = related ? String(localized: "Merge that branch in Terminal or your Git app.")
                    : String(localized: "The two histories share no commits (one was cleaned), so git merge won't join them.") + "\n" + Self.rebaseHint(b, shared: shared)
                throw Failure(files.isEmpty
                    ? String(localized: "Couldn't combine \(b): git stopped\(Self.cause(redact(r.out))). The console has the details. \(b) is as it was.\(combined)")
                    : String(localized: "Couldn't combine \(b): it and the remote both changed \(files). \(b) is as it was.") + "\n" + fix + combined)
            }
            done.append(b)
        }
        await back()
        log("Combined with the remote: \(done.joined(separator: ", ")).\n")
        return done
    }

    /// A branch name comes from the repository and may hold ; $ ` and the like: only a plain one (not starting with a dash) goes into a command to paste.
    static func rebaseHint(_ branch: String, shared: String) -> String {
        guard branch.range(of: "^[A-Za-z0-9._/][A-Za-z0-9._/-]*$", options: .regularExpression) != nil else {
            return String(localized: "In your Git app, rebase this branch's commits after \(shared.prefix(8)) onto the remote's copy of it, fix the files it stops on, then clean again.")
        }
        return String(localized: "In Terminal, run \("git rebase --rebase-merges --onto origin/\(branch) \(shared.prefix(8)) \(branch)"), fix the files it stops on, then clean again.")
    }

    /// Changes to tracked files only. filter-repo's cleanup is git reset --hard, which never touches untracked files,
    /// and a rewrite only removes paths, so untracked files (like Finder's .DS_Store) are never at risk.
    /// .DS_Store changes don't count either: every clean removes those files from history.
    static let trackedChanges = ["--no-optional-locks", "status", "--porcelain", "--untracked-files=no", "--", ".", ":(glob,exclude)**/.DS_Store"]

    static let filesChanged = String(localized: "Files changed after RepoZest checked this repository, so history was not rewritten. Choose what to do with them under Uncommitted changes, then run again.")

    func runFilterRepo(_ repo: String, _ args: [String], env: [String: String] = [:], input: Data? = nil, shown: String) async throws {
        // filter-repo --force hard-resets the working tree, so uncommitted work would be destroyed.
        guard try await git(repo, Self.trackedChanges).isEmpty else {
            throw Failure(Self.filesChanged)
        }
        // Every clean is its own run. With this marker from an earlier clean, filter-repo treats the run as a
        // continuation, and once the marker is a day old it stops to ask Y/N on a terminal the app doesn't have.
        if let dir = try? await git(repo, ["rev-parse", "--absolute-git-dir"]) {
            try? FileManager.default.removeItem(atPath: "\(dir)/filter-repo/already_ran")
        }
        let lock = try await holdRewrite(repo)
        defer { lock.release() }
        // A run cut short may have left origin removed: put it back first, or this run would save nothing over it.
        try await recoverOrigin(repo)
        let url = await origin(repo)
        let settings = await originSettings(repo)
        // filter-repo removes origin as it starts, so what it removes is on disk until it is back.
        try await saveOrigin(repo, settings)
        var failure: Error?
        do { try await must("python3", try Self.filterRepoCommand(filterRepo) + ["--force"] + args, in: repo, env: Self.fsmonitorOff(env), input: input, shown: shown) }
        catch { failure = error }
        // filter-repo removes origin; put it back even if the rewrite failed partway.
        // `git remote rm`, which filter-repo runs, also drops the push URL, extra fetch refspecs, and each branch's upstream: put back what was removed.
        var restored = true
        do { try await restoreOriginSettings(repo, settings) } catch { failure = failure ?? error; restored = false }
        if !url.isEmpty, await origin(repo).isEmpty {
            do { try await must("git", ["remote", "add", "origin", url], in: repo) } catch { failure = failure ?? error; restored = false }
        }
        if restored { await forgetSavedOrigin(repo) }
        // On every way out, as replay does: filter-repo can exit nonzero after it moved the refs (its gc or final reset failing), and
        // without this record nothing proves those refs are this app's own rewrite. A run that changed nothing records the tips it began with.
        await recordUndoTips(repo)
        if let failure { throw failure }
    }

    /// The repository's own settings for origin and for branch tracking, in file order. Values can hold credentials: never logged.
    func originSettings(_ repo: String) async -> [(key: String, value: String?)] {   // nil: a bare key, which git reads as true
        guard let r = try? await Tool.run("git", Tool.gitHardening + ["config", "--local", "-z", "--list"], in: repo), r.code == 0 else { return [] }
        return r.out.split(separator: "\0", omittingEmptySubsequences: true).compactMap { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0])
            let tracking = key.hasPrefix("branch.") && [".remote", ".merge", ".rebase", ".pushremote"].contains { key.hasSuffix($0) }
            return key.hasPrefix("remote.origin.") || tracking ? (key, parts.count == 2 ? String(parts[1]) : nil) : nil
        }
    }

    /// Adds back, in order, each saved setting that is no longer set to that value.
    func restoreOriginSettings(_ repo: String, _ saved: [(key: String, value: String?)]) async throws {
        guard !saved.isEmpty else { return }
        let now = await originSettings(repo)
        var failed: [String] = []
        for s in saved where !now.contains(where: { $0.key == s.key && $0.value == s.value }) {
            let r = try? await Tool.run("git", Tool.gitHardening + ["config", "--local", "--add", s.key, s.value ?? "true"], in: repo)
            if r?.code != 0 { failed.append(s.key) }
        }
        if !failed.isEmpty { throw Failure("Could not put back these settings: \(failed.joined(separator: ", ")).") }
    }

    /// Where undo points and saved copies live inside this repository, relative to its root: the main one, each linked worktree's, and
    /// a bare repository's own. A backup never copies them (a stranded saved copy holds a secret, and the bundles repeat the history).
    func undoFolderPaths(_ repo: String) async -> [String] {
        let bare = (try? await git(repo, ["rev-parse", "--is-bare-repository"])) == "true"
        let base = bare ? "" : ".git/"
        let worktrees = ((try? FileManager.default.contentsOfDirectory(atPath: "\(repo)/\(base)worktrees")) ?? []).sorted()
        return [bare ? "repocleaner" : ".git/repocleaner"] + worktrees.map { "\(base)worktrees/\($0)/repocleaner" }
    }

    /// `env` plus core.fsmonitor=false for every git filter-repo starts, added after any GIT_CONFIG_* entries already set.
    static func fsmonitorOff(_ env: [String: String]) -> [String: String] {
        let n = min(max(0, Int(env["GIT_CONFIG_COUNT"] ?? ProcessInfo.processInfo.environment["GIT_CONFIG_COUNT"] ?? "") ?? 0), 10_000)   // capped: a huge count would overflow below
        return env.merging(["GIT_CONFIG_COUNT": "\(n + 1)", "GIT_CONFIG_KEY_\(n)": "core.fsmonitor", "GIT_CONFIG_VALUE_\(n)": "false"]) { $1 }
    }

    /// Python's arguments for running filter-repo, before filter-repo's own. -I keeps Python from importing modules from
    /// the current folder, which is the untrusted repository.
    static func filterRepoCommand(_ filterRepo: String) throws -> [String] {
        ["-I", "-c", filterRepoLauncher, try Tool.path("git"), filterRepo]
    }

    /// Runs the bundled filter-repo unmodified, changing two things from outside:
    /// - Its last step is `git reset --hard`, which would destroy edits saved while the rewrite ran. A two-way merge from
    ///   the old HEAD updates the same files but keeps those edits. If an edit is in a file the rewrite changed, the index
    ///   is reset and every other rewritten file is still updated, so nothing removed from history stays on disk to be
    ///   committed again; only the edited files are left as they were, and named.
    /// - On Windows, filter-repo starts git by bare name, and Windows looks in the current folder (the untrusted
    ///   repository) before PATH, so a git.exe committed there would run. Every program is pinned to the git RepoZest
    ///   resolved, and anything else is refused.
    static let replacementsOnStdin = "repozest-replacements-on-stdin"
    static let filterRepoLauncher = """
    import builtins, io, os, platform, runpy, subprocess, sys
    git, script = sys.argv[1], sys.argv[2]
    # Secret values to replace arrive on standard input and are never written to disk.
    if "\(replacementsOnStdin)" in sys.argv:
        rules, real_open = sys.stdin.buffer.read(), builtins.open
        def opened(f, *a, **kw):
            if isinstance(f, (str, bytes)) and os.fsencode(f) == b"\(replacementsOnStdin)":
                return io.BytesIO(rules)
            return real_open(f, *a, **kw)
        builtins.open = opened
    windows = sys.platform == "win32"
    if windows:
        platform.system = lambda: "Windows"   # the real query may start a program ("ver" through cmd), which isn't git
    start = subprocess.Popen.__init__
    old = ""
    def keeping_edits(cwd):
        def run(*a, **kw):
            return subprocess.run(["git"] + list(a), cwd=cwd, **kw)
        # Finder's .DS_Store changes are not work: restore them, as reset --hard would.
        run("checkout", "-q", "--", ":(glob)**/.DS_Store", stderr=subprocess.DEVNULL)
        run("update-index", "-q", "--refresh", stdout=subprocess.DEVNULL)
        if run("read-tree", "-m", "-u", old, "HEAD", stderr=subprocess.DEVNULL).returncode == 0:
            if run("status", "--porcelain", "--untracked-files=no", stdout=subprocess.PIPE).stdout:
                print("RepoZest: tracked files changed while history was rewritten. Your edits are kept as uncommitted changes.", flush=True)
            return ["git", "update-index", "-q", "--refresh"]
        def paths(*a):
            return run("diff", "--name-only", "--no-renames", "-z", *a, stdout=subprocess.PIPE, check=True).stdout.split(b"\\0")[:-1]
        # Asked before the reset, while the index still lists what the old HEAD held.
        edited = set(paths(old))
        changed, added = paths(old, "HEAD"), set(paths("--diff-filter=A", old, "HEAD"))
        run("reset", "--quiet", check=True)
        base = os.fsencode(cwd or ".")
        stale, kept = [], []
        for path in changed:
            file = os.path.join(base, path)
            if path in edited or (path in added and os.path.lexists(file)):
                kept.append(path)
                continue
            stale.append(path)
            if os.path.lexists(file) and (os.path.islink(file) or not os.path.isdir(file)):
                os.remove(file)
                try:
                    os.removedirs(os.path.dirname(file))   # only folders left empty, as reset --hard would
                except OSError:
                    pass
        present = set(run("ls-files", "-z", stdout=subprocess.PIPE, check=True).stdout.split(b"\\0"))
        run("checkout-index", "-f", "-z", "--stdin", input=b"".join(p + b"\\0" for p in stale if p in present), check=True)
        sys.stdout.buffer.write(b"RepoZest: files you edited during the rewrite were also changed by it, so they were left as you "
                                b"saved them. Review them before you commit: " + b", ".join(kept) + b"\\n")
        sys.stdout.flush()
        return ["git", "update-index", "-q", "--refresh"]
    def pinned(self, args, *rest, **kw):
        listed = not isinstance(args, (str, bytes)) and args
        if old and listed and list(args)[:2] == ["git", "reset"] and "--hard" in args:
            args = keeping_edits(kw.get("cwd"))
        if windows:
            if kw.get("shell") or "executable" in kw or not listed or list(args)[0] not in ("git", b"git"):
                raise SystemExit("RepoZest refused a program git-filter-repo tried to start: %r" % (args,))
            args = [git] + list(args)[1:]
        start(self, args, *rest, **kw)
    subprocess.Popen.__init__ = pinned
    old = subprocess.run(["git", "rev-parse", "--verify", "--quiet", "HEAD"], stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL).stdout.decode().strip()
    sys.argv = [script] + sys.argv[3:]
    runpy.run_path(script, run_name="__main__")
    """

    public func rewrite(_ repo: String) async throws {
        guard rules.identity.isSet else { throw Failure(String(localized: "Set your Git name and email first.")) }
        let f = rules.filterRepoArgs
        let refs = try await scopedRefs(repo)
        try await runFilterRepo(repo, (refs.map { ["--refs"] + $0 } ?? []) + f.args + ["--path-glob", "*.DS_Store", "--invert-paths", "--prune-empty", "never"], env: f.env,
                                shown: "git filter-repo (credit commits to \(rules.identity.line), remove AI co-author trailers and footers, remove .DS_Store files)"
                                    + (refs == nil ? "" : " on \(plural(refs!.count, "ref", "refs", english: true))"))
    }

    /// The full ref names in scope, or nil for everything.
    func scopedRefs(_ repo: String) async throws -> [String]? {
        guard !scope.isAll else { return nil }
        let heads = try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/heads"]).split(separator: "\n").map(String.init)
        var refs = scope.branches.map { names in heads.filter { names.contains(String($0.dropFirst("refs/heads/".count))) } } ?? heads
        if scope.tags { refs += try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/tags"]).split(separator: "\n").map(String.init) }
        guard !refs.isEmpty else { throw Failure(String(localized: "None of the chosen branches exist in this repository.")) }
        return refs
    }

    public func stripBigFiles(_ repo: String) async throws {
        try await runFilterRepo(repo, ["--strip-blobs-bigger-than", "95M"], shown: "git filter-repo --strip-blobs-bigger-than 95M")
    }

    /// Force-pushes every branch and tag in scope; `force: false` pushes only the current branch, as a normal push.
    public func push(_ repo: String, force: Bool = true) async throws -> PushResult {
        guard await !origin(repo).isEmpty else { return .failed(String(localized: "No origin remote.")) }
        // Large rewritten repos otherwise time out mid-push.
        let cfg = ["-c", "http.postBuffer=524288000", "-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=60"]
        for attempt in 1...3 {
            log("Push attempt \(attempt) of 3: \((repo as NSString).lastPathComponent)\n")
            var out = "", ok = true
            // Every attempt, whichever button started it, refuses to discard remote work it hasn't seen. Never --force:
            // the leases name the only remote values that may be overwritten.
            var leases: [String] = []
            if force {
                do { leases = try await checkForcePushSafe(repo); try await beforePushForTests?() }
                catch let error where attempt > 1 && !(error is RemoteAhead || error is RemoteTagMoved) {   // the connection is still down
                    if attempt < 3 { try await Task.sleep(for: retryDelay) }
                    continue
                }
            }
            let sets: [[String]] = if !force {
                [["origin", "HEAD"]]
            } else if let refs = try await scopedRefs(repo) {
                [["origin"] + refs]
            } else {
                [["origin", "refs/heads/*"], ["--tags", "origin"]]
            }
            for refs in sets where ok {
                // LC_ALL=C: a localized git would print sign-in errors that PushResult.classify can't match.
                let r = try await Tool.run("git", cfg + ["push", "--progress"] + leases + refs, in: repo,
                                           env: Self.englishEnv, log: log)
                out += r.out
                ok = r.code == 0
            }
            if ok { await recordPushed(repo); await trimUndo(repo); return .ok }
            if let fatal = PushResult.classify(out) { return fatal }
            if attempt < 3 { try await Task.sleep(for: retryDelay) }
        }
        return .failed(String(localized: "Push failed after 3 attempts. The console has the details."))
    }

    // MARK: Setup

    public func setup() async -> [SetupItem] {
        func version(_ tool: String, _ args: [String]) async -> String? {
            guard let r = try? await Tool.run(tool, args), r.code == 0 else { return nil }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let git = await version("git", ["--version"])
        let python = await version("python3", ["--version"])
        let filter = python == nil ? nil : await version("python3", ((try? Self.filterRepoCommand(filterRepo)) ?? [filterRepo]) + ["--version"])
        return [
            SetupItem(id: "git", kind: .tools, title: "Git", detail: git ?? Self.toolSource(git: true), ok: git != nil),
            SetupItem(id: "python", kind: .tools, title: "Python 3", detail: python ?? Self.toolSource(git: false), ok: python != nil),
            SetupItem(id: "filter", kind: .tools, title: "git-filter-repo",
                      detail: filter == nil ? String(localized: "The bundled copy needs Git and Python 3.") : String(localized: "Bundled with RepoZest"), ok: filter != nil),
            SetupItem(id: "identity", kind: .identity, title: String(localized: "Your Git identity"),
                      detail: rules.identity.isSet ? rules.identity.line : String(localized: "Set the name and email your commits should carry."), ok: rules.identity.isSet),
            SetupItem(id: "backups", kind: .backups, title: String(localized: "Backup folder"),
                      detail: backupProblem ?? backupBase ?? "", ok: backupProblem == nil),
        ]
    }
}

extension Engine {
    /// Where a missing tool comes from, for the setup list.
    static func toolSource(git: Bool) -> String {
        #if os(Windows)
        git ? "Install Git for Windows from git-scm.com." : "Install Python 3 from python.org."
        #else
        String(localized: "Comes with Apple's Command Line Tools.")
        #endif
    }

    /// `findRepos` off the caller's actor: walking a home folder can take seconds.
    @concurrent public static func findReposInBackground(under base: URL, hidden: Bool) async -> [String] {
        findRepos(under: base, hidden: hidden)
    }
}
