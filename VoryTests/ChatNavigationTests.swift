import Foundation
import SwiftUI
import Testing
import VoryCore
@testable import Vory

/// The chat list beside the open chat: selecting replaces, the phone pushes, a fresh chat is
/// never equal to the last fresh one, and routes survive being saved (1.5 iPad and Duo).
@Suite struct ChatNavigationTests {
    @Test func selectingReplacesTheDetailAndPushingAppends() {
        var path = NavigationPath()
        ChatNavigation.push(ChatRoute(storedID: "a"), onto: &path)
        ChatNavigation.push(ChatRoute(storedID: "b"), onto: &path)
        #expect(path.count == 2)
        ChatNavigation.select(ChatRoute(storedID: "c"), in: &path)
        #expect(path.count == 1)
        ChatNavigation.select(RoomRoute(room: Room(roomId: "r1", name: "Ops", members: [], updatedAt: 0), initialText: nil), in: &path)
        #expect(path.count == 1)
    }

    @Test func aFreshChatGetsItsOwnTokenAndAStoredOneDoesNot() {
        let fresh = ChatRoute(storedID: nil, profile: "work")
        let one = ChatNavigation.tokened(fresh), two = ChatNavigation.tokened(fresh)
        #expect(one.token != nil && two.token != nil && one != two)
        let stored = ChatRoute(storedID: "s1")
        #expect(ChatNavigation.tokened(stored) == stored)
    }

    @Test func theSelectionIDNamesTheRowToHighlight() {
        #expect(ChatNavigation.selectionID(of: ChatRoute(storedID: "s1")) == "s1")
        #expect(ChatNavigation.selectionID(of: ChatRoute(storedID: nil)) == nil)
        let room = RoomRoute(room: Room(roomId: "r1", name: "Ops", members: [], updatedAt: 0), initialText: nil)
        #expect(ChatNavigation.selectionID(of: room) == ChatNavigation.selectionID(ofRoom: "r1"))
        #expect(ChatNavigation.selectionID(of: 42) == nil)
    }

    @Test func routesAreSavedWithoutThePickedFiles() throws {
        var route = ChatRoute(storedID: "s1", title: "Disk", profile: "work", initialText: "hi", readOnly: true, cwd: "/srv", token: UUID(), startVoice: true)
        route.initialAttachments = [AttachmentPreview(id: "f", name: "a.pdf", serverPath: nil, kind: .pdf, localURL: nil, byteCount: 3)]
        let back = try JSONDecoder().decode(ChatRoute.self, from: JSONEncoder().encode(route))
        #expect(back.initialAttachments.isEmpty)
        #expect(back.storedID == "s1" && back.title == "Disk" && back.profile == "work" && back.initialText == "hi")
        #expect(back.readOnly && back.cwd == "/srv" && back.token == route.token && back.startVoice)
        let room = RoomRoute(room: Room(roomId: "r1", name: "Ops", members: [], updatedAt: 0), initialText: "go")
        let roomBack = try JSONDecoder().decode(RoomRoute.self, from: JSONEncoder().encode(room))
        #expect(roomBack == room)
    }

    /// #831, #834: the detail column's stack lets a write that empties the path go until it has
    /// shown a chat. A Back or a close comes once the chat is shown, so it's taken; so is every write that keeps one.
    @Test func theDetailLetsAnEmptyingWriteGoOnlyWhileItSettles() {
        #expect(!ChatNavigation.takesDetailWrite(from: 1, to: 0, settling: true))
        #expect(ChatNavigation.takesDetailWrite(from: 1, to: 0, settling: false))
        #expect(ChatNavigation.takesDetailWrite(from: 0, to: 0, settling: true))
        #expect(ChatNavigation.takesDetailWrite(from: 1, to: 1, settling: true))
        #expect(ChatNavigation.takesDetailWrite(from: 0, to: 1, settling: true))
        #expect(ChatNavigation.takesDetailWrite(from: 2, to: 1, settling: true))
    }

    /// The pages a stack on Bots begins with, each as it gets on the path there: a tap in the list, a link, New Message. None of them stands over
    /// another one, also while a chat covers it. That chat does.
    @Test @MainActor func aFirstPageOnBotsKnowsItWhileItsCovered() {
        func any(_ route: some Hashable) -> NavigationPath { NavigationPath([route]) }
        func check(_ name: String, _ route: some Hashable, _ first: NavigationPath) {
            var path = first
            #expect(!ChatNavigation.isOver(route, in: path), "\(name), alone")
            let new = DuoState.ComposedChatRoute(route: ChatNavigation.tokened(ChatRoute(profile: "home"))), linked = ChatRoute(storedID: "over")
            path.append(new)
            #expect(!ChatNavigation.isOver(route, in: path), "\(name), under a new chat")
            #expect(ChatNavigation.isOver(new, in: path), "a new chat over \(name)")
            path = first
            path.append(linked)
            #expect(!ChatNavigation.isOver(route, in: path), "\(name), under a chat from a link")
            #expect(ChatNavigation.isOver(linked, in: path), "a chat from a link over \(name)")
        }
        let chat = ChatRoute(storedID: "a", title: "Disk", profile: "work"), group = Room(roomId: "ops", name: "Ops", members: [], updatedAt: 0)
        let bot = BotsView.BotRoute(bot: ProfileInfo(name: "work"), gateway: InUse(runtime: nil))
        let settings = BotsView.BotSettingsRoute(profile: "work", gateway: InUse(runtime: nil))
        let new = DuoState.ComposedChatRoute(route: ChatNavigation.tokened(ChatRoute(profile: "work")))
        let newGroup = DuoState.ComposedRoomRoute(route: RoomRoute(room: group, initialText: "go"))
        check("a bot's page", bot, any(bot))
        check("a bot's settings", settings, any(settings))
        check("a bot's chat", chat, any(chat))
        check("a chat from a link", chat, NavigationPath([chat]))
        check("a group", group, any(group))
        check("a group from a link", group, NavigationPath([group]))
        check("New Message's chat", new, any(new))
        check("New Message's group", newGroup, any(newGroup))
    }

