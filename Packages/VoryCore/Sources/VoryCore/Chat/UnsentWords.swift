import Foundation

/// Words that were in a chat's reply bar and go back into it: a message that couldn't go, or what a command gives back (#924).
public struct UnsentWords: Equatable, Sendable {
    public var words: String
    /// The message they answer, empty for none.
    public var quote: String
    /// When it was sent from a reply bar, as a number that only goes up; 0 if it wasn't. Several that come back stand in that order
    /// (#988). It doesn't make two with the same words different.
    public var sent = 0

    public init(_ words: String, quote: String = "") {
        self.words = words
        self.quote = quote
    }

    public static func == (a: UnsentWords, b: UnsentWords) -> Bool { a.words == b.words && a.quote == b.quote }

    /// The words as they're sent: what they answer comes first, as a Markdown quote.
    public var message: String {
        guard !quote.isEmpty else { return words }
        return quote.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n\n" + words
    }

    /// The reply bar with the words back in it, before what was written there meanwhile: `text`, and `quote` if another message
    /// was picked to answer. That one stays picked, so these words then carry theirs as text.
    public func back(into text: String, quote picked: String) -> UnsentWords {
        let mine = picked.isEmpty ? words : message
        let written = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return UnsentWords(written ? (mine.isEmpty ? text : mine + "\n\n" + text) : mine, quote: picked.isEmpty ? quote : picked)
    }
    /// The same for several, the oldest first.
    public static func back(_ all: [UnsentWords], into text: String, quote picked: String) -> UnsentWords {
        all.reversed().reduce(UnsentWords(text, quote: picked)) { bar, words in words.back(into: bar.words, quote: bar.quote) }
    }
}
