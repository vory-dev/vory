import Foundation
import Testing
import VoryCore
@testable import Vory

/// #858: a chat deleted from the list stays out of it. Every list read and the cached list are filtered by the chats
/// deleted on the gateway shown, and that set is let go when the list shows another gateway.
struct ChatListDroppedTests {
    private let one = UUID()
    private let two = UUID()

    private func rows(_ ids: [String]) -> [StoredSession] { ids.map { StoredSession(id: $0) } }

    @Test func aListReadLeavesOutTheChatsDeletedOnItsGateway() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        dropped.insert("d", on: one)
        let read = dropped.filter(rows(["a", "b", "c", "d", "e"]), on: one)
        #expect(read.map(\.id) == ["a", "c", "e"], "the list read keeps its order, without the deleted chats")
    }

    @Test func theCachedListIsFilteredTheSameWay() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        let cached = rows(["b", "a", "b"])
        #expect(dropped.filter(cached, on: one).map(\.id) == ["a"], "every copy of a deleted chat, the cache's included")
    }

    @Test func aRefusedDeleteIsListedAgain() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        dropped.remove("b", on: one)
        #expect(dropped.filter(rows(["a", "b"]), on: one).map(\.id) == ["a", "b"])
    }

    @Test func aRefusalOnAnotherGatewayLeavesTheSetAsItWas() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        let before = dropped
        dropped.remove("b", on: two)
        #expect(dropped == before, "another gateway's refusal lets no chat back here")
        #expect(dropped.filter(rows(["a", "b"]), on: one).map(\.id) == ["a"])
    }

    @Test func anotherGatewaysRowsAreNotFiltered() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        #expect(dropped.filter(rows(["a", "b"]), on: two).map(\.id) == ["a", "b"], "the same id on another gateway is another chat")
    }

    @Test func theSetIsLetGoOnAGatewayChange() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        dropped.follow(two)
        #expect(dropped.connection == two)
        #expect(dropped.ids.isEmpty, "the chats deleted on the last gateway are let go")
        #expect(dropped.filter(rows(["a", "b"]), on: one).map(\.id) == ["a", "b"], "another gateway's set filters nothing here")
        dropped.follow(one)
        #expect(dropped.ids.isEmpty, "back on the first gateway, nothing is held")
        dropped.follow(two)
        dropped.insert("c", on: two)
        dropped.follow(two)
        #expect(dropped.ids == ["c"], "the same gateway again keeps its set")
    }

    @Test func aDeleteOnAnotherGatewayStartsTheSetAnew() {
        var dropped = DroppedChats()
        dropped.insert("b", on: one)
        dropped.insert("c", on: two)
        #expect(dropped.ids == ["c"])
        #expect(dropped.filter(rows(["b", "c"]), on: two).map(\.id) == ["b"])
    }

    @Test func nothingHeldFiltersNothing() {
        let dropped = DroppedChats()
        #expect(dropped.filter(rows(["a"]), on: one).map(\.id) == ["a"])
    }
}
