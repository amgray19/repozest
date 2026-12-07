import Foundation
import Testing
@testable import RepoZestCore

@Test func rotatingLogRotatesAcrossManyAppendsOnOneHandle() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rz-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = RotatingLog(folder: dir, limit: 20)
    for i in 0..<10 { log.append("line \(i)\n") }
    let current = try String(contentsOf: log.url, encoding: .utf8)
    #expect(current.hasSuffix("line 9\n"))
    #expect(log.contents().hasSuffix("line 8\nline 9\n"))
    #expect(FileManager.default.fileExists(atPath: log.previousURL.path))
}
