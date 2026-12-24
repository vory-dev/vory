import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import UIKit
#endif

/// What New Chat, the New Message sheet's button and the microphone ask for: done once, by the page that's meant, also when
/// that page is made only after the tap.
@MainActor @Suite struct ButtonRequestTests {
    /// A gateway in use that was never started: nothing connects on its own. The list shows `bot`.
    private func gateway(_ name: String, bot: String? = nil) throws -> GatewayRuntime {
        GatewayRuntime(connection: GatewayConnection(name: name, gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken,
                                                     lastProfile: bot),
                       store: ConnectionStore())
    }

    @Test func aRequestIsTakenOnce() {
        let m = AppModel()
        #expect(m.takeNewChatRequest(on: .chats) == nil && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
        m.newChatRequest = .init(profile: "work")
        #expect(m.takeNewChatRequest(on: .chats)?.profile == "work")
        #expect(m.newChatRequest == nil && m.takeNewChatRequest(on: .chats) == nil)
        m.newChatSheetRequest = UUID()
        #expect(m.takeNewChatSheetRequest())
        #expect(m.newChatSheetRequest == nil && !m.takeNewChatSheetRequest())
        m.voiceChatRequest = .init(profile: "work")
        #expect(m.takeVoiceChatRequest()?.profile == "work")
        #expect(m.voiceChatRequest == nil && m.takeVoiceChatRequest() == nil)
    }

    /// A bot's page and the chat list both look at New Chat: the one that isn't meant leaves it.
    @Test func theListLeavesWhatABotsPageWasAskedFor() {
        let m = AppModel()
        m.selectedTab = .bots
        m.newChatRequest = AppModel.NewChatRequest()
        #expect(m.takeNewChatRequest(on: .chats) == nil)
        #expect(m.takeNewChatRequest(on: .bots) != nil)
        m.selectedTab = .chats
        m.newChatRequest = AppModel.NewChatRequest()
        #expect(m.takeNewChatRequest(on: .bots) == nil)
        #expect(m.takeNewChatRequest(on: .chats) != nil)
    }

    /// Another tab was picked before the page was there: it isn't wanted any more, also after coming back.
    @Test(arguments: [AppModel.AppTab.chats, .bots]) func anotherTabDropsWhatWasAskedFor(tab: AppModel.AppTab) {
        let m = AppModel()
        let other = tab == .chats ? AppModel.AppTab.settings : .chats
        m.selectedTab = tab
        let asks: [() -> Void] = [{ m.newChatRequest = AppModel.NewChatRequest() }, { m.newChatSheetRequest = UUID() }, { m.voiceChatRequest = .init(profile: "work") }]
        for ask in asks {
            ask()
            #expect(m.chatIsComing)
            // The tab in front once more isn't another one.
            m.selectedTab = tab
            #expect(m.chatIsComing)
            m.selectedTab = other
            #expect(m.newChatRequest == nil && m.newChatSheetRequest == nil && m.voiceChatRequest == nil)
            m.selectedTab = tab
            #expect(m.takeNewChatRequest(on: tab) == nil && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
        }
    }

    /// The newest counts, in either order and with its own bot.
    @Test func twoButtonsBeforeTheListIsThereAreOneChat() {
        let m = AppModel()
        m.newChatRequest = AppModel.NewChatRequest()
        m.voiceChatRequest = .init(profile: "work")
        #expect(m.takeNewChatRequest(on: .chats) == nil && !m.takeNewChatSheetRequest())
        #expect(m.takeVoiceChatRequest()?.profile == "work")

        m.voiceChatRequest = .init(profile: "work")
        m.newChatRequest = .init(profile: "home")
        #expect(m.takeVoiceChatRequest() == nil && !m.takeNewChatSheetRequest())
        #expect(m.takeNewChatRequest(on: .chats)?.profile == "home")

        m.newChatRequest = AppModel.NewChatRequest()
        m.newChatSheetRequest = UUID()
        #expect(m.takeNewChatRequest(on: .chats) == nil && m.takeVoiceChatRequest() == nil)
        #expect(m.takeNewChatSheetRequest())
        #expect(!m.chatIsComing)
    }

