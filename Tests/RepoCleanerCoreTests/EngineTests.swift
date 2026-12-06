import Foundation
import Testing
@testable import RepoCleanerCore

/// A throwaway repo whose history mixes you, an old address of yours, an AI bot, AI trailers, and another person.
struct Fixture {
    static let filterRepo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/git-filter-repo").path
    let tmp: String
    var repo: String { "\(tmp)/project" }
    var bare: String { "\(tmp)/remote.git" }
    let me = Identity(name: "Sole Owner", email: "owner@example.com")
    var rules: Rules { Rules(identity: me, aliases: ["me-old@example.com"]) }

    func engine() -> Engine {
        Engine(backupBase: "\(tmp)/backups", filterRepo: Self.filterRepo, rules: rules, retryDelay: .zero) { _ in }
    }

    @discardableResult
    static func git(_ args: [String], in dir: String) async throws -> String {
        let r = try await Tool.run("git", args, in: dir, log: { _ in })
        guard r.code == 0 else { throw Failure(r.out) }
        return r.out
    }

    func commit(_ name: String, _ email: String, _ message: String, in dir: String? = nil) async throws {
        let dir = dir ?? repo
        try UUID().uuidString.write(toFile: "\(dir)/\(UUID().uuidString)", atomically: true, encoding: .utf8)
        try await Self.git(["add", "-A"], in: dir)
        try await Self.git(["-c", "user.name=\(name)", "-c", "user.email=\(email)", "-c", "commit.gpgsign=false",
                            "-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", message], in: dir)
    }

    static func make() async throws -> Fixture {
        let f = Fixture(tmp: FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)").path)
        try FileManager.default.createDirectory(atPath: f.tmp, withIntermediateDirectories: true)
        try await git(["init", "-q", "--bare", "-b", "main", f.bare], in: f.tmp)
        try await git(["init", "-q", "-b", "main", f.repo], in: f.tmp)
        try await f.commit("Other Person", "other@example.com",
                           "feat\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-authored-by: Pat Human <pat@example.com>")
        try await f.commit("Old Me", "me-old@example.com", "alias commit")
        try await f.commit("Claude", "noreply@anthropic.com", "bot commit")
        try await f.commit("Sole Owner", "owner@example.com", "mine\n\nCo-Authored-By: Cursor Agent <cursoragent@cursor.com>")
        try await git(["tag", "v1"], in: f.repo)
        try await git(["remote", "add", "origin", f.bare], in: f.repo)
        try await git(["push", "-q", "origin", "main", "v1"], in: f.repo)
        return f
    }

    func cleanup() { try? FileManager.default.removeItem(atPath: tmp) }
}

@Test func analysisClaimsOnlyYouAndAI() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let i = try await f.engine().inspect(f.repo)
    #expect(i.analysis.trailers == 2)        // Claude and Cursor, not Pat
    #expect(i.analysis.toClaim == 2)         // the old address and the Claude bot
    #expect(i.analysis.kept == 1)            // Other Person
    #expect(i.analysis.hasYours)
    #expect(!i.isClean && !i.dirty && i.origin == f.bare)
}

@Test func cleanKeepsOtherPeopleAndPushes() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    let dest = try await e.backup(f.repo)
    #expect(FileManager.default.fileExists(atPath: "\(dest)/.git/HEAD"))
    #expect(e.latestBackup(f.repo) == (dest as NSString).lastPathComponent)
    try await e.rewrite(f.repo)
    let i = try await e.inspect(f.repo)
    #expect(i.isClean)
    #expect(i.origin == f.bare, "origin restored after filter-repo")
    #expect(i.analysis.authors.map(\.line).sorted() == ["Other Person <other@example.com>", "Sole Owner <owner@example.com>"])
    let messages = try await Fixture.git(["log", "--all", "--format=%B"], in: f.repo)
    #expect(messages.contains("Co-authored-by: Pat Human <pat@example.com>"))
    #expect(!messages.lowercased().contains("anthropic") && !messages.contains("cursoragent"))
    #expect(try await e.push(f.repo) == .ok)
    #expect(try await e.inspect(f.bare, withStatus: false).isClean, "remote holds the clean history")
}

@Test func refusesToRewriteUncommittedWork() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try "work".write(toFile: "\(f.repo)/unsaved", atomically: true, encoding: .utf8)
    await #expect(throws: Failure.self) { try await f.engine().rewrite(f.repo) }
    #expect(FileManager.default.fileExists(atPath: "\(f.repo)/unsaved"))
    #expect(try await f.engine().inspect(f.repo).dirty)
}

