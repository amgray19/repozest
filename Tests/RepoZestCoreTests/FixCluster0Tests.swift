import Testing
@testable import RepoZestCore

@Test func webURLOpensOnlyWebPages() {
    #expect(webURL("httpx-handler://x") == nil)
    #expect(webURL("https-evil:payload") == nil)
    #expect(webURL("file:///etc/passwd") == nil)
    #expect(webURL("HTTPS://github.com/o/r.git")?.absoluteString == "HTTPS://github.com/o/r")
    #expect(webURL("http://example.com/o/r")?.absoluteString == "http://example.com/o/r")
    #expect(webURL("git@github.com:o/r.git")?.absoluteString == "https://github.com/o/r")
}

import Foundation
import Synchronization

@Test func toolRunDeliversRedactedStderrAndRemovesTempFile() async throws {
    let tmp = FileManager.default.temporaryDirectory
    let before = Set((try? FileManager.default.contentsOfDirectory(atPath: tmp.path))?.filter { $0.hasPrefix("rz-stderr-") } ?? [])
    let got = Mutex("")
    let r = try await Tool.run("/bin/sh", ["-c", "echo 'fail https://user:tok@github.com/o/r' >&2; echo out"], errors: { s in got.withLock { $0 = s } })
    #expect(r.out == "out\n")
    #expect(got.withLock { $0 }.contains("https://github.com/o/r"))
    #expect(!got.withLock { $0 }.contains("tok"))
    let after = Set((try? FileManager.default.contentsOfDirectory(atPath: tmp.path))?.filter { $0.hasPrefix("rz-stderr-") } ?? [])
    #expect(after.subtracting(before).isEmpty)
}

@Test func toolRunCollectFalseStillStreamsLog() async throws {
    let lines = Mutex("")
    let r = try await Tool.run("/bin/sh", ["-c", "echo streamed"], log: { s in lines.withLock { $0 += s } }, collect: false)
    #expect(r.out.isEmpty)
    #expect(lines.withLock { $0 }.contains("streamed"))
}

@Test func toolPathAcceptsAbsolutePath() throws {
    #expect(try Tool.path("/bin/sh") == "/bin/sh")
}
