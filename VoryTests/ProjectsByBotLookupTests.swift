import Foundation
import Observation
import Testing

@testable import VoryCore

/// Looking up and changing projects by the bot's name, and when a bot's place is let go. The store is
/// `ProjectsPerBotTests`' one: "a" (selected) has p1 with c1, "b" has q1 with d1, "c" has none.
@MainActor
@Suite struct ProjectsByBotLookupTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests

    /// Every bot read, "a" selected.
    private func readStore(_ fake: Fake, _ clock: TestClock, _ gate: PerBot.Gate = PerBot.Gate()) async -> ProjectsStore {
        let s = PerBot.store(fake, clock, gate)
        await s.refresh()
        await s.refreshOthers(["a", "b", "c"])
        await clock.advance(3)
        s.gateway?.allowMove = { id, _, _ in id }
        return s
    }

    // MARK: Whose project

    /// The row and the menu of another bot's chat keep its project's name.
    @Test func anotherBotsChatKeepsItsProjectsName() async {
        let s = await readStore(Fake(), TestClock())
        #expect(s.project(forSession: "d1", of: "b")?.name == "B one")
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
        #expect(s.project(forSession: "c1", of: "a")?.name == "A one")
        // No name: the selected bot's.
        #expect(s.project(forSession: "c1", of: nil)?.name == "A one")
        #expect(s.project(forSession: "c1", of: "")?.name == "A one")
        #expect(s.project(forSession: "d1", of: nil) == nil)
    }

    @Test func aChatTwoBotsShareIsFiledByEachForItself() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        fake.trees = ["a": PerBot.tree(["p1": ["shared"]]), "b": PerBot.tree(["q1": ["shared"]]), "c": PerBot.tree([:])]
        await s.refresh()
        await s.refreshOthers(["a", "b", "c"])
        #expect(s.project(forSession: "shared", of: "a")?.name == "A one")
        #expect(s.project(forSession: "shared", of: "b")?.name == "B one")
        #expect(s.project(forSession: "shared", of: "c") == nil)
    }

    @Test func theSameIDOnTwoBotsIsTwoProjects() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        fake.lists["b"] = PerBot.list([("p1", "B's own")])
        fake.trees["b"] = PerBot.tree(["p1": ["d1"]])
        await s.refresh()
        await s.refreshOthers(["a", "b"])
        #expect(s.project(id: "p1")?.name == "A one")
        #expect(s.project(id: "p1", of: "b")?.name == "B's own")
        #expect(s.project(forSession: "d1", of: "b")?.name == "B's own")
    }

    // MARK: Reading

    /// A bot's projects without its grouping would show every chat of it as being in none.
    @Test func aBotReadForTheFirstTimeShowsWithItsGrouping() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        fake.holdNext = 1
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(fake.treeCalls == 1)
        #expect(s.available == true)
        #expect(s.open(for: "a") == nil)
        fake.release()
        await load.value
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.membership == ["c1": "p1"])
    }

    /// A change is announced while b is selected and doesn't say whose it is: a's read from before it isn't shared.
    @Test func aChangeAnnouncedMeanwhileIsNotMissedByTheOtherBot() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()                             // a's tree at 0
        await clock.advance(0.1)
        fake.selected = "b"
        await s.refresh()
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2"]])
        s.requestTree()
        fake.selected = "a"
        await clock.advance(0.1)                      // inside `treeShare`
        let load = Task { await s.refresh() }
        await clock.advance(3)
        await load.value
        #expect(s.membership == ["c1": "p1", "c2": "p1"])
    }

    /// Whether a view that shows every bot's projects would have been drawn again since `watch`.
    @MainActor final class Redraw {
        private(set) var due = false
        func watch(_ s: ProjectsStore) {
            due = false
            withObservationTracking {
                _ = s.projects
                _ = s.membership
                _ = s.activeID
                _ = s.others
                _ = s.available
                _ = s.lastError
            } onChange: {
                MainActor.assumeIsolated { self.due = true }
            }
        }
    }

    /// With every bot in one list each round reads each of them, and mostly nothing has changed.
    @Test func theSameAnswerAgainRedrawsNothing() async {
        let clock = TestClock(), fake = Fake(), s = await readStore(fake, clock), redraw = Redraw()
        await clock.advance(20)                       // past the others' window
        let before = fake.calls.count
        redraw.watch(s)
        await s.refresh()
        await s.refreshOthers(["a", "b", "c"])
        #expect(fake.calls.count == before + 6)       // each bot was asked for both again
        #expect(!redraw.due)
        await clock.advance(20)
        fake.trees["b"] = PerBot.tree(["q1": ["d1", "d2"]])
        await s.refresh()
        #expect(!redraw.due)
        await s.refreshOthers(["a", "b", "c"])
        #expect(redraw.due)
        #expect(s.projectID(forSession: "d2", of: "b") == "q1")
    }

    // MARK: Moving a chat

    /// The chat went out of its project where no bot has a name, and a bot that has the same chat in a project of its
    /// own is selected meanwhile: that bot's project says nothing about the move.
    @Test func aMoveOutIsCheckedInThePlaceItBeganWith() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = PerBot.store(fake, clock, gate)
        s.gateway?.allowMove = { id, _, _ in id }
        fake.selected = nil
        // The bot's own folder comes with every answer; only `config.get` reads it.
        fake.lists[""] = ["projects": [["id": "n1", "name": "No name", "primary_path": "/srv/n1"]], "active_id": nil, "cwd": "/srv"]
        fake.trees[""] = PerBot.tree(["n1": ["shared"]])
        fake.trees["a"] = PerBot.tree(["p1": ["shared"]])
        await s.refresh()
        await s.refreshOthers(["a"])
        #expect(s.project(forSession: "shared", of: nil)?.name == "No name")
        gate.arm("session.workspace.move", for: "")
        let move = Task { try await s.move(["shared"], to: nil, profile: nil) }
        await clock.settle()
        #expect(gate.waiting == 1)
        fake.selected = "a"
        fake.trees[""] = PerBot.tree(["n1": []])
        gate.open()
        #expect(try await move.value.moved == ["shared"])
        #expect(s.project(forSession: "shared", of: nil)?.name == "A one")
    }

    /// Whom the store asked about, and what it's told.
    @MainActor final class Asked {
        private(set) var chats: [String] = []
        private(set) var bots: [String?] = []
        /// What was asked and sent, in order.
        private(set) var log: [String] = []
        var answer: (_ id: String) throws -> Void = { _ in }
        /// The id a chat goes under now, where that isn't the tapped one.
        var ids: [String: String] = [:]
        func allow(_ id: String, _ bot: String?) throws -> String {
            chats.append(id)
            bots.append(bot)
            log.append("ask \(id)")
            try answer(id)
            return ids[id] ?? id
        }
        /// Has what a move sends in `log`, too.
        func follow(_ s: ProjectsStore) {
            guard let call = s.gateway?.call else { return }
            s.gateway?.call = { method, params, bot in
                if method == "config.get" { self.log.append("folder") }
                if method == "session.workspace.move" { self.log.append("move \(params["session_key"]?.stringValue ?? "-")") }
                return try await call(method, params, bot)
            }
        }
    }

    private func refusal(_ work: () async throws -> Void) async -> BotChats.Refusal? {
        do { try await work(); return nil } catch { return error as? BotChats.Refusal }
    }

    @Test func aBotChatStaysAndTheOthersGo() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.answer = { if $0 == "c1" { throw BotChats.Refusal.botChat(.move) } }
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2", "c3"]])
        let one = try #require(s.project(id: "p1", of: "a"))
        let done = try await s.move(["c2", "c1", "c3"], to: one)
        #expect(done.moved == ["c2", "c3"])
        #expect(done.stayed == ["c1"])
        #expect(asked.chats == ["c2", "c1", "c3", "c2", "c3"])
        #expect(asked.bots.allSatisfy { $0 == "a" })
        #expect(fake.calls.filter { $0.method == "session.workspace.move" }.count == 2)
        #expect(s.projectID(forSession: "c3", of: "a") == "p1")
    }

    @Test func aBotChatAloneSendsNothing() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.answer = { _ in throw BotChats.Refusal.botChat(.move) }
        let before = fake.calls.count
        let done = try await s.move(["c1"], to: nil)
        #expect(done.moved.isEmpty)
        #expect(done.stayed == ["c1"])
        #expect(fake.calls.count == before)           // the bot's folder wasn't asked for either
        #expect(s.projectID(forSession: "c1", of: "a") == "p1")
    }

    /// One chat may go and the next can't be checked: neither goes.
    @Test func noChatGoesWhileOneCannotBeChecked() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.answer = { if $0 == "c2" { throw BotChats.Refusal.unchecked } }
        let before = fake.calls.count
        #expect(await refusal { try await s.move(["c1", "c2"], to: nil) } == .unchecked)
        #expect(asked.chats == ["c1", "c2"])
        #expect(fake.calls.count == before)
        #expect(s.projectID(forSession: "c1", of: "a") == "p1")
    }

    /// The folder's answer and the other chats' moves take their time, so each is asked about again right before it goes.
    @Test func eachIsAskedAboutAgainRightBeforeItGoes() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.follow(s)
        // The bot's own folder comes with every answer; only `config.get` reads it.
        fake.lists["a"] = ["projects": [["id": "p1", "name": "A one", "primary_path": "/srv/p1"]], "active_id": nil, "cwd": "/srv"]
        fake.trees["a"] = PerBot.tree(["p1": []])
        #expect(try await s.move(["c1", "c2"], to: nil).moved == ["c1", "c2"])
        #expect(asked.log == ["ask c1", "ask c2", "folder", "ask c1", "move c1", "ask c2", "move c2"])
        #expect(asked.bots.allSatisfy { $0 == "a" })
    }

    /// A chat has another id by now, and goes under that one. A list from before still has it under the tapped one, so it shows
    /// under both until the bot is read again.
    @Test func aMoveGoesUnderTheIDTheChatHasNow() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.follow(s)
        fake.lists["a"] = PerBot.list([("p1", "A one"), ("p2", "A two")])
        await s.refresh()
        await clock.advance(3)
        let two = try #require(s.project(id: "p2", of: "a"))
        asked.ids = ["c1": "c9"]
        fake.trees["a"] = PerBot.tree(["p2": ["c9"]])
        gate.arm("projects.tree", for: "a")
        let move = Task { try await s.move(["c1"], to: two) }
        await clock.settle()
        #expect(gate.waiting == 1)
        #expect(asked.log == ["ask c1", "ask c1", "move c9"])
        #expect(s.projectID(forSession: "c1", of: "a") == "p2" && s.projectID(forSession: "c9", of: "a") == "p2")
        gate.open()
        #expect(try await move.value.moved == ["c1"])
        #expect(s.projectID(forSession: "c1", of: "a") == nil && s.projectID(forSession: "c9", of: "a") == "p2")
    }

    /// The project's chats are more than one read brings, and the chat is among those kept from the wide read: under the tapped id
    /// it isn't put back into the project it left.
    @Test func aChatWithANewIDIsNotKeptWhereItWas() async throws {
        let clock = TestClock(), fake = Fake(), s = await readStore(fake, clock), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        fake.lists["a"] = ["projects": [["id": "p1", "name": "A one", "primary_path": "/srv/p1"]], "active_id": nil, "cwd": "/srv"]
        fake.trees["a"] = ["projects": [["id": "p1", "sessionIds": ["c2"], "sessionCount": 3]]]
        fake.wideTrees["a"] = ["projects": [["id": "p1", "sessionIds": ["c1", "c2", "c3"], "sessionCount": 3]]]
        await s.refresh()
        await clock.advance(3)
        try #require(s.projectID(forSession: "c1", of: "a") == "p1")
        asked.ids = ["c1": "c9"]
        fake.trees["a"] = ["projects": [["id": "p1", "sessionIds": ["c2"], "sessionCount": 2]]]
        #expect(try await s.move(["c1"], to: nil).moved == ["c1"])
        #expect(s.projectID(forSession: "c1", of: "a") == nil && s.projectID(forSession: "c9", of: "a") == nil)
        #expect(s.projectID(forSession: "c3", of: "a") == "p1", "the kept ones are gone, so this shows nothing")
    }

    /// It became the Bot Chat after the first yes: it stays, and the other goes.
    @Test func aChatThatBecameTheBotChatSinceStays() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.follow(s)
        asked.answer = { if $0 == "c2", asked.chats.count > 2 { throw BotChats.Refusal.botChat(.move) } }
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c3"]])
        let one = try #require(s.project(id: "p1", of: "a"))
        let done = try await s.move(["c2", "c3"], to: one)
        #expect(done.moved == ["c3"] && done.stayed == ["c2"])
        #expect(asked.log == ["ask c2", "ask c3", "ask c2", "ask c3", "move c3"])
    }

    /// The second check fails for the second of three: the first has gone and shows so, the others stay, and that's what is said.
    @Test func aCheckThatFailsHalfwayKeepsTheRest() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.follow(s)
        asked.answer = { if $0 == "c3", asked.chats.count > 3 { throw BotChats.Refusal.unchecked } }
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2"]])
        let one = try #require(s.project(id: "p1", of: "a"))
        var said: String?
        do { try await s.move(["c2", "c3", "c4"], to: one) } catch { said = error.localizedDescription }
        #expect(said == "Vory couldn't check whether one of these is a Bot Chat, so not all of them were moved.")
        #expect(asked.log == ["ask c2", "ask c3", "ask c4", "ask c2", "move c2", "ask c3"])
        #expect(s.projectID(forSession: "c2", of: "a") == "p1" && s.projectID(forSession: "c3", of: "a") == nil)
    }

    /// It fails for the first: nothing went, as if it had failed right away.
    @Test func aSecondCheckThatFailsAtOnceMovesNothing() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in try asked.allow(id, bot) }
        asked.follow(s)
        asked.answer = { _ in if asked.chats.count > 2 { throw BotChats.Refusal.unchecked } }
        let one = try #require(s.project(id: "p1", of: "a"))
        #expect(await refusal { try await s.move(["c2", "c3"], to: one) } == .unchecked)
        #expect(asked.log == ["ask c2", "ask c3", "ask c2"])
    }

    @Test func withNobodyToAskNoChatGoes() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock())
        s.gateway?.allowMove = nil
        let before = fake.calls.count
        #expect(await refusal { try await s.move(["c1"], to: nil) } == .unchecked)
        #expect(fake.calls.count == before)
        #expect(s.projectID(forSession: "c1", of: "a") == "p1")
    }

    /// The bot is the tap's, also when another one is selected before the question is even asked, or during it.
    @Test func theBotIsTheOneAtTheTap() async throws {
        let fake = Fake(), s = await readStore(fake, TestClock()), asked = Asked()
        s.gateway?.allowMove = { id, bot, _ in
            fake.selected = "c"
            return try asked.allow(id, bot)
        }
        let one = try #require(s.project(id: "p1", of: "a"))
        let tap = ChatTap(epoch: 0, bot: "a", sends: [:])
        fake.selected = "b"
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2"]])
        let done = try await s.move(["c2"], to: one, tap: tap)
        #expect(done.moved == ["c2"])
        #expect(asked.bots == ["a", "a"])
        #expect(fake.calls.filter { $0.method == "session.workspace.move" }.map(\.profile) == ["a"])
        #expect(s.projectID(forSession: "c2", of: "a") == "p1")
        #expect(s.projectID(forSession: "c2", of: "b") == nil)
    }

    /// b is selected and read while the gateway still moves a's chat: the move shows with a, and b hasn't got the chat.
    @Test func aMoveStaysWithItsBotWhenAnotherIsSelectedMeanwhile() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate)
        fake.lists["a"] = PerBot.list([("p1", "A one"), ("p2", "A two")])
        await s.refresh()
        await clock.advance(3)
        let two = try #require(s.project(id: "p2", of: "a"))
        gate.arm("session.workspace.move", for: "a")
        let move = Task { try await s.move(["c1"], to: two, profile: nil) }
        await clock.settle()
        #expect(gate.waiting == 1)
        fake.selected = "b"
        await s.refresh()
        fake.trees["a"] = PerBot.tree(["p2": ["c1"]])
        gate.open()
        #expect(try await move.value.moved == ["c1"])
        #expect(s.projectID(forSession: "c1", of: "a") == "p2")
        #expect(s.projectID(forSession: "c1", of: "b") == nil)
        #expect(s.membership == ["d1": "q1"])
        #expect(fake.calls.filter { $0.method == "session.workspace.move" }.map(\.profile) == ["a"])
    }

    /// Two chats of a's, and b is selected between them: both go to a by name.
    @Test func everyChatOfAMoveGoesToTheSameBot() async throws {
        let clock = TestClock(), fake = Fake(), gate = PerBot.Gate(), s = await readStore(fake, clock, gate)
        let one = try #require(s.project(id: "p1", of: "a"))
        gate.arm("session.workspace.move", for: "a")
        let move = Task { try await s.move(["c2", "c3"], to: one, profile: nil) }
        await clock.settle()
        fake.selected = "b"
        fake.trees["a"] = PerBot.tree(["p1": ["c1", "c2", "c3"]])
        gate.open()
        #expect(try await move.value.moved == ["c2", "c3"])
        #expect(fake.calls.filter { $0.method == "session.workspace.move" }.map(\.profile) == ["a", "a"])
        #expect(s.projectID(forSession: "c3", of: "a") == "p1")
        #expect(s.membership == ["d1": "q1"])
    }

    // MARK: Changing a project

    @Test func aChangeGoesToItsBotAndThatBotIsReadAgain() async throws {
        let clock = TestClock(), fake = Fake(), s = await readStore(fake, clock)
        let q1 = try #require(s.project(id: "q1", of: "b"))
        fake.lists["b"] = PerBot.list([("q1", "Renamed")])
        let before = fake.calls.count
        try await s.rename(q1, to: "Renamed", profile: "b")
        #expect(s.project(id: "q1", of: "b")?.name == "Renamed")
        #expect(fake.calls.dropFirst(before).allSatisfy { $0.profile == "b" })
        #expect(s.projects.map(\.name) == ["A one"])
        // Without a name it's the selected bot's.
        let p1 = try #require(s.project(id: "p1"))
        try await s.archive(p1)
        #expect(fake.calls.last { $0.method == "projects.archive" }?.profile == "a")
    }

    /// A bot read before shows a new name at once, without waiting for the grouping's floor.
    @Test func aNewNameShowsBeforeTheGroupingIsReadAgain() async throws {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        await clock.advance(1.1)                      // past `treeShare`, inside the floor
        fake.lists["a"] = PerBot.list([("p1", "Renamed")])
        let load = Task { await s.refresh() }
        await clock.settle()
        #expect(s.projects.map(\.name) == ["Renamed"])
        #expect(s.membership == ["c1": "p1"])
        await clock.advance(1)
        await load.value
    }

    // MARK: Letting a bot go

    @Test func aBotTheGatewayNoLongerNamesIsLetGo() async {
        let s = await readStore(Fake(), TestClock())
        s.keepOnly(["a", "c"])
        #expect(s.open(for: "b") == nil)
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.open(for: "c")?.isEmpty == true)
    }

    /// A gateway that names no bots, or whose list came back empty, takes nothing away; nor does any list take the
    /// place without a name, or the selected bot's.
    @Test func anEmptyListOfBotsTakesNothingAway() async {
        let s = await readStore(Fake(), TestClock())
        s.keepOnly([])
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
        s.keepOnly(["c"])
        #expect(s.open(for: "a")?.map(\.id) == ["p1"])

        let fake = Fake(), nameless = PerBot.store(fake, TestClock())
        fake.selected = nil
        fake.lists[""] = PerBot.list([("n1", "No name")])
        fake.trees[""] = PerBot.tree(["n1": ["x1"]])
        await nameless.refresh()
        #expect(nameless.projects.map(\.id) == ["n1"])
        nameless.keepOnly([])
        nameless.keepOnly(["a", "b"])
        #expect(nameless.projects.map(\.id) == ["n1"])
        #expect(nameless.project(forSession: "x1", of: nil)?.name == "No name")
        #expect(nameless.others.isEmpty)
    }

    /// An answer still on its way for a bot that's gone brings it back nowhere, and whoever waited goes on.
    @Test func anAnswerForABotThatIsGoneIsNotShown() async {
        let clock = TestClock(), fake = Fake(), s = await readStore(fake, clock)
        fake.holdNext = 1
        let read = Task { await s.refreshOneOther("b") }
        await clock.settle()
        s.keepOnly(["a", "c"])
        fake.release()
        await read.value
        #expect(s.open(for: "b") == nil)
    }
}
