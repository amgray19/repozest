import Foundation
import Testing
import Synchronization
@testable import RepoZestCore

private func commit(_ f: Fixture, _ files: [String: String]) async throws {
    for (path, text) in files {
        try FileManager.default.createDirectory(atPath: ("\(f.repo)/\(path)" as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Tool.exclusive { try text.write(toFile: "\(f.repo)/\(path)", atomically: true, encoding: .utf8) }
    }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "-c", "commit.gpgsign=false",
                           "commit", "-qm", "files"], in: f.repo)
}

@Test func oneEditedFileDoesNotLeaveTheOtherRewrittenFilesOld() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commit(f, ["conf": "SECRET123\n", "sub/other": "SECRET123\n", "dir/gone": "bye\n"])
    let rules = "\(f.tmp)/replace.txt"
    try Tool.exclusive { try "SECRET123==>REMOVED\n".write(toFile: rules, atomically: true, encoding: .utf8) }
    let said = Mutex("")
    let e = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: f.rules) { t in said.withLock { $0 += t } }
    try await e.runFilterRepo(f.repo, ["--replace-text", rules, "--invert-paths", "--path", "dir/gone",
                                       "--message-callback", "open('conf', 'wb').write(b'SECRET123 edited\\n')\nreturn message"], shown: "test")
    #expect(try String(contentsOfFile: "\(f.repo)/conf", encoding: .utf8) == "SECRET123 edited\n")
    #expect(try String(contentsOfFile: "\(f.repo)/sub/other", encoding: .utf8) == "REMOVED\n")
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/dir"), "the removed file and its empty folder are gone")
    #expect(try await Fixture.git(["status", "--porcelain"], in: f.repo) == " M conf\n")
    #expect(said.withLock { $0 }.contains("before you commit: conf"))
}

@Test func theOldDiskCachesAreDeletedAndNothingElse() throws {
    let fm = FileManager.default
    let caches = fm.temporaryDirectory.appendingPathComponent("rz-caches-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: caches) }
    // The three names the app and CLI used. On a case-insensitive disk the first two are one folder.
    let folders = ["repozest", "RepoZest", "com.leftwardlabs.repozest"]
    for folder in folders + ["someone.else"] {
        let dir = caches.appendingPathComponent(folder)
        try fm.createDirectory(at: dir.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData/blob", "keep"] {
            try Tool.exclusive { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        }
    }
    GitHub.purgeOldCaches(in: caches)
    for folder in folders { #expect(try fm.contentsOfDirectory(atPath: caches.appendingPathComponent(folder).path) == ["keep"], "\(folder)") }
    #expect(try fm.contentsOfDirectory(atPath: caches.appendingPathComponent("someone.else").path).count == 5)
}

@Test func useRemoteVersionTakesTheRewrittenTagsAndKeepsTheOldOnesInTheUndoPoint() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    let e = f.engine()
    try await e.checkRemoteNotAhead(other)
    _ = try await e.saveUndo(other)   // the app takes the undo point before every clean
    try await e.rewrite(other)
    #expect(try await e.push(other) == .ok)
    let old = try await Fixture.git(["rev-parse", "v1"], in: f.repo)
    await #expect(throws: RemoteAhead.self) { try await e.checkRemoteNotAhead(f.repo) }
    let point = try await e.saveUndo(f.repo)   // the safety copy, as the app takes it
    try await e.takeRemote(f.repo)
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.repo) == Fixture.git(["rev-parse", "v1"], in: f.bare))
    try await e.checkRemoteNotAhead(f.repo)
    #expect(try await Fixture.git(["bundle", "list-heads", point], in: f.repo).contains("\(old.trimmingCharacters(in: .whitespacesAndNewlines)) refs/tags/v1"))
}
