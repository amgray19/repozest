import Foundation
import Testing
@testable import RepoZestCore

private func out(_ args: [String], _ dir: String) async throws -> String {
    try await Fixture.git(args, in: dir).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func write(_ text: String, _ path: String) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Tool.exclusive { try text.write(toFile: path, atomically: true, encoding: .utf8) }
}

private func commitFiles(_ f: Fixture, _ files: [String: String]) async throws {
    for (path, text) in files { try write(text, "\(f.repo)/\(path)") }
    try await Fixture.git(["add", "-A", "-f"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "-c", "commit.gpgsign=false",
                           "commit", "-qm", "files"], in: f.repo)
}

/// A commit someone else made on top of origin/main, already in the bare repository under a side branch.
private func theirCommit(_ f: Fixture) async throws -> String {
    let sha = try await out(["-c", "user.name=Pat", "-c", "user.email=pat@example.com", "commit-tree", "main^{tree}", "-p", "main", "-m", "theirs"], f.bare)
    try await Fixture.git(["update-ref", "refs/heads/side", sha], in: f.bare)
    return sha
}

@Test func aPushBetweenTheCheckAndTheForcePushIsNotOverwritten() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    let theirs = try await theirCommit(f)
    let bare = f.bare
    e.beforePushForTests = { try await Fixture.git(["update-ref", "refs/heads/main", theirs], in: bare) }
    await #expect(throws: RemoteAhead.self) { _ = try await e.push(f.repo) }
    #expect(try await out(["rev-parse", "main"], f.bare) == theirs)
}

@Test func aTagMovedOnTheRemoteIsNotOverwritten() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    let theirs = try await theirCommit(f)
    try await Fixture.git(["update-ref", "refs/tags/v1", theirs], in: f.bare)
    await #expect(throws: RemoteTagMoved.self) { _ = try await e.push(f.repo) }
    #expect(try await out(["rev-parse", "v1"], f.bare) == theirs)
}

@Test func aTagMovedOnTheRemoteStopsTheCleanBeforeItStarts() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["update-ref", "refs/tags/v1", try await theirCommit(f)], in: f.bare)
    await #expect(throws: RemoteTagMoved.self) { try await f.engine().checkRemoteNotAhead(f.repo) }
}

@Test func theAppsOwnRewrittenTagsStillPush() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    #expect(try await e.push(f.repo) == .ok)
    #expect(try await out(["rev-parse", "v1"], f.bare) == out(["rev-parse", "v1"], f.repo))
}

@Test func editsSavedWhileHistoryIsRewrittenSurvive() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commitFiles(f, ["kept.txt": "old\n", "gone.txt": "bye\n"])
    let e = f.engine()
    // The callback runs inside filter-repo, so these edits land after the clean-tree check and before its reset.
    try await e.runFilterRepo(f.repo, ["--invert-paths", "--path", "gone.txt",
                                       "--message-callback", "open('kept.txt', 'wb').write(b'edited\\n')\nreturn message + b' x'"], shown: "test")
    #expect(try String(contentsOfFile: "\(f.repo)/kept.txt", encoding: .utf8) == "edited\n")
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/gone.txt"), "the rewrite still updates the other files")
    #expect(try await out(["status", "--porcelain"], f.repo) == "M kept.txt")
}

@Test func anEditToAFileTheRewriteRemovesIsLeftOnDisk() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commitFiles(f, ["gone.txt": "bye\n"])
    try await f.engine().runFilterRepo(f.repo, ["--invert-paths", "--path", "gone.txt",
                                                "--message-callback", "open('gone.txt', 'wb').write(b'edited\\n')\nreturn message"], shown: "test")
    #expect(try String(contentsOfFile: "\(f.repo)/gone.txt", encoding: .utf8) == "edited\n")
}

#if !os(Windows)   // making a symbolic link needs rights there
@Test(arguments: [".git", ".git/objects"]) func aLinkedGitFolderIsNotBackedUp(part: String) async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try FileManager.default.moveItem(atPath: "\(f.repo)/\(part)", toPath: "\(f.tmp)/store")
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/\(part)", withDestinationPath: "\(f.tmp)/store")
    for mode in BackupMode.allCases {
        await #expect(throws: Failure.self) { try await f.engine(mode).backup(f.repo) }
    }
}

@Test func aLinkedMailmapIsNeverReadOrReplaced() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try write("PRIVATE\n", "\(f.tmp)/secret")
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/.mailmap", withDestinationPath: "\(f.tmp)/secret")
    let head = try await out(["rev-parse", "HEAD"], f.repo)
    await #expect(throws: Failure.self) { try await f.engine().writeMailmap(f.repo) }
    #expect(try await out(["rev-parse", "HEAD"], f.repo) == head)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: "\(f.repo)/.mailmap") == "\(f.tmp)/secret")
}
#endif

@Test(arguments: [nil, "Sam Owner <sam@example.com> <s@example.com>\n"])
func aFailedMailmapCommitIsUndoneAndTheRetryCommits(mine: String?) async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let path = "\(f.repo)/.mailmap"
    if let mine { try write(mine, path) }
    let status = try await out(["status", "--porcelain"], f.repo)
    // A signing program that isn't there fails the commit on every platform.
    _ = try await out(["config", "commit.gpgsign", "true"], f.repo)
    _ = try await out(["config", "gpg.program", "\(f.tmp)/no-gpg"], f.repo)
    await #expect(throws: Failure.self) { try await f.engine().writeMailmap(f.repo) }
    #expect((try? String(contentsOfFile: path, encoding: .utf8)) == mine)
    #expect(try await out(["status", "--porcelain"], f.repo) == status)
    _ = try await out(["config", "commit.gpgsign", "false"], f.repo)
    #expect(try await f.engine().writeMailmap(f.repo) > 0)
    #expect(try await out(["status", "--porcelain", "--", ".mailmap"], f.repo) == "")
}

