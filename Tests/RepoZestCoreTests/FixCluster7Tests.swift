import Testing
@testable import RepoZestCore

@Test func logBufferHoldsAppendsUntilFlush() {
    var b = LogBuffer()
    b.append("a"); b.append("b")
    #expect(b.text.isEmpty && !b.isEmpty)
    b.flush()
    #expect(b.text == "ab" && b.pending.isEmpty)
}

@Test func logBufferClearDropsPending() {
    var b = LogBuffer()
    b.append("x"); b.flush(); b.append("y")
    b.clear()
    b.flush()
    #expect(b.text.isEmpty && b.tail.isEmpty && b.isEmpty)
}

@Test func logBufferTruncatesAndSlicesTail() {
    var b = LogBuffer()
    b.append(String(repeating: "a", count: 400_001))
    b.flush()
    #expect(b.text.count == 300_000)
    #expect(b.tail.count == 30_000)
}
