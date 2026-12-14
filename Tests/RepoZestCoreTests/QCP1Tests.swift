import Foundation
import Testing
@testable import RepoZestCore

private func ask(_ server: Server, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
    let line = String(decoding: try JSONSerialization.data(withJSONObject: ["id": 1, "method": method, "params": params] as [String: Any]), as: UTF8.self)
    let out = await server.reply(to: line) { _ in }
    return try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] ?? [:]
}

private func breakConfig(_ repo: String) throws {
    try Tool.exclusive { try "[broken\n".write(toFile: "\(repo)/.git/config", atomically: false, encoding: .utf8) }
}

@Test func theBackupJustMadeSurvivesAClockThatMovedBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    e.keepBackups = 1
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let ahead = "\(folder)/backup-20300101000000.tar"
    try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: ahead)) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(86_400)], ofItemAtPath: ahead)
    let made = try await e.backup(f.repo)
    #expect(FileManager.default.fileExists(atPath: made) && !FileManager.default.fileExists(atPath: ahead))
}

/// The new one is dated after every older one, so the next prune still ranks them in the order they were made.
@Test(arguments: [BackupMode.archive, .files]) func backupsStayInOrderAfterAClockThatMovedBack(mode: BackupMode) async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine(mode)
    e.keepBackups = 2
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let ahead = "\(folder)/backup-20300101000000.tar"
    try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: ahead)) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(86_400)], ofItemAtPath: ahead)
    let first = try await e.backup(f.repo)
    let second = try await e.backup(f.repo)
    #expect(FileManager.default.fileExists(atPath: first) && FileManager.default.fileExists(atPath: second))
    #expect(!FileManager.default.fileExists(atPath: ahead))
    #expect(e.backups(f.repo).first?.path == second)
}

@Test func theUndoPointJustSavedIsTheNewestAfterAClockThatMovedBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let first = try await e.saveUndo(f.repo)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(86_400)], ofItemAtPath: first)
    let second = try await e.saveUndo(f.repo)
    #expect(await e.undoPoint(f.repo)?.path == second)
}

@Test func openingARepositoryGitRefusesKeepsGitsReason() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, _, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try breakConfig(f.repo)
    do { _ = try await ws.root(root, log: { _ in }); Issue.record("opened") }
    catch { #expect(Workspace.message(error).contains("bad config"), "\(error)") }
    let listed = try await ask(Server(workspace: ws, version: "1"), "list")
    let repo = ((listed["result"] as? [String: Any])?["repos"] as? [[String: Any]])?.first
    #expect((repo?["error"] as? String)?.contains("bad config") == true, "\(listed)")
}

@Test func scanNamesTheRepositoriesItCouldNotRead() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, _, _, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try breakConfig(f.repo)
    let scanned = try await ask(Server(workspace: ws, version: "1"), "scan", ["folder": f.repo])
    let failed = (scanned["result"] as? [String: Any])?["failed"] as? [String]
    #expect(failed?.count == 1, "\(scanned)")
}

@Test func aBackupFolderThatCannotBeReadIsNotAnEmptyOne() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, _, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    UserDefaults(suiteName: suite)!.set("\(f.tmp)/gone", forKey: "backupFolder")
    let server = Server(workspace: ws, version: "1")
    let usage = try await ask(server, "backup.usage")
    #expect(((usage["error"] as? [String: Any])?["message"] as? String)?.contains("gone") == true, "\(usage)")
    let safety = try await ask(server, "safety.get", ["path": root])
    #expect(((safety["result"] as? [String: Any])?["backupProblem"] as? String)?.contains("gone") == true, "\(safety)")
}

@Test func setAsideChangesThatCannotComeBackAreTheRepositorysError() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, _, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(whereSeparator: \.isNewline).map(String.init)
    let file = "\(f.repo)/\(try #require(tracked.first))"
    try Tool.exclusive { try "set aside\n".write(toFile: file, atomically: false, encoding: .utf8) }
    _ = try await f.engine().setAside(f.repo)
    try Tool.exclusive { try "newer\n".write(toFile: file, atomically: false, encoding: .utf8) }
    let server = Server(workspace: ws, version: "1")
    let listed = try await ask(server, "list")
    let inspected = try await ask(server, "inspect", ["path": root])
    let entry = ((listed["result"] as? [String: Any])?["repos"] as? [[String: Any]])?.first
    let one = inspected["result"] as? [String: Any]
    for reply in [entry, one] {
        #expect((reply?["error"] as? String)?.contains("are saved under") == true && reply?["inspection"] is [String: Any], "\(String(describing: reply))")
    }
    #expect(one?["profileID"] is String)
}

#if os(Windows)
@Test func theInstallManagersNewestPythonIsFoundWithoutItsAliases() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-managed-\(UUID().uuidString)").path.replacingOccurrences(of: "/", with: "\\")
    defer { try? fm.removeItem(atPath: tmp) }
    for name in ["pythoncore-3.9-64", "pythoncore-3.14-64", "pythoncore-3.15t-64", "other"] {
        try fm.createDirectory(atPath: "\(tmp)\\\(name)", withIntermediateDirectories: true)
        try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: "\(tmp)\\\(name)\\python.exe")) }
    }
    #expect(try Tool.path("python3", searching: [], managed: tmp) == "\(tmp)\\pythoncore-3.14-64\\python.exe")
    #expect(throws: Failure.self, "only Python comes from there") { try Tool.path("git", searching: [], managed: tmp) }
    #expect(Tool.managedPython(in: "relative") == nil)
}

/// An open file keeps the Recycle Bin from taking its folder.
@Test func aWorktreeTheRecycleBinRefusesIsReportedWithWhy() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, _, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try await Fixture.git(["worktree", "add", "-q", "-b", "side", "\(f.tmp)/side"], in: f.repo)
    let held = try #require(try FileManager.default.contentsOfDirectory(atPath: "\(f.tmp)/side").first { $0 != ".git" })
    let handle = try #require(FileHandle(forReadingAtPath: "\(f.tmp)/side/\(held)"))
    defer { try? handle.close() }
    let done = try await ask(Server(workspace: ws, version: "1"), "worktrees.remove", ["path": root])
    let kept = (done["result"] as? [String: Any])?["worktrees"] as? [[String: Any]]
    #expect((kept?.first?["keep"] as? String)?.contains("Recycle Bin") == true, "\(done)")
}
#endif

@Test func anAuthorNameThatLooksLikeAnOptionIsStillCreditedByMailmap() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["commit", "--allow-empty", "-m", "x", "--author", "--bogus-option <old@example.com>"], in: f.repo)
    let rules = Rules(identity: Identity(name: "Sam Owner", email: "sam@example.com"), aliases: ["old@example.com"])
    let e = Engine(backupBase: "\(f.tmp)/backups", filterRepo: Fixture.filterRepo, rules: rules, retryDelay: .zero) { _ in }
    #expect(try await e.mailmapLines(f.repo).contains { $0.contains("old@example.com") })
}
