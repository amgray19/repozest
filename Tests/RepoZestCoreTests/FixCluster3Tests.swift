import Foundation
import Testing
@testable import RepoZestCore

@Test func sameSecondUndoPointIsTheNewest() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let first = try await e.saveUndo(f.repo)
    let second = try await e.saveUndo(f.repo)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: first)
    #expect(first != second)   // same-second stamps get a -1 suffix; a slow run may cross the second
    #expect(await e.undoPoint(f.repo)?.path == second, "the -1 bundle sorts lower by name but was written later")
}

@Test func backupThatFailsItsCheckIsRemoved() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    // A corrupt blob copies fine but fails git fsck in the backup.
    let file = try #require(try await Fixture.git(["ls-tree", "-r", "--name-only", "HEAD"], in: f.repo).split(separator: "\n").first)
    let oid = try await Fixture.git(["rev-parse", "HEAD:\(file)"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let object = "\(f.repo)/.git/objects/\(oid.prefix(2))/\(oid.dropFirst(2))"
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: object)
    try Tool.exclusive { try Data("not a git object".utf8).write(to: URL(fileURLWithPath: object)) }
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    #expect(e.backups(f.repo).isEmpty, "a backup that failed its check is never offered for restore")
    let parent = try #require(e.backupFolder(f.repo))
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).isEmpty, "no stale dest or .partial is left on disk")
}

@Test func largeFilesStreamedParseKeepsOnlyBigBlobs() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try Data(count: 5000).write(to: URL(fileURLWithPath: "\(f.repo)/big.bin")) }
    try Tool.exclusive { try Data(count: 3000).write(to: URL(fileURLWithPath: "\(f.repo)/small.bin")) }
    try await Fixture.git(["add", "big.bin", "small.bin"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "big"], in: f.repo)
    #expect(try await f.engine().largeFiles(f.repo, over: 4000) == [LargeFile(path: "big.bin", bytes: 5000)])
}

@Test func failedRestoreMovesTheOriginalBackFromTheTrash() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let empty = "\(f.tmp)/empty-backup"
    try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
    let info = BackupInfo(name: "backup-20260101000000Z", path: empty)
    await #expect(throws: Failure.self) { try await f.engine().restore(f.repo, from: info) }
    #expect(FileManager.default.fileExists(atPath: "\(f.repo)/.git"), "the original came back from the Trash")
    // shortcut: the restore-fails-then-move-back-fails branch (error names the Trash path) needs a seam to force; untested.
}
