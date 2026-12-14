import Foundation
import Synchronization
import Testing
@testable import RepoZestCore

/// A data folder with Sam Owner's profile, a backup folder, and an isolated defaults suite, in front of a Fixture repository.
private final class Session: @unchecked Sendable {
    let f: Fixture
    let data: URL
    let suite = "rz-serve-\(UUID().uuidString)"
    var ws: Workspace
    let lines = Mutex<[String]>([])

    init(_ f: Fixture, backups: Bool = true) throws {
        self.f = f
        data = URL(fileURLWithPath: f.tmp).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let sam = Profile(label: "Personal", identity: Identity(name: "Sam Owner", email: "sam@example.com"),
                          aliases: ["owner@example.com", "me-old@example.com"])
        try JSONEncoder().encode(StoredProfiles(profiles: [sam], defaultID: sam.id)).write(to: data.appendingPathComponent("profiles.json"))
        let d = UserDefaults(suiteName: suite)!
        d.set("\(f.tmp)/backups", forKey: "backupFolder"); d.set(backups, forKey: "backupsEnabled")
        ws = Workspace(dataFolder: data, defaults: d, filterRepo: Fixture.filterRepo, warn: { _ in })
    }

    func finish() { UserDefaults.standard.removePersistentDomain(forName: suite); f.cleanup() }
    /// The repository root as git reports it (the temp folder is a symlink on the Mac).
    func root() async throws -> String { try await Fixture.git(["rev-parse", "--show-toplevel"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines) }
    var server: Server { Server(workspace: ws, version: "dev") }
    var sink: LineSink { { [self] line in self.lines.withLock { $0.append(line) } } }
    var emitted: [[String: Any]] { lines.withLock { $0 }.map(Self.parse) }

    static func parse(_ line: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:] }

