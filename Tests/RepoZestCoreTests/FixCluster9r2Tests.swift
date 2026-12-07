import Testing
import Foundation
@testable import RepoZestCore

@Test func rulesDerivedSetsTrackMutation() {
    var r = Rules(identity: .init(name: "Me", email: "me@x.com"), aliases: ["A@x.com"], extraAI: [" Bot "])
    #expect(r.isMine("a@x.com") && r.isAI("my bot"))
    r.aliases = ["b@x.com"]; r.extraAI = ["other"]
    #expect(!r.isMine("a@x.com") && r.isMine("B@x.com") && !r.isAI("my bot") && r.isAI("OTHER"))
    r.identity = .init(name: "Me", email: "new@x.com")
    #expect(r.isMine("new@x.com") && !r.isMine("me@x.com"))
}
