import Foundation
import Testing
@testable import RepoZestCore

@Test func rotatingLogKeepsTwoFilesAndReadsOldestFirst() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rz-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = RotatingLog(folder: dir.appendingPathComponent("Logs"), limit: 10)
    log.append("first line\n")   // over the limit, so the next append rotates
    log.append("second\n")
    log.append("third\n")
    #expect(try String(contentsOf: log.url, encoding: .utf8) == "second\nthird\n")
    #expect(log.contents() == "first line\nsecond\nthird\n")
}
