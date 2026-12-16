import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The Voice Chat button's path: a request names a bot or not, and the chat it opens starts
/// voice mode on that bot, or on the one the list shows.
@MainActor @Suite struct VoiceChatRouteTests {
    @Test func aRequestForABotOpensAFreshVoiceChatWithIt() {
        let route = ChatListView.voiceRoute(AppModel.VoiceChatRequest(profile: "work"), selectedProfile: "default", filter: "", projects: ProjectsStore())
        #expect(route.storedID == nil && route.profile == "work" && route.startVoice && route.initialText == nil && !route.readOnly)
    }

    @Test func aRequestWithNoBotTakesTheOneTheListShowsAndTheProject() async {
        let fake = ProjectsStoreReadTests.FakeGateway(), projects = ProjectsStore()
        fake.selected = "default"
        fake.lists = ["default": ["projects": [["id": "p1", "name": "App", "primary_path": "/srv/app"]], "active_id": nil]]
        projects.gateway = fake.gateway
        await projects.refresh()
        let route = ChatListView.voiceRoute(AppModel.VoiceChatRequest(profile: nil), selectedProfile: "default", filter: "p1", projects: projects)
        #expect(route.profile == "default" && route.cwd == "/srv/app" && route.startVoice)
        // With no bot selected either, the gateway's default bot takes it (profile nil).
        #expect(ChatListView.voiceRoute(AppModel.VoiceChatRequest(profile: nil), selectedProfile: nil, filter: "", projects: ProjectsStore()).profile == nil)
    }

    @Test func everyRequestIsItsOwnSoTwoInARowBothOpen() {
        let a = AppModel.VoiceChatRequest(profile: nil), b = AppModel.VoiceChatRequest(profile: nil)
        #expect(a.id != b.id)
        // Two voice routes for the same bot are the same destination; the request ids keep them apart.
        #expect(ChatListView.voiceRoute(a, selectedProfile: "x", filter: "", projects: ProjectsStore()) == ChatListView.voiceRoute(b, selectedProfile: "x", filter: "", projects: ProjectsStore()))
    }
}
