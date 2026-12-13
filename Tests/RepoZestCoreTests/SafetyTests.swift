import Foundation
import Testing
import Synchronization
@testable import RepoZestCore

private func shas(_ f: Fixture) async throws -> String {
    try await Fixture.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags"], in: f.repo)
}

@Test func footersAreCountedAndRemovedIdentically() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sole Owner", "owner@example.com",
                       "feature\n\nBody stays.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
    try await f.commit("Sole Owner", "owner@example.com", "docs: Generated with Claude, then edited by hand")
    let e = f.engine()
    #expect(try await e.inspect(f.repo).analysis.footers == 1, "a sentence that mentions a tool is not a footer")
    try await e.rewrite(f.repo)
    #expect(try await e.inspect(f.repo).isClean)
    let log = try await Fixture.git(["log", "--format=%B%x00"], in: f.repo)
    #expect(!log.contains("Generated with [Claude Code]"))
    #expect(log.contains("feature\n\nBody stays.\n"))
    #expect(log.contains("docs: Generated with Claude, then edited by hand"))
}

@Test func previewListsEveryChangeAndAIShareCountsTools() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let commits = try await f.engine().commits(f.repo)
    let plan = f.rules.plan(commits)
    #expect(plan.count == 4)
    #expect(plan.filter { $0.newAuthor == f.me.line }.count == 2)
    #expect(plan.flatMap(\.removedTrailers).count == 2)
    #expect(plan.allSatisfy { !$0.sha.isEmpty })
    let share = f.rules.aiShare(commits)
    #expect(share.commits == 4 && share.aiCommits == 3 && share.percent == 75)
    #expect(share.byTool == ["Claude Code": 2, "Cursor": 1])
    #expect(share.months.map(\.commits).reduce(0, +) == 4)
}

@Test func undoRestoresEveryRefAfterAClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let before = try await shas(f)
    let point = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    #expect(try await shas(f) != before)
    #expect(await e.undoPoint(f.repo)?.path == point)
    try await e.undo(f.repo)
    #expect(try await shas(f) == before)
    #expect(try await e.inspect(f.repo).analysis.trailers == 2)
    #expect(await e.undoPoint(f.repo) == nil, "an undo point is used once")
}

@Test func backupsAreCheckedPrunedAndRestored() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    let first = try await e.backup(f.repo)
    try await Task.sleep(for: .seconds(1.1))   // backup names are stamped to the second
    e.keepBackups = 1
    let second = try await e.backup(f.repo)
    #expect(e.backups(f.repo).map(\.path) == [second], "older backup pruned after the new one checked out")
    #expect(!FileManager.default.fileExists(atPath: first))
    // A backup of a different history fails the check.
    let other = try await Fixture.make(); defer { other.cleanup() }
    try await other.commit("Sole Owner", "owner@example.com", "extra")
    await #expect(throws: Failure.self) { try await e.verifyBackup(second, of: other.repo) }

    let head = try await Fixture.git(["rev-parse", "HEAD"], in: f.repo)
    try await e.rewrite(f.repo)
    let trashed = try await e.restore(f.repo, from: e.backups(f.repo)[0])
    defer { if let trashed { try? FileManager.default.removeItem(at: trashed) } }
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: f.repo) == head)
    #if os(Windows)
    #expect(trashed == nil, "the replaced folder went to the Recycle Bin")
    let parent = (f.repo as NSString).deletingLastPathComponent
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent).allSatisfy { !$0.contains("(replaced") }, "nothing left beside it")
    #else
    #expect(trashed.map { FileManager.default.fileExists(atPath: $0.path) } == true, "the replaced folder is in the Trash")
    #endif
    let usage = await Engine.backupUsage(in: "\(f.tmp)/backups")
    #expect(usage.count == 1 && usage[0].count == 1 && usage[0].bytes > 0)
}

@Test func largeFilesAreFoundBeforePushing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try Data(count: 5000).write(to: URL(fileURLWithPath: "\(f.repo)/big.bin")) }
    try await Fixture.git(["add", "big.bin"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "big"], in: f.repo)
    let found = try await f.engine().largeFiles(f.repo, over: 4000)
    #expect(found == [LargeFile(path: "big.bin", bytes: 5000)])
    #expect(try await f.engine().largeFiles(f.repo).isEmpty)
}

