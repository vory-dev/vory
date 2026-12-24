import Foundation
import VoryCore

/// Whose chats the chat list shows: a gateway's, and there one bot's or, with All bots, everyone's.
struct ListSource: Equatable {
    var gateway: UUID?
    /// The picked bot; nil until the gateway has named its bots.
    var bot: String?
    var allBots = false

    /// Whether `now` shows somebody else's chats, so that a question about these has to go: another gateway's, or another
    /// bot's while the list shows one bot. All bots turned on or off, and a bot named only now, leave them.
    func isLeft(for now: ListSource) -> Bool {
        if gateway != now.gateway { return true }
        guard !allBots, !now.allBots, let bot else { return false }
        return bot != now.bot
    }
}

/// The chats that Select's Move, Archive and Delete act on, and the words that count them: always the same chats. One that was
/// chosen and isn't in the list any more isn't among them, nor is one that turned out to be a Bot Chat after it was chosen.
/// One row's Delete asks about its chat the same way.
struct ChosenChats: Identifiable {
    /// In the list's order.
    let chats: [StoredSession]
    /// The list the rows were read for. It's taken with them: while a question or a sheet is open the list can be read again,
    /// and a row whose bot nobody knew would count as read without a name.
    let readFor: ListedBots?

    /// `listed` is what the list holds now, its filters and its search applied. It's asked for only while something is chosen:
    /// this is made each time the page is drawn.
    init(_ ids: Set<String>, in listed: @autoclosure () -> [StoredSession], readFor: ListedBots?, isBotChat: (String) -> Bool) {
        self.init(chats: ids.isEmpty ? [] : listed().filter { ids.contains($0.id) && !isBotChat($0.id) }, readFor: readFor)
    }
    /// The chat of one row.
    init(_ row: StoredSession, readFor: ListedBots?) { self.init(chats: [row], readFor: readFor) }
    private init(chats: [StoredSession], readFor: ListedBots?) {
        self.chats = chats
        self.readFor = readFor
    }

    /// Each chat with whose it is, for what's sent about it. `now`: the list that's shown.
    func owned(now: ListedBots) -> [(s: StoredSession, owner: RowOwner)] {
        chats.map { (s: $0, owner: RowOwner($0.profile, readFor: readFor, now: now)) }
    }

    var id: [String] { chats.map(\.id) }
    var isEmpty: Bool { chats.isEmpty }
    /// The list's title while selecting.
    var title: String { isEmpty ? "Select Chats" : "\(chats.count) Selected" }
    /// What Delete asks.
    var deleteQuestion: String { chats.count == 1 ? "Delete 1 chat?" : "Delete \(chats.count) chats?" }

    /// What Delete takes once its question is answered. These are the chats it asked about, and `now` the chosen ones at the
    /// answer: one that left the list meanwhile stays, and one that came back into it wasn't asked about. Whose they are stays
    /// as it was at the question: a row of the same id can have been read for another bot since.
    func still(in now: ChosenChats) -> ChosenChats {
        let asked = Dictionary(chats.map { ($0.id, $0.profile) }, uniquingKeysWith: { a, _ in a })
        return ChosenChats(chats: now.chats.compactMap { row in
            guard let bot = asked[row.id] else { return nil }
            var row = row
            row.profile = bot
            return row
        }, readFor: readFor)
    }
}
