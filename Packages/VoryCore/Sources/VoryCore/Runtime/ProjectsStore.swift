import Foundation

/// The gateway's projects for the selected bot, and which stored chat sits in which project.
/// Nothing is known until `refresh()` ran: `available` is nil, then false on a gateway whose
/// Hermes has no projects methods (JSON-RPC -32601, the only way to tell), true otherwise.
@MainActor
@Observable
public final class ProjectsStore {
    public private(set) var available: Bool?
    public private(set) var projects: [Project] = []
    /// The bot `projects` was read for ("" when none was selected); nil until a read has answered. Another bot can be
    /// selected before its own read answers, and `projects` isn't that bot's until then (#872).
    private var projectsBot: String?
    public private(set) var activeID: String?
    /// Stored session id → project id, from `projects.tree`. Sessions in the gateway's auto
    /// groups (a git root nobody made a project of) and in its Home bucket are absent.
    public private(set) var membership: [String: String] = [:]
    public private(set) var lastError: String?
    /// Projects are kept per bot on the gateway. With every bot's chats in one list, the
    /// other bots' projects and memberships are held here, by profile name.
    public struct Scope: Sendable {
        public var projects: [Project] = []
        public var membership: [String: String] = [:]
        public init(projects: [Project] = [], membership: [String: String] = [:]) {
            self.projects = projects
            self.membership = membership
        }
    }
    public private(set) var others: [String: Scope] = [:]
    /// False once the gateway answered that it cannot re-home a chat (an older Hermes).
    public private(set) var canMove = true

