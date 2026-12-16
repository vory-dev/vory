import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// What the chat list is asked to open from outside: taken when the list is there, once, and again when asked for again.
@MainActor @Suite struct WaitingRouteTests {
    private let chat = "20261014_093500_sprout", other = "20261012_190000_pixel1"
    private func model(asking id: String) -> AppModel {
        let m = AppModel()
        m.openStoredChat(id: id, profile: nil)
        return m
    }
    /// What the list does with a chat it takes: puts it on the path, over what is there or in its place, then says it's coming.
    private func open(_ id: String, in m: AppModel, inPlace: Bool = false) -> Bool {
        guard let r = m.takeRoute(gatewayUp: true) else { return false }
        if inPlace { m.chatPath = NavigationPath([r.storedSessionID]) } else { m.chatPath.append(r.storedSessionID) }
        m.comingChat = .stored(r.storedSessionID)
        return r.storedSessionID == id
    }
    private func someChat() throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: nil, title: nil)
    }

    @Test func aListMadeAfterTheRequestTakesItAndOneMadeAnewFindsNothing() {
        let m = model(asking: chat)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
        #expect(m.pendingRoute == nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
    }

    @Test func aRequestWaitsForAGateway() {
        let m = model(asking: chat)
        #expect(m.takeRoute(gatewayUp: false) == nil)
        #expect(m.pendingRoute?.storedSessionID == chat)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
    }

    @Test func theChatOnScreenIsNotOpenedOverItself() {
        let m = model(asking: chat)
        m.visibleChatID = chat
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(m.pendingRoute == nil)
        m.openStoredChat(id: other, profile: nil)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == other)
    }

    /// The reopening at launch names the chat's title, bot and gateway; a link has only its id. One chat all the same.
    @Test func theSameChatAskedForInTwoFormsIsOpenedOnce() {
        let m = AppModel()
        m.pendingRoute = PendingRoute(connectionID: UUID(), storedSessionID: chat, profile: "default", title: "Soil")
        #expect(open(chat, in: m))
        m.pendingRoute = PendingRoute(storedSessionID: chat)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(m.pendingRoute == nil)
        m.pendingRoute = PendingRoute(storedSessionID: other)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == other)
    }

    /// #448, and the same after a chat that couldn't be opened: once nothing is open, the same one opens again.
    @Test func theSameChatOpensAgainOnceThePathIsEmpty() {
        let m = model(asking: chat)
        #expect(open(chat, in: m))
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
    }

    /// A group chat's page never says it's on screen, so Back to one from a chat that couldn't be opened has to be enough.
    @Test func theSameChatOpensAgainAfterBackToAGroupChat() {
        let m = model(asking: chat)
        m.chatPath.append("a group chat")
        #expect(open(chat, in: m))
        #expect(m.chatPath.count == 2)
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(m.chatPath.count == 1)
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
    }

    /// Beside the list there is no Back: another row takes the place of the chat that couldn't be opened.
    @Test func theSameChatOpensAgainAfterAnotherTookItsPlace() {
        let m = model(asking: chat)
        #expect(open(chat, in: m, inPlace: true))
        m.chatPath = NavigationPath(["a group chat"])
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m, inPlace: true))
    }

    /// The chat that takes the place of two is on its way all the same, and a stack that writes the same path back changes nothing.
    @Test func aChatInPlaceOfTwoIsStillComing() {
        let m = model(asking: chat)
        m.chatPath = NavigationPath([other, "a group chat"])
        #expect(open(chat, in: m, inPlace: true))
        #expect(m.chatIsComing)
        m.chatPath = NavigationPath([chat])
        #expect(m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(!open(chat, in: m, inPlace: true))
    }

    /// The reopening at launch steps aside while `chatIsComing`: from Siri's word until the new chat is on screen.
    @Test func aNewChatIsTakenOnceAndComingUntilItIsOnScreen() throws {
        let m = AppModel()
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        #expect(!m.chatIsComing)
        m.requestNewChat(profile: nil)
        #expect(m.selectedTab == .chats)
        #expect(m.chatIsComing)
        #expect(m.takeNewChat(gatewayUp: false) == nil)
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        #expect(m.newChatAsk == nil)
        m.chatPath.append("a new chat")
        m.comingChat = .new
        #expect(m.chatIsComing)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        m.chatAppeared(try someChat(), page: UUID())
        #expect(!m.chatIsComing)
    }

    @Test func aNewChatThatNeverCameEndsWithBack() {
        let m = AppModel()
        m.requestNewChat(profile: nil)
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        m.chatPath.append("a new chat")
        m.comingChat = .new
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(!m.chatIsComing)
    }

    @Test func voiceModeIsTakenOnceAndKeptForItsChat() {
        let m = AppModel()
        m.requestVoiceMode()
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        #expect(m.voiceModeWanted)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }

    @Test func aNewChatNobodyTookInTimeNeverStarts() throws {
        let m = AppModel()
        m.requestVoiceMode()
        let ask = try #require(m.newChatAsk)
        #expect(m.takeNewChat(gatewayUp: true, now: ask.at.addingTimeInterval(20)) == nil)
        #expect(!m.chatIsComing && !m.voiceModeRequested)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }

    @Test func aNewChatIsDroppedWithAnotherPageInFront() {
        let m = AppModel()
        m.requestVoiceMode()
        m.selectedTab = .dashboard
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        #expect(!m.chatIsComing && !m.voiceModeRequested)
        m.selectedTab = .chats
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }
}