    func ask(_ server: Server, _ line: String) async -> [String: Any] { Self.parse(await server.reply(to: line, emit: sink)) }
    func add() async { _ = await ask(server, #"{"id":0,"method":"add","params":{"paths":["\#(f.repo)"]}}"#) }
    func error(_ r: [String: Any]) -> String? { (r["error"] as? [String: Any])?["message"] as? String }
    func result(_ r: [String: Any]) -> [String: Any] { r["result"] as? [String: Any] ?? [:] }
}

@Test func helloReportsProtocolAndSetup() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let r = await s.ask(s.server, #"{"id":1,"method":"hello"}"#)
    let res = s.result(r)
    #expect(r["id"] as? Int == 1 && res["protocol"] as? Int == 1 && res["version"] as? String == "dev")
    #expect(["macos", "windows"].contains(res["platform"] as? String ?? ""))
    #expect((res["setup"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["git", "python", "filter", "identity", "backups"])
}

@Test func badLinesAnswerAndTheSessionContinues() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let server = s.server
    var out: [String] = []
    let (lines, input) = AsyncStream.makeStream(of: String.self)
    for l in ["not json", #"{"id":"a","method":"nope"}"#, #"{"id":7}"#, "", "  \t ", #"{"id":9,"method":5}"#, #"{"id":2,"method":"settings.get"}"#] { input.yield(l) }
    input.finish()
    let collected = Mutex<[String]>([])
    await server.run(lines: lines) { l in collected.withLock { $0.append(l) } }
    out = collected.withLock { $0 }
    let r = out.map(Session.parse)
    #expect(r.count == 5, "blank and whitespace-only lines get no reply")
    #expect(r[0]["id"] is NSNull && s.error(r[0]) != nil)
    #expect(r[1]["id"] as? String == "a" && s.error(r[1]) == #"Unknown method "nope"."#)
    #expect(r[2]["id"] as? Int == 7 && s.error(r[2]) != nil)
    #expect(r[3]["id"] as? Int == 9 && s.error(r[3]) != nil, "a wrong-typed method still answers with its id")
    #expect(r[4]["id"] as? Int == 2 && s.result(r[4])["keepBackups"] as? Int == 0)
}

@Test func aLineOverTheCapIsRefusedWithoutAnId() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let r = Session.parse(await s.server.reply(to: #"{"id":1,"method":"hello","params":{"x":""#  + String(repeating: "a", count: Server.maxLine) + #""}}"#, emit: s.sink))
    #expect(r["id"] is NSNull && s.error(r) == "A request line may be at most 1 MB.")
}

@Test func addListRemoveRoundTripKeepsTheAppsFormat() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let server = s.server, root = try await s.root()
    // An entry the app wrote, with fields serve doesn't know, must survive an add and a remove untouched.
    let existing = #"[{"path":"/gone/elsewhere","dirtyAction":"stash","autoClean":true,"scope":{"tags":false}}]"#
    try Data(existing.utf8).write(to: s.data.appendingPathComponent("repos.json"))
    let add = await s.ask(server, #"{"id":1,"method":"add","params":{"paths":["\#(s.f.repo)"]}}"#)
    #expect(s.result(add)["paths"] as? [String] == ["/gone/elsewhere", root])
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: s.data.appendingPathComponent("repos.json"))) as! [[String: Any]]
    #expect(raw[0]["autoClean"] as? Bool == true && raw[0]["dirtyAction"] as? String == "stash")
    #expect(raw[1]["path"] as? String == root && raw[1]["dirtyAction"] as? String == "skip", "the app requires dirtyAction")
    let list = await s.ask(server, #"{"id":2,"method":"list"}"#)
    let repos = s.result(list)["repos"] as! [[String: Any]]
    #expect(repos.count == 2 && repos[0]["inspection"] is NSNull && repos[0]["error"] as? String == "not available")
    #expect((repos[1]["inspection"] as? [String: Any])?["isClean"] as? Bool == false)
    let bad = await s.ask(server, #"{"id":3,"method":"add","params":{"paths":["\#(s.f.tmp)"]}}"#)
    #expect(s.error(bad) == "\(s.f.tmp) is not a Git repository")
    let remove = await s.ask(server, #"{"id":4,"method":"remove","params":{"paths":["\#(s.f.repo)"]}}"#)
    #expect(s.result(remove)["paths"] as? [String] == ["/gone/elsewhere"])
}

@Test func inspectPreviewAndScanAnswerFromTheFixture() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let server = s.server
    let i = s.result(await s.ask(server, #"{"id":1,"method":"inspect","params":{"path":"\#(s.f.repo)"}}"#))
    let insp = i["inspection"] as! [String: Any], analysis = insp["analysis"] as! [String: Any]
    #expect(analysis["trailers"] as? Int == 2 && analysis["toClaim"] as? Int == 3 && insp["origin"] as? String == s.f.bare)
    let p = s.result(await s.ask(server, #"{"id":2,"method":"preview","params":{"path":"\#(s.f.repo)"}}"#))
    let changes = p["changes"] as! [[String: Any]]
    #expect(changes.count == 4 && changes.contains { $0["subject"] as? String == "bot commit" && $0["newAuthor"] as? String == "Sam Owner <sam@example.com>" })
    let scan = s.result(await s.ask(server, #"{"id":3,"method":"scan","params":{"folder":"\#(s.f.tmp)"}}"#))
    #expect((scan["paths"] as? [String])?.contains { $0.hasSuffix("/project") } == true)
    #expect(s.error(await s.ask(server, #"{"id":4,"method":"scan","params":{"folder":"\#(s.f.tmp)/missing"}}"#)) != nil)
}

@Test func cleanBacksUpPushesAndNeverEmitsASecret() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    // The remote URL carries a token; git is told to reach the local bare repository instead.
    let url = "https://sam:SECRET@TOKEN123@example.com/project.git"   // an @ inside the password
    try await Fixture.git(["config", "remote.origin.url", url], in: f.repo)
    try await Fixture.git(["config", "url.\(f.bare).insteadOf", url], in: f.repo)
    let server = s.server
    var replies: [String] = []
    // First the URL reaches nothing: list shows the origin and a clean fails, both with the token in play.
    try await Fixture.git(["config", "--unset", "url.\(f.bare).insteadOf"], in: f.repo)
    try await Fixture.git(["config", "remote.origin.url", "https://sam:SECRET@TOKEN123@localhost.invalid/project.git"], in: f.repo)
    replies.append(await server.reply(to: #"{"id":1,"method":"add","params":{"paths":["\#(f.repo)"]}}"#, emit: s.sink))
    let listed = await server.reply(to: #"{"id":2,"method":"list"}"#, emit: s.sink)
    replies.append(listed)
    #expect(listed.contains("\"origin\":\"https://localhost.invalid/project.git\""), "the URL stays, its credentials go")
    let failed = await server.reply(to: #"{"id":3,"method":"clean","params":{"path":"\#(f.repo)"}}"#, emit: s.sink)
    replies.append(failed)
    #expect(s.error(Session.parse(failed)) != nil)
    replies.append(Server.failure(.int(4), "could not reach https://sam:SECRET@TOKEN123@example.com/x.git"))
    try await Fixture.git(["config", "remote.origin.url", url], in: f.repo)
    try await Fixture.git(["config", "url.\(f.bare).insteadOf", url], in: f.repo)
    let line = await server.reply(to: #"{"id":9,"method":"clean","params":{"path":"\#(f.repo)","push":true,"backup":true}}"#, emit: s.sink)
    replies.append(line)
    let r = Session.parse(line)
    #expect(s.error(r) == nil, "\(r)")
    let res = s.result(r)
    #expect(line.contains(#""pushed":true"#), "a real JSON true, not 1")
    #expect(res["pushed"] as? Bool == true && (res["inspection"] as? [String: Any])?["isClean"] as? Bool == true)
    #expect(try await s.ws.engine(for: f.repo, log: { _ in }).0.inspect(f.repo).isClean)
    let events = s.emitted.filter { $0["event"] != nil }
    #expect(events.contains { $0["event"] as? String == "log" && $0["id"] as? Int == 9 })
    #expect(events.contains { $0["event"] as? String == "status" && $0["text"] as? String == "Backing up" })
    #expect(events.contains { $0["event"] as? String == "progress" && $0["done"] as? Int == 0 })
    #expect((res["inspection"] as? [String: Any])?["latestBackup"] is String, "the backup was taken and listed")
    let all = (s.lines.withLock { $0 } + replies).joined()
    #expect(!all.contains("SECRET") && !all.contains("TOKEN123"))
}

@Test func cleanRefusesTrackedChangesLikeTheCLI() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let file = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").first.map(String.init)!
    try Tool.exclusive { try "changed".write(toFile: "\(f.repo)/\(file)", atomically: true, encoding: .utf8) }
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    let r = await s.ask(s.server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)","push":true}}"#)
    #expect(s.error(r)?.hasPrefix("Files changed after RepoZest checked this repository") == true, "\(r)")
    #expect(!FileManager.default.fileExists(atPath: "\(f.tmp)/backups"), "refused before the backup")
    #expect(await s.ws.engine(for: f.repo, log: { _ in }).0.undoPoint(f.repo) == nil, "and before the undo point")
    let after = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    #expect(after == before)
    #expect(try await !s.ws.engine(for: f.repo, log: { _ in }).0.inspect(f.repo).isClean)
}

@Test func cancelStopsACleanAndLeavesTheRepositoryUntouched() async throws {
    let f = try await Fixture.make()
    let s = try Session(f)
    defer { s.finish() }
    // The seam parks the clean after its backup, so the cancel always lands mid-run.
    let reached = Mutex(false)
    s.ws.afterBackupForTests = { reached.withLock { $0 = true }; try? await Task.sleep(for: .seconds(120)) }
    let server = s.server, sink = s.sink
    await s.add()
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    let running = Task { await server.reply(to: #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)","push":true}}"#, emit: sink) }
    for _ in 0..<3600 where !reached.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
    #expect(reached.withLock { $0 })
    let c = await s.ask(server, #"{"id":2,"method":"cancel","params":{"target":1}}"#)
    #expect(s.result(c)["canceled"] as? Bool == true)
    #expect(s.error(Session.parse(await running.value)) == "Stopped.")
    let after = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    #expect(after == before)
    _ = try await Fixture.git(["fsck", "--no-progress"], in: f.repo)
    #expect(await s.ws.engine(for: f.repo, log: { _ in }).0.undoPoint(f.repo) == nil, "nothing past the backup ran")
    #expect(s.result(await s.ask(server, #"{"id":3,"method":"cancel","params":{"target":1}}"#))["canceled"] as? Bool == false)
}

/// The remote and this copy each gain a commit on main.
private func diverge(_ f: Fixture) async throws {
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
}

@Test func combineAndUndoAndProfilesAnswer() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    try await diverge(f)
    await s.add()
    let server = s.server
    let c = s.result(await s.ask(server, #"{"id":1,"method":"combine","params":{"path":"\#(f.repo)"}}"#))
    #expect(c["branches"] as? [String] == ["main"])
    let u = await s.ask(server, #"{"id":2,"method":"undo","params":{"path":"\#(f.repo)"}}"#)
    #expect(s.error(u) == nil, "\(u)")
    let p = s.result(await s.ask(server, #"{"id":3,"method":"profiles.get"}"#))
    #expect((p["profiles"] as? [[String: Any]])?.first?["label"] as? String == "Personal" && p["defaultID"] is String)
    let st = s.result(await s.ask(server, #"{"id":4,"method":"settings.get"}"#))
    #expect(st["backupsEnabled"] as? Bool == true && st["backupMode"] as? String == "archive" && st["backupFolder"] as? String == "\(f.tmp)/backups")
}

@Test func serveListsAndRemovesWorktreesAndCodesTheRefusal() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    try await Fixture.git(["worktree", "add", "-q", "-b", "side", "\(f.tmp)/side"], in: f.repo)
    let refused = await s.ask(s.server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)"}}"#)
    #expect((refused["error"] as? [String: Any])?["code"] as? String == "worktrees", "\(refused)")
    let listed = s.result(await s.ask(s.server, #"{"id":2,"method":"worktrees.list","params":{"path":"\#(f.repo)"}}"#))
    #expect((listed["worktrees"] as? [[String: Any]])?.count == 1)
    let done = s.result(await s.ask(s.server, #"{"id":3,"method":"worktrees.remove","params":{"path":"\#(f.repo)"}}"#))
    #expect((done["removed"] as? [String])?.count == 1 && (done["worktrees"] as? [Any])?.isEmpty == true)
}

/// A flag one task sets and another waits on (Mutex cannot be passed around by itself).
private final class Gate: Sendable {
    private let state = Mutex(false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// Parks the clean or combine just after its point of no return until `release` is set.
private func parkAfterPoint(_ s: Session) -> (reached: Gate, release: Gate) {
    let reached = Gate(), release = Gate()
    s.ws.afterPointForTests = { reached.set(); while !release.isSet { try? await Task.sleep(for: .milliseconds(50)) } }
    return (reached, release)
}

private func waitFor(_ gate: Gate) async throws {
    for _ in 0..<3600 where !gate.isSet { try await Task.sleep(for: .milliseconds(50)) }
    #expect(gate.isSet)
}

@Test func cancelAfterThePointOfNoReturnIsRefusedAndTheCleanFinishes() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    let gate = parkAfterPoint(s)
    let server = s.server, sink = s.sink
    await s.add()
    let running = Task { await server.reply(to: #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)","push":true}}"#, emit: sink) }
    try await waitFor(gate.reached)
    let c = s.result(await s.ask(server, #"{"id":2,"method":"cancel","params":{"target":1}}"#))
    #expect(c["canceled"] as? Bool == false && c["reason"] as? String == Server.tooLate)
    gate.release.set()
    let line = await running.value
    #expect(s.error(Session.parse(line)) == nil && line.contains(#""pushed":true"#), "\(line)")
    #expect(try await s.ws.engine(for: f.repo, log: { _ in }).0.inspect(f.repo).isClean)
    _ = try await Fixture.git(["fsck", "--no-progress"], in: f.repo)
    let origin = try await Fixture.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags"], in: f.bare)
    let local = try await Fixture.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/tags"], in: f.repo)
    #expect(origin == local, "both the branch push and the tag push landed")
}

@Test func cancelAfterThePointOfNoReturnIsRefusedAndCombineFinishes() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    try await diverge(f)
    let gate = parkAfterPoint(s)
    let server = s.server, sink = s.sink
    await s.add()
    let running = Task { await server.reply(to: #"{"id":1,"method":"combine","params":{"path":"\#(f.repo)"}}"#, emit: sink) }
    try await waitFor(gate.reached)
    let c = s.result(await s.ask(server, #"{"id":2,"method":"cancel","params":{"target":1}}"#))
    #expect(c["canceled"] as? Bool == false && c["reason"] as? String == Server.tooLate)
    gate.release.set()
    let r = Session.parse(await running.value)
    #expect(s.error(r) == nil && s.result(r)["branches"] as? [String] == ["main"], "\(r)")
    #expect(try await Fixture.git(["status", "--porcelain"], in: f.repo).isEmpty)
    #expect(try await Fixture.git(["rev-parse", "--abbrev-ref", "HEAD"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines) == "main")
}

@Test func cancelBeforeThePointStopsACombine() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    try await diverge(f)
    let reached = Gate()
    s.ws.afterBackupForTests = { reached.set(); try? await Task.sleep(for: .seconds(120)) }
    let server = s.server, sink = s.sink
    await s.add()
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    let running = Task { await server.reply(to: #"{"id":1,"method":"combine","params":{"path":"\#(f.repo)"}}"#, emit: sink) }
    try await waitFor(reached)
    #expect(s.result(await s.ask(server, #"{"id":2,"method":"cancel","params":{"target":1}}"#))["canceled"] as? Bool == true)
    #expect(s.error(Session.parse(await running.value)) == "Stopped.")
    #expect(try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo) == before)
    _ = try await Fixture.git(["fsck", "--no-progress"], in: f.repo)
}

@Test func aCancelAfterTheRequestFinishedAnswersFalse() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let server = s.server
    _ = await s.ask(server, #"{"id":1,"method":"hello"}"#)
    let c = s.result(await s.ask(server, #"{"id":2,"method":"cancel","params":{"target":1}}"#))
    #expect(c["canceled"] as? Bool == false && c["reason"] is NSNull)
}

@Test func cleanUndoAndCombineRefuseARepositoryThatWasNotAdded() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    let server = s.server
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    for m in ["clean", "undo", "combine", "repo.set"] {
        let r = await s.ask(server, #"{"id":1,"method":"\#(m)","params":{"path":"\#(f.repo)"}}"#)
        #expect(s.error(r) == "Add this repository first.", "\(m): \(r)")
    }
    #expect(try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo) == before)
    #expect(!FileManager.default.fileExists(atPath: "\(f.tmp)/backups"))
}

@Test func backupFalseIsRefusedWhileBackupsAreOn() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    try await diverge(f)
    await s.add()
    let server = s.server
    for m in ["clean", "combine"] {
        let r = await s.ask(server, #"{"id":1,"method":"\#(m)","params":{"path":"\#(f.repo)","backup":false}}"#)
        #expect(s.error(r) == "Backups are on in Settings. Turn them off there to clean without one.", "\(m): \(r)")
    }
    #expect(!s.emitted.contains { ($0["text"] as? String)?.contains("No backup folder") == true })
    #expect(try await !s.ws.engine(for: f.repo, log: { _ in }).0.inspect(f.repo).isClean, "nothing ran")
    // With backups off in Settings the same request goes ahead.
    UserDefaults(suiteName: s.suite)!.set(false, forKey: "backupsEnabled")
    let ok = await s.ask(server, #"{"id":2,"method":"combine","params":{"path":"\#(f.repo)","backup":false}}"#)
    #expect(s.error(ok) == nil, "\(ok)")
}

@Test func leftoverSetAsideChangesComeBackOrRefuse() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server, root = try await s.root()
    let e = await s.ws.engine(for: root, log: { _ in }).0
    let file = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").first.map(String.init)!
    func edit(_ text: String) throws { try Tool.exclusive { try text.write(toFile: "\(f.repo)/\(file)", atomically: true, encoding: .utf8) } }
    try edit("mine")
    #expect(try await e.setAside(root) != nil)
    // Recovery puts the work back; the clean then refuses it as it would any tracked change, and the ref is gone.
    let r = await s.ask(server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)"}}"#)
    #expect(s.error(r)?.hasPrefix("Files changed after RepoZest checked this repository") == true, "\(r)")
    #expect(try String(contentsOfFile: "\(f.repo)/\(file)", encoding: .utf8) == "mine")
    #expect((try? await Fixture.git(["rev-parse", "--verify", "--quiet", Engine.asideRef], in: f.repo)) == nil)
    // Newer edits with a leftover ref: refused, nothing overwritten.
    #expect(try await e.setAside(root) != nil)
    try edit("newer")
    for m in ["undo", "combine", "clean"] {
        let x = await s.ask(server, #"{"id":2,"method":"\#(m)","params":{"path":"\#(f.repo)"}}"#)
        #expect(s.error(x)?.hasPrefix("Uncommitted changes from a clean that was cut short") == true, "\(m): \(x)")
    }
    #expect(try String(contentsOfFile: "\(f.repo)/\(file)", encoding: .utf8) == "newer")
}

@Test func settingsGetAlwaysHasEveryKeyAndSetPersistsToANewStore() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    let defaults = UserDefaults(suiteName: s.suite)!
    defaults.removeObject(forKey: "backupFolder")
    let server = s.server
    let unset = await server.reply(to: #"{"id":1,"method":"settings.get"}"#, emit: s.sink)
    #expect(unset.contains(#""backupFolder":null"#), "\(unset)")
    let folder = "\(f.tmp)/elsewhere"
    let set = await server.reply(to: #"{"id":2,"method":"settings.set","params":{"backupFolder":"\#(folder)","backupsEnabled":false,"backupMode":"files","keepBackups":3}}"#, emit: s.sink)
    #expect(set.contains(#""backupsEnabled":false"#) && set.contains(#""backupMode":"files""#) && set.contains(#""keepBackups":3"#) && set.contains(folder), "\(set)")
    // A store created afresh over the same defaults reads the values back.
    let again = Workspace(dataFolder: s.data, defaults: UserDefaults(suiteName: s.suite)!, filterRepo: Fixture.filterRepo, warn: { _ in })
    #expect(again.settings.backupFolder == folder && !again.settings.backupsEnabled && again.settings.backupMode == "files" && again.settings.keepBackups == 3)
    // A request that names one value leaves the rest; an empty folder clears it; bad values change nothing.
    let part = s.result(await s.ask(server, #"{"id":3,"method":"settings.set","params":{"keepBackups":5,"backupFolder":""}}"#))
    #expect(part["keepBackups"] as? Int == 5 && part["backupFolder"] is NSNull && part["backupMode"] as? String == "files")
    for bad in [#"{"backupMode":"zip"}"#, #"{"keepBackups":-1}"#, #"{"backupFolder":"relative/dir"}"#] {
        #expect(s.error(await s.ask(server, #"{"id":4,"method":"settings.set","params":\#(bad)}"#)) != nil, "\(bad)")
    }
    #expect(s.result(await s.ask(server, #"{"id":5,"method":"settings.get"}"#))["keepBackups"] as? Int == 5)
}

@Test func repoSetChangesChoicesAndKeepsEveryOtherField() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    let server = s.server, root = try await s.root()
    await s.add()
    let file = s.data.appendingPathComponent("repos.json")
    var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [[String: Any]]
    raw[0]["autoClean"] = true
    try Tool.exclusive { try JSONSerialization.data(withJSONObject: raw).write(to: file) }
    let sam = s.result(await s.ask(server, #"{"id":1,"method":"profiles.get"}"#))["defaultID"] as! String
    let set = s.result(await s.ask(server, #"{"id":2,"method":"repo.set","params":{"path":"\#(f.repo)","profile":"\#(sam)","scope":{"branches":["main"],"tags":false},"method":"mailmap"}}"#))
    let c = set["choices"] as! [String: Any], scope = c["scope"] as! [String: Any]
    #expect(set["path"] as? String == root && c["profile"] as? String == sam && c["method"] as? String == "mailmap")
    #expect(scope["branches"] as? [String] == ["main"] && scope["tags"] as? Bool == false)
    raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [[String: Any]]
    #expect(raw[0]["autoClean"] as? Bool == true && raw[0]["dirtyAction"] as? String == "skip" && raw[0]["method"] as? String == "mailmap")
    // The saved choices come back from list and inspect, and the engine uses them.
    let listed = (s.result(await s.ask(server, #"{"id":3,"method":"list"}"#))["repos"] as! [[String: Any]])[0]["choices"] as! [String: Any]
    #expect(listed["method"] as? String == "mailmap" && listed["profile"] as? String == sam)
    let insp = s.result(await s.ask(server, #"{"id":4,"method":"inspect","params":{"path":"\#(f.repo)"}}"#))["choices"] as! [String: Any]
    #expect((insp["scope"] as! [String: Any])["tags"] as? Bool == false)
    // Naming one choice leaves the others; resetting removes the keys the way the app does.
    _ = await s.ask(server, #"{"id":5,"method":"repo.set","params":{"path":"\#(f.repo)","method":"rewrite"}}"#)
    let reset = s.result(await s.ask(server, #"{"id":6,"method":"repo.set","params":{"path":"\#(f.repo)","profile":"","scope":{}}}"#))["choices"] as! [String: Any]
    #expect(reset["profile"] is NSNull && reset["method"] as? String == "rewrite" && (reset["scope"] as! [String: Any])["branches"] is NSNull)
    raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [[String: Any]]
    #expect(Set(raw[0].keys) == ["path", "dirtyAction", "autoClean"])
    for bad in [#""profile":"\#(UUID().uuidString)""#, #""method":"squash""#] {
        #expect(s.error(await s.ask(server, #"{"id":7,"method":"repo.set","params":{"path":"\#(f.repo)",\#(bad)}}"#)) != nil, "\(bad)")
    }
    // The list is the user's: an uninspected repository shows the defaults.
    let none = s.result(await s.ask(server, #"{"id":8,"method":"remove","params":{"paths":["\#(f.repo)"]}}"#))
    #expect(none["paths"] as? [String] == [])
    let again = s.result(await s.ask(server, #"{"id":9,"method":"inspect","params":{"path":"\#(f.repo)"}}"#))["choices"] as! [String: Any]
    #expect(again["profile"] is NSNull && again["method"] as? String == "rewrite")
    #if !os(Windows)
    await s.add()
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #endif
}

@Test func theProgressPollEndsBeforeTheReply() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let line = await s.server.reply(to: #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)"}}"#, emit: s.sink)
    #expect(s.error(Session.parse(line)) == nil, "\(line)")
    let seen = s.emitted.filter { $0["event"] as? String == "progress" }.count
    try await Task.sleep(for: .milliseconds(1500))   // longer than one poll interval
    #expect(seen >= 1 && s.emitted.filter { $0["event"] as? String == "progress" }.count == seen, "nothing after the reply")
}

/// The built command-line tool, found next to the package. When `swift build` has not produced it the test records a known issue, so the gap shows in the results.
private let builtBinary: String? = {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    #if os(Windows)
    let name = "RepoZestCLI.exe"
    #else
    let name = "RepoZestCLI"   // not repozest: on a case-insensitive disk that is the Mac app
    #endif
    return [".build/debug", ".build/release"].map { root.appendingPathComponent($0).appendingPathComponent(name).path }
        .first { FileManager.default.fileExists(atPath: $0) }
}()

/// Reads a pipe to its end on a thread of its own.
private final class Drain: Sendable {
    let data = Mutex(Data()), done = Gate()
    init(_ pipe: Pipe) {
        Thread.detachNewThread { [self] in
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data.withLock { $0.append(chunk) }
            }
            done.set()
        }
    }
}

/// Starts the built tool, sends the requests and then `shutdown` (stdin stays open: shutdown must end it), and returns what it said.
/// Both output pipes are read on their own threads, so neither can fill and block the child; a stuck child is killed and fails the test.
private func runServe(_ binary: String, _ requests: [String], data: String, suite: String) throws -> (replies: [[String: Any]], status: Int32, said: String, hung: Bool) {
    let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    p.executableURL = URL(fileURLWithPath: binary)
    p.arguments = ["serve", "--data-folder", data]
    p.environment = ProcessInfo.processInfo.environment.merging(["REPOZEST_DEFAULTS_SUITE": suite]) { $1 }
    p.standardInput = input; p.standardOutput = output; p.standardError = errors
    let out = Drain(output), err = Drain(errors)
    try Tool.exclusive { try p.run() }
    let hung = Mutex(false)
    let watchdog = DispatchWorkItem { if p.isRunning { hung.withLock { $0 = true }; p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: watchdog)
    defer { watchdog.cancel() }
    try input.fileHandleForWriting.write(contentsOf: Data((requests + [#"{"id":"bye","method":"shutdown"}"#]).joined(separator: "\n").utf8 + [0x0A]))
    p.waitUntilExit()
    for _ in 0..<100 where !(out.done.isSet && err.done.isSet) { Thread.sleep(forTimeInterval: 0.05) }
    try? input.fileHandleForWriting.close()
    let raw = out.data.withLock { $0 }
    #expect(!raw.contains(0x0D), "no newline translation")
    let replies = String(decoding: raw, as: UTF8.self).split(separator: "\n").map { Session.parse(String($0)) }
    return (replies, p.terminationStatus, String(decoding: err.data.withLock { $0 }, as: UTF8.self), hung.withLock { $0 })
}

private func withBinary(_ body: (String) async throws -> Void) async throws {
    guard let binary = builtBinary else {
        withKnownIssue(isIntermittent: true) { Issue.record("RepoZestCLI is not built, so the process test did not run. Run swift build first.") }
        return
    }
    try await body(binary)
}

@Test func theBuiltProcessSpeaksTheProtocol() async throws {
    try await withBinary { binary in
        let f = try await Fixture.make(); defer { f.cleanup() }
        let suite = "rz-proc-\(UUID().uuidString)"; defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let requests = ["{\"id\":\"é\",\"method\":\"add\",\"params\":{\"paths\":[\"\(f.repo)\"]}}", "garbage", "{\"id\":2,\"method\":\"list\"}"]
        let run = try runServe(binary, requests, data: "\(f.tmp)/data", suite: suite)
        #expect(!run.hung && run.status == 0, "stderr: \(run.said); replies: \(run.replies)")
        let r = run.replies
        #expect(r.count == 4 && r[0]["id"] as? String == "é" && r[1]["id"] is NSNull && r[2]["id"] as? Int == 2)
        #expect(r.last?["id"] as? String == "bye" && (r.last?["result"] as? [String: Any])?["ok"] as? Bool == true)
        #expect(((r[2]["result"] as? [String: Any])?["repos"] as? [[String: Any]])?.first?["path"] as? String == (try await Fixture.git(["rev-parse", "--show-toplevel"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

@Test func settingsWrittenByOneProcessAreReadByTheNext() async throws {
    try await withBinary { binary in
        let f = try await Fixture.make(); defer { f.cleanup() }
        let suite = "rz-proc-\(UUID().uuidString)"; defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let folder = "\(f.tmp)/kept"
        let set = #"{"id":1,"method":"settings.set","params":{"backupFolder":"\#(folder)","backupMode":"files","keepBackups":4,"backupsEnabled":false}}"#
        let first = try runServe(binary, [set], data: "\(f.tmp)/data", suite: suite)
        #expect(!first.hung && first.status == 0 && first.replies.first?["error"] == nil, "stderr: \(first.said); \(first.replies)")
        let second = try runServe(binary, [#"{"id":2,"method":"settings.get"}"#], data: "\(f.tmp)/data", suite: suite)
        let got = second.replies.first?["result"] as? [String: Any]
        #expect(got?["backupFolder"] as? String == folder && got?["backupMode"] as? String == "files" && got?["keepBackups"] as? Int == 4 && got?["backupsEnabled"] as? Bool == false, "\(second.replies); stderr: \(second.said)")
    }
}

@Test func backupsOnWithNoFolderRefusesAndADivergedCleanSaysSoByCode() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    try await diverge(f)
    await s.add()
    let server = s.server, d = UserDefaults(suiteName: s.suite)!
    // Diverged: the failure carries a code, so a client need not match the wording.
    let split = await s.ask(server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)"}}"#)
    #expect((split["error"] as? [String: Any])?["code"] as? String == "diverged", "\(split)")
    // No undo point yet, and an ordinary failure has no code.
    let before = await s.ask(server, #"{"id":2,"method":"inspect","params":{"path":"\#(f.repo)"}}"#)
    #expect((before["result"] as? [String: Any])?["undoPoint"] is NSNull, "\(before)")
    // Backups on, no folder: refused before anything runs, as the app does.
    d.removeObject(forKey: "backupFolder")
    for m in ["clean", "combine"] {
        let r = await s.ask(server, #"{"id":3,"method":"\#(m)","params":{"path":"\#(f.repo)"}}"#)
        #expect(s.error(r) == "Choose a backup folder in Settings.", "\(m): \(r)")
        #expect((r["error"] as? [String: Any])?["code"] == nil)
    }
    #expect(!s.emitted.contains { ($0["text"] as? String)?.contains("No backup folder") == true })
    // With a folder, combine runs and leaves an undo point that inspect reports.
    d.set("\(f.tmp)/backups", forKey: "backupFolder")
    #expect(s.error(await s.ask(server, #"{"id":4,"method":"combine","params":{"path":"\#(f.repo)"}}"#)) == nil)
    let after = await s.ask(server, #"{"id":5,"method":"inspect","params":{"path":"\#(f.repo)"}}"#)
    #expect((after["result"] as? [String: Any])?["undoPoint"] is String, "\(after)")
}

// MARK: uncommitted changes

private func dirty(_ s: Session, _ action: String) async throws -> String {
    await s.add()
    let file = try await Fixture.git(["ls-files"], in: s.f.repo).split(separator: "\n").first.map(String.init)!
    try Tool.exclusive { try "changed".write(toFile: "\(s.f.repo)/\(file)", atomically: true, encoding: .utf8) }
    _ = await s.ask(s.server, #"{"id":1,"method":"repo.set","params":{"path":"\#(s.f.repo)","dirtyAction":"\#(action)"}}"#)
    return file
}

@Test func skipRefusesUncommittedChangesWithACode() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    _ = try await dirty(s, "skip")
    let r = await s.ask(s.server, #"{"id":2,"method":"clean","params":{"path":"\#(s.f.repo)","push":true}}"#)
    #expect((r["error"] as? [String: Any])?["code"] as? String == "dirty", "\(r)")
}

@Test func setAsideCleansAndPutsTheChangesBack() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let file = try await dirty(s, "stash")
    let r = await s.ask(s.server, #"{"id":2,"method":"clean","params":{"path":"\#(s.f.repo)","push":true}}"#)
    #expect(s.result(r)["cleaned"] as? Bool == true && s.result(r)["pushed"] as? Bool == true, "\(r)")
    #expect(try String(contentsOfFile: "\(s.f.repo)/\(file)", encoding: .utf8) == "changed")
    let ref = try await Tool.run("git", ["rev-parse", "--verify", "--quiet", Engine.asideRef], in: s.f.repo)
    #expect(ref.code != 0, "nothing is left set aside")
}

@Test func commitSavesTheChangesThenCleans() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let file = try await dirty(s, "commit")
    let r = await s.ask(s.server, #"{"id":2,"method":"clean","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.result(r)["cleaned"] as? Bool == true, "\(r)")
    #expect(try await Fixture.git(["show", "HEAD:\(file)"], in: s.f.repo) == "changed")
    #expect(try await Fixture.git(["status", "--porcelain", "--untracked-files=no"], in: s.f.repo).isEmpty)
}

@Test func asIsPushesWithoutRewritingAndKeepsTheChanges() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let file = try await dirty(s, "asIs")
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo)
    let r = await s.ask(s.server, #"{"id":2,"method":"clean","params":{"path":"\#(s.f.repo)","push":true}}"#)
    #expect(s.result(r)["cleaned"] as? Bool == false && s.result(r)["pushed"] as? Bool == true, "\(r)")
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo) == before)
    #expect(try String(contentsOfFile: "\(s.f.repo)/\(file)", encoding: .utf8) == "changed")
}

@Test func asIsOnAMailmapRepositoryPushesNormally() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    _ = try await dirty(s, "asIs")
    _ = await s.ask(s.server, #"{"id":2,"method":"repo.set","params":{"path":"\#(s.f.repo)","method":"mailmap"}}"#)
    // A forced push sends every branch; a normal one only the branch checked out.
    _ = try await Fixture.git(["branch", "side"], in: s.f.repo)
    let r = await s.ask(s.server, #"{"id":3,"method":"clean","params":{"path":"\#(s.f.repo)","push":true}}"#)
    #expect(s.result(r)["pushed"] as? Bool == true, "\(r)")
    #expect(try await Fixture.git(["branch", "--list", "side"], in: s.f.bare).isEmpty)
}

@Test func asIsNeverPushesTickedSecretsAndKeepsTheScan() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    try Tool.exclusive { try "key".write(toFile: "\(s.f.repo)/id_rsa", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["add", "id_rsa"], in: s.f.repo)
    _ = try await Fixture.git(["commit", "-m", "Add a key by mistake"], in: s.f.repo)
    _ = try await dirty(s, "asIs")
    let remote = try await Fixture.git(["rev-parse", "main"], in: s.f.bare)
    let server = s.server   // one server holds the scan
    let scan = await s.ask(server, #"{"id":2,"method":"secrets.scan","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.error(scan) == nil && "\(scan)".contains("file:id_rsa"), "\(scan)")
    let refused = await s.ask(server, #"{"id":3,"method":"clean","params":{"path":"\#(s.f.repo)","push":true,"removeSecrets":["file:id_rsa"]}}"#)
    #expect(s.error(refused) == "Ticked secrets aren't removed by a push as is. Untick them or choose another option for uncommitted changes.", "\(refused)")
    #expect(try await Fixture.git(["rev-parse", "main"], in: s.f.bare) == remote)
    // Nothing was cleaned, so the scan still stands for the next request.
    for id in [4, 5] {
        let r = await s.ask(server, #"{"id":\#(id),"method":"clean","params":{"path":"\#(s.f.repo)","removeSecrets":["file:id_rsa"]}}"#)
        #expect(s.result(r)["cleaned"] as? Bool == false, "\(r)")
    }
}

@Test func anUnknownDirtyActionIsRefused() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let r = await s.ask(s.server, #"{"id":1,"method":"repo.set","params":{"path":"\#(s.f.repo)","dirtyAction":"discard"}}"#)
    #expect(s.error(r) == "dirtyAction must be skip, stash, asIs, or commit.")
}

// MARK: profiles

@Test func profilesSetSavesAndRefusesAnIdentityWithoutAnAddress() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let id = UUID().uuidString
    func set(_ email: String) async -> [String: Any] {
        await s.ask(s.server, #"{"id":1,"method":"profiles.set","params":{"defaultID":"\#(id)","profiles":[{"id":"\#(id)","label":"Work","identity":{"name":"Sam Owner","email":"\#(email)"},"aliases":[],"folders":[],"setRepoEmail":false}]}}"#)
    }
    let bad = await set("nobody")
    #expect(s.error(bad) == "The Work profile needs a name and an email address.", "\(bad)")
    let good = await set("sam@work.example.com")
    #expect((s.result(good)["profiles"] as? [[String: Any]])?.first?["label"] as? String == "Work", "\(good)")
}

@Test func claimAddsTheAddressToTheRepositorysProfile() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let r = await s.ask(s.server, #"{"id":1,"method":"profiles.claim","params":{"path":"\#(s.f.repo)","email":"other@example.com"}}"#)
    let first = (s.result(r)["profiles"] as? [[String: Any]])?.first
    #expect((first?["aliases"] as? [String])?.contains("other@example.com") == true, "\(r)")
}

// MARK: push only

@Test func pushOnlySendsTheBranchesWithoutRewriting() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo)
    let r = await s.ask(s.server, #"{"id":1,"method":"push","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.result(r)["pushed"] as? Bool == true, "\(r)")
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo) == before)
}

@Test func pushOnlyWithoutAnOriginSaysSo() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    _ = try await Fixture.git(["remote", "remove", "origin"], in: s.f.repo)
    let r = await s.ask(s.server, #"{"id":1,"method":"push","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.error(r) == "No origin remote.", "\(r)")
}

// MARK: safety

@Test func theHookInstallsAndComesOff() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    func set(_ on: Bool) async -> String? { s.result(await s.ask(s.server, #"{"id":1,"method":"hook.set","params":{"path":"\#(s.f.repo)","on":\#(on)}}"#))["hook"] as? String }
    #expect(await set(true) == "installed")
    #expect(await set(false) == "none")
}

@Test func aBackupFromACleanIsListedAndAnotherFolderIsNotRestored() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let server = s.server
    _ = await s.ask(server, #"{"id":1,"method":"clean","params":{"path":"\#(s.f.repo)"}}"#)
    let got = await s.ask(server, #"{"id":2,"method":"safety.get","params":{"path":"\#(s.f.repo)"}}"#)
    #expect((s.result(got)["backups"] as? [[String: Any]])?.count == 1, "\(got)")
    let bad = await s.ask(server, #"{"id":3,"method":"restore","params":{"path":"\#(s.f.repo)","folder":"\#(s.f.tmp)"}}"#)
    #expect(s.error(bad) == "That backup isn't one of this repository's.", "\(bad)")
}

@Test func aScannedSecretIsRemovedByTheNextClean() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    try Tool.exclusive { try "key".write(toFile: "\(s.f.repo)/id_rsa", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["add", "id_rsa"], in: s.f.repo)
    _ = try await Fixture.git(["commit", "-m", "Add a key by mistake"], in: s.f.repo)
    await s.add()
    let server = s.server
    let scan = await s.ask(server, #"{"id":1,"method":"secrets.scan","params":{"path":"\#(s.f.repo)"}}"#)
    let ids = (s.result(scan)["findings"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
    #expect(ids == ["file:id_rsa"], "\(scan)")
    let r = await s.ask(server, #"{"id":2,"method":"clean","params":{"path":"\#(s.f.repo)","removeSecrets":["file:id_rsa"]}}"#)
    #expect(s.result(r)["cleaned"] as? Bool == true, "\(r)")
    #expect(try await Fixture.git(["log", "HEAD", "--format=%H", "--", "id_rsa"], in: s.f.repo).isEmpty)
    let stale = await s.ask(server, #"{"id":3,"method":"clean","params":{"path":"\#(s.f.repo)","removeSecrets":["file:id_rsa"]}}"#)
    #expect(s.error(stale) == "Scan the history again before removing secrets.", "\(stale)")
}

@Test func theTrialAndTheShareDescribeTheRepositoryWithoutChangingIt() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo)
    let t = await s.ask(s.server, #"{"id":1,"method":"trial","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.result(t)["ok"] as? Bool == true, "\(t)")
    let a = await s.ask(s.server, #"{"id":2,"method":"share","params":{"path":"\#(s.f.repo)"}}"#)
    #expect((s.result(a)["commits"] as? Int ?? 0) > 0, "\(a)")
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: s.f.repo) == before)
}

// MARK: cleaning settings

@Test func extraAIPatternsAndScanSettingsSaveAndRefuseTooShortAPattern() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let server = s.server
    let bad = await s.ask(server, #"{"id":1,"method":"settings.set","params":{"extraAI":["ai"]}}"#)
    #expect(s.error(bad) == "\"ai\" is too short: use at least three characters.", "\(bad)")
    let r = await s.ask(server, #"{"id":2,"method":"settings.set","params":{"extraAI":[" robot-helper ",""],"scanHidden":true}}"#)
    #expect(s.result(r)["extraAI"] as? [String] == ["robot-helper"] && s.result(r)["scanHidden"] as? Bool == true, "\(r)")
}

@Test func aScanNamesTheRepositoriesThatNeedCleaning() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let r = await s.ask(s.server, #"{"id":1,"method":"scan","params":{"folder":"\#(s.f.repo)"}}"#)
    #expect((s.result(r)["needing"] as? [String])?.count == 1, "\(r)")
}

// MARK: the published list and the estimate

@Test func theAIListIsReadWhenOnAndNeverRequestedWhenOff() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    let asked = Mutex(0)
    let fetch: @Sendable (URL) async -> Data? = { _ in
        asked.withLock { $0 += 1 }
        return Data(#"[{"identity":"helper@robot.example.com"},{"identity":"Claude"}]"#.utf8)
    }
    await s.ws.refreshAIList(fetch: fetch)
    #expect(s.ws.settings.remoteAI == ["<helper@robot.example.com>"], "a person's name is never taken from the list")
    await s.ws.refreshAIList(fetch: fetch)
    #expect(asked.withLock { $0 } == 1, "once a day")
    try s.ws.setSettings(backupFolder: nil, backupsEnabled: nil, backupMode: nil, keepBackups: nil, useRemoteAI: false)
    await s.ws.refreshAIList(force: true, fetch: fetch)
    #expect(asked.withLock { $0 } == 1, "off means no request")
}

@Test func theBackupEstimateAddsUpTheChosenRepositories() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let r = await s.ask(s.server, #"{"id":1,"method":"backup.estimate","params":{"paths":["\#(s.f.repo)"]}}"#)
    #expect((s.result(r)["bytes"] as? Int ?? 0) > 0, "\(r)")
}

// MARK: scheduled cleaning

@Test func scheduledCleaningTouchesOnlyUnpushedCommitsAndOnlyWhenTurnedOn() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    try s.ws.setSettings(backupFolder: nil, backupsEnabled: false, backupMode: nil, keepBackups: nil)
    let off = await s.ask(s.server, #"{"id":1,"method":"autoClean"}"#)
    #expect((s.result(off)["cleaned"] as? [Any])?.isEmpty == true, "\(off)")
    let on = await s.ask(s.server, #"{"id":2,"method":"repo.set","params":{"path":"\#(s.f.repo)","autoClean":true}}"#)
    #expect((s.result(on)["choices"] as? [String: Any])?["autoClean"] as? Bool == true, "\(on)")
    let ran = await s.ask(s.server, #"{"id":3,"method":"autoClean"}"#)
    #expect(s.result(ran)["failed"] as? [String] == [], "\(ran)")
}

@Test func backupsTurnedOffStillListAndRestoreExistingOnes() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let root = try await s.root()
    try await s.ws.engine(for: root, log: { _ in }).0.backup(root)
    try s.ws.setSettings(backupFolder: nil, backupsEnabled: false, backupMode: nil, keepBackups: nil)
    let server = s.server
    let safety = await s.ask(server, #"{"id":1,"method":"safety.get","params":{"path":"\#(s.f.repo)"}}"#)
    let backups = s.result(safety)["backups"] as? [[String: Any]] ?? []
    #expect(backups.count == 1, "\(safety)")
    let inspected = await s.ask(server, #"{"id":2,"method":"inspect","params":{"path":"\#(s.f.repo)"}}"#)
    #expect((s.result(inspected)["inspection"] as? [String: Any])?["latestBackup"] is String, "\(inspected)")
    // A clean with backups off still writes none.
    let cleaned = await s.ask(server, #"{"id":3,"method":"clean","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.error(cleaned) == nil, "\(cleaned)")
    #expect(await s.ws.engine(for: root, log: { _ in }).0.backups(root).count == 1)
    let folder = (backups.first?["path"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
    let restored = await s.ask(server, #"{"id":4,"method":"restore","params":{"path":"\#(s.f.repo)","folder":"\#(folder)"}}"#)
    #expect(s.error(restored) == nil, "\(restored)")
}

// MARK: not yours and older copies

@Test func aWritableRemoteIsNotMarkedNotYoursAndOneCopyIsNeverOlder() async throws {
    let s = try Session(try await Fixture.make()); defer { s.finish() }
    await s.add()
    let access = await s.ask(s.server, #"{"id":1,"method":"access.check","params":{"path":"\#(s.f.repo)"}}"#)
    #expect(s.result(access)["notYours"] as? Bool == false, "\(access)")
    let copies = await s.ask(s.server, #"{"id":2,"method":"copies.check"}"#)
    #expect((s.result(copies)["older"] as? [String: String])?.isEmpty == true, "\(copies)")
}


@Test func includeChoiceIsSavedListedAndForgottenAfterAClean() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server
    func choice() async -> Any? {
        let repos = s.result(await s.ask(server, #"{"id":9,"method":"list"}"#))["repos"] as! [[String: Any]]
        #expect(repos[0]["profileID"] is String)
        return (repos[0]["choices"] as? [String: Any])?["include"]
    }
    #expect(await choice() is NSNull)
    let set = await s.ask(server, #"{"id":1,"method":"repo.set","params":{"path":"\#(f.repo)","include":false}}"#)
    #expect(s.error(set) == nil, "\(set)")
    #expect(await choice() as? Bool == false)
    let clean = await s.ask(server, #"{"id":2,"method":"clean","params":{"path":"\#(f.repo)"}}"#)
    #expect(s.error(clean) == nil, "\(clean)")
    #expect(await choice() is NSNull)
}

@Test func undoListsWhatItWouldLoseAndForceUndoesAnyway() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server
    _ = await s.ask(server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)"}}"#)
    let none = s.result(await s.ask(server, #"{"id":2,"method":"undo.losses","params":{"path":"\#(f.repo)"}}"#))
    #expect((none["losses"] as? [String]) == [] && none["date"] is String)
    try await f.commit("Sole Owner", "owner@example.com", "after the clean")
    let some = s.result(await s.ask(server, #"{"id":3,"method":"undo.losses","params":{"path":"\#(f.repo)"}}"#))
    #expect((some["losses"] as? [String])?.isEmpty == false)
    #expect(s.error(await s.ask(server, #"{"id":4,"method":"undo","params":{"path":"\#(f.repo)"}}"#))?.hasPrefix("Undo would lose") == true)
    let forced = await s.ask(server, #"{"id":5,"method":"undo","params":{"path":"\#(f.repo)","force":true}}"#)
    #expect(s.error(forced) == nil, "\(forced)")
}

@Test func runPlanSaysWhatEachRepositoryGets() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server
    let plan = s.result(await s.ask(server, #"{"id":1,"method":"run.plan","params":{"paths":["\#(f.repo)"]}}"#))
    #expect(plan["summary"] as? String == "rewrite" && plan["safetyCopies"] as? Int == 1)
    #expect((plan["jobs"] as? [[String: Any]])?.first?["job"] as? String == "clean")
    let push = s.result(await s.ask(server, #"{"id":2,"method":"run.plan","params":{"paths":["\#(f.repo)"],"pushOnly":true}}"#))
    #expect(push["safetyCopies"] as? Int == 0 && push["forcePushes"] as? Int == 1)
}

@Test func theEveryRepositoryHookIsInstalledAndRemovedButAnOwnChoiceStays() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server, hook = "\(f.repo)/.git/hooks/commit-msg"
    _ = await s.ask(server, #"{"id":1,"method":"hooks.apply","params":{"on":true}}"#)
    #expect(FileManager.default.fileExists(atPath: hook))
    _ = await s.ask(server, #"{"id":2,"method":"hooks.apply","params":{"on":false}}"#)
    #expect(!FileManager.default.fileExists(atPath: hook))
    _ = await s.ask(server, #"{"id":3,"method":"hook.set","params":{"path":"\#(f.repo)","on":true}}"#)
    _ = await s.ask(server, #"{"id":4,"method":"hooks.apply","params":{"on":true}}"#)
    _ = await s.ask(server, #"{"id":5,"method":"hooks.apply","params":{"on":false}}"#)
    #expect(FileManager.default.fileExists(atPath: hook))
}

@Test func aRepositoryWithNoOriginIsNotAForcePush() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let e = await s.ws.engine(for: f.repo, log: { _ in }).0
    _ = try await e.git(f.repo, ["remote", "remove", "origin"])
    let plan = s.result(await s.ask(s.server, #"{"id":1,"method":"run.plan","params":{"paths":["\#(f.repo)"]}}"#))
    #expect(plan["summary"] as? String == "noPush" && plan["forcePushes"] as? Int == 0 && plan["safetyCopies"] as? Int == 1)
}

@Test func turningKeepCleanOffLeavesAHandInstalledHook() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    await s.add()
    let server = s.server, hook = "\(f.repo)/.git/hooks/commit-msg"
    let e = await s.ws.engine(for: f.repo, log: { _ in }).0
    try await e.installHook(f.repo)
    _ = await s.ask(server, #"{"id":1,"method":"hooks.apply","params":{"on":true}}"#)
    _ = await s.ask(server, #"{"id":2,"method":"hooks.apply","params":{"on":false}}"#)
    #expect(FileManager.default.fileExists(atPath: hook))
}
