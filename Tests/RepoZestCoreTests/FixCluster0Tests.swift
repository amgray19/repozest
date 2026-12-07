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
    // A private folder: other tests running in parallel create rz-stderr files in the shared temp directory.
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rz-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let got = Mutex("")
    let r = try Tool.runBlocking(unix("/bin/sh"), ["-c", "echo 'fail https://user:tok@github.com/o/r' >&2; echo out"], nil, [:], nil,
                                 errors: { s in got.withLock { $0 = s } }, tempDir: tmp)
    #expect(r.out == "out\n")
    #expect(got.withLock { $0 }.contains("https://github.com/o/r"))
    #expect(!got.withLock { $0 }.contains("tok"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path).isEmpty)
}

@Test func toolRunCollectFalseStillStreamsLog() async throws {
    let lines = Mutex("")
    let r = try await Tool.run(unix("/bin/sh"), ["-c", "echo streamed"], log: { s in lines.withLock { $0 += s } }, collect: false)
    #expect(r.out.isEmpty)
    #expect(lines.withLock { $0 }.contains("streamed"))
}

@Test func toolPathAcceptsAbsolutePath() throws {
    #expect(try Tool.path(unix("/bin/sh")) == unix("/bin/sh"))
}
