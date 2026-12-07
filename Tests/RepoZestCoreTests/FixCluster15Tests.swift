import Foundation
import Testing
@testable import RepoZestCore

@Test func aTokenRepeatedAcrossScanBatchesIsReportedOnce() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    for i in 0..<7 { try Tool.exclusive { try "n=\(i)\nk=AKIAABCDEFGHIJKLMNOP\n".write(toFile: "\(f.repo)/f\(i).txt", atomically: true, encoding: .utf8) } }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "keys"], in: f.repo)
    var e = f.engine()
    e.scanBatchBlobs = 2
    #expect(try await e.scanSecrets(f.repo).filter { $0.kind == .token }.count == 1)
    e.scanBatchBlobs = 500; e.scanBatchBytes = 1   // every blob larger than the budget gets its own batch
    #expect(try await e.scanSecrets(f.repo).filter { $0.kind == .token }.count == 1)
}

private struct Boom: Error {}

@Test func aFailureAfterTheRewriteStillPutsTheRemovedEnvBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "API_KEY=abc\n".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "oops"], in: f.repo)
    var e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    e.afterFilterForTests = { throw Boom() }
    await #expect(throws: Boom.self) { try await e.removeSecrets(f.repo, found) }
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "API_KEY=abc\n")
}
