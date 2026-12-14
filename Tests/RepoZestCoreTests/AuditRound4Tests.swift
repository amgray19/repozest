import Foundation
import Synchronization
import Testing
@testable import RepoZestCore

/// A workspace with Sam Owner's profile in front of a Fixture repository, and a serve session on it.
private final class Round4: @unchecked Sendable {
    let f: Fixture
    let data: URL
    let suite = "rz-round4-\(UUID().uuidString)"
    var ws: Workspace

    init(_ f: Fixture) throws {
        self.f = f
        data = URL(fileURLWithPath: f.tmp).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let d = UserDefaults(suiteName: suite)!
        d.set(false, forKey: "backupsEnabled")
        ws = Workspace(dataFolder: data, defaults: d, filterRepo: Fixture.filterRepo, warn: { _ in })
    }

    func finish() { UserDefaults.standard.removePersistentDomain(forName: suite); f.cleanup() }
    func ask(_ server: Server, _ line: String, emit: @escaping LineSink = { _ in }) async -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(await server.reply(to: line, emit: emit).utf8))) as? [String: Any] ?? [:]
    }
    func path(_ p: String) -> String { p.replacingOccurrences(of: "\\", with: "/") }
}

private func message(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["message"] as? String }

@Test func aStopThatAMethodSwallowsStillAnswersStopped() async throws {
    let f = try await Fixture.make()
    let r = try Round4(f); defer { r.finish() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    try r.ws.add([f.repo])
    // `list` records a killed git call as that repository's error and returns normally. The stop goes out on its first log
    // line, which the kept copy below produces from inside the method.
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/repocleaner/keep-x", withIntermediateDirectories: true)
    let server = Server(workspace: r.ws, version: "dev")
    let reply = await r.ask(server, #"{"id":5,"method":"list"}"#) { _ in server.stop(.int(5)) }
    #expect(message(reply) == "Stopped.")
}

@Test func inspectAndListBringBackChangesACutShortCleanSetAside() async throws {
    for method in ["inspect", "list"] {
        let f = try await Fixture.make()
        let r = try Round4(f); defer { r.finish() }
        try Data("one\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/notes.txt"))
        try await f.commit("Sam Owner", "sam@example.com", "one")
        try r.ws.add([f.repo])
        try Data("edited\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/notes.txt"))
        _ = try await f.engine().setAside(f.repo)
        _ = await r.ask(Server(workspace: r.ws, version: "dev"), #"{"id":1,"method":"\#(method)","params":{"path":"\#(r.path(f.repo))"}}"#)
        let now = try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8)
        #expect(now.hasPrefix("edited"), "\(method)")
    }
}

@Test func aCombineAfterASafetyCopyKeepsOneUndoPoint() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "base")
    try await Fixture.git(["push", "-q", "-u", "origin", "HEAD:main"], in: f.repo)
    try await f.commit("Sam Owner", "sam@example.com", "theirs")
    try await Fixture.git(["push", "-q", "origin", "HEAD:main"], in: f.repo)
    try await Fixture.git(["reset", "-q", "--hard", "HEAD~1"], in: f.repo)
    try await f.commit("Sam Owner", "sam@example.com", "mine")
    let e = f.engine()
    try await e.saveUndo(f.repo)   // the safety copy the app takes first
    try await e.combineWithRemote(f.repo)
    try await e.undo(f.repo)
    #expect(await e.undoPoint(f.repo) == nil)
}

