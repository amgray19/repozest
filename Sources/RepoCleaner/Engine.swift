import Foundation

struct Failure: Error { let message: String; init(_ m: String) { message = m } }
struct Identity: Equatable, Sendable { var name = "", email = ""
    var line: String { "\(name) <\(email)>" }
    var isSet: Bool { !name.isEmpty && !email.isEmpty } }

typealias Log = @Sendable (String) -> Void

/// Hide credentials embedded in remote URLs before they reach the UI or the log.
func redact(_ s: String) -> String {
    s.replacingOccurrences(of: #"(https?://)[^/@\s]+@"#, with: "$1", options: .regularExpression)
}

func webURL(_ remote: String) -> URL? {
    var s = redact(remote)
    s = s.replacingOccurrences(of: #"^(ssh://)?git@([^:/]+)[:/]"#, with: "https://$2/", options: .regularExpression)
    if s.hasSuffix(".git") { s.removeLast(4) }
    return s.hasPrefix("http") ? URL(string: s) : nil
}

enum Tool {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin",
                       "/Library/Frameworks/Python.framework/Versions/Current/bin", "/usr/bin", "/bin"]
    static func path(_ name: String) throws -> String {
        for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/\(name)") { return "\(d)/\(name)" }
        throw Failure("\(name) not found. Install it with: brew install \(name)")
    }

    /// Runs a tool off the main thread. With `log`, stdout and stderr are merged and streamed.
    static func run(_ name: String, _ args: [String], in dir: String? = nil,
                    env: [String: String] = [:], log: Log? = nil) async throws -> (code: Int32, out: String) {
        let exe = try path(name)
        // A repo's own config can name programs for read-only git to run (core.fsmonitor, gpg.program via
        // log.showSignature); scanned repos are untrusted. Neither override affects commits or pushes.
        let args = name == "git" ? ["-c", "core.fsmonitor=false", "-c", "log.showSignature=false"] + args : args
        return try await Task.detached {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
            var e = ProcessInfo.processInfo.environment
            e["PATH"] = dirs.joined(separator: ":")
            e["GIT_TERMINAL_PROMPT"] = "0"   // a GUI app has no terminal: fail instead of hanging
            e["GIT_PAGER"] = "cat"
            e["GIT_SSH_COMMAND"] = e["GIT_SSH_COMMAND"] ?? "ssh -o BatchMode=yes"
            p.environment = e.merging(env) { $1 }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = pipe
            p.standardError = log == nil ? FileHandle.nullDevice : pipe
            try p.run()
            var all = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                all.append(chunk)
                log?(redact(String(decoding: chunk, as: UTF8.self).replacingOccurrences(of: "\r", with: "\n")))
            }
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: all, as: UTF8.self))
        }.value
    }
}

struct Inspection: Sendable {
    var origin = ""
    var dirty = false
    var coauthorCommits = 0
    var authors: [String] = []
    var latestBackup: String?
    func isClean(_ id: Identity) -> Bool { coauthorCommits == 0 && authors.allSatisfy { $0 == id.line } }
}

enum PushResult: Equatable { case ok, tooLarge, protected, failed(String) }

struct Engine: Sendable {
    var backupBase = "/Volumes/Leftward Labs/RepoBackups"
    var retryDelay: Duration = .seconds(3)
    let log: Log

