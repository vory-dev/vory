import Foundation

/// The gateway's projects, and which stored chat sits in which project. The gateway keeps projects per bot, and so does
/// this: one place per bot, by its name, whichever bot is selected. A read names its bot and writes to that place alone,
/// so an answer that comes late can't land with another bot (#995).
/// Nothing is known until a read ran: `available` is nil, then false on a gateway whose
/// Hermes has no projects methods (JSON-RPC -32601, the only way to tell), true otherwise.
@MainActor
@Observable
public final class ProjectsStore {
    public private(set) var available: Bool?
    /// Why a bot's last read brought no projects, in the gateway's words, by the bot's name. Gone as the next one begins.
    private var failures: [String: String] = [:]
    /// The selected bot's.
    public var lastError: String? { failures[selectedBot] }
    /// The same for `profile` (nil or "": the selected bot).
    public func lastError(of profile: String?) -> String? { failures[bot(profile)] }
    /// One bot's projects, the active one, and which of its chats is in which.
    public struct Scope: Equatable, Sendable {
        public var projects: [Project] = []
        /// Stored session id → project id, from `projects.tree`. Sessions in the gateway's auto
        /// groups (a git root nobody made a project of) and in its Home bucket are absent.
        public var membership: [String: String] = [:]
        public var activeID: String?
        public init(projects: [Project] = [], membership: [String: String] = [:], activeID: String? = nil) {
            self.projects = projects
            self.membership = membership
            self.activeID = activeID
        }
    }
    /// What each bot is known to have, by its name; "" for a read made while no bot was selected, which is no named
    /// bot's. A bot that isn't in here hasn't been read, which isn't the same as having no projects (#872).
    private var scopes: [String: Scope] = [:]
    /// False once the gateway answered that it cannot re-home a chat (an older Hermes).
    public private(set) var canMove = true

    // The selected bot's, for whoever names none. Empty while they aren't known.
    public var projects: [Project] { scopes[selectedBot]?.projects ?? [] }
    public var activeID: String? { scopes[selectedBot]?.activeID }
    public var membership: [String: String] { scopes[selectedBot]?.membership ?? [:] }
    /// Every other named bot's, by its name.
    public var others: [String: Scope] {
        let selected = selectedBot
        return scopes.filter { $0.key != selected && !$0.key.isEmpty }
    }
    /// What `profile` (nil or "": the selected bot) is known to have, nil while it hasn't been read.
    public func scope(of profile: String?) -> Scope? { scopes[bot(profile)] }

    /// The store's way to the gateway: `attach(_:)` sets it from the runtime, and the tests give it a fake.
    struct Gateway: Sendable {
        /// `profile` nil sends no name: the store has settled whose call it is.
        var call: @MainActor @Sendable (_ method: String, _ params: [String: JSONValue], _ profile: String?) async throws -> JSONValue
        var selectedProfile: @MainActor @Sendable () -> String?
        /// The id a chat of `bot` goes under now, once it may be moved; throws a `BotChats.Refusal` when it may not. With nobody to ask
        /// (nil), no chat is moved.
        var allowMove: (@MainActor @Sendable (_ id: String, _ bot: String?, _ tap: ChatTap) async throws -> String)?
    }
    @ObservationIgnored var gateway: Gateway?
    /// The windows' clock and wait. The tests drive both.
    @ObservationIgnored var now: @MainActor @Sendable () -> Date = { Date() }
    @ObservationIgnored var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// For moving chats, which needs the session authority and the open chats.
    @ObservationIgnored private weak var runtime: GatewayRuntime?

    /// What one bot's reads note for themselves: the two halves they brought, which reads run and wait, and what the last
    /// wide read found. None of it is another bot's.
    @MainActor private final class Reads {
        /// The bot's name, "" while none is selected.
        let bot: String
        init(bot: String) { self.bot = bot }
        /// The name on a call; none for "".
        var profile: String? { bot.isEmpty ? nil : bot }

        /// The last answers of `projects.list` and `projects.tree`. Shown once both are there (`show`).
        var list: (projects: [Project], activeID: String?)?
        var membership: [String: String]?
        /// The reads' numbers, for an older one that ends after a newer one, or after a move it doesn't know.
        var listTurn = Turn(), treeTurn = Turn()

        /// `refresh`: one runs at a time, and one more follows however many asked meanwhile.
        var refreshing = false
        var refreshQueued = false
        /// Somebody asked for this bot by its name, so the read that follows runs even if another bot is selected by then.
        var refreshNamed = false
        /// Reads begun and finished, by number. Whoever asks waits for the read numbered to answer.
        var refreshStarted = 0
        var refreshDone = 0
        var refreshWaiters: [Int: (target: Int, resume: CheckedContinuation<Void, Never>)] = [:]
        var nextRefreshWaiter = 0

        // The tree reads that several requests can share (`requestTree`, `refreshTree`).
        var treeRunning = false
        /// A request came after the running read began and that read doesn't answer it: one trailing read does.
        var treeWanted = false
        /// A change was announced after the last read began, so that read doesn't answer it: loads don't share the last
        /// read until one begins after it.
        var treeAskedSinceStart = false
        /// The last read failed: loads don't share it, so the next one asks again, after the floor.
        var treeReadFailed = false
        var treeLastStart = Date.distantPast
        /// Reads begun and finished, by number. A request waits for the read numbered to answer it.
        var treeStarted = 0
        var treeDone = 0
        var treeTrailing: Task<Void, Never>?
        var treeWaiters: [Int: (target: Int, fresh: Bool, resume: CheckedContinuation<Void, Never>)] = [:]
        var nextTreeWaiter = 0

        /// What the last wide read found, for the projects the usual limit cut.
        var wide: Wide?
    }

