import SwiftUI
import VoryCore

/// The chat list's settings, backed by UserDefaults under the same keys the rest of the app
/// uses (Settings toggles some of them): read once, written on change, and refreshed from the
/// defaults when another screen writes one. One observable object, so the list's view holds no
/// property wrappers that SwiftUI cannot compare.
@Observable @MainActor
final class ChatListPrefs {
    static let shared = ChatListPrefs()
    private let d: UserDefaults
    private var observer: Any?

    // MARK: The list's own bot, per gateway

    /// The gateway that `bot` and `project` are of.
    private(set) var gateway: UUID?
    /// The bot the list shows. Nil on a gateway opened for the first time, until a bot is selected there. Changed by
    /// `choose`, never by a chat that's opened or closed.
    private(set) var bot: ListBot?
    /// The project the list is narrowed to.
    var project = ProjectChoice.any {
        didSet {
            guard project != oldValue else { return }
            // Chosen before the gateway has named its bots: going to the default bot then would take it away again.
            if launching, !refreshing, project != .any { launch = .over }
            if let gateway { keepOwn(project.kept, ListChoices.Key.project(gateway)) }
        }
    }
    /// The list goes to the default bot once per start of the app, on the first of the person's own gateways that's opened
    /// (`settle`), unless a bot or a project was chosen there before. Another gateway keeps what was chosen there, and so does
    /// the way back from the demo, which doesn't use the one time up.
    private enum Launch { case ahead, on(UUID), over }
    @ObservationIgnored private var launch = Launch.ahead
    private var launching: Bool {
        if case .on(let first) = launch { return !inDemo && first == gateway }
        return false
    }

    /// Another gateway: its own bot and project, or what was chosen before there were any. `selected`: the bot it had in use
    /// last.
    func open(_ gateway: UUID, selected: String?) {
        self.gateway = gateway
        if !inDemo {
            switch launch {
            case .ahead: launch = .on(gateway)
            case .on(let first): if first != gateway { launch = .over }
            case .over: break
            }
        }
        take(selected: selected)
    }

    /// The person chose what the list shows. A project of another bot's goes.
    func choose(_ new: ListBot) {
        if launching { launch = .over }
        guard new != bot else { return }
        setBot(new)
        project = project.afterChoosingAnotherBot()
    }

    /// The gateway named its bots. As the app starts, a list of one bot goes to the default bot (`launch`); after that only one
    /// of a bot that's gone changes.
    func settle(bots: [String], selected: String?, defaultBot: String?) {
        if bot == nil { take(selected: selected) }
        guard let was = bot, !bots.isEmpty else { return }
        let now = (launching ? was.atLaunch(defaultBot: defaultBot) : was).among(bots, defaultBot: defaultBot)
        if launching { launch = .over }
        guard now != was else { return }
        setBot(now)
        project = project.afterChoosingAnotherBot()
    }

    /// A bot was renamed here: the list and its project go along, also on a gateway that isn't open.
    func renamed(_ old: String, to new: String, on gateway: UUID) {
        if gateway == self.gateway {
            if let bot { setBot(bot.renamed(old, to: new)) }
            project = project.renamed(old, to: new)
            return
        }
        let botKey = ListChoices.Key.bot(gateway), projectKey = ListChoices.Key.project(gateway)
        if let kept = ListBot(kept: d.string(forKey: botKey)), kept.renamed(old, to: new) != kept { d.set(kept.renamed(old, to: new).kept, forKey: botKey) }
        let kept = ProjectChoice(kept: d.string(forKey: projectKey))
        if kept.renamed(old, to: new) != kept { d.set(kept.renamed(old, to: new).kept, forKey: projectKey) }
    }

    private func setBot(_ new: ListBot) {
        guard new != bot else { return }
        bot = new
        if let gateway, !inMemory, !refreshing { d.set(new.kept, forKey: ListChoices.Key.bot(gateway)) }
    }

    /// What's kept for the gateway, or was chosen before. The demo starts on its selected bot and reads neither: what the
    /// person chose was on a gateway of their own. Only a start with the old names among its arguments counts there too.
    private func take(selected: String?) {
        guard let gateway else { return }
        let own = inDemo && !launchedWithOld
            ? ListBot.takenOver(allBots: false, selected: selected).map { (bot: $0, project: ProjectChoice.any) }
            : ListChoices.ofGateway(gateway, selected: selected, in: d, onlyOld: launchedWithOld)
        let was = refreshing
        refreshing = true
        defer { refreshing = was }
        bot = own?.bot
        project = inDemo ? .any : own?.project ?? .any
    }