    /// Siri's new chat too, with its voice mode: another tab was picked before the list could start it.
    @Test func anotherTabDropsWhatSiriAskedFor() {
        let m = AppModel()
        m.requestVoiceMode(profile: "work")
        #expect(m.chatIsComing && m.voiceModeWanted)
        m.selectedTab = .settings
        m.selectedTab = .chats
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        #expect(!m.chatIsComing && !m.voiceModeWanted)
    }

    /// Asked on another tab, Siri brings Chats to the front itself: that change drops nothing of it, nor does asking again.
    @Test func siriOnAnotherTabStillGetsItsChat() {
        let m = AppModel()
        m.selectedTab = .settings
        m.requestVoiceMode(profile: "work")
        #expect(m.selectedTab == .chats && m.voiceModeWanted)
        #expect(m.takeNewChat(gatewayUp: true) != nil && m.voiceModeWanted)

        m.voiceModeRequested = false
        m.selectedTab = .settings
        m.requestNewChat(profile: nil)
        #expect(m.chatIsComing && !m.voiceModeWanted)
        m.requestVoiceMode(profile: "work")
        #expect(m.voiceModeWanted)
        #expect(m.takeNewChat(gatewayUp: true) != nil && m.voiceModeWanted)
    }

    /// The Board as the first screen comes seconds after the start, once the gateway says it has one: not over a chat a
    /// button asked for, whether it still waits or was taken.
    @Test func theChosenFirstScreenStaysBehindWhatAButtonAskedFor() {
        let asks: [(ask: (AppModel) -> Void, take: (AppModel) -> Void)] = [
            ({ $0.nonDuoStartNewChat() }, { _ = $0.takeNewChatRequest(on: .chats) }),
            ({ $0.newChatSheetRequest = UUID() }, { _ = $0.takeNewChatSheetRequest() }),
            ({ $0.nonDuoStartVoiceChat("work") }, { _ = $0.takeVoiceChatRequest() })
        ]
        for (ask, take) in asks {
            let m = AppModel()
            m.selectedTab = .chats
            ask(m)
            m.openOnLaunchTab(.kanban)
            #expect(m.selectedTab == .chats && m.chatIsComing)
            take(m)
            #expect(!m.chatIsComing)
            m.openOnLaunchTab(.kanban)
            #expect(m.selectedTab == .chats)
        }
    }

    /// Siri's new chat and a button's, both before the list is there: the newest one only, and no voice mode left over.
    @Test func aButtonAndSiriAreOneChat() {
        let m = AppModel()
        m.newChatRequest = AppModel.NewChatRequest()
        m.requestVoiceMode(profile: "work")
        #expect(m.takeNewChatRequest(on: .chats) == nil)
        #expect(m.takeNewChat(gatewayUp: true)?.profile == "work" && m.voiceModeWanted)

        m.requestVoiceMode(profile: "work")
        m.newChatRequest = .init(profile: "home")
        #expect(m.takeNewChat(gatewayUp: true) == nil && !m.voiceModeRequested)
        #expect(m.takeNewChatRequest(on: .chats)?.profile == "home")
    }

    /// The reopening at launch steps aside while what a button asked for waits.
    @Test func aWaitingRequestIsAChatOnItsWay() {
        let m = AppModel()
        #expect(!m.chatIsComing)
        m.newChatRequest = AppModel.NewChatRequest()
        #expect(m.chatIsComing)
        #expect(m.takeNewChatRequest(on: .chats) != nil && !m.chatIsComing)
    }

    @Test func aRequestNobodyTookInTimeIsDropped() {
        let m = AppModel()
        m.newChatRequest = AppModel.NewChatRequest()
        #expect(m.takeNewChatRequest(on: .chats, now: Date().addingTimeInterval(20)) == nil)
        #expect(m.newChatRequest == nil && m.takeNewChatRequest(on: .chats) == nil)
    }

