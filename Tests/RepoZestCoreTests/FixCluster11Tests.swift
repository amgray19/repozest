import Testing
import Foundation
@testable import RepoZestCore

// The CLI target (RepoZestCLI) is an executable and not directly testable; this covers the Core behavior behind its preview fix.
@Test func extraAIPatternsPlanCommitsThatEmptyExtraAIMisses() {
    let me = Identity(name: "Me", email: "me@example.com")
    let c = Commit(authorName: "Helper Bot", authorEmail: "bot@example.com", committerName: "Me", committerEmail: "me@example.com", message: "x", sha: "abc")
    let profile = Profile(label: "p", identity: me)
    #expect(profile.rules(extraAI: []).plan([c]).isEmpty)
    #expect(!profile.rules(extraAI: ["bot@example.com"]).plan([c]).isEmpty)
}
