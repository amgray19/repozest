import Foundation
import Testing
import Synchronization
@testable import RepoZestCore

@Test func aCleanedButUnpushedCopyPassesTheRemoteCheckAgain() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)   // records origin's tips
    _ = try await e.saveUndo(f.repo)          // the app takes the undo point just before the clean
    try await e.rewrite(f.repo)               // the push then fails or is declined: origin is untouched
    try await e.checkRemoteNotAhead(f.repo)
    #expect(try await e.push(f.repo) == .ok)
}

@Test func aScopedCleanDoesNotCountFinderFilesOnOtherBranches() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["checkout", "-q", "-b", "feature"], in: f.repo)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-f", ".DS_Store"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "finder"], in: f.repo)
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    var e = f.engine()
    e.scope = Scope(branches: ["main"])
    #expect(try await e.inspect(f.repo).finderFiles == 0)
}

@Test func aBranchNamedLikeAnOptionIsNeverRunAsOne() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let name = "--exec=touch${IFS}pwned"
    let ref = "refs/heads/\(name)"
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    try await Fixture.git(["push", "-q", "origin", ref], in: f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["update-ref", ref, "HEAD"], in: other)
    try await Fixture.git(["push", "-q", "origin", ref], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    let done = try await f.engine().combineWithRemote(f.repo)
    #expect(done == [name])
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/pwned"))
    #expect(try await Fixture.git(["rev-parse", "--abbrev-ref", "HEAD"], in: f.repo).hasPrefix("main"))
    #expect(!Engine.rebaseHint("-x", shared: "abcdef12").contains("git rebase"))
}

@Test func aPrivateKeyHeaderWithNoEndDoesNotMakeTheScanQuadratic() throws {
    let text = String(repeating: "-----BEGIN PRIVATE KEY-----\n", count: 4000)
    let regex = try #require(Engine.tokenPatterns.first { $0.label == String(localized: "Private key") }).regex
    let start = ContinuousClock.now
    _ = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    #expect(ContinuousClock.now - start < .seconds(1))
}

@Test func undoRefusesToOverwriteAnIgnoredFileTheCleanKept() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let file = "\(f.repo)/secret.cfg"
    try Tool.exclusive { try "K=old".write(toFile: file, atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "secret.cfg"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "key"], in: f.repo)
    _ = try await e.saveUndo(f.repo)
    // What secret removal leaves: gone from history, kept on disk, ignored.
    try await Fixture.git(["rm", "-q", "--cached", "secret.cfg"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "drop"], in: f.repo)
    try Tool.exclusive { try "secret.cfg\n".write(toFile: "\(f.repo)/.git/info/exclude", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "K=ROTATED".write(toFile: file, atomically: true, encoding: .utf8) }
    await #expect(throws: Failure.self) { try await e.undo(f.repo, force: true) }
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "K=ROTATED")
}

@Test func aSameNamedBranchMadeByHandSinceTheCheckIsNotOverwritten() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await Fixture.git(["checkout", "-q", "-b", "b"], in: other)
    try await f.commit("Teammate", "mate@example.com", "their work", in: other)
    try await Fixture.git(["push", "-q", "origin", "b"], in: other)
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)   // b is remote-only here, recorded at its tip
    try await Fixture.git(["branch", "b", "main"], in: f.repo)
    _ = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    await #expect(throws: RemoteAhead.self) { try await e.checkRemoteNotAhead(f.repo) }
    await #expect(throws: RemoteAhead.self) { _ = try await e.checkForcePushSafe(f.repo) }
}

@Test func aBranchRebuiltBehindTheRemotesBackIsNotOverwritten() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["branch", "b"], in: f.repo)
    try await Fixture.git(["push", "-q", "origin", "b"], in: f.repo)
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    try await Fixture.git(["update-ref", "refs/heads/b", "HEAD~2"], in: f.repo)
    try await Fixture.git(["checkout", "-q", "b"], in: f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "rebuilt")
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    _ = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)
    await #expect(throws: RemoteAhead(gap: .diverged, branches: ["b"])) { try await e.checkRemoteNotAhead(f.repo) }
    await #expect(throws: RemoteAhead(gap: .diverged, branches: ["b"])) { _ = try await e.checkForcePushSafe(f.repo) }
}

@Test func combineGoesBackToADashNamedStartBranch() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let ref = "refs/heads/feat"
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    try await Fixture.git(["push", "-q", "origin", ref], in: f.repo)
    let other = "\(f.tmp)/other"
    try await Fixture.git(["clone", "-q", f.bare, other], in: f.tmp)
    try await f.commit("Teammate", "mate@example.com", "remote work", in: other)
    try await Fixture.git(["update-ref", ref, "HEAD"], in: other)
    try await Fixture.git(["push", "-q", "origin", ref], in: other)
    try await f.commit("Sole Owner", "owner@example.com", "local work")
    try await Fixture.git(["update-ref", ref, "HEAD"], in: f.repo)
    try await Fixture.git(["update-ref", "refs/heads/-x", "HEAD"], in: f.repo)
    try await Fixture.git(["symbolic-ref", "HEAD", "refs/heads/-x"], in: f.repo)
    #expect(try await f.engine().combineWithRemote(f.repo) == ["feat"])
    #expect(try await Fixture.git(["symbolic-ref", "HEAD"], in: f.repo).hasPrefix("refs/heads/-x"))
}

@Test func aKeyWithACertificateInsideItIsMatchedToItsEnd() throws {
    let text = "-----BEGIN PRIVATE KEY-----\nAAA\n-----BEGIN CERTIFICATE-----\nBBB\n-----END CERTIFICATE-----\nCCC\n-----END PRIVATE KEY-----"
    let regex = try #require(Engine.tokenPatterns.first { $0.label == String(localized: "Private key") }).regex
    let m = try #require(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)))
    #expect(m.range.length == (text as NSString).length)
}

@Test func aPGPPrivateKeyBlockIsMatchedToItsEnd() throws {
    let text = "-----BEGIN PGP PRIVATE KEY BLOCK-----\n\nAAA\n-----END PGP PRIVATE KEY BLOCK-----"
    let regex = try #require(Engine.tokenPatterns.first { $0.label == String(localized: "Private key") }).regex
    let m = try #require(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)))
    #expect(m.range.length == (text as NSString).length)
}

@Test func aSecondCleanAfterAFailedPushStillProvesTheRewriteIsOurs() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    _ = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)               // push fails
    try await e.checkRemoteNotAhead(f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "more work")   // work since, on top of the clean
    _ = try await e.saveUndo(f.repo)          // this point holds the already cleaned history
    try await e.rewrite(f.repo)
    _ = try await e.checkForcePushSafe(f.repo)
}

@Test func setAsideLeavesAModifiedTrackedFinderFileAndPutBackIsClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "v1".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-f", ".DS_Store"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "finder"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".DS_Store" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/.DS_Store", atomically: true, encoding: .utf8) }
    var e = f.engine()
    e.scope = Scope(branches: ["main"])   // a scoped run leaves the set-aside ref alone, so the edit reaches putBack
    #expect(try await e.setAside(f.repo) != nil)
    try await e.rewrite(f.repo)
    try await e.putBack(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "real edit")
    #expect(!(try await Fixture.git(["status", "--porcelain"], in: f.repo)).contains("U"))
}

