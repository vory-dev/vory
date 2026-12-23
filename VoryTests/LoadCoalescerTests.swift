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

    /// Answers a signaled load the way the view's `.task(id:)` would: it runs for `ms`, then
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
        if c.tick > answered { answered = c.tick; answerView(c, generation: answered) }
        let loads = c.tick - first
        // 1 s at a 0.25 s floor: about four loads, never one per request, never a runaway.
        #expect(loads >= 2 && loads <= 7, "got \(loads) loads in one second")
        // The loop's last request is never lost: it runs, or trails the running load. Answer
        // loads until none has come for longer than the window, then check the quiet.
        let loopEnd = c.tick
        var drained = c.tick
        var quietSince = Date()
        while Date().timeIntervalSince(quietSince) < 0.5 {
            try? await Task.sleep(for: .milliseconds(20))
            if c.tick > drained { drained = c.tick; answerView(c, generation: drained); quietSince = Date() }
        }
        #expect(c.tick - loopEnd <= 1, "one trailing load at most, got \(c.tick - loopEnd)")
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
        // The view's load stays out until the test reports it; three requests land meanwhile.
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

    @Test func foldedManualDoesNotFreeTheSignaledLoad() async {
        let c = window()
        let first = c.tick
        c.request()
        await settle(until: { c.tick > first })
        answerView(c, generation: c.tick, ms: 200, stays: true)
        c.beginManual()               // folded into the running load
        c.finishManual(generation: c.tick)  // the manual work returns early
        // It must NOT release the signaled load's claim: a request now still waits on it.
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

    // MARK: On a clock the test drives

    private func clocked(_ clock: TestClock) -> LoadCoalescer {
        LoadCoalescer(minimumGap: 2, settle: 0.3, now: { clock.now }, sleep: { try await clock.sleep($0) })
    }

    @Test func aRequestFiresAfterTheSettle() async {
        let clock = TestClock()
        let c = clocked(clock)
        c.request()
        await clock.advance(0.29)
        #expect(c.tick == 0)
        await clock.advance(0.02)
        #expect(c.tick == 1)
    }

    /// A request during a load runs one trailing load, and that load waits out the floor from the first one's start
    /// (not a settle after the first one ends).
    @Test func theTrailingLoadWaitsOutTheFloor() async {
        let clock = TestClock()
        let c = clocked(clock)
        c.request()
        await clock.advance(0.3)
        #expect(c.tick == 1)                 // began at 0.3
        c.request()                          // during the load
        await clock.advance(0.2)
        c.finishRun(generation: 1)           // ends at 0.5: the floor runs to 2.3
        await clock.advance(1.7)
        #expect(c.tick == 1)
        await clock.advance(0.11)
        #expect(c.tick == 2)
        c.finishRun(generation: 2)
        await clock.advance(5)
        #expect(c.tick == 2)                 // nothing more asked, nothing more run
    }

    /// The list appearing again (Back, a tab return) gives the same key: a request inside the window, not a restart.
    /// Another key restarts at once.
    @Test func theSameKeyIsARequestAndANewKeyARestart() async {
        let clock = TestClock()
        let c = clocked(clock)
        c.keyed("gateway|bot")
        #expect(c.tick == 1)                 // the first key signals the first load at once
        c.finishRun(generation: 1)
        c.keyed("gateway|bot")               // appears again
        await clock.advance(1)
        #expect(c.tick == 1)                 // the floor holds
        await clock.advance(1.01)
        #expect(c.tick == 2)
        c.finishRun(generation: 2)
        c.keyed("gateway|other bot")
        #expect(c.tick == 3)                 // another bot: at once
    }

    /// A held Cmd-R: the first press loads by hand, the repeats fold into one trailing load.
    @Test func aHeldKeyFoldsIntoTheWindow() async {
        let clock = TestClock()
        let c = clocked(clock)
        let g = c.beginManualFromKey()
        #expect(g == 0)
        for _ in 0 ..< 8 { #expect(c.beginManualFromKey() == nil) }
        c.finishManual(generation: 0)
        await clock.advance(2.01)
        #expect(c.tick == 1)                 // one trailing load for all the repeats
        c.finishRun(generation: 1)
        await clock.advance(0.5)
        #expect(c.beginManualFromKey() == nil)   // a press inside the window of the last load
        await clock.advance(1.51)
        #expect(c.tick == 2)                 // folded: it runs at the window's end
    }

    /// The view task watching `tick` loads once per tick: the list appearing again with the same tick doesn't load
    /// (its keyed request does, after the floor), and a tick signaled while no view watched runs on the next appear
    /// and releases the window.
    @Test func eachTickLoadsOnceAndAppearingAgainGoesThroughTheWindow() async {
        let clock = TestClock()
        let c = clocked(clock)
        #expect(!c.claim(0))                 // before any load was signaled
        c.keyed("k")
        #expect(c.claim(1))                  // the first appear runs it
        c.finishRun(generation: 1)
        #expect(!c.claim(1))                 // Back: the same tick, no load
        c.keyed("k")                         // the appearing list asks instead
        await clock.advance(1)
        #expect(c.tick == 1)
        await clock.advance(1.01)
        #expect(c.tick == 2)                 // after the floor
        #expect(c.claim(2))
        c.finishRun(generation: 2)
        await clock.advance(3)               // the list gone: a sessions.changed fires a tick nobody runs yet
        c.request()
        await clock.advance(0.31)
        #expect(c.tick == 3)
        c.request()                          // held: tick 3 is still out
        #expect(c.claim(3))                  // the list appears: tick 3 runs
        c.finishRun(generation: 3)
        await clock.advance(2.01)
        #expect(c.tick == 4)                 // and the request held meanwhile gets its trailing load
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

/// A clock the tests move by hand, for the windows of `LoadCoalescer` and `ProjectsStore`: `now` reads it, and a
/// `sleep` on it ends when `advance` passes its time (a canceled one ends at once, throwing).
@MainActor final class TestClock {
    private(set) var now = Date(timeIntervalSince1970: 1_000)
    private var sleepers: [Int: (until: Date, resume: CheckedContinuation<Void, Error>)] = [:]
    private var nextSleeper = 0

    func sleep(_ seconds: TimeInterval) async throws {
        let id = nextSleeper
        nextSleeper += 1
        let until = now.addingTimeInterval(seconds)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) }
                else if until <= now { c.resume() }
                else { sleepers[id] = (until, c) }
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.resume.resume(throwing: CancellationError()) }
        }
    }

    /// Lets the tasks waiting to start begin their sleeps at the present time, moves the clock, then wakes the
    /// sleeps that are due and lets them run.
    func advance(_ seconds: TimeInterval) async {
        await settle()
        now = now.addingTimeInterval(seconds)
        for (id, s) in sleepers where s.until <= now {
            sleepers[id] = nil
            s.resume.resume()
        }
        await settle()
    }

    func settle() async {
        for _ in 0 ..< 20 { await Task.yield() }
    }
}
