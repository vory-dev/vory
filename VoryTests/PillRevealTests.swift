import CoreGraphics
import Observation
import Testing
@testable import Vory

/// When a chat's title pill hides and shows as the thread scrolls (`PillReveal`).
@Suite struct PillRevealTests {
    /// A thread of a closed Duo, 5,000 pt from its top: 678 pt tall, 64 pt of room at the top and 98 pt at the bottom, 1,000 pt
    /// from its newest message.
    private struct Thread {
        var pill = PillReveal()
        var now = PillReveal.Reading(offset: 5000, distance: 1000, container: 678, topInset: 64, bottomInset: 98)

        init() { pill.read(now, finger: false) }

        mutating func read(finger: Bool = true) { pill.read(now, finger: finger) }

        /// The finger's scroll, a reading for each step: below zero toward older messages, above zero toward newer ones.
        mutating func scroll(_ steps: CGFloat..., finger: Bool = true) {
            for step in steps {
                now.offset += step
                now.distance -= step
                read(finger: finger)
            }
        }
    }

    // MARK: By direction

    @Test func aChatOpensWithThePill() {
        #expect(PillReveal().shown)
        #expect(Thread().pill.shown)
    }

    @Test func aScrollTowardOlderMessagesHidesItAfterTwelvePoints() {
        var thread = Thread()
        thread.scroll(-4, -4, -3)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func aScrollTowardNewerMessagesShowsItAfterTwelvePoints() {
        var thread = Thread()
        thread.scroll(-300)
        #expect(!thread.pill.shown)
        thread.scroll(6, 5)
        #expect(!thread.pill.shown)
        thread.scroll(1)
        #expect(thread.pill.shown)
        #expect(thread.now.distance > 1000, "it shows by direction, far from the newest message")
    }

    @Test func aWiggleChangesNothing() {
        var thread = Thread()
        thread.scroll(-8, 4, -8, 4, -8)
        #expect(thread.pill.shown)
        thread.scroll(-4)
        #expect(!thread.pill.shown)
        thread.scroll(8, -4, 8, -4, 8)
        #expect(!thread.pill.shown)
    }

    @Test func twoShortDragsInOneDirectionAddUp() {
        var thread = Thread()
        thread.scroll(-7)
        // The finger lifts, and a reply grows below in the meantime.
        thread.now.distance += 22
        thread.read(finger: false)
        #expect(thread.pill.shown)
        thread.scroll(-7)
        #expect(!thread.pill.shown)
    }

    // MARK: Where it always shows

    @Test func itShowsAtTheNewestMessage() {
        var thread = Thread()
        thread.scroll(-300, 1290)
        thread.scroll(-20)
        #expect(!thread.pill.shown)
        // The end itself, by the app's own scroll.
        thread.scroll(30, finger: false)
        #expect(thread.now.distance == 0 && thread.pill.shown)
    }

    @Test func theFirstPointsOffTheNewestMessageDontCount() {
        var thread = Thread()
        thread.scroll(1000)
        thread.scroll(-8)
        #expect(thread.pill.shown)
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func itShowsInAThreadThatGetsTooShortToScroll() {
        var thread = Thread()
        // 200 pt of scrolling in all, at the top.
        thread.now = .init(offset: -64, distance: 200, container: 466, topInset: 64, bottomInset: 98)
        thread.read(finger: false)
        thread.scroll(100, -100)
        #expect(!thread.pill.shown)
        // Turned, with no finger: the window is taller than the thread, and the distance is far below zero.
        thread.now = .init(offset: -64, distance: -12, container: 678, topInset: 64, bottomInset: 98)
        thread.read(finger: false)
        #expect(thread.pill.shown)
    }

    /// Pulled down, a thread that can't scroll is farther from its end than the end's 8 pt.
    @Test func itShowsInAShortThreadPulledPastItsTop() {
        var thread = Thread()
        thread.scroll(-20)
        #expect(!thread.pill.shown)
        // It got too short under the finger, which has it 40 pt past its top.
        thread.now = .init(offset: -104, distance: 28, container: 678, topInset: 64, bottomInset: 98)
        thread.read()
        #expect(thread.pill.shown)
    }

    // MARK: Moves that aren't a finger's

    @Test func theAppsOwnScrollChangesNothing() {
        var thread = Thread()
        thread.scroll(-400, finger: false)
        #expect(thread.pill.shown)
        thread.scroll(-20)
        #expect(!thread.pill.shown)
        thread.scroll(400, finger: false)
        #expect(!thread.pill.shown)
    }

    /// What a finger has left short of the 12 pt doesn't wait for the next finger somewhere else.
    @Test func theAppsOwnScrollEndsACount() {
        var thread = Thread()
        thread.scroll(-11)
        thread.scroll(400, finger: false)
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func aHairsDifferenceInTheRoomIsTheSameRoom() {
        var thread = Thread()
        for i in 0..<3 {
            thread.now.bottomInset = i.isMultiple(of: 2) ? 98.0004 : 98
            thread.scroll(-4)
        }
        #expect(!thread.pill.shown)
    }

    @Test func olderMessagesLoadingAboveAreNoStep() {
        var thread = Thread()
        thread.scroll(-20)
        #expect(!thread.pill.shown)
        // A page of 2,000 pt above, under a finger: the place moves, the distance from the end doesn't.
        thread.now.offset += 2000
        thread.read()
        #expect(!thread.pill.shown)
        // The same with the finger's own 3 pt in the same reading.
        thread.now.offset += 2000 - 3
        thread.now.distance += 3
        thread.read()
        #expect(!thread.pill.shown)
    }

    @Test func aReplyThatGrowsIsNoStep() {
        var thread = Thread()
        for _ in 0..<20 {
            thread.now.distance += 22
            thread.read()
        }
        #expect(thread.pill.shown)
        // With the finger's own points toward newer messages under it, still none toward older ones.
        for _ in 0..<20 {
            thread.now.offset += 2
            thread.now.distance += 20
            thread.read()
        }
        #expect(thread.pill.shown)
        // The finger's own 12 pt toward older ones do.
        thread.scroll(-12)
        #expect(!thread.pill.shown)
    }

    @Test func rowsMeasuredAgainUnderAScrollCountNoMoreThanTheFinger() {
        var thread = Thread()
        // The finger's 5 pt, and the thread 60 pt longer than it was thought to be.
        thread.now.offset -= 5
        thread.now.distance += 65
        thread.read()
        #expect(thread.pill.shown)
        thread.scroll(-7)
        #expect(!thread.pill.shown)
    }

    @Test func theKeyboardGoingDownUnderAFingerIsNoStep() {
        var thread = Thread()
        thread.scroll(-20)
        #expect(!thread.pill.shown)
        // A finger drags the keyboard down with the thread: at each reading the finger's 10 pt toward older messages, 40 pt
        // less room taken at the bottom, and the thread moved on by 40 pt to stay on the reply bar.
        for _ in 0..<6 {
            thread.now.offset += 40 - 10
            thread.now.bottomInset -= 40
            thread.now.distance += -40 - 30
            thread.read()
        }
        #expect(!thread.pill.shown)
    }

    @Test func aWindowThatChangesItsHeightIsNoStep() {
        var thread = Thread()
        // What the finger has left from before ends with the old height.
        thread.scroll(-11)
        // The offset, the inset and the height in one reading.
        thread.now.offset -= 245
        thread.now.bottomInset += 20
        thread.now.container += 200
        thread.now.distance += 65
        thread.read()
        #expect(thread.pill.shown)
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func theBounceAtTheTopIsNoStep() {
        var thread = Thread()
        thread.now = .init(offset: 36, distance: 3000, container: 678, topInset: 64, bottomInset: 98)
        thread.read(finger: false)
        thread.scroll(-100)
        #expect(thread.now.offset == -64 && !thread.pill.shown)
        // 80 pt past the top and back, the last of it a glide.
        thread.scroll(-50, -30, 40, 40)
        #expect(!thread.pill.shown)
        thread.scroll(12)
        #expect(thread.pill.shown)
    }

    @Test func theBounceAtTheEndKeepsIt() {
        var thread = Thread()
        thread.scroll(1000, 60)
        thread.scroll(-30, -30)
        #expect(thread.now.distance == 0 && thread.pill.shown)
        // A scroll off the end: the first 8 pt don't count.
        thread.scroll(-8, -12)
        #expect(!thread.pill.shown)
    }

    /// Let go 60 pt past the end, the thread glides back by itself while a reply grows under it, past where the thread stands.
    @Test func theBounceAtTheEndKeepsItWhileAReplyGrows() {
        var thread = Thread()
        thread.scroll(1000, 60)
        for grown: CGFloat in [75, 15, 15] {
            thread.now.distance += grown
            thread.scroll(-20)
            #expect(thread.now.distance > 8 && thread.pill.shown)
        }
        // Back where the end was. From here it's a scroll again.
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    /// The reply grows in a reading of its own, in which the thread stands still.
    @Test func theBounceAtTheEndOutlastsAReadingWithoutAStep() {
        var thread = Thread()
        thread.scroll(1000, 60)
        thread.now.distance += 75
        thread.read()
        thread.scroll(-12)
        #expect(thread.pill.shown)
        thread.scroll(-48)
        #expect(thread.pill.shown)
        thread.scroll(-12)
        #expect(!thread.pill.shown)
    }

    /// The same bounce, and the last reading of it goes on past the old end.
    @Test func aScrollThatGoesOnFromTheBounceCountsFromTheOldEnd() {
        var thread = Thread()
        thread.scroll(1000, 60)
        thread.now.distance += 100
        thread.scroll(-40, -31)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    /// Caught on its way back and pulled on toward the newest message, the thread is no longer bouncing.
    @Test func aFingerThatTurnsTheBounceCounts() {
        var thread = Thread()
        thread.scroll(1000, 60)
        thread.now.distance += 200
        thread.scroll(-20, 5)
        thread.scroll(-12)
        #expect(!thread.pill.shown)
    }

    // MARK: Held

    @Test func eachReasonHoldsIt() {
        #expect(!PillReveal.holds(card: false, voiceOver: false, switchControl: false))
        #expect(PillReveal.holds(card: true, voiceOver: false, switchControl: false))
        #expect(PillReveal.holds(card: false, voiceOver: true, switchControl: false))
        #expect(PillReveal.holds(card: false, voiceOver: false, switchControl: true))
    }

    @Test func aHiddenPillIsBackAsSoonAsItIsHeld() {
        var thread = Thread()
        thread.scroll(-300)
        #expect(!thread.pill.shown)
        // The thread stands still: no reading comes.
        thread.pill.hold(true)
        #expect(thread.pill.shown)
        thread.scroll(-300)
        #expect(thread.pill.shown)
    }

    @Test func letGoItCountsFromNothing() {
        var thread = Thread()
        thread.scroll(-11)
        thread.pill.hold(true)
        thread.scroll(-300)
        thread.pill.hold(false)
        #expect(thread.pill.shown)
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func aTapWhereItStoodShowsItAndCountsFromNothing() {
        var thread = Thread()
        thread.scroll(-300)
        #expect(!thread.pill.shown)
        // The thread stands still: no reading comes.
        thread.pill.back()
        #expect(thread.pill.shown)
        thread.scroll(-11)
        #expect(thread.pill.shown)
        thread.scroll(-1)
        #expect(!thread.pill.shown)
    }

    @Test func anotherChatStartsWithIt() {
        var thread = Thread()
        thread.scroll(-300)
        thread.pill.opened()
        #expect(thread.pill.shown)
        // Its first reading is no step, wherever the thread stands.
        thread.now.offset = 200
        thread.now.distance = 9000
        thread.read()
        #expect(thread.pill.shown)
        thread.scroll(-12)
        #expect(!thread.pill.shown)
    }
}

/// What the views see of it (`PillShow`): news only as the pill goes or comes, however many readings a scroll brings.
@MainActor @Suite struct PillShowTests {
    private final class Told: @unchecked Sendable { var value = false }

    private func told(_ show: PillShow, by change: () -> Void) -> Bool {
        let told = Told()
        withObservationTracking { _ = show.shown } onChange: { told.value = true }
        change()
        return told.value
    }

    private func reading(_ offset: CGFloat) -> PillReveal.Reading {
        PillReveal.Reading(offset: offset, distance: 6000 - offset, container: 678, topInset: 64, bottomInset: 98)
    }

    @Test func aScrollIsNewsOnlyAsThePillGoesOrComes() {
        let show = PillShow()
        show.read(reading(5000), finger: false)
        #expect(!told(show) { for step in 1...11 { show.read(reading(5000 - CGFloat(step)), finger: true) } })
        #expect(told(show) { show.read(reading(4988), finger: true) })
        #expect(!show.shown)
        #expect(!told(show) { for step in 1...100 { show.read(reading(4988 - CGFloat(step) * 10), finger: true) } })
        #expect(told(show) { show.read(reading(4000), finger: true) })
        #expect(show.shown)
        #expect(!told(show) { show.read(reading(4500), finger: true) })
    }

    @Test func aCardIsNewsOnlyWhileThePillIsHidden() {
        let show = PillShow()
        show.read(reading(5000), finger: false)
        #expect(!told(show) { show.hold(true) })
        #expect(!told(show) { show.hold(false) })
        show.read(reading(4900), finger: true)
        #expect(!show.shown)
        #expect(told(show) { show.hold(true) })
        #expect(show.shown)
    }

    @Test func anotherChatIsNewsOnlyWhileThePillIsHidden() {
        let show = PillShow()
        show.read(reading(5000), finger: false)
        #expect(!told(show) { show.opened() })
        show.read(reading(5000), finger: false)
        show.read(reading(4900), finger: true)
        #expect(told(show) { show.opened() })
        #expect(show.shown)
    }

    @Test func aTapWhereItStoodIsNewsOnlyWhileThePillIsHidden() {
        let show = PillShow()
        show.read(reading(5000), finger: false)
        #expect(!told(show) { show.back() })
        show.read(reading(4900), finger: true)
        #expect(!show.shown)
        #expect(told(show) { show.back() })
        #expect(show.shown)
    }
}