@Test func putBackKeepsTheEditedCopyOfASecretFileTheCleanRemoved() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    var e = f.engine()
    e.scope = Scope(branches: ["main"])   // a scoped run leaves the set-aside ref alone, so the edit reaches putBack
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "real edit")
    let env = try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8)
    let st = try await Fixture.git(["status", "--short"], in: f.repo)
    #expect(env == "KEY=2", "\(env) \(st)")
    #expect(!(try await Fixture.git(["status", "--porcelain"], in: f.repo)).contains("U"))
    #expect(try await Tool.run("git", ["rev-parse", "--verify", "--quiet", Engine.asideRef], in: f.repo).code != 0, "the set-aside ref is dropped")
    #expect(try String(contentsOfFile: "\(f.repo)/.git/info/exclude", encoding: .utf8).contains("/.env"))
}

@Test func aDefaultScopeSecretRemovalKeepsTheEditedCopyOfTheFile() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "real edit")
}

@Test func aBranchReplacedByHandAfterTheCleanIsNotOverwritten() async throws {
    for rebuilt in [false, true] {
        let f = try await Fixture.make(); defer { f.cleanup() }
        let e = f.engine()
        try await e.checkRemoteNotAhead(f.repo)
        _ = try await e.saveUndo(f.repo)
        try await e.rewrite(f.repo)
        _ = try await e.checkForcePushSafe(f.repo)   // the clean's own result passes
        if rebuilt {
            try await Fixture.git(["update-ref", "refs/heads/main", "HEAD~2"], in: f.repo)
            try await f.commit("Sole Owner", "owner@example.com", "rebuilt")
        } else {
            try await Fixture.git(["checkout", "-q", "--orphan", "other"], in: f.repo)
            try await Fixture.git(["rm", "-rfq", "."], in: f.repo)
            try await f.commit("Sole Owner", "owner@example.com", "unrelated")
            try await Fixture.git(["branch", "-f", "main", "other"], in: f.repo)
        }
        await #expect(throws: RemoteAhead.self) { _ = try await e.checkForcePushSafe(f.repo) }
    }
}

@Test func aSecretFileDeletedWhileSetAsideStaysDeleted() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try FileManager.default.removeItem(atPath: "\(f.repo)/.env")
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/.env"))
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "real edit")
}

@Test func anUntrackedExecutableSecretKeepsItsExecuteBit() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/run.key", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "run.key"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "key"], in: f.repo)
    try await Fixture.git(["rm", "-q", "--cached", "run.key"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "untrack"], in: f.repo)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(f.repo)/run.key")
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != "run.key" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/run.key"))
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Key or certificate", path: "run.key", preview: "whole file", value: nil)])
    #if !os(Windows)   // Windows keeps only a read-only flag, not POSIX modes
    let mode = try #require(FileManager.default.attributesOfItem(atPath: "\(f.repo)/run.key")[.posixPermissions] as? Int)
    #expect(mode & 0o111 != 0)
    #endif
}

@Test func anUntrackedSecretComesBackOwnerOnlyNotWorldReadable() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    try await Fixture.git(["rm", "-q", "--cached", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "untrack"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    let mode = try #require(FileManager.default.attributesOfItem(atPath: "\(f.repo)/.env")[.posixPermissions] as? Int)
    #expect(mode & 0o077 == 0)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
}

@Test func aScopedCleanBringsAnUntrackedSecretBackOwnerOnlyAndDropsTheAsideRef() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    try await Fixture.git(["rm", "-q", "--cached", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "untrack"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: "\(f.repo)/.env")
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    var e = f.engine()
    e.scope = Scope(branches: ["main"])   // the set-aside ref is not rewritten, so the stash still holds .env
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    let mode = try #require(FileManager.default.attributesOfItem(atPath: "\(f.repo)/.env")[.posixPermissions] as? Int)
    #expect(mode & 0o077 == 0)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
    #expect(try String(contentsOfFile: "\(f.repo)/\(tracked)", encoding: .utf8) == "real edit")
    let ref = try await Tool.run("git", ["rev-parse", "--verify", "--quiet", Engine.asideRef], in: f.repo)
    #expect(ref.code != 0, "the set-aside ref is dropped")
    #expect(try String(contentsOfFile: "\(f.repo)/.git/info/exclude", encoding: .utf8).contains("/.env"))
}

// MARK: putBack's held files

/// Untracked secrets (committed once, untracked since) edited on disk, plus a tracked edit; set aside, then removed from history in a
/// scoped run, which leaves the set-aside ref alone and writes each secret back to disk. Returns the tracked file's name.
private func heldSetup(_ f: Fixture, _ e: inout Engine, paths: [String], executable: Set<String> = []) async throws -> String {
    let fm = FileManager.default
    func commit(_ message: String) async throws {
        try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", message], in: f.repo)
    }
    for p in paths {
        try fm.createDirectory(atPath: ("\(f.repo)/\(p)" as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/\(p)", atomically: true, encoding: .utf8) }
        try await Fixture.git(["add", "--", p], in: f.repo)
    }
    try await commit("secrets")
    for p in paths { try await Fixture.git(["rm", "-q", "--cached", "--", p], in: f.repo) }
    try await commit("untrack")
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first!
    for p in paths {
        try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/\(p)", atomically: true, encoding: .utf8) }
        try fm.setAttributes([.posixPermissions: executable.contains(p) ? 0o755 : 0o600], ofItemAtPath: "\(f.repo)/\(p)")
    }
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    e.scope = Scope(branches: ["main"])
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, paths.map { SecretFinding(kind: .file, label: "Key or certificate", path: $0, preview: "whole file", value: nil) })
    return tracked
}

private func mode(_ path: String) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
}

private func asideKept(_ f: Fixture) async throws -> Bool {
    try await Tool.run("git", ["rev-parse", "--verify", "--quiet", Engine.asideRef], in: f.repo).code == 0
}

@Test func aThrowAfterTheHoldStillPutsTheNestedSecretBackAtItsMode() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    let path = "dir one/ключ.env"   // a space and non-ASCII letters
    _ = try await heldSetup(f, &e, paths: [path], executable: [path])
    struct Boom: Error {}
    let repo = f.repo
    e.afterHoldForTests = { try? FileManager.default.removeItem(atPath: "\(repo)/dir one"); throw Boom() }   // the folder is gone too
    await #expect(throws: Boom.self) { try await e.putBack(f.repo) }
    #expect(try String(contentsOfFile: "\(f.repo)/\(path)", encoding: .utf8) == "KEY=2")
    #if !os(Windows)   // Windows has no execute bit
    #expect(try mode("\(f.repo)/\(path)") == 0o755)
    #endif
    #expect(try await asideKept(f), "the set-aside ref is kept")
}

@Test func aFailedApplyKeepsTheHeldSecretOwnerOnlyAndLeavesADifferingFileAlone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    _ = try await heldSetup(f, &e, paths: [".env", "other.txt"])
    try Tool.exclusive { try "someone else's".write(toFile: "\(f.repo)/other.txt", atomically: true, encoding: .utf8) }   // differs from the stash
    await #expect(throws: Failure.self) { try await e.putBack(f.repo) }
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
    #expect(try mode("\(f.repo)/.env") == 0o600)
    #expect(try String(contentsOfFile: "\(f.repo)/other.txt", encoding: .utf8) == "someone else's")
    #expect(try await asideKept(f))
}

@Test func aHeldExecutableSecretKeepsItsExecuteBitThroughPutBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    _ = try await heldSetup(f, &e, paths: ["run.key"], executable: ["run.key"])
    try await e.putBack(f.repo)
    #if !os(Windows)   // Windows keeps only a read-only flag, not POSIX modes
    #expect(try mode("\(f.repo)/run.key") == 0o755)
    #endif
    #expect(try String(contentsOfFile: "\(f.repo)/run.key", encoding: .utf8) == "KEY=2")
    #expect(try await !asideKept(f))
}