    @Test func aRequestGoesWithItsGateway() throws {
        let m = AppModel()
        m.newChatRequest = AppModel.NewChatRequest()
        m.useForTests(try gateway("first"))
        #expect(m.newChatRequest != nil, "the first gateway of a launch isn't a change")
        let asks: [() -> Void] = [{ m.newChatRequest = AppModel.NewChatRequest() }, { m.newChatSheetRequest = UUID() }, { m.voiceChatRequest = .init(profile: nil) }]
        for ask in asks {
            for next in [try gateway("next"), nil] {
                if m.runtime == nil { m.useForTests(try gateway("first")) }
                ask()
                #expect(m.chatIsComing)
                m.useForTests(next)
                #expect(m.takeNewChatRequest(on: .chats) == nil && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
            }
        }
    }

    @Test func newChatOnABotsPageIsWithThatBot() {
        let m = AppModel()
        m.selectedTab = .bots
        m.composeProfile = "work"
        m.nonDuoStartNewChat()
        #expect(m.selectedTab == .bots)
        #expect(m.takeNewChatRequest(on: .bots)?.profile == "work")
    }

    /// The button on a bot's page names its bot: the chat is with that one, over the page, when the app has noted no page in
    /// front or another bot's, and is on a gateway with another bot selected.
    @Test(arguments: [nil, "other"] as [String?]) func aBotsPageButtonNamesItsBot(noted: String?) throws {
        let m = AppModel()
        m.useForTests(try gateway("first", bot: "home"))
        m.selectedTab = .bots
        m.composeProfile = noted
        m.nonDuoStartNewChat("work")
        #expect(m.selectedTab == .bots && m.composeReturnTab == nil)
        #expect(m.takeNewChatRequest(on: .bots)?.profile == "work")

        let was = DuoState.shared.composeSheet
        defer { DuoState.shared.composeSheet = was }
        let asks: [(AppModel) -> Void] = [{ $0.duoStartNewChat("work") }, { $0.duoStartNewChatSheet("work") }, { $0.duoStartVoiceChat("work") }]
        for ask in asks {
            DuoState.shared.composeSheet = nil
            ask(m)
            #expect(DuoState.shared.composeSheet?.initialProfile == "work" && m.selectedTab == .bots)
        }
    }

    #if os(iOS)
    @MainActor private final class OpenedRoutes {
        var routes: [ChatRoute] = []
        func record(_ route: ChatRoute) {
            if !routes.contains(route) { routes.append(route) }
        }
    }

    private struct ListHost: View {
        @Bindable var model: AppModel
        let opened: OpenedRoutes
        var body: some View {
            NavigationStack(path: $model.chatPath) {
                ChatListView(inModelStack: true)
                    .navigationDestination(for: ChatRoute.self) { route in
                        Color.clear.onAppear { opened.record(route) }
                    }
            }
            .environment(model)
        }
    }

    /// The chat list made anew, on screen for a moment, returning the chat routes pushed onto its stack.
    @discardableResult
    private func showList(_ m: AppModel) throws -> [ChatRoute] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let opened = OpenedRoutes()
        let host = UIHostingController(rootView: ListHost(model: m, opened: opened))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        for _ in 0..<20 where opened.routes.count < m.chatPath.count {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return opened.routes
    }

    /// Asked for on Home before the Chats page was ever opened: one chat as the list is made, and none when it's made again.
    @Test(arguments: [false, true]) func aListMadeAfterTheTapOpensTheChatOnce(voice: Bool) throws {
        let m = AppModel()
        m.useForTests(try gateway("first"))
        m.selectedTab = .dashboard
        if voice { m.nonDuoStartVoiceChat() } else { m.nonDuoStartNewChat() }
        #expect(m.selectedTab == .chats && m.chatPath.isEmpty)
        try showList(m)
        #expect(m.chatPath.count == 1)
        #expect(m.composeReturnTab == .dashboard)
        m.chatPath = NavigationPath()
        m.selectedTab = .chats
        try showList(m)
        #expect(m.chatPath.isEmpty)
    }

    @Test func aListMadeOnAnotherGatewayOpensNothing() throws {
        let m = AppModel()
        m.useForTests(try gateway("first"))
        m.selectedTab = .dashboard
        m.nonDuoStartNewChat()
        m.useForTests(try gateway("second"))
        try showList(m)
        #expect(m.chatPath.isEmpty)
        // Asked again there, the list shown the same way opens it.
        m.nonDuoStartNewChat()
        try showList(m)
        #expect(m.chatPath.count == 1)
    }

