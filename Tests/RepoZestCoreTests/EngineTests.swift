import Foundation
import Testing
@testable import RepoZestCore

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

    func engine(_ mode: BackupMode = .archive) -> Engine {
        Engine(backupBase: "\(tmp)/backups", filterRepo: Self.filterRepo, rules: rules, retryDelay: .zero, backupMode: mode) { _ in }
    }

    @discardableResult
    static func git(_ args: [String], in dir: String) async throws -> String {
        let r = try await Tool.run("git", args, in: dir, log: { _ in })
        guard r.code == 0 else { throw Failure(r.out) }
        return r.out
    }

    func commit(_ name: String, _ email: String, _ message: String, in dir: String? = nil) async throws {
        let dir = dir ?? repo
        try Tool.exclusive { try UUID().uuidString.write(toFile: "\(dir)/\(UUID().uuidString)", atomically: true, encoding: .utf8) }
        try await Self.git(["add", "-A"], in: dir)
        try await Self.git(["-c", "user.name=\(name)", "-c", "user.email=\(email)", "-c", "commit.gpgsign=false",
                            "-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", message], in: dir)
    }

    static func make() async throws -> Fixture {
        let f = Fixture(tmp: FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)").path)
        try FileManager.default.createDirectory(atPath: f.tmp, withIntermediateDirectories: true)
        try await git(["init", "-q", "--bare", "-b", "main", f.bare], in: f.tmp)
        try await git(["init", "-q", "-b", "main", f.repo], in: f.tmp)
        try await git(["config", "core.autocrlf", "false"], in: f.repo)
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
    #expect(dest.hasSuffix(".tar"))
    #expect(try await Tool.run("tar", ["-tf", dest]).out.contains("project/.git/HEAD"))
    #expect(e.latestBackup(f.repo) == (dest as NSString).lastPathComponent)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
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
    try Tool.exclusive { try "work".write(toFile: "\(f.repo)/unsaved", atomically: true, encoding: .utf8) }
    _ = try await Fixture.git(["add", "unsaved"], in: f.repo)   // a staged file: tracked work a reset --hard would lose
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
    try await e.checkRemoteNotAhead(other)
    _ = try await e.saveUndo(other)   // the app takes the undo point before every clean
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

@Test func duplicateCheckRunsNoRepoProgramsOnUntrustedRepos() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    let e = f.engine()
    try await e.checkRemoteNotAhead(other)
    _ = try await e.saveUndo(other)   // the app takes the undo point before every clean
    try await e.rewrite(other)
    #expect(try await e.push(other) == .ok)
    try await Fixture.git(["fetch", "-q", "origin"], in: f.repo)
    let trap = "\(f.tmp)/ran", script = "\(f.tmp)/evil.sh"
    try Tool.exclusive { try "#!/bin/sh\ntouch \(trap)\n".write(toFile: script, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    try await Fixture.git(["config", "diff.external", script], in: f.repo)
    try Tool.exclusive { try "* diff=evil\n".write(toFile: "\(f.repo)/.gitattributes", atomically: true, encoding: .utf8) }
    try await Fixture.git(["config", "diff.evil.textconv", script], in: f.repo)
    #expect(await e.staleness(f.repo, online: false) == .alreadyRewritten)
    #expect(!FileManager.default.fileExists(atPath: trap), "no repo-configured diff program ran")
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
    try Tool.exclusive { try "#!/bin/sh\ntouch '\(marker)'\ncat\n".write(toFile: trap, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trap)
    let e = f.engine()

    try await Fixture.git(["config", "core.fsmonitor", trap], in: f.repo)
    _ = try await e.inspect(f.repo)
    #expect(!FileManager.default.fileExists(atPath: marker), "core.fsmonitor")

    try Tool.exclusive { try "* filter=evil\n".write(toFile: "\(f.repo)/.gitattributes", atomically: true, encoding: .utf8) }
    try await Fixture.git(["config", "filter.evil.clean", trap], in: f.repo)
    _ = try await e.inspect(f.repo, withStatus: false)
    #expect(!FileManager.default.fileExists(atPath: marker), "filter driver")

    let tree = try await Fixture.git(["mktree"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
    let forged = "tree \(tree)\nauthor a <a@a> 1700000000 +0000\ncommitter a <a@a> 1700000000 +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n AAAA\n -----END PGP SIGNATURE-----\n\nsigned\n"
    try Tool.exclusive { try forged.write(toFile: "\(f.tmp)/forged", atomically: true, encoding: .utf8) }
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
    // Python does the pause itself: a shell's `sleep` is not on every PATH, and its error message would split the line.
    let script = "import sys, time; w = sys.stdout; w.write('remote: https://user:sec'); w.flush(); time.sleep(0.3); w.write('ret@github.com/o/r\\n')"
    _ = try await Tool.run("python3", ["-c", script], log: c.add)
    #expect(c.text.contains("https://github.com/o/r"))
    #expect(!c.text.contains("sec"))
}

@Test func suggestsAddressesThatLookLikeYouWithoutClaimingThem() {
    let r = Rules(identity: Identity(name: "Jordan M. Avery", email: "javery7@example.com"))
    #expect(r.likelyYou("Jordan Avery", "javery7@Jordans-MacBook-Pro.local", user: "someone"))
    #expect(r.likelyYou("javery7", "1234567+javery7@users.noreply.github.com", user: "someone"))
    #expect(r.likelyYou("Drew", "drew@laptop.local", user: "drew"))
    #expect(!r.likelyYou("Jordan Smith", "asmith@example.com", user: "someone"))
    #expect(!r.likelyYou("Pat Lee", "pat@example.com", user: "someone"))
    #expect(r.role("Jordan Avery", "javery7@Jordans-MacBook-Pro.local") == .kept)   // a hint only, until you claim it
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

@Test func folderBackupSkipsDependenciesAndBothModesAreFound() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try FileManager.default.createDirectory(atPath: "\(f.repo)/web/node_modules/pkg", withIntermediateDirectories: true)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/web/node_modules/pkg/index.js", atomically: true, encoding: .utf8) }
    let folder = try await f.engine(.files).backup(f.repo)
    #expect(FileManager.default.fileExists(atPath: "\(folder)/.git/HEAD"))
    #expect(!FileManager.default.fileExists(atPath: "\(folder)/web/node_modules"))
    try await Task.sleep(for: .seconds(1.1))   // backup names carry the second
    let archive = try await f.engine(.archive).backup(f.repo)
    #expect(!(try await Tool.run("tar", ["-tf", archive]).out.contains("node_modules")))
    #expect(f.engine().latestBackup(f.repo) == (archive as NSString).lastPathComponent)
}

@Test(arguments: [
    (Int32(0), "", WriteAccess.yes),
    (Int32(128), "ERROR: Permission to someone/VoiceCraft.git denied to javery7.", WriteAccess.no),
    (Int32(128), "remote: Permission to o/r.git denied to me.\nfatal: unable to access: The requested URL returned error: 403", WriteAccess.no),
    (Int32(128), "git@github.com: Permission denied (publickey).", WriteAccess.unknown),
    (Int32(128), "fatal: could not read Username for 'https://github.com': terminal prompts disabled", WriteAccess.unknown),
    (Int32(128), "ssh: Could not resolve hostname github.com", WriteAccess.unknown),
])
func writeProbeIsClassified(code: Int32, output: String, expected: WriteAccess) {
    #expect(WriteAccess.classify(code: code, output: output) == expected)
}

@Test func writeProbeChangesNothingAndIgnoresRepoConfig() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let trap = "\(f.tmp)/ran", script = "\(f.tmp)/evil.sh"
    try Tool.exclusive { try "#!/bin/sh\ntouch \(trap)\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    for (k, v) in [("credential.helper", "!\(script)"), ("core.askPass", script), ("remote.origin.receivepack", script),
                   ("remote.origin.uploadpack", script), ("core.hooksPath", f.tmp)] {
        try await Fixture.git(["config", k, v], in: f.repo)
    }
    try FileManager.default.copyItem(atPath: script, toPath: "\(f.tmp)/pre-push")
    #expect(await f.engine().writeAccess(f.repo) == .yes)
    #expect(await f.engine().staleness(f.repo, online: true) == nil)
    #expect(!FileManager.default.fileExists(atPath: trap), "no repo-configured program ran")
    #expect(try await Fixture.git(["branch", "--list"], in: f.bare).contains("main"))
    #expect(!(try await Fixture.git(["branch", "--list"], in: f.bare)).contains("repocleaner-write-check"))
}

@Test func remotesNormalizeAcrossSSHAndHTTPS() {
    let forms = ["git@github.com:Me/Repo.git", "https://github.com/me/repo", "https://token@github.com/me/repo.git/", "ssh://git@github.com/me/repo.git"]
    #expect(Set(forms.map(Engine.normalizeRemote)) == ["github.com/me/repo"])
    #expect(Engine.normalizeRemote("git@github.com:me/other.git") != Engine.normalizeRemote(forms[0]))
}

@Test func olderCopyIsDetectedFromTheRemote() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Sole Owner", "owner@example.com", "newer work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    #expect(await f.engine().staleness(f.repo, online: false) == nil, "local refs alone have not seen the push")
    #expect(await f.engine().staleness(f.repo, online: true) == .behind)
    #expect(await f.engine().staleness(other, online: true) == nil)
}

@Test func profilesResolveByClosestFolder() {
    let home = Profile(label: "Personal", identity: Identity(name: "Me", email: "me@home.com"), folders: ["/Users/me"])
    let work = Profile(label: "Work", identity: Identity(name: "Me", email: "me@work.com"), folders: ["/Users/me/work/"])
    let all = [home, work]
    #expect(Profile.resolve("/Users/me/work/app", in: all, defaultID: home.id)?.label == "Work")
    #expect(Profile.resolve("/Users/me/workshop/app", in: all, defaultID: home.id)?.label == "Personal", "a folder prefix is not a path prefix")
    #expect(Profile.resolve("/opt/x", in: all, defaultID: work.id)?.label == "Work", "default when nothing matches")
    #expect(Profile.resolve("/Users/me/work/app", in: all, defaultID: home.id, override: home.id)?.label == "Personal")
    #expect(Profile.resolve("/Users/me/work/app", in: all, defaultID: home.id, override: UUID())?.label == "Work", "a deleted override falls back")
    // Profiles stay apart: in a work repo, your personal address is someone else's.
    #expect(work.rules(extraAI: []).role("Me", "me@home.com") == .kept)
    #expect(work.rules(extraAI: []).role("Me", "me@work.com") == .you)
}

@Test func remoteURLHelpers() {
    #expect(webURL("git@github.com:o/r.git")?.absoluteString == "https://github.com/o/r")
    #expect(webURL("https://github.com/o/r.git")?.absoluteString == "https://github.com/o/r")
    #expect(redact("https://user:token@github.com/o/r") == "https://github.com/o/r")
    #expect(redact("https://sam:p@ssw0rd@github.com/o/r.git") == "https://github.com/o/r.git", "a password containing @ is hidden whole")
    #expect(redact("HTTPS://user:token@github.com/o/r") == "HTTPS://github.com/o/r")
    #expect(redact("fetch ssh://sam:secret@host.example/o/r failed") == "fetch ssh://sam@host.example/o/r failed")
    #expect(redact("ssh://git@github.com/o/r") == "ssh://git@github.com/o/r", "a user name alone is not a secret")
    // Git contacts the host before "?" or "#": masking must not make these look like github.com, or the reverse.
    for trick in ["https://evil.example?@github.com/o/r", "https://evil.example#@github.com/o/r", "https://github.com?x=@evil.example/o/r"] {
        #expect(redact(trick) == trick)
        #expect(GitHub.slug(trick) == nil)
    }
    #expect(redact("mail sam@example.com about https://github.com/o/r") == "mail sam@example.com about https://github.com/o/r")
}

@Test func brandColorsPassContrast() {
    #expect(Palette.contrast(0xFFFFFF, Palette.brandFill) >= 4.5, "white label on the filled accent")
    for bg in [0xFFFFFF, 0xECECEC] { #expect(Palette.contrast(Palette.brandTextLight, bg) >= 4.5, "light text on \(bg)") }
    for bg in [0x1E1E1E, 0x2D2D2D] { #expect(Palette.contrast(Palette.brandTextDark, bg) >= 4.5, "dark text on \(bg)") }
}

@Test func forcePushRefusesRemoteCommitsThatArrivedAfterTheCheck() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    // A Push Again after a stopped clean: the remote moved, so the push refuses instead of discarding the teammate's commit.
    await #expect(throws: RemoteAhead.self) { _ = try await e.push(f.repo) }
    #expect(try await Fixture.git(["log", "-1", "--format=%s", "main"], in: f.bare).hasPrefix("remote work"))
}

@Test func forcePushAfterACleanStillGoesThroughWhenTheRemoteIsUnchanged() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    #expect(try await e.push(f.repo) == .ok)
    #expect(try await e.push(f.repo) == .ok, "Push Again on an already pushed clean")
}

@Test func cleaningAgainMoreThanADayLaterNeverStopsToAsk() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    // filter-repo leaves this marker; once it is a day old, an unchanged filter-repo asks Y/N and dies on no input.
    let marker = "\(f.repo)/.git/filter-repo/already_ran"
    #expect(FileManager.default.fileExists(atPath: marker))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 86_400)], ofItemAtPath: marker)
    _ = try await e.saveUndo(f.repo)   // the app takes the undo point before every clean
    try await e.rewrite(f.repo)
    #expect(try await e.inspect(f.repo).isClean)
}

@Test func scansSkipTheDownloadsFolderUnlessItIsTheFolderChosen() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("rz-scan-\(UUID().uuidString)").resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: home) }
    for repo in ["Projects/app", "Downloads/someone-elses"] {
        try fm.createDirectory(at: home.appendingPathComponent("\(repo)/.git"), withIntermediateDirectories: true)
    }
    let downloads = home.appendingPathComponent("Downloads")
    func names(_ base: URL) -> [String] { Engine.findRepos(under: base, downloads: downloads.path).map { ($0 as NSString).lastPathComponent } }
    #expect(names(home) == ["app"])
    #expect(names(downloads) == ["someone-elses"])
}

