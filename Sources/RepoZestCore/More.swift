import Foundation

/// What a clean did to a throwaway copy, checked against the preview.
public struct TrialResult: Sendable, Equatable {
    public let planned: Int
    /// What is left in the copy after the clean: should be no AI lines and nothing left to claim.
    public let left: Analysis
    /// Commits whose author after the clean isn't the one the preview promised.
    public let mismatches: [String]
    public var ok: Bool { mismatches.isEmpty && left.trailers == 0 && left.footers == 0 && left.toClaim == 0 }
}

/// How many commits on the default branch count toward a GitHub contribution graph.
public struct GraphCount: Sendable, Equatable {
    public let yours: Int, total: Int
}

extension Engine {
    // MARK: Test run

    /// Cleans a copy in a temporary folder, the same way a real clean would, and compares the result with the preview.
    /// The repository itself isn't touched.
    public func trialRun(_ repo: String) async throws -> TrialResult {
        let before = try await commits(repo)
        let plan = rules.plan(before, finderCommits: try await finderCommits(repo))
        return try await scratch { dir in
            let copy = dir + "/copy"
            // A mirror carries every ref; hooks and config are not copied.
            try await must("git", ["clone", "--mirror", "--no-local", "--quiet", repo, copy + "/.git"], shown: "git clone --mirror (test copy)")
            try await must("git", ["config", "core.bare", "false"], in: copy)
            try await must("git", ["reset", "--hard", "--quiet"], in: copy)
            try await rewrite(copy)
            let after = try await commits(copy)
            var expected: [String: [String]] = [:]
            let planned = Dictionary(plan.map { ($0.sha, $0) }, uniquingKeysWith: { a, _ in a })
            for c in before {
                let email = planned[c.sha]?.newAuthor.flatMap(Self.emailIn) ?? c.authorEmail
                expected[Self.key(c), default: []].append(email.lowercased())
            }
            var mismatches: [String] = []
            for c in after {
                let k = Self.key(c)
                if let i = expected[k]?.firstIndex(of: c.authorEmail.lowercased()) { expected[k]?.remove(at: i) }
                else { mismatches.append(String(localized: "\(isolated(c.subject)): author \(isolated(c.authorName)) <\(isolated(c.authorEmail))>")) }
            }
            return TrialResult(planned: plan.count, left: rules.analyze(after), mismatches: mismatches)
        }
    }

    static func key(_ c: Commit) -> String { "\(Int(c.date.timeIntervalSince1970))|\(c.subject)" }
    static func emailIn(_ line: String) -> String? {
        guard let a = line.lastIndex(of: "<"), let b = line.lastIndex(of: ">"), a < b else { return nil }
        return String(line[line.index(after: a)..<b])
    }

    // MARK: New commits only

    /// Cleans only commits that aren't on the remote yet, so nothing anyone has pulled changes and no force-push is needed.
    /// Returns how many commits were rewritten. Needs a clean working tree, like every rewrite.
    public func cleanUnpushed(_ repo: String, dryRun: Bool = false) async throws -> Int {
        let remotes = try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/remotes/origin"])
            .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/HEAD") }
        var heads = try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/heads"]).split(separator: "\n").map(String.init)
        if let chosen = scope.branches { heads = heads.filter { chosen.contains(String($0.dropFirst("refs/heads/".count))) } }
        let exclude = remotes.map { "^" + $0 }
        var refs: [String] = [], count = 0
        for h in heads {
            let shas = try await git(repo, ["rev-list", h] + exclude).split(separator: "\n").map(String.init)
            guard !shas.isEmpty else { continue }
            let mine = Set(shas)
            let pending = try await commits(repo, revisions: [h] + exclude).filter { mine.contains($0.sha) }
            let changes = rules.plan(pending).count
            if changes > 0 { refs.append(h); count += changes }
        }
        guard !refs.isEmpty, !dryRun else { return count }
        let f = rules.filterRepoArgs
        try await runFilterRepo(repo, ["--refs"] + refs + exclude + f.args, env: f.env,
                                shown: "git filter-repo (clean \(plural(count, "new commit", "new commits", english: true)), nothing already pushed)")
        return count
    }