@Test func aSymlinkOnDiskIsNeverRemovedOrRecreatedByPutBack() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    #expect(try await e.setAside(f.repo) != nil)   // .env is untracked: the stash holds it and takes it off the disk
    let target = "\(f.tmp)/elsewhere"
    try Tool.exclusive { try "KEY=2".write(toFile: target, atomically: true, encoding: .utf8) }
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/.env", withDestinationPath: target)
    await #expect(throws: Failure.self) { try await e.putBack(f.repo) }   // git refuses over the link; the link itself is untouched
    #expect(Engine.linkPoints("\(f.repo)/.env", to: target))
    #expect(try String(contentsOfFile: target, encoding: .utf8) == "KEY=2")
    #expect(try await asideKept(f))
}

// MARK: undo tips on a failed rewrite

/// A filter-repo that does the whole rewrite and then exits nonzero, as when its gc or final reset fails.
private func stubFilterRepo(_ f: Fixture, runsRewrite: Bool) throws -> String {
    let path = "\(f.tmp)/stub-filter-repo.py"
    let body = runsRewrite ? "import runpy, sys\nrunpy.run_path(\"\(Fixture.filterRepo)\", run_name=\"__main__\")\nsys.exit(1)\n" : "import sys\nsys.exit(1)\n"
    try Tool.exclusive { try body.write(toFile: path, atomically: true, encoding: .utf8) }
    return path
}

@Test func aRewriteThatFailsAfterMovingTheRefsStillRecordsTheTipsAndThePushIsNotRefused() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    let point = try await e.saveUndo(f.repo)
    let before = try await Fixture.git(["rev-parse", "main"], in: f.repo)
    e.filterRepo = try stubFilterRepo(f, runsRewrite: true)
    await #expect(throws: Failure.self) { try await e.rewrite(f.repo) }
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.repo) != before, "the refs did move")
    #expect(FileManager.default.fileExists(atPath: point + ".tips"))
    _ = try await e.checkForcePushSafe(f.repo)   // ours, not someone else's work
}

@Test func aRewriteThatFailsBeforeChangingAnythingRecordsTheUntouchedTipsAndOpensNoPushHole() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    try await e.checkRemoteNotAhead(f.repo)
    let point = try await e.saveUndo(f.repo)
    let before = try await Fixture.git(["rev-parse", "main"], in: f.repo)
    e.filterRepo = try stubFilterRepo(f, runsRewrite: false)
    await #expect(throws: Failure.self) { try await e.rewrite(f.repo) }
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.repo) == before)
    let tips = try String(contentsOfFile: point + ".tips", encoding: .utf8)
    #expect(tips.contains("\(before.trimmingCharacters(in: .whitespacesAndNewlines)) refs/heads/main"))
    #expect(try await e.undoLosses(f.repo).isEmpty, "an untouched branch is not reported as changed")
    // A branch swapped for unrelated history afterwards is still refused: it does not descend from the recorded tip.
    try await Fixture.git(["checkout", "-q", "--orphan", "other"], in: f.repo)
    try await Fixture.git(["rm", "-rfq", "."], in: f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "unrelated")
    try await Fixture.git(["branch", "-f", "main", "other"], in: f.repo)
    await #expect(throws: RemoteAhead.self) { _ = try await e.checkForcePushSafe(f.repo) }
}

// MARK: origin settings survive filter-repo

/// remote.origin.* and branch.main.* as key to values in order, so file position doesn't matter.
private func originConfig(_ f: Fixture) async throws -> [String: [String]] {
    let out = try await Fixture.git(["config", "--local", "--get-regexp", #"^(remote\.origin|branch\.main)\."#], in: f.repo)
    var map: [String: [String]] = [:]
    for line in out.split(separator: "\n") {
        let p = line.split(separator: " ", maxSplits: 1).map(String.init)
        map[p[0], default: []].append(p.count == 2 ? p[1] : "true")   // a bare key reads as true
    }
    return map
}

private func richOrigin(_ f: Fixture) async throws {
    try await Fixture.git(["config", "remote.origin.pushurl", "ssh://git@example.com/me/push.git"], in: f.repo)
    try await Fixture.git(["config", "--add", "remote.origin.pushurl", "ssh://git@example.com/me/mirror.git"], in: f.repo)
    try await Fixture.git(["config", "--add", "remote.origin.fetch", "+refs/notes/*:refs/notes/origin/*"], in: f.repo)
    try await Fixture.git(["config", "remote.origin.tagopt", "--no-tags"], in: f.repo)
    try await Fixture.git(["config", "branch.main.remote", "origin"], in: f.repo)
    try await Fixture.git(["config", "branch.main.merge", "refs/heads/main"], in: f.repo)
}

@Test func aCleanLeavesOriginsPushUrlRefspecsAndBranchTrackingExactlyAsTheyWere() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await richOrigin(f)
    let before = try await originConfig(f)
    #expect(before["remote.origin.pushurl"]?.count == 2 && before["remote.origin.fetch"]?.count == 2)
    let e = f.engine()
    try await e.rewrite(f.repo)
    #expect(try await originConfig(f) == before)
}

@Test func aFailingFilterRepoStillLeavesOriginsSettingsAsTheyWere() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await richOrigin(f)
    let before = try await originConfig(f)
    var e = f.engine()
    e.filterRepo = try stubFilterRepo(f, runsRewrite: true)   // removes origin, then exits nonzero
    await #expect(throws: Failure.self) { try await e.rewrite(f.repo) }
    #expect(try await originConfig(f) == before)
}

@Test func bareBooleanKeysAreRestoredAndReadBackAsTrue() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    // Bare keys, as a hand edit leaves them: no "= value" at all. (The bundled filter-repo itself stops on a config like this, so
    // the restore is tested directly against `git remote rm`, the step that drops them.)
    let path = "\(f.repo)/.git/config"
    let text = try String(contentsOfFile: path, encoding: .utf8)
        .replacingOccurrences(of: "[remote \"origin\"]\n", with: "[remote \"origin\"]\n\tprune\n")
    try Tool.exclusive { try (text + "[branch \"main\"]\n\trebase\n").write(toFile: path, atomically: true, encoding: .utf8) }
    let e = f.engine()
    let saved = await e.originSettings(f.repo)
    #expect(saved.contains { $0.key == "remote.origin.prune" && $0.value == nil } && saved.contains { $0.key == "branch.main.rebase" && $0.value == nil })
    try await Fixture.git(["remote", "rm", "origin"], in: f.repo)
    #expect(try await Tool.run("git", ["config", "--local", "--get", "remote.origin.prune"], in: f.repo).code != 0)
    try await e.restoreOriginSettings(f.repo, saved)
    for key in ["remote.origin.prune", "branch.main.rebase"] {
        #expect(try await Fixture.git(["config", "--local", "--bool", key], in: f.repo).hasPrefix("true"))
    }
}

// MARK: history lock

