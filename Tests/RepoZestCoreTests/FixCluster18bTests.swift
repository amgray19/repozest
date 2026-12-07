import Foundation
import Testing
@testable import RepoZestCore

@Suite struct FixCluster18bTests {
    @Test func undoPointExpiry() {
        let now = Date(), day = 86_400.0
        #expect(!Engine.undoPointExpired(now.addingTimeInterval(-(6 * day + 23 * 3600)), now: now))
        #expect(Engine.undoPointExpired(now.addingTimeInterval(-(7 * day + 3600)), now: now))
    }
}
