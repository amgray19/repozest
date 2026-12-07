import Foundation
import Testing
@testable import RepoZestCore

@Test func aiToolLabelsEveryBuiltInIdentity() {
    let r = Rules(identity: Identity(name: "Me", email: "me@example.com"))
    #expect(r.aiTool("Claude <noreply@anthropic.com>") == "Claude Code")
    #expect(r.aiTool("Devin <DEVIN-AI-INTEGRATION[bot]@x.com>") == "Devin")
    #expect(r.aiTool("Claude Person <claude@example.com>") == nil)
    #expect(Rules.builtInAIRegexes.map(\.0) == Rules.builtInAI.map(\.label))
}
