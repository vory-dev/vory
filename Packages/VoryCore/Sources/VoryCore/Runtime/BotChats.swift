import Foundation
import Observation

/// Which chats are a bot's Bot Chat (#725): the one chat the gateway keeps for the bot itself, where other bots write to
/// it. The gateway names it (`profiles.list`, `canonical_session`), and nobody else does: a title says nothing, it only has
/// Vory look more closely. Losing it would lose what the bots told each other, so it isn't deleted, archived, renamed,
/// moved to a project or closed from here, and each of these asks `allow` before it sends anything.
///
/// The answer goes out of date with every word that the chats changed, and while no such word can come (no connection, the
/// app away). An old one is good enough to show a menu, not to change a chat.
@MainActor
@Observable
public final class BotChats {
    /// One bot's.
    struct Row: Equatable {
        var bot: String
        var id: String
        /// The id it goes under now: shortening a chat gives it a new one.
        var resolvedID: String
        /// Others it had while the app ran.
        var earlier: Set<String> = []

        var ids: Set<String> { earlier.union([id, resolvedID]) }
        mutating func add(_ more: Set<String>) { earlier = ids.union(more).subtracting([id, resolvedID]) }
        func has(_ storedID: String) -> Bool { storedID == id || storedID == resolvedID || earlier.contains(storedID) }
    }

    /// One that was a bot's until the gateway's list named another chat for that bot. Shortened, so that it's the same chat under a new
    /// id, or put away and another begun? The list doesn't say, so the store asks what came after it (`settle`).
    struct Former: Equatable {
        var bot: String
        var ids: Set<String>
        /// The id the list named last.
        var last: String
        /// Nothing came after it: an ordinary chat now. Until that's known it still counts as the Bot Chat, which only holds back.
        var isReplaced = false

        /// What its question goes by (`settling`). Two bots can have had a chat under one id.
        var asked: [String] { [bot, last] }
    }

    /// What isn't done to a Bot Chat.
    public enum Change: Sendable { case rename, archive, delete, move, close }

    /// Why a chat stays as it is.
    public enum Refusal: LocalizedError, Equatable, Sendable {
        case botChat(Change)
        /// The gateway couldn't be asked, or not in time.
        case unchecked
        /// The gateway's list says nothing of the chat's bot, where it does of others or did before.
        case notSaid
        /// Written in while its delete waited for the gateway.
        case writtenIn

        public var errorDescription: String? {
            switch self {
            case .botChat(.rename): return "A Bot Chat keeps its name."
            case .botChat(.archive): return "A Bot Chat can't be archived here."
            case .botChat(.delete): return "A Bot Chat can't be deleted here."
            case .botChat(.move): return "A Bot Chat can't be moved to a project."
            case .botChat(.close): return "A Bot Chat can't be closed here."
            case .unchecked: return "Vory couldn't check whether this is a Bot Chat, so nothing was changed. Try again."
            case .notSaid: return "Vory couldn't check whether this is a Bot Chat, so nothing was changed."
            case .writtenIn: return "This chat wasn't deleted, because something new was sent in it."
            }
        }
    }

    /// The title the gateway gives a Bot Chat. Exactly this one has Vory ask what the chat's id became.
    public nonisolated static let title = "Bot Chat"

    private(set) var rows: [Row] = []
    private(set) var formers: [Former] = []
    /// The bots in the gateway's list whose Bot Chat it didn't name, and how. One that was known before still is.
    private(set) var silent: [String: Silence] = [:]
    /// Whether the gateway answered in this run, be it that it has no such call.
    private(set) var isKnown = false
    /// The gateway has no such call, so it keeps no Bot Chats: nothing is asked and nothing held back on this connection.
    @ObservationIgnored private(set) var unsupported = false

    /// The store's way to the gateway: the runtime sets it, and the tests give it a made-up one.
    struct Gateway {
        /// `profiles.list`, without a bot's name.
        var list: @MainActor (_ timeout: TimeInterval) async throws -> JSONValue
        var get: @MainActor (_ path: String, _ bot: String?) async throws -> JSONValue
        var isOpen: @MainActor () -> Bool
        /// The version of its Hermes; nil when it doesn't say.
        var version: @MainActor () async -> String? = { nil }
        /// `session.active_list`: the chats that are live on the gateway. Nil asks for every bot's; the session authority gives one bot's a call.
        var active: @MainActor (_ bot: String?, _ timeout: TimeInterval) async throws -> JSONValue = { _, _ in throw SocketError.notConnected }
    }
    @ObservationIgnored var gateway: Gateway?
    /// How long one change waits for the gateway in all: the connection, the list, and what an id became.
    @ObservationIgnored var limit: TimeInterval = 10

