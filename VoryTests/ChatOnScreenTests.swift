import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// #615: across a fold SwiftUI can show the same chat on two pages for a moment, in either order; the chat stays the one on
/// screen while any page still shows it, and only the last page's going clears it, as one page's going always did.
@MainActor @Suite struct ChatOnScreenTests {
    private func chat(_ storedID: String) throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        return ChatSession(runtime: rt, storedID: storedID, title: nil)
    }

    @Test func aPageGoingLeavesTheChatWhileAnotherShowsIt() throws {
        let c = try chat("s1")
        let a = UUID(), b = UUID()
        // Either page appearing first, and either going first.
        for (first, second) in [(a, b), (b, a)] {
            for (goes, stays) in [(a, b), (b, a)] {
                let m = AppModel()
                m.chatAppeared(c, page: first)
                m.chatAppeared(c, page: second)
                #expect(m.chatGone(c, page: goes))
                #expect(m.visibleChat === c && m.visibleChatID == "s1")
                #expect(!m.chatGone(c, page: stays))
                #expect(m.visibleChat == nil && m.visibleChatID == nil)
            }
        }
    }

    /// The order seen on the Duo, from closed to its side: the closed page goes, the page beside the list and a full-width
    /// one appear, and the full-width one goes.
    @Test func theFoldFromClosedToItsSide() throws {
        let c = try chat("s1")
        let m = AppModel()
        let closed = UUID(), beside = UUID(), full = UUID()
        m.chatAppeared(c, page: closed)
        #expect(!m.chatGone(c, page: closed))
        #expect(m.visibleChat == nil)
        m.chatAppeared(c, page: beside)
        m.chatAppeared(c, page: full)
        #expect(m.chatGone(c, page: full))
        #expect(m.visibleChat === c && m.visibleChatID == "s1")
    }

    /// Another chat's page going leaves the chat on screen as it is, as before.
    @Test func anotherChatGoingLeavesTheOneOnScreen() throws {
        let x = try chat("s1"), y = try chat("s2")
        let m = AppModel()
        let p = UUID(), q = UUID()
        m.chatAppeared(x, page: p)
        m.chatAppeared(y, page: q)
        #expect(!m.chatGone(x, page: p))
        #expect(m.visibleChat === y && m.visibleChatID == "s2")
        #expect(!m.chatGone(y, page: q))
        #expect(m.visibleChat == nil && m.visibleChatID == nil)
    }

    /// #986: the gateway can give a chat another id while its page is up (one it compacted, attached again). The chat on screen
    /// goes by the id it has now, and Back clears it: by the id noted as its page came up, a chat was still on screen over the
    /// list, and the app kept that one to reopen.
    @Test func aChatWithANewIDIsTheOneOnScreenAndGoesWithItsPage() async throws {
        let c = try chat("s1")
        let m = AppModel()
        let p = UUID()
        m.chatAppeared(c, page: p)
        await c.apply(snapshot: ["session_id": "rt1", "stored_session_id": "s1-next", "messages": []])
        try #require(c.storedID == "s1-next", "the chat kept its id")
        #expect(m.visibleChat === c && m.visibleChatID == "s1-next", "the chat on screen goes by its old id")
        #expect(!m.chatGone(c, page: p))
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "a chat is on screen without a page")
    }

    /// #945, the order seen as one column turns to two with a chat over another: the one in front comes up, then the one
    /// underneath, which goes again. The old page of the one in front goes before all that, or last but one.
    @Test(arguments: [true, false]) func aPageUnderneathComingAndGoingLeavesTheOneInFront(oldPageGoesFirst: Bool) throws {
        let under = try chat("s1"), front = try chat("s2")
        let m = AppModel()
        let old = UUID(), new = UUID(), covered = UUID()
        m.chatAppeared(front, page: old)
        if oldPageGoesFirst { #expect(!m.chatGone(front, page: old)) }
        m.chatAppeared(front, page: new)
        m.chatAppeared(under, page: covered)
        if !oldPageGoesFirst { #expect(m.chatGone(front, page: old)) }
        #expect(!m.chatGone(under, page: covered), "another page shows the chat underneath")
        #expect(m.visibleChat === front && m.visibleChatID == "s2", "the chat in front isn't the one on screen, with its page still up")
        #expect(!m.chatGone(front, page: new))
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "a chat is on screen without a page")
    }

    /// Back from a chat to the one underneath: that one is on screen once its page is, not before.
    @Test(arguments: [true, false]) func backToTheChatUnderneathWaitsForItsPage(itsPageComesFirst: Bool) throws {
        let under = try chat("s1"), front = try chat("s2")
        let m = AppModel()
        let below = UUID(), above = UUID()
        m.chatAppeared(under, page: below)
        m.chatAppeared(front, page: above)
        #expect(!m.chatGone(under, page: below))
        if itsPageComesFirst {
            m.chatAppeared(under, page: below)
            #expect(!m.chatGone(front, page: above))
        } else {
            #expect(!m.chatGone(front, page: above))
            #expect(m.visibleChat == nil && m.visibleChatID == nil, "the chat underneath is on screen before its page")
            m.chatAppeared(under, page: below)
        }
        #expect(m.visibleChat === under && m.visibleChatID == "s1")
    }

    /// #945, where a tab's pages stay up while another tab is in front (everywhere but on the Duo): a chat left open on Home
    /// isn't on screen once a chat on Chats went, nor while the next one there can't be opened. The other way round too.
    @Test(arguments: [true, false]) func aChatLeftOpenOnAnotherTabDoesntTakeOver(leftOnHome: Bool) throws {
        let left = try chat("s1"), here = try chat("s2")
        let m = AppModel()
        let p = UUID(), q = UUID()
        m.selectedTab = leftOnHome ? .dashboard : .chats
        m.chatAppeared(left, page: p)
        m.selectedTab = leftOnHome ? .chats : .dashboard
        m.chatAppeared(here, page: q)
        #expect(m.visibleChat === here && m.visibleChatID == "s2", "the chat left open on the other tab is the one on screen")
        #expect(!m.chatGone(here, page: q))
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "the chat left open on the other tab is on screen after Back")
        // The next chat is asked for and can't be opened: it has its place in the path, and no page says it appeared.
        if leftOnHome { m.chatPath = NavigationPath([ChatRoute(storedID: "s3")]) }
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "… while the next one can't be opened")
        // Back on the other tab, the one left open goes.
        m.selectedTab = leftOnHome ? .dashboard : .chats
        #expect(!m.chatGone(left, page: p))
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "a chat is on screen without a page")
    }

    /// #945: a chat opened on Home takes a while, and Chats is in front as its page reports it. It's still Home's: as a chat on
    /// Chats goes, it isn't on screen.
    @Test func aChatThatOpensBehindAnotherTabIsItsOwnTabs() throws {
        let late = try chat("s1"), here = try chat("s2")
        let m = AppModel()
        let p = UUID(), q = UUID()
        m.selectedTab = .chats
        m.chatAppeared(late, page: p, tab: .dashboard)
        m.chatAppeared(here, page: q, tab: .chats)
        #expect(m.visibleChat === here && m.visibleChatID == "s2")
        #expect(!m.chatGone(here, page: q))
        #expect(m.visibleChat == nil && m.visibleChatID == nil, "the chat that opened behind Chats is on screen after Back")
    }

    /// A page appearing again (back from a page pushed over it) counts once.
    @Test func aPageAppearingAgainCountsOnce() throws {
        let c = try chat("s1")
        let m = AppModel()
        let p = UUID()
        m.chatAppeared(c, page: p)
        m.chatAppeared(c, page: p)
        #expect(!m.chatGone(c, page: p))
        #expect(m.visibleChat == nil && m.visibleChatID == nil)
        m.chatAppeared(c, page: p)
        #expect(m.visibleChat === c)
    }
}

extension AppModel {
    /// For the tests: a page on the tab in front.
    func chatAppeared(_ chat: ChatSession, page: UUID, chatsRoute: ChatRoute? = nil) {
        chatAppeared(chat, page: page, tab: selectedTab, chatsRoute: chatsRoute)
    }
}
