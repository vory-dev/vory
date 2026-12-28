import CoreGraphics
import Testing
@testable import Vory

/// Where the pill may stand across its bar (`PillPlace`). The bars are those of a Duo: 382 pt closed, 851 pt open on its
/// side, and 520 pt beside the list.
@Suite struct PillPlaceTests {
    private func span(_ start: CGFloat, _ room: CGFloat) -> PillPlace.Span { .init(start: start, room: room) }

    @Test func itStartsAtTheLeadingEdge() {
        #expect(PillPlace.span(in: 382, fold: nil, rightToLeft: false) == span(20, 346))
        #expect(PillPlace.span(in: 382, fold: nil, rightToLeft: true) == span(20, 346))
    }

    @Test func itsRoomEndsBeforeTheFold() {
        let fold = CGRect(x: 456, y: 0, width: 40, height: 64)
        #expect(PillPlace.span(in: 851, fold: fold, rightToLeft: false) == span(20, 420))
    }

    /// The fold is off the middle here, so the two directions don't have the same room.
    @Test func rightToLeftItsRoomIsOnTheOtherSideOfTheFold() {
        let fold = CGRect(x: 456, y: 0, width: 40, height: 64)
        #expect(PillPlace.span(in: 851, fold: fold, rightToLeft: true) == span(20, 319))
    }

    @Test func withASliverBeforeTheFoldItStartsPastIt() {
        let sliver = CGRect(x: 100, y: 0, width: 40, height: 64)
        #expect(PillPlace.span(in: 520, fold: sliver, rightToLeft: false) == span(156, 348))
        // From the other side the same fold leaves room enough.
        #expect(PillPlace.span(in: 520, fold: sliver, rightToLeft: true) == span(20, 344))
    }

    @Test func theLeastRoomIsEnough() {
        #expect(PillPlace.span(in: 520, fold: CGRect(x: 196, y: 0, width: 40, height: 64), rightToLeft: false) == span(20, 160))
        #expect(PillPlace.span(in: 520, fold: CGRect(x: 195, y: 0, width: 40, height: 64), rightToLeft: false) == span(251, 253))
    }

    @Test func aFoldOutsideTheBarCountsForNothing() {
        #expect(PillPlace.span(in: 382, fold: CGRect(x: -40, y: 0, width: 40, height: 64), rightToLeft: false) == span(20, 346))
        #expect(PillPlace.span(in: 382, fold: CGRect(x: 382, y: 0, width: 40, height: 64), rightToLeft: false) == span(20, 346))
    }

    @Test func aBarWithNoRoomGivesNone() {
        #expect(PillPlace.span(in: 0, fold: nil, rightToLeft: false) == span(20, 0))
    }

    /// The list hidden: the button that brings it back stands in the bar's leading corner, its glass from 20 to 68 pt. The
    /// system gives its width, 40, and more at a larger text: the pill keeps its gap after the glass.
    @Test func pastTheButtonInTheCornerWithAGap() {
        for width in [40, 43, 60] as [CGFloat] {
            #expect((10...16).contains(PillPlace.start(after: width, listHidden: true) - (24 + width + 4)))
        }
        #expect(PillPlace.span(in: 851, fold: nil, rightToLeft: false, from: 80) == span(80, 755))
        let fold = CGRect(x: 456, y: 0, width: 40, height: 64)
        #expect(PillPlace.span(in: 851, fold: fold, rightToLeft: false, from: 80) == span(80, 360))
        #expect(PillPlace.span(in: 851, fold: fold, rightToLeft: true, from: 80) == span(80, 259))
    }

    /// The list is hidden and the button's width isn't there yet: the pill keeps clear of a button of the usual width.
    @Test func beforeTheButtonsWidthIsKnownItKeepsClearOfIt() {
        #expect((10...16).contains(PillPlace.start(after: 0, listHidden: true) - (24 + 40 + 4)))
    }

