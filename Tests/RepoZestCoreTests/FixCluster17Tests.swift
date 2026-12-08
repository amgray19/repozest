import Testing
import Foundation
@testable import RepoZestCore

@Test func undecodableLiftedFileIsReported() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("lifted-protection.json")
    try Tool.exclusive { try Data("{not json".utf8).write(to: url) }
    let r = LiftedProtection.loadChecked(url)
    #expect(r.records.isEmpty)
    let bad = try #require(r.unreadable)
    #expect(bad.pathExtension == "bad" && FileManager.default.fileExists(atPath: bad.path))
    #expect(LiftedProtection.loadChecked(url).unreadable == nil, "a missing file is not an error")
}

@Test func validLiftedFileIsNotReported() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("lifted-protection.json")
    try Tool.exclusive { try JSONEncoder().encode([LiftedProtection(owner: "o", name: "n")]).write(to: url) }
    let r = LiftedProtection.loadChecked(url)
    #expect(r.unreadable == nil && r.records.count == 1)
}

@Test func failedMoveReportsOriginalURL() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("lifted-protection.json")
    try Tool.exclusive { try Data("{not json".utf8).write(to: url) }
    #if os(Windows)
    let lock = try Locked(url.path, allowRead: true)   // a read-only folder still allows renames on Windows
    defer { lock.release() }
    #else
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
    #endif
    let r = LiftedProtection.loadChecked(url)
    #expect(r.records.isEmpty && r.unreadable == url)
}
