import Testing
import Foundation
@testable import RepoZestCore

@Test func migrationCopiesFolderAndLeavesNoTempFolder() throws {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("mig-\(UUID().uuidString)")
    let old = support.appendingPathComponent("RepoCleaner")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Tool.exclusive { try Data("x".utf8).write(to: old.appendingPathComponent("profiles.json")) }
    defer { try? FileManager.default.removeItem(at: support) }
    let suite = UserDefaults(suiteName: "mig-\(UUID().uuidString)")!
    Migration.fromRepoCleaner(support: support, defaults: suite, from: "none.\(UUID().uuidString)")
    #expect(FileManager.default.fileExists(atPath: support.appendingPathComponent("RepoZest/profiles.json").path))
    #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("RepoZest.migrating").path))
    #expect(suite.bool(forKey: "migratedFromRepoCleaner"))
}

@Test func failedMigrationCopyLeavesNoFoldersOrFlagAndRetrySucceeds() throws {
    let fm = FileManager.default
    let support = fm.temporaryDirectory.appendingPathComponent("mig-\(UUID().uuidString)")
    let old = support.appendingPathComponent("RepoCleaner")
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    let locked = old.appendingPathComponent("locked.json")
    try Tool.exclusive { try Data("x".utf8).write(to: locked) }
    let lock = try Locked(locked.path)
    defer {
        lock.release()
        try? fm.removeItem(at: support)
    }
    let suite = UserDefaults(suiteName: "mig-\(UUID().uuidString)")!
    let new = support.appendingPathComponent("RepoZest"), temp = support.appendingPathComponent("RepoZest.migrating")
    Migration.fromRepoCleaner(support: support, defaults: suite, from: "none.\(UUID().uuidString)")
    #expect(!fm.fileExists(atPath: new.path))
    #expect(!fm.fileExists(atPath: temp.path))
    #expect(!suite.bool(forKey: "migratedFromRepoCleaner"))
    lock.release()
    Migration.fromRepoCleaner(support: support, defaults: suite, from: "none.\(UUID().uuidString)")
    #expect(fm.fileExists(atPath: new.appendingPathComponent("locked.json").path))
    #expect(suite.bool(forKey: "migratedFromRepoCleaner"))
}

@Test func staleMigratingFolderDoesNotBlockMigration() throws {
    let fm = FileManager.default
    let support = fm.temporaryDirectory.appendingPathComponent("mig-\(UUID().uuidString)")
    let old = support.appendingPathComponent("RepoCleaner"), temp = support.appendingPathComponent("RepoZest.migrating")
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    try Tool.exclusive { try Data("junk".utf8).write(to: temp.appendingPathComponent("stale.txt")) }
    try Tool.exclusive { try Data("x".utf8).write(to: old.appendingPathComponent("profiles.json")) }
    defer { try? fm.removeItem(at: support) }
    let suite = UserDefaults(suiteName: "mig-\(UUID().uuidString)")!
    Migration.fromRepoCleaner(support: support, defaults: suite, from: "none.\(UUID().uuidString)")
    #expect(fm.fileExists(atPath: support.appendingPathComponent("RepoZest/profiles.json").path))
    #expect(!fm.fileExists(atPath: support.appendingPathComponent("RepoZest/stale.txt").path))
    #expect(!fm.fileExists(atPath: temp.path))
    #expect(suite.bool(forKey: "migratedFromRepoCleaner"))
}