    /// Whom the list asks on this gateway.
    func listed(_ runtime: GatewayRuntime) -> ListedBots {
        let own = gateway == runtime.connection.id ? bot : nil
        return ListedBots(own ?? .takenOver(allBots: false, selected: runtime.selectedProfile),
                          bots: runtime.profilesLoaded ? runtime.profiles.map(\.name) : nil)
    }

    // MARK: What it shows, on every gateway

    var choices: ListChoices {
        didSet {
            guard choices != oldValue, !inMemory, !refreshing else { return }
            // Several keys, and each write has the defaults read back: not before the last one is in.
            refreshing = true
            choices.keep(in: d)
            refreshing = false
        }
    }
    /// Something is left out, or the list is narrowed to a project.
    var filtering: Bool { !choices.isUnfiltered || project != .any }
    func clearFilters() {
        choices.clearFilters()
        project = .any
    }

    var aiTitles: Bool { didSet { if aiTitles != oldValue { d.set(aiTitles, forKey: ChatSummarizer.titlesKey) } } }
    var aiPreviews: Bool { didSet { if aiPreviews != oldValue { d.set(aiPreviews, forKey: ChatSummarizer.previewsKey) } } }
    var collapsedRaw: String { didSet { if collapsedRaw != oldValue { keepOwn(collapsedRaw, "chats.byProject.collapsed") } } }
    var archivedRoomsRaw: String { didSet { if archivedRoomsRaw != oldValue { keepOwn(archivedRoomsRaw, "chats.archivedRooms") } } }
    /// The Scheduled section open (#673): closed until it's opened, then as it was left, on this device. Not a setting.
    var scheduledOpen: Bool { didSet { if scheduledOpen != oldValue { d.set(scheduledOpen, forKey: "chats.scheduled.open") } } }

    // MARK: The demo

    /// While the demo runs, the list's bot, its filters, its view, the folded projects and the archived rooms are the demo's,
    /// for its life (#494): its projects and rooms are not the person's, and kept they left the person's list filtered to a
    /// project they don't have. It starts with the standard choices: with the person's "Needs you" on, its list came up nearly
    /// empty. Leaving it brings the person's own back.
    var inDemo = false {
        didSet {
            guard inDemo != oldValue else { return }
            guard inDemo else { gateway = nil; bot = nil; refresh(); return }
            project = .any; collapsedRaw = ""; archivedRoomsRaw = ""
            if !launchedWithOld { choices = ListChoices() }
        }
    }
    /// The app was started with one of the old names among its arguments, as the UI tests do. They hold for that run alone,
    /// whatever is kept, and nothing is kept of it.
    @ObservationIgnored private let launchedWithOld: Bool
    private var inMemory: Bool { inDemo || launchedWithOld }

    /// The project, the folded ones and the archived rooms, kept outside the demo, and only when it is not what is kept
    /// already: coming back from the demo puts the person's own back from the defaults and wrote them over themselves, an
    /// absent one as "" (#494). Never while the defaults are read back (`refresh`), and "what is kept" is read as the prefs
    /// read it: a number or a Bool under the key reads as no value there, while `string(forKey:)` made it "1", so leaving the
    /// demo wrote "" over it (#512).
    private func keepOwn(_ value: String, _ key: String) {
        guard !inMemory, !refreshing, value != (d.object(forKey: key) as? String ?? "") else { return }
        #if DEBUG
        Self.traceOwnWrite(key, was: d.object(forKey: key), now: value, inDemo: inDemo)
        #endif
        d.set(value, forKey: key)
    }
    /// While `refresh` reads the defaults back: what it sets is what is kept, so nothing is written (#512).
    @ObservationIgnored private var refreshing = false
    #if DEBUG
    /// The writes through `keepOwn`, the last eight, each with the frames that called it (symbol names
    /// only), and how many there have been: the no-trace tests name them when the person's own keys changed (#512).
    static private(set) var ownWritesForTests: [String] = []
    static private(set) var ownWriteCountForTests = 0
    private static func traceOwnWrite(_ key: String, was: Any?, now: String, inDemo: Bool) {
        let frames = Thread.callStackSymbols.dropFirst(2).prefix(6).map { line in
            line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first.map(String.init) ?? "?"
        }
        ownWriteCountForTests += 1
        ownWritesForTests.append("\(key): \(was.map { "\($0)" } ?? "absent") -> \"\(now)\" (inDemo \(inDemo)) from \(frames.joined(separator: " < "))")
        if ownWritesForTests.count > 8 { ownWritesForTests.removeFirst(ownWritesForTests.count - 8) }
    }
    #endif

