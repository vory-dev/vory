#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// The card that comes up with a held group's menu leaves the menu its room, however long the last messages are: "Delete" is at the menu's end.
@MainActor
@Suite struct GroupCardTests {
    /// The longest menu, a pinned group's: five items and a line. An item was measured as 42 high at the usual text size and 50.3 at the larger one.
    nonisolated static let menus: [(size: DynamicTypeSize, menu: Double)] = [(.large, 252), (.xxLarge, 294)]
    /// A small iPhone, the open Duo on its side, the closed one, and iPhones from the lowest without a Home button on; the open Duo upright and an iPad.
    nonisolated static let windows: [Double] = [667, 669, 678, 812, 844, 852, 874, 956, 951, 1180]

    /// Six messages, of which each has more than its three lines.
    private func card(_ most: Int, _ size: DynamicTypeSize) throws -> Double {
        let long = String(repeating: "The plan for the shelves is in the files, with the cut list and the screws. ", count: 5)
        let events = (1...6).map {
            RoomEvent(roomId: "r1", seq: $0, eventId: "e\($0)", kind: $0 == 2 ? "message.user" : "message.member", actor: RoomActor(kind: "member", id: "m1"),
                      payload: .object(["text": .string(long)]), createdAt: Double($0))
        }
        let room = Room(roomId: "r1", name: "Weekend projects", members: [RoomMember(profile: "ada"), RoomMember(profile: "gizmo")], updatedAt: 1)
        let view = RoomPreview(room: room, runtime: try TwoBots().rt, most: most, events: events)
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size).withAppModel())
        host.safeAreaRegions = []
        return host.sizeThatFits(in: CGSize(width: 340, height: 2000)).height
    }

    /// 16 over the card, 16 between it and the menu, and 8 under that.
    @Test(arguments: Self.windows, Self.menus) func theLongestMenuHasRoomUnderTheCard(height: Double, at text: (size: DynamicTypeSize, menu: Double)) throws {
        let one = try card(1, text.size), five = try card(5, text.size)
        try #require(five - one > 4 * 60, "NOT TESTED: the messages don't have their lines, with one the card is \(one) high and with five \(five)")
        let most = RoomPreview.most(in: height, at: text.size), its = try card(most, text.size)
        #expect(16 + its + 16 + text.menu + 8 <= height, "the card is \(its) high with \(most) messages")
        // Nor fewer than there's room for, but for one.
        guard most < 5 else { return }
        let more = try card(most + 2, text.size)
        #expect(16 + more + 16 + text.menu + 8 > height, "there are \(most) messages, and two more had room too")
    }

    /// At the usual text size only a low window has fewer than before, and what the window doesn't tell changes nothing.
    @Test func aHighWindowHasFive() {
        #expect([812, 844, 852, 874, 951, 956, 1180, 0].allSatisfy { RoomPreview.most(in: $0, at: .large) == 5 })
        #expect([667, 669, 678].allSatisfy { RoomPreview.most(in: $0, at: .large) == 3 })
        #expect(RoomPreview.most(in: 402, at: .large) == 2 && RoomPreview.most(in: 402, at: .accessibility5) == 2)
    }
}
#endif
