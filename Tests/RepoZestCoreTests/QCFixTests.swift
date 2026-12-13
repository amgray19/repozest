import Foundation
import Synchronization
import Testing
@testable import RepoZestCore

/// A workspace over the fixture with one profile, backups on, and the repository in the list.
private func workspace(_ f: Fixture, entry: [String: Any] = [:]) async throws -> (ws: Workspace, data: URL, root: String, suite: String) {
    let data = URL(fileURLWithPath: f.tmp).appendingPathComponent("data")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let sam = Profile(label: "Personal", identity: f.me, aliases: ["me-old@example.com"])
    try Tool.exclusive { try JSONEncoder().encode(StoredProfiles(profiles: [sam], defaultID: sam.id)).write(to: data.appendingPathComponent("profiles.json")) }
    let root = try await Fixture.git(["rev-parse", "--show-toplevel"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let repo = entry.merging(["path": root, "dirtyAction": "stash"]) { a, _ in a }
    try Tool.exclusive { try JSONSerialization.data(withJSONObject: [repo]).write(to: data.appendingPathComponent("repos.json")) }
    let suite = "rz-qc-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    d.set("\(f.tmp)/backups", forKey: "backupFolder"); d.set(true, forKey: "backupsEnabled")
    return (Workspace(dataFolder: data, defaults: d, filterRepo: Fixture.filterRepo, warn: { _ in }), data, root, suite)
}

private func reply(_ server: Server, _ request: [String: Any]) async throws -> [String: Any] {
    let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
    let out = await server.reply(to: line) { _ in }
    return try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] ?? [:]
}

@Test func aStopDuringAScheduledCleanLetsTheRewriteFinish() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sole Owner", "owner@example.com", "new\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
    var (ws, _, _, suite) = try await workspace(f, entry: ["autoClean": true])
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    ws.afterPointForTests = { withUnsafeCurrentTask { $0?.cancel() } }
    let run = ws
    let done = try await Task { try await run.autoCleanUnpushed(backups: true, log: { _ in }) }.value
    #expect(done.cleaned.map(\.commits) == [1] && done.failed.isEmpty)
    #expect(try await Fixture.git(["remote", "get-url", "origin"], in: f.repo).contains("remote.git"))
}

@Test func savingProfilesKeepsKeysALaterBuildAdded() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var (ws, data, _, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let file = data.appendingPathComponent("profiles.json")
    var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    var list = raw["profiles"] as! [[String: Any]]
    list[0]["sshKey"] = "later"
    list[0]["sign"] = true
    var identity = list[0]["identity"] as! [String: Any]
    identity["title"] = "Dr"
    list[0]["identity"] = identity
    raw["profiles"] = list; raw["version"] = 2
    try Tool.exclusive { try JSONSerialization.data(withJSONObject: raw).write(to: file) }
    ws.reload()
    var p = ws.profiles!.profiles[0]
    var fresh = Profile(label: "Personal", identity: p.identity)
    fresh.id = p.id   // as a client sends it: no `sign`
    p = fresh
    try ws.setProfiles([p], defaultID: p.id)
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    let first = (saved["profiles"] as! [[String: Any]])[0]
    #expect(saved["version"] as? Int == 2 && first["sshKey"] as? String == "later")
    #expect((first["identity"] as? [String: Any])?["title"] as? String == "Dr")
    #expect(first["sign"] == nil && (first["aliases"] as? [String]) == [])
}

@Test func anUnreadableProfilesFileRefusesACleanInServe() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (ws, data, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try Tool.exclusive { try Data("{".utf8).write(to: data.appendingPathComponent("profiles.json")) }
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: f.repo)
    let server = Server(workspace: ws, version: "dev")
    for request: [String: Any] in [["id": 1, "method": "clean", "params": ["path": root]], ["id": 2, "method": "autoClean"],
                                   ["id": 3, "method": "run.plan", "params": ["paths": [root]]]] {
        let message = (try await reply(server, request)["error"] as? [String: Any])?["message"] as? String
        #expect(message?.contains("is unreadable, so nothing was cleaned") == true, "\(request): \(message ?? "no error")")
    }
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: f.repo) == before)
}

