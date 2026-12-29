import SwiftUI
import Testing
@testable import Vory

/// #952: a banner's words are whole at every text size, and a very long banner scrolls inside its room.
@MainActor @Suite struct BannerWordsTests {
    private static let short = "This chat could not be opened on the gateway: session could not be resumed"
    private static let long = String(repeating: "Your message wasn't sent, and this is why. ", count: 10)
    private static let width: CGFloat = 314

    /// The height a view takes at the banner's width, with all the height it could want.
    private func height(_ view: some View) -> CGFloat {
        let offered = CGSize(width: Self.width, height: 20_000)
        #if os(macOS)
        return NSHostingController(rootView: view).sizeThatFits(in: offered).height
        #else
        return UIHostingController(rootView: view).sizeThatFits(in: offered).height
        #endif
    }
    private func plain(_ words: String, lines: Int?, _ size: DynamicTypeSize) -> CGFloat {
        height(Text(words).font(.footnote).lineLimit(lines).padding(.vertical, 12).dynamicTypeSize(size))
    }
    private func banner(_ words: String, most: CGFloat = .infinity, _ size: DynamicTypeSize) -> CGFloat {
        height(BannerText(words: words, identifier: "banner", most: most).dynamicTypeSize(size))
    }

    /// Every line of a long reason, at the usual size and at the largest.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5]) func aLongReasonIsWhole(_ size: DynamicTypeSize) {
        let whole = plain(Self.long, lines: nil, size)
        #expect(whole > plain(Self.long, lines: 3, size) + 1, "the words need more than three lines here")
        #expect(abs(banner(Self.long, size) - whole) < 1)
    }

    /// A banner of three lines or fewer is as high as it was.
    @Test func aShortBannerIsAsItWas() {
        #expect(abs(banner(Self.short, .large) - plain(Self.short, lines: 3, .large)) < 1)
        #expect(abs(banner(Self.short, most: BannerRoom.usual, .large) - plain(Self.short, lines: 3, .large)) < 1)
    }

    /// Words that need more than their room take the room, and no more.
    @Test func aVeryLongBannerStopsAtItsRoom() {
        let words = String(repeating: Self.long, count: 4)
        #expect(plain(words, lines: nil, .large) > 200, "the words need more than the room here")
        #expect(abs(banner(words, most: 140, .large) - 140) < 1)
    }

    /// Before its room is measured, a banner with far too many words is as high as three large lines, no more and no less.
    @Test func anUnmeasuredBannerIsNoHigherThanUsual() {
        let words = String(repeating: Self.long, count: 4)
        #expect(plain(words, lines: nil, .large) > 200, "the words need more than the usual height here")
        #expect(abs(height(BannerWords(words: words, identifier: "banner").dynamicTypeSize(.large)) - BannerRoom.usual) < 1)
    }

    /// Offered next to nothing, the words keep the close button's height and scroll: they're never squeezed away.
    @Test(arguments: [CGFloat(0), 10]) func aTightPlaceLeavesTheWordsTheirLeast(_ offered: CGFloat) {
        let tight = height(Tight(height: offered) {
            BannerText(words: Self.long, identifier: "banner", most: 140).dynamicTypeSize(.large)
        })
        #expect(abs(tight - BannerRoom.least) < 1)
    }

    /// The half-open Duo: the dock goes up off the fold, and the words may stand as high as before. With less they'd make the
    /// dock short enough to drop back under the fold, where they'd have more again.
    @Test func theRoomIsTheSameOverAFold() {
        let regions = ReservedRegions(divisions: [CGRect(x: 0, y: 456, width: 669, height: 40)])
        // Unlifted, the dock ends at 740: 71 of it are under the words, which end at 669. The header ends at 60.
        func lift(_ words: CGFloat) -> CGFloat {
            regions.dockLift(dock: CGRect(x: 0, y: 669 - words, width: 669, height: 71 + words))
        }
        let before = BannerRoom.most(BannerRoom.room(header: 60, bottom: 669, lift: 0))
        let up = lift(before)
        #expect(up > 0, "the dock doesn't reach the fold here")
        let after = BannerRoom.most(BannerRoom.room(header: 60, bottom: 669 - up, lift: up))
        #expect(after == before)
        #expect(lift(after) == up, "the dock drops back under the fold")
    }

    /// Half the room, and three usual lines where that's more and they fit.
    @Test func theRoomIsSharedWithTheThread() {
        #expect(BannerRoom.most(400) == 200)
        #expect(BannerRoom.most(200) == 100)
        #expect(BannerRoom.most(140) == 100)
        #expect(BannerRoom.most(70) == 70)
        #expect(BannerRoom.most(20) == 44)
        #expect(BannerRoom.most(-50) == 44)
    }

    // MARK: Whole points

    /// Places for the words' bottom edge, the header's at 62, with no room under it to 500 points of it: a twelfth of a point apart, off the
    /// screen's pixels, and on each of its pixels.
    private func places(_ scale: Int) -> [CGFloat] {
        (0...6_000).map { 62.003 + CGFloat($0) / 12 } + (0...(500 * scale)).map { 62 + CGFloat($0) / CGFloat(scale) }
    }
    /// The heights that words of `text` points take one after another, each in the room that the last one left. Their bottom edge belongs at
    /// `place`, but it's their top edge that's set on a whole pixel.
    private func heights(of text: CGFloat, at place: CGFloat, _ scale: Int) -> [CGFloat] {
        var all = [BannerRoom.usual]
        for _ in 0..<8 {
            let last = all[all.count - 1], bottom = ((place - last) * CGFloat(scale)).rounded() / CGFloat(scale) + last
            let most = BannerRoom.most(BannerRoom.room(header: 62, bottom: bottom, lift: 0))
            all.append(BannerRoom.taken(min(text, BannerRoom.offered(nil, most: most))))
        }
        return all
    }
    /// The places where the height is still another one after three rounds.
    private func moving(_ scale: Int, _ text: (CGFloat) -> CGFloat) -> [CGFloat] {
        places(scale).filter { place in
            Set(heights(of: text(BannerRoom.most(place - 62)), at: place, scale).suffix(from: 3)).count > 1
        }
    }

    /// Words that need more than their room come to rest wherever their edge belongs, on every screen.
    @Test(arguments: [1, 2, 3]) func wordsThatScrollComeToRest(_ scale: Int) {
        let still = moving(scale) { _ in 5_000 }
        #expect(still.isEmpty, "\(still.count) places at \(scale)x, the first \(still.first ?? 0)")
    }

    /// Words that need about as much as their room don't go to and fro between whole and scrolling.
    @Test(arguments: [1, 2, 3]) func wordsThatJustFitComeToRest(_ scale: Int) {
        for more in [CGFloat(-0.7), -0.3, 0, 0.3] {
            let still = moving(scale) { $0 + more }
            #expect(still.isEmpty, "\(still.count) places at \(scale)x with \(more), the first \(still.first ?? 0)")
        }
    }

    // MARK: A reply bar that grows with the words

    /// The rounds that words of 5,000 points take in `heights`' way, but over a reply bar that grows with them: for each point they have over
    /// `usual` their edge belongs `rise` points higher, for each point under it lower. With the room that the last height left.
    private func rounds(at place: CGFloat, rise: CGFloat, _ scale: Int) -> (heights: [CGFloat], room: CGFloat) {
        var all = [BannerRoom.usual], last: (words: String, most: CGFloat)?, room: CGFloat = 0
        for _ in 0..<14 {
            let high = all[all.count - 1], belongs = place - rise * (high - BannerRoom.usual)
            room = BannerRoom.room(header: 62, bottom: ((belongs - high) * CGFloat(scale)).rounded() / CGFloat(scale) + high, lift: 0)
            let most = BannerRoom.kept(last, for: "a", room: room)
            last = ("a", most)
            all.append(BannerRoom.taken(BannerRoom.offered(nil, most: most)))
        }
        return (all, room)
    }

    /// On every pixel and between them, from no room to 500 points: the height is the same from the eighth round on, and less than two points
    /// short of the room. The edge moves by nothing, a quarter, a half and nearly a whole point for each point of the words. The last one only
    /// where there's room for `usual`: words with less take all of it, and with more than half a point they can go to and fro there.
    @Test(arguments: [CGFloat(0), 0.25, 0.5, 0.95], [1, 2, 3]) func wordsOverABarThatGrowsComeToRest(_ rise: CGFloat, _ scale: Int) {
        var moving: [String] = [], short: [String] = []
        for place in places(scale) where rise <= 0.5 || place >= 62 + BannerRoom.usual {
            let (heights, room) = rounds(at: place, rise: rise, scale), high = heights[heights.count - 1], most = BannerRoom.most(room)
            if Set(heights.suffix(from: 8)).count > 1 { moving.append("\(place): \(heights.suffix(4))") }
            if high > most + 0.01 || high <= most - 2 { short.append("\(place): \(high) of \(most)") }
        }
        #expect(moving.isEmpty, "\(moving.count) places at \(scale)x with \(rise), the first \(moving.first ?? "")")
        #expect(short.isEmpty, "\(short.count) places at \(scale)x with \(rise), the first \(short.first ?? "")")
    }

    /// One such place by itself: 122 points leave room for 123, and 123 only for 122.
    @Test func aPointThatTakesItsOwnRoomIsNotGiven() {
        let heights = rounds(at: 313.5, rise: 0.25, 3).heights
        #expect(Array(heights.prefix(3)) == [100, 125, 122], "the place is another one: \(heights)")
        #expect(Array(heights.suffix(4)) == [122, 122, 122, 122], "\(heights)")
    }

    /// Less room counts at once. More counts too, a hair at a time or all at once, but for less than two points of it.
    @Test func aRoomThatChangesIsTaken() {
        var last: (words: String, most: CGFloat)?, off: [String] = []
        let rooms = (0...5_400).map { 50 + CGFloat($0) / 12 }
        for (index, room) in (rooms + rooms.reversed()).enumerated() {
            let most = BannerRoom.kept(last, for: "a", room: room), whole = BannerRoom.most(room), grows = index < rooms.count
            if most > whole + 0.01 || most <= whole - (grows ? 2 : 1) { off.append("\(most) of \(whole), \(grows ? "growing" : "getting smaller")") }
            last = ("a", most)
        }
        #expect(off.isEmpty, "\(off.count) rooms, the first \(off.first ?? "")")
        #expect(BannerRoom.kept(("a", 100), for: "a", room: 440) == 220)
        #expect(BannerRoom.kept(("a", 220), for: "a", room: 200) == 100)
    }

    /// Other words in the same banner start from the room as it is, as the first ones do.
    @Test func otherWordsStartAnew() {
        #expect(BannerRoom.kept(("a", 122), for: "a", room: 246) == 122)
        #expect(BannerRoom.kept(("a", 122), for: "b", room: 246) == 123)
        #expect(BannerRoom.kept(nil, for: "a", room: 246) == 123)
        #expect(BannerRoom.kept(("a", 122), for: "a", room: 248) == 124)
    }

    /// The same place as two numbers, as a layout gives it, is the same height.
    @Test func aHairDoesNotCount() {
        #expect(BannerRoom.offered(nil, most: BannerRoom.most(501.99999999999994 - 62)) == 220)
        #expect(BannerRoom.offered(nil, most: BannerRoom.most(502 - 62)) == 220)
        #expect(BannerRoom.taken(220.00000000000003) == 220)
    }

    /// In whole points the words keep to their room, and to their least.
    @Test func wholePointsKeepToTheRoom() {
        #expect(BannerRoom.offered(150.7, most: 300) == 150)
        #expect(BannerRoom.offered(10, most: 140) == BannerRoom.least)
        let rooms = (0...4_800).map { 44 + CGFloat($0) / 12 }
        let off = rooms.filter { let o = BannerRoom.offered(nil, most: $0); return o < 44 || o > $0 + 0.01 || o <= $0 - 1 }
        #expect(off.isEmpty, "\(off.count) rooms, the first \(off.first ?? 0)")
        let over = rooms.filter { let t = BannerRoom.taken($0); return t < $0 - 0.01 || t >= $0 + 1 || t > BannerRoom.offered(nil, most: $0 + 1) }
        #expect(over.isEmpty, "\(over.count) heights, the first \(over.first ?? 0)")
    }

    /// The banner itself: a whole number of points, for words that scroll in a room that isn't one, and for words that fit.
    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility5]) func theBannerTakesWholePoints(_ size: DynamicTypeSize) {
        let words = String(repeating: Self.long, count: 4)
        #expect(plain(words, lines: nil, size) > 300, "the words need more than the room here")
        #expect(banner(words, most: 219.148, size) == 219)
        for count in 1...4 {
            let fits = String(repeating: Self.short + " ", count: count), needs = plain(fits, lines: nil, size), takes = banner(fits, size)
            #expect(takes == takes.rounded() && takes >= needs - 0.01 && takes < needs + 1, "\(takes) for \(needs)")
        }
    }
}

/// Offers its view `height`, and is as high as the view then is, whatever it's offered itself.
private struct Tight: Layout {
    var height: CGFloat

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize { ProposedViewSize(width: proposal.width, height: height) }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(proposal))
    }
}