    /// Reads are numbered as they begin, and what's shown keeps the number of the read it came from: an older read that
    /// finishes later never replaces a newer one.
    private struct Turn {
        private var begun = 0, shown = 0
        mutating func begin() -> Int { begun += 1; return begun }
        /// Whether read `number` is still newer than what's shown; it's what's shown from now on.
        mutating func take(_ number: Int) -> Bool {
            guard number > shown else { return false }
            shown = number
            return true
        }
        /// Whether what read `number` finds still counts.
        func applies(_ number: Int) -> Bool { number > shown }
        /// No read begun before now applies any more.
        mutating func closeEarlier() { shown = begun }
    }

    @ObservationIgnored private var reads: [String: Reads] = [:]

    private var selectedBot: String { gateway?.selectedProfile() ?? "" }
    /// The gateway answered for its bots and named none (`keepOnly`).
    private var namesNoBots = false
    /// The bot a caller means: the one it names, else the selected one. On a gateway that names no bots, every name means
    /// the place without one: a chat there says "default", which is nobody's name.
    private func bot(_ profile: String?) -> String {
        if let profile, !profile.isEmpty, !namesNoBots || !selectedBot.isEmpty { return profile }
        return selectedBot
    }
    private func reads(of profile: String?) -> Reads { reads(named: bot(profile)) }
    private func reads(named name: String) -> Reads {
        if let r = reads[name] { return r }
        let r = Reads(bot: name)
        reads[name] = r
        return r
    }
    /// False once the bot was let go (`keepOnly`): what a read still brings for it then isn't shown.
    private func isKept(_ r: Reads) -> Bool { reads[r.bot] === r }
    private func isSelected(_ r: Reads) -> Bool { r.bot == selectedBot }
    /// Whether a read of this bot that nobody named still counts: it's the selected one, or the one the chat list shows,
    /// which stays there while a chat with another bot is open. With every bot listed only the selected one: going through
    /// several must not read each, and the list's next load has them all read.
    private func isWanted(_ r: Reads) -> Bool { isSelected(r) || pendingOthers == [r.bot] }

    /// Puts what a bot's reads brought in its place, once both halves are there: its projects alone would show every
    /// chat of it as being in none. The same answer again writes nothing: whoever shows any bot's projects is redrawn by
    /// a write, and with every bot in one list each round of reads made one per bot.
    private func show(_ r: Reads) {
        guard isKept(r), let list = r.list, let membership = r.membership else { return }
        let scope = Scope(projects: list.projects, membership: membership, activeID: list.activeID)
        if scopes[r.bot] != scope { scopes[r.bot] = scope }
        noteFailure(nil, of: r)
    }

    /// Why a bot's read brought nothing, kept with that bot.
    private func noteFailure(_ why: String?, of r: Reads) {
        if isKept(r), failures[r.bot] != why { failures[r.bot] = why }
    }

    private func noteAvailable(_ has: Bool) { if available != has { available = has } }

    /// The gateway has no projects: nothing is known of any bot.
    private func forgetAll() {
        for r in reads.values { r.list = nil; r.membership = nil }
        if !scopes.isEmpty { scopes = [:] }
        if !failures.isEmpty { failures = [:] }
    }

    /// The gateway named its bots: the ones it no longer has are let go, and whoever waits for a read of one goes on. The
    /// selected bot stays whether it's in the list or not; the place without a name goes once a named bot is selected. An
    /// empty list lets go of nothing: a gateway can have no named bots. A list that failed, or hasn't come yet, isn't one
    /// to call this with.
    func keepOnly(_ names: [String]) {
        if namesNoBots != names.isEmpty { namesNoBots = names.isEmpty }
        guard !names.isEmpty else { return }
        let kept = Set(names).union([selectedBot])
        pendingOthers.removeAll { !kept.contains($0) }
        for (name, r) in reads where !kept.contains(name) {
            reads[name] = nil
            r.treeTrailing?.cancel()
            r.treeTrailing = nil
            resumeTreeWaiters(of: r, upTo: .max)
            resumeRefreshWaiters(of: r, upTo: .max)
        }
        // One write for all that go, and none when nobody does.
        let left = scopes.filter { kept.contains($0.key) }
        if left.count != scopes.count { scopes = left }
        let said = failures.filter { kept.contains($0.key) }
        if said.count != failures.count { failures = said }
    }

    /// Rows `projects.tree` asks each project for. The chat list shows a few hundred rows at
    /// most; 2000 made the gateway probe git folders for two thousand chats, which held its
    /// queue for seconds and turned into reconnects (#819: about 500 tree calls in one 10-minute
    /// capture from one phone).
    static let treeSessionLimit = 400
    /// The most a wide read asks for (the old limit), for a project the usual limit cut.
    static let wideSessionLimit = 2000
    /// At most one wide read per bot in this time; between them, a cut project keeps the members the last one found.
    static let wideReadGap: TimeInterval = 600

    public init() {}

    func attach(_ runtime: GatewayRuntime) {
        self.runtime = runtime
        gateway = Gateway(
            call: { [weak runtime] method, params, profile in
                guard let runtime else { throw HermesAPIError.transport("No gateway connected") }
                return try await runtime.rpc(method, params, owner: profile)
            },
            selectedProfile: { [weak runtime] in runtime?.selectedProfile },
            allowMove: { [weak runtime] id, bot, tap in
                guard let runtime else { throw BotChats.Refusal.unchecked }
                return try await runtime.botChats.allow(.move, id, bot: bot, tap: tap)
            })
    }