@Test func aBorrowingRepositoryIsNotBackedUp() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try write("\(f.bare)/objects\n", "\(f.repo)/.git/objects/info/alternates")
    await #expect(throws: Failure.self) { try await f.engine().backup(f.repo) }
}

@Test func aMailmapThatIsNotUTF8KeepsItsLines() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let old = Data([0x4A, 0x6F, 0x73, 0xE9, 0x20]) + Data("<jose@example.com> <j@example.com>\n".utf8)
    try old.write(to: URL(fileURLWithPath: "\(f.repo)/.mailmap"))
    #expect(try await f.engine().writeMailmap(f.repo) > 0)
    #expect(try Data(contentsOf: URL(fileURLWithPath: "\(f.repo)/.mailmap")).starts(with: old))
}

@Test(arguments: BackupMode.allCases) func venvNamesInGitAndTrackedFilesAreBackedUp(mode: BackupMode) async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commitFiles(f, ["venv/mod.py": "x\n", "sub/a.txt": "a\n"])
    for ref in ["refs/heads/fix/venv", "refs/heads/node_modules", "refs/tags/venv"] { try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo) }
    try write("dep\n", "\(f.repo)/node_modules2/keep")
    try write("dep\n", "\(f.repo)/sub/node_modules/dep.js")
    try write("dep\n", "\(f.repo)/.venv/lib")
    let e = f.engine(mode)
    let dest = try await e.backup(f.repo)
    let listing = mode == .archive ? try await Tool.run("tar", ["-tf", dest]).out
        : (FileManager.default.enumerator(atPath: dest)?.compactMap { $0 as? String } ?? []).joined(separator: "\n").replacingOccurrences(of: "\\", with: "/")
    for kept in ["venv/mod.py", "refs/heads/fix/venv", "refs/heads/node_modules", "refs/tags/venv", "node_modules2/keep"] {
        #expect(listing.contains(kept), "\(kept)")
    }
    #expect(!listing.contains("dep.js") && !listing.contains(".venv/lib"), "untracked dependency folders are still left out")
}

#if !os(Windows)   // Windows allows neither a backslash nor these in a name
@Test(arguments: BackupMode.allCases, ["app [v2]", "back\\slash"]) func patternCharactersInTheFolderNameBackUpAndRestore(mode: BackupMode, name: String) async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let repo = "\(f.tmp)/\(name)"
    try FileManager.default.moveItem(atPath: f.repo, toPath: repo)
    try write("dep\n", "\(repo)/[x]/node_modules/dep.js")
    let e = f.engine(mode)
    let head = try await out(["rev-parse", "HEAD"], repo)
    let dest = try await e.backup(repo)
    try await e.rewrite(repo)
    let trashed = try await e.restore(repo, from: e.backups(repo)[0])
    defer { if let trashed { try? FileManager.default.removeItem(at: trashed) } }
    #expect(try await out(["rev-parse", "HEAD"], repo) == head)
    #expect(!FileManager.default.fileExists(atPath: "\(repo)/[x]/node_modules"), "\(dest)")
}
#endif

@Test func aSecretFileSharingContentWithAnotherNameIsFound() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commitFiles(f, ["a.txt": "same\n", "id_rsa": "same\n", "a/server.pem": "key\n", "b/server.pem": "key\n"])
    let e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    #expect(Set(found.map(\.path)).isSuperset(of: ["id_rsa", "a/server.pem", "b/server.pem"]))
    try await e.removeSecrets(f.repo, found)
    #expect(try await e.scanSecrets(f.repo).isEmpty)
}

@Test func cleaningNewCommitsKeepsToTheChosenBranches() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["checkout", "-q", "-b", "wip"], in: f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "wip\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    var e = f.engine()
    e.scope = Scope(branches: ["main"])
    let wip = try await out(["rev-parse", "wip"], f.repo)
    #expect(try await e.cleanUnpushed(f.repo) == 0)
    #expect(try await out(["rev-parse", "wip"], f.repo) == wip)
}

@Test func theCommandLineRefusesWhenBackupsAreOnWithNoFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let suite = "rz-nofolder-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
    let ws = Workspace(dataFolder: URL(fileURLWithPath: "\(f.tmp)/data"), defaults: defaults, filterRepo: Fixture.filterRepo, warn: { _ in })
    let head = try await out(["rev-parse", "HEAD"], f.repo)
    for run in [{ _ = try await ws.clean(f.repo, push: false, backups: true, log: { _ in }) },
                { _ = try await ws.combine(f.repo, backups: true, log: { _ in }) }] as [@Sendable () async throws -> Void] {
        do { try await run(); Issue.record("ran with no backup folder") }
        catch { #expect(Workspace.message(error) == "Choose a backup folder in Settings.") }
    }
    #expect(try await out(["rev-parse", "HEAD"], f.repo) == head)
}

@Test func githubRequestsNeverReachADiskCache() throws {
    #expect(GitHub.session.configuration.urlCache == nil)
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardized.path
    for file in FileManager.default.enumerator(atPath: sources)?.compactMap({ $0 as? String }) ?? [] where file.hasSuffix(".swift") {
        let text = try String(contentsOfFile: "\(sources)/\(file)", encoding: .utf8)
        #expect(!text.contains("URLSession.shared."), "\(file)")
    }
}
