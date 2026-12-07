import Testing
@testable import RepoZestCore

@Test func latchLetsLaunchRunOnlyOnce() {
    // The main window's .task reruns on each reopen in menu bar mode; launch must not reload the list or start a second monitor.
    var latch = Latch(), runs = 0
    for _ in 0..<3 where latch.open() { runs += 1 }
    #expect(runs == 1)
}