    /// Only a page over another one has a Back, and it keeps to that while the page above it slides away.
    @Test func aPageKnowsWhetherItStandsOverAnother() {
        let bot = "bot", chat = ChatRoute(storedID: "a"), other = ChatRoute(storedID: "b")
        var path = NavigationPath([bot])
        #expect(!ChatNavigation.isOver(bot, in: path))
        path.append(chat)
        #expect(!ChatNavigation.isOver(bot, in: path), "the first page has a Back while the chat over it goes")
        #expect(ChatNavigation.isOver(chat, in: path))
        path.append(other)
        #expect(ChatNavigation.isOver(bot, in: path), "covered by two pages, nobody sees it")
        #expect(ChatNavigation.isOver(chat, in: path), "the chat in the middle has no Back while the one over it goes")
        #expect(ChatNavigation.isOver(other, in: path))
        path = NavigationPath([other])
        #expect(!ChatNavigation.isOver(other, in: path))
        #expect(!ChatNavigation.isOver(other, in: NavigationPath()))
    }

    /// The bot's page, its Bot Chat, and "Bot page" in More: the same page twice. The upper one has its Back.
    @Test func aPageThatIsInThePathTwiceKeepsItsBack() {
        let bot = "bot", chat = ChatRoute(storedID: "a")
        var path = NavigationPath([bot])
        path.append(chat)
        path.append(bot)
        #expect(ChatNavigation.isOver(bot, in: path))
        path.removeLast()
        #expect(ChatNavigation.isOver(chat, in: path))
        #expect(!ChatNavigation.isOver(bot, in: path))
        var chats = NavigationPath([chat])
        chats.append(bot)
        chats.append(chat)
        #expect(ChatNavigation.isOver(chat, in: chats))
        chats.removeLast()
        #expect(!ChatNavigation.isOver(chat, in: chats))
        // Four deep: the bot's page comes back in with its Back, and only the one at the bottom has none.
        var four = NavigationPath([bot])
        four.append(chat)
        four.append(bot)
        four.append(chat)
        #expect(ChatNavigation.isOver(bot, in: four), "the bot's page has no Back while the chat over it goes")
        four.removeLast(2)
        #expect(!ChatNavigation.isOver(bot, in: four))
    }

    /// #831, #834: on iOS every detail stack settles at mount, also one made empty; on the Mac only one made with a chat open.
    @Test func theDetailSettlesAtMountByPlatform() {
        #expect(ChatNavigation.settlesAtMount(pathCount: 1))
        #expect(ChatNavigation.settlesAtMount(pathCount: 2))
        #if os(iOS)
        #expect(ChatNavigation.settlesAtMount(pathCount: 0))
        #else
        #expect(!ChatNavigation.settlesAtMount(pathCount: 0))
        #endif
    }

    /// #897: a stack made with nothing open asks for one more run at its first chat, and only then.
    @Test @MainActor func aStackMadeEmptyAsksOnceAtItsFirstChat() {
        let read = FirstChatRead(madeWithChat: false)
        #expect(!read.take(pathCount: 0))
        #expect(read.take(pathCount: 1))
        #expect(!read.take(pathCount: 1))
        #expect(!read.take(pathCount: 0))
        #expect(!read.take(pathCount: 1))
    }

    @Test @MainActor func aStackMadeWithAChatNeverAsks() {
        let read = FirstChatRead(madeWithChat: true)
        #expect(!read.take(pathCount: 1))
        #expect(!read.take(pathCount: 0))
        #expect(!read.take(pathCount: 1))
    }

    @Test func theNewChatPrefillRidesTheRouteButIsNotSaved() throws {
        // #875: the "Ask in a New Chat" words wait in the composer, and the composer draft
        // already keeps them — a route saved and restored does not carry them a second time.
        let route = ChatRoute(storedID: nil, profile: "work", initialText: "sent now", prefillText: "kept waiting")
        let back = try JSONDecoder().decode(ChatRoute.self, from: JSONEncoder().encode(route))
        #expect(back.prefillText == nil)
        #expect(back.initialText == "sent now")
        #expect(back.profile == "work")
    }
}
