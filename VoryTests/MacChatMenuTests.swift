#if os(macOS)
import Foundation
import Observation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// The Mac's Chat menu acts on the chat that's seen. The window keeps every page up, so a chat opened on Home is still there
/// behind Chats, and it came up last. The gateway is the test's own: it keeps what it's asked, and nothing goes anywhere else.
@MainActor @Suite struct MacChatMenuTests {
    /// What the gateway was asked: whose call it was, the method, the request and the choice.
    private final class Gateway {
        var asked: [String] = []
    }

    private let domain = "dev.vory.tests.chatmenu." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    private func chat(_ id: String, waiting: Bool, on gateway: Gateway) throws -> ChatSession {
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [])
        let chat = ChatSession(runtime: GatewayRuntime(connection: .demo, store: store), storedID: id, title: nil)
        chat.gatewayStandIn = { method, params in
            gateway.asked.append([id, method, params["request_id"]?.stringValue ?? "-", params["choice"]?.stringValue ?? "-"].joined(separator: " "))
            return .object([:])
        }
        if waiting { chat.cards = [approval("\(id)-1")] }
        return chat
    }
    private func approval(_ request: String) -> PendingCard {
        PendingCard(id: request, method: "approval", params: ["request_id": .string(request), "session_id": "s1", "command": "ls"], viaApprovalRPC: true)
    }

    private let besidePage = UUID()
    private func route(_ id: String) -> ChatRoute { ChatRoute(storedID: id, title: nil) }

    /// Chats with `beside` open on it, or nothing, after `home` was opened on Home.
    private func window(beside: ChatSession?, home: ChatSession) -> AppModel {
        let model = AppModel(lock: AppLock(defaults: UserDefaults(suiteName: domain)!))
        model.selectedTab = .chats
        if let beside {
            model.chatPath = NavigationPath([route(beside.storedID)])
            model.chatAppeared(beside, page: besidePage, tab: .chats, chatsRoute: route(beside.storedID))
        }
        model.selectedTab = .dashboard
        model.chatAppeared(home, page: UUID(), tab: .dashboard)
        model.selectedTab = .chats
        return model
    }

    @Test(arguments: ["once", "deny"]) func theAnswerGoesToTheChatThatIsSeen(choice: String) async throws {
        defer { clear() }
        let gateway = Gateway(), seen = try chat("seen", waiting: true, on: gateway), hidden = try chat("hidden", waiting: true, on: gateway)
        let menu = MacChatMenu(model: window(beside: seen, home: hidden))
        #expect(menu.chat === seen, "the menu acts on a chat that isn't seen")
        await menu.answer(menu.approval, choice)
        #expect(gateway.asked.filter { $0.contains("approval.respond") } == ["seen approval.respond seen-1 \(choice)"])
        #expect(seen.cards.isEmpty && hidden.cards.map(\.id) == ["hidden-1"])
    }

    @Test func anApprovalOfAChatThatIsNotSeenIsNotOffered() async throws {
        defer { clear() }
        let gateway = Gateway(), seen = try chat("seen", waiting: false, on: gateway), hidden = try chat("hidden", waiting: true, on: gateway)
        for beside in [seen, nil] {
            let menu = MacChatMenu(model: window(beside: beside, home: hidden))
            #expect(menu.chat === beside)
            #expect(menu.approval == nil, "offered with \(beside == nil ? "no chat" : "another chat") on Chats")
            await menu.answer(menu.approval, "once")
        }
        #expect(gateway.asked == [])
        #expect(hidden.cards.count == 1)
    }

    /// A notification brings up Chats. For the chat left open on Home, that chat opens there too and the menu is its own as soon
    /// as it's seen, not before. For the one open on Chats already, nothing opens and no page comes up: the menu is that one's.
    @Test(arguments: ["hidden", "seen"]) func afterANotificationTheMenuIsForTheChatThatIsSeen(id: String) throws {
        defer { clear() }
        let gateway = Gateway(), seen = try chat("seen", waiting: true, on: gateway), hidden = try chat("hidden", waiting: true, on: gateway)
        let model = window(beside: seen, home: hidden), menu = MacChatMenu(model: model)
        model.selectedTab = .dashboard
        model.openStoredChat(id: id, profile: nil)
        let taken = model.takeRoute(gatewayUp: true)
        #expect(taken?.storedSessionID == (id == "hidden" ? "hidden" : nil))
        #expect(menu.chat === seen && menu.approval?.card.id == "seen-1", "the menu is for a chat that isn't seen")
        guard id == "hidden" else { return }
        model.chatPath = NavigationPath([route("hidden")])
        model.chatAppeared(hidden, page: UUID(), tab: .chats, chatsRoute: route("hidden"))
        model.chatGone(seen, page: besidePage)
        #expect(menu.chat === hidden && menu.approval?.card.id == "hidden-1")
    }

    /// Between the menu being drawn and the key, another chat comes to the front, or another approval takes the card's place.
    @Test(arguments: ["the chat", "the card"]) func anAnswerToSomethingElseByNowIsNotSent(changes: String) async throws {
        defer { clear() }
        let gateway = Gateway(), seen = try chat("seen", waiting: true, on: gateway), hidden = try chat("hidden", waiting: false, on: gateway)
        let model = window(beside: seen, home: hidden), menu = MacChatMenu(model: model), next = try chat("next", waiting: true, on: gateway)
        let shown = try #require(menu.approval)
        try #require(shown.chat === seen)
        if changes == "the chat" {
            model.chatAppeared(next, page: UUID(), tab: .chats)
        } else {
            seen.cards = [approval("seen-2")]
        }
        try #require(menu.approval?.card.id == (changes == "the chat" ? "next-1" : "seen-2"))
        await menu.answer(shown, "once")
        #expect(gateway.asked == [], "an approval was answered that the menu didn't show")
        #expect(seen.cards.count == 1 && next.cards.count == 1)
    }

    /// The menu is drawn anew as a page comes or goes and as another page is chosen, and not for what a chat's reply writes.
    @Test func theMenuHearsOfPagesAndNotOfReplies() throws {
        defer { clear() }
        final class Heard: @unchecked Sendable { var change = false }
        let gateway = Gateway(), seen = try chat("seen", waiting: false, on: gateway), hidden = try chat("hidden", waiting: false, on: gateway)
        let model = window(beside: seen, home: hidden), menu = MacChatMenu(model: model), page = UUID()
        let next = try chat("next", waiting: false, on: gateway)
        func hears(_ change: () -> Void) -> Bool {
            let heard = Heard()
            withObservationTracking { _ = menu.chat } onChange: { heard.change = true }
            change()
            return heard.change
        }
        let reply = hears { seen.items.append(TranscriptItem(id: "r1", kind: .assistant(text: "One", reasoning: nil, streaming: true))) }
        #expect(!reply, "the menu is drawn anew for a reply's words")
        let comes = hears { model.chatAppeared(next, page: page, tab: .chats) }
        #expect(comes && menu.chat === next)
        let goes = hears { model.chatGone(next, page: page) }
        #expect(goes && menu.chat === seen)
        let leaves = hears { model.selectedTab = .dashboard }
        #expect(leaves && menu.chat == nil)
        let returns = hears { model.selectedTab = .chats }
        #expect(returns && menu.chat === seen)
        withExtendedLifetime((next, hidden)) {}
    }
}
#endif
