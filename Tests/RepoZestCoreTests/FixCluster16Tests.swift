import Foundation
import Testing
@testable import RepoZestCore

@Test func largeInputToEarlyExitingChildDoesNotKillProcess() throws {
    let big = Data(repeating: 0x61, count: 4_000_000)
    let r = try Tool.runBlocking(unix("/usr/bin/true"), [], nil, [:], nil, input: big)
    #expect(r.code == 0)
}

@Test func largeInputRoundTripsThroughCat() throws {
    let big = Data(repeating: 0x62, count: 4_000_000)
    let r = try Tool.runBlocking(unix("/usr/bin/wc"), ["-c"], nil, [:], nil, input: big)
    #expect(r.code == 0)
    #expect(r.out.trimmingCharacters(in: .whitespacesAndNewlines) == "4000000")
}
