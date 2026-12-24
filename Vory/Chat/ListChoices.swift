import Foundation
import VoryCore

/// The bot the Chats list shows: every bot's chats, or one bot's. The list's own choice, kept per gateway: opening a chat
/// selects that chat's bot, and the list doesn't follow it.
enum ListBot: Equatable, Sendable {
    case all
    case one(String)

    /// As it's kept. No bot can be called "*".
    var kept: String { switch self { case .all: return "*"; case .one(let bot): return bot } }
    init?(kept: String?) {
        guard let kept, !kept.isEmpty else { return nil }
        self = kept == "*" ? .all : .one(kept)
    }

    /// The choice before there was one of the list's own: "All bots" on, or the selected bot. Nil while none is selected
    /// yet: there's nothing to go by, so nothing is kept.
    static func takenOver(allBots: Bool, selected: String?) -> ListBot? {
        if allBots { return .all }
        guard let selected, !selected.isEmpty else { return nil }
        return .one(selected)
    }

    /// At launch a list of one bot goes to the default bot, when one is chosen. Every bot's stays.
    func atLaunch(defaultBot: String?) -> ListBot {
        guard case .one = self, let defaultBot else { return self }
        return .one(defaultBot)
    }

    /// Once the gateway has named its bots: one it doesn't have gives way to the default bot, else to all of them. A
    /// gateway that names none changes nothing.
    func among(_ bots: [String], defaultBot: String?) -> ListBot {
        guard case .one(let bot) = self, !bots.isEmpty, !bots.contains(bot) else { return self }
        guard let defaultBot, bots.contains(defaultBot) else { return .all }
        return .one(defaultBot)
    }

    func renamed(_ old: String, to new: String) -> ListBot { self == .one(old) ? .one(new) : self }
}

/// Whom the list asks for chats: the choice, on the gateway as it is.
enum ListedBots: Equatable, Sendable {
    /// Every bot's chats, and the gateway hasn't named its bots yet: the kept list stays, and nothing is asked.
    case waiting
    /// The gateway has no named bots. One request without a name; that isn't the same as every bot's.
    case nameless
    case one(String)
    case every([String])

    /// `bots`: the gateway's, nil until it has answered for them. `choice` is nil on a gateway that's opened for the first
    /// time, until a bot is selected there: it's asked without a name, for whichever bot it has in use.
    init(_ choice: ListBot?, bots: [String]?) {
        switch (choice, bots) {
        case (.all?, nil): self = .waiting
        case (.one(let bot)?, nil): self = .one(bot)
        case (_, let bots?) where bots.isEmpty: self = .nameless
        case (_, let bots?) where bots.count == 1: self = .one(bots[0])
        case (.all?, let bots?): self = .every(bots)
        case (.one(let bot)?, _): self = .one(bot)
        case (nil, _): self = .nameless
        }
    }

    /// The one bot whose chats are shown, if it's one.
    var bot: String? { if case .one(let bot) = self { return bot }; return nil }

    /// The names to ask by, "" for a request without one.
    var asked: [String] {
        switch self {
        case .waiting: return []
        case .nameless: return [""]
        case .one(let bot): return [bot]
        case .every(let bots): return bots
        }
    }
    /// How many chats to ask each for. One list gets a longer page than each of several.
    var page: Int { if case .every = self { return 50 }; return 100 }
    /// Rows of several bots, so each says whose it is.
    var several: Bool { switch self { case .every, .waiting: return true; case .one, .nameless: return false } }
    /// Whether a row of `bot`'s says whose it is: among several, and in one bot's list for another bot's chat, which is
    /// there because it needs you (`shows`). It looked like one of the list's own.
    func namesBot(ofRow bot: String) -> Bool {
        if case .one(let listed) = self { return bot != listed }
        return several
    }
    /// The list kept on disk, by the names it has always had.
    var cache: String? {
        switch self {
        case .waiting, .every: return "*"
        case .nameless: return nil
        case .one(let bot): return bot
        }
    }

