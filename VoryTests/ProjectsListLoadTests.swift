import Foundation
import Testing

@testable import VoryCore

/// How long one of the chat list's loads waits for the projects: its next load begins only when this one ends. The store
/// is `ProjectsPerBotTests`' one: "a" (selected) has p1 with c1, "b" has q1 with d1, "c" has none.
@MainActor
@Suite struct ProjectsListLoadTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests
    typealias Flag = ProjectsReadsEndTests.Flag

    private func lists(_ fake: Fake, _ bot: String) -> Int {
        fake.calls.filter { $0.method == "projects.list" && $0.profile == bot }.count
    }

    /// With nothing running it waits for the read it begins, and that paces the loads.
    @Test func withNoReadRunningALoadWaitsForItsOwn() async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate), done = Flag()
        gate.arm("projects.list", for: "a")
        let load = Task { await s.refreshForList(allBots: false); done.up = true }
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(!done.up)
        gate.open()
        await load.value
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(lists(fake, "a") == 1)
    }

    /// With one running it asks for the next and goes on, whether every bot is listed or one.
    @Test(arguments: [false, true]) func duringAReadALoadAsksForTheNextAndGoesOn(allBots: Bool) async {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate), done = Flag()
        await s.refresh()
        await clock.advance(20)
        gate.arm("projects.list", for: "a")
        s.requestRefresh()
        await clock.settle()
        #expect(gate.waiting == 1)
        let before = lists(fake, "a")
        let load = Task { await s.refreshForList(allBots: allBots); done.up = true }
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
        let single = Task { await s.refreshForList(allBots: false); one.up = true }
        let load = Task {
            await s.refreshForList(allBots: true)
            await s.refreshOthers(["a", "b", "c"])
            done.up = true
        }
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
}