@Test func scopeLeavesTagsAndOtherBranchesAlone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["branch", "keep"], in: f.repo)
    let tagBefore = try await Fixture.git(["rev-parse", "v1"], in: f.repo)
    var e = f.engine()
    e.scope = Scope(branches: ["main"], tags: false)
    try await e.checkRemoteNotAhead(f.repo)   // as every clean does first; it records the tips a later force-push checks
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    #expect(try await e.inspect(f.repo).isClean, "clean within the scope")
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.repo) == tagBefore)
    #expect(try await Fixture.git(["rev-parse", "keep"], in: f.repo) == tagBefore)
    #expect(try await e.push(f.repo) == .ok)
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.bare) == Fixture.git(["rev-parse", "main"], in: f.repo))
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.bare) == tagBefore, "the remote tag was not pushed over")
}

@Test func secretsAreFoundAndRemovedButTheLocalFileStays() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "API_KEY=abc\n".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "let key = \"AKIAABCDEFGHIJKLMNOP\"\n".write(toFile: "\(f.repo)/config.swift", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "X=1\n".write(toFile: "\(f.repo)/.env.example", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "oops"], in: f.repo)
    let e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    #expect(Set(found.map(\.label)) == ["Environment file", "AWS access key"])
    #expect(!found.contains { $0.preview.contains("AKIAABCDEFGHIJKLMNOP") }, "previews are masked")
    try await e.removeSecrets(f.repo, found)
    #expect(try await e.scanSecrets(f.repo).isEmpty)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "API_KEY=abc\n", "the working .env is put back")
    #expect(try await Fixture.git(["status", "--porcelain"], in: f.repo).isEmpty, "and ignored locally")
    #expect(try await Fixture.git(["show", "HEAD:config.swift"], in: f.repo).contains("***REMOVED***"))
}

@Test func cleanedCommitsAreSignedAgain() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let key = "\(f.tmp)/signing"
    #if os(Windows)
    // Foundation's Windows command line drops an empty argument (-N ""), so Git's sh passes it to Git's ssh-keygen.
    _ = try await Tool.run(unix("sh"), ["-c", #"ssh-keygen -q -t ed25519 -N "" -f "$0""#, key])
    #else
    _ = try await Tool.run("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", key])
    #endif
    for (k, v) in [("gpg.format", "ssh"), ("user.signingkey", key)] { try await Fixture.git(["config", k, v], in: f.repo) }
    let e = f.engine()
    try await e.rewrite(f.repo)
    try await e.resign(f.repo)
    #expect(try await Fixture.git(["cat-file", "commit", "HEAD"], in: f.repo).contains("gpgsig"))
    let signed = try await Fixture.git(["log", "--format=%ae %H"], in: f.repo).split(separator: "\n")
    for line in signed {
        let parts = line.split(separator: " "), body = try await Fixture.git(["cat-file", "commit", String(parts[1])], in: f.repo)
        #expect(body.contains("gpgsig") == (parts[0] == "owner@example.com"), "only your own commits are signed")
    }
    #expect(try await Fixture.git(["for-each-ref", "refs/original"], in: f.repo).isEmpty)
    #expect(try await e.inspect(f.repo).isClean)
    #expect(!signed.isEmpty)
}

@Test func mailmapCreditsWithoutRewriting() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let before = try await Fixture.git(["rev-parse", "HEAD~0"], in: f.repo)
    #expect(try await e.writeMailmap(f.repo) == 2)
    #expect(try await Fixture.git(["rev-parse", "HEAD~1"], in: f.repo) == before, "history is untouched, one commit added")
    let mapped = try await Fixture.git(["check-mailmap", "Claude <noreply@anthropic.com>", "Old Me <me-old@example.com>", "Other Person <other@example.com>"], in: f.repo)
    #expect(mapped == "Sole Owner <owner@example.com>\nSole Owner <owner@example.com>\nOther Person <other@example.com>\n")
    #expect(try await e.writeMailmap(f.repo) == 0)
    #expect(try await e.push(f.repo, force: false) == .ok)
}

@Test func commitHookCleansNewCommits() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.installHook(f.repo)
    #expect(await e.hookState(f.repo) == .installed)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/new.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "new.txt"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-q", "-m",
                           "new\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-authored-by: Pat Human <pat@example.com>"],
                          in: f.repo)
    #expect(try await Fixture.git(["log", "-1", "--format=%B"], in: f.repo) == "new\n\nCo-authored-by: Pat Human <pat@example.com>\n\n")
    try await e.removeHook(f.repo)
    #expect(await e.hookState(f.repo) == .none)
    try await Fixture.git(["config", "core.hooksPath", ".husky"], in: f.repo)
    if case .blocked = await e.hookState(f.repo) {} else { Issue.record("another tool's hooks are left alone") }
}

