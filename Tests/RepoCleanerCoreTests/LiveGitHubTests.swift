import Foundation
import Testing
@testable import RepoCleanerCore

/// Read-only checks against the real GitHub API. Skipped unless RC_LIVE_TOKEN and RC_LIVE_REPO (owner/name) are set.
private let live: (GitHub, String, String)? = {
    let env = ProcessInfo.processInfo.environment
    guard let t = env["RC_LIVE_TOKEN"], let r = env["RC_LIVE_REPO"]?.split(separator: "/"), r.count == 2 else { return nil }
    return (GitHub(token: t), String(r[0]), String(r[1]))
}()

@Test(.enabled(if: live != nil)) func liveReadOnlyCalls() async throws {
    let (gh, owner, name) = live!
    let login = try await gh.login()
    #expect(login.lowercased() == owner.lowercased())
    let emails = try await gh.accountEmails()
    #expect(emails.emails.contains { $0.hasSuffix("@users.noreply.github.com") })
    print("LIVE emails: \(emails.emails.count) addresses, complete list: \(emails.complete)")
    let repo = try await gh.repo(owner, name)
    print("LIVE repo: private \(repo.private), admin \(repo.permissions?.admin ?? false), default branch \(repo.defaultBranch)")
    let rules = try await gh.blockingRulesets(owner, name)
    print("LIVE rulesets blocking force push: repo \(rules.repo.count), org \(rules.org.count)")
    let block = try await gh.forcePushBlock(owner, name, branch: repo.defaultBranch)
    print("LIVE branch protection blocks force push: \(block != nil)")
    let pulls = try await gh.myPulls(owner, name, login: login)
    let texts = try await gh.myTexts(owner, name, login: login)
    print("LIVE your pulls \(pulls.count), issues and comments \(texts.count)")
    let mine = try await gh.myRepos()
    print("LIVE repositories listed: \(mine.count)")
}

/// Changes a throwaway repository: cleans your pull request, issue, and comment text, then rewrites and force-pushes it.
/// Skipped unless RC_LIVE_TOKEN and RC_LIVE_WRITE_REPO (owner/name) are set; git push uses GIT_CONFIG_* from the environment.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RC_LIVE_WRITE_REPO"] != nil && live != nil))
func liveCleansTextAndForcePushes() async throws {
    let env = ProcessInfo.processInfo.environment
    let gh = live!.0
    let parts = env["RC_LIVE_WRITE_REPO"]!.split(separator: "/").map(String.init)
    let (owner, name) = (parts[0], parts[1])
    let login = try await gh.login()
    let rules = Rules(identity: Identity(name: "Sam Owner", email: "sam@example.com"))
    func dirty(_ s: String) -> Bool { s.contains("Generated with") || s.contains("noreply@anthropic.com") }

    // Text on GitHub
    var texts = try await gh.myPulls(owner, name, login: login).compactMap { p in p.body.map { GitHubText(kind: .pull, number: p.number, title: p.title, body: $0) } }
    texts += try await gh.myTexts(owner, name, login: login)
    #expect(texts.contains { dirty($0.body) }, "the scratch repository starts with AI footers")
    for t in texts where dirty(t.body) { try await gh.setText(owner, name, t, rules.clean(text: t.body)) }
    var after = try await gh.myPulls(owner, name, login: login).compactMap(\.body)
    after += try await gh.myTexts(owner, name, login: login).map(\.body)
    #expect(!after.contains(where: dirty), "every description and comment is clean")
    #expect(after.contains { $0.hasPrefix("Adds f.txt.") }, "the rest of the text stays")

    // History, rewritten and force-pushed
    let tmp = NSTemporaryDirectory() + "rc-live-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    _ = try await Fixture.git(["clone", "--quiet", "https://github.com/\(owner)/\(name).git", "repo"], in: tmp)
    let repo = tmp + "/repo"
    _ = try await Fixture.git(["fetch", "--quiet", "origin", "feature:feature"], in: repo)
    let e = Engine(backupBase: tmp + "/backups", filterRepo: Fixture.filterRepo, rules: rules, retryDelay: .zero) { _ in }
    #expect(try await e.inspect(repo).analysis.trailers > 0)
    try await e.rewrite(repo)
    #expect(try await e.push(repo) == .ok)
    struct C: Decodable { struct Inner: Decodable { struct A: Decodable { let name: String; let email: String }; let author: A; let message: String }; let commit: Inner }
    let (data, _) = try await gh.send("GET", "/repos/\(owner)/\(name)/commits?sha=main&per_page=20")
    let remote = try JSONDecoder().decode([C].self, from: data)
    #expect(remote.count == 4)
    #expect(remote.filter { $0.commit.author.name == "Sam Owner" }.count == 3, "yours and the AI tool's commits are yours")
    #expect(remote.contains { $0.commit.author.email == "other@example.com" }, "the other person keeps their credit")
    #expect(!remote.contains { dirty($0.commit.message) }, "no AI lines left on GitHub")
}
