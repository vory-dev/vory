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
