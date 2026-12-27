#if os(iOS)
import SwiftUI
import Testing
@testable import Vory

/// When somebody at the end of a group's thread has left it: `RoomView.isAtEnd`, asked once a scroll rests. The keyboard moves the thread's offset
/// without its lower edge, or the edge without the offset, and nobody has scrolled then. More than 24 points are left in each case.
@Suite struct GroupEndTests {
    /// The page slides to the end, and the keyboard goes meanwhile: the offset falls and the lower edge doesn't.
    @Test func theKeyboardThatGoesDuringASlideLeavesNobodyBehind() {
        #expect(RoomView.isAtEnd(true, after: .animating, moved: (y: -250, low: 50), left: 40), "somebody at the end is left behind as the keyboard goes")
    }
    /// The page slides to the end, and the keyboard comes meanwhile: the lower edge falls and the offset doesn't.
    @Test func theKeyboardThatComesDuringASlideLeavesNobodyBehind() {
        #expect(RoomView.isAtEnd(true, after: .animating, moved: (y: 50, low: -250), left: 340), "somebody at the end is left behind as the keyboard comes")
    }
    /// Both go up by a finger, and by one that lets go. Down with a finger, but not to the end, is somebody's own place, too.
    @Test func somebodyWhoScrollsAwayLeavesTheEnd() {
        for phase in [ScrollPhase.interacting, .decelerating] {
            #expect(!RoomView.isAtEnd(true, after: phase, moved: (y: -300, low: -300), left: 300), "somebody who scrolls up is held at the end")
        }
        #expect(!RoomView.isAtEnd(true, after: .decelerating, moved: (y: 200, low: 200), left: 300), "somebody who scrolls down to a place of their own is held at the end")
        #expect(RoomView.isAtEnd(false, after: .decelerating, moved: (y: 200, low: 200), left: 10), "somebody who scrolls back to the end isn't at it")
    }
    /// A finger that only rested on the thread while a message came in under it, and the page's own slide that stopped short.
    @Test func aFingerThatRestedStaysAtTheEnd() {
        #expect(RoomView.isAtEnd(true, after: .interacting, moved: (y: 0, low: 0), left: 90), "a finger that only rested takes somebody from the end")
        #expect(RoomView.isAtEnd(true, after: .animating, moved: (y: 120, low: 120), left: 40), "a slide that stops short takes somebody from the end")
        #expect(!RoomView.isAtEnd(false, after: .interacting, moved: (y: 0, low: 0), left: 90), "a finger that rested further up takes somebody to the end")
    }
    /// The page's own slide can end higher than it began, as rows are measured on the way, by 300 points when those above are shorter than guessed.
    @Test func aSlideThatEndsHigherLeavesNobodyBehind() {
        for lost in [21, 23, 25, 300] as [CGFloat] {
            #expect(RoomView.isAtEnd(true, after: .animating, moved: (y: -lost, low: -lost), left: 60), "a slide that ends \(Int(lost)) points higher takes somebody from the end")
        }
        #expect(!RoomView.isAtEnd(false, after: .animating, moved: (y: 300, low: 300), left: 60), "a slide of the page's takes somebody to the end who isn't there")
    }
    /// A finger on the thread while the keyboard comes or goes with it: the offset moves by its height, the lower edge stands.
    @Test func aKeyboardUnderAFingerLeavesNobodyBehind() {
        #expect(RoomView.isAtEnd(true, after: .interacting, moved: (y: 250, low: 0), left: 90), "a keyboard that comes under a finger takes somebody from the end")
        #expect(RoomView.isAtEnd(true, after: .interacting, moved: (y: -250, low: 0), left: 90), "a keyboard that goes with a finger takes somebody from the end")
    }
}
#endif
