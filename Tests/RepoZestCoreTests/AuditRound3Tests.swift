import Foundation
import Testing
@testable import RepoZestCore

/// A workspace over the fixture with the repository in its list, and a `serve` over it.
private func serve(_ f: Fixture) async throws -> (server: Server, ws: Workspace, data: URL, root: String, suite: String) {
    let data = URL(fileURLWithPath: f.tmp).appendingPathComponent("data")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let sam = Profile(label: "Personal", identity: f.me, aliases: ["me-old@example.com"])
    try Tool.exclusive { try JSONEncoder().encode(StoredProfiles(profiles: [sam], defaultID: sam.id)).write(to: data.appendingPathComponent("profiles.json")) }
    let root = try await Fixture.git(["rev-parse", "--show-toplevel"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    try Tool.exclusive { try JSONSerialization.data(withJSONObject: [["path": root, "dirtyAction": "skip"]]).write(to: data.appendingPathComponent("repos.json")) }
    let suite = "rz-r3-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    d.set("\(f.tmp)/backups", forKey: "backupFolder"); d.set(true, forKey: "backupsEnabled")
    let ws = Workspace(dataFolder: data, defaults: d, filterRepo: Fixture.filterRepo, warn: { _ in })
    return (Server(workspace: ws, version: "1"), ws, data, root, suite)
}

private func reply(_ server: Server, _ method: String, _ params: [String: Any] = [:]) async throws -> (result: [String: Any]?, error: String?) {
    let line = String(decoding: try JSONSerialization.data(withJSONObject: ["id": 1, "method": method, "params": params]), as: UTF8.self)
    let out = await server.reply(to: line) { _ in }
    let json = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] ?? [:]
    return (json["result"] as? [String: Any], (json["error"] as? [String: Any])?["message"] as? String)
}

#if os(Windows)
@Test func aBackupDriveThatIsNotThereIsAProblem() throws {
    let drive = try #require("ZYXWVUTSRQ".first { !FileManager.default.fileExists(atPath: "\($0):/") })
    let e = Engine(backupBase: "\(drive):\\Backups", filterRepo: Fixture.filterRepo, rules: Rules(identity: Identity(name: "Sam Owner", email: "sam@example.com"))) { _ in }
    #expect(e.backupProblem == "\(drive):/ is not connected. Connect it, then try again.")
}
#endif

@Test func updatingFromTheRemoteKeepsAnUntrackedFile() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try Tool.exclusive { try "keep me".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    try await f.engine().takeRemote(f.repo)
    #expect(try await Fixture.git(["log", "-1", "--format=%s"], in: f.repo).hasPrefix("remote work"))
    #expect(try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8) == "keep me")
}

@Test func aFolderIsOnlyRecyclableWhenTheRemoteHasEverything() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let clone = "\(f.tmp)/clone", e = f.engine()
    try await Fixture.git(["clone", "-q", "-c", "core.autocrlf=false", f.bare, clone], in: f.tmp)
    #expect(try await e.onlyHere(clone) == nil)

    try Tool.exclusive { try "x".write(toFile: "\(clone)/notes.txt", atomically: true, encoding: .utf8) }
    #expect(try await e.onlyHere(clone)?.contains("untracked") == true)
    try FileManager.default.removeItem(atPath: "\(clone)/notes.txt")

    try await Fixture.git(["tag", "local-only"], in: clone)
    #expect(try await e.onlyHere(clone) == "the tag local-only isn't on the remote")
    try await Fixture.git(["tag", "-d", "local-only"], in: clone)

    try await f.commit("Sam Owner", "sam@example.com", "not pushed", in: clone)
    #expect(try await e.onlyHere(clone) == "HEAD has commits that aren't on the remote")
    try await Fixture.git(["push", "-q", "origin", "main"], in: clone)
    #expect(try await e.onlyHere(clone) == nil)

    try await Fixture.git(["branch", "side"], in: clone)
    #expect(try await e.onlyHere(clone) == nil, "a branch of pushed commits loses nothing")
    try await Fixture.git(["remote", "set-url", "origin", "\(f.tmp)/gone.git"], in: clone)
    #expect(try await e.onlyHere(clone) == "the remote couldn't be reached")
}