    /// The store's way to the gateway: `attach(_:)` sets it from the runtime, and the tests give it a fake.
    struct Gateway: Sendable {
        var call: @MainActor @Sendable (_ method: String, _ params: [String: JSONValue], _ profile: String?) async throws -> JSONValue
        var selectedProfile: @MainActor @Sendable () -> String?
    }
    @ObservationIgnored var gateway: Gateway?
    /// The windows' clock and wait. The tests drive both.
    @ObservationIgnored var now: @MainActor @Sendable () -> Date = { Date() }
    @ObservationIgnored var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// For moving chats, which needs the session authority and the open chats.
    @ObservationIgnored private weak var runtime: GatewayRuntime?

    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshQueued = false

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
                return try await runtime.rpc(method, params, profile: profile)
            },
            selectedProfile: { [weak runtime] in runtime?.selectedProfile })
    }

    public var open: [Project] { projects.filter { !$0.isArchived } }
    public func project(id: String?) -> Project? { id.flatMap { id in projects.first { $0.id == id } } }
    public func project(forSession id: String) -> Project? {
        if let p = project(id: membership[id]) { return p }
        for scope in others.values {
            if let pid = scope.membership[id], let p = scope.projects.first(where: { $0.id == pid }) { return p }
        }
        return nil
    }
    /// The projects a chat of `profile` (nil or "": the selected bot) can be filed under: its own bot's, never
    /// another's. Nil while that bot's projects aren't known, which is not the same as having none (#872).
    public func open(for profile: String?) -> [Project]? {
        var bot = profile ?? ""
        if bot.isEmpty { bot = gateway?.selectedProfile() ?? "" }
        if bot == projectsBot { return open }
        return others[bot]?.projects.filter { !$0.isArchived }
    }

    /// `profile`'s open projects, asked for by name, for a new chat with a bot nobody has read: the other bots are read
    /// only while the chat list shows every bot. Only the list is asked for, as the grouping is the gateway's heavy call
    /// and a new chat sits in no project yet. The answer is the caller's and isn't kept in `others`, where a bot without
    /// its grouping would show its chats as being in no project. Nil when the gateway gave no answer (#887).
    public func askOpen(for profile: String) async -> [Project]? {
        guard available == true, let gateway,
              let r: ProjectsListResponse = try? await gateway.call("projects.list", [:], profile).decode() else { return nil }
        return r.projects.filter { !$0.isArchived }
    }
    /// The project id a chat sits in, whichever bot it belongs to.
    public func projectID(forSession id: String) -> String? {
        if let pid = membership[id] { return pid }
        for scope in others.values { if let pid = scope.membership[id] { return pid } }
        return nil
    }

    /// Re-reads projects, the active id, and the grouping. The sidebar calls this on every
    /// `projects.changed`, and the chat list on each of its loads. One read runs at a time, and
    /// requests that land during it collapse into one trailing read: collapsed, never dropped,
    /// because a request made during a read may know about events newer than the rows that read got.
    /// Silently unavailable when the gateway has no projects support.
    public func refresh() async {
        guard gateway != nil else { return }
        if refreshing { refreshQueued = true; return }
        refreshing = true
        defer { refreshing = false }
        await refreshOnce()
        while refreshQueued {
            refreshQueued = false
            await refreshOnce()
        }
    }

    private func refreshOnce() async {
        guard let gateway else { return }
        // Asked for by name: the call can wait for the socket, and another bot can be selected meanwhile.
        let asked = gateway.selectedProfile()
        do {
            let r: ProjectsListResponse = try await gateway.call("projects.list", [:], asked).decode()
            projects = r.projects
            projectsBot = asked ?? ""
            activeID = r.activeId
            available = true
            lastError = nil
            await refreshTree()
        } catch let e as RPCError where e.code == -32601 {
            available = false; projects = []; projectsBot = nil; membership = [:]; activeID = nil; others = [:]
        } catch {
            // A load that was canceled (the list gone, or a newer one) failed nothing.
            if !Task.isCancelled { lastError = error.localizedDescription }
        }
    }

    // MARK: The selected bot's grouping

    /// A load (`refreshTree`) this soon after a tree read began takes that read as its answer, running or finished,
    /// when no change was announced after it began and it didn't fail (`sharedTree`). The chat list's load asks after
    /// its `projects.list`, set off by the same `sessions.changed` that began the read: about 0.31 s after the read
    /// began on the mock gateway, past the 0.3 s join this replaces and after the read had finished, so each broadcast
    /// cost a second read at the floor. 1 s leaves room for a slower gateway's `projects.list` and is half of
    /// `treeFloor`.
    static let treeShare: TimeInterval = 1
    /// The least time between two tree reads that nobody needed at once. A tree read is the gateway's heavy call
    /// (it looks into each chat's folder), and `sessions.changed` comes in bursts while a reply streams.
    static let treeFloor: TimeInterval = 2

    @ObservationIgnored private var treeRunning = false
    /// A request came after the running read began and that read doesn't answer it: one trailing read does.
    @ObservationIgnored private var treeWanted = false
    /// A `requestTree` came after the last read began, so that read doesn't answer it: loads don't share the last read
    /// until one begins after it.
    @ObservationIgnored private var treeAskedSinceStart = false
    /// The last read failed: loads don't share it, so the next one asks again, after the floor.
    @ObservationIgnored private var treeReadFailed = false
    @ObservationIgnored private var treeLastStart = Date.distantPast
    /// Reads begun and finished, by number. A request waits for the read numbered to answer it.
    @ObservationIgnored private var treeStarted = 0
    @ObservationIgnored private var treeDone = 0
    @ObservationIgnored private var treeTrailing: Task<Void, Never>?
    @ObservationIgnored private var treeWaiters: [Int: (target: Int, fresh: Bool, resume: CheckedContinuation<Void, Never>)] = [:]
    @ObservationIgnored private var nextTreeWaiter = 0
    /// Reads numbered this or lower began before a move's rows were shown, and don't apply (`noteMoved`).
    @ObservationIgnored private var treeApplyAfter = 0

    /// Something changed on the gateway (its `sessions.changed` or `projects.changed`, the lists owed on the way back
    /// from away): asks for the grouping again without waiting. A read this call begins answers it; one already
    /// begun, or a trailing one, leaves the last read not answering it, so loads don't share that read.
    public func requestTree() {
        let started = treeStarted
        if treeRunning, gateway != nil, available == true {
            // The read under way began before this change, so it never answers it: one trailing read does, after the
            // floor, however many changes come during the read.
            treeWanted = true
        } else {
            _ = treeTarget(fresh: false)
        }
        if treeStarted == started { treeAskedSinceStart = true }
    }

    /// Re-reads the grouping for a load and returns once a read that answers this call has finished: the last read
    /// when it may be shared (`sharedTree`), else one that began just now, or else the next, after the floor.
    public func refreshTree() async { await waitForTree(sharedTree() ?? treeTarget(fresh: false), fresh: false) }

    /// The last read, running or finished, when a load may take it as its answer: it began under `treeShare` ago, no
    /// `requestTree` came after it began, and it didn't fail. Every change announced so far then has a read that began
    /// after it, so sharing drops none; a caller that knows of a change of its own asks with `requestTree` first.
    private func sharedTree() -> Int? {
        guard gateway != nil, available == true, !treeAskedSinceStart, !treeReadFailed,
              now().timeIntervalSince(treeLastStart) < Self.treeShare else { return nil }
        return treeStarted
    }

    /// After a move: returns once a read that began after this call has finished, read at once, never shared and past
    /// the floor. A read already under way began before the move and may not show it.
    func refreshTreeFresh() async { await waitForTree(treeTarget(fresh: true), fresh: true) }

    /// Registers a request, starting or scheduling a read as the rules say, and returns the number of the read that
    /// answers it (nil when none will: no gateway, or no projects on it).
    private func treeTarget(fresh: Bool) -> Int? {
        guard gateway != nil, available == true else { return nil }
        let t = now()
        if treeRunning {
            treeWanted = true
            return treeStarted + 1
        }
        let wait = fresh ? 0 : Self.treeDelay(now: t, lastStart: treeLastStart, floor: Self.treeFloor)
        if wait > 0 {
            if treeTrailing == nil { scheduleTreeTrailing(after: wait) }
            return treeStarted + 1
        }
        treeTrailing?.cancel()
        treeTrailing = nil
        startTreeLoop()
        return treeStarted
    }

    /// How long a tree read asked for now waits for the floor: 0 runs it. Split out so it is testable without a clock.
    nonisolated static func treeDelay(now: Date, lastStart: Date, floor: TimeInterval) -> TimeInterval {
        max(0, floor - now.timeIntervalSince(lastStart))
    }

    private func beginTreeRead() {
        treeStarted += 1
        treeLastStart = now()
        treeWanted = false
        treeAskedSinceStart = false
        treeReadFailed = false
    }

    /// The reads run in the store's own task: a caller that goes away (a list load canceled) doesn't stop a read
    /// another caller waits for.
    private func startTreeLoop() {
        treeRunning = true
        beginTreeRead()
        Task { await self.runTreeLoop() }
    }

    private func runTreeLoop() async {
        defer {
            treeRunning = false
            // Unless a trailing read will answer them, nobody waits on: a read that failed, a store with no gateway.
            if treeTrailing == nil { resumeTreeWaiters(upTo: .max) }
        }
        while true {
            await readOwnTree()
            treeDone = treeStarted
            resumeTreeWaiters(upTo: treeDone)
            // A move during the read wants a read that began after it: at once.
            if treeWaiters.values.contains(where: { $0.fresh && $0.target > treeDone }) {
                beginTreeRead()
                continue
            }
            // Other requests during the read: one trailing read, after the floor.
            if treeWanted || treeWaiters.values.contains(where: { $0.target > treeDone }) {
                let wait = Self.treeDelay(now: now(), lastStart: treeLastStart, floor: Self.treeFloor)
                if wait <= 0 {
                    beginTreeRead()
                    continue
                }
                treeWanted = false
                scheduleTreeTrailing(after: wait)
            }
            return
        }
    }

    /// One trailing read when the floor allows. It holds the store until then (at most `treeFloor`), so the requests
    /// it answers are always answered.
    private func scheduleTreeTrailing(after wait: TimeInterval) {
        treeTrailing?.cancel()
        treeTrailing = Task { [self] in
            try? await sleep(wait)
            guard !Task.isCancelled else { return }
            treeTrailing = nil
            if treeRunning { treeWanted = true } else { startTreeLoop() }
        }
    }

    private func waitForTree(_ target: Int?, fresh: Bool) async {
        guard let target, treeDone < target else { return }
        let id = nextTreeWaiter
        nextTreeWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || treeDone >= target { c.resume() } else { treeWaiters[id] = (target, fresh, c) }
            }
        } onCancel: {
            Task { @MainActor in self.resumeTreeWaiter(id) }
        }
    }

    private func resumeTreeWaiter(_ id: Int) {
        treeWaiters.removeValue(forKey: id)?.resume.resume()
    }

    private func resumeTreeWaiters(upTo n: Int) {
        for (id, w) in treeWaiters where w.target <= n {
            treeWaiters[id] = nil
            w.resume.resume()
        }
    }

    private func readOwnTree() async {
        let number = treeStarted
        guard let gateway, available == true else { return }
        guard let m = await readTree(profile: nil, key: gateway.selectedProfile() ?? "") else {
            treeReadFailed = true
            return
        }
        // A read begun before a move's rows were shown would put the moved chats back where they were.
        guard number > treeApplyAfter else { return }
        membership = m
    }

    // MARK: Projects the usual limit cuts

    /// What the last wide read of a bot found, for the projects the usual limit cut.
    private struct Wide { var at: Date; var members: [String: Set<String>] }
    @ObservationIgnored private var wide: [String: Wide] = [:]

    private static func treeParams(limit: Int) -> [String: JSONValue] {
        ["preview_limit": .number(0), "session_limit": .number(Double(limit))]
    }

    /// One bot's grouping from `projects.tree` at the usual limit (`profile` nil: the selected bot; `key`, the bot's
    /// name for the wide reads it keeps). A project the gateway cut (its `sessionCount` above the ids it sent) gets
    /// one wide read, at most once per `wideReadGap`. Between wide reads a cut project keeps the members the last
    /// one found, except a chat the usual read lists anywhere (that is the newer word) or one moved since
    /// (`refreshAfterMove` takes those out).
    private func readTree(profile: String?, key: String) async -> [String: String]? {
        guard let gateway,
              let narrow: ProjectsTreeResponse = try? await gateway.call("projects.tree", Self.treeParams(limit: Self.treeSessionLimit), profile).decode()
        else { return nil }
        var m = Self.membership(from: narrow)
        let cut = Self.cutProjects(narrow)
        guard !cut.isEmpty else {
            wide[key] = nil
            return m
        }
        let t = now()
        if t.timeIntervalSince(wide[key]?.at ?? .distantPast) >= Self.wideReadGap {
            let limit = min(cut.values.max() ?? Self.treeSessionLimit, Self.wideSessionLimit)
            if let full: ProjectsTreeResponse = try? await gateway.call("projects.tree", Self.treeParams(limit: limit), profile).decode() {
                var kept: [String: Set<String>] = [:]
                for node in full.projects where cut[node.id] != nil { kept[node.id] = Set(node.sessionIds ?? []) }
                wide[key] = Wide(at: t, members: kept)
                return Self.membership(from: full)
            }
            // Failed: it counts as this window's try, so a struggling gateway isn't asked for its heaviest read on every
            // tree read; the members the last wide read found stay.
            wide[key] = Wide(at: t, members: wide[key]?.members ?? [:])
        }
        if let w = wide[key] {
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
    /// Each bot's reads are numbered as they begin, and a bot keeps the number of the read it shows: an older read
    /// that finishes later (a fan-out begun before a move) never replaces a newer one.
    @ObservationIgnored private var othersReadCount = 0
    @ObservationIgnored private var othersShown: [String: Int] = [:]

    /// The projects and memberships of bots other than the selected one, for a list that
    /// shows every bot's chats. Bots that are no longer asked for are dropped at once.
    /// Single-flight with one trailing read like `refresh()`: the chat list asks for every bot
    /// on every reload, and without this a burst of triggers became a burst of two calls per bot.
    ///
    /// The fan-out also has its own window (`othersMinimumGap`) while it would read the same bots for the same
    /// selected bot: a chat's project rarely moves. Another set of bots, or another bot selected, reads at once.
    public func refreshOthers(_ profiles: [String]) async {
        guard available != nil else { return }
        pendingOthers = profiles
        guard available == true, let gateway else { others = [:]; return }
        let selected = gateway.selectedProfile()
        let wanted = Set(profiles.filter { $0 != selected })
        for p in Array(others.keys) where !wanted.contains(p) {
            others[p] = nil
            othersShown[p] = nil
        }
        let wait = Self.othersDelay(now: now(), lastFire: othersLastFire, gap: Self.othersMinimumGap,
                                    haveRows: !others.isEmpty, sameSet: wanted == othersLastSet,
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
        if othersRefreshing { othersQueued = true; return }
        othersRefreshing = true
        defer { othersRefreshing = false }
        await refreshOthersOnce()
        while othersQueued {
            othersQueued = false
            await refreshOthersOnce()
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

    /// Reads each wanted bot in turn. A load canceled partway stops asking; what a bot shows changes only from a
    /// read of that bot that finished whole.
    private func refreshOthersOnce() async {
        guard let gateway, available == true else {
            if available == false { others = [:] }
            return
        }
        let selected = gateway.selectedProfile()
        for p in pendingOthers where p != selected {
            if Task.isCancelled { return }
            await readOther(p)
        }
    }

    /// One other bot's projects and grouping, read now, past the window: after a move of one of its chats.
    func refreshOneOther(_ profile: String) async { await readOther(profile) }

    private func readOther(_ p: String) async {
        guard let gateway else { return }
        othersReadCount += 1
        let number = othersReadCount
        guard let list: ProjectsListResponse = try? await gateway.call("projects.list", [:], p).decode() else { return }
        var scope = Scope(projects: list.projects)
        guard let m = await readTree(profile: p, key: p) else { return }
        scope.membership = m
        // A newer read of this bot already shows; or the bot is no longer asked for.
        guard number > (othersShown[p] ?? 0), pendingOthers.contains(p) || others[p] != nil else { return }
        others[p] = scope
        othersShown[p] = number
    }

    // MARK: Moving chats

    public enum MoveError: LocalizedError {
        case unsupported, noFolder(String), stillInProject(String, String), busy(String)
        public var errorDescription: String? {
            switch self {
            case .unsupported: return "This gateway's Hermes cannot move a chat yet. Update Hermes on the gateway and try again."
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
    /// `profile`: the bot the chats belong to, else the one that was picked at the tap. A Bot Chat stays where it is and the
    /// others go (#725); while that can't be checked, none does. Returns which moved, and which stayed.
    @discardableResult
    public func move(_ sessionIDs: [String], to project: Project?, profile: String? = nil, tap: ChatTap? = nil) async throws -> (moved: [String], stayed: [String]) {
        let runtime = try rt()
        let tap = tap ?? runtime.chatTap()
        let bot = profile ?? tap.bot
        var going: [String] = [], stayed: [String] = []
        for id in sessionIDs {
            do { try await runtime.botChats.allow(.move, id, bot: bot, tap: tap); going.append(id) }
            catch BotChats.Refusal.botChat { stayed.append(id) }
        }
        guard !going.isEmpty else { return ([], stayed) }
        let folder: String
        if let project {
            guard let path = project.startPath, !path.isEmpty else { throw MoveError.noFolder(project.name) }
            folder = path
        } else {
            let r = try await runtime.rpc("config.get", ["key": "project"], owner: bot)
            guard let cwd = r["cwd"]?.stringValue, !cwd.isEmpty else { throw MoveError.noFolder("The bot") }
            folder = cwd
        }
        var moved: [String] = []
        for id in going {
            do {
                if runtime.sessionAuthority {
                    // Fenced by the chat's revision and execution: an open chat's, else 0 and the refusal's (#666).
                    let open = runtime.registry.all.first { $0.storedID == id }
                    _ = try await SessionMutation.send(
                        call: { method, params in try await runtime.rpc(method, params, owner: bot) },
                        sessionID: id, operation: "workspace", payload: ["cwd": .string(folder)],
                        revision: open?.revision, generation: open?.executionGeneration, needsGeneration: true)
                } else {
                    _ = try await runtime.rpc("session.workspace.move", ["session_key": .string(id), "cwd": .string(folder)], owner: bot)
                }
            } catch let e as RPCError where e.code == RPCError.methodNotFound {
                canMove = false
                throw MoveError.unsupported
            } catch let e as RPCError where runtime.sessionAuthority && e.message == "session_busy" {
                if !moved.isEmpty { await refreshAfterMove(moved, to: project?.id, profile: bot) }
                throw MoveError.busy(runtime.registry.all.first { $0.storedID == id }?.title ?? "This chat")
            } catch {
                // Some went and one did not: the list still has to show the ones that did.
                if !moved.isEmpty { await refreshAfterMove(moved, to: project?.id, profile: bot) }
                throw error
            }
            moved.append(id)
            // Shown at once; the fresh read below is the truth.
            noteMoved([id], to: project?.id, profile: bot == nil || bot == runtime.selectedProfile ? nil : bot)
        }
        await refreshAfterMove(moved, to: project?.id, profile: bot)
        if project == nil, let id = going.first, let still = self.project(forSession: id) { throw MoveError.stillInProject(folder, still.name) }
        return (moved, stayed)
    }

    /// A move's rows, shown at once before the gateway's word (`profile` nil: the selected bot's). No read begun before
    /// now may write over them; the move's own fresh read, begun after, is the truth. A bot whose projects haven't been read
    /// has no rows to show the move in: made here for it, they said that it has no projects (#872).
    func noteMoved(_ ids: [String], to projectID: String?, profile: String?) {
        if let profile {
            for id in ids { others[profile]?.membership[id] = projectID }
            othersShown[profile] = othersReadCount
        } else {
            for id in ids { membership[id] = projectID }
            treeApplyAfter = treeStarted
        }
    }

    /// After a move: the kept wide members follow the moved chats (never bringing one back where it was), then the
    /// chats' bot is read afresh, past every window, and this returns once that read has finished.
    func refreshAfterMove(_ ids: [String], to projectID: String?, profile: String?) async {
        guard let gateway else { return }
        let own = profile == nil || profile == gateway.selectedProfile()
        let key = own ? (gateway.selectedProfile() ?? "") : (profile ?? "")
        if var w = wide[key] {
            for pid in Array(w.members.keys) { w.members[pid]?.subtract(ids) }
            if let projectID, w.members[projectID] != nil { w.members[projectID]?.formUnion(ids) }
            wide[key] = w
        }
        if own { await refreshTreeFresh() } else if let profile { await refreshOneOther(profile) }
    }

    private func rt() throws -> GatewayRuntime {
        guard let runtime else { throw HermesAPIError.transport("No gateway connected") }
        return runtime
    }

    @discardableResult
    public func create(name: String, folder: String, makeActive: Bool = false) async throws -> Project {
        let r = try await rt().rpc("projects.create", ["name": .string(name), "folders": .array([.string(folder)]), "use": .bool(makeActive)])
        await refresh()
        guard let p = r["project"] else { throw HermesAPIError.decoding("projects.create returned no project") }
        return try p.decode(Project.self)
    }
    public func rename(_ p: Project, to name: String) async throws {
        _ = try await rt().rpc("projects.update", ["id": .string(p.id), "name": .string(name)]); await refresh()
    }
    public func archive(_ p: Project, restore: Bool = false) async throws {
        _ = try await rt().rpc("projects.archive", ["id": .string(p.id), "restore": .bool(restore)]); await refresh()
    }
    public func delete(_ p: Project) async throws {
        _ = try await rt().rpc("projects.delete", ["id": .string(p.id)]); await refresh()
    }
    public func setActive(_ p: Project?) async throws {
        _ = try await rt().rpc("projects.set_active", ["id": p.map { .string($0.id) } ?? .null]); await refresh()
    }
}