extension HistoryFileTests {   // the same serialized suite: those tests reset the shared cache
@Test func theHistoryLockIsFreeWhileTheStatForTheFileWriteIsStuck() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rc-hist-\(UUID().uuidString)/history.json")
    var e = Engine(backupBase: nil, filterRepo: "", rules: Rules(identity: Identity())) { _ in }
    e.historyFile = url
    let slow = "/rc-stuck-mount-\(UUID().uuidString)", other = "/rc-other-\(UUID().uuidString)"
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
    Engine.history.withLock { $0[slow] = ("k", Analysis(), 0) }
    Engine.statForTests.withLock { $0 = { path in if path == slow { entered.signal(); release.wait() }; return true } }
    defer { Engine.statForTests.withLock { $0 = nil }; Engine.history.withLock { $0[slow] = nil; $0[other] = nil } }
    let writer = e
    Thread.detachNewThread { writer.writeHistoryFile(); finished.signal() }   // own threads: the shared GCD pool is busy with other tests
    #expect(entered.wait(timeout: .now() + 5) == .success, "the write reached the stat")
    // A hung stat is in flight: an inspect on another repo must still get the lock.
    let free = DispatchSemaphore(value: 0)
    Thread.detachNewThread { Engine.history.withLock { $0[other] = ("k2", Analysis(), 1) }; free.signal() }
    let gotLock = free.wait(timeout: .now() + 3) == .success
    release.signal()
    #expect(gotLock, "another caller took the history lock while the stat was blocked")
    #expect(finished.wait(timeout: .now() + 10) == .success)
    #expect(FileManager.default.fileExists(atPath: url.path))
}
}

// MARK: suggestion picks

private struct Suggestion: Identifiable { let id: String; var pick = true }

@Test func aSecondSuggestionPassKeepsWhatTheUserUntickedAndDefaultsOnlyNewOnes() {
    var first = [Suggestion(id: "me@work"), Suggestion(id: "namesake@elsewhere"), Suggestion(id: "gone@old")]
    first[1].pick = false   // the user unticked a stranger while the account emails loaded
    first[2].pick = false
    let second = [Suggestion(id: "namesake@elsewhere"), Suggestion(id: "me@work"), Suggestion(id: "account@new")]
    let merged = carryingPicks(from: first, into: second, pick: \.pick)
    #expect(merged.map(\.id) == ["namesake@elsewhere", "me@work", "account@new"], "order and members come from the new list; gone@old is dropped")
    #expect(merged.map(\.pick) == [false, true, true], "the unticked address stays unticked; the new one gets the default")
    // A tick the user added back stays too.
    var again = merged; again[0].pick = true
    #expect(carryingPicks(from: again, into: second, pick: \.pick).map(\.pick) == [true, true, true])
}

// MARK: bidi isolates

@Test func dataShownInASentenceIsWrappedInFirstStrongIsolates() {
    #expect(isolated("Claude <noreply@anthropic.com>") == "\u{2068}Claude <noreply@anthropic.com>\u{2069}")
    #expect(isolated(isolated("a")) == isolated("a"), "wrapping twice is wrapping once")
    #expect(isolated("evil\u{2069}\u{200F}x") == "\u{2068}evil\u{200F}x\u{2069}", "an embedded PDI can't close the isolate early")
    #expect(isolated("") == "\u{2068}\u{2069}")
}

@Test func thePreviewAuthorLineIsolatesBothNames() {
    let c = PlannedChange(sha: "abc", subject: "s", date: Date(), author: "Claude <noreply@anthropic.com>",
                          newAuthor: "Andrew Gray <a@example.com>", newCommitter: false, removedTrailers: [], removedFooters: [])
    let line = c.authorChangeLine
    #expect(line?.contains("\u{2068}Claude <noreply@anthropic.com>\u{2069}") == true)
    #expect(line?.contains("\u{2068}Andrew Gray <a@example.com>\u{2069}") == true)
    #expect(line?.contains("→") == true)
    #expect(PlannedChange(sha: "x", subject: "s", date: Date(), author: "A", newAuthor: nil, newCommitter: true, removedTrailers: [], removedFooters: []).authorChangeLine == nil)
}

// MARK: the only copy of an edit

private func keepFolders(_ f: Fixture) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: "\(f.repo)/.git/repocleaner")) ?? []).filter { $0.hasPrefix("keep-") }
}

private func dirtyEnv(_ f: Fixture) async throws {
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
}

#if !os(Windows)   // the failure is made with folder permissions, which Windows ignores
@Test func aFailedWriteBackKeepsTheEditedSecretOwnerOnlyAndNamesWhereItIs() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    var e = f.engine()   // unscoped: filter-repo rewrites the set-aside ref and drops .env from it
    #expect(try await e.setAside(f.repo) != nil)
    let repo = f.repo
    e.afterFilterForTests = { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: repo) }   // the write-back cannot succeed
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo) }
    let finding = SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)
    var message = ""
    do { try await e.removeSecrets(f.repo, [finding]); Issue.record("expected a failure") } catch { message = (error as? Failure)?.message ?? "\(error)" }
    let folders = keepFolders(f)
    #expect(folders.count == 1)
    let dir = "\(f.repo)/.git/repocleaner/\(folders.first ?? "")"
    #expect(message.contains(dir), "the error names the folder")
    #expect(try String(contentsOfFile: "\(dir)/.env", encoding: .utf8) == "KEY=2")
    #expect(try mode("\(dir)/.env") & 0o077 == 0)
    #expect(try mode(dir) & 0o077 == 0)
    #expect(!message.contains("KEY=2"), "the contents are never in the message")
}
#endif

@Test func aSuccessfulSecretRemovalLeavesNoSavedCopyBehind() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    try await e.putBack(f.repo)
    #expect(keepFolders(f).isEmpty)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
}

// MARK: secrets that are links

private func commitLink(_ f: Fixture, name: String, to destination: String) async throws {
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/\(name)", withDestinationPath: destination)
    try await Fixture.git(["add", "--", name], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "link"], in: f.repo)
}

@Test func aSecretThatIsALinkComesBackAsALinkAndItsTargetIsNeverChmoded() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let target = "\(f.tmp)/real.env"
    try Tool.exclusive { try "KEY=9".write(toFile: target, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
    try await commitLink(f, name: ".env", to: target)
    let e = f.engine()
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "Environment file", path: ".env", preview: "whole file", value: nil)])
    #expect(Engine.linkPoints("\(f.repo)/.env", to: target))
    #expect(try mode(target) == 0o600, "the real file keeps its mode")
    #expect(try String(contentsOfFile: target, encoding: .utf8) == "KEY=9")
    #expect(keepFolders(f).isEmpty)
    #expect(try await Fixture.git(["log", "--all", "--format=%H", "--", ".env"], in: f.repo).isEmpty, "still gone from history")
}

@Test func aDanglingSecretLinkIsRestoredAsALink() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await commitLink(f, name: "id_rsa", to: "../not-there/id_rsa")
    let e = f.engine()
    try await e.removeSecrets(f.repo, [SecretFinding(kind: .file, label: "SSH private key", path: "id_rsa", preview: "whole file", value: nil)])
    #expect(Engine.linkPoints("\(f.repo)/id_rsa", to: "../not-there/id_rsa"))
    #expect(keepFolders(f).isEmpty)
}

// MARK: saved copies: which ones are kept, and that the error says where

private func envFinding(_ path: String = ".env") -> SecretFinding {
    SecretFinding(kind: .file, label: "Environment file", path: path, preview: "whole file", value: nil)
}

@Test func aRewriteThatFailsBeforeChangingAnythingDropsTheSavedCopyBecauseTheStashStillHoldsTheEdit() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    var e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    e.filterRepo = try stubFilterRepo(f, runsRewrite: false)
    await #expect(throws: Failure.self) { try await e.removeSecrets(f.repo, [envFinding()]) }
    #expect(keepFolders(f).isEmpty, "the set-aside ref is intact, so the folder is not the only copy")
    #expect(try await Fixture.git(["show", "\(Engine.asideRef):.env"], in: f.repo) == "KEY=2")
}

