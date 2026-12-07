import Foundation
import Testing
@testable import RepoZestCore

private func liftedTemp() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rz-lifted-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("lifted-protection.json")
}

private func record(_ name: String) -> LiftedProtection {
    var l = LiftedProtection(owner: "samowner", name: name)
    l.branches["main"] = Data(#"{"required_signatures":false}"#.utf8)
    l.rulesets[7] = Data("[]".utf8); l.names[7] = "Sam Owner <sam@example.com> rules"
    return l
}

@Test func liftedProtectionKeepsEveryRepositorysRecord() throws {
    let url = try liftedTemp(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    LiftedProtection.save(record("b"), owner: "samowner", name: "b", to: url)
    LiftedProtection.save(record("a"), owner: "samowner", name: "a", to: url)
    #expect(Set(LiftedProtection.load(url).map(\.name)) == ["a", "b"], "a second push keeps the first repository's unrestored record")
    LiftedProtection.save(nil, owner: "samowner", name: "a", to: url)
    #expect(LiftedProtection.load(url) == [record("b")])
    LiftedProtection.save(nil, owner: "samowner", name: "b", to: url)
    #expect(!FileManager.default.fileExists(atPath: url.path), "the file goes when nothing is left to put back")
}

@Test func liftedProtectionReadsTheOldSingleRecordFile() throws {
    let url = try liftedTemp(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try Tool.exclusive { try JSONEncoder().encode(record("b")).write(to: url) }
    #expect(LiftedProtection.load(url) == [record("b")])
    LiftedProtection.save(record("a"), owner: "samowner", name: "a", to: url)
    #expect(Set(LiftedProtection.load(url).map(\.name)) == ["a", "b"])
}

@Test func liftedProtectionMovesAnUnreadableFileAsideInsteadOfOverwritingIt() throws {
    let url = try liftedTemp(); let dir = url.deletingLastPathComponent(); defer { try? FileManager.default.removeItem(at: dir) }
    try Tool.exclusive { try Data(#"{"format":2,"owner":"samowner"}"#.utf8).write(to: url) }
    LiftedProtection.save(record("a"), owner: "samowner", name: "a", to: url)
    #expect(LiftedProtection.load(url) == [record("a")])
    let bad = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bad") }
    #expect(bad.count == 1)
    #expect(try Data(contentsOf: dir.appendingPathComponent(bad[0])) == Data(#"{"format":2,"owner":"samowner"}"#.utf8))
}