    /// Goes up with everything an answer asked for before may not know.
    @ObservationIgnored private(set) var epoch = 0
    /// When the answer that stands was asked for.
    @ObservationIgnored private var answeredAt = -1
    /// Goes up as a connection comes up, and as it's gone: what was asked before doesn't count after. That a gateway doesn't know a
    /// call holds only for the connection it was asked on, as the next can reach a newer Hermes.
    @ObservationIgnored private var connection = 0
    /// How often one went.
    @ObservationIgnored private var drops = 0
    @ObservationIgnored private var reading: (epoch: Int, work: Task<Void, Error>)?
    /// The gateway doesn't know `latest-descendant`; not asked again on this connection.
    @ObservationIgnored private var tipUnsupported = false
    /// Chats made from here in this run. Those are nobody's Bot Chat, unless the gateway names one.
    @ObservationIgnored private var started: Set<String> = []
    /// This gateway's list had `canonical_session` in it once in this run. From then on, a list without any isn't an old
    /// gateway's, which keeps no Bot Chats.
    @ObservationIgnored private var hasNamed = false
    /// Ids that are one chat of a bot's, by the attaches of this run: it was asked for under one, and the gateway answered with another. The
    /// list can know the chat under either. Another bot's chat can have the same id, and isn't meant.
    @ObservationIgnored private var alike: [(bot: String, ids: Set<String>)] = []
    /// What's being asked about the former ones, by their bot and last id. The next list has it asked again if nothing came of it.
    @ObservationIgnored private var settling: [[String]: Task<Void, Error>] = [:]

    // MARK: What's known, without asking

    /// Whether this is a Bot Chat, as far as is known now: under any id it had while the app ran, and also when the answer
    /// is old. Nil until the gateway answered. Asks nothing; a view that reads it is drawn again when it changes.
    public func isBotChat(_ storedID: String) -> Bool? {
        if rows.contains(where: { $0.has(storedID) }) || isInDoubt(storedID) { return true }
        return isKnown ? false : nil
    }

    /// Whether the chat that `bot` has under this id is its Bot Chat, as far as is known now. Two bots can each have a chat under one id. Nil
    /// for `bot`: nobody knows whose it is, and any bot's counts.
    public func isBotChat(_ storedID: String, of bot: String?) -> Bool { self.bot(of: storedID, for: bot).map { bot == nil || $0 == bot } ?? false }

    /// Whose Bot Chat this is, by the bot's name on the gateway; nil for any other chat. Two bots can each have one under this id. Then it's
    /// that of `named`, the bot it was opened or tapped for, if that's one of them, else the first one's in the list. One still in doubt
    /// counts only where the list names none.
    public func bot(of storedID: String, for named: String? = nil) -> String? {
        let current = rows.filter { $0.has(storedID) }.map(\.bot)
        let those = current.isEmpty ? formers.filter { !$0.isReplaced && $0.ids.contains(storedID) }.map(\.bot) : current
        return those.first { $0 == named } ?? those.first
    }

    /// One that was its bot's before, and may be still.
    private func isInDoubt(_ storedID: String) -> Bool { formers.contains { !$0.isReplaced && $0.ids.contains(storedID) } }

    /// Whether another bot than this one has it, or may have.
    private func isAlso(_ storedID: String, besides bot: String?) -> Bool {
        rows.contains { $0.bot != bot && $0.has(storedID) } || formers.contains { !$0.isReplaced && $0.bot != bot && $0.ids.contains(storedID) }
    }

    /// For a chat that was a bot's Bot Chat in this run and was put away or deleted: the bot, and the id of the one it has now. Nil for
    /// any other, also while it isn't known what became of it. `named`: the bot it was opened for, as in `bot(of:for:)`.
    public func replacement(of storedID: String, for named: String? = nil) -> (bot: String, id: String)? {
        let those = formers.filter { $0.ids.contains(storedID) }
        guard isBotChat(storedID) != true, let was = those.last(where: { $0.bot == named }) ?? those.last,
              let now = rows.first(where: { $0.bot == was.bot }) else { return nil }
        return (now.bot, now.resolvedID)
    }

    /// The id a Bot Chat opens under now, by any it had; nil for any other chat.
    func currentID(of storedID: String) -> String? { rows.first { $0.has(storedID) }?.resolvedID }

    /// Whether `bot` has a Bot Chat, as far as is known now.
    public func hasBotChat(_ bot: String) -> Bool { rows.contains { $0.bot == bot } }

    /// The version of the gateway's Hermes, as it said last; nil until it has. A question that gets no answer takes nothing back.
    private(set) var hermes: String?
    /// Whether a tap on a bot opens its Bot Chat on this Hermes (`BotChatFloor`). Nobody waits for the version: until it's
    /// known it counts as new enough.
    public var opensAtATap: Bool { BotChatFloor.holds(hermes) }
    /// All the ids of `bot`'s Bot Chat, those it had too; none where the gateway names none. Not one it's still open about.
    func ids(of bot: String) -> Set<String> { rows.first { $0.bot == bot }?.ids ?? [] }

    /// The id under which `bot`'s Bot Chat opens now, for a tap on the bot (#725). At once if it's known, be it from before the connection went; if
    /// something may have changed since, the list is read again behind it. Else the gateway is asked, one read for all who wait and `limit` at most.
    /// Nil: the bot has none, or the gateway keeps none, which its list doesn't tell apart. Without a connection the last answer counts.
    /// Throws when no answer came in this run.
    func id(of bot: String) async throws -> String? {
        func known() -> String? { rows.first { $0.bot == bot }?.resolvedID }
        if let id = known() {
            if answeredAt < epoch { refresh() }
            return id
        }
        if !isKnown { _ = try await firstAnswer() } else if gateway?.isOpen() == true { try? await inTime(Task { try await answer(since: epoch) }) }
        try Task.checkCancellation()
        guard isKnown else { throw GatewayRuntime.NoOwner(errorDescription: "The gateway didn't answer. Try again.") }
        return known()
    }