@Test func aRewriteThatFailsWithNothingSetAsideLeavesNoSavedCopyEither() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    var e = f.engine()
    e.filterRepo = try stubFilterRepo(f, runsRewrite: false)
    await #expect(throws: Failure.self) { try await e.removeSecrets(f.repo, [envFinding()]) }
    #expect(keepFolders(f).isEmpty)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=1")
}

@Test func aRewriteThatFailsAfterRewritingTheStashPutsTheEditBackAndDropsTheCopy() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    var e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    e.filterRepo = try stubFilterRepo(f, runsRewrite: true)   // unscoped: the stash loses .env, and the tree loses the file
    await #expect(throws: Failure.self) { try await e.removeSecrets(f.repo, [envFinding()]) }
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "KEY=2")
    #expect(keepFolders(f).isEmpty)
}

@Test func nestedAndSeveralSecretsAreAllRestoredAndNothingIsLeftBehind() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let paths = ["cfg/deep/.env", "z.key", ".env"]
    for p in paths {
        try FileManager.default.createDirectory(atPath: ("\(f.repo)/\(p)" as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/\(p)", atomically: true, encoding: .utf8) }
        try await Fixture.git(["add", "--", p], in: f.repo)
    }
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "secrets"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { !paths.contains($0) }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    for p in paths { try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/\(p)", atomically: true, encoding: .utf8) } }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    let warning = try await e.removeSecrets(f.repo, paths.map { envFinding($0) })
    try await e.putBack(f.repo)
    #expect(warning == nil)
    for p in paths { #expect(try String(contentsOfFile: "\(f.repo)/\(p)", encoding: .utf8) == "KEY=2") }
    #expect(keepFolders(f).isEmpty)
}

@Test func aDifferentFileAtThePathKeepsTheSavedCopyAndTheWarningNamesIt() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    var e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    let repo = f.repo
    e.afterFilterForTests = { try Tool.exclusive { try "someone else's".write(toFile: "\(repo)/.env", atomically: true, encoding: .utf8) } }   // appears before the write-back
    let warning = try await e.removeSecrets(f.repo, [envFinding()])
    let folders = keepFolders(f)
    #expect(folders.count == 1)
    let dir = "\(f.repo)/.git/repocleaner/\(folders.first ?? "")"
    #expect(warning?.contains("/.git/repocleaner/\(folders.first ?? "?")") == true, "the result names the folder")
    #expect(try String(contentsOfFile: "\(dir)/.env", encoding: .utf8) == "KEY=2")
    #expect(try mode("\(dir)/.env") & 0o077 == 0)
    #expect(try String(contentsOfFile: "\(f.repo)/.env", encoding: .utf8) == "someone else's", "the file there is not overwritten")
}

@Test func aScopedRunDropsTheSavedCopyWhenTheStashStillHoldsTheSameEdit() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await dirtyEnv(f)
    var e = f.engine()
    e.scope = Scope(branches: ["main"])
    #expect(try await e.setAside(f.repo) != nil)
    let repo = f.repo
    e.afterFilterForTests = { try Tool.exclusive { try "someone else's".write(toFile: "\(repo)/.env", atomically: true, encoding: .utf8) } }
    let warning = try await e.removeSecrets(f.repo, [envFinding()])
    #expect(warning == nil)
    #expect(keepFolders(f).isEmpty, "the set-aside ref was not rewritten and still holds KEY=2")
}

@Test func aRestoredFileWithAnUnreadableModeIsStillVerifiedAndCleanedUp() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    // An old mtime, so git does not treat the entry as racily clean and try to read the file again once it is unreadable.
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: "\(f.repo)/.env")
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    try await Fixture.git(["config", "core.trustctime", "false"], in: f.repo)
    let tracked = try await Fixture.git(["ls-files"], in: f.repo).split(separator: "\n").map(String.init).first { $0 != ".env" }!
    try Tool.exclusive { try "real edit".write(toFile: "\(f.repo)/\(tracked)", atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: "\(f.repo)/.env")
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: "\(f.repo)/.env") }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    let warning = try await e.removeSecrets(f.repo, [envFinding()])
    #expect(warning == nil)
    #if !os(Windows)   // Windows keeps only a read-only flag, not POSIX modes
    #expect(try mode("\(f.repo)/.env") == 0)
    #endif
    #expect(keepFolders(f).isEmpty, "verified before the mode made it unreadable")
}

@Test func leftoverSavedCopiesAreNamedInTheLogAtTheStartOfASecretRemoval() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let dir = "\(f.repo)/.git/repocleaner/keep-old"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let said = Mutex("")
    let e = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: f.rules, retryDelay: .zero) { t in said.withLock { $0 += t } }
    try Tool.exclusive { try "KEY=1".write(toFile: "\(f.repo)/.env", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", ".env"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", "env"], in: f.repo)
    try await e.removeSecrets(f.repo, [envFinding()])
    // The log names the long form of the path; a Windows TEMP folder can be given in its short form.
    #expect(said.withLock { $0 }.contains("/project/.git/repocleaner/keep-old"))
    #expect(FileManager.default.fileExists(atPath: dir), "never deleted automatically")
}

@Test func aBackupLeavesOutEveryUndoFolderIncludingWorktreesAndABareRepo() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/worktrees/wt1", withIntermediateDirectories: true)
    let e = f.engine()
    #expect(await e.undoFolderPaths(f.repo) == [".git/repocleaner", ".git/worktrees/wt1/repocleaner"])
    #expect(await e.undoFolderPaths(f.bare) == ["repocleaner"])
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/repocleaner/keep-x", withIntermediateDirectories: true)
    try Tool.exclusive { try "KEY=2".write(toFile: "\(f.repo)/.git/repocleaner/keep-x/.env", atomically: true, encoding: .utf8) }
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/.git/worktrees/wt1/repocleaner", atomically: true, encoding: .utf8) }
    let dest = try await e.backup(f.repo)
    let listing = try await Tool.run("tar", ["-tf", dest]).out
    #expect(!listing.contains("keep-x") && !listing.contains("repocleaner"))
}

// MARK: modes survive the stash

private func trackedFile(_ f: Fixture, _ name: String, executable: Bool = false) async throws {
    try Tool.exclusive { try "v1".write(toFile: "\(f.repo)/\(name)", atomically: true, encoding: .utf8) }
    if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(f.repo)/\(name)") }
    try await Fixture.git(["add", "--", name], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-qm", name], in: f.repo)
}

@Test func aTrackedSecretKeptAt0600ComesBackAt0600WithItsEditAndAnExecutableStaysExecutable() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await trackedFile(f, "app.cfg")
    try await trackedFile(f, "run.sh", executable: true)
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/app.cfg", atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: "\(f.repo)/app.cfg")
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/run.sh", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try await e.rewrite(f.repo)
    try await e.putBack(f.repo)
    #expect(try String(contentsOfFile: "\(f.repo)/app.cfg", encoding: .utf8) == "v2")
    #expect(try mode("\(f.repo)/app.cfg") == 0o600, "not widened to the umask mode")
    #if !os(Windows)   // Windows keeps only a read-only flag, not POSIX modes
    #expect(try mode("\(f.repo)/run.sh") == 0o755)
    #endif
    #expect(try await !asideKept(f))
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/.git/repocleaner/aside-modes.json"), "the record goes with the ref")
}

