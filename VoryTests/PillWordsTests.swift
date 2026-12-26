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
}
#endif