    func noteStarted(_ storedID: String) { if !storedID.isEmpty { started.insert(storedID) } }

    /// An attach of `bot`'s chat that asked for one id was answered with the other. Without a bot it says nothing.
    func noteSame(_ asked: String, _ answered: String, of bot: String?) {
        guard let bot, !bot.isEmpty, asked != answered, !asked.isEmpty, !answered.isEmpty else { return }
        var ids: Set = [asked, answered]
        for known in alike where known.bot == bot && !known.ids.isDisjoint(with: ids) { ids.formUnion(known.ids) }
        alike.removeAll { $0.bot == bot && !$0.ids.isDisjoint(with: ids) }
        alike.append((bot, ids))
        write(rows, formers)
    }

    /// The gateway has no chat under this id. For a Bot Chat that means the list is out of date: it's read again, once.
    func noteGone(_ storedID: String) {
        guard isBotChat(storedID) == true else { return }
        noteChange()
        refresh()
    }

    // MARK: The last words and the time, for the list of bots (#725)

    /// What was said last in a bot's Bot Chat, and when the bot last did something there. Apart from `rows`, which every row of the chat list
    /// looks at.
    public struct LastSaid: Codable, Equatable, Sendable {
        /// The id the chat goes under in the answer that had them.
        public var chat: String
        /// Ready to show (`readable`); nil for none.
        public var words: String?
        public var at: Date?
    }
    /// By bot, as the answer that stands has them; before the first one, as they were remembered.
    public private(set) var lastSaid: [String: LastSaid] = [:]
    /// How many lists were begun in this run, and the number of the one that stands. That one was asked for after a given moment if its number is
    /// higher than `listsAsked` was then.
    @ObservationIgnored public private(set) var listsAsked = 0
    public private(set) var listAnswered = 0

    public func lastWords(of bot: String) -> String? { lastSaid[bot]?.words }
    public func lastActive(of bot: String) -> Date? { lastSaid[bot]?.at }

    /// Puts back what an earlier run had last, until the gateway answers. It says nothing of which chats are Bot Chats; the first answer tells what
    /// became of each, as of one it named earlier in this run (`read`).
    public func recall(_ kept: [String: LastSaid]) { if listAnswered == 0 { lastSaid = kept } }

    /// For the list in front: reads it now. One read for all who ask meanwhile; a failure leaves what's known.
    public func load() async throws {
        if reading == nil { noteChange() }
        try await inTime(Task { try await answer(since: epoch) })
    }

    /// One that's named without words or time keeps those it had, if it's the same chat.
    private func takeLast(_ answer: JSONValue) {
        var new: [String: LastSaid] = [:]
        for row in rows {
            let chat = answer["profiles"]?.arrayValue?.first { $0["name"]?.stringValue == row.bot }?["canonical_session"]
            let was = lastSaid[row.bot].flatMap { row.has($0.chat) ? $0 : nil }
            new[row.bot] = LastSaid(chat: row.resolvedID, words: chat?["preview"]?.stringValue.map(Self.readable) ?? was?.words,
                                    at: chat?["last_active"]?.doubleValue.map { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } ?? was?.at)
        }
        if lastSaid != new { lastSaid = new }
    }

    /// The beginnings of what a gateway writes into a chat for the model, beside its notes (`InjectedNote`): a summary, raw data, a file's
    /// contents. And of another bot's message whose header is cut off.
    private nonisolated static let forTheModel = ["\0json:", "[CONTEXT", "[PRIOR CONTEXT", "[Runtime note:", "[The user ", "Message from 🤖"]