    // MARK: The bots' looks

    var botColorsRaw: String { didSet { if botColorsRaw != oldValue { d.set(botColorsRaw, forKey: BotColors.storageKey) } } }
    var botAvatarsRaw: String { didSet { if botAvatarsRaw != oldValue { d.set(botAvatarsRaw, forKey: BotAvatarStore.storageKey) } } }
    var glassAll: Bool { didSet { if glassAll != oldValue { d.set(glassAll, forKey: BotAvatarStore.glassAllKey) } } }

    /// `defaults`: the tests' own.
    init(defaults: UserDefaults = .standard, arguments: [String: Any] = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)) {
        d = defaults
        launchedWithOld = ListChoices.OldKey.all.contains { arguments[$0] != nil }
        choices = ListChoices(d, onlyOld: launchedWithOld)
        aiTitles = d.object(forKey: ChatSummarizer.titlesKey) as? Bool ?? ChatSummarizer.titlesOn
        aiPreviews = d.object(forKey: ChatSummarizer.previewsKey) as? Bool ?? ChatSummarizer.previewsOn
        collapsedRaw = d.object(forKey: "chats.byProject.collapsed") as? String ?? ""
        archivedRoomsRaw = d.object(forKey: "chats.archivedRooms") as? String ?? ""
        scheduledOpen = d.bool(forKey: "chats.scheduled.open")
        botColorsRaw = d.object(forKey: BotColors.storageKey) as? String ?? ""
        botAvatarsRaw = d.object(forKey: BotAvatarStore.storageKey) as? String ?? ""
        glassAll = d.object(forKey: BotAvatarStore.glassAllKey) as? Bool ?? false
        // Under the new names from here on: the old ones aren't read a second time.
        if !launchedWithOld { choices.keep(in: d) }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: d, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Another screen wrote one of the keys: take the new value, only where it differs.
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if !inMemory {
            let new_choices = ListChoices(d); if new_choices != choices { choices = new_choices }
            if let gateway {
                if let new_bot = ListBot(kept: d.string(forKey: ListChoices.Key.bot(gateway))), new_bot != bot { bot = new_bot }
                let new_project = ProjectChoice(kept: d.object(forKey: ListChoices.Key.project(gateway)) as? String); if new_project != project { project = new_project }
            } else if project != .any { project = .any }
        }
        let new_aiTitles = d.object(forKey: ChatSummarizer.titlesKey) as? Bool ?? ChatSummarizer.titlesOn; if new_aiTitles != aiTitles { aiTitles = new_aiTitles }
        let new_aiPreviews = d.object(forKey: ChatSummarizer.previewsKey) as? Bool ?? ChatSummarizer.previewsOn; if new_aiPreviews != aiPreviews { aiPreviews = new_aiPreviews }
        let new_scheduledOpen = d.bool(forKey: "chats.scheduled.open"); if new_scheduledOpen != scheduledOpen { scheduledOpen = new_scheduledOpen }
        if !inDemo {
            let new_collapsedRaw = d.object(forKey: "chats.byProject.collapsed") as? String ?? ""; if new_collapsedRaw != collapsedRaw { collapsedRaw = new_collapsedRaw }
            let new_archivedRoomsRaw = d.object(forKey: "chats.archivedRooms") as? String ?? ""; if new_archivedRoomsRaw != archivedRoomsRaw { archivedRoomsRaw = new_archivedRoomsRaw }
        }
        let new_botColorsRaw = d.object(forKey: BotColors.storageKey) as? String ?? ""; if new_botColorsRaw != botColorsRaw { botColorsRaw = new_botColorsRaw }
        let new_botAvatarsRaw = d.object(forKey: BotAvatarStore.storageKey) as? String ?? ""; if new_botAvatarsRaw != botAvatarsRaw { botAvatarsRaw = new_botAvatarsRaw }
        let new_glassAll = d.object(forKey: BotAvatarStore.glassAllKey) as? Bool ?? false; if new_glassAll != glassAll { glassAll = new_glassAll }
    }
}