    /// Whether an open chat the gateway hasn't listed gets a row: any bot's among several, else that bot's own. One that
    /// needs you always has its row.
    func shows(chatOf bot: String, needsYou: Bool) -> Bool {
        guard !needsYou, case .one(let listed) = self else { return true }
        return listed == bot
    }

    /// Rows kept on disk for this list. One without a bot is the list's own, and it's written onto the row here: once the list
    /// shows another bot nothing would say it any more.
    func marked(_ rows: [StoredSession]) -> [StoredSession] {
        guard let bot else { return rows }
        return rows.map { row in
            guard row.profile?.isEmpty ?? true else { return row }
            var own = row
            own.profile = bot
            return own
        }
    }
}

/// Whose chat a row is, for what's sent about it: archive, delete, pin and move. The list writes the bot onto each row it
/// reads for one (`askEachBot`, `ListedBots.marked`), so a row without one was read without a name, or for a list nobody knows.
/// It's never taken for the chat of the bot the list shows now: that can be another one by then.
enum RowOwner: Hashable, Sendable {
    case bot(String)
    /// The gateway has no named bots: sent without a name.
    case nameless
    /// One of several, and nothing says which: nothing is sent. The selected bot could have a chat of the same id.
    case unknown

    /// `readFor`: the list the row was read for, nil when that isn't known. `now`: the one that's shown. A row read without a
    /// name is sent for without one, but not once the gateway has named its bots.
    init(_ rowBot: String?, readFor: ListedBots?, now: ListedBots) {
        if let rowBot, !rowBot.isEmpty { self = .bot(rowBot); return }
        self = readFor == .nameless && now == .nameless ? .nameless : .unknown
    }

    /// The bot's name, nil with none or when it can't be told: for its face, and for opening the chat.
    var bot: String? { if case .bot(let bot) = self { return bot }; return nil }

    /// Whether the row shows a face. `always`: the Mac's rows, which read like a list of conversations with someone. Else where
    /// the list's own bot doesn't say it, and that's the list the rows were `readFor`: they stay while the list goes to another
    /// bot, and judged by that one each got a face, moved over, and went with the answer. Nil, with rows that can be any
    /// list's: as among several, or not, by the list there is `now`. One whose bot can't be told has none: the selected bot's
    /// would say something untrue.
    func showsFace(always: Bool, readFor: ListedBots?, now: ListedBots) -> Bool {
        switch self {
        case .unknown: return false
        case .nameless: return always
        case .bot(let bot): return always || (readFor?.namesBot(ofRow: bot) ?? now.several)
        }
    }

    struct NotKnown: LocalizedError, Equatable {
        var errorDescription: String? { "Vory can't tell which bot this chat is with, so nothing was changed." }
    }
    /// The name to send, "" for none. Never the selected bot's in its place.
    func name() throws -> String {
        switch self {
        case .bot(let bot): return bot
        case .nameless: return ""
        case .unknown: throw NotKnown()
        }
    }
}

/// The bot a new chat starts with: the one whose page or chat is in front, else the list's, else the selected one. `list`
/// is nil anywhere but on the Chats tab.
enum NewChatBot {
    static func bot(inFront front: String?, list: ListBot?, selected: String?) -> String? {
        if let front, !front.isEmpty { return front }
        if case .one(let bot)? = list { return bot }
        return selected
    }
}

/// The list narrowed to a project. Two bots can each have a project with the same id, so it stands with its bot, "" on a
/// gateway without named bots.
enum ProjectChoice: Hashable, Sendable {
    case any
    case none
    case project(id: String, bot: String)

