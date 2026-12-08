import Foundation
import Testing
@testable import RepoZestCore

@Test func analysisSurvivesAJSONRoundTripForTheHistoryFile() throws {
    var a = Analysis()
    a.commits = 5; a.trailers = 2; a.hasYours = true
    a.authors = [AuthorSummary(line: "A <a@x>", email: "a@x", role: .ai, commits: 3, likelyYou: true)]
    let back = try JSONDecoder().decode(Analysis.self, from: JSONEncoder().encode(a))
    #expect(back == a)
}

@Suite(.serialized) struct HistoryFileTests {
    private func url() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rc-hist-\(UUID().uuidString)/sub/history.json")
    }

    @Test func savedEntryComesBackAndAChangedKeyMisses() throws {
        let u = url(), repo = NSTemporaryDirectory()
        var e = Engine(backupBase: nil, filterRepo: "", rules: Rules(identity: Identity())) { _ in }
        e.historyFile = u
        var a = Analysis(); a.commits = 7; let seed = a
        Engine.resetHistoryForTests()
        Engine.history.withLock { $0[repo] = ("k1", seed, 3) }
        e.writeHistoryFile()  // also creates the missing folder
        #expect(FileManager.default.fileExists(atPath: u.path))
        Engine.resetHistoryForTests()
        e.loadHistoryFile()
        let hit = Engine.history.withLock { $0[repo] }
        #expect(hit?.key == "k1" && hit?.analysis.commits == 7 && hit?.finderFiles == 3)
        #expect(hit?.key != "k2")
    }

    @Test func missingCorruptOrOldVersionFileIsIgnored() throws {
        let u = url()
        var e = Engine(backupBase: nil, filterRepo: "", rules: Rules(identity: Identity())) { _ in }
        e.historyFile = u
        Engine.resetHistoryForTests(); e.loadHistoryFile()
        #expect(Engine.history.withLock { $0.isEmpty })
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Tool.exclusive { try "not json".write(to: u, atomically: true, encoding: .utf8) }
        Engine.resetHistoryForTests(); e.loadHistoryFile()
        #expect(Engine.history.withLock { $0.isEmpty })
        try Tool.exclusive { try #"{"version":0,"entries":{"\#(NSTemporaryDirectory())":{"key":"k","analysis":{},"finderFiles":1}}}"#.write(to: u, atomically: true, encoding: .utf8) }
        Engine.resetHistoryForTests(); e.loadHistoryFile()
        #expect(Engine.history.withLock { $0.isEmpty })
    }
}
