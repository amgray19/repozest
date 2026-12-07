import Foundation
import Testing
@testable import RepoZestCore

@Test func liftedProtectionWriteThrowsWhenTheRecordCannotBeSaved() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rz-fc6-\(UUID().uuidString)")
    // The parent folder does not exist, so the write fails.
    let url = dir.appendingPathComponent("lifted-protection.json")
    #expect(throws: (any Error).self) {
        try LiftedProtection.write(LiftedProtection(owner: "samowner", name: "a"), owner: "samowner", name: "a", to: url)
    }
}

@Test func recordThenChangeSkipsTheChangeWhenTheSaveThrows() async {
    struct Boom: Error {}
    var changed = false
    do { try await GitHub.recordThenChange({ throw Boom() }, { changed = true }) } catch {}
    #expect(!changed)
    try? await GitHub.recordThenChange({}, { changed = true })
    #expect(changed)
}

@Test func rejectedTokenMessageStartsWithTheSharedPrefix() {
    let f = GitHub.failure(401, Data())
    #expect(f.message.hasPrefix(GitHub.rejectedPrefix))
}