@Test func cleaningTextMatchesTheRewrite() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let message = "feat: x\n\nBody.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-authored-by: Pat Human <pat@example.com>\nCo-authored-by: Me <me-old@example.com>"
    try await f.commit("Sole Owner", "owner@example.com", message)
    try await f.engine().rewrite(f.repo)
    let rewritten = try await Fixture.git(["log", "-1", "--format=%B"], in: f.repo)
    #expect(f.rules.clean(text: message) + "\n" == rewritten, "Swift and the filter-repo callback clean a message identically")
}

@Test func protectionBodyKeepsEverySettingButForcePush() throws {
    let get = """
    {"required_status_checks":{"strict":true,"contexts":["ci"],"checks":[{"context":"ci","app_id":null},{"context":"lint","app_id":15368}]},
     "enforce_admins":{"enabled":true},"required_pull_request_reviews":{"dismiss_stale_reviews":true,"required_approving_review_count":1,
     "dismissal_restrictions":{"users":[{"login":"pat"}],"teams":[],"apps":[]}},
     "restrictions":{"users":[],"teams":[{"slug":"core"}],"apps":[]},"allow_force_pushes":{"enabled":false},"lock_branch":{"enabled":false}}
    """
    let g = try JSONSerialization.jsonObject(with: Data(get.utf8)) as! [String: Any]
    let put = GitHub.putBody(g, allowForce: true), back = GitHub.putBody(g, allowForce: nil)
    #expect(put["allow_force_pushes"] as? Bool == true && back["allow_force_pushes"] as? Bool == false)
    #expect(back["enforce_admins"] as? Bool == true)
    #expect(((back["required_status_checks"] as? [String: Any])?["checks"] as? [[String: Any]])?.first?["context"] as? String == "ci")
    let checks = (back["required_status_checks"] as? [String: Any])?["checks"] as? [[String: Any]]
    #expect(checks?.compactMap { $0["app_id"] as? Int } == [-1, 15368], "any source stays any source")
    #expect(((back["required_pull_request_reviews"] as? [String: Any])?["dismissal_restrictions"] as? [String: Any])?["users"] as? [String] == ["pat"])
    #expect((back["restrictions"] as? [String: Any])?["teams"] as? [String] == ["core"])
    #expect(GitHub.slug("git@github.com:Owner/Repo.git")! == ("owner", "repo"))
}

