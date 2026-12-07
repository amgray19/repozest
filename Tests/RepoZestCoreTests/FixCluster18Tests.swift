import Testing
@testable import RepoZestCore

@Suite struct FixCluster18Tests {
    @Test func slugAcceptsOrdinary() {
        let s = GitHub.slug("https://github.com/me/my-repo_1.x")
        #expect(s?.owner == "me" && s?.name == "my-repo_1.x")
    }

    @Test func slugRejectsUnsafeSegments() {
        #expect(GitHub.slug("https://github.com/me/repo%3Fx") == nil)
        #expect(GitHub.slug("https://github.com/me/..") == nil)
        #expect(GitHub.slug("https://github.com/./repo") == nil)
    }
}
