import Foundation

/// From which Hermes on a tap on a bot opens its Bot Chat. On an older one it opens the bot's page, and the Bot Chat opens from
/// there and from the chat list. Nothing else goes by the version, and nothing is refused because of it.
public enum BotChatFloor {
    static let version = [0, 23, 4]

    /// Whether `hermes` is this version or newer. One that isn't known counts as new enough: an install from source can say
    /// "unknown", and a gateway may not answer.
    public static func holds(_ hermes: String?) -> Bool {
        guard let now = numbers(in: hermes) else { return true }
        return !now.lexicographicallyPrecedes(version)
    }

    /// For the page of a bot whose Bot Chat a tap doesn't open yet.
    public static var line: String {
        "With Hermes \(version.map(String.init).joined(separator: ".")) or newer, a tap on this bot opens its Bot Chat."
    }

    /// "0.23.4", "v0.23.4" and "0.23.4rc1" are [0, 23, 4], and "0.24" is [0, 24, 0]. Nil for words that don't begin with a number.
    private static func numbers(in words: String?) -> [Int]? {
        guard var rest = words?.trimmingCharacters(in: .whitespaces)[...] else { return nil }
        if rest.first == "v" { rest = rest.dropFirst() }
        var found: [Int] = []
        while found.count < version.count {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard let number = Int(digits) else { break }
            found.append(number)
            rest = rest.dropFirst(digits.count)
            guard rest.first == "." else { break }
            rest = rest.dropFirst()
        }
        guard !found.isEmpty else { return nil }
        return found + Array(repeating: 0, count: version.count - found.count)
    }
}
