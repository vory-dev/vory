import Foundation
import Observation

/// What the list of bots and groups shows beside the gateway's own answers (#725): what was said here last in a Bot Chat, the groups with
/// their last messages, and the last answer of the run before until this one's is in.
///
/// It proves nothing. Which chat is a bot's Bot Chat comes from an answer alone (`BotChats`), and nothing but the list shows the bots
/// remembered here: the rest of the app reads `GatewayRuntime.profiles`.
@MainActor
@Observable
public final class BotsKept {
    /// The last message of a group, with its event's number and kind.
    public struct GroupSaid: Codable, Equatable, Sendable {
        /// "Name: words", ready to show; nil where they aren't meant for people, or nothing was said yet.
        public var words: String?
        public var at: Date?
        public var seq: Int?
        public var kind: String?
        /// The group's newest number as it was read: nothing is asked again while it's the same.
        public var upTo: Int?

        public init(words: String? = nil, at: Date? = nil, seq: Int? = nil, kind: String? = nil, upTo: Int? = nil) {
            (self.words, self.at, self.seq, self.kind, self.upTo) = (words, at, seq, kind, upTo)
        }
    }

    /// The last answer, as it's kept for the next run (`TranscriptCache`). Never who works or waits.
    struct File: Codable, Equatable {
        var bots: [ProfileInfo]
        var said: [String: BotChats.LastSaid]
        var groups: [Room]?
        var groupSaid: [String: GroupSaid]
    }

    /// The last thing said in a Bot Chat that's open here.
    private struct Mine {
        var message: String
        var chat: String
        var words: String
        var at: Date
        /// How many lists the gateway had been asked for by then, and the words it had given.
        var asked: Int
        var before: String?
        /// The gateway has newer words.
        var isOver = false
    }

    public enum Doing: Sendable { case rest, working, needsYou }

    /// The gateway's group chats; nil until they're known, be it from the run before. Empty is an answer.
    public private(set) var groups: [Room]?
    /// The gateway is asked for 50 of them. It named fewer in this run: then one that isn't among them is gone.
    public private(set) var hasAllGroups = false
    /// Whether the gateway's room driver runs, where it says so.
    public private(set) var driver: Bool?
    public private(set) var groupSaid: [String: GroupSaid] = [:]
    private var remembered: [ProfileInfo] = []
    private var mine: [String: Mine] = [:]
    @ObservationIgnored private weak var runtime: GatewayRuntime?
    @ObservationIgnored private var watches = 0
    /// The reads of the groups that have begun, the last one of them whose answer counts, and the `groupsMoved` that one began with.
    @ObservationIgnored private var reads = (asked: 0, taken: 0, heard: 0)

    /// The gateway's bots, or those of the run before until it has named them.
    public var bots: [ProfileInfo] { runtime.flatMap { $0.profilesLoaded ? $0.profiles : nil } ?? remembered }

    // MARK: A bot

    /// What was said last in `bot`'s Bot Chat, by either side. What was said here stands until the gateway has newer words: in an answer
    /// that was asked for after it, and other ones than it had before. The same ones mean that it hasn't written the message down yet. No
    /// clocks are compared.
    public func lastWords(of bot: String) -> String? {
        saidHere(bot).flatMap { $0.isOver || isAnswered($0, bot) ? nil : $0.words } ?? runtime?.botChats.lastWords(of: bot)
    }

    /// The later one of the two, so that a chat that's left doesn't move down in the list.
    public func lastActive(of bot: String) -> Date? { [saidHere(bot)?.at, runtime?.botChats.lastActive(of: bot)].compactMap(\.self).max() }

    /// `bot`'s Bot Chat, if what happens in it is heard here: then it says itself what the bot does.
    public func heardChat(of bot: String) -> ChatSession? {
        guard let runtime else { return nil }
        let ids = runtime.botChats.ids(of: bot)
        return runtime.chats.first { ids.contains($0.storedID) && $0.knownBot == bot && $0.isHeard }
    }

    /// What `bot` does in its Bot Chat now. By the chat itself where it's heard here, else by the gateway's last word.
    public func doing(_ bot: String) -> Doing {
        if let chat = heardChat(of: bot) { return !chat.cards.isEmpty ? .needsYou : chat.isRunning ? .working : .rest }
        guard let chats = runtime?.botChats else { return .rest }
        return chats.needsYou(bot) ? .needsYou : chats.isWorking(bot) ? .working : .rest
    }

    /// How many bots' rows say "Needs you", for the number on the Bots tab.
    public var waiting: Int { bots.count(where: { doing($0.name) == .needsYou }) }
    /// Whether a bot's row speaks for `chat`. Not for a former Bot Chat's, nor where its bot isn't known yet or isn't in the list.
    public func hasRow(for chat: ChatSession) -> Bool {
        bots.contains { $0.name == chat.knownBot && runtime?.botChats.ids(of: $0.name).contains(chat.storedID) == true }
    }

    /// Not another chat's, once this one was replaced.
    private func saidHere(_ bot: String) -> Mine? { mine[bot].flatMap { runtime?.botChats.ids(of: bot).contains($0.chat) == true ? $0 : nil } }