    func commits(_ repo: String, revisions: [String]) async throws -> [Commit] {
        var e = self
        e.scope = Scope()
        return try await e.commits(repo, rawRevisions: revisions)
    }

    // MARK: Set changes aside

    static let asideRef = "refs/repocleaner/aside"

    /// Stashes uncommitted and untracked changes under a ref of RepoZest's own, so a clean can run on a clean tree.
    /// Returns the stash commit, or nil when there was nothing to set aside.
    public func setAside(_ repo: String) async throws -> String? {
        guard try await !git(repo, Self.trackedChanges).isEmpty else { return nil }
        // A leftover ref holds earlier changes (custom refs have no reflog); overwriting it would lose them.
        if let old = try? await git(repo, ["rev-parse", "--verify", "--quiet", Self.asideRef]), !old.isEmpty {
            throw Failure(String(localized: "Changes you set aside earlier are still saved under \(Self.asideRef). Put them back first: run \("git stash apply \(Self.asideRef)") in the repository, then \("git update-ref -d \(Self.asideRef)")."))
        }
        // Git recreates a modified tracked file at the umask mode when it stashes and again when it applies, so a secret kept at
        // 0600 would come back 0644: the modes are written down first, next to the ref, and narrowed back after the apply.
        await saveAsideModes(repo)
        let before = (try? await git(repo, ["rev-parse", "--verify", "--quiet", "refs/stash"])) ?? ""
        try await noteAsideOwner(repo)
        try await must("git", ["stash", "push", "--include-untracked", "--quiet", "-m", "RepoZest: set aside during a clean", "--", ".", ":(glob,exclude)**/.DS_Store"], in: repo)   // the rewrite deletes those files, so a stashed edit could not come back
        let sha = (try? await git(repo, ["rev-parse", "--verify", "--quiet", "refs/stash"])) ?? ""
        // Stash saves nothing for some changes (a submodule pointer); refs/stash is then still the user's own entry.
        guard !sha.isEmpty, sha != before else { await dropAsideModes(repo); return nil }
        try await must("git", ["update-ref", Self.asideRef, sha], in: repo)
        try await must("git", ["stash", "drop", "--quiet"], in: repo)
        return sha
    }

    func asideModesFile(_ repo: String) async -> String? { try? await undoFolder(repo) + "/aside-modes.json" }