@Test func aDamagedRepositoryStillListsAndRestoresItsBackups() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (server, ws, _, root, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let (e, _) = await ws.engine(for: root, log: { _ in })
    _ = try await e.backup(root)
    try Tool.exclusive { try "garbage".write(toFile: "\(root)/.git/HEAD", atomically: true, encoding: .utf8) }

    let safety = try await reply(server, "safety.get", ["path": root])
    let backups = try #require(safety.result?["backups"] as? [[String: Any]], "\(safety.error ?? "")")
    let restored = try await reply(server, "restore", ["path": root, "folder": try #require(backups.first?["path"] as? String)])
    #expect(restored.error == nil)
    #expect(try await Fixture.git(["rev-list", "--count", "HEAD"], in: root).hasPrefix("4"))
}

@Test func aBackupThatLostObjectsIsNotRestored() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine(.files)
    let dest = try await e.backup(f.repo)
    let objects = "\(dest)/.git/objects"
    let head = try await Fixture.git(["rev-parse", "HEAD"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let lost = "\(objects)/\(head.prefix(2))/\(head.dropFirst(2))"
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lost)
    try FileManager.default.removeItem(atPath: lost)
    try Tool.exclusive { try "current".write(toFile: "\(f.repo)/current.txt", atomically: true, encoding: .utf8) }
    let backup = try #require(e.backups(f.repo).first)
    await #expect(throws: Failure.self) { try await e.restore(f.repo, from: backup) }
    #expect(FileManager.default.fileExists(atPath: "\(f.repo)/current.txt"), "the current folder stays")
}

@Test func combiningIsRefusedWhileProfilesAreUnreadable() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (server, _, data, root, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try Tool.exclusive { try "{".write(to: data.appendingPathComponent("profiles.json"), atomically: true, encoding: .utf8) }
    let answer = try await reply(server, "combine", ["path": root, "backup": true])
    #expect(answer.error?.contains("profiles.json is unreadable") == true, "\(answer.error ?? "no error")")
}

@Test func anUnreadableListIsAnErrorNotAnEmptyList() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (server, _, data, _, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try Tool.exclusive { try "{".write(to: data.appendingPathComponent("repos.json"), atomically: true, encoding: .utf8) }
    let answer = try await reply(server, "list")
    #expect(answer.error?.contains("repos.json is unreadable") == true, "\(answer.error ?? "no error")")
}

@Test func aRefusedSettingsRequestChangesNothing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (_, ws, _, _, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    #expect(throws: Failure.self) { try ws.setSettings(backupFolder: nil, backupsEnabled: false, backupMode: nil, keepBackups: 3, extraAI: ["ab"]) }
    #expect(ws.settings.backupsEnabled && ws.settings.keepBackups == 0)
}

@Test func theHookFindsAnotherPythonWhenItsOwnIsGone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let path = try await f.engine().hookPath(f.repo)
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Tool.exclusive { try Rules.windowsHook(f.rules.hookScript, python: "\(f.tmp)/uninstalled/python.exe").write(toFile: path, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/new.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "new.txt"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "-c", "commit.gpgsign=false", "commit", "-q",
                           "-m", "new\n\nCo-Authored-By: Claude <noreply@anthropic.com>"], in: f.repo)
    #expect(try await !Fixture.git(["log", "-1", "--format=%B"], in: f.repo).contains("anthropic"))
}

/// Repository B inside the listed repository A, both listed, each with one backup.
private func nested(_ f: Fixture) async throws -> (server: Server, ws: Workspace, outer: String, inner: String, suite: String) {
    let (_, _, data, outer, suite) = try await serve(f)
    try Tool.exclusive { try "inner/\n".write(toFile: "\(outer)/.git/info/exclude", atomically: true, encoding: .utf8) }
    let inner = "\(outer)/inner"
    try await Fixture.git(["init", "-q", "-b", "main", inner], in: f.tmp)
    try await f.commit("Sam Owner", "sam@example.com", "inner work", in: inner)
    try Tool.exclusive { try JSONSerialization.data(withJSONObject: [outer, inner].map { ["path": $0, "dirtyAction": "skip"] })
        .write(to: data.appendingPathComponent("repos.json")) }
    let ws = Workspace(dataFolder: data, defaults: UserDefaults(suiteName: suite)!, filterRepo: Fixture.filterRepo, warn: { _ in })
    for repo in [outer, inner] { _ = try await ws.engine(for: repo, log: { _ in }).0.backup(repo) }
    return (Server(workspace: ws, version: "1"), ws, outer, inner, suite)
}

@Test func aDamagedRepositoryInsideAnotherNeverReachesTheOuterOne() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let (server, ws, outer, inner, suite) = try await nested(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let theirs = await ws.engine(for: outer, log: { _ in }).0.backups(outer).map(\.path)
    try Tool.exclusive { try "garbage".write(toFile: "\(inner)/.git/HEAD", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "current".write(toFile: "\(outer)/current.txt", atomically: true, encoding: .utf8) }
    try FileManager.default.createDirectory(atPath: "\(inner)/src", withIntermediateDirectories: true)
    #expect(try await reply(server, "clean", ["path": "\(inner)/src"]).error?.contains("is not a Git repository") == true)

    let listed = try await reply(server, "list").result?["repos"] as? [[String: Any]]
    #expect((listed?.last?["error"] as? String)?.hasSuffix("is not a Git repository") == true)
    let backups = try await reply(server, "safety.get", ["path": inner]).result?["backups"] as? [[String: Any]] ?? []
    let mine = backups.compactMap { $0["path"] as? String }
    #expect(mine.count == 1 && !mine.contains(theirs[0]))
    #expect(try await reply(server, "restore", ["path": inner, "folder": theirs[0]]).error != nil)
    #expect(try await reply(server, "clean", ["path": inner]).error?.contains("is not a Git repository") == true)
    #expect(try await reply(server, "restore", ["path": inner, "folder": try #require(mine.first)]).error == nil)
    #expect(FileManager.default.fileExists(atPath: "\(outer)/current.txt"), "the outer repository was not replaced")

    // With no .git at all there is nothing to stand for the inner one, and the outer one must not.
    try FileManager.default.moveItem(atPath: "\(inner)/.git", toPath: "\(f.tmp)/inner-git")
    for method in ["safety.get", "clean", "push"] {
        #expect(try await reply(server, method, ["path": inner]).error?.contains("is not a Git repository") == true, "\(method)")
    }
}

@Test func editsGitHidesKeepTheFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let clone = "\(f.tmp)/clone", e = f.engine()
    try await Fixture.git(["clone", "-q", "-c", "core.autocrlf=false", f.bare, clone], in: f.tmp)
    let file = String(try await Fixture.git(["ls-files"], in: clone).split(whereSeparator: \.isNewline)[0])
    for (on, off) in [("--assume-unchanged", "--no-assume-unchanged"), ("--skip-worktree", "--no-skip-worktree")] {
        try await Fixture.git(["update-index", on, file], in: clone)
        #expect(try await e.onlyHere(clone)?.contains("edits Git doesn't show") == true, "\(on)")
        try await Fixture.git(["update-index", off, file], in: clone)
    }
    #expect(try await e.onlyHere(clone) == nil)
}

@Test func anEmbeddedRepositoryKeepsTheFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let clone = "\(f.tmp)/clone"
    try await Fixture.git(["clone", "-q", "-c", "core.autocrlf=false", f.bare, clone], in: f.tmp)
    try await Fixture.git(["init", "-q", "-b", "main", "\(clone)/inner"], in: f.tmp)
    try await f.commit("Sam Owner", "sam@example.com", "inner work", in: "\(clone)/inner")
    try await f.commit("Sam Owner", "sam@example.com", "embed", in: clone)
    try await Fixture.git(["push", "-q", "origin", "main"], in: clone)
    #expect(try await f.engine().onlyHere(clone) == "it has submodules")
}

