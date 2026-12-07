import Foundation
import Testing
@testable import RepoZestCore

@Test func sameNamedReposKeepSeparateBackups() async throws {
    let a = try await Fixture.make(); defer { a.cleanup() }
    let b = try await Fixture.make(); defer { b.cleanup() }
    var e = a.engine()
    e.keepBackups = 1
    let first = try await e.backup(a.repo)
    let second = try await e.backup(b.repo)
    #expect(FileManager.default.fileExists(atPath: first), "pruning one repo never deletes another's backup")
    #expect(e.backups(a.repo).map(\.path) == [first])
    #expect(e.backups(b.repo).map(\.path) == [second])
}

@Test func oldNameOnlyBackupFolderIsStillFound() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let old = "\(f.tmp)/backups/project/backup-20200101000000.tar"
    try FileManager.default.createDirectory(atPath: (old as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: old)) }
    #expect(e.backups(f.repo).map(\.path) == [old])
}

@Test func archiveBackupSkipsATakenTarName() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine(.archive)
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let now = Date()
    let taken = (0..<10).map { "\(folder)/backup-\(Engine.stamp(now.addingTimeInterval(Double($0)))).tar" }
    for path in taken { try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: path)) } }
    let dest = try await e.backup(f.repo)
    #expect(!taken.contains(dest), "a same-second archive gets a new name instead of failing at the move")
}

@Test func backupProgressReadsTheKeyedFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try Tool.exclusive { try Data(count: 1234).write(to: URL(fileURLWithPath: "\(folder)/backup-20200101000000.tar.partial")) }
    #expect(await e.backupProgress(f.repo) == 1234)
}

// Slow: undo bundle names have one-second resolution, so the second bundle needs a new second.
@Test func newestIsByModificationTimeNotName() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let first = try await e.saveUndo(f.repo)
    try await Task.sleep(for: .seconds(1.1))
    _ = try await e.saveUndo(f.repo)   // the later name sorts higher
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: first)
    #expect(await e.undoPoint(f.repo)?.path == first, "the clock ran backward: the most recently written bundle wins")
}

@Test func pruneKeepsNewestByModificationTimeNotName() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    e.keepBackups = 1
    let folder = try #require(e.backupFolder(f.repo))
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let high = "\(folder)/backup-20300101000000.tar", low = "\(folder)/backup-20200101000000.tar"
    for p in [high, low] { try Tool.exclusive { try Data().write(to: URL(fileURLWithPath: p)) } }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: high)
    e.pruneBackups(f.repo, keep: 1)
    #expect(FileManager.default.fileExists(atPath: low) && !FileManager.default.fileExists(atPath: high))
}

@Test func filesBackupIsNewestDespiteCopiedMtime() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    #if !os(Windows)   // Windows Foundation can't set a folder's dates; its copy makes new folders anyway
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: f.repo)
    #endif
    let e = f.engine(.files)
    let dest = try await e.backup(f.repo)
    let m = try #require((try FileManager.default.attributesOfItem(atPath: dest))[.modificationDate] as? Date)
    #expect(Date().timeIntervalSince(m) < 120)
}
