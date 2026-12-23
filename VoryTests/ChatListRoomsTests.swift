import Foundation
import Testing
import VoryCore
@testable import Vory

/// The group chats in the list are one gateway's (`ListedRooms`): the last gateway's stayed in the next one's list (#908).
struct ChatListRoomsTests {
    private let one = UUID()
    private let two = UUID()

    private func room(_ id: String, ended: Double? = nil) -> Room {
        Room(roomId: id, name: id, members: [], updatedAt: 0, disbandedAt: ended)
    }

    /// The list on gateway one, with its group chats in it.
    private func listed(_ ids: String...) -> ListedRooms {
        var listed = ListedRooms()
        listed.follow(one)
        listed.take(ids.map { room($0) }, from: one)
        return listed
    }

    @Test func anotherGatewaysGroupChatsAreLetGo() {
        var rooms = listed("a", "b")
        #expect(rooms.rooms.map(\.roomId) == ["a", "b"])
        rooms.follow(two)
        #expect(rooms.rooms.isEmpty, "a gateway without group chats never answers, so they're let go before it does")
    }

    /// Asked for on the last gateway, answered once the list shows the next.
    @Test func aLateAnswerFromTheLastGatewayIsNotTaken() {
        var rooms = listed("a")
        rooms.follow(two)
        rooms.take([room("a"), room("b")], from: one)
        #expect(rooms.rooms.isEmpty)
        rooms.take([room("c")], from: two)
        rooms.take([room("a")], from: one)
        #expect(rooms.rooms.map(\.roomId) == ["c"])
    }

    @Test func everyLoadOfTheSameGatewayKeepsThem() {
        var rooms = listed("a")
        rooms.rooms.insert(room("new"), at: 0)
        rooms.follow(one)
        #expect(rooms.rooms.map(\.roomId) == ["new", "a"])
    }

    @Test func aGroupChatThatEndedIsNotListed() {
        var rooms = listed("a")
        rooms.take([room("a", ended: 1), room("b")], from: one)
        #expect(rooms.rooms.map(\.roomId) == ["b"])
    }
}
