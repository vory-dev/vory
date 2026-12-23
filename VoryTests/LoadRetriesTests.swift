import Foundation
import Testing

@testable import VoryCore

/// The chat list's own retries after a load some bot didn't answer (#871): a few and no more, and none once the load it
/// follows is no longer the one the list wants.
@MainActor
@Suite struct LoadRetriesTests {
    private let clock = TestClock()
    @MainActor private final class Count { var n = 0 }

    private func retries(_ waits: [TimeInterval] = [2, 5, 15]) -> LoadRetries {
        LoadRetries(waits: waits, sleep: { [clock] in try await clock.sleep($0) })
    }

    /// Plays the list's part: a task for each load the window signals, the one before it canceled, as `.task(id: tick)`
    /// does. Every load ends at once, whole or not as `whole` says.
    @MainActor private final class Page {
        let window: LoadCoalescer
        let retries: LoadRetries
        var key = "one"
        var whole = false
        /// The gateway's bots aren't known yet: a load returns without having asked for anything.
        var asksNobody = false
        private(set) var loads = 0
        private var seen = 0
        private var task: Task<Void, Never>?

        init(_ window: LoadCoalescer, _ retries: LoadRetries) { self.window = window; self.retries = retries }

        func follow() {
            guard window.tick != seen else { return }
            seen = window.tick
            let generation = seen
            task?.cancel()
            task = Task {
                loads += 1
                if !asksNobody { retries.ended(key, whole: whole) }
                window.finishRun(generation: generation)
                await retries.askAgain(for: key, unless: { false }) { window.request() }
            }
        }

        func leave() { task?.cancel() }
    }

    private func list() -> Page {
        Page(LoadCoalescer(minimumGap: 2, settle: 0.3, now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) }), retries())
    }

    /// Moves the clock a step at a time, the list following each load as it's signaled.
    private func pass(_ seconds: Double, _ page: Page) async {
        for _ in 0 ..< Int((seconds / 0.5).rounded()) {
            await clock.advance(0.5)
            page.follow()
            await clock.settle()
        }
    }

    @Test func aListThatNeverGetsItsWholeAnswerAsksThreeMoreTimesAndStops() async {
        let page = list()
        page.window.keyed("one"); page.follow()
        await clock.settle()
        #expect(page.loads == 1)
        await pass(1.5, page)
        #expect(page.loads == 1, "the first wait isn't over")
        await pass(2, page)
        #expect(page.loads == 2)
        await pass(7, page)
        #expect(page.loads == 3)
        await pass(17, page)
        #expect(page.loads == 4)
        await pass(60, page)
        #expect(page.loads == 4, "no try is left")
    }

    @Test func theLastTryIsTheLastUntilAWholeAnswer() async {
        let page = list()
        page.window.keyed("one"); page.follow()
        await pass(60, page)
        #expect(page.loads == 4)
        // A trigger's load that fails again brings no more of its own.
        page.window.request()
        await pass(60, page)
        #expect(page.loads == 5)
        // One that gets its whole answer gives the tries back.
        page.whole = true
        page.window.request()
        await pass(60, page)
        #expect(page.loads == 6)
        page.whole = false
        page.window.request()
        await pass(60, page)
        #expect(page.loads == 10)
    }

    @Test func anotherGatewayEndsTheWaitAtOnceAndStartsItsOwn() async {
        let page = list()
        page.window.keyed("one"); page.follow()
        await pass(1.5, page)
        #expect(page.loads == 1)
        page.key = "two"; page.whole = true
        page.window.keyed("two"); page.follow()
        await clock.settle()
        #expect(page.loads == 2)
        await pass(60, page)
        #expect(page.loads == 2, "the last gateway's wait asks for nothing here")
        // Its own failures have all three tries.
        page.whole = false
        page.window.request()
        await pass(60, page)
        #expect(page.loads == 6)
    }

    @Test func theListGoneEndsTheWaitAtOnce() async {
        let page = list()
        page.window.keyed("one"); page.follow()
        await pass(1.5, page)
        page.leave()
        await pass(60, page)
        #expect(page.loads == 1)
        #expect(page.window.tick == 1, "nothing was asked of the window either")
    }

    @Test func aCanceledWaitLeavesTheTryForLater() async {
        let r = retries([2])
        let asks = Count()
        r.ended("one", whole: false)
        let gone = Task { await r.askAgain(for: "one", unless: { false }) { asks.n += 1 } }
        await clock.advance(1)
        gone.cancel()
        await gone.value
        await clock.advance(60)
        #expect(asks.n == 0)
        let back = Task { await r.askAgain(for: "one", unless: { false }) { asks.n += 1 } }
        await clock.advance(2)
        await back.value
        #expect(asks.n == 1)
    }

    /// A pull doesn't cancel the wait: its load isn't the view task's.
    @Test func aWholeAnswerByHandDuringTheWaitAsksNothingMore() async {
        let r = retries()
        let asks = Count()
        r.ended("one", whole: false)
        let wait = Task { await r.askAgain(for: "one", unless: { false }) { asks.n += 1 } }
        await clock.advance(1)
        r.ended("one", whole: true)
        await clock.advance(60)
        await wait.value
        #expect(asks.n == 0)
    }

    /// The next gateway's bots aren't known yet, so its load asks nobody: it isn't the one that failed.
    @Test func aLoadThatAskedNobodyForgetsTheLastGatewaysFailure() async {
        let page = list()
        page.window.keyed("one"); page.follow()
        await pass(1.5, page)
        #expect(page.loads == 1)
        page.key = "two"; page.asksNobody = true
        page.window.keyed("two"); page.follow()
        await pass(60, page)
        #expect(page.loads == 2, "nothing has failed here")
        // Back on the first one, its failures have all three tries again.
        page.key = "one"; page.asksNobody = false
        page.window.keyed("one"); page.follow()
        await pass(60, page)
        #expect(page.loads == 6)
    }

    @Test func nothingIsAskedForWhileTheAppIsAwayAndTheTryIsLeft() async {
        let r = retries([2])
        let asks = Count(), away = Count()
        r.ended("one", whole: false)
        away.n = 1
        let out = Task { await r.askAgain(for: "one", unless: { away.n == 1 }) { asks.n += 1 } }
        await clock.advance(60)
        await out.value
        #expect(asks.n == 0)
        away.n = 0
        let back = Task { await r.askAgain(for: "one", unless: { away.n == 1 }) { asks.n += 1 } }
        await clock.advance(2)
        await back.value
        #expect(asks.n == 1)
    }

    @Test func aWholeAnswerWaitsForNothing() async {
        let r = retries()
        let asks = Count()
        r.ended("one", whole: true)
        await r.askAgain(for: "one", unless: { false }) { asks.n += 1 }
        #expect(asks.n == 0)
    }
}
