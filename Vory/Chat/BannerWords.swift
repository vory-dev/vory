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
    /// measured. It doesn't move with the words' height, but it goes up with the dock's lift, which does hang on that height.
    /// So the room is never taken from this edge alone (`BannerRoom.room`).
    @State private var bottom: CGFloat?

    var body: some View {
        // `usual` until it's measured: the dock's height goes into the thread's room, which would jump under a banner that
        // stood whole first. This way only a longer one grows.
        BannerText(words: words, identifier: identifier,
                   most: bottom.map { BannerRoom.most(BannerRoom.room(header: headerBottom, bottom: $0, lift: lift)) } ?? BannerRoom.usual)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
    }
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
        ProposedViewSize(width: proposal.width, height: max(BannerRoom.least, min(proposal.height ?? .infinity, most)))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: offer(proposal))
    }
}