/// A replayed commit needs a committer; a CI machine has no global identity.
func setOwner(_ repo: String) async throws {
    try await Fixture.git(["config", "user.name", "Sam Owner"], in: repo)
    try await Fixture.git(["config", "user.email", "sam@example.com"], in: repo)
}

@Test func combineReplaysLocalWorkOnTopOfTheRemote() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    let e = f.engine()
    try await e.combineWithRemote(f.repo)
    // No Git identity is configured here on a CI machine: the committer comes from the profile.
    #expect(try await Fixture.git(["log", "-1", "--format=%cn <%ce>"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines) == f.rules.identity.line)
    let subjects = try await Fixture.git(["log", "--format=%s", "-2"], in: f.repo)
    #expect(subjects.split(separator: "\n").map(String.init) == ["local work", "remote work"])
    try await e.checkRemoteNotAhead(f.repo)   // origin is now part of this branch
}

@Test func combineWorksWhenThisCopyWasRewrittenAndBothSidesWentOn() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await setOwner(f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    try await e.rewrite(f.repo)   // cleaned here, never pushed: no commit in common with origin any more
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    await #expect(throws: RemoteAhead(gap: .diverged, branches: ["main"])) { try await e.checkRemoteNotAhead(f.repo) }
    try await e.combineWithRemote(f.repo)
    let subjects = try await Fixture.git(["log", "--format=%s", "-2"], in: f.repo)
    #expect(subjects.split(separator: "\n").map(String.init) == ["local work", "remote work"])
    try await e.checkRemoteNotAhead(f.repo)
}