    /// As it's kept: the bot, a line break, the id. Neither can hold a line break.
    var kept: String {
        switch self {
        case .any: return ""
        case .none: return "__none__"
        case .project(let id, let bot): return bot + "\n" + id
        }
    }
    init(kept: String?) {
        guard let kept, !kept.isEmpty else { self = .any; return }
        if kept == "__none__" { self = .none; return }
        let parts = kept.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        self = parts.count == 2 && !parts[1].isEmpty ? .project(id: parts[1], bot: parts[0]) : .any
    }

    /// The choice from before, which named no bot. It was the selected bot's, so it's taken only where the list starts on
    /// that one, and only by the first gateway opened: it didn't say which gateway's it was either. Else it's cleared,
    /// which shows more and never less.
    static func takenOver(_ old: String, list: ListBot, selected: String?, firstGateway: Bool) -> ProjectChoice {
        if old.isEmpty { return .any }
        if old == "__none__" { return .none }
        guard firstGateway, let selected, !selected.isEmpty, list == .one(selected) else { return .any }
        return .project(id: old, bot: selected)
    }

    /// The project for a new chat with `bot`: only one of its own. "" for none.
    func id(for bot: String?) -> String {
        if case .project(let id, let owner) = self, owner == bot ?? "" { return id }
        return ""
    }

    /// After another bot was chosen for the list: a project is cleared. "No project" says nothing of a bot and stays.
    func afterChoosingAnotherBot() -> ProjectChoice { if case .project = self { return .any }; return self }

    func renamed(_ old: String, to new: String) -> ProjectChoice {
        if case .project(let id, old) = self { return .project(id: id, bot: new) }
        return self
    }

    /// Whether a chat of `bot` stays in the list. `projectOf` is its own bot's grouping and no other's.
    func lets(_ id: String, of bot: String, projectOf: (_ id: String, _ bot: String) -> String?) -> Bool {
        switch self {
        case .any: return true
        case .none: return projectOf(id, bot) == nil
        case .project(let project, let owner): return owner == bot && projectOf(id, bot) == project
        }
    }
}

/// Which chats the list shows: one choice, where there were three switches.
enum ListShow: String, Sendable, CaseIterable {
    case all, needsYou, working, pinned

    /// Several at once showed only the chats that fit them all. The first of these three holds each of those chats.
    static func takenOver(pinned: Bool, needsYou: Bool, working: Bool) -> ListShow {
        if needsYou { return .needsYou }
        if pinned { return .pinned }
        return working ? .working : .all
    }
}

enum ListLayout: String, Sendable, CaseIterable { case chats, byBot, byProject }

/// `bot` and `model` are orders from before. They stay for whoever has them, until another is chosen.
enum ListSort: String, Sendable, CaseIterable {
    case recent, name, bot, model
    static func takenOver(_ old: String) -> ListSort { old == "title" ? .name : ListSort(rawValue: old) ?? .recent }
}

/// The list's choices that hold on every gateway.
struct ListChoices: Equatable, Sendable {
    var show = ListShow.all
    var layout = ListLayout.chats
    var sort = ListSort.recent
    // Archived, Kanban and scheduled chats are asked for only while they're on: off by default, nothing would tell
    // that there are any.
    var archived = true
    var kanban = true
    var scheduled = true
    var groupChats = false

    enum Key {
        static let show = "list.show", layout = "list.layout", sort = "list.sort", archived = "list.archived",
                   kanban = "list.kanban", scheduled = "list.scheduled", groupChats = "list.groupChats"
        static let all = [show, layout, sort, archived, kanban, scheduled, groupChats]
        static func bot(_ gateway: UUID) -> String { "list.bot." + gateway.uuidString }
        static func project(_ gateway: UUID) -> String { "list.project." + gateway.uuidString }
    }
    /// The names from before: read once, never written, so an older build still finds its own.
    enum OldKey {
        static let allBots = "chats.allBots", pinned = "chats.filter.pinned", needsYou = "chats.filter.needsYou",
                   working = "chats.filter.live", archived = "chats.filter.archived", kanban = "chats.filter.kanban",
                   groupChats = "chats.filter.groups", sort = "chats.sort", byProject = "chats.byProject",
                   project = "chats.filter.project"
        static let all = [allBots, pinned, needsYou, working, archived, kanban, groupChats, sort, byProject, project]
    }

