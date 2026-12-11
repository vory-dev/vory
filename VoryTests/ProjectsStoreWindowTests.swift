import Foundation
import Testing

@testable import VoryCore

/// The per-bot projects fan-out's own window: at most one read per gap once rows exist,
/// the very first read at once, and the trailing wait never pushed by a steady stream.
/// Part of the fix for #819.
@Suite struct ProjectsStoreWindowTests {
    private let now = Date(timeIntervalSince1970: 1_000)
    private func past(_ s: TimeInterval) -> Date { now.addingTimeInterval(-s) }

    @Test func firstReadWithNoRowsRunsAtOnce() {
        #expect(ProjectsStore.othersDelay(now: now, lastFire: now, gap: 15, haveRows: false) == nil)
    }

    @Test func insideTheWindowWaitsTheRestOfIt() {
        #expect(ProjectsStore.othersDelay(now: now, lastFire: past(4), gap: 15, haveRows: true) == 11)
    }

    @Test func pastTheWindowRuns() {
        #expect(ProjectsStore.othersDelay(now: now, lastFire: past(15), gap: 15, haveRows: true) == nil)
        #expect(ProjectsStore.othersDelay(now: now, lastFire: past(40), gap: 15, haveRows: true) == nil)
    }

    /// A stream of requests inside the window must not push the trailing read: each wait is
    /// measured from the shared deadline (last run + gap), not from the newest request, so the
    /// trailing read scheduled by the first request lands at that deadline and no later.
    @Test func theDeadlineIsFixedNotSliding() {
        let lastFire = past(3)
        let a = ProjectsStore.othersDelay(now: past(2), lastFire: lastFire, gap: 15, haveRows: true)!
        let b = ProjectsStore.othersDelay(now: past(1), lastFire: lastFire, gap: 15, haveRows: true)!
        // 1 s and 2 s into a 15 s window: 14 and 13 left to wait.
        #expect(a == 14 && b == 13)
        #expect(past(2).addingTimeInterval(a) == lastFire.addingTimeInterval(15))
        #expect(past(1).addingTimeInterval(b) == lastFire.addingTimeInterval(15))
    }
}
