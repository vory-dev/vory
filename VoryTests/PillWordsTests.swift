#if os(iOS)
import Testing
import UIKit
@testable import Vory

/// The title pill's room for a status under a short name (`PillPlace.wordsRoom`), at each text size with a second line.
@Suite struct PillWordsTests {
    private static let sizes: [UIContentSizeCategory] = [.extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge]

    @Test(arguments: ["Waiting for you", "Thinking…", "Syncing…", "Checking this chat…"])
    func aFixedStatusFitsWhole(_ words: String) {
        for size in Self.sizes {
            let traits = UITraitCollection(preferredContentSizeCategory: size)
            let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
            let width = (words as NSString).size(withAttributes: [.font: font]).width
            let scaled = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: PillPlace.leastWords, compatibleWith: traits)
            let room = PillPlace.wordsRoom(scaled: scaled)
            #expect(width > 0 && width <= room, "'\(words)' is \(width) pt wide at \(size.rawValue), with room for \(room)")
        }
    }

    /// In an iPhone's bar the ring and More grow with the text and the title gives way by as much, on the narrowest one too.
    /// Smaller text gives it no more, and the open Duo's room is the same at every size.
    @Test func theTitleGivesWayToLargerButtons() {
        let sizes: [(UIContentSizeCategory, ClosedRange<CGFloat>)] = [(.small, 0...0), (.large, 0...0), (.extraExtraLarge, 6...14), (.extraExtraExtraLarge, 10...20)]
        for (size, gives) in sizes {
            let traits = UITraitCollection(preferredContentSizeCategory: size)
            let pictures = UIFontMetrics(forTextStyle: .body).scaledValue(for: PillPlace.phonePictures, compatibleWith: traits)
            for (width, most) in [(320, 120), (375, 175), (402, 202)] as [(CGFloat, CGFloat)] {
                let room = PillPlace.barRoom(in: CGSize(width: width, height: 874), onPhone: true, pictures: pictures, older: false)
                #expect(gives.contains(most - room), "\(size.rawValue), \(width) pt: \(room)")
                // Before iOS 27 it gives up as much more at every size and width.
                let older = PillPlace.barRoom(in: CGSize(width: width, height: 874), onPhone: true, pictures: pictures, older: true)
                #expect(abs(room - older - PillPlace.olderBarLess) < 0.01, "\(size.rawValue), \(width) pt: \(older)")
            }
            #expect(PillPlace.barRoom(in: CGSize(width: 669, height: 951), pictures: pictures) == 289, "\(size.rawValue)")
        }
    }
}
#endif
