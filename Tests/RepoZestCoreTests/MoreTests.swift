import Foundation
import Testing
@testable import RepoZestCore

@Test func trialRunCleansACopyAndMatchesThePreview() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let before = try await Fixture.git(["for-each-ref", "--format=%(objectname)"], in: f.repo)
    let t = try await e.trialRun(f.repo)
    #expect(t.ok, "\(t.mismatches)")
    #expect(t.planned == 4 && t.left.commits == 4 && t.left.kept == 1)
    #expect(try await Fixture.git(["for-each-ref", "--format=%(objectname)"], in: f.repo) == before, "the real repository is untouched")
}

@Test func cleanUnpushedLeavesPushedHistoryAlone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sole Owner", "owner@example.com", "new work\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
    try await f.commit("Claude", "noreply@anthropic.com", "new bot work")
    let pushed = try await Fixture.git(["rev-parse", "origin/main"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let e = f.engine()
    #expect(try await e.cleanUnpushed(f.repo) == 2)
    #expect(try await Fixture.git(["rev-parse", "HEAD~2"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines) == pushed,
            "the new commits sit on the unchanged pushed history, so a normal push works")
    let new = try await Fixture.git(["log", "-2", "--format=%an <%ae>%n%B"], in: f.repo)
    #expect(!new.contains("anthropic"))
    #expect(try await e.inspect(f.repo).analysis.trailers == 2, "pushed commits keep their lines until a full clean")
    #expect(try await e.cleanUnpushed(f.repo) == 0, "nothing left to do")
}

@Test func changesSetAsideComeBackAfterAClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try Tool.exclusive { try "edited".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    try Tool.exclusive { try "work in progress".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    #expect(try await e.setAside(f.repo) != nil)
    #expect(try await !e.inspect(f.repo).dirty)
    try await e.rewrite(f.repo)
    try await e.putBack(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/notes.txt", encoding: .utf8) == "work in progress")
    #expect(try String(contentsOfFile: "\(f.repo)/tracked.txt", encoding: .utf8) == "edited")
    #expect(try await e.inspect(f.repo).isClean)
    #expect(try await Fixture.git(["for-each-ref", "refs/repocleaner"], in: f.repo).isEmpty, "the saved ref is removed once applied")
    #expect(try await e.setAside(f.repo) != nil)
    try await e.putBack(f.repo)
}

@Test func graphCountsCommitsThatBecomeYours() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let g = try await f.engine().graphCount(f.repo, branch: "main")
    #expect(g == GraphCount(yours: 3, total: 4), "yours, your old address, and the bot; not the other person")
}

@Test func publishedAIListAcceptsOnlyExactIdentities() throws {
    let json = #"[{"identity":"Bot@Example.com"},{"identity":"claude[bot]"},{"identity":"anthropic"},{"identity":"a b[bot]"},{"identity":"x@"}]"#
    let list = try #require(Rules.remoteAI(Data(json.utf8)))
    #expect(list == ["<bot@example.com>", "claude[bot]"])
    let r = Rules(identity: Identity(name: "Me", email: "me@example.com"), extraAI: list)
    #expect(r.isAI("Bot <bot@example.com>"))
    #expect(!r.isAI("Person <robot@example.com>"), "a longer address doesn't match")
    #expect(Rules.remoteAI(Data("nope".utf8)) == nil)
}

@Test func liftingARulesetKeepsEveryOtherRule() throws {
    let rules = #"[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"pull_request","parameters":{"required_approving_review_count":1}}]"#
    let out = try JSONSerialization.jsonObject(with: GitHub.withoutForcePushBlock(Data(rules.utf8))) as! [[String: Any]]
    #expect(out.compactMap { $0["type"] as? String } == ["deletion", "pull_request"])
    #expect((out[1]["parameters"] as? [String: Any])?["required_approving_review_count"] as? Int == 1)
}

@Test func freePlanRefusalMeansNothingBlocks() {
    let refusal = Data(#"{"message":"Upgrade to GitHub Pro or make this repository public to enable this feature.","status":"403"}"#.utf8)
    #expect(GitHub.notOnPlan(403, refusal))
    #expect(!GitHub.notOnPlan(403, Data(#"{"message":"Resource not accessible by integration"}"#.utf8)), "a missing permission is still an error")
}

@Test func gitHubTextLosesClaudeFooterAndTrailer() {
    let r = Rules(identity: Identity(name: "Sam Owner", email: "sam@example.com"))
    let body = "Adds f.txt.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>"
    #expect(r.clean(text: body) == "Adds f.txt.\n")
}

@Test func untrackedFilesDontBlockAClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try Tool.exclusive { try "Finder".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    #expect(try await !e.inspect(f.repo).dirty, "an untracked file isn't an uncommitted change")
    try await e.rewrite(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/.DS_Store", encoding: .utf8) == "Finder", "the clean leaves it alone")
    #expect(try await e.inspect(f.repo).isClean)
    try Tool.exclusive { try "edited".write(toFile: "\(f.repo)/tracked.txt", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["add", "tracked.txt"], in: f.repo)
    #expect(try await e.inspect(f.repo).dirty, "a tracked change still counts")
}

@Test func cleanRemovesFinderFilesFromHistory() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try FileManager.default.createDirectory(atPath: "\(f.repo)/sub", withIntermediateDirectories: true)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/sub/.DS_Store", atomically: true, encoding: .utf8) }
    try await f.commit("Sam Owner", "sam@example.com", "oops")
    let e = f.engine()
    #expect(try await e.inspect(f.repo).finderFiles == 1)
    try await e.rewrite(f.repo)
    #expect(try await Fixture.git(["log", "--all", "--format=%H", "--", ":(glob)**/.DS_Store"], in: f.repo).isEmpty)
    let i = try await e.inspect(f.repo)
    #expect(i.finderFiles == 0 && i.isClean)
    try Tool.exclusive { try "y".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "work".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }
    for (k, v) in [("user.name", "Sam Owner"), ("user.email", "sam@example.com")] { try await Fixture.git(["config", k, v], in: f.repo) }   // CI has no global identity
    try await e.commitAll(f.repo)
    #expect(try await Fixture.git(["ls-files"], in: f.repo).contains("notes.txt"))
    #expect(try await !Fixture.git(["ls-files"], in: f.repo).contains(".DS_Store"), "a commit RepoZest makes skips Finder files")
}

@Test func claudeSessionLinkIsRemoved() async throws {
    let r = Rules(identity: Identity(name: "Sam Owner", email: "sam@example.com"))
    let msg = "Add state rules\n\nClaude-Session: https://claude.ai/code/session_01AbC\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
    #expect(r.clean(text: msg) == "Add state rules\n")
    #expect(r.footers(in: "Notes\n\nClaude-Session: https://example.com/x").isEmpty, "only claude.ai links")
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Sam Owner", "sam@example.com", msg)
    let e = f.engine()
    #expect(try await e.inspect(f.repo).analysis.footers >= 1)
    try await e.rewrite(f.repo)
    #expect(try await !Fixture.git(["log", "--all", "--format=%B"], in: f.repo).contains("Claude-Session"), "the Python rewrite removes it too")
}

@Test func changedTrackedFinderFileDoesntStopAClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "a".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await f.commit("Sam Owner", "sam@example.com", "committed by mistake")
    try Tool.exclusive { try "b".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await !e.inspect(f.repo).dirty, "a changed .DS_Store isn't uncommitted work")
    try await e.commitAll(f.repo)   // nothing to save: no error
    try await e.rewrite(f.repo)
    #expect(try await Fixture.git(["log", "--all", "--format=%H", "--", ":(glob)**/.DS_Store"], in: f.repo).isEmpty)
    #expect(try await e.inspect(f.repo).isClean)
}

@Test func backupSizeSkipsWhatBackupsSkip() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let before = await Engine.backupSize(f.repo)
    #expect(before > 0)
    try FileManager.default.createDirectory(atPath: "\(f.repo)/node_modules", withIntermediateDirectories: true)
    try Tool.exclusive { try Data(count: 5_000_000).write(to: URL(fileURLWithPath: "\(f.repo)/node_modules/big")) }
    #expect(await Engine.backupSize(f.repo) == before, "node_modules isn't backed up, so it isn't counted")
    try Tool.exclusive { try Data(count: 5_000_000).write(to: URL(fileURLWithPath: "\(f.repo)/big")) }
    #expect(await Engine.backupSize(f.repo) >= before + 5_000_000)
}

@Test func durationsReadNaturally() {
    #expect(roughDuration(20) == "under a minute")
    #expect(roughDuration(61) == "about 1 minute")
    #expect(roughDuration(25 * 60) == "about 25 minutes")
    #expect(roughDuration(3 * 3600) == "about 3 hours")
    #expect(roughDuration(2.6 * 3600) == "about 2.5 hours")
}
