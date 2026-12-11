import Foundation
import Testing

@testable import VoryCore

/// The chat list's reload window: bursts fold, the floor keeps loads apart, a request during a
/// load runs one trailing load, and a load nobody can still answer for is cancelled and replaced.
/// Bounds the reload storm of #819.
///
/// The view contract under test: a load runs per `tick` change and reports
/// `finishRun(generation:)` when it returns; manual loads wrap themselves in
/// `beginManual()` / `finishManual(generation:)`. These suites play the view's part.
@MainActor
@Suite struct LoadCoalescerTests {
    /// Small windows so the suite is quick; generous margins because the CI machine is not a
    /// metronome.
    private func window() -> LoadCoalescer { LoadCoalescer(minimumGap: 0.25, settle: 0.05) }

    private func settle(until done: () -> Bool, seconds: Double = 5) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Answers a signalled load the way the view's `.task(id:)` would: it runs for `ms`, then
    /// reports its generation. `stays` keeps the load running (the test reports it by hand).
    private func answerView(_ c: LoadCoalescer, generation: Int, ms: Double = 20, stays: Bool = false) {
        Task {
            try? await Task.sleep(for: .milliseconds(ms))
            if !stays { c.finishRun(generation: generation) }
        }
    }

    @Test func burstOfRequestsBecomesOneLoad() async {
        let c = window()
        let first = c.tick
        for _ in 0 ..< 13 { c.request() }
        await settle(until: { c.tick > first })
        #expect(c.tick == first + 1)
        answerView(c, generation: c.tick)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(c.tick == first + 1)  // no trailing load: nothing arrived during it
    }

    @Test func requestsKeepTheWindowApart() async {
        let c = window()
        let first = c.tick
        let end = Date().addingTimeInterval(1)
        var answered = first
        while Date() < end {
            c.request()
            // Keep the view busy long enough for requests to land during the load sometimes,
            // short enough that the window, not the load, is the limit.
            if c.tick > answered {
                answered = c.tick
                answerView(c, generation: answered, ms: 20)
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if c.tick > answered {
            answered = c.tick
            answerView(c, generation: answered)
        }
        let loads = c.tick - first
        // 1 s at a 0.25 s floor: about four loads, never one per request, never a runaway.
        #expect(loads >= 2 && loads <= 7, "got \(loads) loads in one second")
        // Drain the window before checking it is quiet. The loop asks again every 10 ms, so its
        // last request lands during a running load more often than not, and the no-lost-request
        // contract owes that request a trailing load. It fires up to a floor after the load it
        // follows — inside a 400 ms quiet window — so snapshotting right away races the
        // contract, not the coalescer. Play the view until no new tick appears for 400 ms: with
        // nothing new asked, each answer ends its trailing chain, so the drain settles. Bounded
        // so a window that never settles fails the assert below instead of hanging here.
        let drainDeadline = Date().addingTimeInterval(2)
        var quietSince = Date()
        while Date().timeIntervalSince(quietSince) < 0.4, Date() < drainDeadline {
            if c.tick > answered {
                answered = c.tick
                answerView(c, generation: answered, ms: 20)
                quietSince = Date()
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let after = c.tick
        try? await Task.sleep(for: .milliseconds(400))
        #expect(c.tick == after)  // quiet means no loads
    }

    @Test func requestsDuringALoadRunOneTrailingLoad() async {
        let c = window()
        let first = c.tick
        c.request()
        await settle(until: { c.tick > first })
        #expect(c.tick == first + 1)
        // The view takes 150 ms; three requests land while it is out.
        answerView(c, generation: c.tick, stays: true)
        try? await Task.sleep(for: .milliseconds(30))
        c.request(); c.request(); c.request()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(c.tick == first + 1)  // none of them started a second load
        c.finishRun(generation: first + 1)
        await settle(until: { c.tick > first + 1 })
        #expect(c.tick == first + 2)  // exactly one trailing load for all three
        answerView(c, generation: c.tick)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(c.tick == first + 2)
    }

    @Test func restartReplacesTheRunningLoadAtOnce() async {
        let c = window()
        let first = c.tick
        c.request()
        await settle(until: { c.tick > first })
        answerView(c, generation: c.tick, ms: 300, stays: true)  // a load answering the old bot
        c.restart()
        #expect(c.tick == first + 2)  // immediate, no settling wait
        // The superseded tasks report late (the burst's generation, then its own); neither may
        // release the restart load's window.
        c.finishRun(generation: first)
        c.finishRun(generation: first + 1)
        c.request()  // folded: the restart load is running
        try? await Task.sleep(for: .milliseconds(80))
        #expect(c.tick == first + 2)
        c.finishRun(generation: first + 2)
        await settle(until: { c.tick > first + 2 })
        #expect(c.tick == first + 3)  // the folded request got its trailing load
        answerView(c, generation: c.tick)
    }

    @Test func manualLoadCountsAsTheWindowAndTriggersTheTrailingOne() async {
        let c = window()
        let first = c.tick
        c.beginManual()               // a pull: the view runs its own load next
        c.request()                   // a sessions.changed lands during the manual load
        try? await Task.sleep(for: .milliseconds(80))
        #expect(c.tick == first)      // the coalescer itself started nothing
        c.finishManual(generation: first)
        await settle(until: { c.tick > first })
        #expect(c.tick == first + 1)  // one load after the manual one, for the folded request
        answerView(c, generation: c.tick)
    }

    @Test func foldedManualDoesNotFreeTheSignalledLoad() async {
        let c = window()
        let first = c.tick
        c.request()
        await settle(until: { c.tick > first })
        answerView(c, generation: c.tick, ms: 200, stays: true)
        c.beginManual()               // folded into the running load
        c.finishManual(generation: c.tick)  // the manual work returns early
        // It must NOT release the signalled load's claim: a request now still waits on it.
        c.request()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(c.tick == first + 1)
        c.finishRun(generation: first + 1)
        await settle(until: { c.tick > first + 1 })
        #expect(c.tick == first + 2)
        answerView(c, generation: c.tick)
    }

    @Test func aLaterRequestStillRuns() async {
        let c = window()
        let first = c.tick
        c.request()
        await settle(until: { c.tick > first })
        answerView(c, generation: c.tick)
        try? await Task.sleep(for: .milliseconds(300))  // past the floor
        c.request()
        await settle(until: { c.tick > first + 1 })
        #expect(c.tick == first + 2)
        answerView(c, generation: c.tick)
    }

    @Test func delayIsTheRestOfTheWindow() {
        let now = Date(timeIntervalSince1970: 1_000)
        // Just after a load: wait out the rest of the floor. (1.25 and 0.75 are exact in binary,
        // so the equality is exact too.)
        #expect(LoadCoalescer.delayUntilFire(now: now, lastFire: now.addingTimeInterval(-1.25),
                                             minimumGap: 2, settle: 0.3) == 0.75)
        // Long quiet: settle immediately, so the moment's triggers can join.
        #expect(LoadCoalescer.delayUntilFire(now: now, lastFire: now.addingTimeInterval(-9),
                                             minimumGap: 2, settle: 0.3) == 0.3)
        // Exactly at the boundary: settle.
        #expect(LoadCoalescer.delayUntilFire(now: now, lastFire: now.addingTimeInterval(-2),
                                             minimumGap: 2, settle: 0.3) == 0.3)
    }
}