    /// With no gateway there's no chat to open: back to the tab it was asked on, as before.
    @Test func withNoGatewayItGoesBackWhereItWasAsked() throws {
        let m = AppModel()
        m.selectedTab = .dashboard
        m.nonDuoStartNewChat()
        try showList(m)
        #expect(m.chatPath.isEmpty && m.selectedTab == .dashboard && m.newChatRequest == nil)
    }

    /// The list opened one chat, a fresh one with `bot`.
    private func opened(_ routes: [ChatRoute], with bot: String, in m: AppModel) -> Bool {
        guard m.chatPath.count == 1, routes.count == 1, let route = routes.first else { return false }
        return route.storedID == nil && route.profile == bot && route.token != nil && ChatNavigation.ends(m.chatPath, with: route)
    }

    /// A bot's page stays open on Bots behind the Chats page; New Chat there is with the bot the list shows (#937).
    @Test func aBotsPageLeftOpenDoesntNameTheBotOnChats() throws {
        let m = AppModel()
        m.useForTests(try gateway("first", bot: "home"))
        m.composeProfile = "work"
        m.selectedTab = .chats
        m.nonDuoStartNewChat()
        let routes = try showList(m)
        #expect(opened(routes, with: "home", in: m))
    }

    /// The list opens the chat asked for with "work", and the next one is with the bot it shows.
    private func opensThatOneOnlyWithWork(_ m: AppModel) throws {
        let first = try showList(m)
        #expect(opened(first, with: "work", in: m) && m.newChatRequest == nil && m.newChatAsk == nil)
        m.chatPath = NavigationPath()
        m.nonDuoStartNewChat()
        let next = try showList(m)
        #expect(opened(next, with: "home", in: m), "the bot named for one chat is the next one's too")
    }

    /// The bot named to Siri is for that one chat (#937).
    @Test func theBotNamedToSiriIsForThatChatOnly() throws {
        let m = AppModel()
        m.useForTests(try gateway("first", bot: "home"))
        m.selectedTab = .chats
        m.requestNewChat(profile: "work")
        try opensThatOneOnlyWithWork(m)
    }

    /// `/new` typed in a chat: its page asks for one with the same bot, and that bot is for that one chat (#937).
    @Test func theBotOfTheChatNewIsTypedInIsForThatChatOnly() async throws {
        let m = AppModel(), rt = try gateway("first", bot: "home")
        m.useForTests(rt)
        m.selectedTab = .chats
        let chat = ChatSession(runtime: rt, storedID: "typed in", title: nil, profile: "work")
        rt.registry.add(chat)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let page = UIHostingController(rootView: AnyView(NavigationStack { ConversationView(route: ChatRoute(storedID: "typed in")) }.environment(m)))
        window.rootViewController = page
        window.isHidden = false
        for _ in 0..<100 where m.visibleChat == nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(m.visibleChat === chat, "the chat's page didn't come up")
        _ = await chat.send("/new")
        #expect(m.newChatRequest?.profile == "work", "the page didn't name its chat's bot")
        #expect(m.composeProfile == nil, "the bot was left for the next chat")
        // Back on the list, the chat's page is gone. Still up, it would be the chat in front, whose bot the next one is with.
        page.rootView = AnyView(EmptyView())
        for _ in 0..<100 where m.chatInFront != nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(m.chatInFront == nil, "NOT TESTED: the chat's page is still up, with \(m.chatInFront?.profileName ?? "no bot")")
        try opensThatOneOnlyWithWork(m)
    }

    /// After a chat with a named bot, New Chat on the Bots list opened nothing (#937).
    @Test func newChatOnTheBotsListOpensOneAfterThat() throws {
        let m = AppModel()
        m.useForTests(try gateway("first", bot: "home"))
        m.requestNewChat(profile: "work")
        #expect(m.takeNewChat(gatewayUp: true)?.profile == "work")
        m.selectedTab = .bots
        m.nonDuoStartNewChat()
        #expect(m.selectedTab == .chats && m.composeReturnTab == .bots)
        let routes = try showList(m)
        #expect(opened(routes, with: "home", in: m))
    }
    #endif
}
