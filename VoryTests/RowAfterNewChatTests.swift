#if os(iOS)
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// #949: New Chat in an open chat puts the new one into its page, and the path keeps the words of the one before. Beside the
/// list that one's row asks for the path that's there already, and nothing opened. The Chats page stands here as in
/// `NewChatOnceTests`, with New Chat asked for as the top bar asks for it.
@MainActor @Suite(.serialized) struct RowAfterNewChatTests {
    /// What asks for a chat: its row names it and its bot, a link knows its id only.
    enum Way: String, CaseIterable { case row = "its row", link = "a link" }

    /// The Chats page up with a stored chat of the bot "home" opened, shown on it.
    private func withAChatOpen(by way: Way = .row, wide: Bool = true, _ body: (ChatsPage, ChatSession) async throws -> Void) async throws {
        try await SharedSessionGate.run {
            let page = try await ChatsPage(wide: wide)
            let before = MorphState.shared.chat
            do {
                let first = try await page.runtime.newChat(profile: "home")
                try #require(first.profile == "home")
                ask(for: first, by: way, on: page, wide: wide)
                try await shown(first, on: page)
                try #require(page.gateway.made == 1 && page.model.chatPath.count == 1)
                try await body(page, first)
            } catch { MorphState.shared.chat = before; await page.close(); throw error }
            MorphState.shared.chat = before
            await page.close()
        }
    }

    private func ask(for chat: ChatSession, by way: Way, on page: ChatsPage, wide: Bool = true) {
        switch way {
        case .row: tap(chat, on: page, wide: wide)
        case .link: page.model.openStoredChat(id: chat.storedID, profile: nil)
        }
    }

    /// A tap on a chat's row: what the list does with it. The row has the chat's own id and bot, unless others are given.
    private func tap(_ chat: ChatSession, id: String? = nil, bot: String? = nil, readOnly: Bool = false, on page: ChatsPage, wide: Bool = true) {
        let model = page.model
        let route = ChatRoute(storedID: id ?? chat.storedID, title: "Soil", profile: bot ?? chat.profile, readOnly: readOnly)
        model.openInChats(route, path: Binding(get: { model.chatPath }, set: { model.chatPath = $0 }), beside: wide)
    }

    private func shown(_ chat: ChatSession, on page: ChatsPage) async throws {
        try await page.until("the chat \(chat.storedID) on the page") { page.model.visibleChat === chat && page.isUp(.chat) }
        try await page.settle()
        try #require(page.model.visibleChat === chat && page.isUp(.chat), "the chat \(chat.storedID) didn't stay on the page")
    }

    /// New Chat, as the top bar asks the page of `chat` for it. Gives the new one, shown in that page.
    private func pressNewChat(in chat: ChatSession, on page: ChatsPage) async throws -> ChatSession {
        let path = page.model.chatPath, made = page.gateway.made
        MorphState.shared.chat = chat
        page.model.chatRequest = .init(.newChat)
        try await page.until("the new chat on the page") { page.gateway.made == made + 1 && page.model.visibleChat.map { $0 !== chat } ?? false }
        try await page.settle()
        let fresh = try #require(page.model.visibleChat)
        try #require(fresh !== chat && page.model.chatPath == path, "New Chat didn't put its chat into the page")
        return fresh
    }

    /// Nothing opens by `act`: the path and the page are the same ones after it, with the same chat.
    private func staysAsItIs(_ page: ChatsPage, _ what: String, _ act: () -> Void) async throws {
        let path = page.model.chatPath, up = page.signs(of: .chat), chat = page.model.visibleChat
        try #require(up.count == 1 && chat != nil, "no page to judge: \(what)")
        act()
        try await page.settle()
        let now = page.signs(of: .chat)
        #expect(page.model.chatPath == path, "another path: \(what)")
        #expect(now.count == 1 && now.first === up.first, "another page: \(what)")
        #expect(page.model.visibleChat === chat, "another chat: \(what)")
        #expect(page.model.comingChat == nil, "a chat is said to be on its way: \(what)")
    }

    @Test(arguments: Way.allCases, Way.allCases) func theChatBeforeComesAgain(opened: Way, asked: Way) async throws {
        try await withAChatOpen(by: opened) { page, first in
            _ = try await pressNewChat(in: first, on: page)
            ask(for: first, by: asked, on: page)
            try await shown(first, on: page)
            #expect(page.model.chatPath.count == 1)
            // It's the chat of the page now, however it's asked for again.
            for way in Way.allCases { try await staysAsItIs(page, way.rawValue) { ask(for: first, by: way, on: page) } }
            #expect(page.gateway.made == 2)
        }
    }