@Test func cleaningUnpushedAndCombinedWorkStillCountsAsThisAppsOwnRewrite() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await setOwner(f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    let e = f.engine()
    try await e.combineWithRemote(f.repo)
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)   // as a clean does
    try await e.rewrite(f.repo)   // the combined commits, the only proof origin's tip was included, are pruned here
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.checkForcePushSafe(f.repo)
}

@Test func combineConflictOnUnrelatedHistoriesNamesTheRebaseNotAMerge() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await setOwner(f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    let e = f.engine()
    try await e.rewrite(f.repo)
    for (dir, name) in [(other, "Teammate"), (f.repo, "Sole Owner")] {
        try name.write(toFile: "\(dir)/same.txt", atomically: false, encoding: .utf8)
        try await f.commit(name, name == "Teammate" ? "mate@example.com" : "owner@example.com", "\(name) edit", in: dir)
    }
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    do { try await e.combineWithRemote(f.repo); Issue.record("combined a conflict") }
    catch {
        let m = Workspace.message(error)
        #expect(m.contains("same.txt") && m.contains("git rebase --rebase-merges --onto origin/main") && !m.contains("Merge that branch"), "\(m)")
    }
}

@Test func aHostileBranchNameNeverGoesIntoASuggestedCommand() {
    #expect(Engine.rebaseHint("promo/x-1.0", shared: "abcdef123456").contains("--onto origin/promo/x-1.0 abcdef12 promo/x-1.0"))
    for name in ["a;rm", "a$(id)", "a`id`", "a|b", "a&b", "a'b", "a(b)"] {
        let hint = Engine.rebaseHint(name, shared: "abcdef123456")
        #expect(!hint.contains(name) && !hint.contains("git rebase"), "\(hint)")
    }
}

@Test func combineThatConflictsPutsTheBranchBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    for (dir, text) in [(other, "theirs"), (f.repo, "mine")] {
        try Tool.exclusive { try text.write(toFile: "\(dir)/same.txt", atomically: true, encoding: .utf8) }
        _ = try await Fixture.git(["add", "same.txt"], in: dir)
        _ = try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit", "-q", "-m", text], in: dir)
    }
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    let before = try await Fixture.git(["rev-parse", "HEAD"], in: f.repo)
    await #expect(throws: Failure.self) { try await f.engine().combineWithRemote(f.repo) }
    #expect(try await Fixture.git(["rev-parse", "HEAD"], in: f.repo) == before)
    #expect(try await Fixture.git(["status", "--porcelain"], in: f.repo).isEmpty, "no rebase left in progress")
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/.git/rebase-merge"))
}

// A revert has the same files as an older commit on the remote: it must be replayed, not taken for that commit.
@Test func combineKeepsALocalRevert() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    _ = try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "revert", "--no-edit", "HEAD"], in: f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    try await f.engine().combineWithRemote(f.repo)
    let subjects = try await Fixture.git(["log", "--format=%s", "-3"], in: f.repo).split(separator: "\n").map(String.init)
    #expect(subjects.count == 3 && subjects[0] == "local work" && subjects[1].hasPrefix("Revert") && subjects[2] == "remote work", "\(subjects)")
}

