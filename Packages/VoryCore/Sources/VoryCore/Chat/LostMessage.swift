import Foundation

/// A message the gateway lost track of (#1038): its reply ran as the gateway restarted, for example, and the gateway can't tell what that
/// reply had done by then. It doesn't run it again, and starts nothing more in the chat until somebody discards the message. Hermes's
/// session authority lists it to every viewer as `unknown`; an older gateway has no such list.
public struct LostMessage: Identifiable, Equatable, Sendable {
    /// Its own words, and those of the messages that ran as one with it. Only what a person wrote: nothing the gateway hides, and no automation's text.
    let texts: [String]
    /// The messages that ran as one with it, itself first. Discarding one discards all of them.
    let admissions: [String]
    /// The number of its run. The gateway takes a Discard for no other.
    let generation: Int
    /// The messages that wait at the gateway and start once this one is discarded; nil when that isn't sure.
    let waiting: Int?
    /// The gateway checks whether its reply still runs in a process of its own. It takes no Discard until then.
    public let isChecked: Bool

    public var id: String { admissions[0] }

    /// The oldest one in the gateway's list of a chat's messages.
    init?(in list: JSONValue) {
        let rows = (list["pending"]?.arrayValue ?? []).filter { $0["steering"]?.boolValue != true }
        func order(_ row: JSONValue) -> Int { row["sequence"]?.intValue ?? 0 }
        let lost = rows.filter { $0["status"]?.stringValue == "unknown" && $0["execution_generation"]?.intValue != nil && !($0["admission_id"]?.stringValue ?? "").isEmpty }
            .enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
        guard let first = lost.first, let run = first["execution_generation"]?.intValue else { return nil }
        let itsRun = lost.filter { $0["execution_generation"]?.intValue == run }
        func isAPersons(_ row: JSONValue) -> Bool { row["automation"]?.boolValue != true && row["display_kind"]?.stringValue != "hidden" }
        texts = itsRun.filter { isAPersons($0) }.compactMap { $0["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        admissions = itsRun.compactMap { $0["admission_id"]?.stringValue }
        generation = run
        isChecked = itsRun.contains { $0["detached_hold"]?.objectValue != nil }
        // Not sure: another lost one holds them after this, a person's Stop holds them, or some aren't a person's messages.
        let behind = rows.filter { $0["status"]?.stringValue != "unknown" }
        let sure = itsRun.count == lost.count && list["queue_held"]?.boolValue != true
            && behind.allSatisfy { $0["status"]?.stringValue == "queued" && isAPersons($0) }
        waiting = sure ? behind.count : nil
    }

    /// What the dock says of it.
    public struct Line: Equatable, Sendable {
        /// Which message it's about. Discard is for that one.
        public let id: String
        /// Its words, about two lines of them on an iPhone; nil when there are none to show.
        public let quote: String?
        /// What's wrong, and what waits for it.
        public let says: String
        /// Whether something is known to start once it's discarded.
        public let startsMore: Bool
    }

    /// `refused`: the gateway has just refused to discard it.
    func line(refused: Bool = false) -> Line {
        let several = admissions.count, words = texts.first?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var says = isChecked ? "The gateway is checking whether the reply to this message still runs."
            : refused ? "Hermes couldn't discard the message. Try again."
            : several == 1 ? "The gateway lost track of \(words == nil ? "a" : "this") message."
            : words == nil ? "The gateway lost track of \(several) messages." : "The gateway lost track of this message and \(several - 1) more."
        let all = isChecked ? nil : waiting
        if let all {
            let it = several == 1 ? "it" : "them"
            says += all == 0 ? " New messages wait until you discard \(it)."
                : all == 1 ? " 1 message waits until you discard \(it)." : " \(all) messages wait until you discard \(it)."
        }
        let quote = words.map { $0.count > Self.mostShown ? $0.prefix(Self.mostShown).trimmingCharacters(in: .whitespaces) + "…" : $0 }
        return Line(id: id, quote: quote.map { "“\($0)”" }, says: says, startsMore: all.map { $0 > 0 } ?? false)
    }

    private static let mostShown = 80
}