    init() {}

    /// Nothing is filtered out: what Clear Filters comes back to. The view and the order aren't filters.
    var isUnfiltered: Bool { show == .all && archived && kanban && scheduled && !groupChats }
    mutating func clearFilters() {
        let standard = ListChoices()
        show = standard.show
        archived = standard.archived
        kanban = standard.kanban
        scheduled = standard.scheduled
        groupChats = standard.groupChats
    }

    /// What's kept, or what was chosen before, for each choice that isn't kept yet. `onlyOld`: as if nothing were kept.
    init(_ d: UserDefaults, onlyOld: Bool = false) {
        func kept(_ key: String) -> Any? { onlyOld ? nil : d.object(forKey: key) }
        func on(_ key: String, _ old: String?, _ standard: Bool) -> Bool {
            kept(key) as? Bool ?? old.flatMap { d.object(forKey: $0) as? Bool } ?? standard
        }
        func had(_ old: String) -> Bool { d.object(forKey: old) as? Bool ?? false }
        let standard = ListChoices()
        show = (kept(Key.show) as? String).flatMap(ListShow.init(rawValue:))
            ?? .takenOver(pinned: had(OldKey.pinned), needsYou: had(OldKey.needsYou), working: had(OldKey.working))
        layout = (kept(Key.layout) as? String).flatMap(ListLayout.init(rawValue:)) ?? (had(OldKey.byProject) ? .byProject : .chats)
        sort = (kept(Key.sort) as? String).flatMap(ListSort.init(rawValue:)) ?? .takenOver(d.object(forKey: OldKey.sort) as? String ?? "")
        archived = on(Key.archived, OldKey.archived, standard.archived)
        kanban = on(Key.kanban, OldKey.kanban, standard.kanban)
        scheduled = on(Key.scheduled, nil, standard.scheduled)
        groupChats = on(Key.groupChats, OldKey.groupChats, standard.groupChats)
    }

    /// Everything under its new name, so the old ones aren't read again.
    func keep(in d: UserDefaults) {
        d.set(show.rawValue, forKey: Key.show)
        d.set(layout.rawValue, forKey: Key.layout)
        d.set(sort.rawValue, forKey: Key.sort)
        d.set(archived, forKey: Key.archived)
        d.set(kanban, forKey: Key.kanban)
        d.set(scheduled, forKey: Key.scheduled)
        d.set(groupChats, forKey: Key.groupChats)
    }

    /// A gateway's own two choices: what's kept, or what was chosen before, kept from then on. Nil while that can't be told
    /// yet, with no bot selected. `onlyOld`: as if nothing were kept, and nothing is.
    static func ofGateway(_ gateway: UUID, selected: String?, in d: UserDefaults, onlyOld: Bool = false) -> (bot: ListBot, project: ProjectChoice)? {
        if !onlyOld, let bot = ListBot(kept: d.string(forKey: Key.bot(gateway))) {
            return (bot, ProjectChoice(kept: d.string(forKey: Key.project(gateway))))
        }
        guard let bot = ListBot.takenOver(allBots: d.object(forKey: OldKey.allBots) as? Bool ?? false, selected: selected) else { return nil }
        let first = onlyOld || !d.dictionaryRepresentation().keys.contains { $0.hasPrefix("list.bot.") }
        let project = ProjectChoice.takenOver(d.object(forKey: OldKey.project) as? String ?? "", list: bot, selected: selected, firstGateway: first)
        guard !onlyOld else { return (bot, project) }
        d.set(bot.kept, forKey: Key.bot(gateway))
        d.set(project.kept, forKey: Key.project(gateway))
        return (bot, project)
    }
}