@Test func usingACleanedRemoteCanBeUndoneWithoutForce() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    try await Fixture.git(["push", "-q", "-u", "origin", "HEAD:main"], in: f.repo)
    // The remote's copy is rewritten: the same files under another message.
    let tree = try await Fixture.git(["rev-parse", "HEAD^{tree}"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let rewritten = try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit-tree", tree, "-m", "cleaned"], in: f.repo)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    try await Fixture.git(["push", "-q", "--force", "origin", "\(rewritten):refs/heads/main"], in: f.repo)
    let e = f.engine()
    try await e.saveUndo(f.repo)
    try await e.takeRemote(f.repo)
    #expect(try await e.undoLosses(f.repo).isEmpty)
}

@Test func originComesBackAfterARewriteWasKilled() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    try await Fixture.git(["push", "-q", "-u", "origin", "HEAD:main"], in: f.repo)
    let branch = try await Fixture.git(["symbolic-ref", "--short", "HEAD"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let e = f.engine()
    let url = await e.origin(f.repo)
    // What a kill leaves: the settings saved, origin removed.
    try await e.saveOrigin(f.repo, await e.originSettings(f.repo))
    try await Fixture.git(["remote", "remove", "origin"], in: f.repo)
    _ = try await e.recoverAside(f.repo)
    #expect(await e.origin(f.repo) == url)
    #expect(try await Fixture.git(["config", "branch.\(branch).remote"], in: f.repo).hasPrefix("origin"))
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/.git/repocleaner/origin-settings.json"))
}

@Test func aSavedOriginNeverOverridesOneSetSince() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let e = f.engine()
    try await e.saveOrigin(f.repo, await e.originSettings(f.repo))
    try await Fixture.git(["remote", "set-url", "origin", "https://example.com/new.git"], in: f.repo)
    _ = try await e.recoverAside(f.repo)
    #expect(await e.origin(f.repo) == "https://example.com/new.git")
    #expect(try await Fixture.git(["config", "--get-all", "remote.origin.url"], in: f.repo) == "https://example.com/new.git\n")
}

@Test func secretValuesNeverReachDiskDuringTheRewrite() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let token = "ghp_" + String(repeating: "a1B2", count: 9)
    try Data("key = \(token)\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/config.txt"))
    try await f.commit("Sam Owner", "sam@example.com", "one")
    // A stand-in filter-repo that records what it was handed.
    let script = "\(f.tmp)/fake-filter-repo", seen = "\(f.tmp)/seen"
    try Data("""
    import os, sys
    path = sys.argv[sys.argv.index("--replace-text") + 1]
    with open(os.fsencode(path), "rb") as rules:
        text = rules.read()
    open(r"\(seen)", "w").write("%s %d" % (os.path.exists(path), len(text)))
    """.utf8).write(to: URL(fileURLWithPath: script))
    let e = Engine(backupBase: nil, filterRepo: script, rules: f.rules, retryDelay: .zero) { _ in }
    let found = try await e.scanSecrets(f.repo).filter { $0.kind == .token }
    try #require(!found.isEmpty)
    _ = try await e.removeSecrets(f.repo, found)
    let parts = try String(contentsOfFile: seen, encoding: .utf8).split(separator: " ")
    #expect(parts.first == "False")
    #expect(Int(parts.last ?? "0")! > token.count)
}

@Test func anAbandonedPartialBackupIsRemovedAndAFreshOneKept() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let e = f.engine()
    try await e.backup(f.repo)
    let folder = try #require(e.backupFolder(f.repo))
    let old = "\(folder)/backup-20200101000000.tar.partial", live = "\(folder)/backup-\(Engine.stamp(Date(timeIntervalSinceNow: -60))).tar.partial"
    for p in [old, live] { try Data("x".utf8).write(to: URL(fileURLWithPath: p)) }
    try await e.backup(f.repo)
    #expect(!FileManager.default.fileExists(atPath: old))
    #expect(FileManager.default.fileExists(atPath: live))
}

@Test func aDroppedPollDoesNotEndTheBrowserSignIn() async throws {
    let code = GitHub.DeviceCode(userCode: "A", verificationUri: URL(string: "https://github.com/login/device")!,
                                 deviceCode: "d", interval: 5, expiresIn: 60)
    let polls = Mutex(0)
    let token = try await GitHub.finishDeviceFlow(code) {
        if polls.withLock({ $0 += 1; return $0 }) == 1 { throw URLError(.networkConnectionLost) }
        return GitHub.DevicePoll(accessToken: "t", error: nil, interval: nil)
    }
    #expect(token == "t")
}

