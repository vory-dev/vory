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
    /// A gateway in use that was never started: nothing connects on its own.
    private func gateway(_ name: String) throws -> GatewayRuntime {
        GatewayRuntime(connection: GatewayConnection(name: name, gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken),
                       store: ConnectionStore())
    }

    @Test func aRequestIsTakenOnce() {
        let m = AppModel()
        #expect(!m.takeNewChatRequest(on: .chats) && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
        m.newChatRequest = UUID()
        #expect(m.takeNewChatRequest(on: .chats))
        #expect(m.newChatRequest == nil && !m.takeNewChatRequest(on: .chats))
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
        m.newChatRequest = UUID()
        #expect(!m.takeNewChatRequest(on: .chats))
        #expect(m.takeNewChatRequest(on: .bots))
        m.selectedTab = .chats
        m.newChatRequest = UUID()
        #expect(!m.takeNewChatRequest(on: .bots))
        #expect(m.takeNewChatRequest(on: .chats))
    }

    /// Another tab was picked before the page was there: it isn't wanted any more, also after coming back.
    @Test(arguments: [AppModel.AppTab.chats, .bots]) func anotherTabDropsWhatWasAskedFor(tab: AppModel.AppTab) {
        let m = AppModel()
        let other = tab == .chats ? AppModel.AppTab.settings : .chats
        m.selectedTab = tab
        let asks: [() -> Void] = [{ m.newChatRequest = UUID() }, { m.newChatSheetRequest = UUID() }, { m.voiceChatRequest = .init(profile: "work") }]
        for ask in asks {
            ask()
            #expect(m.chatIsComing)
            // The tab in front once more isn't another one.
            m.selectedTab = tab
            #expect(m.chatIsComing)
            m.selectedTab = other
            #expect(m.newChatRequest == nil && m.newChatSheetRequest == nil && m.voiceChatRequest == nil)
            m.selectedTab = tab
            #expect(!m.takeNewChatRequest(on: tab) && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
        }
    }

    /// The newest counts, in either order and with its own bot.
    @Test func twoButtonsBeforeTheListIsThereAreOneChat() {
        let m = AppModel()
        m.newChatRequest = UUID()
        m.voiceChatRequest = .init(profile: "work")
        #expect(!m.takeNewChatRequest(on: .chats) && !m.takeNewChatSheetRequest())
        #expect(m.takeVoiceChatRequest()?.profile == "work")

        m.voiceChatRequest = .init(profile: "work")
        m.newChatRequest = UUID()
        #expect(m.takeVoiceChatRequest() == nil && !m.takeNewChatSheetRequest())
        #expect(m.takeNewChatRequest(on: .chats))

        m.newChatRequest = UUID()
        m.newChatSheetRequest = UUID()
        #expect(!m.takeNewChatRequest(on: .chats) && m.takeVoiceChatRequest() == nil)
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
        m.newChatRequest = UUID()
        m.requestVoiceMode(profile: "work")
        #expect(!m.takeNewChatRequest(on: .chats))
        #expect(m.takeNewChat(gatewayUp: true) != nil && m.voiceModeWanted)

        m.requestVoiceMode(profile: "work")
        m.newChatRequest = UUID()
        #expect(m.takeNewChat(gatewayUp: true) == nil && !m.voiceModeRequested)
        #expect(m.takeNewChatRequest(on: .chats))
    }

    /// The reopening at launch steps aside while what a button asked for waits.
    @Test func aWaitingRequestIsAChatOnItsWay() {
        let m = AppModel()
        #expect(!m.chatIsComing)
        m.newChatRequest = UUID()
        #expect(m.chatIsComing)
        #expect(m.takeNewChatRequest(on: .chats) && !m.chatIsComing)
    }

    @Test func aRequestNobodyTookInTimeIsDropped() {
        let m = AppModel()
        m.newChatRequest = UUID()
        #expect(!m.takeNewChatRequest(on: .chats, now: Date().addingTimeInterval(20)))
        #expect(m.newChatRequest == nil && !m.takeNewChatRequest(on: .chats))
    }

    @Test func aRequestGoesWithItsGateway() throws {
        let m = AppModel()
        m.newChatRequest = UUID()
        m.useForTests(try gateway("first"))
        #expect(m.newChatRequest != nil, "the first gateway of a launch isn't a change")
        let asks: [() -> Void] = [{ m.newChatRequest = UUID() }, { m.newChatSheetRequest = UUID() }, { m.voiceChatRequest = .init(profile: nil) }]
        for ask in asks {
            for next in [try gateway("next"), nil] {
                if m.runtime == nil { m.useForTests(try gateway("first")) }
                ask()
                #expect(m.chatIsComing)
                m.useForTests(next)
                #expect(!m.takeNewChatRequest(on: .chats) && !m.takeNewChatSheetRequest() && m.takeVoiceChatRequest() == nil)
            }
        }
    }

    #if os(iOS)
    /// The chat list made anew, on screen for a moment.
    private func showList(_ m: AppModel) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: NavigationStack { ChatListView(inModelStack: true) }.environment(m))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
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
    #endif
}
