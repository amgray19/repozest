import Foundation
import Testing
@testable import RepoZestCore

@Test func aiShareIsCachedUntilHistoryChanges() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let e = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: Rules(identity: Identity())) { _ in }
    _ = try await e.git(dir, ["init", "-q"])
    _ = try await e.git(dir, ["-c", "user.name=a", "-c", "user.email=a@x.io", "commit", "-q", "--allow-empty", "-m", "one"])
    let first = try await e.aiShare(dir)
    #expect(Engine.shares.withLock { $0[dir] } != nil)
    // A hit returns the stored value: plant a sentinel under the current key and expect it back.
    let hitKey = Engine.shares.withLock { $0[dir]?.key }
    let sentinel = AIShare(commits: -1)
    Engine.shares.withLock { $0[dir] = (hitKey!, sentinel) }
    #expect(try await e.aiShare(dir) == sentinel)
    Engine.shares.withLock { $0[dir] = (hitKey!, first) }
    _ = try await e.git(dir, ["-c", "user.name=a", "-c", "user.email=a@x.io", "commit", "-q", "--allow-empty", "-m", "two\n\nCo-authored-by: Claude <noreply@anthropic.com>"])
    let key = Engine.shares.withLock { $0[dir]?.key }
    _ = try await e.aiShare(dir)
    #expect(Engine.shares.withLock { $0[dir]?.key } != key)
}
