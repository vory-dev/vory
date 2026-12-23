import Foundation
import Testing

@testable import Vory
@testable import VoryCore

/// The project a new chat starts in: one of the projects of the bot in To:, never another bot's (#887).
@MainActor
@Suite struct NewChatProjectTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway

    private func project(_ id: String) -> Project { Project(id: id, name: id, primaryPath: "/srv/\(id)") }

    private func start(_ picked: NewChatProject?, _ bot: String, _ open: [String]?) -> String? {
        NewChatProject.start(picked, for: bot, in: open?.map(project))?.startPath
    }

    /// A store on the fake with bot "a" selected and read. "b" has a project and an archived one.
    private func store(_ fake: Fake) async -> ProjectsStore {
        let clock = TestClock(), s = ProjectsStore()
        s.gateway = fake.gateway
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        fake.lists = [
            "a": ["projects": [["id": "a1", "name": "a1", "primary_path": "/srv/a1"]], "active_id": nil],
            "b": ["projects": [["id": "b1", "name": "b1", "primary_path": "/srv/b1"],
                               ["id": "b2", "name": "b2", "primary_path": "/srv/b2", "archived": true]], "active_id": nil],
        ]
        await s.refresh()
        return s
    }

    // MARK: The project picked

    @Test func aChatStartsInItsBotsPickedProject() {
        let picked = NewChatProject(bot: "a", id: "a2")
        #expect(start(picked, "a", ["a1", "a2"]) == "/srv/a2")
        #expect(start(nil, "a", ["a1", "a2"]) == nil)
    }

    @Test func aProjectPickedForOneBotIsNotAnothers() {
        let picked = NewChatProject(bot: "a", id: "p1")
        #expect(start(picked, "b", ["b1"]) == nil)
        #expect(start(picked, "b", ["p1"]) == nil)          // the same id on another bot is another project
    }

    @Test func aPickIsClearedByAnotherBotAndDoesNotComeBack() {
        var picked: NewChatProject? = NewChatProject(bot: "a", id: "a1")
        picked = NewChatProject.kept(picked, for: "a")
        #expect(picked == NewChatProject(bot: "a", id: "a1"))
        picked = NewChatProject.kept(picked, for: "b")
        #expect(picked == nil)
        picked = NewChatProject.kept(picked, for: "a")
        #expect(start(picked, "a", ["a1"]) == nil)
    }

    @Test func aPickWaitsForItsBotsProjects() {
        let picked = NewChatProject(bot: "a", id: "a1")
        #expect(start(picked, "a", nil) == nil)
        #expect(NewChatProject.kept(picked, for: "a") == picked)
        #expect(start(picked, "a", ["a1"]) == "/srv/a1")
        #expect(start(picked, "a", ["a2"]) == nil)          // gone from the gateway meanwhile
    }

    // MARK: Asking one bot

    @Test func anUnreadBotIsAskedByNameForItsListOnly() async {
        let fake = Fake(), s = await store(fake)
        #expect(s.open(for: "b") == nil)
        let before = fake.calls.count
        let open = await s.askOpen(for: "b")
        #expect(open?.map(\.id) == ["b1"])                  // not the archived one
        let asked = fake.calls.dropFirst(before)
        #expect(asked.map(\.method) == ["projects.list"])
        #expect(asked.first?.profile == "b")
        // Its chats' projects still aren't known, so moving one of them still has to wait.
        #expect(s.open(for: "b") == nil)
        #expect(s.open(for: "a")?.map(\.id) == ["a1"])
    }

    @Test func aBotThatDoesNotAnswerStaysUnknown() async {
        let fake = Fake(), s = await store(fake)
        fake.failLists = true
        let before = fake.calls.count
        let open = await s.askOpen(for: "b")
        #expect(fake.calls.count == before + 1)
        #expect(open == nil)
    }

    @Test func nobodyIsAskedBeforeTheGatewayIsKnownToHaveProjects() async {
        let fake = Fake(), s = ProjectsStore()
        s.gateway = fake.gateway
        #expect(s.available == nil)
        let open = await s.askOpen(for: "b")
        #expect(open == nil)
        #expect(fake.calls.isEmpty)
    }

    // MARK: The compose circle and Voice Chat

    /// The list narrowed to a project of bot "a", which is selected, and the chat with "a" or with the bot whose page is
    /// open, "b": only a chat with the project's own bot starts in it.
    private func startsInItsOwnBotsProject(_ route: (_ front: String?, _ filter: String, _ projects: ProjectsStore) -> ChatRoute) async {
        let fake = Fake(), s = await store(fake)
        #expect(route(nil, "a1", s).profile == "a")
        #expect(route(nil, "a1", s).cwd == "/srv/a1")
        #expect(route("a", "a1", s).cwd == "/srv/a1")
        #expect(route(nil, "", s).cwd == nil)
        #expect(route(nil, "__none__", s).cwd == nil)
        // b's projects aren't known yet.
        #expect(s.open(for: "b") == nil)
        #expect(route("b", "a1", s).profile == "b")
        #expect(route("b", "a1", s).cwd == nil)
        // Known, and a1 isn't one of them.
        await s.refreshOthers(["a", "b"])
        #expect(s.open(for: "b")?.map(\.id) == ["b1"])
        #expect(route("b", "a1", s).cwd == nil)
        #expect(route("b", "b1", s).cwd == "/srv/b1")
        #expect(route("b", "b2", s).cwd == nil)             // archived
    }

    @Test func theComposeCircleStartsInItsOwnBotsProjectOnly() async {
        await startsInItsOwnBotsProject { ChatListView.composeRoute($0, selectedProfile: "a", filter: $1, projects: $2) }
    }

    @Test func voiceChatStartsInItsOwnBotsProjectOnly() async {
        await startsInItsOwnBotsProject {
            ChatListView.voiceRoute(AppModel.VoiceChatRequest(profile: $0), selectedProfile: "a", filter: $1, projects: $2)
        }
    }
}
