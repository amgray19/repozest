import Foundation
import Testing
@testable import RepoZestCore

@Test func shareRemotesAreNotProbedUnasked() {
    for url in [#"\\host\share\r.git"#, "//host/share/r.git", "file://host/share/r.git", "file:////host/share/r.git",
                #"\??\UNC\host\share\r.git"#, "/??/UNC/host/share", "file:///??/UNC/host/share"] {
        #expect(Engine.isNetworkShare(url), "\(url)")
    }
    for url in ["https://example.com/a/b.git", "git@example.com:a/b.git", "ssh://git@example.com/a/b", "C:/repos/r.git", "file:///C:/repos/r.git", "../r.git"] {
        #expect(!Engine.isNetworkShare(url), "\(url)")
    }
}

@Test func historyPathsThatCouldLeaveTheFolderAreRefused() {
    #expect(Engine.staysInside(".env") && Engine.staysInside("a/b/.env") && Engine.staysInside("a..b/.env"))
    for path in [#"..\..\.env"#, "../.env", "a/../../.env", "C:/.env", ".env:stream"] { #expect(!Engine.staysInside(path), "\(path)") }
}

@Test func childEnvironmentNeverPromptsOrLazyFetches() {
    let env = Tool.environment()
    #expect(env["GIT_NO_LAZY_FETCH"] == "1" && env["GIT_TERMINAL_PROMPT"] == "0")
}

/// An askpass program named in config must not run for a probe: the empty GIT_ASKPASS has to reach Git, on Windows too.
@Test func probesRunNoAskpassProgram() async throws {
    let r = try await Tool.run("git", ["-c", "credential.helper=", "-c", "core.askPass=rz-no-such-askpass", "credential", "fill"],
                               env: Engine.unattendedEnv, input: Data("protocol=https\nhost=example.invalid\n\n".utf8), log: { _ in })
    #expect(r.code != 0)
    #expect(r.out.contains("terminal prompts disabled"), "\(r.out)")
    #expect(!r.out.contains("rz-no-such-askpass"), "\(r.out)")
}

@Test func aKeyInAUTF16FileIsFoundAndLeavesWithItsFile() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let token = "ghp_" + String(repeating: "a1", count: 18)
    let bytes = Data([0xFF, 0xFE]) + "token=\(token)\r\n".data(using: .utf16LittleEndian)!
    try Tool.exclusive { try bytes.write(to: URL(fileURLWithPath: "\(f.repo)/config.txt")) }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit", "-qm", "add config"], in: f.repo)
    let e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    #expect(found.map(\.path) == ["config.txt"])
    #expect(found.first?.value == nil)
    try await e.removeSecrets(f.repo, found)
    #expect(try await e.scanSecrets(f.repo).isEmpty)
    #expect(FileManager.default.contents(atPath: "\(f.repo)/config.txt") == bytes)   // the working copy stays
}

@Test func aUTF16KeyFileIsFoundAtEveryPathItEverHad() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let bytes = Data([0xFF, 0xFE]) + ("token=ghp_" + String(repeating: "b2", count: 18)).data(using: .utf16LittleEndian)!
    func commit() async throws {
        try await Fixture.git(["add", "-A"], in: f.repo)
        try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit", "-qm", "c"], in: f.repo)
    }
    try Tool.exclusive { try bytes.write(to: URL(fileURLWithPath: "\(f.repo)/first.txt")) }
    try await commit()
    try await Fixture.git(["mv", "first.txt", "renamed.txt"], in: f.repo)
    try await commit()
    try FileManager.default.copyItem(atPath: "\(f.repo)/renamed.txt", toPath: "\(f.repo)/copy.txt")
    try await commit()
    let e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    #expect(found.map(\.path) == ["copy.txt", "first.txt", "renamed.txt"])
    try await e.removeSecrets(f.repo, found)
    #expect(try await e.scanSecrets(f.repo).isEmpty)
    #expect(try await Fixture.git(["log", "--all", "--name-only", "--format=", "--", "*.txt"], in: f.repo).isEmpty)
}

@Test func aPercentEncodedBackslashStillMeansAShare() {
    #expect(Engine.isNetworkShare("file:///%5C%5Chost/share/r.git"))
}

@Test func anUnreachableRemoteFallsBackToTheLocalComparison() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["reset", "-q", "--hard", "HEAD~1"], in: f.repo)   // behind origin/main
    try await Fixture.git(["remote", "set-url", "origin", "\(f.tmp)/gone.git"], in: f.repo)
    #expect(await f.engine().staleness(f.repo, online: true) == .behind)
}

private final class Probes: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Bool] = []
    /// Whether each contact made while `body` ran was unattended.
    func during(_ body: () async throws -> Void) async rethrows -> [Bool] {
        lock.withLock { seen = [] }
        try await Engine.$probeForTests.withValue({ u in self.lock.withLock { self.seen.append(u) } }) { try await body() }
        return lock.withLock { seen }
    }
}

/// What the app does on its own probes without a sign-in window; what the user starts may show one.
@Test func onlyUnaskedProbesAreUnattended() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    var (ws, _, _, suite) = try await workspace(f, entry: ["autoClean": true])
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let probes = Probes()
    #expect(await probes.during { _ = await ws.applyHooks(everywhere: true, log: { _ in }) } == [true])
    #expect(try await probes.during { _ = try await ws.autoCleanUnpushed(backups: true, log: { _ in }) } == [true])
    let run = ws
    #expect(await probes.during { _ = try? await run.combine(f.repo, backups: true, log: { _ in }) } == [false])
}

#if os(Windows)
@Test func noUnaskedProbeContactsAFileShare() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    try await Fixture.git(["remote", "set-url", "origin", "//host.invalid/share/r.git"], in: f.repo)
    var (ws, _, _, suite) = try await workspace(f, entry: ["autoClean": true])
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let probes = Probes()
    #expect(await probes.during { _ = await ws.applyHooks(everywhere: true, log: { _ in }) } == [])
    #expect(try await probes.during { _ = try await ws.autoCleanUnpushed(backups: true, log: { _ in }) } == [])
    let e = f.engine()
    #expect(await probes.during { _ = await e.writeAccess(f.repo, unattended: true) } == [])
    #expect(await probes.during { _ = await e.writeAccess(f.repo) } == [false])
}
#endif
