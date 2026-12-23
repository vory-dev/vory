#if os(macOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// What the Mac's menus do while the app is locked, and on a page that only shows its chat. The lock lies over pages that stay
/// up, so the menus have to ask it themselves. The gateway is the test's own and keeps what it's asked; so are the lock's
/// settings. The lock shuts as it does after a sleep, and nothing here asks to open it.
@MainActor @Suite struct MacLockedMenuTests {
    private final class Gateway {
        var asked: [String] = []
    }

    private func runtime() -> GatewayRuntime {
        GatewayRuntime(connection: .demo, store: .demoOnly(), transport: .demo(DemoGateway(pace: .quick)))
    }
    private func session(_ id: String, cards: [PendingCard], on gateway: Gateway) -> ChatSession {
        let chat = ChatSession(runtime: runtime(), storedID: id, title: nil)
        chat.gatewayStandIn = { method, params in
            gateway.asked.append([id, method, params["request_id"]?.stringValue ?? "-", params["choice"]?.stringValue ?? "-"].joined(separator: " "))
            return .object([:])
        }
        chat.cards = cards
        return chat
    }
    private func approval(_ request: String) -> PendingCard {
        PendingCard(id: request, method: "approval", params: ["request_id": .string(request), "session_id": "s1", "command": "ls"], viaApprovalRPC: true)
    }

    private func window(_ chat: ChatSession? = nil, readOnly: Bool = false) async throws -> AppModel {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        model.selectedTab = .chats
        if let chat {
            model.chatAppeared(chat, page: UUID(), tab: .chats, chatsRoute: ChatRoute(storedID: chat.storedID, title: nil, readOnly: readOnly))
        }
        return model
    }
    private func shut(_ model: AppModel) throws {
        try #require(!model.lock.isLocked)
        model.lock.didEnterBackground(at: .now - .seconds(60))
        model.lock.willEnterForeground()
        try #require(model.lock.isLocked)
    }

    @Test func whileLockedTheChatMenuHasNoChat() async throws {
        let chat = session("open", cards: [approval("a1")], on: Gateway()), model = try await window(chat), menu = MacChatMenu(model: model)
        try #require(menu.chat === chat && menu.ownChat === chat && menu.approval?.card.id == "a1" && menu.startsVoice)
        try shut(model)
        #expect(menu.chat == nil, "Copy and Speak would read a chat behind the lock")
        #expect(menu.ownChat == nil, "Stop would stop a chat behind the lock")
        #expect(menu.approval == nil, "an approval is offered behind the lock")
        #expect(!menu.startsVoice, "voice mode would start behind the lock")
    }

    /// The menu was drawn with the approval, then the app locked. Once it's open the same answer goes out.
    @Test(arguments: ["once", "deny"]) func anApprovalTakenBeforeTheLockIsNotAnswered(choice: String) async throws {
        let gateway = Gateway(), chat = session("open", cards: [approval("a1")], on: gateway), model = try await window(chat), menu = MacChatMenu(model: model)
        let shown = try #require(menu.approval)
        try shut(model)
        await menu.answer(shown, choice)
        #expect(gateway.asked == [], "an approval was answered behind the lock")
        #expect(chat.cards.count == 1)
        model.lock.isEnabled = false
        gateway.asked = []
        chat.cards = [approval("a1")]
        await menu.answer(shown, choice)
        #expect(gateway.asked == ["open approval.respond a1 \(choice)"], "the answer didn't go out with the app open")
    }

    /// The rest of the Chat menu, Settings and the Board's: no gateway, no board, and a request chosen just then is dropped.
    @Test func whileLockedTheOtherMenusAskForNothing() async throws {
        let rt = runtime()
        await rt.start()
        defer { Task { await rt.stop() } }
        let model = try await window(), menus = MacMenus(model: model, gateway: rt)
        model.selectedTab = .kanban
        var asked: [String] = []
        menus.ask { asked.append("open") }
        await menus.board?.refresh()
        let reads = rt.kanban.reads
        try #require(menus.runtime === rt && menus.boardInFront && menus.board != nil && reads > 0 && asked == ["open"])
        try shut(model)
        menus.ask { asked.append("locked") }
        await menus.board?.refresh()
        #expect(asked == ["open"])
        #expect(rt.kanban.reads == reads, "the board was read behind the lock")
        #expect(menus.runtime == nil)
        #expect(!menus.boardInFront)
        #expect(menus.board == nil)
    }

    /// Another bot's chat, opened from a notice: its words may be copied and read aloud, the rest is its owner's.
    @Test func aPageThatOnlyShowsItsChatOffersNoAnswer() async throws {
        let gateway = Gateway(), chat = session("other", cards: [approval("a1")], on: gateway)
        let menu = MacChatMenu(model: try await window(chat, readOnly: true))
        #expect(menu.chat === chat)
        #expect(menu.ownChat == nil, "Stop would stop another bot's chat")
        #expect(menu.approval == nil, "another bot's approval is offered")
        #expect(!menu.startsVoice, "voice mode would start on another bot's chat")
        await menu.answer(.init(chat: chat, card: chat.cards[0]), "once")
        #expect(gateway.asked == [], "another bot's approval was answered")
    }

    /// The chat shows its first card only: an approval behind a question isn't on screen yet.
    @Test func anApprovalBehindAnotherCardWaitsItsTurn() async throws {
        let question = PendingCard(id: "q1", method: "clarify", params: ["question": "Which branch?"])
        let gateway = Gateway(), chat = session("open", cards: [question, approval("a1")], on: gateway)
        let menu = MacChatMenu(model: try await window(chat))
        #expect(menu.approval == nil, "an approval that isn't on screen is offered")
        await menu.answer(.init(chat: chat, card: approval("a1")), "once")
        #expect(gateway.asked == [], "an approval that isn't on screen was answered")
        chat.cards = [approval("a1")]
        #expect(menu.approval?.card.id == "a1")
    }
}
#endif
