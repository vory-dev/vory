#if os(iOS)
import Foundation
import SwiftUI
import Testing
import VoryCore
@testable import Vory

/// The rules of the Bots tab's two columns that no screen is needed for (#725).
@MainActor struct BotsColumnsTests {
    /// Bots' list is as wide as Chats': 340 over the page, up to the fold where there is one, else 380 or less.
    @Test func theColumnIsAsWideAsInChats() {
        func ideal(_ overlays: Bool, _ window: CGFloat, _ fold: CGFloat?) -> CGFloat { ChatsSplitPage.listWidth(overlays: overlays, window: window, atFold: fold).ideal }
        #expect(ideal(true, 669, nil) == 340)
        #expect(ideal(true, 669, 456) == 340)
        #expect(ideal(false, 951, nil) == 380)
        #expect(ideal(false, 951, 456) == 456)
        #expect(ideal(false, 700, nil) == 294)
        #expect(ideal(false, 500, nil) == 280)
    }

    /// The marked row goes with the page, and a new chat over it is nobody's until Back.
    @Test func theMarkedRowGoesWithItsPage() {
        let box = DuoState.TabPathBox(), home = UUID()
        box.path.append("a bot's chat")
        box.first = ("bot.gizmo", home, "its chat")
        #expect(box.marked(on: home) == "bot.gizmo")
        box.path.append("a new chat")
        box.newAt = box.path.count
        #expect(box.marked(on: home) == nil)
        box.path.append("a page over the new chat")
        #expect(box.marked(on: home) == nil)
        box.path.removeLast(2)
        #expect(box.marked(on: home) == "bot.gizmo")
        box.path = NavigationPath()
        #expect(box.first == nil && box.marked(on: home) == nil)
    }

    /// Two gateways, each with a bot of the same name. The page of the first one's stays open over a switch: the second one's list doesn't mark
    /// its own bot for it, and back on the first one the row is marked again.
    @Test func aBotOfTheSameNameOnAnotherGatewayIsNotMarked() {
        let box = DuoState.TabPathBox(), home = UUID(), work = UUID()
        let bot = BotsEntry.bot(ProfileInfo(name: "default"))
        box.path.append("the page of the first gateway's bot")
        box.first = (bot.id, home, "its page")
        #expect(box.marked(on: home) == bot.id)
        #expect(box.marked(on: work) == nil)
        #expect(!box.path.isEmpty)
        #expect(box.marked(on: home) == bot.id)
    }

    /// New Message over an empty page: the place it takes is noted, and gone with it.
    @Test func aNewMessageIsNobodysRow() {
        let duo = DuoState.shared, box = duo.pathBox(for: .bots), was = (box.path, box.first, box.newAt)
        defer { box.path = was.0; (box.first, box.newAt) = (was.1, was.2) }
        box.path = NavigationPath()
        duo.appendComposed(.chat(ChatRoute(storedID: nil, title: nil, profile: "quill", token: UUID())), on: .bots)
        #expect(box.path.count == 1 && box.newAt == 1 && box.first == nil)
        // A second one over the first: Back from it leads to a new chat, which is still nobody's.
        duo.appendComposed(.chat(ChatRoute(storedID: nil, title: nil, profile: "quill", token: UUID())), on: .bots)
        duo.pathBinding(for: .bots).wrappedValue.removeLast()
        #expect(box.path.count == 1 && box.newAt == 1)
        duo.pathBinding(for: .bots).wrappedValue = NavigationPath()
        #expect(box.newAt == nil)
    }
}
#endif
