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
    for l in ["not json", #"{"id":"a","method":"nope"}"#, #"{"id":7}"#, "", #"{"id":2,"method":"settings.get"}"#] { input.yield(l) }
    input.finish()
    let collected = Mutex<[String]>([])
    await server.run(lines: lines) { l in collected.withLock { $0.append(l) } }
    out = collected.withLock { $0 }
    let r = out.map(Session.parse)
    #expect(r.count == 4)
    #expect(r[0]["id"] is NSNull && s.error(r[0]) != nil)
    #expect(r[1]["id"] as? String == "a" && s.error(r[1]) == #"Unknown method "nope"."#)
    #expect(r[2]["id"] as? Int == 7 && s.error(r[2]) != nil)
    #expect(r[3]["id"] as? Int == 2 && s.result(r[3])["keepBackups"] as? Int == 0)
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
    let url = "https://sam:SECRETTOKEN123@example.com/project.git"
    try await Fixture.git(["config", "remote.origin.url", url], in: f.repo)
    try await Fixture.git(["config", "url.\(f.bare).insteadOf", url], in: f.repo)
    let server = s.server
    var replies: [String] = []
    // First the URL reaches nothing: list shows the origin and a clean fails, both with the token in play.
    try await Fixture.git(["config", "--unset", "url.\(f.bare).insteadOf"], in: f.repo)
    try await Fixture.git(["config", "remote.origin.url", "https://sam:SECRETTOKEN123@localhost.invalid/project.git"], in: f.repo)
    replies.append(await server.reply(to: #"{"id":1,"method":"add","params":{"paths":["\#(f.repo)"]}}"#, emit: s.sink))
    let listed = await server.reply(to: #"{"id":2,"method":"list"}"#, emit: s.sink)
    replies.append(listed)
    #expect(listed.contains("\"origin\":\"https://localhost.invalid/project.git\""), "the URL stays, its credentials go")
    let failed = await server.reply(to: #"{"id":3,"method":"clean","params":{"path":"\#(f.repo)","backup":false}}"#, emit: s.sink)
    replies.append(failed)
    #expect(s.error(Session.parse(failed)) != nil)
    replies.append(Server.failure(.int(4), "could not reach https://sam:SECRETTOKEN123@example.com/x.git"))
    try await Fixture.git(["config", "remote.origin.url", url], in: f.repo)
    try await Fixture.git(["config", "url.\(f.bare).insteadOf", url], in: f.repo)
    let line = await server.reply(to: #"{"id":9,"method":"clean","params":{"path":"\#(f.repo)","push":true,"backup":true}}"#, emit: s.sink)
    replies.append(line)
    let r = Session.parse(line)
    #expect(s.error(r) == nil, "\(r)")
    let res = s.result(r)
    #expect(res["pushed"] as? Bool == true && (res["inspection"] as? [String: Any])?["isClean"] as? Bool == true)
    #expect(try await s.ws.engine(for: f.repo, log: { _ in }).0.inspect(f.repo).isClean)
    let events = s.emitted.filter { $0["event"] != nil }
    #expect(events.contains { $0["event"] as? String == "log" && $0["id"] as? Int == 9 })
    #expect(events.contains { $0["event"] as? String == "status" && $0["text"] as? String == "Backing up" })
    #expect(events.contains { $0["event"] as? String == "progress" && $0["done"] as? Int == 0 })
    #expect((res["inspection"] as? [String: Any])?["latestBackup"] is String, "the backup was taken and listed")
    let all = (s.lines.withLock { $0 } + replies).joined()
    #expect(!all.contains("SECRETTOKEN123"))
}

@Test func cleanRefusesTrackedChangesLikeTheCLI() async throws {
    let f = try await Fixture.make()
    let s = try Session(f, backups: false); defer { s.finish() }
    let file = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").first.map(String.init)!
    try Tool.exclusive { try "changed".write(toFile: "\(f.repo)/\(file)", atomically: true, encoding: .utf8) }
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    let r = await s.ask(s.server, #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)","push":true,"backup":false}}"#)
    #expect(s.error(r)?.hasPrefix("Files changed after RepoZest checked this repository") == true, "\(r)")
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
    let before = try await Fixture.git(["for-each-ref", "refs/heads", "refs/tags"], in: f.repo)
    let running = Task { await server.reply(to: #"{"id":1,"method":"clean","params":{"path":"\#(f.repo)","push":true}}"#, emit: sink) }
    for _ in 0..<600 where !reached.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(50)) }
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

@Test func combineAndUndoAndProfilesAnswer() async throws {
    let f = try await Fixture.make()
    let s = try Session(f); defer { s.finish() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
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

/// The built command-line tool, found next to the package; the test is skipped when `swift build` has not produced it.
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

@Test(.enabled(if: builtBinary != nil)) func theBuiltProcessSpeaksTheProtocol() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let data = "\(f.tmp)/data"
    let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    p.executableURL = URL(fileURLWithPath: builtBinary!)
    p.arguments = ["serve", "--data-folder", data]
    p.standardInput = input; p.standardOutput = output; p.standardError = errors
    try Tool.exclusive { try p.run() }
    // A stuck child fails the test instead of holding the run until the CI timeout.
    let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: watchdog)
    defer { watchdog.cancel() }
    let requests = ["{\"id\":\"é\",\"method\":\"add\",\"params\":{\"paths\":[\"\(f.repo)\"]}}", "garbage", "{\"id\":2,\"method\":\"list\"}"]
    try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
    try input.fileHandleForWriting.close()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(p.terminationStatus == 0, "stderr: \(said); stdout: \(String(decoding: out, as: UTF8.self))")
    #expect(!out.contains(0x0D), "no newline translation")
    let r = String(decoding: out, as: UTF8.self).split(separator: "\n").map { Session.parse(String($0)) }
    #expect(r.count == 3 && r[0]["id"] as? String == "é" && r[1]["id"] is NSNull && r[2]["id"] as? Int == 2)
    #expect(((r[2]["result"] as? [String: Any])?["repos"] as? [[String: Any]])?.first?["path"] as? String == (try await Fixture.git(["rev-parse", "--show-toplevel"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)))
}
