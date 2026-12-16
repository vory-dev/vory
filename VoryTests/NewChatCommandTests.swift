import Combine
import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import UIKit
#endif

/// `/new`, `/reset` and `/clear`: the new chat opens on the tab the old one stands on, on top of it (#938).
@MainActor @Suite struct NewChatCommandTests {
    /// A chat on a gateway that was never started: nothing connects on its own.
    private func someChat(bot: String? = nil) throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: "s1", title: nil, profile: bot)
    }

    @Test(arguments: ["/new", "/reset", "/clear"]) func eachWordSaysWhichChatItWasTypedIn(word: String) async throws {
        let chat = try someChat(bot: "work")
        var bots: [String?] = []
        let hearing = NotificationCenter.default.publisher(for: .hermesNewChatRequested, object: chat)
            .sink { bots.append($0.userInfo?["profile"] as? String) }
        _ = await chat.send(word)
        hearing.cancel()
        #expect(bots == ["work"])
    }

    /// Two pages can show the same chat, on two tabs, and the one that came up last isn't always the one in front.
    @Test func onlyThePageInFrontPassesItOn() throws {
        let chat = try someChat(), other = try someChat()
        func passes(_ posted: ChatSession?, onScreen: Bool = true, on tab: AppModel.AppTab?, front: AppModel.AppTab) -> Bool {
            ConversationView.passesOnNew(from: posted, chat: chat, onScreen: onScreen, on: tab, front: front)
        }
        #expect(passes(chat, on: .dashboard, front: .dashboard))
        #expect(passes(chat, on: .chats, front: .chats))
        // The Duo and the Mac don't name the tab.
        #expect(passes(chat, on: nil, front: .dashboard))
        // The same chat behind the tab in front, or under another page.
        #expect(!passes(chat, on: .chats, front: .dashboard))
        #expect(!passes(chat, onScreen: false, on: .dashboard, front: .dashboard))
        // Another chat's words, also one with the same id.
        #expect(!passes(other, on: .dashboard, front: .dashboard))
        #expect(!passes(nil, on: .dashboard, front: .dashboard))
    }

    #if os(iOS)
    /// `page` in a window an iPhone's size, with its navigation stack.
    private func onScreen(_ page: some View, _ m: AppModel, _ check: (UINavigationController) throws -> Void) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wasDuo = DuoState.shared.isDuo
        DuoState.shared.isDuo = false
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: page.environment(m))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        wait()
        var queue: [UIViewController] = [host]
        var found: UINavigationController?
        while found == nil, !queue.isEmpty {
            let controller = queue.removeFirst()
            found = controller as? UINavigationController
            queue.append(contentsOf: controller.children)
        }
        try check(try #require(found))
    }

    /// Long enough for a push or a pop to end, and for the path to follow it.
    private func wait() { RunLoop.current.run(until: Date().addingTimeInterval(1)) }

    private func pages(_ nav: UINavigationController) -> Int {
        wait()
        return nav.viewControllers.count
    }

    /// Twice on one tab: each new chat is on top of the one before, and Back leads to that one.
    @Test(arguments: [AppModel.AppTab.dashboard, .bots]) func eachNewChatGoesOnTopOfTheLast(tab: AppModel.AppTab) throws {
        let m = AppModel()
        m.selectedTab = tab
        let page = tab == .bots ? AnyView(BotsView()) : AnyView(DuoTabNavigationStack(tab: tab) { Text("Home") })
        try onScreen(page, m) { nav in
            #expect(pages(nav) == 1)
            m.newChatRequest = .init(profile: "work")
            #expect(pages(nav) == 2)
            #expect(m.newChatRequest == nil && m.selectedTab == tab)
            m.newChatRequest = .init(profile: "work")
            #expect(pages(nav) == 3)
            nav.popViewController(animated: false)
            #expect(pages(nav) == 2)
            nav.popViewController(animated: false)
            #expect(pages(nav) == 1)
        }
    }

    /// Every tab but Chats, whose list takes it (`ButtonRequestTests`): the chat opens there, and nothing is left waiting.
    @Test(arguments: AppModel.AppTab.allCases.filter { $0 != .chats }) func noTabLeavesItWaiting(tab: AppModel.AppTab) throws {
        let m = AppModel()
        m.selectedTab = tab
        let page = tab == .bots ? AnyView(BotsView()) : AnyView(DuoTabNavigationStack(tab: tab) { Text(tab.title) })
        try onScreen(page, m) { nav in
            m.newChatRequest = .init(profile: "work")
            #expect(m.chatIsComing)
            #expect(pages(nav) == 2)
            #expect(m.newChatRequest == nil && !m.chatIsComing)
        }
    }

    /// The route currently held for a sheet chat on `tab`, if any.
    private func sheetChatRoute(on tab: AppModel.AppTab) -> ChatRoute? {
        guard let active = DuoState.shared.composedPushByTab[tab], case .chat(let route) = active else { return nil }
        return route
    }

    /// Opens a New Message sheet chat on `tab` over whatever pages `openPages` put on the stack, optionally replaces it
    /// with `/new`, and checks that every page underneath stays and Back returns through them in order.
    private func checkSheetChat<V: View>(
        on tab: AppModel.AppTab,
        _ page: V,
        withNew: Bool,
        openPages: (UINavigationController) throws -> Int
    ) throws {
        let m = AppModel()
        m.selectedTab = tab
        let prevPending = DuoState.shared.pendingComposePush
        let prevPushes = DuoState.shared.composedPushByTab
        DuoState.shared.pendingComposePush = nil
        DuoState.shared.composedPushByTab.removeValue(forKey: tab)
        defer {
            DuoState.shared.pendingComposePush = prevPending
            DuoState.shared.composedPushByTab = prevPushes
        }
        try onScreen(page, m) { nav in
            let deep = try openPages(nav)
            let before = nav.viewControllers
            try #require(before.count == deep + 1)
            m.stageComposedStart(.chat(profile: withNew ? "home" : "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil), on: tab)
            m.consumePendingComposePush()
            #expect(pages(nav) == deep + 2, "the chat isn't on top of the pages that were open")
            #expect(Array(nav.viewControllers.prefix(deep + 1)) == before, "a page under the chat went")
            if withNew {
                let firstToken = sheetChatRoute(on: tab)?.token
                m.newChatRequest = .init(profile: "work")
                #expect(pages(nav) == deep + 2, "/new didn't take the sheet's chat's place")
                #expect(Array(nav.viewControllers.prefix(deep + 1)) == before, "a page under the chat went after /new")
                #expect(m.newChatRequest == nil)
                let next = sheetChatRoute(on: tab)
                let replaced = next.map { $0.storedID == nil && $0.profile == "work" && $0.token != nil && $0.token != firstToken } ?? false
                #expect(replaced, "/new didn't replace the sheet's chat with the new one")
            }
            let backMessage: Comment = withNew ? "Back doesn't lead to the page before" : "Back doesn't lead to the page the chat was opened on"
            let secondBackMessage: Comment = withNew ? "one more Back doesn't lead to the page before that" : "one more Back doesn't lead to the page before"
            nav.popViewController(animated: false)
            #expect(pages(nav) == deep + 1)
            #expect(nav.topViewController === before[deep], backMessage)
            #expect(DuoState.shared.composedPushByTab[tab] == nil)
            if deep > 0 {
                nav.popViewController(animated: false)
                #expect(pages(nav) == deep)
                #expect(nav.topViewController === before[deep - 1], secondBackMessage)
            }
        }
    }

    /// `/new` typed in a chat that came from the New Message sheet takes that chat's place on that tab, and Back leads to
    /// the page before (tested at the tab's root).
    @Test(arguments: [0]) func newInASheetsChatTakesItsPlace(deep: Int) throws {
        try checkSheetChat(
            on: .settings,
            DuoTabNavigationStack(tab: .settings) { PlainLinks(deep: deep).duoRootToolbar(tab: .settings) },
            withNew: true
        ) { _ in deep }
    }

    /// New Chat on a bot's page opens on Bots, by the same way.
    @Test func newChatOnABotsPageOpensOnBots() throws {
        let m = AppModel()
        m.selectedTab = .bots
        m.composeProfile = "work"
        try onScreen(BotsView(), m) { nav in
            m.nonDuoStartNewChat()
            #expect(pages(nav) == 2)
            #expect(m.selectedTab == .bots && m.newChatRequest == nil)
        }
    }
    #endif
}

#if os(iOS)
/// A page whose first row opens the next one by a plain link, `deep` pages down.
private struct PlainLinks: View {
    var deep: Int
    var body: some View {
        List {
            if deep > 0 { NavigationLink { PlainLinks(deep: deep - 1) } label: { Text("Open") } } else { Text("The last page") }
        }
    }
}
#endif