    /// The permission bits of every dirty tracked regular file (a link or anything else is skipped), saved owner-only in the git folder.
    func saveAsideModes(_ repo: String) async {
        guard let file = await asideModesFile(repo) else { return }
        let dirty = ((try? await git(repo, ["diff", "--name-only", "-z", "HEAD", "--", ".", ":(glob,exclude)**/.DS_Store"])) ?? "")
            .split(separator: "\0").map(String.init)
        var modes: [String: Int] = [:]
        for path in dirty {
            let attrs = try? FileManager.default.attributesOfItem(atPath: "\(repo)/\(path)")   // lstat: a link reports as a link
            if attrs?[.type] as? FileAttributeType == .typeRegular, let mode = attrs?[.posixPermissions] as? Int { modes[path] = mode & 0o777 }
        }
        // An older record must never outlive a failed save: removeSecrets reads these as exact modes, so a stale wider one could widen a file.
        await dropAsideModes(repo)
        guard !modes.isEmpty, let data = try? JSONEncoder().encode(modes) else { return }
        do {
            let folder = (file as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let handle = try createExclusive(file, mode: 0o600)
            try afterModesCreatedForTests?(file)
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            await dropAsideModes(repo)
            log("The file modes of your changes were not saved (\(error.localizedDescription)), so a restored file may be more readable than it was.\n")
        }
    }

    func asideModes(_ repo: String) async -> [String: Int] {
        guard let file = await asideModesFile(repo), let data = FileManager.default.contents(atPath: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    func dropAsideModes(_ repo: String) async {
        if let file = await asideModesFile(repo) { try? FileManager.default.removeItem(atPath: file) }
    }

    /// Puts set-aside changes back. On a conflict the changes stay saved under the ref, and the error says how to get them.
    public func putBack(_ repo: String) async throws {
        guard let sha = try? await git(repo, ["rev-parse", "--verify", "--quiet", Self.asideRef]), !sha.isEmpty else { return }
        // An untracked file the stash holds may already be back on disk, byte for byte (removeSecrets restores a kept secret): git
        // refuses to restore over it. Move those aside for the apply and put each back after with its own mode, which a stash can't keep.
        // Every way out narrows restored files back to the modes they had: never wider than what is there now, only regular files that
        // exist (one the clean deleted, or a link, is left alone; chmod would follow a link). Running it twice changes nothing.
        let savedModes = await asideModes(repo)
        defer {
            for (path, saved) in savedModes {
                let disk = "\(repo)/\(path)", attrs = try? FileManager.default.attributesOfItem(atPath: disk)
                guard attrs?[.type] as? FileAttributeType == .typeRegular, let now = attrs?[.posixPermissions] as? Int else { continue }
                let narrowed = now & saved & 0o777
                if narrowed != now & 0o777 { try? FileManager.default.setAttributes([.posixPermissions: narrowed], ofItemAtPath: disk) }
            }
        }
        var held: [(path: String, data: Data, mode: NSNumber)] = []
        var restored = false
        /// Writes each held file back, created at its final mode (never wider, even for an instant). Runs once.
        func restoreHeld() throws {
            guard !restored else { return }
            restored = true
            var firstError: Error?
            for h in held {
                do {
                    let disk = "\(repo)/\(h.path)"
                    if FileManager.default.fileExists(atPath: disk) {
                        try FileManager.default.setAttributes([.posixPermissions: h.mode], ofItemAtPath: disk)   // git wrote it
                        continue
                    }
                    try FileManager.default.createDirectory(atPath: (disk as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    let handle = try createExclusive(disk, mode: h.mode.uint16Value)
                    try handle.write(contentsOf: h.data)
                    try handle.close()
                    try FileManager.default.setAttributes([.posixPermissions: h.mode], ofItemAtPath: disk)   // exact bits, past the umask
                } catch {
                    firstError = firstError ?? error
                    log("Could not put \(h.path) back on disk: \(error.localizedDescription). It is saved under \(Self.asideRef).\n")
                }
            }
            if let firstError { throw firstError }
        }
        // Every way out puts held files back; the normal path does it first, so a failure there still stops before the ref is dropped.
        defer { try? restoreHeld() }
        let untracked = (try? await git(repo, ["ls-tree", "-r", "-z", "\(sha)^3"])) ?? ""
        do {
            for entry in untracked.split(separator: "\0") {
                // "<mode> blob <sha>\t<path>": only plain files; a symlink or a submodule entry is never recreated as a file.
                let parts = entry.split(separator: "\t", maxSplits: 1).map(String.init)
                let head = parts.first?.split(separator: " ").map(String.init) ?? []
                guard parts.count == 2, head.count == 3, head[1] == "blob", ["100644", "100755"].contains(head[0]) else { continue }
                let path = parts[1], disk = "\(repo)/\(path)"
                // A symlink or folder on disk is left alone; the stat comes before any git process.
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: disk), attrs[.type] as? FileAttributeType == .typeRegular,
                      let mode = attrs[.posixPermissions] as? NSNumber,
                      let now = FileManager.default.contents(atPath: disk),
                      let saved = await asideCopy(repo, path), now == saved.data else { continue }
                try FileManager.default.removeItem(atPath: disk)
                held.append((path, now, mode))
            }
            try afterHoldForTests?()
        } catch {
            try? restoreHeld()
            throw error
        }
        // The apply runs under a restrictive umask, in its own shell: a secret git writes (one that wasn't held) is never world-readable
        // before anything can fix it. umask(2) in this process would change every other thread's new files, so it is not used.
        func stashApply(_ args: [String]) async throws -> Int32 {
            #if !os(Windows)
            if !held.isEmpty {
                return try await Tool.run("sh", ["-c", "umask 077; exec \"$@\"", "sh", "git"] + Tool.gitHardening + ["stash", "apply"] + args, in: repo, log: log).code
            }
            #endif
            return try await Tool.run("git", ["stash", "apply"] + args, in: repo, log: log).code
        }
        var applied = try await stashApply(["--index", sha]) == 0
        if !applied {
            // A tracked file the clean deleted (a removed secret) conflicts as modify/delete. The edited copy is already on disk:
            // drop it from the index so it stays there, untracked like the copy removeSecrets keeps.
            let unmerged = try await git(repo, ["diff", "--name-only", "--diff-filter=U", "-z"]).split(separator: "\0").map(String.init)
            var gone: [String] = []
            for path in unmerged where try await Tool.run("git", Tool.gitHardening + ["cat-file", "-e", "HEAD:\(path)"], in: repo).code != 0 { gone.append(path) }
            if !unmerged.isEmpty, gone.count == unmerged.count {
                try await must("git", ["rm", "--cached", "--quiet", "--"] + gone, in: repo)
                applied = true
            } else if unmerged.isEmpty {
                applied = try await stashApply([sha]) == 0
            }
        }
        try restoreHeld()
        guard applied else {
            throw Failure(String(localized: "Your uncommitted changes couldn't be put back cleanly. They are saved: run \("git stash apply \(Self.asideRef)") in the repository."))
        }
        try await must("git", ["update-ref", "-d", Self.asideRef], in: repo)
        await dropAsideModes(repo)   // the defer above has already read them
    }

    // MARK: Contribution graph

    /// Commits on a branch whose author is, or after a clean becomes, one of your addresses.
    public func graphCount(_ repo: String, branch: String) async throws -> GraphCount {
        let all = try await commits(repo, revisions: ["refs/heads/\(branch)"])
        let yours = all.filter { rules.isMine($0.authorEmail) || rules.claimed($0.authorName, $0.authorEmail) }.count
        return GraphCount(yours: yours, total: all.count)
    }
}

extension Rules {
    /// The AI identities in RepoZest's published list that are safe to use: exact addresses (matched with their brackets,
    /// so a longer address can't match) and GitHub app names ending in [bot]. Anything else is dropped.
    /// Returns nil when the data doesn't decode, so callers keep their last good list. Accepts a bare array or `{"identities": [...]}`.
    public static func remoteAI(_ data: Data) -> [String]? {
        struct Entry: Decodable { let identity: String }
        struct Wrapped: Decodable { let identities: [Entry] }
        let decoder = JSONDecoder()
        guard let list = (try? decoder.decode([Entry].self, from: data)) ?? (try? decoder.decode(Wrapped.self, from: data))?.identities else { return nil }
        return list.compactMap { e in
            let s = e.identity.trimmingCharacters(in: .whitespaces).lowercased()
            if isAddress(s) { return "<\(s)>" }
            if s.hasSuffix("[bot]"), s.count > 5, !s.contains(where: { $0.isWhitespace || "<>@".contains($0) }) { return s }
            return nil
        }
    }
}

/// True when `a` is a later dotted version than `b` (missing parts count as 0).
public func isNewerVersion(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

/// The downloaded app's version must equal the announced release and be newer than the running copy.
public func versionMatchesRelease(_ downloaded: String, release: String, current: String) -> Bool {
    !downloaded.isEmpty && !isNewerVersion(release, than: downloaded) && !isNewerVersion(downloaded, than: release)
        && isNewerVersion(downloaded, than: current)
}

/// True when a daily check is due. A stored date in the future (clock once set ahead) counts as due.
public func checkIsDue(last: Date?, now: Date = Date(), interval: TimeInterval = 86_400) -> Bool {
    guard let last else { return true }
    let age = now.timeIntervalSince(last)
    return age > interval || age < 0
}

/// Creates a new file that must not exist yet and opens it for writing, born at `mode`: open(2) takes the mode at creation, so
/// it is never wider, even for an instant (the umask can only clear more bits). Windows has no POSIX modes and ignores it.
func createExclusive(_ path: String, mode: UInt16) throws -> FileHandle {
    #if os(Windows)
    // The CRT's narrow open reads the path in the ANSI code page, not UTF-8, so a non-ASCII name lands under garbled text: use the
    // wide call. It accepts only the read and write permission bits, and O_BINARY keeps the bytes as they are.
    var fd: Int32 = -1
    let permissions = Int32(mode) & 0o200 != 0 ? _S_IREAD | _S_IWRITE : _S_IREAD
    _ = path.withCString(encodedAs: UTF16.self) { _wsopen_s(&fd, $0, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _SH_DENYNO, permissions) }
    guard fd >= 0 else { throw Failure("\(path): \(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription)") }
    #else
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, mode_t(mode))
    guard fd >= 0 else { throw Failure("\(path): \(String(cString: strerror(errno)))") }
    #endif
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

extension Engine {
    /// Why this folder holds something the remote doesn't, or nil when deleting it loses nothing.
    /// The undo point's bundle is left out on purpose: it is the history a clean removed.
    public func onlyHere(_ repo: String) async throws -> String? {
        if try await !git(repo, ["--no-optional-locks", "status", "--porcelain", "--untracked-files=all", "--ignored"]).isEmpty {
            return "it has uncommitted, untracked, or ignored files"
        }
        let common = try await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        if FileManager.default.fileExists(atPath: "\(common)/modules") { return "it has submodules" }
        let kept = (try? FileManager.default.contentsOfDirectory(atPath: try await undoFolder(repo))) ?? []
        if kept.contains(where: { $0.hasPrefix("keep-") }) { return "it holds a saved copy of an edited file from an earlier clean" }
        // Status says nothing about edits to a file marked assume-unchanged (a lowercase tag) or skip-worktree (S).
        if try await git(repo, ["ls-files", "-v"]).split(separator: "\n").contains(where: { $0.first.map { $0.isLowercase || $0 == "S" } == true }) {
            return "it has files marked assume-unchanged or skip-worktree, whose edits Git doesn't show"
        }
        // A repository committed inside this one, with or without .gitmodules: its commits are not on this remote.
        if try await git(repo, ["ls-files", "-s"]).split(separator: "\n").contains(where: { $0.hasPrefix("160000 ") }) { return "it has submodules" }
        if try await git(repo, ["worktree", "list", "--porcelain"]).components(separatedBy: "\n").filter({ $0.hasPrefix("worktree ") }).count > 1 {
            return "it has extra worktrees"
        }
        // Asked of the remote itself: tracking refs can be stale.
        guard let listing = try? await git(repo, ["ls-remote", "--heads", "--tags", "--refs", "origin"]) else { return "the remote couldn't be reached" }
        var remote: [String: String] = [:]
        for line in listing.split(separator: "\n") {
            let f = line.split(separator: "\t")
            if f.count == 2 { remote[String(f[1])] = String(f[0]) }
        }
        var tips = ["HEAD"]
        for line in try await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)"]).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard f.count == 2, !f[1].hasPrefix("refs/remotes/") else { continue }
            if f[1].hasPrefix("refs/tags/") {
                if remote[f[1]] != f[0] { return "the tag \(f[1].dropFirst("refs/tags/".count)) isn't on the remote" }
            } else { tips.append(f[1]) }
        }
        var known: [String] = []
        for sha in Set(remote.values) where (try? await git(repo, ["cat-file", "-e", "\(sha)^{commit}"])) != nil { known.append(sha) }
        for tip in tips {
            var only = true
            // One at a time keeps the command line short however many refs the remote has.
            if let sha = try? await git(repo, ["rev-parse", "--verify", "--quiet", "\(tip)^{commit}"]) {
                only = !known.contains(sha)
                for r in known where only { only = (try? await git(repo, ["merge-base", "--is-ancestor", sha, r])) == nil }
            }
            if only { return "\(tip) has commits that aren't on the remote" }
        }
        // A commit reset away or left on a deleted branch lives only in a reflog. Only your own refs' reflogs: a tracking
        // ref's still names what the remote held before a clean was pushed. On stdin, since there can be many.
        let past = try await git(repo, ["log", "-g", "--format=%H"] + tips + ["--"]).split(separator: "\n").map(String.init)
        if !past.isEmpty {
            let left = try await Tool.run("git", Tool.gitHardening + ["rev-list", "--max-count=1", "--stdin"], in: repo,
                                          input: Data((past + known.map { "^\($0)" }).map { $0 + "\n" }.joined().utf8))
            if left.code != 0 { return "its reflog couldn't be checked" }
            if !left.out.isEmpty { return "its reflog has commits that aren't on the remote" }
        }
        return nil
    }
}