    /// The same after the page was made anew, twice: it still has the new chat, and the row still opens the one before.
    @Test func afterAPageMadeAnewToo() async throws {
        try await withAChatOpen { page, first in
            let fresh = try await pressNewChat(in: first, on: page)
            for _ in 0..<2 { try await page.turnToAPageMadeAnew() }
            try #require(page.model.visibleChat === fresh, "the page made anew has another chat")
            tap(first, on: page)
            try await shown(first, on: page)
            #expect(page.model.chatPath.count == 1 && page.gateway.made == 2)
        }
    }

    /// Again and again: each New Chat, and the row after it.
    @Test func everyTime() async throws {
        try await withAChatOpen { page, first in
            for _ in 0..<2 {
                let fresh = try await pressNewChat(in: first, on: page)
                tap(first, on: page)
                try await shown(first, on: page)
                tap(fresh, on: page)
                try await shown(fresh, on: page)
                tap(first, on: page)
                try await shown(first, on: page)
                #expect(page.model.chatPath.count == 1)
            }
            #expect(page.gateway.made == 3)
        }
    }

    /// The list has the new chat by then: its row is the chat on the page.
    @Test func theNewChatsOwnRowLeavesItsPage() async throws {
        try await withAChatOpen { page, first in
            let fresh = try await pressNewChat(in: first, on: page)
            try await staysAsItIs(page, "its row") { tap(fresh, on: page) }
            tap(first, on: page)
            try await shown(first, on: page)
        }
    }

    @Test func theRowOfTheChatOnThePageLeavesIt() async throws {
        try await withAChatOpen { page, first in
            try await staysAsItIs(page, "its row") { tap(first, on: page) }
            #expect(page.gateway.made == 1)
        }
    }

    @Test func soItDoesAfterALink() async throws {
        try await withAChatOpen(by: .link) { page, first in
            try await staysAsItIs(page, "its row") { tap(first, on: page) }
            #expect(page.gateway.made == 1)
        }
    }

    enum Other: String, CaseIterable { case bot = "another bot", readOnly = "only to be read", gateway = "another gateway in use" }

    /// What isn't the page that's there gets one anew, with New Chat's chat on it too.
    @Test(arguments: Other.allCases, [false, true]) func askedForOtherwiseItIsAPageAnew(other: Other, afterNewChat: Bool) async throws {
        try await withAChatOpen { page, first in
            var chat = first
            if afterNewChat { chat = try await pressNewChat(in: first, on: page) }
            let id = chat.storedID, path = page.model.chatPath, up = page.signs(of: .chat)
            try #require(up.count == 1, "no page to judge")
            var second: GatewayRuntime?
            switch other {
            case .bot: tap(chat, bot: "work", on: page)
            case .readOnly: tap(chat, readOnly: true, on: page)
            case .gateway:
                let its = try await ChatsPage.gateway("second").0
                second = its
                page.model.takeForTests(its)
                tap(chat, on: page)
            }
            #expect(page.model.chatPath != path && page.model.chatPath.count == 1, "the path stayed")
            try await page.until("a page made anew, with the chat on the gateway in use") {
                let now = page.signs(of: .chat)
                return now.count == 1 && now.first !== up.first
                    && page.model.visibleChat?.storedID == id && page.model.visibleChat?.runtime === page.model.runtime
            }
            await second?.stop()
        }
    }

    /// The gateway gave the chat another id. The row has the one before until the list is read again. New Chat has nothing to
    /// do with it: it's the same chat.
    @Test func aChatWithANewIDStaysOnItsPage() async throws {
        try await withAChatOpen { page, first in
            let before = first.storedID
            await first.apply(snapshot: ["stored_session_id": .string(before + "-next")])
            try #require(first.storedID == before + "-next", "the chat kept its id")
            try await page.settle()
            try await staysAsItIs(page, "the row as it was") { tap(first, id: before, on: page) }
            try await staysAsItIs(page, "the row read again") { tap(first, on: page) }
        }
    }

    /// One column: the list comes back first, and the row opens its chat over it.
    @Test func inOneColumnAfterBack() async throws {
        try await withAChatOpen(wide: false) { page, first in
            _ = try await pressNewChat(in: first, on: page)
            page.model.chatPath = NavigationPath()
            try await page.until("the list") { !page.isUp(.chat) }
            try await page.settle()
            tap(first, on: page, wide: false)
            try await shown(first, on: page)
            #expect(page.model.chatPath.count == 1 && page.gateway.made == 2)
        }
    }
}
#endif
