import Foundation
import Observation
import Testing

@testable import Vory
@testable import VoryCore

/// A bot's projects never stay on "Loading": whoever goes away takes nobody else's read along, a read that fails says so,
/// and a bot that was let go is asked nothing more. The store is `ProjectsPerBotTests`' one: "a" (selected) has p1 with
/// c1, "b" has q1 with d1, "c" has none.
@MainActor
@Suite struct ProjectsReadsEndTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests

    @MainActor final class Flag { var up = false }

    /// The store on a gateway whose calls fail when the task that made them is canceled, as the socket's do.
    private func store(_ fake: Fake, _ clock: TestClock, _ gate: PerBot.Gate = PerBot.Gate()) -> ProjectsStore {
        let s = PerBot.store(fake, clock, gate)
        s.gateway?.call = { method, params, profile in
            await gate.pass(method, profile)
            try Task.checkCancellation()
            let answer = try await fake.call(method, params, profile)
            try Task.checkCancellation()
            return answer
        }
        return s
    }

    /// Every bot read, "a" selected, past every floor.
    private func readStore(_ fake: Fake, _ clock: TestClock, _ gate: PerBot.Gate = PerBot.Gate()) async -> ProjectsStore {
        let s = store(fake, clock, gate)
        await s.refresh()
        await s.refreshOthers(["a", "b", "c"])
        await clock.advance(20)
        s.gateway?.allowMove = { id, _, _ in id }
        return s
    }

    private func calls(_ fake: Fake, _ method: String, _ bot: String?) -> Int {
        fake.calls.filter { $0.method == method && $0.profile == bot }.count
    }

    // MARK: Whoever asked first goes away

    /// Two ask, the first one's load is canceled: the second one's read went with it, and nobody asked again.
    @Test func aReadSomebodyElseAskedForOutlivesTheFirstAsker() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let first = Task { await s.refresh() }
        await clock.settle()
        #expect(gate.waiting == 1)
        let second = Task { await s.refresh() }
        await clock.settle()
        first.cancel()
        await clock.settle()
        gate.open()
        await first.value
        await second.value
        await clock.settle()
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.membership == ["c1": "p1"])
    }

    /// The first asker alone, and it goes: the bot is read all the same.
    @Test func aReadOutlivesTheOnlyAsker() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refresh() }
        await clock.settle()
        load.cancel()
        await clock.settle()
        gate.open()
        await load.value
        await clock.settle()
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
    }

    /// What the running read brings may be from before the asking.
    @Test func whoeverAsksDuringAReadWaitsForTheNext() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate), done = Flag()
        gate.arm("projects.list", for: "a")
        let first = Task { await s.refresh() }
        await clock.settle()
        let second = Task { await s.refresh(); done.up = true }
        await clock.settle()
        #expect(!done.up)
        gate.open()
        await first.value
        await second.value
        #expect(done.up)
        #expect(calls(fake, "projects.list", "a") == 2)
    }

    /// It can stop waiting without ending the read.
    @Test func whoeverWaitsCanGoAtOnce() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate), done = Flag()
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refresh(); done.up = true }
        await clock.settle()
        #expect(!done.up)
        load.cancel()
        await clock.settle()
        #expect(done.up)
        gate.open()
        await clock.settle()
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
    }

    /// A project renamed while its bot is being read: that read can have the old name.
    @Test func aChangeWaitsForAReadThatBeganAfterIt() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate), done = Flag()
        let p1 = try #require(s.project(id: "p1"))
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refresh() }
        await clock.settle()
        let rename = Task { try? await s.rename(p1, to: "Renamed"); done.up = true }
        await clock.settle()
        #expect(calls(fake, "projects.update", "a") == 1)
        #expect(!done.up)
        fake.lists["a"] = PerBot.list([("p1", "Renamed")])
        gate.open()
        await clock.advance(3)
        await clock.advance(3)
        await load.value
        await rename.value
        #expect(done.up)
        #expect(s.project(id: "p1")?.name == "Renamed")
        #expect(calls(fake, "projects.list", "a") == 3)   // the store's first, the load's, and the change's own
    }

    /// The same among the other bots: the second list has one bot more, and the first one's load is canceled.
    @Test func theOtherBotsSomebodyElseAskedForAreReadToo() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        await s.refresh()
        gate.arm("projects.list", for: "b")
        let first = Task { await s.refreshOthers(["a", "b"]) }
        await clock.settle()
        #expect(gate.waiting == 1)
        let second = Task { await s.refreshOthers(["a", "b", "c"]) }
        await clock.settle()
        first.cancel()
        gate.open()
        await first.value
        await second.value
        await clock.settle()
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        #expect(s.open(for: "c")?.isEmpty == true)
    }

    // MARK: A read that fails

    /// The grouping can't be had, and the load that asked is gone by the time that's known.
    @Test func withoutAGroupingTheProjectsShowThoughTheAskerIsGone() async {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        fake.failTrees = true
        fake.holdNext = 1
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(fake.treeCalls == 1)
        load.cancel()
        await load.value
        #expect(s.open(for: "a") == nil)
        fake.release()
        await clock.settle()
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.membership.isEmpty)
    }

    /// Why, in the gateway's words, and of that bot alone.
    @Test func aFirstReadThatFailsIsSaidWithItsBot() async {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        fake.failLists = true
        await s.refresh()
        #expect(s.open(for: nil) == nil)
        #expect(s.lastError == "down")
        fake.failLists = false
        fake.selected = "b"
        #expect(s.lastError == nil)                   // b's read hasn't failed
        await s.refresh()
        #expect(s.lastError == nil)
        #expect(s.open(for: nil)?.map(\.id) == ["q1"])
        fake.selected = "a"
        #expect(s.lastError == "down")                // still a's
        await s.refresh()                             // Try Again
        #expect(s.lastError == nil)
        #expect(s.open(for: nil)?.map(\.id) == ["p1"])
    }

    @Test func aFirstReadThatFailsIsSaidThoughTheAskerIsGone() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refresh() }
        await clock.settle()
        load.cancel()
        fake.failLists = true
        gate.open()
        await load.value
        await clock.settle()
        #expect(s.lastError == "down")
    }

    // MARK: A bot let go during a read

    /// The gateway no longer has c while b is read: c was asked for and shown again.
    @Test func aBotLetGoDuringTheRoundIsNotRead() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        await s.refresh()
        gate.arm("projects.list", for: "b")
        let round = Task { await s.refreshOthers(["a", "b", "c"]) }
        await clock.settle()
        #expect(gate.waiting == 1)
        s.keepOnly(["a", "b"])
        gate.open()
        await round.value
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        #expect(calls(fake, "projects.list", "c") == 0)
        #expect(s.open(for: "c") == nil)
    }

    /// b goes while its projects are on their way: its grouping isn't asked for.
    @Test func aBotLetGoDuringItsReadIsAskedNothingMore() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate)
        let q1 = try #require(s.project(id: "q1", of: "b"))
        gate.arm("projects.list", for: "b")
        let rename = Task { try? await s.rename(q1, to: "Renamed", profile: "b") }
        await clock.settle()
        #expect(gate.waiting == 1)
        let before = calls(fake, "projects.tree", "b")
        s.keepOnly(["a", "c"])
        gate.open()
        await clock.settle()
        await clock.advance(3)
        await rename.value
        #expect(calls(fake, "projects.tree", "b") == before)
        #expect(s.open(for: "b") == nil)
    }

    /// Whoever waits for a read of it goes on, before that read's answer: its grouping held, then its projects.
    @Test func whoeverWaitsForABotThatIsLetGoGoesOn() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate), done = Flag()
        fake.selected = "b"
        fake.holdNext = 1
        let trees = fake.treeCalls
        let load = Task { await s.refresh(); done.up = true }
        await clock.settle()
        #expect(fake.treeCalls == trees + 1)
        #expect(!done.up)
        fake.selected = "a"
        s.keepOnly(["a", "c"])
        await clock.settle()
        #expect(done.up)
        fake.release()
        await load.value

        done.up = false
        fake.selected = "c"
        gate.arm("projects.list", for: "c")
        let next = Task { await s.refresh(); done.up = true }
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(!done.up)
        fake.selected = "a"
        s.keepOnly(["a"])
        await clock.settle()
        #expect(done.up)
        gate.open()
        await next.value
        #expect(s.open(for: "c") == nil)
    }

    // MARK: A gateway that names no bots

    /// Its chats say "default" all the same: the row the list makes for an open chat, and the chat's own menu.
    @Test func aChatThatSaysDefaultIsInThePlaceWithoutAName() async throws {
        let connections = ConnectionStore(defaults: try #require(UserDefaults(suiteName: "dev.vory.tests.projects." + UUID().uuidString)), connections: [])
        let rt = GatewayRuntime(connection: GatewayConnection(name: "No names", gateway: try GatewayURL.normalize("http://nameless.test"), authMode: .sessionToken),
                                store: connections)
        let chat = ChatSession(runtime: rt, storedID: "x1", title: "Open")
        let row = StoredSession(id: "x1", title: "Open", profile: chat.profileName)
        try #require(row.profile == "default")

        let fake = Fake(), clock = TestClock(), s = rt.projects
        fake.selected = nil
        fake.lists[""] = PerBot.list([("n1", "No name"), ("n2", "Another")])
        fake.trees[""] = PerBot.tree(["n1": ["x1"]])
        s.gateway = fake.gateway
        s.gateway?.allowMove = { id, _, _ in id }
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        await s.refresh()
        s.keepOnly([])
        #expect(s.project(forSession: row.id, of: row.profile)?.name == "No name")
        #expect(s.open(for: chat.profileName)?.map(\.id) == ["n1", "n2"])

        // Moved from its menu: with no name on the call either.
        await clock.advance(3)
        fake.trees[""] = PerBot.tree(["n2": ["x1"]])
        let two = try #require(s.project(id: "n2"))
        #expect(await ProjectMover.move([row], to: two, runtime: rt) == nil)
        #expect(fake.calls.filter { $0.method == "session.workspace.move" }.map(\.profile) == [nil])
        #expect(s.project(forSession: row.id, of: row.profile)?.name == "Another")
    }

    /// Before the gateway answered for its bots, a name is still a name.
    @Test func aNameIsNobodysUntilTheGatewayNamedNone() async {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        fake.selected = nil
        fake.lists[""] = PerBot.list([("n1", "No name")])
        await s.refresh()
        #expect(s.open(for: "a") == nil)
        s.keepOnly([])
        #expect(s.open(for: "a")?.map(\.id) == ["n1"])
        s.keepOnly(["a"])
        #expect(s.open(for: "a") == nil)
    }

    /// What was read before a bot was selected is nobody's, and goes once one is.
    @Test func thePlaceWithoutANameGoesOnceABotIsSelected() async {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        fake.selected = nil
        fake.lists[""] = PerBot.list([("n1", "No name")])
        await s.refresh()
        #expect(s.projects.map(\.id) == ["n1"])
        fake.selected = "a"
        s.keepOnly(["a", "b"])
        fake.selected = nil
        #expect(s.open(for: nil) == nil)
    }

    // MARK: What a read costs, and what it may write

    /// Through a to b before a has answered: a's grouping isn't asked for.
    @Test func goingThroughABotDoesNotAskForItsGrouping() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refresh() }
        await clock.settle()
        fake.selected = "b"
        gate.open()
        await load.value
        await s.refresh()
        #expect(calls(fake, "projects.tree", "a") == 0)
        #expect(calls(fake, "projects.tree", "b") == 1)
        #expect(s.membership == ["d1": "q1"])
    }

    /// The grouping from a moment before the change was taken as the answer after it.
    @Test func aChangeIsNotAnsweredByTheGroupingFromBeforeIt() async throws {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        await s.refresh()
        await clock.advance(0.1)                      // inside `treeShare`
        let p1 = try #require(s.project(id: "p1"))
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2"]])
        let change = Task { try? await s.archive(p1, restore: true) }
        await clock.advance(3)
        await change.value
        #expect(s.membership == ["c1": "p1", "c2": "p1"])
    }

    private func cutTree(_ ids: [String], of count: Int) -> JSONValue {
        .object(["projects": .array([.object(["id": .string("p1"), "sessionIds": .array(ids.map { .string($0) }), "sessionCount": .number(Double(count))])])])
    }

    /// c3 leaves p1 while a wide read from before is on its way: what that one found put it back, for ten minutes.
    @Test func aWideReadFromBeforeAMoveLeavesNothingBehind() async {
        let clock = TestClock(), fake = Fake(), s = store(fake, clock)
        fake.trees["a"] = cutTree(["c1"], of: 3)
        fake.wideTrees["a"] = cutTree(["c1", "c2", "c3"], of: 3)
        fake.holdNext = 1
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(fake.treeCalls == 1)                  // the usual read, held
        fake.holdNext = 1
        fake.release()
        await clock.settle()
        #expect(fake.wideCalls == 1)                  // the wide one, held, with c3 in p1
        fake.trees["a"] = cutTree(["c1"], of: 2)
        fake.wideTrees["a"] = cutTree(["c1", "c2"], of: 2)
        s.noteMoved(["c3"], to: nil, profile: "a")
        let move = Task { await s.refreshAfterMove(["c3"], to: nil, profile: "a") }
        await clock.settle()
        fake.release()
        await clock.advance(3)
        await move.value
        await load.value
        #expect(s.membership["c1"] == "p1")
        #expect(s.membership["c2"] == "p1")
        #expect(s.membership["c3"] == nil)
    }

    /// A list load canceled before it came to the other bots read nobody, and the next one waited out its window.
    @Test func aCanceledLoadDoesNotUseUpTheOthersWindow() async {
        let clock = TestClock(), fake = Fake(), s = await readStore(fake, clock)
        let before = calls(fake, "projects.list", "b")
        let canceled = Task { await s.refreshOthers(["a", "b", "c"]) }
        canceled.cancel()
        await canceled.value
        #expect(calls(fake, "projects.list", "b") == before)
        await s.refreshOthers(["a", "b", "c"])
        #expect(calls(fake, "projects.list", "b") == before + 1)
    }

    /// Counts the writes a view of every bot's projects would be drawn again for.
    @MainActor final class Writes {
        private(set) var count = 0
        func watch(_ s: ProjectsStore) {
            withObservationTracking {
                _ = s.projects
                _ = s.others
            } onChange: {
                MainActor.assumeIsolated { self.count += 1; self.watch(s) }
            }
        }
    }

    @Test func severalBotsAreLetGoInOneWrite() async {
        let s = await readStore(Fake(), TestClock()), writes = Writes()
        s.keepOnly(["a", "b", "c"])
        writes.watch(s)
        s.keepOnly(["a", "b", "c"])                   // nobody goes: no write
        #expect(writes.count == 0)
        s.keepOnly(["a"])
        #expect(writes.count == 1)
        #expect(s.others.isEmpty)
    }
}