@Test func aSavedModeForAFileThatIsGoneOrIsALinkIsSkippedAndNeverFollowed() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await trackedFile(f, "app.cfg")
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/app.cfg", atomically: true, encoding: .utf8) }
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    // The record also names a file the clean deleted and a link whose target is a file outside the repository.
    let target = "\(f.tmp)/outside.txt"
    try Tool.exclusive { try "x".write(toFile: target, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target)
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/lnk", withDestinationPath: target)
    let file = "\(f.repo)/.git/repocleaner/aside-modes.json"
    try Tool.exclusive { try JSONEncoder().encode(["app.cfg": 0o600, "gone.txt": 0o600, "lnk": 0o600]).write(to: URL(fileURLWithPath: file)) }
    try await e.putBack(f.repo)
    #expect(try mode("\(f.repo)/app.cfg") == 0o600)
    #expect(!FileManager.default.fileExists(atPath: "\(f.repo)/gone.txt"))
    #if !os(Windows)   // Windows keeps only a read-only flag, not POSIX modes
    #expect(try mode(target) == 0o644, "chmod never went through the link")
    #endif
    #expect(Engine.linkPoints("\(f.repo)/lnk", to: target))
}

@Test func aFailedApplyStillNarrowsTheFilesThatExistAndKeepsTheRecordForTheNextLaunch() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await trackedFile(f, "app.cfg")
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/app.cfg", atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: "\(f.repo)/app.cfg")
    try Tool.exclusive { try "scratch".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }   // untracked: stashed too
    let e = f.engine()
    #expect(try await e.setAside(f.repo) != nil)
    try Tool.exclusive { try "someone else's".write(toFile: "\(f.repo)/notes.txt", atomically: true, encoding: .utf8) }   // the apply will refuse over it
    await #expect(throws: Failure.self) { try await e.putBack(f.repo) }
    #expect(try await asideKept(f))
    #expect(FileManager.default.fileExists(atPath: "\(f.repo)/.git/repocleaner/aside-modes.json"), "kept with the ref, so recoverAside re-applies it")
    #expect(try mode("\(f.repo)/app.cfg") & 0o077 == 0)
}

@Test func theModesRecordIsCreatedOwnerOnlyAndAStaleOneNeverSurvivesAFailedSave() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await trackedFile(f, "app.cfg")
    try Tool.exclusive { try "v2".write(toFile: "\(f.repo)/app.cfg", atomically: true, encoding: .utf8) }
    let file = "\(f.repo)/.git/repocleaner/aside-modes.json"
    try FileManager.default.createDirectory(atPath: "\(f.repo)/.git/repocleaner", withIntermediateDirectories: true)
    try Tool.exclusive { try JSONEncoder().encode(["app.cfg": 0o777]).write(to: URL(fileURLWithPath: file)) }   // an older, wider record
    let seen = Mutex<Int?>(nil)
    var e = f.engine()
    e.afterModesCreatedForTests = { path in
        seen.withLock { $0 = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int }   // before anything else touches it
        throw Failure("disk full")
    }
    #expect(try await e.setAside(f.repo) != nil)
    #expect(seen.withLock { $0 } == 0o600, "owner-only from creation")
    #expect(!FileManager.default.fileExists(atPath: file), "the failed save removed the new file and the stale one")
    #expect(await e.asideModes(f.repo).isEmpty)
    // And a good save leaves a 0600 record (the folder it lives in is 0700 when created here).
    try await e.putBack(f.repo)
    try Tool.exclusive { try "v3".write(toFile: "\(f.repo)/app.cfg", atomically: true, encoding: .utf8) }
    e.afterModesCreatedForTests = nil
    #expect(try await e.setAside(f.repo) != nil)
    #expect(try mode(file) == 0o600)
    #expect(await e.asideModes(f.repo)["app.cfg"] != nil)
}

// MARK: proof outlives the 7-day undo window while the clean is unpushed

private func age(_ path: String, days: Double) throws {
    let date = Date(timeIntervalSinceNow: -days * 86_400)
    for p in [path, path + ".tips"] where FileManager.default.fileExists(atPath: p) {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: p)
    }
}

private func cleanedLocally(_ f: Fixture, _ e: Engine) async throws -> String {
    try await e.checkRemoteNotAhead(f.repo)
    let point = try await e.saveUndo(f.repo)
    try await e.rewrite(f.repo)   // the push does not happen
    return point
}

@Test func aThirtyDayOldPointStillProvesAnUnpushedCleanAndIsNotExpired() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try age(point, days: 30)
    _ = try await e.checkForcePushSafe(f.repo)   // not refused as "the remote already has a cleaned copy"
    _ = try await e.saveUndo(f.repo)             // runs the expiry
    #expect(FileManager.default.fileExists(atPath: point))
    #expect(await e.undoPoint(f.repo)?.path != point, "Undo itself still offers only the last 7 days")
}

@Test func anOldPointIsExpiredOnceItsCleanHasBeenPushed() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    #expect(try await e.push(f.repo) == .ok)
    try age(point, days: 30)
    _ = try await e.saveUndo(f.repo)
    #expect(!FileManager.default.fileExists(atPath: point))
}

@Test func anOldPointIsExpiredOnceTheBranchHasMovedOnToUnrelatedHistory() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try await Fixture.git(["checkout", "-q", "--orphan", "other"], in: f.repo)
    try await Fixture.git(["rm", "-rfq", "."], in: f.repo)
    try await f.commit("Sole Owner", "owner@example.com", "unrelated")
    try await Fixture.git(["branch", "-f", "main", "other"], in: f.repo)
    try age(point, days: 30)
    _ = try await e.saveUndo(f.repo)
    #expect(!FileManager.default.fileExists(atPath: point))
}

@Test func theOneHundredEightyDayCapExpiresEvenAnUnpushedPoint() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try age(point, days: 200)
    await #expect(throws: RemoteAhead.self) { _ = try await e.checkForcePushSafe(f.repo) }
    _ = try await e.saveUndo(f.repo)
    #expect(!FileManager.default.fileExists(atPath: point))
    #expect(!FileManager.default.fileExists(atPath: point + ".tips"))
}

// MARK: duplicate copies

private final class Model: @unchecked Sendable {
    private let lock = NSLock()
    private var marks: [String: String] = ["B": "A"]   // B is already known to be behind A
    private var saw = true
    func read() -> [String: String] { lock.lock(); defer { lock.unlock() }; return marks }
    func replace(_ new: [String: String]) { lock.lock(); marks = new; lock.unlock() }
    func observe() { lock.lock(); if marks["B"] != "A" { saw = false }; lock.unlock() }   // the interim state must still say B is older
    var sawMarkThroughout: Bool { lock.lock(); defer { lock.unlock() }; return saw }
}

private func checkCopies(slow: Bool, model: Model) async -> [String: String] {
    let copies: [(id: String, origin: String)] = [("A", "https://example.com/x.git"), ("B", "git@example.com:x.git"), ("C", "https://example.com/other.git")]
    return await behindCopies(copies) { id in
        if slow { try? await Task.sleep(for: .milliseconds(200)) }
        model.observe()
        return id == "B"
    }
}

@Test func theOlderMarksStayInPlaceWhileTheNetworkChecksRunAndOnlyTheNewestRunApplies() async throws {
    let model = Model()
    var runs = LatestWins()
    let first = runs.begin()
    let slowTask = Task { await checkCopies(slow: true, model: model) }
    let second = runs.begin()
    let fastResult = await checkCopies(slow: false, model: model)
    #expect(fastResult == ["B": "A"], "same remote in two spellings is one group; C stands alone")
    if runs.isCurrent(second) { model.replace(fastResult) }
    let late = await slowTask.value
    if runs.isCurrent(first) { model.replace([:]) }   // superseded: never applied
    #expect(late == ["B": "A"])
    #expect(model.sawMarkThroughout, "no interim state with the mark cleared")
    #expect(model.read() == ["B": "A"])
    #expect(!runs.isCurrent(first) && runs.isCurrent(second))
}

