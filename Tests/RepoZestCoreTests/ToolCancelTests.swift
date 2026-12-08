import Foundation
import Testing
@testable import RepoZestCore

@Suite struct ToolCancelTests {
    @Test func cancellingTheTaskEndsTheChildProcess() async throws {
        let start = Date()
        let t = Task { try await Tool.run(unix("sleep"), ["30"]) }
        try await Task.sleep(nanoseconds: 300_000_000)
        t.cancel()
        _ = try await t.value
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func gitGetsALowSpeedLimit() async throws {
        let tmp = FileManager.default.temporaryDirectory.path
        #expect(try await Tool.run("git", ["config", "--get", "http.lowSpeedTime"], in: tmp).out == "60\n")
        #expect(try await Tool.run("git", ["config", "--get", "http.lowSpeedLimit"], in: tmp).out == "1000\n")
    }

    @Test func sshGetsTimeoutsByDefault() async throws {
        guard ProcessInfo.processInfo.environment["GIT_SSH_COMMAND"] == nil else { return }
        let out = try await Tool.run(unix("sh"), ["-c", "printf %s \"$GIT_SSH_COMMAND\""]).out
        #expect(out.contains("ConnectTimeout=15"))
        #expect(out.contains("ServerAliveInterval=15"))
    }
}
