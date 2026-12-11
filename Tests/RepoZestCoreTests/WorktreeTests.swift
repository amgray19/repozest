import Foundation
import Testing
@testable import RepoZestCore

@Test func extraWorktreesGoOnlyWhenNothingWouldBeLost() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    func add(_ name: String, _ extra: [String]) async throws -> String {
        try await Fixture.git(["worktree", "add", "-q"] + extra + ["\(f.tmp)/\(name)"], in: f.repo)
        return "\(f.tmp)/\(name)"
    }
    let clean = try await add("clean", ["-b", "clean"])
    let onBranch = try await add("snapshot", ["--detach"])
    let gone = try await add("gone", ["-b", "gone"])
    try FileManager.default.removeItem(atPath: gone)
    // Only deletions and an untracked link: nothing there to lose.
    let hollow = try await add("hollow", ["--detach"])
    for file in try FileManager.default.contentsOfDirectory(atPath: hollow) where file != ".git" {
        try FileManager.default.removeItem(atPath: "\(hollow)/\(file)")
    }
    try FileManager.default.createSymbolicLink(atPath: "\(hollow)/link", withDestinationPath: f.repo)
    let dirty = try await add("dirty", ["-b", "dirty"])
    try "x".write(toFile: "\(dirty)/new.txt", atomically: false, encoding: .utf8)
    let locked = try await add("locked", ["-b", "locked"])
    try await Fixture.git(["worktree", "lock", "--reason", "in use", locked], in: f.repo)
    let loose = try await add("loose", ["--detach"])
    try await f.commit("Sole Owner", "owner@example.com", "only here", in: loose)

    let e = f.engine()
    await #expect(throws: (any Error).self) { try await e.backup(f.repo) }
    let (removed, kept) = try await e.removeExtraWorktrees(f.repo)
    func names(_ t: [Worktree]) -> Set<String> { Set(t.map { ($0.path as NSString).lastPathComponent }) }
    #expect(names(removed) == ["clean", "snapshot", "gone", "hollow"])
    #expect(names(kept) == ["dirty", "locked", "loose"])
    #expect(!FileManager.default.fileExists(atPath: clean) && !FileManager.default.fileExists(atPath: onBranch))
    #expect(FileManager.default.fileExists(atPath: "\(dirty)/new.txt") && FileManager.default.fileExists(atPath: loose))
    #expect(try await e.extraWorktrees(f.repo).count == 3)
    try await Fixture.git(["rev-parse", "--verify", "refs/heads/clean"], in: f.repo)   // branches stay
}

@Test func aLinkedWorktreeNamesItsMainFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["worktree", "add", "-q", "-b", "side", "\(f.tmp)/side"], in: f.repo)
    do { try await f.engine().backup("\(f.tmp)/side"); Issue.record("backed up a linked worktree") }
    catch { #expect(Workspace.message(error).contains("project. Add that folder instead.")) }
}

@Test func aFolderThatIsNotThisRepositorysWorktreeStays() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    func add(_ name: String) async throws -> String {
        try await Fixture.git(["worktree", "add", "-q", "-b", name, "\(f.tmp)/\(name)"], in: f.repo)
        return "\(f.tmp)/\(name)"
    }
    // A tampered record naming another project, and a folder that lost its .git file and is used for something else.
    let victim = "\(f.tmp)/victim"
    try await Fixture.git(["init", "-q", victim], in: f.tmp)
    _ = try await add("forged")
    try "\(victim)/.git\n".write(toFile: "\(f.repo)/.git/worktrees/forged/gitdir", atomically: false, encoding: .utf8)
    let reused = try await add("reused")
    try FileManager.default.removeItem(atPath: "\(reused)/.git")
    // Submodule commits made in a worktree live in its record, which removal would delete.
    _ = try await add("modules")
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/worktrees/modules/modules/dep", withIntermediateDirectories: true)

    let (removed, kept) = try await f.engine().removeExtraWorktrees(f.repo)
    #expect(removed.isEmpty && kept.count == 3, "\(removed)")
    #expect(FileManager.default.fileExists(atPath: victim) && FileManager.default.fileExists(atPath: reused))
    // Added as the repository, a linked worktree never offers its own folder.
    let own = try await f.engine().extraWorktrees("\(f.tmp)/modules")
    #expect(!own.contains { $0.path.hasSuffix("/modules") })
}
