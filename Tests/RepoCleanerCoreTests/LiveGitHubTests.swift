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
