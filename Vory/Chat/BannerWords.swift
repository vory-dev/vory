import SwiftUI

/// The words of a banner over the reply bar (the chat's own, and the one with Try again), whole at every text size: they were
/// cut after three lines. A banner longer than its room (`BannerRoom`) scrolls inside, so the thread stays in sight and the
/// reply bar in reach.
struct BannerWords: View {
    var words: String
    var identifier: String
    /// The bottom of the chat's header in the window; 0 on the Mac, where the header is the window's toolbar.
    @Environment(\.chatHeaderBottom) private var headerBottom
    /// How far the dock is up off a fold; it goes back into the room below.
    @Environment(\.dockLift) private var lift
    /// The words' bottom edge in the window, over the reply bar wherever the keyboard or a fold has put that; nil until it's
    /// measured. It can move with the words' height. It goes up with the dock's lift, which hangs on that height, so the room is
    /// never taken from this edge alone (`BannerRoom.room`). And at the accessibility sizes the reply bar gives way beside low words:
    /// there it grows with them, and the edge goes up by a quarter of a point for each point of theirs (`BannerRoom.kept`).
    @State private var bottom: CGFloat?
    /// The most that these words were offered when the edge was last measured. It counts for them alone: other words in the same
    /// banner start from the room as it is, and a banner that comes anew has none.
    @State private var last: (words: String, most: CGFloat)?

    var body: some View {
        // `usual` until it's measured: the dock's height goes into the thread's room, which would jump under a banner that
        // stood whole first. This way only a longer one grows.
        BannerText(words: words, identifier: identifier, most: bottom.map { most($0) } ?? BannerRoom.usual)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { last = (words, most($0)); bottom = $0 }
    }

    private func most(_ bottom: CGFloat) -> CGFloat { BannerRoom.kept(last, for: words, room: BannerRoom.room(header: headerBottom, bottom: bottom, lift: lift)) }
}

extension EnvironmentValues {
    /// How far the chat's dock is up off the fold of a half-open Duo (`ConversationView.foldLift`); 0 where it isn't.
    @Entry var dockLift: CGFloat = 0
}

/// How high a banner's words may stand, from the room between the chat's header and the words' bottom edge.
enum BannerRoom {
    /// The room with the dock where it stands unlifted, as its lift is worked out from there too. Taken from the lifted edge it
    /// shrank with the lift, and the dock with it: short enough to clear the fold, it dropped back and grew again.
    static func room(header: CGFloat, bottom: CGFloat, lift: CGFloat) -> CGFloat { bottom + lift - header }
    /// The close button's square, which a banner has anyway.
    static let least: CGFloat = 44
    /// Three lines at the largest text size short of the accessibility sizes, with their padding: a banner that short never
    /// scrolls while it fits under the header.
    static let usual: CGFloat = 100
    /// Half the room, so that the thread keeps the other half, or `usual` where that's more.
    static func most(_ room: CGFloat) -> CGFloat { max(least, room / 2, min(usual, room)) }
    /// Heights are whole points. The words' top edge is set on a whole pixel, so with a height that ends between two their bottom
    /// edge moved by up to a pixel with every new height, and the room with it, without end. The hundredths are for a number that
    /// comes as 219.99999999999997 once and as 220 next.
    static func offered(_ height: CGFloat?, most: CGFloat) -> CGFloat { (max(least, min(height ?? .infinity, most)) + 0.01).rounded(.down) }
    /// The height taken for words that need `height`: never more than was offered.
    static func taken(_ height: CGFloat) -> CGFloat { (height - 0.01).rounded(.up) }
    /// The most that words are offered in `room`, in whole points, after `last`: less at once, more only from two points on. Where
    /// the reply bar grows with the words, each point they get takes some of their room away again. Without this they'd get a
    /// point, lose it and get it again, without end. So less than two points of the room can stay empty.
    static func kept(_ last: (words: String, most: CGFloat)?, for words: String, room: CGFloat) -> CGFloat {
        let now = offered(nil, most: most(room))
        return if let last, last.words == words, now > last.most, now < last.most + 2 { last.most } else { now }
    }
}

/// The words as high as they need, up to `most`; from there they scroll.
struct BannerText: View {
    var words: String
    var identifier: String
    var most: CGFloat

    var body: some View {
        HeightLimit(most: most) {
            ViewThatFits(in: .vertical) {
                text
                ScrollView { text.frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicatorsFlash(onAppear: true)
                    // Other words start at their top.
                    .id(words)
            }
        }
    }

    private var text: some View {
        Text(words).font(.footnote)
            .accessibilityIdentifier(identifier)
            .padding(.vertical, 12)
    }
}

/// Offers its view at most `most` in height, and is as big as the view then is. A frame with a maximum height takes all of it,
/// whatever its view needs. Never less than `BannerRoom.least`, however little it's offered itself: a scroll view takes 0 too,
/// and the words would be gone with only Try again left.
private struct HeightLimit: Layout {
    var most: CGFloat

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: BannerRoom.offered(proposal.height, most: most))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
        return CGSize(width: size.width, height: BannerRoom.taken(size.height))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(proposal))
    }
}