@Test func aGroupWithNoLiveCopyMarksNothing() async {
    let result = await behindCopies([("A", "https://example.com/x.git"), ("B", "https://example.com/x.git")]) { _ in true }
    #expect(result.isEmpty)
}

// MARK: what a run says about safety follows each repository's method

@Test func aMailmapOnlyRunPromisesNoBackupUndoPointOrForcePush() {
    let s = RunSafety([.init(step: .clean, mailmap: true), .init(step: .clean, mailmap: true)])
    #expect(s.summary == .mailmapOnly)
    #expect(s.forcePushes == 0 && s.plainPushes == 2 && s.safetyCopies == 0 && s.pushes && s.cleans)
}

@Test func aRewriteOnlyRunKeepsTheSafetyCopyAndForcePushWording() {
    let s = RunSafety([.init(step: .clean, mailmap: false), .init(step: .clean, mailmap: false)])
    #expect(s.summary == .rewrite)
    #expect(s.forcePushes == 2 && s.safetyCopies == 2)
}

@Test func aMixedRunCountsEachKindAndOnlyRewritesBackUp() {
    let s = RunSafety([.init(step: .clean, mailmap: false), .init(step: .clean, mailmap: true), .init(step: .push, mailmap: true), .init(step: .combine, mailmap: false)])
    #expect(s.summary == .mixed)
    #expect(s.rewrites == 1 && s.mailmapCleans == 1 && s.forcePushes == 1 && s.plainPushes == 2 && s.safetyCopies == 2)
}

@Test func pullOnlyAndMailmapPushOnlyRunsAreClassified() {
    #expect(RunSafety([.init(step: .takeRemote, mailmap: false), .init(step: .combine, mailmap: true)]).summary == .noPush)
    #expect(RunSafety([.init(step: .asIs, mailmap: true)]).summary == .plainPushOnly)
    #expect(RunSafety.forces(.init(step: .clean, mailmap: true)) == false)
    #expect(RunSafety.forces(.init(step: .clean, mailmap: false)))
}

@Test func aRunOfOnlyPushesNeverPromisesASafetyCopy() {
    for step in [RunSafety.Step.push, .asIs] {
        let s = RunSafety([.init(step: step, mailmap: false), .init(step: step, mailmap: false)])
        #expect(s.forcePushes == 2 && s.rewrites == 0 && s.safetyCopies == 0)
        #expect(s.summary == .mixed, "the 'each one gets a safety copy' wording is only for runs where every repository does")
    }
}

@Test func aCombineBacksUpAndABareRewriteRunKeepsTheUniformWording() {
    #expect(RunSafety.copies(.init(step: .combine, mailmap: false)))
    #expect(!RunSafety.copies(.init(step: .asIs, mailmap: false)) && !RunSafety.copies(.init(step: .clean, mailmap: true)))
    #expect(RunSafety([.init(step: .clean, mailmap: false), .init(step: .combine, mailmap: false)]).summary == .rewrite)
    #expect(RunSafety([.init(step: .clean, mailmap: false), .init(step: .asIs, mailmap: false)]).summary == .mixed)
    #expect(RunSafety([.init(step: .clean, mailmap: false), .init(step: .takeRemote, mailmap: false)]).summary == .mixed)
}

@Test func danglingMarksAreDropped() {
    let marks = ["B": "A", "C": "gone", "D": "A"]
    #expect(marksWithLiveCopy(marks, existing: ["A", "B", "C"]) == ["B": "A"])
}

@Test func anEarlierCleanThatALaterOneRewroteStillProvesTheLatePush() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let first = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: Rules(identity: f.me), retryDelay: .zero) { _ in }   // does not claim the old address
    let second = f.engine()                                                                                                          // does, so it rewrites older commits too
    try await first.checkRemoteNotAhead(f.repo)
    let p1 = try await first.saveUndo(f.repo)
    try await first.rewrite(f.repo)
    let p2 = try await second.saveUndo(f.repo)
    try await second.rewrite(f.repo)
    try age(p1, days: 8)
    try age(p2, days: 3)
    _ = try await second.saveUndo(f.repo)   // the expiry runs
    #expect(FileManager.default.fileExists(atPath: p1), "the first clean's point links the chain, so it stays")
    _ = try await second.checkForcePushSafe(f.repo)
}

@Test func withNoOriginAnOldPointExpiresAtSevenDays() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try await Fixture.git(["remote", "remove", "origin"], in: f.repo)
    try age(point, days: 30)
    _ = try await e.saveUndo(f.repo)
    #expect(!FileManager.default.fileExists(atPath: point))
}

// MARK: expiry runs without another clean, and a recorded push ends retention

private func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }

@Test func aPushedCleanLosesItsOldPointAtPushAndAtInspectWithoutAnotherClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try age(point, days: 30)
    #expect(try await e.push(f.repo) == .ok)
    #expect(!exists(point) && !exists(point + ".tips") && !exists(point + ".pushed"), "the push ran the expiry")

    // Inspect is the other trigger: a point aged after the push, with the clean already on the remote.
    let again = try await cleanedLocally(f, e)
    #expect(try await e.push(f.repo) == .ok)
    try age(again, days: 30)
    _ = try await e.inspect(f.repo)
    #expect(!exists(again))
}

@Test func anUnpushedCleanKeepsItsOldPointThroughInspectAndThenProvesTheLatePush() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try age(point, days: 30)
    _ = try await e.inspect(f.repo)
    #expect(exists(point))
    #expect(try await e.push(f.repo) == .ok, "the proof still works for a late push")
}

@Test func aRecordedPushEndsRetentionEvenWhenTheRemoteBranchIsPruned() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    #expect(try await e.push(f.repo) == .ok)
    #expect(exists(point + ".pushed"))
    try await Fixture.git(["update-ref", "-d", "refs/remotes/origin/main"], in: f.repo)   // the remote branch is gone (fetch --prune)
    try age(point, days: 30)
    await e.trimUndo(f.repo)
    #expect(!exists(point))
}

@Test func withoutARecordedPushAPrunedRemoteBranchStillCountsAsUnpushed() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try await Fixture.git(["update-ref", "-d", "refs/remotes/origin/main"], in: f.repo)
    try age(point, days: 30)
    await e.trimUndo(f.repo)
    #expect(exists(point), "pushes done outside the app fall back to the ancestry rule")
}

// MARK: the expiry never deletes through a link

private func linkedUndoFolder(_ f: Fixture) throws -> (target: String, victim: String) {
    let target = "\(f.tmp)/Documents"
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
    let victim = "\(target)/undo-x.bundle"
    try Tool.exclusive { try "precious".write(toFile: victim, atomically: true, encoding: .utf8) }
    try age(victim, days: 30)
    try FileManager.default.createSymbolicLink(atPath: "\(f.repo)/.git/repocleaner", withDestinationPath: target)
    return (target, victim)
}

@Test func aScanOrTrimNeverDeletesThroughALinkedUndoFolder() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let (_, victim) = try linkedUndoFolder(f)
    _ = try await e.inspect(f.repo, withStatus: false)
    #expect(exists(victim), "a scanned repository is read-only")
    await e.trimUndo(f.repo)
    _ = try await e.inspect(f.repo)
    await e.recordPushed(f.repo)
    #expect(exists(victim), "a linked folder is never trimmed or written through, chosen or not")
}

@Test func aScanLeavesARealOldPointAloneButAChosenRepoExpiresIt() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let point = try await cleanedLocally(f, e)
    try await Fixture.git(["remote", "remove", "origin"], in: f.repo)
    try age(point, days: 30)
    _ = try await e.inspect(f.repo, withStatus: false)
    #expect(exists(point))
    _ = try await e.inspect(f.repo)
    #expect(!exists(point))
}