    public var open: [Project] { projects.filter { !$0.isArchived } }
    /// A project of `profile`'s (nil or "": the selected bot). Two bots can each have a project with the same id.
    public func project(id: String?, of profile: String? = nil) -> Project? {
        id.flatMap { id in scopes[bot(profile)]?.projects.first { $0.id == id } }
    }
    /// The project a chat of `profile` (nil or "": the selected bot) sits in, by that bot's grouping and no other's: bots
    /// can share a chat, and each files it for itself.
    public func project(forSession id: String, of profile: String?) -> Project? {
        project(id: projectID(forSession: id, of: profile), of: profile)
    }
    /// The projects a chat of `profile` (nil or "": the selected bot) can be filed under: its own bot's, never
    /// another's. Nil while that bot's projects aren't known, which is not the same as having none (#872).
    public func open(for profile: String?) -> [Project]? {
        scopes[bot(profile)]?.projects.filter { !$0.isArchived }
    }
    /// Whether the projects of `profile` (nil or "": the selected bot) are known. Until they are, a chat of its own isn't
    /// in no project: nobody can say.
    public func isRead(_ profile: String?) -> Bool { scopes[bot(profile)] != nil }

    /// `profile`'s open projects, asked for by name, for a new chat with a bot nobody has read: the other bots are read
    /// only while the chat list shows every bot. Only the list is asked for, as the grouping is the gateway's heavy call
    /// and a new chat sits in no project yet. The answer is the caller's and isn't kept as the bot's, which without
    /// its grouping would show its chats as being in no project. Nil when the gateway gave no answer (#887).
    public func askOpen(for profile: String) async -> [Project]? {
        guard available == true, let gateway,
              let r: ProjectsListResponse = try? await gateway.call("projects.list", [:], profile).decode() else { return nil }
        return r.projects.filter { !$0.isArchived }
    }
    /// The project id a chat of `profile` (nil or "": the selected bot) sits in.
    public func projectID(forSession id: String, of profile: String?) -> String? { scopes[bot(profile)]?.membership[id] }

    /// Re-reads the selected bot's projects, the active id, and the grouping, and returns once a read that began after
    /// this call has ended. One read per bot runs at a time, and requests that land during it collapse into one trailing
    /// read: collapsed, never dropped, because a request made during a read may know about events newer than the rows
    /// that read got. Another bot's read doesn't hold this one up. Silently unavailable when the gateway has no projects
    /// support.
    public func refresh() async { await refresh(reads(of: nil), named: false) }
    /// The same for one bot by name, whichever is selected (nil or "": the selected one).
    public func refresh(of profile: String?) async {
        guard let profile, !profile.isEmpty else { await refresh(); return }
        await refresh(reads(of: profile), named: true)
    }

    /// The same read, for whoever has nothing to wait for: the gateway's `projects.changed`, and the runtime as another
    /// bot is selected, which has more to ask the gateway after it.
    public func requestRefresh() { _ = askRefresh(reads(of: nil), named: false) }
    /// The same for one bot by name (nil or "": the selected one).
    public func requestRefresh(of profile: String?) {
        guard let profile, !profile.isEmpty else { requestRefresh(); return }
        _ = askRefresh(reads(of: profile), named: true)
    }

    /// The projects for one of the chat list's loads, a pull included: those of the `bots` it shows ("" for a gateway that
    /// names none). A list of one bot that isn't the selected one asks for that bot alone.
    ///
    /// For the selected bot it waits for the read it begins, which paces the loads. With one running already it asks for
    /// the next and goes on: the list's next load begins only when this one ends, and shouldn't be held up by a read
    /// somebody else began. The other bots can't be asked until it's known whether the gateway has projects, and the
    /// selected bot's read tells: until then it's asked too, and waited for.
    public func refreshForList(_ bots: [String]) async {
        let named = bots.filter { !$0.isEmpty }, others = named.contains { $0 != selectedBot }
        // Whose projects the list shows, the selected one's too, and before the first wait: another bot can be selected
        // during it, and the read under way still counts then (`isWanted`).
        if !Task.isCancelled { pendingOthers = named }
        if named.count != 1 || !others || available != true {
            if reads(of: nil).refreshing, !(others && available == nil) { requestRefresh() } else { await refresh() }
        }
        await refreshOthers(named)          // the selected one is passed over there
    }

