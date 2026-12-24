import Foundation
import Testing

@testable import VoryCore

/// How long one of the chat list's loads waits for the projects: its next load begins only when this one ends. And whose
/// projects it asks for, now that the list's bot needn't be the selected one. The store is `ProjectsPerBotTests`' one: "a"
/// (selected) has p1 with c1, "b" has q1 with d1, "c" has none.
@MainActor
@Suite struct ProjectsListLoadTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests
    typealias Flag = ProjectsReadsEndTests.Flag

    private func lists(_ fake: Fake, _ bot: String) -> Int {
        fake.calls.filter { $0.method == "projects.list" && $0.profile == bot }.count
    }
    private func trees(_ fake: Fake, _ bot: String) -> Int {
        fake.calls.filter { $0.method == "projects.tree" && $0.profile == bot }.count
    }

    /// With nothing running it waits for the read it begins, and that paces the loads.
    @Test func withNoReadRunningALoadWaitsForItsOwn() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate), done = Flag()
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refreshForList(["a"]); done.up = true }
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(!done.up)
        gate.open()
        await load.value
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(lists(fake, "a") == 1)
    }

    /// With one running it asks for the next and goes on, whether every bot is listed or one.
    @Test(arguments: [["a"], ["a", "b", "c"]]) func duringAReadALoadAsksForTheNextAndGoesOn(bots: [String]) async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate), done = Flag()
        await s.refresh()
        await clock.advance(20)
        gate.arm("projects.list", for: "a")
        s.requestRefresh()
        await clock.settle()
        #expect(gate.waiting == 1)
        let before = lists(fake, "a")
        let load = Task { await s.refreshForList(bots); done.up = true }
        // Twice: with every bot listed the others are read in between.
        await clock.settle()
        await clock.settle()
        #expect(done.up)
        #expect(lists(fake, "a") == before)
        gate.open()
        await load.value
        await clock.advance(3)
        #expect(lists(fake, "a") == before + 2)       // the held one, and the next, asked for and not waited for
    }

    /// The first read of all is running, with every bot listed: the other bots can't be asked for before it's known
    /// whether the gateway has projects. With one bot listed there's nothing to wait for.
    @Test func withEveryBotListedTheFirstLoadWaitsSoThatTheOthersAreRead() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate), done = Flag(), one = Flag()
        gate.arm("projects.list", for: "a")
        s.requestRefresh()
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(s.available == nil)
        let single = Task { await s.refreshForList(["a"]); one.up = true }
        await clock.settle()
        let load = Task { await s.refreshForList(["a", "b", "c"]); done.up = true }
        await clock.settle()
        #expect(one.up)
        #expect(!done.up)
        gate.open()
        await clock.advance(3)
        await single.value
        await load.value
        #expect(done.up)
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        #expect(lists(fake, "a") == 2)
    }

    // MARK: A list of a bot that isn't the selected one

    /// The selected bot is the open chat's then, and the list shows none of its projects.
    @Test func aListOfAnotherBotAsksForThatOneAlone() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        let before = lists(fake, "a")
        await s.refreshForList(["b"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
        #expect(lists(fake, "a") == before)
        #expect(lists(fake, "b") == 1)
        // Again within its window: the read is owed, and the load doesn't wait for it.
        fake.trees["b"] = PerBot.tree(["q1": []])
        await s.refreshForList(["b"])
        #expect(lists(fake, "b") == 1)
        await clock.advance(20)
        await clock.settle()
        #expect(lists(fake, "b") == 2)
        #expect(s.projectID(forSession: "d1", of: "b") == nil)
    }

    /// Nothing is known yet: whether the gateway has projects is learned from the selected bot's read.
    @Test func theFirstLoadOfAListOfAnotherBotReadsIt() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refreshForList(["b"])
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        #expect(lists(fake, "a") == 1)
    }

    /// The list is a's, and a chat of b's is opened during a's first read, which cancels the load. That read was let go
    /// before its grouping, and the list stood without a's projects until something had it load again.
    @Test func theListsBotIsReadWholeThoughAnotherIsSelectedMeanwhile() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refreshForList(["a"]) }
        await clock.settle()
        #expect(gate.waiting == 1)
        fake.selected = "b"
        load.cancel()                                 // so that the load itself doesn't ask again
        gate.open()
        await load.value
        await clock.settle()
        #expect(s.projectID(forSession: "c1", of: "a") == "p1")
        #expect(lists(fake, "a") == 1)
    }

    /// A gateway without projects can get them with an update: the selected bot's read tells, as before.
    @Test func aListOfAnotherBotStillAsksWhetherTheGatewayHasProjects() async throws {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock), old = Flag()
        let updated = try #require(s.gateway)
        s.gateway = ProjectsStore.Gateway(
            call: { method, params, profile in
                if old.up { throw RPCError(code: RPCError.methodNotFound, message: "unknown method") }
                return try await updated.call(method, params, profile)
            },
            selectedProfile: updated.selectedProfile)
        old.up = true
        await s.refreshForList(["b"])
        #expect(s.available == false)
        old.up = false
        await clock.advance(20)
        await s.refreshForList(["b"])
        #expect(s.available == true)
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
    }

    /// The same for the read that follows one under way.
    @Test func theNextReadOfTheListsBotRunsThoughAnotherIsSelectedMeanwhile() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        await s.refreshForList(["a"])
        await clock.advance(20)
        gate.arm("projects.list", for: "a")
        s.requestRefresh()
        await clock.settle()
        #expect(gate.waiting == 1)
        let before = lists(fake, "a")
        s.requestRefresh()                            // a project changed during it
        fake.selected = "b"
        gate.open()
        await clock.advance(3)
        #expect(lists(fake, "a") == before + 2)
    }

    /// Somebody waits for that next read, by no name and for a bot no list shows: it was let go, and they went on without it.
    @Test func theNextReadRunsWhileSomebodyWaitsForIt() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        gate.arm("projects.list", for: "a")
        let first = Task { await s.refresh() }
        await clock.settle()
        #expect(gate.waiting == 1)
        let second = Task { await s.refresh() }
        await clock.settle()
        fake.selected = "b"
        gate.open()
        await first.value
        await second.value
        #expect(lists(fake, "a") == 2)
        // And it got what it waited for, the grouping too.
        #expect(trees(fake, "a") == 1)
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.projectID(forSession: "c1", of: "a") == "p1")
    }

    // MARK: Without a grouping

    /// The gateway says that it has no grouping, and the list shows one bot that isn't the selected one. Its projects never
    /// showed, and a chat's Move said that they hadn't loaded yet.
    @Test func aListOfAnotherBotShowsItsProjectsWithoutAGrouping() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock), none = Flag()
        s.gateway?.call = { method, params, profile in
            let answer = try await fake.call(method, params, profile)
            if none.up, method == "projects.tree" { throw RPCError(code: RPCError.methodNotFound, message: "unknown method: projects.tree") }
            return answer
        }
        none.up = true
        await s.refresh()
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        await s.refreshForList(["b"])
        #expect(trees(fake, "b") == 1)
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        #expect(s.scope(of: "b")?.membership.isEmpty == true)
        // The grouping comes with a later read.
        none.up = false
        await clock.advance(20)
        await s.refreshForList(["b"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
        // It has none again: the projects are the new ones, and the grouping that's there stays.
        none.up = true
        fake.lists["b"] = PerBot.list([("q1", "B one"), ("q2", "B two")])
        await clock.advance(20)
        await s.refreshForList(["b"])
        #expect(s.open(for: "b")?.map(\.id) == ["q1", "q2"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
    }

    /// The grouping fails, and the gateway doesn't say that it has none: every chat of the bot would have stood under no
    /// project. The bot stays unread, and the next load asks at once.
    @Test func aGroupingThatFailsLeavesTheBotUnreadUntilTheNextLoad() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        fake.failTrees = true
        await s.refreshForList(["b"])
        #expect(trees(fake, "b") == 1)
        #expect(s.open(for: "b") == nil && !s.isRead("b"))
        fake.failTrees = false
        await s.refreshForList(["b"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
    }

    /// The load is canceled during the grouping, and the call fails with it. That isn't a gateway without one: every chat of
    /// the bot would have stood under no project.
    @Test func aCanceledReadDoesNotShowTheProjectsWithoutTheirGrouping() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        s.gateway?.call = { method, params, profile in
            await gate.pass(method, profile)
            try Task.checkCancellation()
            return try await fake.call(method, params, profile)
        }
        await s.refresh()
        gate.arm("projects.tree", for: "b")
        let load = Task { await s.refreshForList(["b"]) }
        await clock.settle()
        #expect(gate.waiting == 1)
        load.cancel()
        gate.open()
        await load.value
        #expect(s.open(for: "b") == nil)
        await s.refreshForList(["b"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
    }

    /// With every bot listed, going through several doesn't read the grouping of each.
    @Test func withEveryBotListedABotThatWasLeftIsNotReadWhole() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        await s.refreshForList(["a", "b", "c"])
        await clock.advance(20)
        gate.arm("projects.list", for: "a")
        s.requestRefresh()
        await clock.settle()
        #expect(gate.waiting == 1)
        let before = trees(fake, "a")
        fake.selected = "b"
        gate.open()
        await clock.advance(3)
        #expect(trees(fake, "a") == before)
    }
}