    /// Beside the list, closed, or on another page: the edge, also with a width left over from a list that was hidden.
    @Test func withTheListNotHiddenItStartsAtTheEdge() {
        for width in [0, 40, 42.7] as [CGFloat] { #expect(PillPlace.start(after: width, listHidden: false) == PillPlace.leading) }
    }

    /// A larger text gives the button a width of 42.7 pt, so what is left of the bar is no whole number.
    @Test func itsRoomIsInWholePoints() {
        let start = PillPlace.start(after: 42.7, listHidden: true), fold = CGRect(x: 456, y: 0, width: 40, height: 64)
        #expect(PillPlace.span(in: 851, fold: nil, rightToLeft: false, from: start).room == 752)
        #expect(PillPlace.span(in: 851, fold: fold, rightToLeft: false, from: start).room == 357)
        // Past the fold, in a bar beside the list on a Duo held as a book.
        #expect(PillPlace.span(in: 455.3, fold: CGRect(x: 100, y: 0, width: 40, height: 64), rightToLeft: false).room == 283)
    }

    @Test func inApplesBarItLeavesRoomForTheButtons() {
        #expect(PillPlace.barRoom(in: CGSize(width: 669, height: 951)) == 289)
        // Before the window is measured, and in one too narrow for all of it, the face and a short name.
        #expect(PillPlace.barRoom(in: .zero) == 160)
        #expect(PillPlace.barRoom(in: CGSize(width: 539, height: 951)) == 160)
    }

    /// With the button for the list before Back it begins at 142 pt at the latest. Seen on iOS 27.1: the ring and More stay beside a
    /// pill that ends at 403, and are gone beside one that ends at 412.
    @Test func afterTheListButtonAndBackItEndsBeforeTheBarIsTooFull() {
        let room = PillPlace.barRoom(in: CGSize(width: 669, height: 951)) - PillPlace.listButton
        #expect(room == 261)
        #expect(142 + room <= 403)
    }

    /// Opened upright after it was last used on its side, the app starts with the window it remembers.
    @Test func inApplesBarTheWindowOnItsSideGivesNoMore() {
        #expect(PillPlace.barRoom(in: CGSize(width: 951, height: 669)) == 289)
    }

    /// An iPhone's bar has Back's arrow, the ring and More, and no clock.
    @Test func inAnIPhonesBarItLeavesRoomForTheButtons() {
        let room = [375: 175, 390: 190, 402: 202, 420: 220, 440: 240] as [CGFloat: CGFloat]
        for (width, most) in room {
            #expect(PillPlace.barRoom(in: CGSize(width: width, height: 874), onPhone: true, older: false) == most, "\(width) pt")
        }
        // Before the window is measured, and with the display zoomed, the face and a few letters.
        #expect(PillPlace.barRoom(in: .zero, onPhone: true, older: false) == 120)
        #expect(PillPlace.barRoom(in: CGSize(width: 320, height: 693), onPhone: true, older: false) == 120)
    }

    /// Before iOS 27 Apple's bar puts the ring and More away sooner. `seen` is the widest pill both were seen to stay beside on
    /// iOS 26.5, at the usual text size and, with the pictures 8 pt wider, at XXL and above. The limit itself is a little wider.
    @Test func inAnOlderIPhonesBarItIsNoWiderThanWasSeenToFit() {
        for (width, pictures, most, seen) in [(375, 44, 167, 168), (375, 52, 159, 159), (402, 44, 194, 196), (402, 52, 186, 190)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            let window = CGSize(width: width, height: 874)
            let room = PillPlace.barRoom(in: window, onPhone: true, pictures: pictures, older: true)
            #expect(room == most && room <= seen, "\(width) pt, pictures \(pictures): \(room)")
            // From iOS 27 on nothing changes: 175 and 202 at the usual size.
            #expect(PillPlace.barRoom(in: window, onPhone: true, pictures: pictures, older: false) == most + 8, "\(width) pt, pictures \(pictures)")
        }
        // With the display zoomed the face and a few letters are left. The open Duo's bar isn't one of them.
        #expect(PillPlace.barRoom(in: CGSize(width: 320, height: 693), onPhone: true, pictures: 52, older: true) == 104)
        #expect(PillPlace.barRoom(in: CGSize(width: 669, height: 951), older: true) == 289)
    }

    /// A larger iPhone's bar begins and ends 20 pt in, not 16, and the pill gives up both: what is left beside it is then what is left
    /// on one 402 pt wide. A narrower margin gives it no more.
    @Test func aWiderMarginTakesAsMuchFromThePillAtBothEnds() {
        #expect(PillPlace.less(for: 16) == 0)
        #expect(PillPlace.less(for: 20) == 8)
        #expect(PillPlace.less(for: 0) == 0)
        // From the pill's end to the ring, which begins 94 pt before the bar's end. The pill begins 56 pt after the bar does.
        for (width, margin) in [(402, 16), (420, 20), (440, 20)] as [(CGFloat, CGFloat)] {
            let room = PillPlace.barRoom(in: CGSize(width: width, height: 900), onPhone: true, older: false) - PillPlace.less(for: margin)
            #expect((width - margin - 94) - (margin + 56 + room) == 18, "\(width) pt")
        }
    }

    /// Which of the two bars it is goes by the system the test runs on.
    @Test func theBarIsTheOlderOneBeforeIOS27() {
        let now = PillPlace.barRoom(in: CGSize(width: 402, height: 874), onPhone: true)
        if #available(iOS 27, *) { #expect(now == 202) } else { #expect(now == 194) }
    }
}
