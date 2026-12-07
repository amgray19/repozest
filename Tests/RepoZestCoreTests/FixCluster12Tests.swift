import Testing
import Foundation
@testable import RepoZestCore

private struct Row: Decodable { var path: String; var n: Int? }

@Test func lossyDecodeDropsOnlyTheBadEntry() throws {
    let json = #"[{"path":"/a","n":1},{"n":2},{"path":"/c"}]"#
    let rows = try JSONDecoder().decode([Lossy<Row>].self, from: Data(json.utf8))
    #expect(rows.count == 3)
    #expect(rows.compactMap(\.value).map(\.path) == ["/a", "/c"])
}

@Test func lossyDecodeStillFailsWhenNotAnArray() {
    #expect(throws: (any Error).self) { try JSONDecoder().decode([Lossy<Row>].self, from: Data("{}".utf8)) }
}
