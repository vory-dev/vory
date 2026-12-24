import Foundation
import Testing

@testable import VoryCore

/// The projects a chat can be moved to (`ProjectsStore.open(for:)`): its own bot's, and nil while those aren't known.
/// Another bot's chat was offered the selected bot's projects until its own were read (#872).
@MainActor
@Suite struct ProjectsMoveScopeTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway

    private func list(_ ids: String..., archived: String? = nil) -> JSONValue {
        var rows: [JSONValue] = ids.map { .object(["id": .string($0), "name": .string($0)]) }
        if let archived { rows.append(.object(["id": .string(archived), "name": .string(archived), "archived": .bool(true)])) }
        return .object(["projects": .array(rows), "active_id": .null])
    }

    /// A store on the fake, nothing read yet. Bot "a" has two projects, "b" one and an archived one, "c" none.
    private func store(_ fake: Fake) -> ProjectsStore {
        let clock = TestClock(), s = ProjectsStore()
        s.gateway = fake.gateway
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        fake.lists = ["a": list("a1", "a2"), "b": list("b1", archived: "b2"), "c": list()]
        return s
    }

    /// What a chat of `bot` can be filed under, by id; nil while that isn't known.
    private func ids(_ s: ProjectsStore, _ bot: String?) -> [String]? {
        let open: [Project]? = s.open(for: bot)
        return open?.map(\.id)
    }

    @Test func nothingIsKnownBeforeTheFirstRead() {
        let s = store(Fake())
        #expect(ids(s, nil) == nil)
        #expect(ids(s, "a") == nil)
        #expect(ids(s, "b") == nil)
    }

    @Test func anotherBotsProjectsAreUnknownUntilTheyAreRead() async {
        let s = store(Fake())
        await s.refresh()
        #expect(ids(s, "a") == ["a1", "a2"])
        #expect(ids(s, nil) == ["a1", "a2"])
        #expect(ids(s, "") == ["a1", "a2"])
        #expect(ids(s, "b") == nil)
        #expect(ids(s, "c") == nil)
        await s.refreshOthers(["a", "b", "c"])
        #expect(ids(s, "a") == ["a1", "a2"])
        #expect(ids(s, "b") == ["b1"])
        #expect(ids(s, "c") == [])          // read, and it has none
    }

    @Test func aBotWhoseReadFailedStaysUnknown() async {
        let fake = Fake(), s = store(fake)
        await s.refresh()
        fake.failTrees = true
        await s.refreshOthers(["a", "b"])
        #expect(fake.calls.contains { $0.method == "projects.tree" && $0.profile == "b" })
        #expect(ids(s, "b") == nil)
        #expect(ids(s, "a") == ["a1", "a2"])
    }

    @Test func aNewlySelectedBotIsUnknownUntilItsOwnReadAnswers() async {
        let fake = Fake(), s = store(fake)
        await s.refresh()
        fake.selected = "b"
        #expect(ids(s, "b") == nil)
        #expect(ids(s, nil) == nil)
        #expect(ids(s, "a") == ["a1", "a2"])    // still a's, whichever bot is selected
        await s.refresh()
        #expect(ids(s, "b") == ["b1"])
        #expect(ids(s, nil) == ["b1"])
        #expect(ids(s, "a") == ["a1", "a2"])    // and still known by its name
    }

    /// The call waits for the socket, and another bot is selected meanwhile: the answer is still the first bot's.
    @Test func aBotSelectedWhileTheCallWaitsDoesNotTakeItsAnswer() async {
        let fake = Fake(), s = store(fake)
        fake.trees["a"] = ["projects": [["id": "a1", "sessionIds": ["c1"]]]]
        fake.trees["b"] = ["projects": [["id": "b1", "sessionIds": ["d1"]]]]
        s.gateway = ProjectsStore.Gateway(
            call: { method, params, profile in
                if method == "projects.tree" { fake.selected = "b" }
                return try await fake.call(method, params, profile)
            },
            selectedProfile: { fake.selected })
        await s.refresh()
        #expect(fake.calls.map(\.method) == ["projects.list", "projects.tree"])
        #expect(fake.calls.map(\.profile) == ["a", "a"])
        #expect(ids(s, "a") == ["a1", "a2"])
        #expect(s.projectID(forSession: "c1", of: "a") == "a1")
        #expect(ids(s, "b") == nil)
        await s.refresh()
        #expect(ids(s, "b") == ["b1"])
        #expect(s.projectID(forSession: "d1", of: "b") == "b1")
    }

    /// The same while its projects are asked for: they're a's too, and its grouping is left for when it's next asked for.
    @Test func aBotSelectedWhileTheProjectsAreAskedForDoesNotTakeThem() async {
        let fake = Fake(), s = store(fake)
        s.gateway = ProjectsStore.Gateway(
            call: { method, params, profile in
                if method == "projects.list" { fake.selected = "b" }
                return try await fake.call(method, params, profile)
            },
            selectedProfile: { fake.selected })
        await s.refresh()
        #expect(fake.calls.map(\.method) == ["projects.list"])
        #expect(fake.calls.first?.profile == "a")
        #expect(ids(s, "a") == nil)
        #expect(ids(s, "b") == nil)
        await s.refresh()
        #expect(ids(s, "b") == ["b1"])
    }

    /// A cold launch, before the gateway said which bot is selected: what it lists then is no named bot's.
    @Test func projectsReadBeforeABotIsSelectedAreNoNamedBots() async {
        let fake = Fake(), s = store(fake)
        fake.selected = nil
        fake.lists[""] = list("p1")
        await s.refresh()
        #expect(ids(s, nil) == ["p1"])
        #expect(ids(s, "b") == nil)
        fake.selected = "a"
        #expect(ids(s, "a") == nil)
        #expect(ids(s, nil) == nil)
        await s.refresh()
        #expect(ids(s, "a") == ["a1", "a2"])
    }

    /// Chats of several bots can go to no project together, one whose projects haven't been read among them. Its chat was
    /// shown moved in rows made for it, with no projects in them, and from then on the bot had none.
    @Test func aMoveDoesNotMakeAnUnreadBotOneWithoutProjects() async {
        let fake = Fake(), s = store(fake)
        await s.refresh()
        fake.failLists = true
        await s.refreshOthers(["a", "b"])
        s.noteMoved(["d1"], to: nil, profile: "b")
        #expect(ids(s, "b") == nil)
        await s.refreshAfterMove(["d1"], to: nil, profile: "b")     // the move's own read fails too
        #expect(ids(s, "b") == nil)
        fake.failLists = false
        await s.refreshAfterMove(["d1"], to: nil, profile: "b")
        #expect(ids(s, "b") == ["b1"])
    }

    /// The bot's first read set out before the move: it has the chat where it was, and doesn't apply.
    @Test func aReadBegunBeforeAnUnreadBotsMoveDoesNotUndoIt() async {
        let fake = Fake(), s = store(fake)
        await s.refresh()
        fake.trees["b"] = ["projects": [["id": "b1", "sessionIds": ["d1"]]]]
        fake.holdNext = 1
        let older = Task { await s.refreshOthers(["a", "b"]) }      // held, with d1 in b1
        await TestClock().settle()
        fake.trees["b"] = ["projects": [["id": "b1", "sessionIds": []]]]
        s.noteMoved(["d1"], to: nil, profile: "b")
        fake.release()
        await older.value
        #expect(ids(s, "b") == nil)
        #expect(s.projectID(forSession: "d1", of: "b") == nil)
        await s.refreshAfterMove(["d1"], to: nil, profile: "b")
        #expect(ids(s, "b") == ["b1"])
        #expect(s.projectID(forSession: "d1", of: "b") == nil)
    }

    @Test func aGatewayWithoutProjectsKnowsNone() async {
        let fake = Fake(), s = store(fake)
        await s.refresh()
        #expect(ids(s, "a") == ["a1", "a2"])
        s.gateway = ProjectsStore.Gateway(
            call: { _, _, _ in throw RPCError(code: -32601, message: "no such method") },
            selectedProfile: { fake.selected })
        await s.refresh()
        #expect(s.available == false)
        #expect(ids(s, "a") == nil)
    }
}