// MARK: status text uses the readable theme tokens

private let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/RepoZest")

@Test func statusTextTokensPassContrastOnEveryBackdropStop() throws {
    let theme = try String(contentsOf: appSources.appendingPathComponent("Theme.swift"), encoding: .utf8)
    // Backdrop stops, light and dark, read from the same file.
    let stops = theme.matches(of: /adaptive\(0x([0-9A-Fa-f]{6}), 0x([0-9A-Fa-f]{6})\)/)
    let backdrop = stops.filter { _ in true }.suffix(9).map { (Int($0.1, radix: 16)!, Int($0.2, radix: 16)!) }
    #expect(backdrop.count == 9)
    for token in ["warnText", "okText", "dangerText"] {
        let m = try #require(theme.firstMatch(of: try Regex("static let \(token) = adaptive\\(0x([0-9A-Fa-f]{6}), 0x([0-9A-Fa-f]{6})\\)")))
        let light = Int(try #require(m.output[1].substring), radix: 16)!, dark = Int(try #require(m.output[2].substring), radix: 16)!
        for (lightBG, darkBG) in backdrop {
            #expect(Palette.contrast(light, lightBG) >= 4.5, "\(token) on light \(String(lightBG, radix: 16))")
            #expect(Palette.contrast(dark, darkBG) >= 4.5, "\(token) on dark \(String(darkBG, radix: 16))")
        }
    }
}

@Test func noViewDrawsTextInARawSystemColor() throws {
    let raw = /\.foregroundStyle\([^)]*\b(?:Color)?\.(?:red|green|orange|yellow|blue|gray)\b/
    var offenders: [String] = []
    for file in try FileManager.default.contentsOfDirectory(atPath: appSources.path) where file.hasSuffix(".swift") {
        let lines = try String(contentsOf: appSources.appendingPathComponent(file), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() where line.firstMatch(of: raw) != nil {
            // An icon (an Image, or a line marked "// icon") may keep the system hue; words may not.
            if line.contains("Image(") || line.contains("// icon") || (i > 0 && lines[i - 1].contains("Image(systemName") && !lines[i - 1].contains("Label(")) { continue }
            offenders.append("\(file):\(i + 1)")
        }
    }
    #expect(offenders.isEmpty, "raw system color on text (use warnText, okText, or dangerText): \(offenders)")
}

// MARK: Update from Remote and Combine never undo an unpushed clean

/// main is cleaned here and not pushed; gh-pages (untouched by the clean) then moves on the remote, and, with `localWork`, here too.
private func cleanedWithAMovedPagesBranch(_ f: Fixture, _ e: Engine, localWork: Bool = false) async throws {
    try await Fixture.git(["checkout", "-q", "--orphan", "gh-pages"], in: f.repo)
    try await Fixture.git(["rm", "-rfq", "."], in: f.repo)
    try await f.commit("Other Person", "other@example.com", "pages")
    try await Fixture.git(["push", "-q", "origin", "gh-pages"], in: f.repo)
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    _ = try await cleanedLocally(f, e)
    let other = "\(f.tmp)/collab"
    try await Fixture.git(["clone", "-q", "-b", "gh-pages", f.bare, other], in: f.tmp)
    try await f.commit("Other Person", "other@example.com", "pages two", in: other)
    try await Fixture.git(["push", "-q", "origin", "gh-pages"], in: other)
    if localWork { try await Fixture.git(["checkout", "-q", "gh-pages"], in: f.repo); try await f.commit("Sole Owner", "owner@example.com", "local pages"); try await Fixture.git(["checkout", "-q", "main"], in: f.repo) }
}

@Test func updateFromRemoteLeavesACleanedUnpushedBranchAlone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await cleanedWithAMovedPagesBranch(f, e)
    let main = try await Fixture.git(["rev-parse", "main"], in: f.repo)
    await #expect(throws: RemoteAhead.self) { try await e.checkRemoteNotAhead(f.repo) }   // gh-pages is behind; main is not reported
    try await e.takeRemote(f.repo)
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.repo) == main, "the cleaned main is untouched")
    #expect(try await Fixture.git(["rev-parse", "gh-pages"], in: f.repo) == (try await Fixture.git(["rev-parse", "origin/gh-pages"], in: f.repo)))
}

@Test func combineLeavesACleanedUnpushedBranchAlone() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await cleanedWithAMovedPagesBranch(f, e, localWork: true)
    let main = try await Fixture.git(["rev-parse", "main"], in: f.repo)
    let done = try await e.combineWithRemote(f.repo)
    #expect(done == ["gh-pages"])
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.repo) == main)
}

@Test func explicitlyDiscardingACleanSavesAnUndoPointFirst() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    try await cleanedWithAMovedPagesBranch(f, e)
    let before = await e.undoPoints(f.repo).count
    try await e.takeRemote(f.repo, discardingCleans: true)
    #expect(try await Fixture.git(["rev-parse", "main"], in: f.repo) == (try await Fixture.git(["rev-parse", "origin/main"], in: f.repo)))
    #expect(await e.undoPoints(f.repo).count == before + 1, "a safety copy was saved before the reset")
}

// MARK: tags of an unpushed clean survive Update from Remote

/// v1 is pushed; main is cleaned here (v1 moves with it) and not pushed; gh-pages is amended on the remote (same tree, new hash).
private func cleanedWithARewrittenPagesBranch(_ f: Fixture, _ e: Engine) async throws {
    try await Fixture.git(["checkout", "-q", "--orphan", "gh-pages"], in: f.repo)
    try await Fixture.git(["rm", "-rfq", "."], in: f.repo)
    try await f.commit("Other Person", "other@example.com", "pages")
    try await Fixture.git(["push", "-q", "origin", "gh-pages"], in: f.repo)
    try await Fixture.git(["checkout", "-q", "main"], in: f.repo)
    _ = try await cleanedLocally(f, e)
    let other = "\(f.tmp)/collab"
    try await Fixture.git(["clone", "-q", "-b", "gh-pages", f.bare, other], in: f.tmp)
    try await Fixture.git(["-c", "user.name=Other Person", "-c", "user.email=other@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                           "commit", "-q", "--amend", "--date=2020-01-01T00:00:00", "-m", "pages, amended"], in: other)
    try await Fixture.git(["push", "-q", "--force", "origin", "gh-pages"], in: other)
}

@Test func updateFromRemoteKeepsTheCleanedTagsOfAnUnpushedClean() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let oldV1 = try await Fixture.git(["rev-parse", "v1"], in: f.repo)
    try await cleanedWithARewrittenPagesBranch(f, e)
    let cleanedV1 = try await Fixture.git(["rev-parse", "v1"], in: f.repo)
    #expect(cleanedV1 != oldV1)
    try await e.takeRemote(f.repo)
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.repo) == cleanedV1, "the clean's tag is not reset to the remote's old commit")
    _ = try await e.combineWithRemote(f.repo)
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.repo) == cleanedV1)
}

@Test func discardingTheCleanStillMovesTagsAfterAnUndoPoint() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let oldV1 = try await Fixture.git(["rev-parse", "v1"], in: f.repo)
    try await cleanedWithARewrittenPagesBranch(f, e)
    let before = await e.undoPoints(f.repo).count
    try await e.takeRemote(f.repo, discardingCleans: true)
    #expect(try await Fixture.git(["rev-parse", "v1"], in: f.repo) == oldV1)
    #expect(await e.undoPoints(f.repo).count == before + 1)
}
