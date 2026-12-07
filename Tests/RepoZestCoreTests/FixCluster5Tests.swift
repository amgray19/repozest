import Foundation
import Testing
@testable import RepoZestCore

@Test func gitFailureCarriesGitsOwnReason() async throws {
    #expect(Engine.cause("fatal: detected dubious ownership in repository at '/x'\nTo add an exception for this directory, call:\n\n\tgit config --global --add safe.directory /x\n")
            == ": fatal: detected dubious ownership in repository at '/x'")
    #expect(Engine.cause("some warning\n") == ": some warning")
    #expect(Engine.cause("") == "")

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let e = Engine(backupBase: nil, filterRepo: Fixture.filterRepo, rules: Rules(identity: Identity())) { _ in }
    do { _ = try await e.git(dir, ["log"]); Issue.record("git log outside a repo should fail") }
    catch let f as Failure {
        let base = "git log failed (exit 128) in \((dir as NSString).lastPathComponent)"
        #expect(f.message.hasPrefix(base + ": "), "the stderr reason follows the exit code: \(f.message)")
    }
}

@Test func errorsGetStderrAndOutStaysClean() async throws {
    let err = Latched()
    let r = try await Tool.run("sh", ["-c", "echo out; echo https://user:token@example.com/x >&2; exit 3"], errors: { s in err.set(s) })
    #expect(r.code == 3)
    #expect(r.out == "out\n")
    #expect(err.get() == "https://example.com/x\n", "stderr reaches the caller, redacted")
}

@Test func inspectReusesHistoryOnlyWhileRefsAndRulesMatch() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var e = f.engine()
    let first = try await e.inspect(f.repo)
    #expect(try await e.inspect(f.repo) == first)
    try await f.commit("Claude", "noreply@anthropic.com", "another bot commit")
    let moved = try await e.inspect(f.repo)
    #expect(moved.analysis.commits == first.analysis.commits + 1, "a new commit moves a ref tip, so history is read again")
    #expect(moved.analysis.toClaim == first.analysis.toClaim + 1)
    e.rules = Rules(identity: f.me)   // the old address is no longer yours
    #expect(try await e.inspect(f.repo).analysis.toClaim == moved.analysis.toClaim - 1, "changed rules are never served from the cache")
}

@Test(.enabled(if: geteuid() != 0, "mode 000 does not stop root")) func failedArchiveLeavesNoPartial() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let locked = "\(f.repo)/locked"
    try "secret".write(toFile: locked, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
    let e = f.engine()
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    let folder = try #require(e.backupFolder(f.repo))
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).isEmpty, "no .partial and no backup left behind")
}

@Test func probesEndStalledSSHAndReadEnglish() {
    #expect(Engine.probeEnv["GIT_SSH_COMMAND"]?.contains("ServerAliveInterval=15") == true)
    #expect(Engine.probeEnv["LC_ALL"] == "C")
}

@Test func pushAndProbesShareTheEnglishEnvAndToolPassesItOn() async throws {
    #expect(Engine.englishEnv == ["LC_ALL": "C"])   // push() passes exactly this constant to Tool.run
    let r = try await Tool.run("sh", ["-c", "printf %s \"$LC_ALL\""], env: Engine.englishEnv)
    #expect(r.out == "C")
}

@Test func backupThatFailsVerifyIsRemoved() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    // Corrupt one loose blob: rev-list still counts commits, but git fsck on the copy fails.
    let blob = try await Fixture.git(["rev-parse", "HEAD:\(try await Fixture.git(["ls-tree", "-r", "--name-only", "HEAD"], in: f.repo).split(separator: "\n")[0])"], in: f.repo)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let obj = "\(f.repo)/.git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))"
    try #require(FileManager.default.fileExists(atPath: obj), "fixture blob must be loose")
    try FileManager.default.removeItem(atPath: obj)
    try "garbage".write(toFile: obj, atomically: true, encoding: .utf8)
    let e = f.engine(.files)
    await #expect(throws: Failure.self) { try await e.backup(f.repo) }
    #expect(e.latestBackup(f.repo) == nil)
    let folder = try #require(e.backupFolder(f.repo))
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).isEmpty, "the failed backup is deleted")
}

private final class Latched: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func set(_ s: String) { lock.lock(); value = s; lock.unlock() }
    func get() -> String { lock.lock(); defer { lock.unlock() }; return value }
}