@Test func refusesToOverwriteUnseenRemoteCommits() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    await #expect(throws: RemoteAhead(gap: .behind, branches: ["main"])) { try await f.engine().checkRemoteNotAhead(f.repo) }
    try await f.engine().takeRemote(f.repo)
    #expect(try await Fixture.git(["log", "-1", "--format=%s"], in: f.repo).hasPrefix("remote work"))
    try await f.engine().checkRemoteNotAhead(f.repo)
}

@Test func recognizesARemoteCleanedFromAnotherCopy() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    let e = f.engine()
    try await e.rewrite(other)
    #expect(try await e.push(other) == .ok)
    await #expect(throws: RemoteAhead(gap: .alreadyRewritten, branches: ["main"])) { try await e.checkRemoteNotAhead(f.repo) }
    try await e.takeRemote(f.repo)
    #expect(try await e.inspect(f.repo).isClean)
    try await e.checkRemoteNotAhead(f.repo)
}

@Test func refusesToTakeRemoteWhenBothSidesChanged() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: f.repo)
    await #expect(throws: RemoteAhead(gap: .diverged, branches: ["main"])) { try await f.engine().checkRemoteNotAhead(f.repo) }
    await #expect(throws: RemoteAhead(gap: .diverged, branches: ["main"])) { try await f.engine().takeRemote(f.repo) }
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: f.repo) == before, "local work untouched")
}

@Test func backupNeedsAReachableFolder() {
    let none = Engine(backupBase: nil, filterRepo: "", rules: Rules(identity: Identity())) { _ in }
    #expect(none.backupProblem != nil)
    let gone = Engine(backupBase: "/Volumes/No Such Drive \(UUID())/Backups", filterRepo: "", rules: Rules(identity: Identity())) { _ in }
    #expect(gone.backupProblem?.contains("is not connected") == true)
    let local = Engine(backupBase: NSTemporaryDirectory(), filterRepo: "", rules: Rules(identity: Identity())) { _ in }
    #expect(local.backupProblem == nil)
}

@Test func scanFindsReposAndSkipsCaches() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    for d in ["node_modules/dep/.git", ".hidden/hrepo/.git", ".cache/crepo/.git"] {
        try FileManager.default.createDirectory(atPath: "\(f.tmp)/\(d)", withIntermediateDirectories: true)
    }
    let base = URL(fileURLWithPath: f.tmp)
    let plain = Engine.findRepos(under: base).map { ($0 as NSString).lastPathComponent }
    let hidden = Engine.findRepos(under: base, hidden: true).map { ($0 as NSString).lastPathComponent }
    #expect(plain.contains("project") && !plain.contains("dep") && !plain.contains("remote.git") && !plain.contains("hrepo"))
    #expect(hidden.contains("hrepo") && !hidden.contains("crepo"))
    #expect(Engine.findRepos(under: URL(fileURLWithPath: f.repo)) == [f.repo])
}

