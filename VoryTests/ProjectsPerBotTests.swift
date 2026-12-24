import Foundation
import Testing

@testable import VoryCore

/// Every bot's projects stand under its own name, whichever bot is selected and in whatever order the answers come
/// (#995). These ask only what the store could be asked before it kept them that way, so they can run against that one
/// too: where a chat was grouped by another bot's projects, they fail there.
@MainActor
@Suite struct ProjectsPerBotTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway

    /// Holds the calls of one method and one bot ("" for a call without a name) until `open()`.
    @MainActor final class Gate {
        var method = "", profile = "", armed = false
        private(set) var waiting = 0
        private var held: [CheckedContinuation<Void, Never>] = []
        func arm(_ method: String, for profile: String) { self.method = method; self.profile = profile; armed = true }
        func pass(_ method: String, _ profile: String?) async {
            guard armed, method == self.method, (profile ?? "") == self.profile else { return }
            waiting += 1
            await withCheckedContinuation { held.append($0) }
        }
        func open() {
            armed = false
            let h = held
            held = []
            for c in h { c.resume() }
        }
    }

    static func list(_ rows: [(id: String, name: String)]) -> JSONValue {
        .object(["projects": .array(rows.map { .object(["id": .string($0.id), "name": .string($0.name), "primary_path": .string("/srv/\($0.id)")]) }),
                 "active_id": rows.first.map { JSONValue.string($0.id) } ?? .null])
    }
    static func tree(_ nodes: [String: [String]]) -> JSONValue {
        .object(["projects": .array(nodes.sorted { $0.key < $1.key }.map { id, chats in
            .object(["id": .string(id), "sessionIds": .array(chats.map { .string($0) })])
        })])
    }

    /// Bot "a" has project p1 with chat c1, "b" has q1 with d1, "c" none. "a" is selected; nothing is read yet.
    static func store(_ fake: Fake, _ clock: TestClock, _ gate: Gate = Gate()) -> ProjectsStore {
        let s = ProjectsStore()
        s.gateway = ProjectsStore.Gateway(
            call: { method, params, profile in
                await gate.pass(method, profile)
                return try await fake.call(method, params, profile)
            },
            selectedProfile: { fake.selected })
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        fake.lists = ["a": list([("p1", "A one")]), "b": list([("q1", "B one")]), "c": list([])]
        fake.trees = ["a": tree(["p1": ["c1"]]), "b": tree(["q1": ["d1"]]), "c": tree([:])]
        return s
    }

    private func listCalls(_ fake: Fake) -> Int { fake.calls.filter { $0.method == "projects.list" }.count }

    // MARK: A quick switch

    /// The read of a's grouping a moment ago was taken as the answer for b, so b's chats were grouped by a's projects.
    @Test func aBotSelectedRightAfterAnotherGetsItsOwnGrouping() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        await s.refresh()
        #expect(s.membership == ["c1": "p1"])
        #expect(fake.treeCalls == 1)
        await clock.advance(0.2)
        fake.selected = "b"
        await s.refresh()
        #expect(fake.treeCalls == 2)
        // By name: the fake answers a call without one for the selected bot, so what it brought would look right.
        #expect(fake.calls.filter { $0.method == "projects.tree" }.map(\.profile) == ["a", "b"])
        #expect(s.projects.map(\.id) == ["q1"])
        #expect(s.membership == ["d1": "q1"])
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
    }

    /// Before b has answered, nothing of a's stands in for it.
    @Test func whileTheNewBotLoadsNothingOfTheLastOneIsShownAsItsOwn() async {
        let clock = TestClock(), fake = Fake(), gate = Gate(), s = Self.store(fake, clock, gate)
        await s.refresh()
        await clock.advance(3)
        gate.arm("projects.list", for: "b")
        fake.selected = "b"
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(s.projects.isEmpty)
        #expect(s.activeID == nil)
        #expect(s.membership.isEmpty)
        #expect(s.open(for: nil) == nil)
        gate.open()
        await load.value
        #expect(s.activeID == "q1")
        #expect(s.membership == ["d1": "q1"])
    }

    /// a's grouping is still on its way when b is selected: b doesn't wait for it, and it lands with a.
    @Test func aLateGroupingLandsWithItsOwnBot() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        await s.refresh()
        await clock.advance(3)
        fake.trees["a"] = Self.tree(["p1": ["c1", "c2"]])
        fake.holdNext = 1
        s.requestTree()                               // a's read begins (held)
        await clock.settle()
        #expect(fake.treeCalls == 2)
        fake.selected = "b"
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(s.membership == ["d1": "q1"])
        fake.release()
        await load.value
        await clock.settle()
        #expect(s.membership == ["d1": "q1"])
        #expect(s.others["a"]?.membership == ["c1": "p1", "c2": "p1"])
    }

    // MARK: All bots

    /// Selecting a again took its place among the others away before its own answer was there.
    @Test func aBotSelectedAgainIsNeverWithoutItsProjects() async {
        let clock = TestClock(), fake = Fake(), gate = Gate(), s = Self.store(fake, clock, gate)
        fake.selected = "b"
        await s.refresh()
        await s.refreshOthers(["a", "b"])
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        await clock.advance(3)
        gate.arm("projects.list", for: "a")
        fake.selected = "a"
        #expect(s.membership == ["c1": "p1"])
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(gate.waiting == 1)
        await s.refreshOthers(["a", "b"])
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.membership == ["c1": "p1"])
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        gate.open()
        await load.value
        #expect(s.membership == ["c1": "p1"])
    }

    /// The list narrowed to a project of a's still finds it once b was selected and read.
    @Test func aProjectIsStillFoundAfterAnotherBotWasRead() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        await s.refresh()
        await clock.advance(3)
        fake.selected = "b"
        await s.refresh()
        #expect(s.open(for: "a")?.first { $0.id == "p1" }?.name == "A one")
        #expect(s.open(for: "b")?.map(\.name) == ["B one"])
    }

    // MARK: The requests, as many as before

    @Test func theRequestsAreAsManyAsBefore() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        await s.refresh()                             // a list and a tree
        await clock.advance(3)
        s.requestTree()                               // a change, and the load it sets off: one of each
        await s.refresh()
        await clock.advance(3)
        fake.selected = "b"
        await s.refresh()                             // another bot: one of each
        await s.refreshOthers(["a", "b", "c"])        // the two others: two of each
        await s.refreshOthers(["a", "b", "c"])        // inside the window: none
        #expect(listCalls(fake) == 5)
        #expect(fake.treeCalls == 5)
    }

    /// A trailing read is let go with the bot it was for: it was the new bot's read before, and that one has its own now.
    @Test func aTrailingReadOfTheLastBotIsNotOneMore() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        await s.refresh()                             // a tree at 0
        await clock.advance(1.1)
        s.requestTree()                               // a trailing one for 2
        fake.selected = "b"
        let load = Task { await s.refresh() }
        await clock.advance(4)
        await load.value
        #expect(fake.treeCalls == 2)
        #expect(s.membership == ["d1": "q1"])
    }

    // MARK: A gateway without the grouping

    @Test func withoutAGroupingTheSelectedBotsProjectsStillShow() async {
        let clock = TestClock(), fake = Fake(), s = Self.store(fake, clock)
        fake.failTrees = true
        await s.refresh()
        #expect(s.projects.map(\.id) == ["p1"])
        #expect(s.membership.isEmpty)
    }
}
