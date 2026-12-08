import Foundation
import Testing
@testable import RepoZestCore

@Test func changesLeftAsideByACutShortCleanComeBackOnACleanTree() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    #expect(try await !e.recoverAside(f.repo), "nothing waiting")
    try Tool.exclusive { try "edited".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    #expect(try await e.setAside(f.repo) != nil)   // the app is killed here, before putBack
    #expect(try await e.recoverAside(f.repo))
    #expect(try String(contentsOfFile: "\(f.repo)/tracked.txt", encoding: .utf8) == "edited")
    #expect(try await Fixture.git(["for-each-ref", "refs/repocleaner"], in: f.repo).isEmpty)
}

@Test func changesLeftAsideWaitWhenTheTreeHasNewerEdits() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try Tool.exclusive { try "edited".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    #expect(try await e.setAside(f.repo) != nil)
    try Tool.exclusive { try "newer".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    await #expect(throws: Failure.self) { try await e.recoverAside(f.repo) }
    #expect(try String(contentsOfFile: "\(f.repo)/tracked.txt", encoding: .utf8) == "newer", "newer edits untouched")
    #expect(try await !Fixture.git(["for-each-ref", "refs/repocleaner"], in: f.repo).isEmpty, "still saved")
}

@Test func settingChangesAsideTwiceKeepsTheEarlierSet() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try Tool.exclusive { try "first".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    let first = try #require(try await e.setAside(f.repo))
    try Tool.exclusive { try "second".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    await #expect(throws: Failure.self) { try await e.setAside(f.repo) }
    #expect(try await Fixture.git(["rev-parse", Engine.asideRef], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines) == first, "earlier set still saved")
    #expect(try String(contentsOfFile: "\(f.repo)/tracked.txt", encoding: .utf8) == "second", "newer edits untouched")
}

@Test func migratedSettingsAreReadableBeforeTheFirstRead() throws {
    // Fixed names: cfprefsd may leave an empty plist for each after removal, so reruns reuse two files instead of piling up.
    let suite = "com.leftwardlabs.repozest.tests", old = "com.leftwardlabs.repozest.tests-old"
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let d = try #require(UserDefaults(suiteName: suite))
    d.removePersistentDomain(forName: suite)
    d.setPersistentDomain(["backupFolder": "/Volumes/NAS/backups", "keepBackups": 3], forName: old)
    defer { d.removePersistentDomain(forName: suite); d.removePersistentDomain(forName: old) }
    let read = Migration.migrated(support: support, defaults: d, from: old)
    #expect(read.string(forKey: "backupFolder") == "/Volumes/NAS/backups")
    #expect(read.integer(forKey: "keepBackups") == 3)
}

@Test func setAsideNeverTakesTheUsersOwnStashWhenStashSavesNothing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    // The user's own stash entry.
    try Tool.exclusive { try "base".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    _ = try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "tracked"], in: f.repo)
    try Tool.exclusive { try "mine".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["stash", "push", "-q", "-m", "userstash"], in: f.repo)
    // A submodule whose pointer moved: a tracked change that git stash ignores.
    let sub = "\(f.tmp)/subsrc"
    _ = try await Fixture.git(["init", "-q", sub], in: f.tmp)
    _ = try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-q", "--allow-empty", "-m", "one"], in: sub)
    _ = try await Fixture.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", sub, "sub"], in: f.repo)
    _ = try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "add sub"], in: f.repo)
    _ = try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-q", "--allow-empty", "-m", "two"], in: "\(f.repo)/sub")
    #expect(try await e.setAside(f.repo) == nil)
    #expect(try await Fixture.git(["stash", "list"], in: f.repo).contains("userstash"))
}
