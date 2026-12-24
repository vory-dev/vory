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

/// The project store's reads through a fake gateway (`ProjectsStore.Gateway`) on a clock the test moves: a move's
/// fresh read, waiters that always end, newer reads that older ones never undo, the other bots' window, the tree
/// reads' floor and join, and the wide read for a project the usual limit cuts.
@MainActor
@Suite struct ProjectsStoreReadTests {
    /// Answers each call from what the test set, by bot ("" for the selected one, whether the call names it or not);
    /// counts the calls; holds the next `holdNext` tree calls (each answers what was set when it came in) until
    /// `release()`.
    @MainActor final class FakeGateway {
        var lists: [String: JSONValue] = [:]
        var trees: [String: JSONValue] = [:]
        /// What a wide read (any limit but the usual one) answers.
        var wideTrees: [String: JSONValue] = [:]
        var failLists = false
        var failTrees = false
        /// Only the wide reads fail.
        var failWide = false
        var holdNext = 0
        var selected: String? = "a"
        private(set) var calls: [(method: String, profile: String?, limit: Int?)] = []
        private var held: [CheckedContinuation<Void, Never>] = []

        var treeCalls: Int { calls.filter { $0.method == "projects.tree" }.count }
        var wideCalls: Int { calls.filter { $0.method == "projects.tree" && $0.limit != ProjectsStore.treeSessionLimit }.count }

        func call(_ method: String, _ params: [String: JSONValue], _ profile: String?) async throws -> JSONValue {
            var limit: Int?
            if case .number(let n)? = params["session_limit"] { limit = Int(n) }
            calls.append((method, profile, limit))
            let key = profile ?? ""
            guard method == "projects.tree" else {
                if failLists { throw HermesAPIError.transport("down") }
                let bot = profile ?? selected ?? ""
                return lists[bot] ?? (bot == selected ? lists[""] : nil) ?? ["projects": [], "active_id": nil]
            }
            let set = limit == ProjectsStore.treeSessionLimit ? trees : wideTrees
            let answer = set[key] ?? (key == selected ? set[""] : key.isEmpty ? selected.flatMap { set[$0] } : nil) ?? ["projects": []]
            if holdNext > 0 {
                holdNext -= 1
                await withCheckedContinuation { held.append($0) }
            }
            if failTrees || (failWide && limit != ProjectsStore.treeSessionLimit) { throw HermesAPIError.transport("down") }
            return answer
        }

        func release() {
            let h = held
            held = []
            for c in h { c.resume() }
        }

        var gateway: ProjectsStore.Gateway {
            ProjectsStore.Gateway(call: { try await self.call($0, $1, $2) }, selectedProfile: { self.selected })
        }
    }

    private func tree(_ nodes: [(id: String, ids: [String], count: Int?)]) -> JSONValue {
        .object(["projects": .array(nodes.map { n in
            var o: [String: JSONValue] = ["id": .string(n.id), "sessionIds": .array(n.ids.map { .string($0) })]
            if let c = n.count { o["sessionCount"] = .number(Double(c)) }
            return .object(o)
        })])
    }

    /// A store on the fake and the clock, with projects found and its first tree read done (at the clock's start).
    private func store(_ fake: FakeGateway, _ clock: TestClock) async -> ProjectsStore {
        let s = ProjectsStore()
        s.gateway = fake.gateway
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        fake.lists[""] = ["projects": [["id": "p1", "name": "One"], ["id": "p2", "name": "Two"]], "active_id": nil]
        await s.refresh()
        return s
    }

    @Test func aMoveDuringAReadWaitsForAReadThatBeganAfterIt() async {
        let clock = TestClock(), fake = FakeGateway()
        fake.trees[""] = tree([("p1", ["c1"], nil)])
        let s = await store(fake, clock)
        #expect(s.membership["c1"] == "p1")
        await clock.advance(3)
        fake.holdNext = 1
        s.requestTree()                               // a read begins, before the move: c1 in p1
        await clock.settle()
        fake.trees[""] = tree([("p2", ["c1"], nil)])  // the move, on the gateway
        let moved = Task { await s.refreshAfterMove(["c1"], to: "p2", profile: nil) }
        await clock.settle()
        fake.release()                                // the older read ends
        await moved.value
        #expect(s.membership["c1"] == "p2")           // the move's own read, not the older one
    }

    @Test func aWaiterEndsWhenTheReadFailsOrThereIsNoGateway() async {
        let clock = TestClock(), fake = FakeGateway()
        let s = await store(fake, clock)
        fake.failTrees = true
        await clock.advance(3)
        await s.refreshTreeFresh()                    // returns, though the read failed
        await ProjectsStore().refreshTreeFresh()      // returns: no gateway, no read
    }

    @Test func aFanOutBegunBeforeAMoveDoesNotUndoIt() async {
        let clock = TestClock(), fake = FakeGateway()
        let s = await store(fake, clock)
        fake.lists["b"] = ["projects": [["id": "q1", "name": "B one"], ["id": "q2", "name": "B two"]], "active_id": nil]
        fake.trees["b"] = tree([("q1", ["d1"], nil)])
        fake.holdNext = 1
        let fan = Task { await s.refreshOthers(["a", "b"]) }   // reads b, held: d1 in q1
        await clock.settle()
        fake.trees["b"] = tree([("q2", ["d1"], nil)])          // d1 moves on the gateway
        await s.refreshOneOther("b")                           // the move's own read
        #expect(s.others["b"]?.membership["d1"] == "q2")
        fake.release()                                         // the fan-out's older read ends
        await fan.value
        #expect(s.others["b"]?.membership["d1"] == "q2")
    }

