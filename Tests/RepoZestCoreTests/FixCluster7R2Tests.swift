import Testing
@testable import RepoZestCore

@Test func logTailIsCappedAtEightThousand() {
    var b = LogBuffer()
    b.append(String(repeating: "x", count: 20_000))
    b.flush()
    #expect(b.tail.count == 8_000)
}
