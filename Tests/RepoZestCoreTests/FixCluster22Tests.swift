import Testing
import Foundation
@testable import RepoZestCore

@Test(.enabled(if: notRoot)) func failedCopyThenDefaultsWrittenStillMigratesOldFilesOnRetry() throws {
    let fm = FileManager.default
    let support = fm.temporaryDirectory.appendingPathComponent("mig-\(UUID().uuidString)")
    let old = support.appendingPathComponent("RepoCleaner"), new = support.appendingPathComponent("RepoZest")
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try Tool.exclusive { try Data("old".utf8).write(to: old.appendingPathComponent("profiles.json")) }
    let locked = old.appendingPathComponent("locked.json")
    try Tool.exclusive { try Data("x".utf8).write(to: locked) }
    let lock = try Locked(locked.path)
    defer {
        lock.release()
        try? fm.removeItem(at: support)
    }
    let suiteName = "mig-\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: suiteName)!
    defer { suite.removePersistentDomain(forName: suiteName) }
    let none = "none.\(UUID().uuidString)"
    Migration.fromRepoCleaner(support: support, defaults: suite, from: none)
    #expect(!suite.bool(forKey: "migratedFromRepoCleaner"))
    try fm.createDirectory(at: new, withIntermediateDirectories: true)   // the app's first launch writes defaults
    try Tool.exclusive { try Data("default".utf8).write(to: new.appendingPathComponent("profiles.json")) }
    Migration.fromRepoCleaner(support: support, defaults: suite, from: none)   // repeat call in the same launch
    #expect(try String(contentsOf: new.appendingPathComponent("profiles.json"), encoding: .utf8) == "default")
    #expect(!suite.bool(forKey: "migratedFromRepoCleaner"))
    lock.release()
    _ = Migration.migrated(support: support, defaults: suite, from: none)   // next launch
    #expect(try String(contentsOf: new.appendingPathComponent("profiles.json"), encoding: .utf8) == "old")
    #expect(fm.fileExists(atPath: new.appendingPathComponent("locked.json").path))
    #expect(suite.bool(forKey: "migratedFromRepoCleaner"))
}