/// A scanned repo is untrusted: its config must not get git to run anything while we look at it.
@Test func untrustedRepoConfigRunsNothing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let trap = "\(f.tmp)/trap.sh", marker = "\(f.tmp)/TRAP-RAN"
    try "#!/bin/sh\ntouch '\(marker)'\ncat\n".write(toFile: trap, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trap)
    let e = f.engine()

    try await Fixture.git(["config", "core.fsmonitor", trap], in: f.repo)
    _ = try await e.inspect(f.repo)
    #expect(!FileManager.default.fileExists(atPath: marker), "core.fsmonitor")

    try "* filter=evil\n".write(toFile: "\(f.repo)/.gitattributes", atomically: true, encoding: .utf8)
    try await Fixture.git(["config", "filter.evil.clean", trap], in: f.repo)
    _ = try await e.inspect(f.repo, withStatus: false)
    #expect(!FileManager.default.fileExists(atPath: marker), "filter driver")

    let tree = try await Fixture.git(["mktree"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let forged = "tree \(tree)\nauthor a <a@a> 1700000000 +0000\ncommitter a <a@a> 1700000000 +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n AAAA\n -----END PGP SIGNATURE-----\n\nsigned\n"
    try forged.write(toFile: "\(f.tmp)/forged", atomically: true, encoding: .utf8)
    let sha = try await Fixture.git(["hash-object", "-t", "commit", "-w", "\(f.tmp)/forged"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    try await Fixture.git(["update-ref", "refs/heads/signed", sha], in: f.repo)
    try await Fixture.git(["config", "log.showSignature", "true"], in: f.repo)
    try await Fixture.git(["config", "gpg.program", trap], in: f.repo)
    _ = try await e.inspect(f.repo, withStatus: false)
    #expect(!FileManager.default.fileExists(atPath: marker), "gpg.program via a forged signature")
}

@Test func aiMatchingUsesIdentitiesNotNames() {
    let r = Rules(identity: Identity(name: "Me", email: "me@x.com"), extraAI: ["Robo Helper"])
    #expect(r.isAI("Claude <noreply@anthropic.com>"))
    #expect(r.isAI("Copilot <175728472+Copilot@users.noreply.github.com>"))
    #expect(r.isAI("copilot-swe-agent[bot] <x@users.noreply.github.com>"))
    #expect(r.isAI("robo helper <r@x.com>"))
    #expect(!r.isAI("Claude Monet <claude@monet.fr>"))
    #expect(!r.isAI("Devin Smith <devin@example.com>"))
    #expect(!r.isAI("Haider Ali <haider@example.com>"))
    #expect(r.strips(trailer: " Me Again <ME@x.com>"))
    #expect(!r.strips(trailer: " Pat <pat@example.com>"))
}

@Test(arguments: [
    ("remote: error: File big.bin is 120 MB; this exceeds GitHub's file size limit of 100.00 MB", PushResult.tooLarge),
    ("! [remote rejected] main -> main (protected branch hook declined)", .protected),
    ("git@github.com: Permission denied (publickey).", .auth),
    ("fatal: could not read Username for 'https://github.com': terminal prompts disabled", .auth),
])
func pushRejectionsAreClassified(output: String, expected: PushResult) {
    #expect(PushResult.classify(output) == expected)
}

@Test func transientPushErrorsRetry() {
    #expect(PushResult.classify("fatal: the remote end hung up unexpectedly") == nil)
}

@Test func logRedactsCredentialsSplitAcrossReads() async throws {
    final class Collected: @unchecked Sendable {   // guarded by lock
        let lock = NSLock(); var text = ""
        func add(_ s: String) { lock.lock(); text += s; lock.unlock() }
    }
    let c = Collected()
    _ = try await Tool.run("sh", ["-c", "printf 'remote: https://user:sec'; sleep 0.3; printf 'ret@github.com/o/r\\n'"], log: c.add)
    #expect(c.text.contains("https://github.com/o/r"))
    #expect(!c.text.contains("sec"))
}

@Test func suggestsAddressesThatLookLikeYouWithoutClaimingThem() {
    let r = Rules(identity: Identity(name: "Andrew M. Gray", email: "owner@example.com"))
    #expect(r.likelyYou("Andrew Gray", "amgray19@Owners-MacBook-Pro.local", user: "someone"))
    #expect(r.likelyYou("amgray19", "96762517+amgray19@users.noreply.github.com", user: "someone"))
    #expect(r.likelyYou("Drew", "drew@laptop.local", user: "drew"))
    #expect(!r.likelyYou("Andrew Smith", "asmith@example.com", user: "someone"))
    #expect(!r.likelyYou("Pat Lee", "pat@example.com", user: "someone"))
    #expect(r.role("Andrew Gray", "amgray19@Owners-MacBook-Pro.local") == .kept)   // a hint only, until you claim it
}

@Test func yourTrailersMatchByExactAddress() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await f.commit("Other Person", "other@example.com",
                       "x\n\nCo-authored-by: Old Me <me-old@example.com>\nCo-authored-by: Look Alike <not-me-old@example.com>")
    let r = Rules(identity: f.me, aliases: ["me-old@example.com", "e", "a@", "x y@z"])
    #expect(r.mine == ["owner@example.com", "me-old@example.com"], "malformed aliases are ignored")
    #expect(r.strips(trailer: " Old Me <ME-OLD@example.com>") && !r.strips(trailer: " Look Alike <not-me-old@example.com>"))
    try await f.engine().rewrite(f.repo)
    let msg = try await Fixture.git(["log", "-1", "--format=%B"], in: f.repo)
    #expect(!msg.contains("<me-old@example.com>") && msg.contains("Look Alike <not-me-old@example.com>"), "Python matches like Swift")
}

@Test func remoteURLHelpers() {
    #expect(webURL("git@github.com:o/r.git")?.absoluteString == "https://github.com/o/r")
    #expect(webURL("https://github.com/o/r.git")?.absoluteString == "https://github.com/o/r")
    #expect(redact("https://user:token@github.com/o/r") == "https://github.com/o/r")
}

@Test func brandColorsPassContrast() {
    #expect(Palette.contrast(0xFFFFFF, Palette.brandFill) >= 4.5, "white label on the filled accent")
    for bg in [0xFFFFFF, 0xECECEC] { #expect(Palette.contrast(Palette.brandTextLight, bg) >= 4.5, "light text on \(bg)") }
    for bg in [0x1E1E1E, 0x2D2D2D] { #expect(Palette.contrast(Palette.brandTextDark, bg) >= 4.5, "dark text on \(bg)") }
}