    @Test func anotherSetOfBotsReadsInsideTheWindow() async {
        let clock = TestClock(), fake = FakeGateway()
        let s = await store(fake, clock)
        for p in ["b", "c"] {
            fake.lists[p] = ["projects": [["id": .string("\(p)1"), "name": "One"]], "active_id": nil]
            fake.trees[p] = tree([("\(p)1", ["\(p)-chat"], nil)])
        }
        await s.refreshOthers(["a", "b"])
        let before = fake.calls.count
        await s.refreshOthers(["a", "b"])              // the same bots inside the window: nothing now
        #expect(fake.calls.count == before)
        await s.refreshOthers(["a", "b", "c"])         // another set: at once
        #expect(fake.calls.count > before)
        #expect(s.others["c"]?.membership["c-chat"] == "c1")
        await s.refreshOthers(["a", "c"])              // b no longer asked for: what was read of it stays
        #expect(s.others["b"]?.membership["b-chat"] == "b1")
    }

    /// A wide read that fails counts as the window's try: the gateway isn't asked for it again on each tree read.
    @Test func aFailingWideReadIsTriedOncePerWindow() async {
        let clock = TestClock(), fake = FakeGateway()
        fake.trees[""] = tree([("p1", ["c1"], 3)])
        fake.failWide = true
        let s = await store(fake, clock)
        #expect(fake.wideCalls == 1)
        await clock.advance(3)
        await s.refreshTree()
        await clock.advance(3)
        await s.refreshTree()
        #expect(fake.wideCalls == 1)                  // not again on each tree read
        #expect(s.membership["c1"] == "p1")           // the usual read still shows
        await clock.advance(600)
        await s.refreshTree()
        #expect(fake.wideCalls == 2)                  // the window has passed
    }

    /// A move's rows shown at once aren't written over by a read begun before the move: the selected bot's, and
    /// another bot's.
    @Test func aReadBegunBeforeAMoveDoesNotFlickItsRowsBack() async {
        let clock = TestClock(), fake = FakeGateway()
        fake.trees[""] = tree([("p1", ["c1"], nil)])
        let s = await store(fake, clock)
        await clock.advance(3)
        fake.holdNext = 1
        s.requestTree()                               // a read begins: c1 in p1
        await clock.settle()
        s.noteMoved(["c1"], to: "p2", profile: nil)   // the move's row, at once
        fake.release()                                // the older read ends
        await clock.settle()
        #expect(s.membership["c1"] == "p2")
        fake.lists["b"] = ["projects": [["id": "q1", "name": "B one"], ["id": "q2", "name": "B two"]], "active_id": nil]
        fake.trees["b"] = tree([("q1", ["d1"], nil)])
        await s.refreshOthers(["a", "b"])
        await clock.advance(20)
        fake.holdNext = 1
        let fan = Task { await s.refreshOthers(["a", "b"]) }   // past the window: a read of b begins, d1 in q1
        await clock.settle()
        s.noteMoved(["d1"], to: "q2", profile: "b")
        fake.release()
        await fan.value
        #expect(s.others["b"]?.membership["d1"] == "q2")
    }

    @Test func theWindowIsSkippedForAnotherSetOrBot() {
        let now = Date(timeIntervalSince1970: 1_000)
        let lastFire = now.addingTimeInterval(-4)
        #expect(ProjectsStore.othersDelay(now: now, lastFire: lastFire, gap: 15, haveRows: true) == 11)
        #expect(ProjectsStore.othersDelay(now: now, lastFire: lastFire, gap: 15, haveRows: true, sameSet: false) == nil)
        #expect(ProjectsStore.othersDelay(now: now, lastFire: lastFire, gap: 15, haveRows: true, sameSelected: false) == nil)
    }

    @Test func treeReadsKeepTheFloorAndJoin() async {
        let clock = TestClock(), fake = FakeGateway()
        let s = await store(fake, clock)              // a read at 0
        let first = fake.treeCalls
        s.requestTree()                               // inside the floor: one trailing read at 2
        s.requestTree()                               // the same trailing read
        await clock.advance(1.9)
        #expect(fake.treeCalls == first)
        await clock.advance(0.2)
        #expect(fake.treeCalls == first + 1)
        fake.holdNext = 1
        await clock.advance(3)
        s.requestTree()                               // a read begins (held)
        await clock.advance(0.1)
        s.requestTree()                               // 0.1 s after it began: a trailing read, never a join
        fake.release()
        await clock.settle()
        await clock.advance(3)
        #expect(fake.treeCalls == first + 3)
    }

    @Test func aCutProjectGetsOneWideReadPerWindowAndAMoveOutStaysOut() async {
        let clock = TestClock(), fake = FakeGateway()
        fake.trees[""] = tree([("p1", ["c1"], 3)])                    // the gateway holds 3; the usual read sent 1
        fake.wideTrees[""] = tree([("p1", ["c1", "c2", "c3"], 3)])
        let s = await store(fake, clock)
        #expect(fake.wideCalls == 1)
        #expect(s.membership["c3"] == "p1")
        await clock.advance(3)
        await s.refreshTree()                                         // inside the window: the kept members stay
        #expect(fake.wideCalls == 1)
        #expect(s.membership["c3"] == "p1")
        fake.trees[""] = tree([("p1", ["c1"], 2)])                    // c3 moves out of p1 on the gateway
        fake.wideTrees[""] = tree([("p1", ["c1", "c2"], 2)])
        await s.refreshAfterMove(["c3"], to: nil, profile: nil)
        #expect(s.membership["c3"] == nil)                            // not brought back by the kept members
        #expect(s.membership["c2"] == "p1")
        await clock.advance(601)
        await s.refreshTree()
        #expect(fake.wideCalls == 2)                                  // the window has passed
        #expect(s.membership["c3"] == nil)
    }
}
