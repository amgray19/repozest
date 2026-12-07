import Testing
@testable import RepoZestCore

@Suite struct FixCluster14Tests {
    private func profile(_ label: String, _ aliases: [String]) -> Profile {
        Profile(label: label, identity: Identity(name: "Me", email: "me@example.com"), aliases: aliases)
    }

    @Test func untouchedDraftTakesNew() {
        let old = profile("A", []), new = profile("A", ["x@example.com"])
        #expect(old.rebased(from: old, onto: new) == new)
    }

    @Test func editedDraftKeepsLabelAndGainsAlias() {
        let old = profile("A", [])
        var draft = old; draft.label = "Edited"
        var new = old; new.aliases = ["x@example.com"]
        let r = draft.rebased(from: old, onto: new)
        #expect(r.label == "Edited" && r.aliases == ["x@example.com"])
    }

    @Test func noDuplicatesAndNoChangeWhenAliasesSame() {
        let old = profile("A", ["a@example.com"])
        var draft = old; draft.label = "Edited"
        #expect(draft.rebased(from: old, onto: old) == draft)
        var new = old; new.aliases = ["a@example.com", "x@example.com"]
        draft.aliases.append("x@example.com")
        #expect(draft.rebased(from: old, onto: new).aliases == ["a@example.com", "x@example.com"])
    }
}
