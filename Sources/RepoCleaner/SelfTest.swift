import Foundation

/// End-to-end check on throwaway repos: `RepoCleaner --selftest [backupBase]`.
func selfTest() async {
    func check(_ ok: Bool, _ what: String) { print("\(ok ? "PASS" : "FAIL") \(what)"); if !ok { exit(1) } }
    do {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rc-selftest-\(UUID().uuidString)").path
        let repo = "\(tmp)/rc-selftest-repo", bare = "\(tmp)/remote.git"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        func git(_ a: [String], _ dir: String = repo) async throws {
            let r = try await Tool.run("git", a, in: dir, log: { _ in })
            if r.code != 0 { throw Failure(r.out) }
        }
        var engine = Engine(retryDelay: .zero) { _ in }
        engine.backupBase = CommandLine.arguments.dropFirst(2).first ?? "\(tmp)/backups"
        let me = Identity(name: "Sole Owner", email: "owner@example.com")

        try await git(["init", "--bare", "-b", "main", bare], tmp)
        try await git(["init", "-b", "main"])
        try await git(["config", "user.name", "Other"]); try await git(["config", "user.email", "other@example.com"])
        try await git(["config", "commit.gpgsign", "false"]); try await git(["config", "core.hooksPath", "/dev/null"])
        try "a".write(toFile: "\(repo)/a", atomically: true, encoding: .utf8)
        try await git(["add", "-A"]); try await git(["commit", "-m", "one\n\nCo-Authored-By: Bot <bot@example.com>"])
        try await git(["tag", "v1"])
        try await git(["remote", "add", "origin", bare]); try await git(["push", "origin", "main", "v1"])

        var i = try await engine.inspect(repo)
        check(!i.isClean(me) && i.coauthorCommits == 1 && !i.dirty, "detects dirty history")
        try "b".write(toFile: "\(repo)/b", atomically: true, encoding: .utf8)
        var refused = false
        do { try await engine.rewrite(repo, as: me) } catch { refused = true }
        check(refused && FileManager.default.fileExists(atPath: "\(repo)/b"), "refuses to rewrite uncommitted work")
        try await engine.commitAll(repo)
        try await engine.checkRemoteNotAhead(repo)
        let dest = try await engine.backup(repo)
        check(FileManager.default.fileExists(atPath: "\(dest)/.git/HEAD") && engine.latestBackup(repo) != nil, "backup written")
        try await engine.rewrite(repo, as: me)
        i = try await engine.inspect(repo)
        check(i.isClean(me), "history rewritten to sole author, no trailers")
        check(i.origin == bare, "origin restored")
        check(try await engine.push(repo) == .ok, "force-push")
        check(try await engine.history(bare).authors == [me.line], "remote is clean")

        let other = "\(tmp)/other"
        try await git(["clone", bare, other], tmp)
        try await git(["-c", "user.name=x", "-c", "user.email=x@x", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                       "commit", "--allow-empty", "-m", "remote work"], other)
        try await git(["push", "origin", "main"], other)
        refused = false
        do { try await engine.checkRemoteNotAhead(repo) } catch { refused = true }
        check(refused, "refuses to overwrite unseen remote commits")

        try FileManager.default.createDirectory(atPath: "\(tmp)/node_modules/dep/.git", withIntermediateDirectories: true)
        let found = Engine.findRepos(under: URL(fileURLWithPath: tmp)).map { ($0 as NSString).lastPathComponent }
        check(found.contains("rc-selftest-repo") && found.contains("other") && !found.contains("dep") && !found.contains("remote.git"), "scan finds repos, skips node_modules and bare remotes")
        for d in [".hidden/hrepo/.git", ".cache/crepo/.git"] {
            try FileManager.default.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true)
        }
        let plain = Engine.findRepos(under: URL(fileURLWithPath: tmp)).map { ($0 as NSString).lastPathComponent }
        let withHidden = Engine.findRepos(under: URL(fileURLWithPath: tmp), hidden: true).map { ($0 as NSString).lastPathComponent }
        check(!plain.contains("hrepo") && withHidden.contains("hrepo") && !withHidden.contains("crepo") && withHidden.contains("other"),
              "hidden scan finds hidden repos, still skips caches")
        check(Engine.findRepos(under: URL(fileURLWithPath: repo)) == [repo], "scan of a repo folder returns that repo")

        let trap = "\(tmp)/trap.sh", marker = "\(tmp)/TRAP-RAN"
        try "#!/bin/sh\ntouch '\(marker)'\n".write(toFile: trap, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trap)
        try await git(["config", "core.fsmonitor", trap])
        _ = try await engine.inspect(repo)
        check(!FileManager.default.fileExists(atPath: marker), "repo config cannot run programs during inspection")

        try "* filter=evil\n".write(toFile: "\(repo)/.gitattributes", atomically: true, encoding: .utf8)
        try await git(["config", "filter.evil.clean", trap])
        _ = try await engine.inspect(repo, withStatus: false)
        check(!FileManager.default.fileExists(atPath: marker), "scan inspection runs no repo filter programs")

        let tree = try await Tool.run("git", ["mktree"], in: repo).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let forged = "tree \(tree)\nauthor a <a@a> 1700000000 +0000\ncommitter a <a@a> 1700000000 +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n AAAA\n -----END PGP SIGNATURE-----\n\nsigned\n"
        try forged.write(toFile: "\(tmp)/forged", atomically: true, encoding: .utf8)
        let sha = try await Tool.run("git", ["hash-object", "-t", "commit", "-w", "\(tmp)/forged"], in: repo).out.trimmingCharacters(in: .whitespacesAndNewlines)
        try await git(["update-ref", "refs/heads/signed", sha])
        try await git(["config", "log.showSignature", "true"]); try await git(["config", "gpg.program", trap])
        _ = try await engine.inspect(repo, withStatus: false)
        check(!FileManager.default.fileExists(atPath: marker), "forged signature cannot run gpg.program during scan")

        check(webURL("git@github.com:o/r.git")?.absoluteString == "https://github.com/o/r", "ssh web URL")
        check(redact("https://u:tok@github.com/o/r") == "https://github.com/o/r", "credential redaction")
        if engine.backupBase.hasPrefix("/Volumes/") { try? FileManager.default.removeItem(atPath: "\(engine.backupBase)/rc-selftest-repo") }
    } catch { check(false, "\(error)") }
}
