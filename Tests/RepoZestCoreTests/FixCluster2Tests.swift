import Foundation
import Testing
@testable import RepoZestCore

@Test func remoteAIKeepsLastGoodListOnUndecodableData() {
    #expect(Rules.remoteAI(Data(#"{"version":2}"#.utf8)) == nil)
    #expect(Rules.remoteAI(Data("<html>".utf8)) == nil)
    #expect(Rules.remoteAI(Data("[]".utf8)) == [])
}

@Test func remoteAIAcceptsVersionedWrapper() {
    let json = #"{"version":2,"identities":[{"identity":"claude[bot]"}]}"#
    #expect(Rules.remoteAI(Data(json.utf8)) == ["claude[bot]"])
}

@Test func toolPathAcceptsAbsoluteExecutable() throws {
    #expect(try Tool.path("/usr/bin/codesign") == "/usr/bin/codesign")
}

@Test func toolPathRejectsMissingAndNonExecutableAbsolutePaths() {
    #expect(throws: Failure.self) { try Tool.path("/nonexistent/dir/tool") }
    #expect(throws: Failure.self) { try Tool.path("/etc/hosts") }
}

@Test func downloadedVersionMustMatchReleaseAndBeNewer() {
    #expect(versionMatchesRelease("1.2.0", release: "1.2", current: "1.1.9"))
    #expect(!versionMatchesRelease("1.0.0", release: "1.0.0", current: "1.1.0"), "downgrade")
    #expect(!versionMatchesRelease("1.2.0", release: "1.3.0", current: "1.1.0"), "tag mismatch")
    #expect(!versionMatchesRelease("", release: "1.3.0", current: "1.1.0"), "empty version")
}

@Test func futureStoredCheckDateCountsAsDue() {
    let now = Date()
    #expect(checkIsDue(last: nil, now: now))
    #expect(checkIsDue(last: now.addingTimeInterval(3600), now: now))
    #expect(checkIsDue(last: now.addingTimeInterval(-90_000), now: now))
    #expect(!checkIsDue(last: now.addingTimeInterval(-60), now: now))
}
