import Foundation
import Testing
@testable import RepoZestCore

private func cleaned() async throws -> (Fixture, Engine) {
    let f = try await Fixture.make()
    let e = f.engine()
    try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    return (f, e)
}

@Test func undoAfterAnUntouchedCleanHasNothingToWarnAbout() async throws {
    let (f, e) = try await cleaned(); defer { f.cleanup() }
    #expect(try await e.undoLosses(f.repo).isEmpty)
    try await e.undo(f.repo)
}

@Test func undoRefusesWhenABranchWasAddedAfterTheClean() async throws {
    let (f, e) = try await cleaned(); defer { f.cleanup() }
    _ = try await Fixture.git(["checkout", "-q", "-b", "later"], in: f.repo)
    try await f.commit("Sam Owner", "sam@example.com", "new work")
    let losses = try await e.undoLosses(f.repo)
    #expect(losses.map(\.ref) == ["refs/heads/later"] && losses[0].added && losses[0].commits == 1)
    await #expect(throws: Failure.self) { try await e.undo(f.repo) }
    #expect(await e.undoPoint(f.repo) != nil, "a refused undo keeps the point")
}

@Test func undoRefusesWhenABranchMovedAndForceProceeds() async throws {
    let (f, e) = try await cleaned(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", "more work")
    let losses = try await e.undoLosses(f.repo)
    #expect(losses.count == 1 && !losses[0].added && losses[0].commits == 1)
    await #expect(throws: Failure.self) { try await e.undo(f.repo) }
    try await e.undo(f.repo, force: true)
    #expect(await e.undoPoint(f.repo) == nil)
}

@Test func undoListsATagAddedAfterTheClean() async throws {
    let (f, e) = try await cleaned(); defer { f.cleanup() }
    _ = try await Fixture.git(["tag", "v-later"], in: f.repo)
    #expect(try await e.undoLosses(f.repo).map(\.ref) == ["refs/tags/v-later"])
}