@Test func theRepositoryListWaitsForAnotherWriter() async throws {
    let f = try await Fixture.make()
    let r = try Round4(f); defer { r.finish() }
    let held = try #require(try FileLock(r.data.appendingPathComponent("repos.json.lock").path, wait: 0))
    let wrote = Mutex(false)
    let ws = r.ws
    // Its own thread: a blocked wait must not take one of the test runner's.
    DispatchQueue.global().async { var w = ws; if (try? w.add(["/one"])) != nil { wrote.withLock { $0 = true } } }
    try await Task.sleep(for: .milliseconds(400))
    #expect(!wrote.withLock { $0 })
    held.release()
    for _ in 0..<200 where !wrote.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
    #expect(wrote.withLock { $0 })
}

@Test func aStoppedCloneKeepsTheFinishedOnesAndRemovesThePartialOne() async throws {
    let f = try await Fixture.make()
    let r = try Round4(f); defer { r.finish() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let into = "\(f.tmp)/clones"
    try FileManager.default.createDirectory(atPath: into, withIntermediateDirectories: true)
    let source = URL(fileURLWithPath: f.repo).absoluteString
    // The second never finishes: its "remote" takes the connection and says nothing.
    let silent = Process(), out = Pipe()
    silent.executableURL = URL(fileURLWithPath: try Tool.path("python3"))
    silent.arguments = ["-c", "import socket, time\ns = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(); print(s.getsockname()[1], flush=True); time.sleep(120)"]
    silent.standardOutput = out
    try Tool.exclusive { try silent.run() }
    defer { silent.terminate() }
    let port = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let picks = try ["first": source, "second": "http://127.0.0.1:\(port)/second.git"].sorted { $0.key < $1.key }.map { name, url in
        try JSONDecoder().decode(GitHubRepo.self, from: Data(#"{"name":"\#(name)","fullName":"sam/\#(name)","private":false,"fork":false,"forksCount":0,"cloneUrl":"\#(url)","owner":{"login":"sam"},"defaultBranch":"main","htmlUrl":""}"#.utf8))
    }
    let ws = r.ws
    let said = Mutex(""), over = Mutex(false)
    let cloning = Task { defer { over.withLock { $0 = true } }; return try await ws.clone(picks, into: into, log: { line in said.withLock { $0 += line } }) }
    while !FileManager.default.fileExists(atPath: "\(into)/second"), !over.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
    try #require(!over.withLock { $0 }, "the second clone ended on its own: \(said.withLock { $0 })")
    cloning.cancel()
    try await Task.sleep(for: .milliseconds(500))
    silent.terminate()   // git's transport helper outlives the killed git until its connection drops
    let done = try await cloning.value
    #expect(done.added.count == 1 && done.added[0].hasSuffix("first"))
    #expect(!FileManager.default.fileExists(atPath: "\(into)/second"))
}

/// A repository with one commit and an edit that a cut-short clean left set aside.
private func setAsideFixture() async throws -> Fixture {
    let f = try await Fixture.make()
    try Data("one\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/notes.txt"))
    try await f.commit("Sam Owner", "sam@example.com", "one")
    try Data("edited\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/notes.txt"))
    _ = try await f.engine().setAside(f.repo)
    return f
}

private func notes(_ f: Fixture) throws -> String { try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8) }

/// The lock as another process would hold it.
private func otherProcess(_ f: Fixture) throws -> FileLock {
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/repocleaner", withIntermediateDirectories: true)
    return try #require(try FileLock("\(f.repo)/.git/repocleaner/rewrite.lock", wait: 0))
}

