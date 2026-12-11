import Foundation
import Testing
@testable import RepoZestCore

@Test func aFinderOnlyCommitIsPreviewedAndStaysAfterAClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await f.commit("Pat", "pat@example.com", "finder only")
    try await Fixture.git(["add", "-f", ".DS_Store"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Pat", "-c", "user.email=pat@example.com", "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-qm", "finder file"], in: f.repo)
    let e = f.engine()
    let finder = try await e.finderCommits(f.repo)
    #expect(finder.count == 1)
    let plan = e.rules.plan(try await e.commits(f.repo), finderCommits: finder)
    #expect(plan.contains { $0.removesFinderFiles && finder.contains($0.sha) })
    let count = try await Fixture.git(["rev-list", "--all", "--count"], in: f.repo)
    try await e.rewrite(f.repo)
    #expect(try await Fixture.git(["rev-list", "--all", "--count"], in: f.repo) == count, "every commit stays")
    #expect(try await e.finderCommits(f.repo).isEmpty)
}