    /// `named`: the caller asked for this bot whichever is selected.
    private func refresh(_ r: Reads, named: Bool) async {
        guard let target = askRefresh(r, named: named), r.refreshDone < target else { return }
        let id = r.nextRefreshWaiter
        r.nextRefreshWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || r.refreshDone >= target { c.resume() } else { r.refreshWaiters[id] = (target, c) }
            }
        } onCancel: {
            Task { @MainActor in r.refreshWaiters.removeValue(forKey: id)?.resume.resume() }
        }
    }

    /// Starts a read, or has one follow the running one, and returns the number of the read that answers (nil when none
    /// will: no gateway, or a bot that was let go). The reads run in the store's own task: a caller that goes away (a list
    /// load canceled) doesn't stop a read another caller waits for.
    private func askRefresh(_ r: Reads, named: Bool) -> Int? {
        guard gateway != nil, isKept(r) else { return nil }
        if r.refreshing {
            r.refreshQueued = true
            if named { r.refreshNamed = true }
            return r.refreshStarted + 1
        }
        r.refreshing = true
        r.refreshStarted += 1
        Task { await self.runRefreshLoop(r, named: named) }
        return r.refreshStarted
    }

    /// A trailing read that nobody named or waits for is let go once another bot is selected (`isWanted`): that one has its
    /// own, and this one is read again when it's next asked for. One that somebody waits for counts as named.
    private func runRefreshLoop(_ r: Reads, named: Bool) async {
        defer {
            r.refreshing = false
            // No read will answer them any more: the trailing one was let go, or the bot was.
            resumeRefreshWaiters(of: r, upTo: .max)
        }
        var named = named
        while true {
            await refreshOnce(r, named: named)
            r.refreshDone = r.refreshStarted
            resumeRefreshWaiters(of: r, upTo: r.refreshDone)
            guard r.refreshQueued else { return }
            // Whoever waits for it needs both halves, so it reads the grouping too, as one that's asked for by name.
            named = r.refreshNamed || !r.refreshWaiters.isEmpty
            r.refreshQueued = false
            r.refreshNamed = false
            guard named || isWanted(r), isKept(r) else { return }
            r.refreshStarted += 1
        }
    }

    private func resumeRefreshWaiters(of r: Reads, upTo n: Int) {
        for (id, w) in r.refreshWaiters where w.target <= n {
            r.refreshWaiters[id] = nil
            w.resume.resume()
        }
    }

    private func refreshOnce(_ r: Reads, named: Bool) async {
        guard let gateway else { return }
        let number = r.listTurn.begin()
        noteFailure(nil, of: r)
        do {
            // Asked for by name: the call can wait for the socket, and another bot can be selected meanwhile.
            let answer: ProjectsListResponse = try await gateway.call("projects.list", [:], r.profile).decode()
            // Let go meanwhile: nothing more is asked about it.
            guard isKept(r) else { return }
            noteAvailable(true)
            if r.listTurn.take(number) {
                r.list = (answer.projects, answer.activeId)
                // A bot read before shows it at once (a project renamed here); one that wasn't waits for its grouping.
                show(r)
            }
            // Another bot is selected by now, and nobody asked for this one by its name: the grouping is the gateway's
            // heavy call, and going through several bots made one for each.
            guard named || isWanted(r) else { return }
            await refreshTree(r)
        } catch let e as RPCError where e.code == -32601 {
            noteAvailable(false)
            forgetAll()
        } catch {
            noteFailure(error.localizedDescription, of: r)
        }
    }

    // MARK: One bot's grouping

    /// A load (`refreshTree`) this soon after a tree read began takes that read as its answer, running or finished,
    /// when no change was announced after it began and it didn't fail (`sharedTree`). The chat list's load asks after
    /// its `projects.list`, set off by the same `sessions.changed` that began the read: about 0.31 s after the read
    /// began on the mock gateway, past the 0.3 s join this replaces and after the read had finished, so each broadcast
    /// cost a second read at the floor. 1 s leaves room for a slower gateway's `projects.list` and is half of
    /// `treeFloor`.
    static let treeShare: TimeInterval = 1
    /// The least time between two tree reads of one bot that nobody needed at once. A tree read is the gateway's heavy
    /// call (it looks into each chat's folder), and `sessions.changed` comes in bursts while a reply streams.
    static let treeFloor: TimeInterval = 2

    /// Something changed on the gateway (its `sessions.changed` or `projects.changed`, the lists owed on the way back
    /// from away): asks for the selected bot's grouping again without waiting. A read this call begins answers it; one
    /// already begun, or a trailing one, leaves the last read not answering it, so loads don't share that read. The
    /// change doesn't say whose it is, so no other bot's last read is shared after it either.
    public func requestTree() {
        let r = reads(of: nil)
        let started = r.treeStarted
        if r.treeRunning, gateway != nil, available == true {
            // The read under way began before this change, so it never answers it: one trailing read does, after the
            // floor, however many changes come during the read.
            r.treeWanted = true
        } else {
            _ = treeTarget(of: r, fresh: false)
        }
        if r.treeStarted == started { r.treeAskedSinceStart = true }
        for other in reads.values where other !== r { other.treeAskedSinceStart = true }
    }

    /// Re-reads the selected bot's grouping for a load and returns once a read that answers this call has finished: the
    /// last read when it may be shared (`sharedTree`), else one that began just now, or else the next, after the floor.
    public func refreshTree() async { await refreshTree(reads(of: nil)) }

    private func refreshTree(_ r: Reads) async {
        await waitForTree(of: r, sharedTree(of: r) ?? treeTarget(of: r, fresh: false), fresh: false)
    }

    /// The bot's last read, running or finished, when a load may take it as its answer: it began under `treeShare` ago,
    /// no `requestTree` came after it began, and it didn't fail. Every change announced so far then has a read that began
    /// after it, so sharing drops none; a caller that knows of a change of its own asks with `requestTree` first.
    private func sharedTree(of r: Reads) -> Int? {
        guard gateway != nil, available == true, !r.treeAskedSinceStart, !r.treeReadFailed,
              now().timeIntervalSince(r.treeLastStart) < Self.treeShare else { return nil }
        return r.treeStarted
    }

    /// After a move: returns once a read that began after this call has finished, read at once, never shared and past
    /// the floor. A read already under way began before the move and may not show it.
    func refreshTreeFresh() async { await refreshTreeFresh(reads(of: nil)) }

    private func refreshTreeFresh(_ r: Reads) async { await waitForTree(of: r, treeTarget(of: r, fresh: true), fresh: true) }

    /// Registers a request, starting or scheduling a read as the rules say, and returns the number of the read that
    /// answers it (nil when none will: no gateway, or no projects on it).
    private func treeTarget(of r: Reads, fresh: Bool) -> Int? {
        guard gateway != nil, available == true else { return nil }
        let t = now()
        if r.treeRunning {
            r.treeWanted = true
            return r.treeStarted + 1
        }
        let wait = fresh ? 0 : Self.treeDelay(now: t, lastStart: r.treeLastStart, floor: Self.treeFloor)
        if wait > 0 {
            if r.treeTrailing == nil { scheduleTreeTrailing(of: r, after: wait) }
            return r.treeStarted + 1
        }
        r.treeTrailing?.cancel()
        r.treeTrailing = nil
        startTreeLoop(r)
        return r.treeStarted
    }

    /// How long a tree read asked for now waits for the floor: 0 runs it. Split out so it is testable without a clock.
    nonisolated static func treeDelay(now: Date, lastStart: Date, floor: TimeInterval) -> TimeInterval {
        max(0, floor - now.timeIntervalSince(lastStart))
    }

    private func beginTreeRead(_ r: Reads) {
        r.treeStarted += 1
        r.treeLastStart = now()
        r.treeWanted = false
        r.treeAskedSinceStart = false
        r.treeReadFailed = false
    }

    /// The reads run in the store's own task: a caller that goes away (a list load canceled) doesn't stop a read
    /// another caller waits for.
    private func startTreeLoop(_ r: Reads) {
        r.treeRunning = true
        beginTreeRead(r)
        Task { await self.runTreeLoop(r) }
    }

    private func runTreeLoop(_ r: Reads) async {
        defer {
            r.treeRunning = false
            // Unless a trailing read will answer them, nobody waits on: a read that failed, a store with no gateway.
            if r.treeTrailing == nil { resumeTreeWaiters(of: r, upTo: .max) }
        }
        while true {
            await readSharedTree(r)
            r.treeDone = r.treeStarted
            resumeTreeWaiters(of: r, upTo: r.treeDone)
            guard isKept(r) else { return }
            // A move during the read wants a read that began after it: at once.
            if r.treeWaiters.values.contains(where: { $0.fresh && $0.target > r.treeDone }) {
                beginTreeRead(r)
                continue
            }
            // Other requests during the read: one trailing read, after the floor.
            if r.treeWanted || !r.treeWaiters.isEmpty {
                let wait = Self.treeDelay(now: now(), lastStart: r.treeLastStart, floor: Self.treeFloor)
                r.treeWanted = false
                if wait <= 0 {
                    guard trailingTreeIsWanted(r) else { return }
                    beginTreeRead(r)
                    continue
                }
                scheduleTreeTrailing(of: r, after: wait)
            }
            return
        }
    }

    /// One trailing read when the floor allows. It holds the store until then (at most `treeFloor`), so the requests
    /// it answers are always answered.
    private func scheduleTreeTrailing(of r: Reads, after wait: TimeInterval) {
        r.treeTrailing?.cancel()
        r.treeTrailing = Task { [self] in
            try? await sleep(wait)
            guard !Task.isCancelled else { return }
            r.treeTrailing = nil
            if r.treeRunning { r.treeWanted = true } else if trailingTreeIsWanted(r) { startTreeLoop(r) }
        }
    }

    /// A trailing read nobody waits for is let go once another bot is selected: it was for the lists that show the
    /// selected bot, and that one has its own. The next load of this bot doesn't share the read before it, then.
    private func trailingTreeIsWanted(_ r: Reads) -> Bool {
        if isWanted(r) || !r.treeWaiters.isEmpty { return true }
        r.treeAskedSinceStart = true
        return false
    }

    private func waitForTree(of r: Reads, _ target: Int?, fresh: Bool) async {
        guard let target, r.treeDone < target else { return }
        let id = r.nextTreeWaiter
        r.nextTreeWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || r.treeDone >= target { c.resume() } else { r.treeWaiters[id] = (target, fresh, c) }
            }
        } onCancel: {
            Task { @MainActor in r.treeWaiters.removeValue(forKey: id)?.resume.resume() }
        }
    }

    private func resumeTreeWaiters(of r: Reads, upTo n: Int) {
        for (id, w) in r.treeWaiters where w.target <= n {
            r.treeWaiters[id] = nil
            w.resume.resume()
        }
    }

    private func readSharedTree(_ r: Reads) async {
        guard gateway != nil, available == true else { return }
        let number = r.treeTurn.begin()
        guard let m = try? await readTree(r, number) else {
            r.treeReadFailed = true
            // The grouping can't be had: a bot read for the first time shows its projects without it, as on a gateway that
            // has no grouping. Said here, where the read failed: whoever asked for it can be gone by now.
            if r.membership == nil, r.list != nil {
                r.membership = [:]
                show(r)
            }
            return
        }
        // A read begun before a move's rows were shown would put the moved chats back where they were.
        guard r.treeTurn.take(number) else { return }
        r.membership = m
        show(r)
    }

    // MARK: Projects the usual limit cuts

    /// What the last wide read of a bot found, for the projects the usual limit cut.
    private struct Wide { var at: Date; var members: [String: Set<String>] }

    private static func treeParams(limit: Int) -> [String: JSONValue] {
        ["preview_limit": .number(0), "session_limit": .number(Double(limit))]
    }

    /// One bot's grouping from `projects.tree` at the usual limit, asked for by the bot's name. A project the gateway cut
    /// (its `sessionCount` above the ids it sent) gets one wide read, at most once per `wideReadGap`. Between wide reads
    /// a cut project keeps the members the last one found, except a chat the usual read lists anywhere (that is the newer
    /// word) or one moved since (`refreshAfterMove` takes those out). `number`: the read's turn. One that no longer applies
    /// (a move came after it began, or a newer read ended) leaves the kept members as they are: they'd be from before it.
    /// Throws what the usual read ended with: only -32601 says that the gateway has no grouping.
    private func readTree(_ r: Reads, _ number: Int) async throws -> [String: String] {
        guard let gateway else { throw CancellationError() }
        let narrow: ProjectsTreeResponse = try await gateway.call("projects.tree", Self.treeParams(limit: Self.treeSessionLimit), r.profile).decode()
        var m = Self.membership(from: narrow)
        let cut = Self.cutProjects(narrow)
        guard !cut.isEmpty else {
            if r.treeTurn.applies(number) { r.wide = nil }
            return m
        }
        let t = now()
        if t.timeIntervalSince(r.wide?.at ?? .distantPast) >= Self.wideReadGap {
            let limit = min(cut.values.max() ?? Self.treeSessionLimit, Self.wideSessionLimit)
            if let full: ProjectsTreeResponse = try? await gateway.call("projects.tree", Self.treeParams(limit: limit), r.profile).decode() {
                var kept: [String: Set<String>] = [:]
                for node in full.projects where cut[node.id] != nil { kept[node.id] = Set(node.sessionIds ?? []) }
                if r.treeTurn.applies(number) { r.wide = Wide(at: t, members: kept) }
                return Self.membership(from: full)
            }
            // Failed: it counts as this window's try, so a struggling gateway isn't asked for its heaviest read on every
            // tree read; the members the last wide read found stay.
            if r.treeTurn.applies(number) { r.wide = Wide(at: t, members: r.wide?.members ?? [:]) }
        }
        if let w = r.wide {
            let listed = Self.listedIDs(narrow)
            for (pid, ids) in w.members where cut[pid] != nil {
                for id in ids where !listed.contains(id) && m[id] == nil { m[id] = pid }
            }
        }
        return m
    }

    private static func membership(from r: ProjectsTreeResponse) -> [String: String] {
        var m: [String: String] = [:]
        for node in r.projects where node.isNoProject != true && node.isAuto != true {
            for sid in node.sessionIds ?? [] { m[sid] = node.id }
        }
        return m
    }

    /// Projects whose chats the read cut: their count on the gateway, by id.
    static func cutProjects(_ r: ProjectsTreeResponse) -> [String: Int] {
        var cut: [String: Int] = [:]
        for node in r.projects where node.isNoProject != true && node.isAuto != true {
            if let count = node.sessionCount, count > (node.sessionIds?.count ?? 0) { cut[node.id] = count }
        }
        return cut
    }

    /// Every chat the read lists, in any node (Home and the auto groups too).
    private static func listedIDs(_ r: ProjectsTreeResponse) -> Set<String> {
        Set(r.projects.flatMap { $0.sessionIds ?? [] })
    }

    // MARK: Other bots

    /// How far apart two per-bot project fan-outs for the same bots run at least. Project grouping almost never
    /// changes between list reloads; the fan-out is a `projects.list` and a `projects.tree` per bot.
    static let othersMinimumGap: TimeInterval = 15
    @ObservationIgnored private var othersRefreshing = false
    @ObservationIgnored private var othersQueued = false
    /// The last fan-out's start, the bots it read and the bot selected then; and the one trailing read waiting for
    /// its window.
    @ObservationIgnored private var othersLastFire = Date.distantPast
    @ObservationIgnored private var othersLastSet: Set<String> = []
    @ObservationIgnored private var othersLastSelected: String?
    @ObservationIgnored private var othersTrailing: Task<Void, Never>?
    /// The most recent bot list asked for. The trailing read answers that one, not the burst that started the first
    /// read: the list view's bot set is the live one.
    @ObservationIgnored private var pendingOthers: [String] = []

    /// The projects and memberships of bots other than the selected one, for a list that
    /// shows every bot's chats. A bot that is no longer asked for keeps what was read of it (`keepOnly` lets it go).
    /// Single-flight with one trailing read like `refresh()`: the chat list asks for every bot
    /// on every reload, and without this a burst of triggers became a burst of two calls per bot.
    ///
    /// The fan-out also has its own window (`othersMinimumGap`) while it would read the same bots for the same
    /// selected bot: a chat's project rarely moves. Another set of bots, or another bot selected, reads at once.
    public func refreshOthers(_ profiles: [String]) async {
        // A load that was canceled already would read nobody, and use up the window for the next one.
        guard available != nil, !Task.isCancelled else { return }
        pendingOthers = profiles
        guard available == true, let gateway else { return }
        let selected = gateway.selectedProfile()
        let wanted = Set(profiles.filter { $0 != selected })
        let wait = Self.othersDelay(now: now(), lastFire: othersLastFire, gap: Self.othersMinimumGap,
                                    haveRows: wanted.contains { scopes[$0] != nil }, sameSet: wanted == othersLastSet,
                                    sameSelected: selected == othersLastSelected)
        if let wait {
            // Inside the window: one trailing read answers everything asked during it. Scheduled once, for the
            // remaining time, so a steady stream of requests cannot push it forever. It holds the store until then.
            if othersTrailing == nil {
                othersTrailing = Task { [self] in
                    try? await sleep(wait)
                    guard !Task.isCancelled else { return }
                    othersTrailing = nil
                    await refreshOthers(pendingOthers)
                }
            }
            return
        }
        othersTrailing?.cancel()
        othersTrailing = nil
        othersLastFire = now()
        othersLastSet = wanted
        othersLastSelected = selected
        await runOthers()
    }

    private func runOthers() async {
        if othersRefreshing { othersQueued = true; return }
        othersRefreshing = true
        await refreshOthersOnce()
        othersRefreshing = false
        // Asked for meanwhile, by somebody else: in the store's own task, as this caller can be gone by now (a list load
        // canceled), and its reads with it.
        if othersQueued {
            othersQueued = false
            Task { await self.runOthers() }
        }
    }

    /// When a per-bot fan-out asked for now may run: nil runs it; a number is the seconds to wait for the window's
    /// end. Nothing read yet, another set of bots, or another bot selected runs at once: an All-bots list must not
    /// wait fifteen seconds for a bot's grouping it never had. Split out so the window is testable without a clock.
    nonisolated static func othersDelay(now: Date, lastFire: Date, gap: TimeInterval, haveRows: Bool,
                                        sameSet: Bool = true, sameSelected: Bool = true) -> TimeInterval? {
        guard haveRows, sameSet, sameSelected else { return nil }
        let since = now.timeIntervalSince(lastFire)
        return since >= gap ? nil : gap - since
    }

    /// The gateway said that projects changed, not whose: the other bots the chat list asked for last are read again, within
    /// the same window. Nobody waits for it, and it runs in the store's own task.
    func requestOthersAgain() {
        guard pendingOthers.contains(where: { $0 != selectedBot }) else { return }
        Task { await self.refreshOthers(self.pendingOthers) }
    }

    /// Reads each wanted bot in turn. A load canceled partway stops asking, and a read of a bot that it cuts short changes
    /// nothing of what that bot shows.
    private func refreshOthersOnce() async {
        guard let gateway, available == true else { return }
        for p in pendingOthers {
            if Task.isCancelled { return }
            // Asked again before each: the gateway may have let the bot go since the first, and a bot selected since has
            // its own read.
            guard pendingOthers.contains(p), p != gateway.selectedProfile() else { continue }
            await readWhole(reads(of: p))
        }
    }

    /// One other bot's projects and grouping, read now, past the window: after a move of one of its chats.
    func refreshOneOther(_ profile: String) async { await readWhole(reads(of: profile)) }

    /// Both halves of one bot, which show together. On a gateway that says it has no grouping, a bot that has none yet shows its
    /// projects without it. Any other failure changes nothing: a bot nobody has read stays that way, or each of its chats would
    /// stand under no project, and a later load asks again.
    private func readWhole(_ r: Reads) async {
        guard let gateway else { return }
        let listNumber = r.listTurn.begin(), treeNumber = r.treeTurn.begin()
        guard let answer: ProjectsListResponse = try? await gateway.call("projects.list", [:], r.profile).decode(),
              isKept(r) else { return }
        let m: [String: String]?
        do {
            m = try await readTree(r, treeNumber)
        } catch let e as RPCError where e.code == RPCError.methodNotFound {
            m = nil
        } catch { return }
        guard isKept(r) else { return }
        // Each half only where no newer read of this bot already shows.
        if r.listTurn.take(listNumber) { r.list = (answer.projects, answer.activeId) }
        if let m {
            if r.treeTurn.take(treeNumber) { r.membership = m }
        } else if r.membership == nil {
            r.membership = [:]
        }
        show(r)
    }

    // MARK: Moving chats

    public enum MoveError: LocalizedError {
        case unsupported, noFolder(String), stillInProject(String, String), busy(String)
        /// It couldn't be checked whether one of several chats is a Bot Chat. `some`: others had gone by then.
        case unchecked(some: Bool)
        public var errorDescription: String? {
            switch self {
            case .unsupported: return "This gateway's Hermes cannot move a chat yet. Update Hermes on the gateway and try again."
            case .unchecked(let some): return "Vory couldn't check whether one of these is a Bot Chat, so \(some ? "not all of them were" : "they weren't") moved."
            case .busy(let title): return "\(title) is running. Move it when the reply ends."
            case .noFolder(let name): return "\(name) has no folder on the gateway to move the chat into."
            case .stillInProject(let folder, let name): return "The bot's own folder (\(folder)) is part of \(name), so there is nowhere outside a project to put the chat."
            }
        }
    }

    /// Files stored chats under `project`, or under none. On the gateway a chat is in a
    /// project because it works in that project's folder, so this moves the chat's working
    /// folder (`session.workspace.move`): to the project's primary folder, or to the bot's own
    /// default folder for "no project". A chat that is running follows at once, except on Hermes's session authority,
    /// which moves it by session.mutate and refuses a running one (`busy`, #666).
    /// `profile`: the bot the chats belong to, else the one that was picked at the tap. It's settled once, here: a move
    /// takes a call per chat, and another bot can be selected meanwhile. A Bot Chat stays where it is and the others go
    /// (#725); while that can't be checked for one of them, none does. Each is asked about once more right before it goes, and goes
    /// under the id it has then. Returns which moved, and which stayed, by the ids they were tapped under.
    @discardableResult
    public func move(_ sessionIDs: [String], to project: Project?, profile: String? = nil, tap: ChatTap? = nil) async throws -> (moved: [String], stayed: [String]) {
        guard let gateway else { throw HermesAPIError.transport("No gateway connected") }
        guard let allowMove = gateway.allowMove else { throw BotChats.Refusal.unchecked }
        let tap = tap ?? runtime?.chatTap() ?? ChatTap(epoch: 0, bot: gateway.selectedProfile(), sends: [:])
        let named = profile.flatMap { $0.isEmpty ? nil : $0 } ?? tap.bot
        // Without a name at the tap either it's the place without one, not the bot selected by now.
        let r = reads(named: named.map { bot($0) } ?? ""), owner = r.profile
        var going: [String] = [], stayed: [String] = []
        for id in sessionIDs {
            do { _ = try await allowMove(id, owner, tap); going.append(id) }
            catch BotChats.Refusal.botChat { stayed.append(id) }
        }
        guard !going.isEmpty else { return ([], stayed) }
        let folder: String
        if let project {
            guard let path = project.startPath, !path.isEmpty else { throw MoveError.noFolder(project.name) }
            folder = path
        } else {
            let answer = try await gateway.call("config.get", ["key": "project"], owner)
            guard let cwd = answer["cwd"]?.stringValue, !cwd.isEmpty else { throw MoveError.noFolder("The bot") }
            folder = cwd
        }
        // The chats that went, as they were tapped, and the ids they went under.
        var moved: [String] = [], sent: [String] = []
        for tapped in going {
            var title: String?, authority = false
            do {
                // Asked again right before it's sent: the folder's answer and the other chats' moves took their time, and a chat
                // can have become the Bot Chat since, or got another id.
                let id = try await allowMove(tapped, owner, tap)
                // Which way it goes, too: the connection can be a new one by now.
                authority = runtime?.sessionAuthority == true
                // An open chat of it, and of its bot: its revision and execution, and its title.
                let open = runtime?.chatForStored(id, of: owner)
                title = open?.title
                if authority {
                    // Fenced by the chat's revision and execution: an open chat's, else 0 and the refusal's (#666). It's sent
                    // again after such a refusal, so it's asked about again too.
                    _ = try await SessionMutation.send(
                        call: { method, params in try await gateway.call(method, params, owner) },
                        sessionID: id, operation: "workspace", payload: ["cwd": .string(folder)],
                        revision: open?.revision, generation: open?.executionGeneration, needsGeneration: true,
                        beforeRetry: {
                            guard try await allowMove(tapped, owner, tap) == id else { throw BotChats.Refusal.unchecked }
                            // On a new connection without the authority this call isn't known, though the gateway can move a chat.
                            guard self.runtime?.sessionAuthority == true else { throw BotChats.Refusal.unchecked }
                        })
                } else {
                    _ = try await gateway.call("session.workspace.move", ["session_key": .string(id), "cwd": .string(folder)], owner)
                }
                moved.append(tapped)
                sent.append(id)
                // Shown at once; the fresh read below is the truth.
                noteMoved([id, tapped], to: project?.id, r)
            } catch BotChats.Refusal.botChat {
                stayed.append(tapped)
            } catch let e as RPCError where e.code == RPCError.methodNotFound {
                canMove = false
                // Those that went before it are read again, as below.
                if !moved.isEmpty { await refreshAfterMove(sent, tapped: moved, to: project?.id, r) }
                throw MoveError.unsupported
            } catch {
                // Some went and one did not: the list still has to show the ones that did.
                if !moved.isEmpty { await refreshAfterMove(sent, tapped: moved, to: project?.id, r) }
                if error is BotChats.Refusal, !moved.isEmpty { throw MoveError.unchecked(some: true) }
                if authority, (error as? RPCError)?.message == "session_busy" { throw MoveError.busy(title ?? "This chat") }
                throw error
            }
        }
        guard !moved.isEmpty else { return ([], stayed) }
        await refreshAfterMove(sent, tapped: moved, to: project?.id, r)
        // Asked of the place the move began with: without a name, a lookup would go to the bot selected by now.
        if project == nil, let id = sent.first, let place = scopes[r.bot], let pid = place.membership[id],
           let still = place.projects.first(where: { $0.id == pid }) { throw MoveError.stillInProject(folder, still.name) }
        return (moved, stayed)
    }

    func noteMoved(_ ids: [String], to projectID: String?, profile: String?) { noteMoved(ids, to: projectID, reads(of: profile)) }

    /// A move's rows, shown at once before the gateway's word. No read begun before now may write over them; the move's
    /// own fresh read, begun after, is the truth. A bot whose projects haven't been read has no rows to show the move in:
    /// made here for it, they said that it has no projects (#872).
    private func noteMoved(_ ids: [String], to projectID: String?, _ r: Reads) {
        for id in ids { r.membership?[id] = projectID }
        r.treeTurn.closeEarlier()
        show(r)
    }

    func refreshAfterMove(_ ids: [String], to projectID: String?, profile: String?) async {
        await refreshAfterMove(ids, to: projectID, reads(of: profile))
    }

    /// After a move: the kept wide members follow the moved chats (never bringing one back where it was), then the
    /// chats' bot is read afresh, past every window, and this returns once that read has finished.
    private func refreshAfterMove(_ ids: [String], tapped: [String] = [], to projectID: String?, _ r: Reads) async {
        guard gateway != nil else { return }
        if var w = r.wide {
            for pid in Array(w.members.keys) { w.members[pid]?.subtract(ids + tapped) }
            if let projectID, w.members[projectID] != nil { w.members[projectID]?.formUnion(ids) }
            r.wide = w
        }
        if isSelected(r) { await refreshTreeFresh(r) } else { await readWhole(r) }
    }

    // MARK: Changing projects

    // `profile`: the bot whose projects they are (nil: the one selected as the change is made).

    @discardableResult
    public func create(name: String, folder: String, makeActive: Bool = false, profile: String? = nil) async throws -> Project {
        let answer = try await change("projects.create", ["name": .string(name), "folders": .array([.string(folder)]), "use": .bool(makeActive)], profile)
        guard let p = answer["project"] else { throw HermesAPIError.decoding("projects.create returned no project") }
        return try p.decode(Project.self)
    }
    public func rename(_ p: Project, to name: String, profile: String? = nil) async throws {
        try await change("projects.update", ["id": .string(p.id), "name": .string(name)], profile)
    }
    public func archive(_ p: Project, restore: Bool = false, profile: String? = nil) async throws {
        try await change("projects.archive", ["id": .string(p.id), "restore": .bool(restore)], profile)
    }
    public func delete(_ p: Project, profile: String? = nil) async throws {
        try await change("projects.delete", ["id": .string(p.id)], profile)
    }
    public func setActive(_ p: Project?, profile: String? = nil) async throws {
        try await change("projects.set_active", ["id": p.map { .string($0.id) } ?? .null], profile)
    }

    /// Sends a change for one bot and reads that bot again, whichever is selected by then. Returns once that read ended.
    @discardableResult
    private func change(_ method: String, _ params: [String: JSONValue], _ profile: String?) async throws -> JSONValue {
        guard let gateway else { throw HermesAPIError.transport("No gateway connected") }
        let r = reads(of: profile)
        let answer = try await gateway.call(method, params, r.profile)
        // The last grouping is from before it, however short a while ago.
        r.treeAskedSinceStart = true
        await refresh(r, named: true)
        return answer
    }
}