    /// Query that must succeed.
    private func git(_ repo: String, _ args: [String]) async throws -> String {
        let r = try await Tool.run("git", args, in: repo)
        guard r.code == 0 else { throw Failure("git \(args.joined(separator: " ")) failed (\(r.code))") }
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Streamed command that must succeed.
    private func must(_ tool: String, _ args: [String], in repo: String? = nil, env: [String: String] = [:]) async throws {
        log("$ \(tool) \(redact(args.joined(separator: " ")))\n")
        let r = try await Tool.run(tool, args, in: repo, env: env, log: log)
        guard r.code == 0 else { throw Failure("\(tool) failed (exit \(r.code)). See the console.") }
    }

    static func identity() async -> Identity {
        func get(_ k: String) async -> String {
            ((try? await Tool.run("git", ["config", "--global", k]))?.out ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return await Identity(name: get("user.name"), email: get("user.email"))
    }
    static func save(_ id: Identity) async throws {
        for (k, v) in [("user.name", id.name), ("user.email", id.email)] {
            guard try await Tool.run("git", ["config", "--global", k, v]).code == 0 else { throw Failure("Could not save \(k)") }
        }
    }

    func root(of path: String) async -> String? {
        try? await git(path, ["rev-parse", "--show-toplevel"])
    }

    func origin(_ repo: String) async -> String {
        (try? await git(repo, ["config", "--get", "remote.origin.url"])) ?? ""
    }

    func history(_ repo: String) async throws -> (coauthors: Int, authors: [String]) {
        let co = try await git(repo, ["log", "--all", "--grep=Co-Authored-By:", "-i", "--oneline"])
        let au = try await git(repo, ["log", "--all", "--format=%an <%ae>"])
        return (co.split(separator: "\n").count, Set(au.split(separator: "\n").map(String.init)).sorted())
    }

    func latestBackup(_ repo: String) -> String? {
        let dir = "\(backupBase)/\((repo as NSString).lastPathComponent)"
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return items.filter { !$0.hasPrefix(".") && !$0.hasSuffix(".partial") }.max()
    }

    /// `withStatus: false` is for repos the user has not chosen yet: `git status` can run the repo's own
    /// filter programs, while log, config and rev-parse run none.
    func inspect(_ repo: String, withStatus: Bool = true) async throws -> Inspection {
        let h = try await history(repo)
        let status = withStatus ? try await git(repo, ["--no-optional-locks", "status", "--porcelain"]) : ""
        return await Inspection(origin: origin(repo), dirty: !status.isEmpty,
                                coauthorCommits: h.coauthors, authors: h.authors, latestBackup: latestBackup(repo))
    }

    /// Git repositories under `base`, not descending into a repo or into folders that never hold one.
    static func findRepos(under base: URL, maxDepth: Int = 4, hidden: Bool = false) -> [String] {
        let fm = FileManager.default
        if fm.fileExists(atPath: base.appendingPathComponent(".git").path) { return [base.path] }
        // Hidden caches and tool installs are full of third-party clones.
        let skip: Set<String> = ["Library", "Applications", "node_modules", "venv", "Pods", "DerivedData", "build", "dist", "vendor",
                                 ".Trash", ".cache", ".npm", ".nvm", ".cargo", ".rustup", ".pyenv", ".gradle", ".m2", ".cocoapods",
                                 ".venv", ".build", ".local", ".oh-my-zsh", ".vscode", ".cursor", ".docker", ".expo", ".swiftpm", "plugins"]
        let options: FileManager.DirectoryEnumerationOptions = hidden ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants]
        guard let e = fm.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { return [] }
        var found: [String] = []
        while let url = e.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            if skip.contains(url.lastPathComponent) { e.skipDescendants(); continue }
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { found.append(url.path); e.skipDescendants() }
            else if e.level >= maxDepth { e.skipDescendants() }
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var nasMounted: Bool {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? [])
            .contains { $0.path == "/Volumes/Leftward Labs" }
    }

    func commitAll(_ repo: String) async throws {
        try await must("git", ["add", "-A"], in: repo)
        try await must("git", ["commit", "-m", "Save uncommitted changes before history cleanup"], in: repo)
    }

    /// A force-push silently discards remote commits we never pulled, so refuse up front.
    func checkRemoteNotAhead(_ repo: String) async throws {
        guard await !origin(repo).isEmpty else { return }
        try await must("git", ["fetch", "--prune", "--tags", "origin"], in: repo)
        let refs = try await git(repo, ["for-each-ref", "--format=%(refname:lstrip=3)", "refs/remotes/origin"])
        for b in refs.split(separator: "\n").map(String.init) where b != "HEAD" {
            // Remote-only branches are fine: filter-repo turns them into local branches and rewrites them.
            guard try await Tool.run("git", ["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: repo).code == 0 else { continue }
            if try await Tool.run("git", ["merge-base", "--is-ancestor", "refs/remotes/origin/\(b)", "refs/heads/\(b)"], in: repo).code != 0 {
                throw Failure("origin/\(b) has commits your local \(b) does not. Pull or reconcile first.")
            }
        }
    }

    @discardableResult
    func backup(_ repo: String) async throws -> String {
        // A linked worktree or submodule keeps its history elsewhere, so copying the folder would back up nothing.
        let common = try await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        let own = URL(fileURLWithPath: repo).appendingPathComponent(".git").resolvingSymlinksInPath().path
        let trees = try await git(repo, ["worktree", "list", "--porcelain"]).components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }
        guard URL(fileURLWithPath: common).resolvingSymlinksInPath().path == own, trees.count == 1 else {
            throw Failure("Linked worktrees or submodule checkout: remove extra worktrees (git worktree list) first.")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        let parent = "\(backupBase)/\((repo as NSString).lastPathComponent)"
        var dest = "\(parent)/backup-\(f.string(from: Date()))"
        while FileManager.default.fileExists(atPath: dest) { dest += "-1" }
        let partial = dest + ".partial"   // renamed only after rsync succeeds
        try FileManager.default.createDirectory(atPath: partial, withIntermediateDirectories: true)
        try await must("rsync", ["-a", "--exclude=.venv", "--exclude=venv", "--exclude=node_modules", repo + "/", partial + "/"])
        try FileManager.default.moveItem(atPath: partial, toPath: dest)
        log("Backup saved: \(dest)\n")
        return dest
    }

    private func filterRepo(_ repo: String, _ args: [String], env: [String: String] = [:]) async throws {
        // filter-repo --force hard-resets the tree: uncommitted work would be destroyed.
        guard try await git(repo, ["status", "--porcelain"]).isEmpty else { throw Failure("Uncommitted changes: history was not rewritten.") }
        let url = await origin(repo)
        let result: Result<Void, Error>
        do { try await must("git-filter-repo", ["--force"] + args, in: repo, env: env); result = .success(()) }
        catch { result = .failure(error) }
        // filter-repo removes origin; restore it even if it failed partway.
        if !url.isEmpty, await origin(repo).isEmpty { try await must("git", ["remote", "add", "origin", url], in: repo) }
        try result.get()
    }

    func rewrite(_ repo: String, as id: Identity) async throws {
        guard id.isSet else { throw Failure("Set your global Git identity first.") }
        try await filterRepo(repo, [
            "--name-callback", #"import os; return os.environ["SOLE_NAME"].encode("utf-8")"#,
            "--email-callback", #"import os; return os.environ["SOLE_EMAIL"].encode("utf-8")"#,
            "--message-callback", #"""
            import re
            return re.sub(rb"(?im)^co-authored-by:[^\n]*\n?", b"", message).strip() + b"\n"
            """#,
        ], env: ["SOLE_NAME": id.name, "SOLE_EMAIL": id.email])
    }

    func stripBigFiles(_ repo: String) async throws {
        try await filterRepo(repo, ["--strip-blobs-bigger-than", "95M"])
    }

    func push(_ repo: String) async throws -> PushResult {
        guard await !origin(repo).isEmpty else { return .failed("No origin remote.") }
        let cfg = ["-c", "http.postBuffer=524288000", "-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=60"]
        for attempt in 1...3 {
            log("Push attempt \(attempt) of 3: \(repo)\n")
            var out = "", ok = true
            for refs in [["origin", "refs/heads/*"], ["--tags", "origin"]] where ok {
                let r = try await Tool.run("git", cfg + ["push", "--progress", "--force"] + refs, in: repo, log: log)
                out += r.out
                ok = r.code == 0
            }
            if ok { return .ok }
            // Retrying cannot fix either of these.
            if out.contains("exceeds GitHub's file size limit") { return .tooLarge }
            if out.contains("protected branch hook declined") { return .protected }
            if attempt < 3 { try await Task.sleep(for: retryDelay) }
        }
        return .failed("Push failed after 3 attempts. See the console.")
    }
}