    private func isAnswered(_ mine: Mine, _ bot: String) -> Bool {
        guard let chats = runtime?.botChats else { return false }
        return chats.listAnswered > mine.asked && chats.lastWords(of: bot) != mine.before
    }

    private func note(_ bot: String, _ chat: ChatSession) {
        func said(_ item: TranscriptItem) -> String {
            switch item.kind {
            case .user(let text, _), .assistant(let text, _, _), .steer(let text, _): text
            default: ""
            }
        }
        guard let last = chat.items.last(where: { !said($0).isEmpty }), mine[bot]?.message != last.id, let words = BotChats.readable(said(last)),
              let chats = runtime?.botChats else { return }
        mine[bot] = Mine(message: last.id, chat: chat.storedID, words: words, at: last.timestamp, asked: chats.listsAsked, before: chats.lastWords(of: bot))
    }

    // MARK: Groups

    /// A read of the groups begins. Its answer comes with what this gave.
    public func ask() -> (number: Int, heard: Int) { reads.asked += 1; return (reads.asked, runtime?.groupsMoved ?? 0) }

    /// The gateway's answer about its groups. What was said in one that's gone goes with it. The read that began last counts, whichever is
    /// answered first; only `driver` is taken from any, since few ask for it. Without a read it's newer than all that are out.
    public func take(groups: [Room], driver: Bool?, asked by: (number: Int, heard: Int)? = nil) {
        guard by?.number ?? .max > reads.taken else { self.driver = driver ?? self.driver; return }
        reads = (reads.asked, by?.number ?? reads.asked, max(reads.heard, by?.heard ?? 0))
        hasAllGroups = groups.count < 50
        let groups = groups.filter { $0.disbandedAt == nil }
        (self.groups, self.driver) = (groups, driver)
        groupSaid = groupSaid.filter { said in groups.contains { $0.roomId == said.key } }
    }

    public func take(_ said: GroupSaid, of room: Room) { if groups?.contains(where: { $0.roomId == room.roomId }) == true { groupSaid[room.roomId] = said } }

    /// Deleted from here.
    public func remove(_ room: Room) {
        let hadAll = hasAllGroups
        if let groups { take(groups: groups.filter { $0.roomId != room.roomId }, driver: driver) }
        hasAllGroups = hadAll
    }

    /// Reads the groups again as they move: at once, then every `apart` at most, and always after the last word. What moved before this began
    /// is for the read that the list begins with. A read that fails changes nothing, and the next word asks again.
    public func followGroups(apart: Duration = .seconds(2), while isWanted: () -> Bool, list: () async throws -> [Room]) async {
        guard let runtime else { return }
        for await now in Observations({ runtime.groupsMoved }).dropFirst() where reads.heard < now && isWanted() {
            let read = ask()
            if let rooms = try? await list() { take(groups: rooms, driver: driver, asked: read) }
            try? await Task.sleep(for: apart)
        }
    }

    // MARK: With the runtime

    /// Reads what the run before had, and looks from now on. The demo keeps nothing.
    func attach(_ runtime: GatewayRuntime) {
        if self.runtime == nil, groups == nil, !runtime.isEphemeral, let file = TranscriptCache.loadBots(connection: runtime.connection.id) {
            (remembered, groups, groupSaid) = (file.bots, file.groups, file.groupSaid)
            runtime.botChats.recall(file.said)
        }
        self.runtime = runtime
        watch()
    }

    /// The gateway is left. Its folder can go now, and nothing is written into it after that.
    func detach() { runtime = nil }

    /// Notes what was said as a reply begins or ends, and keeps each answer for the next run. Not with every word of a reply: while the bot
    /// works its row says that.
    private func watch() {
        guard let runtime else { return }
        watches += 1
        let watch = watches
        let (chats, file) = withObservationTracking {
            // Every answer counts, one that changes nothing too: the file can be gone.
            _ = runtime.botChats.listAnswered
            return (resting(on: runtime), file(of: runtime))
        } onChange: { [weak self] in
            Task { @MainActor in if let self, self.watches == watch { self.watch() } }
        }
        for (bot, chat) in chats { note(bot, chat) }
        for (bot, said) in mine where !said.isOver && isAnswered(said, bot) { mine[bot]?.isOver = true }
        guard let file, !runtime.isEphemeral else { return }
        TranscriptCache.saveBots(file, connection: runtime.connection.id)
    }

    /// The Bot Chats that are all here and in which nothing runs, by their bots.
    private func resting(on runtime: GatewayRuntime) -> [(bot: String, chat: ChatSession)] {
        runtime.botChats.rows.compactMap { row in
            guard let chat = heardChat(of: row.bot), chat.isComplete, !chat.isRunning else { return nil }
            return (row.bot, chat)
        }
    }

    /// Nil until this run knows the gateway's bots. Of a bot its names alone, and nothing of one that the gateway no longer has.
    private func file(of runtime: GatewayRuntime) -> File? {
        guard runtime.profilesLoaded else { return nil }
        let bots = runtime.profiles.map { ProfileInfo(name: $0.name, displayName: $0.displayName, botTitle: $0.botTitle) }, names = Set(bots.map(\.name))
        return File(bots: bots, said: runtime.botChats.lastSaid.filter { names.contains($0.key) }, groups: groups, groupSaid: groupSaid)
    }
}