@Test func restoringABackupTakenWithChangesSetAsidePutsThemBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "one\n".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "notes.txt"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "notes"], in: f.repo)
    try await Fixture.git(["push", "-q", "origin", "main"], in: f.repo)
    try Tool.exclusive { try "two\n".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    let (ws, _, root, suite) = try await workspace(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let server = Server(workspace: ws, version: "dev")
    let cleaned = try await reply(server, ["id": 1, "method": "clean", "params": ["path": root]])
    #expect(cleaned["error"] == nil, "\(cleaned)")
    let safety = try await reply(server, ["id": 2, "method": "safety.get", "params": ["path": root]])
    let backup = try #require(((safety["result"] as? [String: Any])?["backups"] as? [[String: Any]])?.first?["path"] as? String)
    let restored = try await reply(server, ["id": 3, "method": "restore", "params": ["path": root, "folder": backup]])
    #expect(restored["error"] == nil, "\(restored)")
    #expect(try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8) == "two\n")
    #expect(((restored["result"] as? [String: Any])?["inspection"] as? [String: Any])?["dirty"] as? Bool == true)
}

@Test func theKeptCopyOfASetAsideFileHasTheLineEndingsItHadOnDisk() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["config", "core.autocrlf", "true"], in: f.repo)
    try Tool.exclusive { try Data("KEY=1\r\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/.env")) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    try Tool.exclusive { try Data("KEY=2\r\n".utf8).write(to: URL(fileURLWithPath: "\(f.repo)/.env")) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    #expect(await e.asideCopy(f.repo, ".env")?.data == Data("KEY=2\r\n".utf8))
}

@Test func gitHubRepliesKeepEveryDocumentedKey() throws {
    let account = Server.AccountJSON(signedIn: true, login: Null(nil), source: Null("RepoZest"), rejected: false)
    let repo = Server.RepoInfoJSON(path: "p", fullName: "o/n", private: false, forks: 0, parent: Null(nil), canPush: Null(nil), admin: Null(nil))
    #expect(String(decoding: try JSONEncoder().encode(account), as: UTF8.self).contains(#""login":null"#))
    let text = String(decoding: try JSONEncoder().encode(repo), as: UTF8.self)
    for key in ["parent", "canPush", "admin"] { #expect(text.contains("\"\(key)\":null"), "\(key)") }
}

#if os(Windows)
@Test func profileFoldersMatchWhateverCaseAndSlashWindowsUses() {
    let work = Profile(label: "Work", identity: Identity(name: "Sam Owner", email: "sam@example.com"), folders: ["", #"c:\users\sam\work\"#])
    let home = Profile(label: "Home", identity: Identity(name: "Sam Owner", email: "sam@example.com"))
    let pick = { Profile.resolve($0, in: [home, work], defaultID: home.id)?.label }
    #expect(pick("C:/Users/Sam/Work/app") == "Work")
    #expect(pick("C:/Users/Sam/Workshop/app") == "Home")
}

@Test func aWorktreeOnAnUnpluggedDriveIsKept() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["worktree", "add", "-q", "-b", "side", "\(f.tmp)/side"], in: f.repo)
    let drive = try #require("QRSTUVWXYZ".first { !FileManager.default.fileExists(atPath: "\($0):/") })
    try Tool.exclusive { try "\(drive):/side/.git\n".write(toFile: "\(f.repo)/.git/worktrees/side/gitdir", atomically: false, encoding: .utf8) }
    let done = try await f.engine().removeExtraWorktrees(f.repo)
    #expect(done.removed.isEmpty && done.kept.map(\.keep) == ["on a drive that isn't connected"])
    #expect(FileManager.default.fileExists(atPath: "\(f.repo)/.git/worktrees/side"))
}

private final class Present: Sendable { let seen = Mutex<[Bool]>([]) }

@Test func theCurrentFolderStaysInPlaceWhileABackupUnpacks() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let present = Present()
    let head = "\(f.repo)/.git/HEAD"
    let e = Engine(backupBase: "\(f.tmp)/backups", filterRepo: Fixture.filterRepo, rules: f.rules, retryDelay: .zero, backupMode: .archive) { line in
        if line.hasPrefix("$ tar -x backup-") { present.seen.withLock { $0.append(FileManager.default.fileExists(atPath: head)) } }
    }
    let dest = try await e.backup(f.repo)
    _ = try await e.restore(f.repo, from: e.backups(f.repo).first { $0.path == dest }!)
    #expect(present.seen.withLock { $0 } == [true])
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.tmp).allSatisfy { !$0.hasPrefix(".rz-restore") })
}
#endif