@Test func finderFilesDontBlockUndoButOtherUntrackedFilesDo() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let before = try await shas(f)
    _ = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    try Tool.exclusive { try "kept".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    await #expect(throws: Failure.self) { try await e.undo(f.repo) }
    #expect(try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8) == "kept")
    try FileManager.default.removeItem(atPath: "\(f.repo)/notes.txt")
    try Tool.exclusive { try "Finder".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await e.undo(f.repo)
    #expect(try await shas(f) == before)
}

@Test func backupOfARepositoryMissingOnlyTheEmptyTreeStillChecksOut() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    // A commit whose tree is the empty tree, which git never stored: fsck reports "missing tree" and exits 2.
    let c = try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit-tree", "4b825dc642cb6eb9a060e54bf8d69288fbee4904", "-m", "empty"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try await Fixture.git(["update-ref", "refs/heads/empty", c], in: f.repo)
    try? FileManager.default.removeItem(atPath: "\(f.repo)/.git/objects/4b/825dc642cb6eb9a060e54bf8d69288fbee4904")
    #expect(try await Tool.run("git", ["fsck", "--no-dangling", "--no-progress"], in: f.repo).code != 0)
    let backup = try await e.backup(f.repo)   // backup() runs the check
    #expect(FileManager.default.fileExists(atPath: backup))
    // The excuse covers the empty tree alone: a real object missing beside it still fails.
    let tree = try await Fixture.git(["rev-parse", "HEAD^{tree}"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    try FileManager.default.removeItem(atPath: "\(f.repo)/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
}

@Test func backupMissingARealObjectFailsTheCheck() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let tree = try await Fixture.git(["rev-parse", "HEAD^{tree}"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    try FileManager.default.removeItem(atPath: "\(f.repo)/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
}

@Test func backupProgressIsKeptPerRepository() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    #expect(await e.backupProgress(f.repo) == nil)
    Engine.written.withLock { $0[f.repo] = 4096 }; defer { Engine.written.withLock { $0[f.repo] = nil } }
    #expect(await e.backupProgress(f.repo) == 4096)
    // Keyed by the repository's full path: another repository never reads this one's progress.
    let other = try await Fixture.make(); defer { other.cleanup() }
    #expect(await e.backupProgress(other.repo) == nil)
}

@Test func backupWithADamagedPackFailsTheFsckCheck() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    // One large blob, packed, then 16 bytes overwritten in the middle of the pack. git fsck reports this only on
    // stderr, and the commit count still matches because counting commits never reads a blob.
    var noise = Data(count: 400_000); for i in noise.indices { noise[i] = UInt8.random(in: 0...255) }
    try noise.write(to: URL(fileURLWithPath: "\(f.repo)/noise.bin"))
    _ = try await Fixture.git(["add", "noise.bin"], in: f.repo)
    _ = try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit", "-qm", "noise"], in: f.repo)
    _ = try await Fixture.git(["repack", "-adq"], in: f.repo)
    let dir = "\(f.repo)/.git/objects/pack"
    let pack = try #require(try FileManager.default.contentsOfDirectory(atPath: dir).first { $0.hasSuffix(".pack") })
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: "\(dir)/\(pack)")
    let h = try FileHandle(forUpdating: URL(fileURLWithPath: "\(dir)/\(pack)"))
    try h.seek(toOffset: h.seekToEnd() / 2); try h.write(contentsOf: Data(repeating: 0x5a, count: 16)); try h.close()
    do { _ = try await e.backup(f.repo); Issue.record("a backup with a damaged pack passed the check") }
    catch let failure as Failure { #expect(failure.message.contains("git fsck"), "\(failure.message)") }
}

@Test func backupRecordsTheArchiveItIsWritingForProgress() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    var big = Data(count: 96_000_000); big[0] = 1
    try big.write(to: URL(fileURLWithPath: "\(f.repo)/big.bin"))
    // Polled from its own thread: on a busy machine a Task can go unscheduled for the whole write, which failed once on CI.
    let seen = Mutex(Int64(0)), stop = Mutex(false)
    let repo = f.repo
    Thread.detachNewThread {
        while !stop.withLock({ $0 }) {
            if let n = Engine.written.withLock({ $0[repo] }) { seen.withLock { $0 = max($0, n) } }
            Thread.sleep(forTimeInterval: 0.0002)
        }
    }
    let dest = try await e.backup(f.repo)
    stop.withLock { $0 = true }   // the count is cleared by now, so a last look by the thread changes nothing
    #expect(seen.withLock { $0 } > 0, "progress was readable while the archive was being written")
    // The archive on disk is whole: every byte tar produced was written, and it lists the big file.
    #expect(try await Tool.run("tar", ["-tf", dest]).out.contains("big.bin"))
    let size = try #require(try FileManager.default.attributesOfItem(atPath: dest)[.size] as? Int64)
    #expect(size > 96_000_000 && seen.withLock { $0 } <= size)
    #expect(await e.backupProgress(f.repo) == nil, "and is cleared once the backup ends")
}

#if !os(Windows)   // these lock a file or folder with POSIX permissions, which Windows ignores
@Test func backupToAFolderThatCannotBeWrittenFailsAndLeavesNoPartial() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    #expect((try FileManager.default.contentsOfDirectory(atPath: folder)).isEmpty)
    #expect(await e.backupProgress(f.repo) == nil)
}
#endif

#if !os(Windows)   // POSIX permissions again
@Test func backupFailsWhenTarCannotReadAFileAndLeavesNoPartial() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let secret = "\(f.repo)/unreadable.bin"
    try Data(count: 10).write(to: URL(fileURLWithPath: secret))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret) }
    // tar streams the rest of the archive and then exits nonzero: the backup must not be kept.
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    let folder = try #require(e.backupFolder(f.repo))
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).isEmpty)
}
#endif

@Test func backupFolderInsideTheRepositoryIsRefused() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    e.backupBase = "\(f.repo)/Backups"
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/Backups"))
}

@Test func backupRemovesFinderFilesFromInsideGitSoTheCheckPasses() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let stray = ["\(f.repo)/.git/.DS_Store", "\(f.repo)/.git/refs/.DS_Store", "\(f.repo)/.git/refs/heads/.DS_Store"]
    for path in stray { try Data("Finder".utf8).write(to: URL(fileURLWithPath: path)) }
    let backup = try await f.engine().backup(f.repo)   // backup() runs git fsck on the copy, which rejects refs/.DS_Store
    #expect(FileManager.default.fileExists(atPath: backup))
    #expect(stray.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
}
