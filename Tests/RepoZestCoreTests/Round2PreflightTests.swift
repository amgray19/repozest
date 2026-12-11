import Foundation
import Testing
@testable import RepoZestCore

@Test func aCleanedButUnpushedCopyPassesTheRemoteCheckAgain() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)   // records origin's tips
    try await e.rewrite(f.repo)               // the push then fails or is declined: origin is untouched
    try await e.checkRemoteNotAhead(f.repo)
    #expect(try await e.push(f.repo) == .ok)
}

@Test func aScopedCleanDoesNotCountFinderFilesOnOtherBranches() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["checkout", "-q", "-b", "feature"], in: f.repo)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-f", ".DS_Store"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "finder"], in: f.repo)
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    var e = f.engine()
    e.scope = Scope(branches: ["main"])
    #expect(try await e.inspect(f.repo).finderFiles == 0)
}

@Test func aBranchNamedLikeAnOptionIsNeverRunAsOne() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let name = "--exec=touch${IFS}pwned"
    let ref = "refs/heads/\(name)"
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    try await Fixture.git(["push", "-q", "origin", ref], in: f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["update-ref", ref, "HEAD"], in: other)
    try await Fixture.git(["push", "-q", "origin", ref], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    let done = try await f.engine().combineWithRemote(f.repo)
    #expect(done == [name])
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/pwned"))
    #expect(try await Fixture.git(["rev-parse", "--abbrev-ref", "HEAD"], in: f.repo).hasPrefix("main"))
    #expect(!Engine.rebaseHint("-x", shared: "abcdef12").contains("git rebase"))
}

@Test func aPrivateKeyHeaderWithNoEndDoesNotMakeTheScanQuadratic() throws {
    let text = String(repeating: "-----BEGIN PRIVATE KEY-----\n", count: 4000)
    let regex = try #require(Engine.tokenPatterns.first { $0.label == String(localized: "Private key") }).regex
    let start = ContinuousClock.now
    _ = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    #expect(ContinuousClock.now - start < .seconds(1))
}

@Test func undoRefusesToOverwriteAnIgnoredFileTheCleanKept() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let file = "\(f.repo)/secret.cfg"
    try Tool.exclusive { try "K=old".write(toFile: file, atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "secret.cfg"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "key"], in: f.repo)
    _ = try await e.saveUndo(f.repo)
    // What secret removal leaves: gone from history, kept on disk, ignored.
    try await Fixture.git(["rm", "-q", "--cached", "secret.cfg"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "drop"], in: f.repo)
    try Tool.exclusive { try "secret.cfg\n".write(toFile: "\(f.repo)/.git/info/exclude", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "K=ROTATED".write(toFile: file, atomically: true, encoding: .utf8) }
    await #expect(throws: Failure.self) { try await e.undo(f.repo, force: true) }
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "K=ROTATED")
}
