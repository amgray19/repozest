import Foundation
import Testing
@testable import RepoZestCore

@Test func sameSecondUndoPointInADotBundleFolderStaysInItsFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let repo = "\(f.tmp)/tool.bundle"
    try FileManager.default.moveItem(atPath: f.repo, toPath: repo)
    let e = f.engine()
    let first = try await e.saveUndo(repo)
    let second = try await e.saveUndo(repo)
    #expect(first != second)
    #expect((second as NSString).deletingLastPathComponent == (first as NSString).deletingLastPathComponent,
            "only the file name gets the -n suffix, never the repo folder")
}

@Test func missingTipRecordListsBranchesTheUndoPointLacks() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    let point = try #require(await e.undoPoint(f.repo)).path
    try FileManager.default.removeItem(atPath: point + ".tips")   // as if the write failed or the app quit first
    // Nothing says whether the clean or later work moved a branch, so both are listed.
    #expect(try await e.undoLosses(f.repo).map(\.ref).contains("refs/heads/main"))
    try await Fixture.git(["branch", "later"], in: f.repo)
    let losses = try await e.undoLosses(f.repo)
    #expect(losses.contains { $0.ref == "refs/heads/later" && $0.added })
    await #expect(throws: Failure.self) { try await e.undo(f.repo) }
    #expect(await e.undoPoint(f.repo) != nil, "a refused undo keeps the point")
}