    /// The first words of a message in one line, as the list of bots shows them, or nil where they aren't meant for people. The gateway's own list
    /// cuts them at 80 characters, so that's done here too: a row reads the same whoever the words come from.
    public nonisolated static func readable(_ words: String) -> String? {
        var line = words.prefix(1000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if line.count > 83 { line = line.prefix(80) + "..." }
        line = AgentMessage.parse(line)?.body ?? line
        // A picture leaves a mark at its place, and for the model its path behind the words or a description in front of them.
        let bare = line.replacing(/\[screenshot[^\]]*\]?|\[User attached image:[^\]]*\]?|\[Image attached.*$|^\[The user (?:sent|attached) an image.*$/, with: "").trimmingCharacters(in: .whitespaces)
        guard InjectedNote.parse(bare) == nil, !forTheModel.contains(where: bare.hasPrefix) else { return nil }
        // A link that's cut off isn't one to the reader: its words stay, without the bracket and the address.
        let whole = bare.replacing(/!?\[([^\[\]]+)(?:\]\([^\s)]*)?\.{3}$/) { "\($0.1)..." }
        let said = MarkdownTable.plain(MediaScan.textWithoutMedia(MarkdownTable.inOneLine(whole)).replacing(/^(?:#{1,6}|>|[-*+])\s/, with: "")).replacing(/\*\*|`+/, with: "").trimmingCharacters(in: .whitespaces)
        let none = said.isEmpty || said == "..."
        guard bare != line else { return none ? nil : said }
        // What the gateway writes for a picture that came without words.
        return none || said == "What do you see in this image?" ? "Photo" : "Photo: " + said
    }

    // MARK: Who works now

    /// What a bot does in its Bot Chat, by the gateway's list of live chats. Only for one that isn't open here: an open one says it itself.
    private struct Doing { var waits: Bool, since: ContinuousClock.Instant }
    private var doing: [String: Doing] = [:]
    /// The rounds of asking, and in which each bot was asked about last, and was last open here.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var askedIn: [String: Int] = [:]
    @ObservationIgnored private var openIn: [String: Int] = [:]
    @ObservationIgnored private var isAsking = false
    /// The runtime's clock for whoever waits while the list is out of view, how often it looks, and when the last round went out, at which `epoch`.
    @ObservationIgnored var clock: Task<Void, Never>?
    @ObservationIgnored var tick = Duration.seconds(15)
    @ObservationIgnored var askedAt = ContinuousClock.Instant.now
    @ObservationIgnored var askedFor = 0

    /// Whether it's at work. For 30 s after the answer that said so: one that isn't true any more is worse than none.
    public func isWorking(_ bot: String, at now: ContinuousClock.Instant = .now) -> Bool { doing[bot].map { !$0.waits && now - $0.since < .seconds(30) } ?? false }
    /// Whether it stands still until somebody answers it. That holds until an answer about this bot says otherwise.
    public func needsYou(_ bot: String) -> Bool { doing[bot]?.waits == true }
    /// When the first of those at work is no longer said to be, without another answer; nil if none is.
    public var workingUntil: ContinuousClock.Instant? { doing.filter { isWorking($0.key) }.map { $0.value.since + .seconds(30) }.min() }

    /// When whoever waits is asked about again without the list: a minute after the last round if the chats may have changed since it went out,
    /// else five: 4 looks of the clock, or 20. nil if nobody waits.
    var asksAgain: ContinuousClock.Instant? { doing.values.contains(where: \.waits) ? askedAt + tick * (askedFor == epoch ? 20 : 4) : nil }

    /// `bot`'s Bot Chat is attached here now. What was said of it before, or was asked before, doesn't come back once it's closed.
    func noteOpen(_ bot: String) { openIn[bot] = round; if doing[bot] != nil { doing[bot] = nil } }

    /// One round, for the list in front; `load()` goes first, as its times tell whom to ask. `onlyWaiting`: whoever waits, for the clock. That's
    /// for the calls: an answer for all bots counts for all. `each`: a call covers one bot. Five are asked then: who
    /// was asked longest ago first, and of those whoever worked or waited, or was active within two minutes of the newest one. One that isn't
    /// asked keeps what was said of it, and so does one whose call fails.
    func askWhoWorks(each: Bool, onlyWaiting: Bool = false, isOpenHere: (String) -> Bool) async {
        guard let gateway, !isAsking else { return }
        (isAsking, round, askedAt, askedFor) = (true, round + 1, .now, epoch)
        defer { isAsking = false }
        let on = connection, now = round, open = Set(rows.map(\.bot).filter(isOpenHere)), newest = lastSaid.values.compactMap(\.at).max() ?? .distantPast
        for bot in doing.keys where open.contains(bot) || !rows.contains(where: { $0.bot == bot }) { doing[bot] = nil }
        let due = rows.map(\.bot).filter { bot in !open.contains(bot) && (onlyWaiting ? needsYou(bot) : doing[bot] != nil || lastActive(of: bot).map { newest.timeIntervalSince($0) <= 120 } ?? false) }
            .sorted { (askedIn[$0] ?? 0, doing[$0] == nil ? 1 : 0) < (askedIn[$1] ?? 0, doing[$1] == nil ? 1 : 0) }
        for bot in each ? due.prefix(5).map(Optional.some) : [nil] {
            if let bot { askedIn[bot] = now }
            guard let chats = try? await gateway.active(bot, limit)["sessions"]?.arrayValue, on == connection else { continue }
            for row in rows where (bot ?? row.bot) == row.bot && !open.contains(row.bot) && openIn[row.bot] != now && !isOpenHere(row.bot) {
                // Without a bot in the call, a chat under an id that two bots have can be either's.
                let its = chats.filter { ($0["session_key"]?.stringValue).map { row.has($0) && (bot != nil || !isAlso($0, besides: row.bot)) } ?? false }.map { $0["status"]?.stringValue }
                let does = its.contains("waiting") || its.contains("working") ? Doing(waits: its.contains("waiting"), since: .now) : nil
                if does != nil || doing[row.bot] != nil { doing[row.bot] = does }
            }
        }
    }

    // MARK: Reading

    /// The chats may have changed since the answer that stands: the gateway said so, or couldn't have.
    func noteChange() { epoch += 1 }

    /// The connection is gone. What it answered doesn't count for a change any more: a call waits for the next connection and goes out
    /// on that one, where another chat can be the Bot Chat by then. What's known still shows.
    func noteDropped() {
        drops += 1
        forgetAnswer()
    }

    /// A connection came up. What was answered before doesn't count for a change, not for one that's asked about over the reconnect
    /// either; what the last one didn't know, this one may.
    func noteConnected() {
        forgetAnswer()
        refresh()
        askVersion()
    }

    /// Once per connection, as the gateway can have been updated between two. The last answer stands until there's another.
    private func askVersion() {
        guard let ask = gateway?.version else { return }
        let on = connection
        Task { [weak self] in
            guard let answer = await ask(), let self, self.connection == on, self.hermes != answer else { return }
            self.hermes = answer
        }
    }

    /// A read that's out went down with its connection: nobody waits for that.
    private func forgetAnswer() {
        connection += 1
        epoch += 1
        answeredAt = -1
        unsupported = false
        tipUnsupported = false
        settling.values.forEach { $0.cancel() }
        settling = [:]
        reading?.work.cancel()
        reading = nil
    }

    /// Reads it again, for whoever looks next.
    func refresh() { Task { try? await answer(since: epoch) } }

    /// For a chat about to be opened (#991): waits until the gateway has named the Bot Chats once in this run, `limit` at most. One read
    /// for all who wait. One that doesn't know the call has answered, too. Without an answer it stays open whose chat it is.
    ///
    /// False when the connection it was asked on went before an answer: that says nothing, and it ends at once, as the next one can say.
    func firstAnswer() async throws -> Bool {
        guard !isKnown else { return true }
        let drops = self.drops
        let read = Task {
            // A connection that comes up has it asked again, too: that one goes on within the same time.
            while !isKnown {
                try Task.checkCancellation()
                guard drops == self.drops else { throw SocketError.notConnected }
                let on = connection, out = reading ?? begin()
                let result = await out.work.result
                if on == connection { return try result.get() }
            }
        }
        defer { read.cancel() }
        var went = false
        // The call can fail with its connection before the store has heard that it's gone.
        do { try await inTime(read) } catch SocketError.notConnected { went = true } catch {}
        try Task.checkCancellation()
        return isKnown || !went
    }

    /// Returns once there's an answer that was asked for at `mark` or later. One read for all who wait; one that's out since
    /// before `mark` is waited for, and another follows it. What came of one on an earlier connection doesn't count.
    private func answer(since mark: Int) async throws {
        while !unsupported, answeredAt < mark {
            // The tap's time is over: nothing more is asked for it.
            try Task.checkCancellation()
            let on = connection, out = reading ?? begin()
            let result = await out.work.result
            if on == connection, out.epoch >= mark { return try result.get() }
        }
    }

    private func begin() -> (epoch: Int, work: Task<Void, Error>) {
        let at = epoch, on = connection
        listsAsked += 1
        let work = Task { @MainActor [weak self] in
            defer { if self?.connection == on { self?.reading = nil } }
            guard let self, let gateway = self.gateway else { throw Refusal.unchecked }
            let limit = self.limit
            let call = Task { try await gateway.list(limit) }
            do {
                let answer = try await self.inTime(call)
                if self.connection == on {
                    self.take(self.read(answer), askedAt: at)
                    self.takeLast(answer)
                    self.listAnswered = self.listsAsked
                }
            } catch let e as RPCError where e.code == RPCError.methodNotFound && self.connection == on {
                self.unsupported = true
                self.take(([], [], [:]), askedAt: at)
                self.takeLast(.null)
                self.listAnswered = self.listsAsked
            } catch {
                call.cancel()
                throw error
            }
        }
        reading = (at, work)
        return (at, work)
    }

    /// Only what changed is written: every row of the chat list looks here.
    private func take(_ new: (rows: [Row], formers: [Former], silent: [String: Silence]), askedAt at: Int) {
        write(new.rows, new.formers)
        if silent != new.silent { silent = new.silent }
        if !isKnown { isKnown = true }
        answeredAt = max(answeredAt, at)
        settle()
    }

    /// The rows and the former ones, with what's known to be one chat put together first. Each bot's by itself.
    private func write(_ named: [Row], _ before: [Former]) {
        func whole(_ ids: Set<String>, of bot: String) -> Set<String> {
            alike.reduce(ids) { $1.bot != bot || $0.isDisjoint(with: $1.ids) ? $0 : $0.union($1.ids) }
        }
        var named = named, left: [Former] = []
        for i in named.indices { named[i].add(whole(named[i].ids, of: named[i].bot)) }
        for var former in before {
            former.ids = whole(former.ids, of: former.bot)
            // The bot's own after all: the list names it again, or an attach had both ids.
            if let i = named.firstIndex(where: { $0.bot == former.bot && !$0.ids.isDisjoint(with: former.ids) }) { named[i].add(former.ids) } else { left.append(former) }
        }
        if rows != named { rows = named }
        if formers != left { formers = left }
    }

    /// Asks what came after each of the former ones: one question for each, in a task of the store's own that ends with its connection.
    /// The id that's named now: they're one chat. Nothing, or the chat itself is gone: it was replaced. Anything else leaves it open, and
    /// it's asked again with the next list.
    private func settle() {
        for former in formers where !former.isReplaced && settling[former.asked] == nil {
            let on = connection
            settling[former.asked] = Task { [weak self] in
                let after = try? await self?.latest(of: former.last, bot: former.bot)
                guard let self, self.connection == on else { return }
                self.settling[former.asked] = nil
                // A newer list can have named it again.
                var formers = self.formers, rows = self.rows
                guard let i = formers.firstIndex(where: { !$0.isReplaced && $0.asked == former.asked }) else { return }
                switch after {
                case .same?, .absent?:
                    formers[i].isReplaced = true
                case .other(let id)?:
                    guard let now = rows.firstIndex(where: { $0.bot == former.bot && $0.has(id) }) else { return }
                    rows[now].add(formers[i].ids)
                default:
                    return
                }
                self.write(rows, formers)
            }
        }
    }

    /// How the list left out which chat is a bot's Bot Chat.
    enum Silence: Equatable {
        /// `canonical_session` is null: the bot has none, or the gateway couldn't read it, or it isn't this sign-in's to see.
        case null
        /// The key isn't there.
        case missing
    }

    /// The bots' rows in an answer, and the bots it names no Bot Chat for. Neither is in one without a list of bots, which is an
    /// older gateway's that keeps no Bot Chats; nor in one where no bot has the key, unless this gateway gave it before.
    private func read(_ answer: JSONValue) -> (rows: [Row], formers: [Former], silent: [String: Silence]) {
        let bots = answer["profiles"]?.arrayValue ?? []
        if bots.contains(where: { $0["canonical_session"] != nil }) { hasNamed = true }
        let names = Set(bots.compactMap { $0["name"]?.stringValue })
        // One that was remembered counts only here, where the first answer names the bot's chat: the same, a later part of it, or another.
        let known = listAnswered == 0 ? lastSaid.map { Row(bot: $0.key, id: $0.value.chat, resolvedID: $0.value.chat) } : rows
        var found: [Row] = [], before = formers.filter { names.contains($0.bot) }, silent: [String: Silence] = [:]
        for bot in bots {
            guard let name = bot["name"]?.stringValue else { continue }
            if let row = Self.row(of: bot, name: name, among: names, after: known) {
                found.append(row)
                if let was = known.first(where: { $0.bot == name }), was.ids.isDisjoint(with: row.ids) {
                    before.append(Former(bot: name, ids: was.ids, last: was.resolvedID))
                }
                continue
            }
            guard hasNamed else { continue }
            silent[name] = bot["canonical_session"] == nil ? .missing : .null
            // What was known of it still holds.
            if let was = rows.first(where: { $0.bot == name }) { found.append(was) }
        }
        return (found, before, silent)
    }

    /// One of the same bot that shares any id with what it had keeps the ids it had; and one under the same `id` whose bot isn't in the
    /// list any more, which has a new name then. Another bot's under that id is another chat.
    private static func row(of bot: JSONValue, name: String, among names: Set<String>, after old: [Row]) -> Row? {
        guard let chat = bot["canonical_session"], !chat.isNull else { return nil }
        let first = chat["id"]?.stringValue ?? "", now = chat["resolved_id"]?.stringValue ?? ""
        guard !(first.isEmpty && now.isEmpty) else { return nil }
        var row = Row(bot: name, id: first.isEmpty ? now : first, resolvedID: now.isEmpty ? first : now)
        if let was = old.first(where: { $0.bot == name && !$0.ids.isDisjoint(with: row.ids) }) ?? old.first(where: { $0.id == row.id && !names.contains($0.bot) }) {
            row.add(was.ids)
        }
        return row
    }

    /// What stands against a change of the chat under any of these ids, by what's known.
    private func refusal(of change: Change, _ ids: String...) -> Refusal? {
        if rows.contains(where: { ids.contains(where: $0.has) }) { return .botChat(change) }
        return ids.contains(where: isInDoubt) ? .unchecked : nil
    }

    /// How the gateway left it open which chat is the Bot Chat of `bot`; nil where it named one, or doesn't list the bot. With
    /// nobody to say whose the chat is, any bot's silence counts.
    private func silence(of bot: String?) -> Silence? {
        if let bot, !bot.isEmpty { return silent[bot] }
        return silent.values.contains(.null) ? .null : silent.values.first
    }

    // MARK: Before a change

    /// Returns when the chat may be changed, and throws a `Refusal` when it may not. It takes an answer from after the last change
    /// there was at the tap (`ChatTap.epoch`), also one read before it, but only from the connection that's up. So it's one read at
    /// most for a whole tap, however many chats it's for, and one more for each connection that comes up meanwhile; and one failure
    /// for all. All the waits of one tap together take `limit` at most.
    ///
    /// A chat that stands open can get another id, or its title, while the gateway is asked. So it's looked at again after the
    /// last wait (`ChatTap.now`), and the id it has then is returned: the one to change.
    ///
    /// Where the gateway names no Bot Chat for the chat's bot (`Silence`), one called "Bot Chat" can be it, and stays. Not one
    /// the gateway has as archived, which goes even if it was known: a bot's old one could never be deleted otherwise.
    /// - `titles`: what the chat is called where it was tapped (else `ChatTap.titled`), and on its page. Before a delete or an
    ///   archive, "Bot Chat" has the gateway asked what an id became that the store doesn't know.
    /// - `bot`: the bot whose chat it is, as at the tap.
    @discardableResult
    func allow(_ change: Change, _ id: String, titles: [String?] = [], bot: String?, tap: ChatTap) async throws -> String {
        let whose = bot ?? tap.bot
        func called(_ now: ChatTap.Now) -> Bool { titles.contains(Self.title) || tap.titled.contains(id) || now.title == Self.title }
        /// What stands against the change as it is now. Nothing is waited for in it.
        func look(_ now: ChatTap.Now) throws {
            if let known = refusal(of: change, id, now.id) {
                // Still open what became of it: the next tap has it asked again.
                if known == .unchecked { noteChange() }
                throw known
            }
            guard called(now), let how = silence(of: whose) else { return }
            guard how == .null else { throw Refusal.notSaid }
            // The next tap asks again.
            noteChange()
            throw Refusal.unchecked
        }
        /// Whether what became of `owner`'s says something about the chat tapped. Not if another bot has one under that id, unless `owner` is
        /// the bot it was tapped for.
        func isMeant(_ owner: String?, _ now: ChatTap.Now) -> Bool {
            owner == nil || owner == whose || !isAlso(id, besides: owner) && !isAlso(now.id, besides: owner)
        }
        // A chat made from here gets its name at once (Siri's own).
        if change == .rename, started.contains(id), isBotChat(id) != true, !called(tap.now(id, of: whose)) { return id }
        var became: (id: String, on: Int, work: Task<Latest, Error>)?
        defer { became?.work.cancel() }
        while true {
            let now = tap.now(id, of: whose), on = connection
            let looks = (change == .delete || change == .archive) && called(now)
                && !unsupported && !tipUnsupported && !(answeredAt >= tap.epoch && (rows.isEmpty || isBotChat(now.id) == true))
            // Beside the store's question, not after it.
            if looks, became?.id != now.id || became?.on != on, tap.waited < .seconds(limit) {
                became?.work.cancel()
                became = (now.id, on, Task { try await self.latest(of: now.id, bot: bot) })
            }
            try await ask(tap)
            // Its bot has another by now, and what became of this one is on its way.
            if let former = formers.first(where: { !$0.isReplaced && ($0.ids.contains(id) || $0.ids.contains(now.id)) }), let asked = settling[former.asked] {
                do { try await inTime(asked, of: tap) } catch { throw Refusal.unchecked }
                guard connection == on else { continue }
            }
            let owner = self.bot(of: id, for: whose) ?? self.bot(of: now.id, for: whose)
            if owner != nil || called(tap.now(id, of: whose)), silence(of: owner ?? whose) != nil {
                if isMeant(owner, now), await isLetGo(now.id, bot: owner ?? whose, of: tap) {
                    // The list can have come in meanwhile, and name this very chat.
                    let ownerNow = self.bot(of: id, for: whose) ?? self.bot(of: now.id, for: whose) ?? whose
                    if tap.now(id, of: whose).id == now.id, connection == on, ownerNow == owner ?? whose, isMeant(ownerNow, now), silence(of: ownerNow) != nil { return now.id }
                    continue
                }
                try look(tap.now(id, of: whose))
            }
            if looks, !rows.isEmpty, isBotChat(id) != true, isBotChat(now.id) != true {
                guard let became, became.id == now.id, became.on == on else { throw Refusal.unchecked }
                do {
                    if case .other(let last) = try await inTime(became.work, of: tap), isBotChat(last) == true { throw Refusal.botChat(change) }
                } catch {
                    throw error as? Refusal ?? Refusal.unchecked
                }
            }
            // Nothing is waited for from here on.
            let last = tap.now(id, of: whose)
            try look(last)
            if last == now, connection == on { return now.id }
        }
    }

    /// Whether a person archived the chat, by the gateway's own row, asked now: the list's can be old, or show a change on its
    /// way. Not in time, nobody did.
    private func isLetGo(_ id: String, bot: String?, of tap: ChatTap) async -> Bool {
        guard let gateway else { return false }
        let asked = Task { try await gateway.get("/api/sessions/\(id)", bot) }
        defer { asked.cancel() }
        guard let row = try? await inTime(asked, of: tap) else { return false }
        return Self.isLetGo(row)
    }

    /// The ends of a chat that Hermes finds again as the bot's own though it's archived; and a shortening, after which there's a
    /// later part.
    private static let comesBack: Set<String> = ["agent_close", "ws_orphan_reap", "superseded_by_resume", "startup_orphan_reap", "compression"]

    /// Hermes lets the name "Bot Chat" go only for a chat a person archived, not for one its idle cleanup put away
    /// (`auto_archived`). All three have to be said.
    static func isLetGo(_ row: JSONValue) -> Bool {
        guard row["archived"]?.boolValue == true, row["auto_archived"]?.boolValue == false else { return false }
        switch row["end_reason"] {
        case .null?: return true
        case .string(let end)?: return !comesBack.contains(end)
        default: return false
        }
    }

    private func ask(_ tap: ChatTap) async throws {
        while tap.answered != false, !unsupported, answeredAt < tap.epoch {
            let check = Task { try await self.answer(since: tap.epoch) }
            defer { check.cancel() }
            do { try await inTime(check, of: tap) } catch { tap.answered = false }
        }
        if tap.answered == false { throw Refusal.unchecked }
        tap.answered = true
    }

    /// What a Close does before the gateway is asked anything.
    enum Closing: Equatable { case goes, stays, asks }

    /// Closing loses nothing, so only a chat that looks like one waits: called "Bot Chat", or without a title. Once the store's
    /// answer is new, only where the gateway named no Bot Chat for its bot: one called that, or known from before.
    func closing(_ id: String, title: String, bot: String? = nil) -> Closing {
        if let known = refusal(of: .close, id) { return known == .botChat(.close) && silence(of: self.bot(of: id, for: bot)) == nil ? .stays : .asks }
        if id.isEmpty || unsupported { return .goes }
        if answeredAt >= epoch { return title == Self.title && silence(of: bot) != nil ? .asks : .goes }
        if started.contains(id), title != Self.title { return .goes }
        return title == Self.title || Self.isUntitled(title) ? .asks : .goes
    }

    /// Why a chat that has to be asked about (`Closing.asks`) stays, or nil. Without an answer, one called "Bot Chat" stays
    /// and one without a title closes; with no connection that's at once. By the title it has then: one opened without any can
    /// have got it since.
    func whyNotClose(_ id: String, title: String, bot: String? = nil, tap: ChatTap) async -> Refusal? {
        func without() -> Refusal? {
            // What's known of it still holds, also when the answer is old.
            if let known = refusal(of: .close, id, tap.now(id, of: bot).id) { return known }
            return title == Self.title || tap.now(id, of: bot).title == Self.title ? .unchecked : nil
        }
        guard gateway?.isOpen() == true else { return without() }
        do { try await allow(.close, id, titles: [title], bot: bot, tap: tap) } catch {
            return error as? Refusal == .notSaid ? .notSaid : without()
        }
        return nil
    }

    /// "New chat" is what a chat without a title is called here.
    static func isUntitled(_ title: String) -> Bool { title.isEmpty || title == "New chat" }

    // MARK: What an id became

    enum Latest: Equatable {
        case same
        case other(String)
        /// The gateway doesn't know the call.
        case callUnknown
        /// It doesn't have the chat.
        case absent
    }

    /// The id a chat goes under now, if the gateway shortened it (`latest-descendant`). A 404 can mean the call or the chat,
    /// and its words aren't something to build on: the chat itself is asked for then. Throws when it isn't known.
    func latest(of id: String, bot: String?) async throws -> Latest {
        guard let gateway else { throw Refusal.unchecked }
        guard !tipUnsupported else { return .callUnknown }
        let on = connection
        do {
            let r = try await gateway.get("/api/sessions/\(id)/latest-descendant", bot)
            if let now = r["session_id"]?.stringValue, !now.isEmpty { return now == id ? .same : .other(now) }
        } catch HermesAPIError.http(404, _) {
            do { _ = try await gateway.get("/api/sessions/\(id)", bot) } catch HermesAPIError.http(404, _) { return .absent }
        } catch let e as HermesAPIError {
            switch e {
            case .http(405, _), .htmlResponse, .decoding: break
            default: throw e
            }
        }
        // Asked on the last connection: this one's gateway may know it.
        guard on == connection else {
            try Task.checkCancellation()
            return try await latest(of: id, bot: bot)
        }
        tipUnsupported = true
        return .callUnknown
    }

    // MARK: The time

    /// What `work` comes to, or `unchecked` once the time is over: `limit`, or for a tap's own wait what's left of it. The work
    /// isn't ended by that. Whoever waits is let go when ended.
    private func inTime<T: Sendable>(_ work: Task<T, Error>, of tap: ChatTap? = nil) async throws -> T {
        let left = Duration.seconds(limit) - (tap?.waited ?? .zero), from = ContinuousClock.now
        guard left > .zero else { throw Refusal.unchecked }
        defer { tap?.waited += from.duration(to: .now) }
        let gate = OnceGate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                gate.arm(c)
                let timer = Task {
                    try? await Task.sleep(for: left)
                    gate.settle(.failure(Refusal.unchecked))
                }
                gate.onSettle { timer.cancel() }
                Task { gate.settle(await work.result) }
            }
        } onCancel: {
            gate.settle(.failure(CancellationError()))
        }
    }
}

/// One tap of the person's, for however many chats. What it's about stays as it was then, however long the gateway takes:
/// the bot that was picked, and what had been sent in the open chats.
@MainActor
public final class ChatTap {
    /// How old an answer of the store's may be.
    let epoch: Int
    /// The bot of a chat whose row names none.
    let bot: String?
    /// For each chat open then, how often something had been sent in it.
    let sends: [ObjectIdentifier: Int]
    /// Which chats are called "Bot Chat" in the rows it was made on.
    let titled: Set<String>
    /// Whether the store answered for this tap; nil until it was asked.
    var answered: Bool?
    /// How long it has waited for the gateway so far, for all its chats together.
    var waited: Duration = .zero
    /// The bot's chat that stood open under an id at the tap, whatever id it has by now; else one opened under it since. Two bots can
    /// have a chat under one id.
    let chat: @MainActor (_ id: String, _ bot: String?) -> ChatSession?

    init(epoch: Int, bot: String?, sends: [ObjectIdentifier: Int], titled: Set<String> = [],
         chat: @escaping @MainActor (_ id: String, _ bot: String?) -> ChatSession? = { _, _ in nil }) {
        self.epoch = epoch; self.bot = bot; self.sends = sends; self.titled = titled; self.chat = chat
    }

    struct Now: Equatable { var id: String, title: String? }

    /// What the bot's chat tapped as `id` goes under now, and its page's title. A chat that isn't open has the id it had.
    func now(_ id: String, of bot: String?) -> Now {
        guard let open = chat(id, bot) else { return Now(id: id, title: nil) }
        return Now(id: open.storedID.isEmpty ? id : open.storedID, title: open.title)
    }
}