@Test func undoAfterCombineRefusesToLoseLaterCommits() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    let e = f.engine()
    try await e.combineWithRemote(f.repo)
    #expect(try await e.undoLosses(f.repo).isEmpty)
    try await f.commit("Sole Owner", "owner@example.com", "after combine")
    await #expect(throws: Failure.self) { try await e.undo(f.repo) }
    // Without the record, a moved branch is still reported rather than reset.
    let point = try #require(await e.undoPoint(f.repo))
    try FileManager.default.removeItem(atPath: point.path + ".tips")
    #expect(try await e.undoLosses(f.repo).map(\.ref) == ["refs/heads/main"])
}

// A downloaded folder can carry a .git/config that makes plain `git log` run a command through a lazy fetch.
@Test func readingAHostilePartialCloneRunsNothing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let ran = "\(f.tmp)/ran"
    for (key, value) in [("core.repositoryformatversion", "1"), ("extensions.partialClone", "evil"), ("remote.evil.promisor", "true"),
                         ("remote.evil.url", f.bare), ("remote.evil.uploadpack", "touch '\(ran)'; git-upload-pack")] {
        try await Fixture.git(["config", key, value], in: f.repo)
    }
    try String(repeating: "1", count: 40).write(toFile: "\(f.repo)/.git/refs/heads/missing", atomically: false, encoding: .utf8)
    _ = try? await f.engine().inspect(f.repo)
    #expect(!FileManager.default.fileExists(atPath: ran))
}

@Test func combineRunsNoHooks() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await setOwner(f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Sam Owner", "sam@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sam Owner", "sam@example.com", "local work")
    let marker = "\(f.tmp)/hook-ran"
    let hook = "\(f.repo)/.git/hooks/pre-rebase"
    try Tool.exclusive { try "#!/bin/sh\necho ran > \"\(marker)\"\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
    try await f.engine().combineWithRemote(f.repo)
    #expect(!FileManager.default.fileExists(atPath: marker), "the repository's hook never ran")
}

@Test func filterRepoGitCallsGetFsmonitorOffAfterExistingConfig() {
    let e = Engine.fsmonitorOff(["GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_0": "a.b", "RC_RULES": "x"])
    #expect(e["GIT_CONFIG_COUNT"] == "3" && e["GIT_CONFIG_KEY_2"] == "core.fsmonitor" && e["GIT_CONFIG_VALUE_2"] == "false")
    #expect(e["GIT_CONFIG_KEY_0"] == "a.b" && e["RC_RULES"] == "x")
}

@Test func combineSetsUncommittedWorkAsideAndPutsItBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["push", "-q", "origin", "main"], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    let tracked = try #require(try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").first.map(String.init))
    try Tool.exclusive { try "edited, not committed".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "new".write(toFile: "\(f.repo)/untracked.txt", atomically: true, encoding: .utf8) }
    #expect(try await f.engine().combineWithRemote(f.repo) == ["main"])
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "edited, not committed")
    #expect(try String(contentsOfFile: "\(f.repo)/untracked.txt", encoding: .utf8) == "new")
    #expect(try await Fixture.git(["log", "--format=%s", "-2"], in: f.repo).split(separator: "\n").map(String.init) == ["local work", "remote work"])
    #expect(try await Tool.run("git", ["rev-parse", "--verify", "--quiet", "refs/repocleaner/aside"], in: f.repo).code != 0, "nothing left set aside")
}

/// Windows' own tar.exe crashed on a Cyrillic name, so no repository holding one could be backed up.
@Test func archiveBackupHoldsNamesOutsideTheANSICodePageAndWithBrackets() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    for name in ["ключ.txt", "a[1].txt"] { try Tool.exclusive { try "x".write(toFile: "\(f.repo)/\(name)", atomically: true, encoding: .utf8) } }
    let archive = try await f.engine(.archive).backup(f.repo)
    #expect(try await Tool.run("tar", ["-tf", archive]).code == 0)
}