@Test func aCommitOnlyTheReflogHoldsKeepsTheFolderButACleanDoesNot() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let clone = "\(f.tmp)/clone", e = f.engine()
    try await Fixture.git(["clone", "-q", "-c", "core.autocrlf=false", f.bare, clone], in: f.tmp)
    let (_, ws, _, _, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    #expect(try await ws.clean(clone, push: true, backups: true, log: { _ in }).pushed)   // the app's own clean and push
    #expect(try await e.onlyHere(clone) == nil, "a freshly cleaned and pushed clone")

    try await f.commit("Sam Owner", "sam@example.com", "set aside", in: clone)
    try await Fixture.git(["reset", "-q", "--hard", "HEAD~1"], in: clone)
    #expect(try await e.onlyHere(clone) == "its reflog has commits that aren't on the remote")
}

@Test func aBrokenBackupInsideAnotherRepositoryIsNotRestored() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let inner = "\(f.repo)/inner", e = f.engine(.files)
    try await Fixture.git(["init", "-q", "-b", "main", inner], in: f.tmp)
    try await f.commit("Sam Owner", "sam@example.com", "inner work", in: inner)
    let dest = try await e.backup(inner)
    try FileManager.default.removeItem(atPath: "\(dest)/.git/HEAD")   // Git no longer sees a repository there, and looks further up
    try Tool.exclusive { try "current".write(toFile: "\(inner)/current.txt", atomically: true, encoding: .utf8) }
    let backup = try #require(e.backups(inner).first)
    await #expect(throws: Failure.self) { try await e.restore(inner, from: backup) }
    #expect(FileManager.default.fileExists(atPath: "\(inner)/current.txt"))
}

@Test func anOutdatedHookIsRewrittenAndSomeoneElsesIsNot() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var (_, ws, _, root, suite) = try await serve(f)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let e = await ws.engine(for: root, log: { _ in }).0
    let path = try await e.hookPath(root)
    try await e.installHook(root)
    let current = try String(contentsOfFile: path, encoding: .utf8)
    try Tool.exclusive { try "#!/bin/sh\n\(Engine.hookMarker): old.\nexec '/gone/python' -\n".write(toFile: path, atomically: true, encoding: .utf8) }
    #expect(await ws.applyHooks(log: { _ in }).isEmpty)
    #expect(try String(contentsOfFile: path, encoding: .utf8) == current)

    let theirs = "#!/bin/sh\n# Mine.\n\(Engine.hookMarker) is mentioned here.\n"
    try Tool.exclusive { try theirs.write(toFile: path, atomically: true, encoding: .utf8) }
    _ = await ws.applyHooks(everywhere: true, log: { _ in })
    #expect(try String(contentsOfFile: path, encoding: .utf8) == theirs)
    #expect(await e.hookState(root) != .installed)
    try await e.removeHook(root)
    #expect(try String(contentsOfFile: path, encoding: .utf8) == theirs)
}
