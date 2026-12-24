#if os(iOS)
import CoreGraphics
import Testing
@testable import Vory

/// Where the top bar ends once a chat's push or pop stopped moving: 0 the chat's controls, 1 the list's.
@Suite struct MorphFollowEndTests {
    /// The chat's page isn't on the stack yet, and no transition was seen: the bar stays on its way to the chat.
    @Test func aPushNotSeenYetEndsOnTheChat() {
        #expect(MorphState.followEnd(seen: false, heading: 0, depth: 1) == 0)
        #expect(MorphState.followEnd(seen: false, heading: 0, depth: 2) == 0)
    }

    /// The same the other way: the stack keeps the page until the pop is done.
    @Test func aPopNotSeenYetEndsOnTheList() {
        #expect(MorphState.followEnd(seen: false, heading: 1, depth: 2) == 1)
        #expect(MorphState.followEnd(seen: false, heading: 1, depth: 1) == 1)
    }

    /// A transition that was seen can have been turned around: the stack says how it ended.
    @Test func aTransitionThatWasSeenEndsWhereTheStackStands() {
        #expect(MorphState.followEnd(seen: true, heading: 0, depth: 1) == 1)
        #expect(MorphState.followEnd(seen: true, heading: 1, depth: 2) == 0)
        #expect(MorphState.followEnd(seen: true, heading: 0, depth: 2) == 0)
        #expect(MorphState.followEnd(seen: true, heading: 1, depth: 1) == 1)
    }

    /// The bar goes with the push as it heads for a chat, and with the pop to the list as it heads there.
    @Test func theTransitionToWhereTheBarHeadsIsItsOwn() {
        #expect(MorphState.followSees(toFirst: false, heading: 0))
        #expect(MorphState.followSees(toFirst: true, heading: 1))
    }

    /// Back pressed while the chat's page still comes in: the push isn't the bar's any more, and as it ends, with the page on
    /// the stack and the pop not begun, the bar stays on its way to the list.
    @Test func backPressedDuringThePushEndsOnTheList() {
        let seen = MorphState.followSees(toFirst: false, heading: 1)
        #expect(!seen)
        #expect(MorphState.followEnd(seen: seen, heading: 1, depth: 2) == 1)
    }

    /// The other way round: a chat opened while the one before it still leaves.
    @Test func aChatOpenedDuringThePopEndsOnTheChat() {
        let seen = MorphState.followSees(toFirst: true, heading: 0)
        #expect(!seen)
        #expect(MorphState.followEnd(seen: seen, heading: 0, depth: 1) == 0)
    }

    @Test func morphSlotsExcludeRemovedColumnControls() {
        #expect(MorphSlot.allCases == [.lead, .mid, .trail])
    }
}
#endif
