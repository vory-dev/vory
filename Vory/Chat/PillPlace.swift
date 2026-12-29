import CoreGraphics

/// Where a chat's title pill may stand across its bar: from the leading edge, and never over the fold of a Duo held as a
/// book. The room ends at the fold, so a long name is cut there and the pill stays at its edge. Only where the fold leaves
/// too little room before it does the pill start past it.
enum PillPlace {
    struct Span: Equatable {
        /// From the bar's leading edge.
        var start: CGFloat
        /// The most the pill may be wide, in whole points: rounded by a layout, a part of one could cost the names a step.
        var room: CGFloat
        init(start: CGFloat, room: CGFloat) { self.start = start; self.room = room.rounded(.down) }
    }

    static let leading: CGFloat = 20
    /// Off the bar's trailing edge and off the fold.
    static let margin: CGFloat = 16
    /// The face in it, a bot's or a group's.
    static let face: CGFloat = 36
    /// Room for the face and a short name.
    static let least: CGFloat = 160
    /// How far up the pill moves as it goes, and down as it comes.
    static let away: CGFloat = 40
    /// The least room for the words of a pill with a second line, at the default text size: the longest fixed status,
    /// "Checking this chat…", fits whole under a short name.
    static let leastWords: CGFloat = 120
    /// That room at the text size it was `scaled` for, and never less: below the default size the font stops shrinking first.
    static func wordsRoom(scaled: CGFloat) -> CGFloat { max(leastWords, scaled) }
    /// What else stands in Apple's bar with the Duo open upright, gaps and all: Back with its bot's name, and the context ring,
    /// More, the clock and the battery (from 239 pt before the end). Read off stills on iOS 27.1. After a six-letter name in
    /// Back (it ends at 124 pt) the pill begins at 136 pt, and the widest one ends 5 pt before the ring.
    static let barButtons: CGFloat = 380
    /// What the pill gives up of that room where the button for the list stands before Back. Apple's bar has taken Back's word away
    /// by then, so this doesn't go by the bot's name: the pill begins at 140 pt, or at 142 with larger text, and ends by 403 of 669.
    /// The bar keeps the ring and More beside one that ends there, and puts them away beside one that ends at 412 (iOS 27.1).
    static let listButton: CGFloat = 28
    /// The same on an iPhone: Back's arrow alone (it ends at 60 pt), and the context ring and More (from 114 pt before the end),
    /// with 13 pt on each side of the pill. The clock is above the bar there. Read off a recording on iOS 27.2, 402 pt wide.
    static let phoneButtons: CGFloat = 200
    /// What the pill gives up besides in the bar before iOS 27, which puts the ring and More away sooner. On iOS 26.5, at 375 and
    /// 402 pt, at the usual text size, XXL and XXXL, both were seen to stay beside a pill as wide as this leaves it.
    static let olderBarLess: CGFloat = 8
    static var isOlderBar: Bool { if #available(iOS 27, *) { false } else { true } }
    /// The system's margin at each end of that bar on the iPhones this was read on. A larger iPhone has a wider one: Back begins as much
    /// further in there, and More ends as much sooner.
    static let phoneMargin: CGFloat = 16
    /// What the pill gives up for a wider `margin`, at both ends, in the bar with the ring and More. A group's bar has neither.
    static func less(for margin: CGFloat) -> CGFloat { 2 * max(0, margin - phoneMargin) }
    /// The pictures of the ring and More in it, 22 pt each. Apple's bar draws More's larger with larger text (the two take 98 pt,
    /// and 104 at the largest). Both count, so the title stays well clear of them.
    static let phonePictures: CGFloat = 44
    /// Room for the face and a few letters.
    static let leastOnPhone: CGFloat = 120

    /// The most the pill may be wide in Apple's bar. Upright the width is the shorter side: a window remembered from the last
    /// launch can still be the one on its side. On an iPhone it gives way by what the `pictures` grow with the text and by what an
    /// `older` bar needs, below its least too: a bar that is too full puts the ring and More away.
    static func barRoom(in window: CGSize, onPhone: Bool = false, pictures: CGFloat = phonePictures, older: Bool = isOlderBar) -> CGFloat {
        let room = max(onPhone ? leastOnPhone : least, min(window.width, window.height) - (onPhone ? phoneButtons : barButtons))
        return onPhone ? room - max(0, pictures - phonePictures) - (older ? olderBarLess : 0) : room
    }

    /// With the list hidden, past the button in the bar's leading `corner` that brings it back, with the gap Apple's bar has
    /// between two items. Else the bar's edge. The system gives the button's width alone (40 pt, 42.7 at XXL, iOS 27.1), and that
    /// can come after the bar is drawn: never less than 40. It begins 24 pt in, and its glass ends 4 pt past it.
    static func start(after corner: CGFloat, listHidden: Bool) -> CGFloat { listHidden ? 24 + max(corner, 40) + 4 + 12 : leading }

    /// `fold` in the bar's own space, from its left edge whichever way the words run. `leading`: where the pill may begin.
    static func span(in width: CGFloat, fold: CGRect?, rightToLeft: Bool, from leading: CGFloat = PillPlace.leading) -> Span {
        let whole = Span(start: leading, room: max(0, width - leading - margin))
        guard let fold, fold.maxX > 0, fold.minX < width else { return whole }
        let near = rightToLeft ? width - fold.maxX : fold.minX
        let far = rightToLeft ? width - fold.minX : fold.maxX
        let before = Span(start: leading, room: max(0, near - margin - leading))
        guard before.room < least else { return before }
        let start = max(leading, far + margin)
        let after = Span(start: start, room: max(0, width - start - margin))
        return after.room > before.room ? after : before
    }
}
