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
