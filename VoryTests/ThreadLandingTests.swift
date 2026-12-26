#if os(iOS)
import Testing
import UIKit
@testable import Vory

/// The looks at the thread's place after a chat has opened (`landAfterResume`): they bring it to its end, and they never pull
/// back a reader who has scrolled since. That a finger's drag releases the lock is the view's part, in ReopenedChatUITests.
@MainActor @Suite struct ThreadLandingTests {
    /// A thread 900 high in a window 951 high, with 90 at the top and 149 at the bottom for the bars, standing `up` from its end.
    /// The scroll view comes back too: the figures hold it weakly.
    private func thread(up: CGFloat) -> (ScrollMetrics, UIScrollView) {
        let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
        view.contentInsetAdjustmentBehavior = .never
        view.contentInset = UIEdgeInsets(top: 90, left: 0, bottom: 149, right: 0)
        view.contentSize = CGSize(width: 669, height: 900)
        view.contentOffset.y = 900 + 149 - 951 - up
        let metrics = ScrollMetrics()
        metrics.scrollView = view
        return (metrics, view)
    }

    @Test func aThreadLaidOutBeforeTheBarsRoomIsBroughtToItsEnd() {
        let (metrics, view) = thread(up: 155)
        // SwiftUI's last report: at its end, from before the insets came. It can leave out the one after them, and a chat opened
        // a second time stood at its top with its last message behind the bars. UIKit's own figures are live.
        metrics.distanceFromBottom = 0
        withExtendedLifetime(view) { #expect(metrics.landsAtItsEnd) }
    }

    @Test func aThreadAtItsEndIsLeftThere() {
        for up: CGFloat in [-8, 0, 8] {
            let (metrics, view) = thread(up: up)
            withExtendedLifetime(view) { #expect(!metrics.landsAtItsEnd, "\(up) from its end") }
        }
    }

    @Test func aReaderWhoScrolledUpBetweenTheLooksIsNotPulledBack() {
        let (metrics, view) = thread(up: 155)
        withExtendedLifetime(view) {
            // The first look, and the thread is at its end.
            #expect(metrics.landsAtItsEnd)
            view.contentOffset.y += 155
            #expect(!metrics.landsAtItsEnd)
            // A finger drags it up: nothing moves under the finger.
            metrics.userScrolling = true
            view.contentOffset.y -= 120
            #expect(!metrics.landsAtItsEnd)
            // The finger is off, and its drag has released the lock: the second look leaves the reader there.
            metrics.stickToBottom = false
            metrics.userScrolling = false
            #expect(!metrics.landsAtItsEnd)
            // The same place with the lock still held is brought to the end, so it's the reader who stops it.
            metrics.stickToBottom = true
            #expect(metrics.landsAtItsEnd)
        }
    }
}
#endif