@Test func listNeverRecoversInTheRepositoryAroundAListedFolder() async throws {
    let f = try await setAsideFixture()
    let r = try Round4(f); defer { r.finish() }
    try FileManager.default.createDirectory(atPath: "\(f.repo)/inner", withIntermediateDirectories: true)
    try r.ws.add([r.path(f.repo) + "/inner/."])   // a folder that lost its .git, spelled so Git's walk up is not refused
    _ = await r.ask(Server(workspace: r.ws, version: "dev"), #"{"id":1,"method":"list"}"#)
    #expect(try notes(f).hasPrefix("one"))
}

@Test func aFailedOriginRecoveryStillBringsBackSetAsideChanges() async throws {
    let f = try await setAsideFixture(); defer { f.cleanup() }
    let e = f.engine()
    try await e.saveOrigin(f.repo, await e.originSettings(f.repo))
    try await Fixture.git(["remote", "remove", "origin"], in: f.repo)
    try Data().write(to: URL(fileURLWithPath: "\(f.repo)/.git/config.lock"))
    await #expect(throws: (any Error).self) { try await e.recoverAside(f.repo) }
    #expect(try notes(f).hasPrefix("edited"))
}

@Test func aSavedOriginIsAppliedOnlyWhileFreshAndSaysWhat() async throws {
    for age in [0.0, 7200] {
        let f = try await Fixture.make(); defer { f.cleanup() }
        try await f.commit("Sam Owner", "sam@example.com", "one")
        try await Fixture.git(["remote", "set-url", "origin", "https://sam:hunter2@example.com/r.git"], in: f.repo)
        let said = Mutex("")
        let e = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: f.rules, retryDelay: .zero) { line in said.withLock { $0 += line } }
        try await e.saveOrigin(f.repo, await e.originSettings(f.repo))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)],
                                              ofItemAtPath: "\(f.repo)/.git/repocleaner/origin-settings.json")
        try await Fixture.git(["remote", "remove", "origin"], in: f.repo)
        _ = try await e.recoverAside(f.repo)
        #expect(await e.origin(f.repo).isEmpty == (age > 0))
        let log = said.withLock { $0 }
        #expect(log.contains("https://example.com/r.git") && !log.contains("hunter2"), "\(age)")
    }
}

@Test func aRewriteWaitsForAnotherProcessesCheck() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let held = try otherProcess(f)
    nonisolated(unsafe) let lock = held
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { lock.release() }
    try await f.engine().stripBigFiles(f.repo)
}

@Test func onlyAHeldFileIsReportedAsInUse() throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("rz-none-\(UUID().uuidString)/x.lock").path
    #expect(throws: (any Error).self) { _ = try FileLock(missing, wait: 0) }
}

@Test func recoveryLeavesSetAsideChangesWhileAnotherProcessRewrites() async throws {
    let f = try await setAsideFixture(); defer { f.cleanup() }
    let held = try otherProcess(f)
    #expect(try await f.engine().recoverAside(f.repo) == false)
    #expect(try notes(f).hasPrefix("one"))
    held.release()
    #expect(try await f.engine().recoverAside(f.repo))
    #expect(try notes(f).hasPrefix("edited"))
}

@Test func aCleanHoldsTheRepositoryFromStartToFinish() async throws {
    let f = try await Fixture.make()
    let r = try Round4(f); defer { r.finish() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let sam = Profile(label: "Personal", identity: Identity(name: "Sam Owner", email: "sam@example.com"))
    try r.ws.setProfiles([sam], defaultID: sam.id)
    try r.ws.add([try await r.ws.root(f.repo, log: { _ in })])
    var ws = r.ws
    let free = Mutex<Bool?>(nil)
    let path = "\(f.repo)/.git/repocleaner/rewrite.lock"
    ws.afterBackupForTests = { free.withLock { $0 = (try? FileLock(path, wait: 0)) != nil } }
    _ = try await ws.clean(f.repo, push: false, backups: false, log: { _ in })
    #expect(free.withLock { $0 } == false)
}

@Test func anOldSafetyCopyIsNotReused() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "one")
    let e = f.engine()
    let point = try await e.saveUndo(f.repo)
    #expect(await e.hasUnusedUndoPoint(f.repo))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: point)
    #expect(await !e.hasUnusedUndoPoint(f.repo))
}

@Test func setAsideChangesNeverComeBackInAnotherWorktree() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let linked = "\(f.tmp)/linked"
    try await Fixture.git(["worktree", "add", "-q", "-b", "side", linked], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(whereSeparator: \.isNewline).map(String.init)[0]
    try Tool.exclusive { try "edited".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    #expect(try await e.recoverAside(linked) == false)
    #expect(try await Fixture.git(["status", "--porcelain"], in: linked).isEmpty)
    #expect(try await e.recoverAside(f.repo))
}
