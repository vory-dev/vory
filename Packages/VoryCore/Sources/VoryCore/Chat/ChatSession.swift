import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

public struct QueuedMessage: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var text: String
    /// Set when the message was spoken (hands-free): it goes out with the voice params.
    public var voice: VoiceTurn? = nil
    /// What its row says under the words: a Steer on it that the running reply didn't take (`steerRefusedNote`). Gone
    /// once it's steered, sent or edited, and once no reply runs (#811).
    public var note: String? = nil
    /// The staged files that go with it, by id (#981). They are out of the reply bar while it waits.
    public internal(set) var files: Set<String> = []
    /// Sent in a chat the gateway had let go, and here only until the chat is attached again (#988): it goes as a new message
    /// does. Over once a reply runs; from then on it waits like any other.
    var held = false
    /// The gateway's own waiting message, as a snapshot lists it, not one written here (#993).
    var fromGateway = false
    /// The person's last message in the thread as this row was put in; nil when there was none. With its words, as a thread
    /// that was shortened since can have another message under the same id.
    struct LastSaid: Hashable, Sendable { var id: String, words: String }
    var gatewaysAfter: LastSaid?

    public init(text: String, voice: VoiceTurn? = nil) {
        self.text = text
        self.voice = voice
    }
}

/// What a spoken turn carries beyond its words (tui_gateway/methods_prompt.py, prompt.submit):
/// `surface: "voice-live"` has the gateway prepend its spoken-conversation note to the MODEL
/// INPUT only (a transcript in, short plain sentences out; the stored user row stays the words
/// said), `voice_context` the recent spoken exchange so "yes" and "Thursday, not Friday" make
/// sense, `interrupted` that the bot's last reply was cut off by the person.
public struct VoiceTurn: Hashable, Sendable {
    public static let surface = "voice-live"
    /// The gateway keeps at most this much of the context.
    public static let contextLimit = 6000
    public var context: String
    public var interrupted: Bool

    public init(context: String = "", interrupted: Bool = false) {
        self.context = context
        self.interrupted = interrupted
    }

    func apply(to params: inout [String: JSONValue]) {
        params["surface"] = .string(Self.surface)
        if !context.isEmpty { params["voice_context"] = .string(String(context.suffix(Self.contextLimit))) }
        if interrupted { params["interrupted"] = true }
    }
}

/// A gateway → client question waiting for the user (approval, clarify, sudo, secret, vault.*).
public struct PendingCard: Identifiable, Hashable, Sendable {
    public var id: String
    public var method: String
    public var params: JSONValue
    /// True when the card came from `pending_approval` and must be answered with `approval.respond`.
    public var viaApprovalRPC = false
    /// A prompt of Hermes's session authority (an `approval.request` or `clarify.request` event, or a snapshot's
    /// `prompts`): its id and the turn's execution it belongs to, both of which its answer names (#665).
    public var promptID: String?
    public var generation: Int?
    public var viaPrompt: Bool { promptID != nil }

    public init(id: String, method: String, params: JSONValue, viaApprovalRPC: Bool = false) {
        self.id = id; self.method = method; self.params = params; self.viaApprovalRPC = viaApprovalRPC
    }
    public var approval: ApprovalRequest? { method == "approval" ? try? params.decode(ApprovalRequest.self) : nil }
    public var clarify: ClarifyRequest? { method == "clarify" ? try? params.decode(ClarifyRequest.self) : nil }
    public var valuePrompt: ValuePromptRequest? { ["sudo", "secret", "vault.unlock_prompt", "vault.save_login", "vault.code"].contains(method) ? try? params.decode(ValuePromptRequest.self) : nil }
    public var isSecret: Bool { method != "approval" && method != "clarify" }

    public init(id: String, method: String, params: JSONValue) {
        self.id = id
        self.method = method
        self.params = params
    }

    /// Whether `key` names this card, as a notification, the Live Activity or the watch does:
    /// its own id, or for an approval its request's id, bare (the Companion's pushes) or as the
    /// approval queue's card has it (`queue-<id>`). Either card of one approval answers it.
    public func isNamed(by key: String) -> Bool { Self.isNamed(id: id, requestID: approval?.requestId, by: key) }

    /// `isNamed(by:)` for a card known only by its id and its approval's request id (the list
    /// the watch gets from its iPhone).
    public static func isNamed(id: String, requestID: String?, by key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if key == id { return true }
        guard let rid = requestID, !rid.isEmpty else { return false }
        return key == rid || key == "queue-" + rid
    }
}

/// One try's race between its session.resume and its timeout (#641): the first to settle wins; a waiter that comes
/// after gets it at once.
@MainActor private final class TryRace {
    private var outcome: Result<Void, Error>?
    private var waiter: CheckedContinuation<Result<Void, Error>, Never>?

    func settle(_ r: Result<Void, Error>) {
        guard outcome == nil else { return }
        outcome = r
        waiter?.resume(returning: r)
        waiter = nil
    }

    func wait() async -> Result<Void, Error> {
        if let outcome { return outcome }
        return await withCheckedContinuation { waiter = $0 }
    }
}

/// Why a held message didn't go, for whoever sent it (#988).
private struct NotSent: LocalizedError {
    let why: String
    var errorDescription: String? { why }
}

/// One live conversation. Owns the transcript, streaming assembly, pending cards, the local send queue and staged attachments.
@MainActor
@Observable
public final class ChatSession: @MainActor Identifiable, ChatIdentity {
    /// Strong on purpose: a chat kept by a screen must outlive a gateway switch (an unowned
    /// reference trapped when the old runtime went away under an open conversation).
    public let runtime: GatewayRuntime
    private let log = Logger(subsystem: "Vory", category: "chat")

    public private(set) var runtimeID = ""
    public private(set) var storedID: String
    // What the chat's views draw from is told to them as it changes, except while the app is
    // away: then it changes quietly and they are told once, on the way back (see `viewsQuiet`).
    @ObservationIgnored private var _title: String
    public var title: String {
        get { access(keyPath: \.title); return _title }
        set { setTracked(\.title, \._title, newValue) }
        _modify {
            access(keyPath: \.title)
            let told = willModify(\.title)
            defer { didModify(\.title, told) }
            yield &_title
        }
    }
    @ObservationIgnored private var _info: SessionLiveInfo?
    public var info: SessionLiveInfo? {
        get { access(keyPath: \.info); return _info }
        set { setTracked(\.info, \._info, newValue); infoWritten() }
        _modify {
            access(keyPath: \.info)
            let told = willModify(\.info)
            defer { didModify(\.info, told); infoWritten() }
            yield &_info
        }
    }
    @ObservationIgnored private var _items: [TranscriptItem] = []
    public var items: [TranscriptItem] {
        get { access(keyPath: \.items); return _items }
        set { if setTracked(\.items, \._items, newValue) { bumpItemsRevision() } }
        _modify {
            access(keyPath: \.items)
            let told = willModify(\.items)
            defer { bumpItemsRevision(); didModify(\.items, told) }
            yield &_items
        }
    }
    /// Changes with every change to `items`, quiet or told, to a value no chat has held before: what a thread keeps its
    /// rows by (#439). An equal array set leaves it (it tells nobody either); a change in place always moves it. Moved
    /// after the write, so whatever reads both together never pairs a new value with the old items. Not observed
    /// itself: a view reads `items` for that.
    @ObservationIgnored public private(set) var itemsRevision = 0
    private static var lastItemsRevision = 0
    private func bumpItemsRevision() {
        Self.lastItemsRevision &+= 1
        itemsRevision = Self.lastItemsRevision
    }
    @ObservationIgnored private var _usage: Usage?
    public var usage: Usage? {
        get { access(keyPath: \.usage); return _usage }
        set { setTracked(\.usage, \._usage, newValue); usageWritten() }
        _modify {
            access(keyPath: \.usage)
            let told = willModify(\.usage)
            defer { didModify(\.usage, told); usageWritten() }
            yield &_usage
        }
    }
    /// Moves with every write of `usage`: an answer asked for before a newer write is not taken over it (`loadUsage`).
    @ObservationIgnored private var usageGeneration = 0

    private func usageWritten() {
        usageGeneration &+= 1
        keepFill()
    }

    /// The fill this device last read for the chat, from its cache, drawn as an estimate until the gateway gives a
    /// figure (`contextFill`). Set when a stored chat opens; never written back from here.
    @ObservationIgnored private var _rememberedFill: RememberedFill?
    public private(set) var rememberedFill: RememberedFill? {
        get { access(keyPath: \.rememberedFill); return _rememberedFill }
        set { setTracked(\.rememberedFill, \._rememberedFill, newValue) }
    }
    /// What the cache holds for the chat now, as far as this chat knows: the remembered fill, or the last figure it kept.
    @ObservationIgnored private var keptFill: RememberedFill?

    /// Whether this chat's fill is read from and kept in the cache: a stored chat of a gateway, not the demo's, not a draft.
    private var keepsFill: Bool { !runtime.isEphemeral && !isDraft && !storedID.isEmpty }

    /// Keeps the figure the gateway gave, when it has a window. One with none keeps what is kept, unless the gateway
    /// has compressed the chat since: then the kept figure is out of date, and goes.
    private func keepFill() {
        guard keepsFill else { return }
        if case .known(let percent, let used, let maximum, _) = ContextFill.resolve(usage: usage, breakdown: contextBreakdownSnapshot), maximum > 0 {
            let fill = RememberedFill(percent: percent, used: used, maximum: maximum, model: info?.model ?? cachedModel,
                                      compressions: usage?.compressions ?? keptFill?.compressions)
            guard fill != keptFill else { return }
            keptFill = fill
            TranscriptCache.saveFill(fill, connection: runtime.connection.id, storedID: storedID, bot: profile)
        } else if let kept = keptFill, (usage?.compressions ?? 0) > (kept.compressions ?? 0) {
            forgetFill()
        }
    }

    /// The kept figure is out of date (a compression, another model): not drawn, and taken from the cache.
    private func forgetFill() {
        rememberedFill = nil
        keptFill = nil
        guard keepsFill else { return }
        TranscriptCache.saveFill(nil, connection: runtime.connection.id, storedID: storedID, bot: profile)
    }

    /// A model other than the one the kept figure was read under: the figure is out of date.
    private func infoWritten() {
        guard let model = info?.model, !model.isEmpty, let kept = keptFill?.model, !kept.isEmpty, kept != model else { return }
        forgetFill()
    }
    /// The last context breakdown the gateway gave this chat. Kept when a later fetch fails; replaced by the next one.
    @ObservationIgnored private var _contextBreakdownSnapshot: ContextBreakdown?
    public internal(set) var contextBreakdownSnapshot: ContextBreakdown? {
        get { access(keyPath: \.contextBreakdownSnapshot); return _contextBreakdownSnapshot }
        set { setTracked(\.contextBreakdownSnapshot, \._contextBreakdownSnapshot, newValue) }
    }
    /// How full the context window is: the live usage first, then the last breakdown with a window size, then the fill
    /// this device last read for the chat (an estimate), else unknown.
    public var contextFill: ContextFill { .resolve(usage: usage, breakdown: contextBreakdownSnapshot, remembered: rememberedFill) }
    /// Fetches the breakdown one call at a time. Made on first use; it holds this chat only weakly.
    @ObservationIgnored private var _breakdownRefresher: ContextBreakdownRefresher?
    private var breakdownRefresher: ContextBreakdownRefresher {
        if let refresher = _breakdownRefresher { return refresher }
        let refresher = ContextBreakdownRefresher(fetch: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.contextBreakdown()
        }, deliver: { [weak self] breakdown in
            self?.contextBreakdownSnapshot = breakdown
            self?.keepFill()
        })
        _breakdownRefresher = refresher
        return refresher
    }
    @ObservationIgnored private var _isRunning = false {
        didSet {
            guard isRunning != oldValue else { return }
            runtime.publishSnapshot()
            // A turn that starts while a message waits in the composer to be edited (a reply from another device, say)
            // ends the edit: the message is no longer the chat's last. The turn a resend starts leaves it to `resend`.
            if isRunning, editingID != nil, !resending { editingID = nil }
            // One begun elsewhere: what was held until the chat is attached waits for its end now (#988).
            if isRunning, !startedHere { holdEnds() }
            if isRunning {
                activityEndTask?.cancel(); activityEndTask = nil
                // A missed approval frame (a proxy that drops it, another client that answered
                // first, a capability the gateway never recorded): while the turn runs the
                // gateway's pending queue is asked every few seconds, so the card still appears.
                approvalPollTask?.cancel()
                approvalPollTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(6))
                        guard let self, self.isRunning, !Task.isCancelled else { return }
                        await self.pollPendingApprovals()
                    }
                }
            } else {
                approvalPollTask?.cancel(); approvalPollTask = nil
                // A Stop refused while the turn ran is out of date once it has ended, on its own too (#684).
                clearStopRefusal()
                // #811: so is a refused Steer's note: the message goes when its turn comes.
                clearSteerNotes()
                // Every way a turn can stop (reclaim, a resume snapshot that says idle, a stray
                // session.info) funnels through here, so the Live Activity cannot outlive the turn —
                // but a moment later, so the brief idle blip between submit and the first token does
                // not end the activity that was just started. Completion and errors end it at once.
                let phase = endPhase; endPhase = "done"
                activityEndTask?.cancel()
                activityEndTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, !self.isRunning else { return }
                    self.activity.end(for: self, phase: phase)
                }
            }
        }
    }
    public var isRunning: Bool {
        get { access(keyPath: \.isRunning); return _isRunning }
        set { setTracked(\.isRunning, \._isRunning, newValue) }
        _modify {
            access(keyPath: \.isRunning)
            let told = willModify(\.isRunning)
            defer { didModify(\.isRunning, told) }
            yield &_isRunning
        }
    }
    /// True from this device's own submit until its turn ends.
    private var startedHere = false { didSet { awaitsTurn = startedHere } }
    /// True from this device's own submit until its turn begins, or nothing is left that would begin it.
    private var awaitsTurn = false
    /// Whether a message of this device's stood in the gateway's line at its last word.
    private var isInLine = false
    /// How many seconds a message can be at the gateway without its turn before a word that nothing runs counts.
    private static let turnLimit = 10.0

    /// The gateway's word on whether a turn runs in this chat. Hermes's session authority also says that none does while this device's message waits for
    /// its turn: as it takes the message (gateway/session_authority.py `_admitted`), and at the end of the turn before, which can come once a queued
    /// message has set out (gateway/session_settlement_recovery.py `publish_terminal`). The message's turn is about to begin then, and whoever follows
    /// the chat would take that for its end: voice mode wouldn't read the reply aloud. If the turn doesn't begin in time, nothing runs after all. A queue
    /// that's held, or behind a lost message, starts nothing: there the word counts at once, and nothing is waited for any more.
    private func gatewaySays(running: Bool, in notice: JSONValue) {
        isInLine = (notice["pending"]?.arrayValue ?? []).contains { $0["status"]?.stringValue == "queued" && sentInputIDs.contains($0["input_id"]?.stringValue ?? "") }
        if running || notice["queue_held"]?.boolValue == true || LostMessage(in: notice) != nil { awaitsTurn = false }
        guard runtime.sessionAuthority, awaitsTurn, isRunning else { isRunning = running; return }
        let number = messagesSent, clock = reattachClock
        Task { [weak self] in
            var due = Date.distantPast
            // Once more while a snapshot's rows are made, as the snapshot says whether a turn runs. And when the app itself slept through the time:
            // whether the connection is still there is known only some seconds after that.
            while clock.now() > due || self?.isBuildingSnapshot == true {
                due = clock.now().addingTimeInterval(Self.turnLimit + 2)
                try? await clock.sleep(Self.turnLimit)
            }
            guard let self, awaitsTurn, isRunning, number == messagesSent else { return }
            isRunning = false
            // What was written meanwhile goes behind it. Without a connection the chat is read again first.
            if troubleSince == nil { drainQueue() }
        }
    }
    /// A turn's first event arrived for a prompt this device did not send: its snapshot is
    /// being fetched (once).
    private var adoptingTurn = false
    /// The events that open a turn. One of these on an idle chat means the prompt was sent
    /// from another device that has the same chat open.
    private static let turnOpeners: Set<String> = ["message.start", "reasoning.delta", "thinking.delta", "tool.start"]
    /// Events that mean the bot is doing something again.
    private static let turnMovers: Set<String> = ["message.delta", "reasoning.delta", "thinking.delta", "tool.start", "tool.complete"]
    /// Events that come only from a turn that has begun, for when its first one was missed.
    private static let turnSigns = turnMovers.union(["message.start", "message.interim", "tool.generating", "approval.request", "clarify.request"])

    /// The gateway sends a chat's events to every device that has it open, but the events
    /// carry the reply, not the prompt. When a turn starts that this device did not ask for,
    /// the session's snapshot is fetched once: it has the prompt in flight, so the other
    /// device's message appears here with the reply streaming under it. That attaches a chat that wasn't, so its line goes and
    /// its tries end (#985), and one that was said to be gone is there after all. If it fails, both go on as they were. An
    /// opening begun meanwhile says by itself how it ends.
    private func adoptTurnStartedElsewhere() {
        adoptingTurn = true
        Task { [weak self] in
            guard let self else { return }
            if (try? await resumeFromGateway()) != nil, !isResuming, !letGo {
                attachGone = false
                reattached()
            }
            adoptingTurn = false
        }
    }
    /// Phase the next `isRunning = false` reports to the activity surface.
    private var endPhase = "done"
    private var activityEndTask: Task<Void, Never>?
    private var approvalPollTask: Task<Void, Never>?
    /// The raw name of the tool running now (nil between tools): the bot's lens rule reads
    /// this, never the prettified status line (1.5, #304).
    @ObservationIgnored private var _currentToolName: String?
    public var currentToolName: String? {
        get { access(keyPath: \.currentToolName); return _currentToolName }
        set { setTracked(\.currentToolName, \._currentToolName, newValue) }
        _modify {
            access(keyPath: \.currentToolName)
            let told = willModify(\.currentToolName)
            defer { didModify(\.currentToolName, told) }
            yield &_currentToolName
        }
    }
    @ObservationIgnored private var _statusLine: String? {
        didSet { if isRunning, statusLine != oldValue, cards.isEmpty { activity.update(for: self, attention: false) } }
    }
    public var statusLine: String? {
        get { access(keyPath: \.statusLine); return _statusLine }
        set { setTracked(\.statusLine, \._statusLine, newValue) }
        _modify {
            access(keyPath: \.statusLine)
            let told = willModify(\.statusLine)
            defer { didModify(\.statusLine, told) }
            yield &_statusLine
        }
    }
    /// Who says what stands above the message box.
    public enum BannerKind: Equatable, Sendable {
        /// What came of something just done here: a message that came back, a Stop that wasn't taken. Whatever is set from
        /// outside is one of these.
        case done
        /// The gateway let the chat go; it's attached again with the next message (#988).
        case letGo
        /// The gateway doesn't have the chat.
        case gone
        /// The gateway's own notice, by its key.
        case notice(key: String?)
        /// Anything else, a model's warning say.
        case other
    }
    @ObservationIgnored private var _banner: String?
    @ObservationIgnored private var _bannerKind = BannerKind.other
    /// What waits behind something just done (`say`): the last of it, that nobody has seen yet.
    @ObservationIgnored private var behindBanner: (words: String, kind: BannerKind)?
    /// Nil takes away what's shown, and what waits behind it comes up.
    public var banner: String? {
        get { access(keyPath: \.banner); return _banner }
        set {
            guard let newValue else {
                let next = behindBanner
                behindBanner = nil
                return put(next?.words, next?.kind ?? .other)
            }
            // Said with it already ("Your message wasn't sent. The gateway no longer has this chat.").
            if let behind = behindBanner, newValue.contains(behind.words) { behindBanner = nil }
            put(newValue, .done)
        }
    }
    /// Whose words `banner` is, nil without any.
    public var bannerKind: BannerKind? { banner == nil ? nil : _bannerKind }

    private func put(_ words: String?, _ kind: BannerKind) {
        // First, so whoever hears of the words finds whose they are.
        _bannerKind = kind
        setTracked(\.banner, \._banner, words)
    }

    /// Words that nobody here asked for. They don't write over what came of something just done: that's about the person's own
    /// words or files, and is said only once. They wait behind it.
    private func say(_ words: String, _ kind: BannerKind) {
        guard _banner == nil || _bannerKind != .done else {
            // What came of something done here waits as well, and isn't pushed out by the others.
            if kind == .done || behindBanner?.kind != .done { behindBanner = (words, kind) }
            return
        }
        behindBanner = nil
        put(words, kind)
    }

    /// Takes back what was said, shown or waiting.
    private func unsay(_ isOver: (BannerKind) -> Bool) {
        if let behind = behindBanner, isOver(behind.kind) { behindBanner = nil }
        if _banner != nil, isOver(_bannerKind) { banner = nil }
    }

    /// Why the latest turn was cut short, when this device can tell: Stop pressed here, or the
    /// app away from the gateway while the turn ran. Cleared by the next message.
    public var interruptCause: InterruptedTurn.Cause?
    @ObservationIgnored private var _cards: [PendingCard] = []
    public var cards: [PendingCard] {
        get { access(keyPath: \.cards); return _cards }
        set { setTracked(\.cards, \._cards, newValue) }
        _modify {
            access(keyPath: \.cards)
            let told = willModify(\.cards)
            defer { didModify(\.cards, told) }
            yield &_cards
        }
    }
    public var queue: [QueuedMessage] = []
    public var staged: [AttachmentPreview] = []
    /// The staged files of the messages Send was tapped for, until each has gone or waits in the queue (#981). They stay in
    /// the bar meanwhile; no other message takes them.
    private var uploading: Set<String> = []
    /// The staged files the next message would take.
    public var stagedForNext: [AttachmentPreview] { barFiles.filter { !uploading.contains($0.id) } }
    /// The files the reply bar shows: those, and what is on its way. A queued message's stand with it in the queue.
    public var barFiles: [AttachmentPreview] { staged.filter { a in !queue.contains { $0.files.contains(a.id) } } }
    /// Stagings under way (`stagingBegan`): a send waits for those that began before it (`stagingSettled`), so a file
    /// dropped, pasted or picked just before Return goes with that message, not after it.
    @ObservationIgnored private var stagings: Set<Staging> = []
    /// The taps on Send that still wait for their files or for the chat to open, the oldest first.
    @ObservationIgnored private var taps: [Tap] = []
    @ObservationIgnored private var tapWaiters: [CheckedContinuation<Void, Never>] = []
    /// The message on its way: from the moment it's its turn until its reply runs (`isRunning`) or it didn't go. Nothing
    /// else is sent then.
    @ObservationIgnored private var setOut: SetOut?
    /// How many messages have gone out, so that one the gateway answers late knows whether it's still the last.
    @ObservationIgnored private var messagesSent = 0
    /// Closed or deleted (`close`): nothing that still waited is sent. Leaving the chat's page isn't closing.
    @ObservationIgnored private var closed = false
    /// The bot's other open chat, which stayed when this one was left (`GatewayRuntime.keepOneBotChat`): what comes back late goes there.
    @ObservationIgnored var stayed: ChatSession?
    public var composerHistory: [String] = []
    public var lastSubmitStatus: String?
    public var stale = false
    /// True from open until `session.resume` has answered; the transcript shown meanwhile is the
    /// cached copy (or a REST page), so the chat appears instantly and syncs behind it.
    @ObservationIgnored private var _isResuming = false
    public private(set) var isResuming: Bool {
        get { access(keyPath: \.isResuming); return _isResuming }
        set { setTracked(\.isResuming, \._isResuming, newValue) }
        _modify {
            access(keyPath: \.isResuming)
            let told = willModify(\.isResuming)
            defer { didModify(\.isResuming, told) }
            yield &_isResuming
        }
    }
    /// Where the chat's thread starts drawing its rows (#729's paging, `ThreadWindow`). It's kept here so that it outlives
    /// the thread view (a layout switch rebuilds it) and every snapshot (a re-attach, a background return, a reconnect
    /// replaces `items`). nil means the newest page. The thread sets it as it reveals an older page
    /// (`TranscriptView.reveal(via:)`) and clears it when it drops back to the newest page: a new open at the end, or the
    /// thread going off screen at its end. Nothing here acts on it.
    @ObservationIgnored private var _revealFrom: RevealFrom?
    public private(set) var revealFrom: RevealFrom? {
        get { access(keyPath: \.revealFrom); return _revealFrom }
        set { setTracked(\.revealFrom, \._revealFrom, newValue) }
        _modify {
            access(keyPath: \.revealFrom)
            let told = willModify(\.revealFrom)
            defer { didModify(\.revealFrom, told) }
            yield &_revealFrom
        }
    }
    /// Sets where the thread starts drawing (`revealFrom`): the first drawn row's id, and how many rows from the end it is
    /// now. nil goes back to the newest page.
    public func setRevealFrom(_ id: String?, fromEnd: Int) {
        revealFrom = id.map { RevealFrom(id: $0, fromEnd: max(0, fromEnd)) }
    }
    /// "Syncing…" is for a chat with nothing to show yet; with the cached transcript on screen
    /// the attach runs silently behind the title (2026-10-12: "a Syncing… status, speed
    /// that up").
    public var showsSyncing: Bool { isResuming && items.isEmpty }
    /// How often something was sent in this chat, or began to be: a delete that waited for the gateway sees by it that the
    /// chat was written in meanwhile (`GatewayRuntime.deleteChat`).
    @ObservationIgnored private(set) var sendsBegun = 0
    /// Its Close waits for the gateway's word that this is no Bot Chat (`GatewayRuntime.closeChat(_:closed:)`).
    @ObservationIgnored var isAskedToClose = false
    /// How many changes wait for that word (a Close, a new name).
    @ObservationIgnored var changesAsked = 0 {
        didSet {
            guard changesAsked == 0 || oldValue == 0 else { return }
            checkingTimer?.cancel(); checkingTimer = nil
            if checkingLine != nil { checkingLine = nil }
            guard changesAsked > 0 else { return }
            let clock = reattachClock
            checkingTimer = Task { [weak self] in
                do { try await clock.sleep(1) } catch { return }
                // The answer can come as the second ends: the wait is over then, and there's no throw to say so.
                guard let self, !Task.isCancelled, self.changesAsked > 0 else { return }
                self.checkingLine = "Checking this chat…"
            }
        }
    }
    @ObservationIgnored private var checkingTimer: Task<Void, Never>?
    /// Stands in the chat's status line once that wait is a second old, so that the tap doesn't look lost.
    public private(set) var checkingLine: String?
    @ObservationIgnored private var _resumeError: String?
    public var resumeError: String? {
        get { access(keyPath: \.resumeError); return _resumeError }
        set { setTracked(\.resumeError, \._resumeError, newValue) }
        _modify {
            access(keyPath: \.resumeError)
            let told = willModify(\.resumeError)
            defer { didModify(\.resumeError, told) }
            yield &_resumeError
        }
    }
    private var resumeTask: Task<Void, Never>?
    /// The words a refused Stop put in the banner, until a Stop is taken (#684).
    private var stopRefusalShown: String?
    private var lastActivityUpdate = Date.distantPast

    // The re-attach after a lost live attach (#641).
    /// What the dock shows of it: nothing, the quiet "Reconnecting…" line, or the banner with Try again.
    public private(set) var reattachShow: ReattachShow = .none
    /// When this chat lost its live attach, in this stretch in front; nil while attached.
    private var troubleSince: Date?
    /// When the opening on its way began (#985), counted from the first one when it's begun again after a failure; nil once
    /// it ended. Apart from `troubleSince`, which would have the triggers start a second attach beside it.
    @ObservationIgnored private var openingSince: Date?
    /// The opening on its way follows one that failed: its line keeps to the shorter wait.
    @ObservationIgnored private var openingFailedBefore = false
    /// Which opening it is: one that another took the place of says nothing.
    @ObservationIgnored private var openingRun = 0
    /// Failed tries in a row since the trouble began: the schedule's n, and the next try's timeout.
    @ObservationIgnored private var reattachFailures = 0
    /// Bumped by every trigger and by an attach: what a try or a timer of an older one comes to is dropped, so a
    /// superseded try says nothing by construction, whatever it throws.
    @ObservationIgnored private var reattachGeneration = 0
    /// The tries' schedule, and the clock that moves the line to the banner.
    @ObservationIgnored private var reattachTimer: Task<Void, Never>?
    @ObservationIgnored private var showTimer: Task<Void, Never>?
    /// The replay gaps' stretch (`GapPacing`): when its last gap came and how many it has had; the re-attach for one,
    /// in flight or waiting its turn, and which run it is; and one more marked to follow it.
    @ObservationIgnored private var lastGapAt: Date?
    @ObservationIgnored private var gapStreak = 0
    @ObservationIgnored private var gapReattach: Task<Void, Never>?
    @ObservationIgnored private var gapRun = 0
    @ObservationIgnored private var gapPending = false
    /// The socket went: no try of the chat's own until it's back, or Try again.
    @ObservationIgnored private var waitingForSocket = false
    /// How many of this chat's views are up (an iPad split or two Mac windows on one chat both hold it). A chat on
    /// screen gets the schedule and the line; one off screen re-attaches once per trigger, through the runtime.
    @ObservationIgnored private var screens = 0 { didSet { if screens > oldValue { visits += 1 } } }
    /// How often a view of this chat came up: whether it was opened again while something waited.
    @ObservationIgnored private(set) var visits = 0
    /// The re-attach's clock; a test's manual one.
    @ObservationIgnored var reattachClock = ReattachClock.live
    public var id: String { storedID }

    private var assembler = StreamAssembler()
    private var streamingItemID: String?
    /// Tokens arrive faster than the screen can usefully show them; each one used to replace the
    /// streaming row and re-lay out the thread. They are gathered and shown about 25 times a
    /// second instead, which reads the same and leaves the main thread free to scroll.
    private var streamFlush: Task<Void, Never>?
    var isStreamFlushScheduled: Bool { streamFlush != nil }
    private var lastStatsUpdate = Date.distantPast
    /// Assistant text already sealed into earlier bubbles of the current turn, because tool calls
    /// split the stream. `message.complete` carries the WHOLE turn, so it must be reconciled
    /// against this instead of being appended again.
    private var sealedTurnText = ""
    /// Turn timing for the tokens-per-second footer.
    private var turnStartedAt: Date?
    private var outputTokensAtTurnStart: Int?
    private var streamedCharactersThisTurn = 0
    private var toolIndex: [String: String] = [:]
    private var inlineAnswers: [String: CheckedContinuation<JSONValue?, Never>] = [:]
    private let activity: any TurnActivityReporting

    /// The bot this chat belongs to, fixed when the chat is opened or created: every call
    /// carries it and the header names it. Never the bot selected at the time of a call. A
    /// reconnect that resumed the chat under whichever bot was selected by then made the
    /// gateway move the chat into that bot's store. Set once more at most, before the first attach (`takeItsBot`).
    public private(set) var profile: String?
    /// The bot it's known to be of; nil while nobody knows, for one opened when no bot was picked, until its attach says. Chats are
    /// told apart by this. `profileName` is for showing, and has the picked bot's name then.
    /// It counts as it is, also where the gateway's list of bots doesn't have it: "custom" is a home folder with a chat store of its own,
    /// and never another name for the list's "default" (#1065).
    public var knownBot: String? { profile ?? info?.profileName }

    public init(runtime: GatewayRuntime, storedID: String?, title: String?, profile: String? = nil) {
        self.runtime = runtime
        self.activity = runtime.activityReporterFactory()
        self.storedID = storedID ?? ""
        self.profile = (profile?.isEmpty == false ? profile : nil) ?? runtime.selectedProfile
        self._title = title ?? "New chat"
    }

    // MARK: Quiet while away

    /// Whether the views are left out of changes now: while the app is away (#371), unless
    /// something that is not a view follows this chat (`keepsObserversLive`). A long turn in the
    /// background changed the rows, the status line and the running state with every event, and
    /// each change re-ran the thread's views and built its new rows while nobody could see them
    /// (a third to half of a core; at the turn's end its long reply drawn in full, 30 MB kept
    /// while suspended). The values stay current for everything that reads them (the Live
    /// Activity, notifications, the transcript cache, the watch); only the views wait, and are
    /// told once on the way back (`cameBack`).
    private var viewsQuiet: Bool { (runtime.isAway || catchingUp) && !keepsObserversLive }

    /// From the return until the catch-up (`cameBack`), which the app may time just after the
    /// return's first frame (`GatewayRuntime.scheduleCatchUp`): still held, so a live event
    /// meanwhile does not have the views catch up in the scene update after all.
    @ObservationIgnored private var catchingUp = false

    func beginCatchUp() { catchingUp = true }

    /// Set while something other than a view follows this chat's changes through observation
    /// (a hands-free session, which can run with the app away): the chat stays live, and what
    /// was held back is told at once.
    @ObservationIgnored public var keepsObserversLive = false {
        didSet { if keepsObserversLive { tellOwedChanges() } }
    }

    @ObservationIgnored private var owedChanges: [AnyKeyPath: () -> Void] = [:]

    private func oweChange<Member>(_ keyPath: KeyPath<ChatSession, Member>) {
        guard owedChanges[keyPath] == nil else { return }
        owedChanges[keyPath] = { [unowned self] in self.withMutation(keyPath: keyPath) {} }
    }

    /// The views are told, once each, of what changed while they were left out.
    private func tellOwedChanges() {
        guard !owedChanges.isEmpty else { return }
        let owed = owedChanges
        owedChanges = [:]
        GatewayRuntime.signposter.emitEvent("away catch-up", "\(owed.count) properties, \(self._items.count) rows")
        for tell in owed.values { tell() }
    }

    /// The macro's setter (an equal value tells nobody), with the quiet branch: whether the value changed.
    @discardableResult
    private func setTracked<Member: Equatable>(_ keyPath: KeyPath<ChatSession, Member>, _ store: ReferenceWritableKeyPath<ChatSession, Member>, _ newValue: Member) -> Bool {
        guard shouldNotifyObservers(self[keyPath: store], newValue) else { self[keyPath: store] = newValue; return false }
        guard !viewsQuiet else { self[keyPath: store] = newValue; oweChange(keyPath); return true }
        withMutation(keyPath: keyPath) { self[keyPath: store] = newValue }
        return true
    }

    /// The macro's `_modify` (always tells), with the quiet branch: whether it told.
    private func willModify<Member>(_ keyPath: KeyPath<ChatSession, Member>) -> Bool {
        if viewsQuiet { oweChange(keyPath); return false }
        _$observationRegistrar.willSet(self, keyPath: keyPath)
        return true
    }

    private func didModify<Member>(_ keyPath: KeyPath<ChatSession, Member>, _ told: Bool) {
        if told { _$observationRegistrar.didSet(self, keyPath: keyPath) }
    }

    // MARK: A draft (the New Message sheet)

    /// A chat that is not one yet: the New Message sheet's composer runs on it (its card, its
    /// files, the "/" and "@" lists, the model chip) and nothing of it reaches the gateway; sent,
    /// the sheet starts the chat with what the draft holds. Never registered with the runtime.
    public private(set) var isDraft = false

    /// A model picked on a draft, by provider and name.
    public struct ModelPick: Hashable, Sendable {
        public var provider: String?
        public var model: String
    }
    /// The model and reasoning level picked on a draft: set on the chat once it exists, before its
    /// first message. A draft is one bot's: another bot in To: is a new draft, without them.
    public private(set) var pendingModel: ModelPick?
    public private(set) var pendingReasoning: String?

    public static func draft(runtime: GatewayRuntime, profile: String?) -> ChatSession {
        let s = ChatSession(runtime: runtime, storedID: nil, title: nil, profile: profile)
        s.isDraft = true
        return s
    }

    /// The reasoning level shown: a draft's pick, else the session's.
    public var reasoningEffort: String? { pendingReasoning ?? info?.reasoningEffort }
    /// The model's provider: a draft's pick, else the session's.
    public var providerSlug: String? { pendingModel?.provider ?? info?.provider }

    public var profileName: String { profile ?? info?.profileName ?? runtime.selectedProfile ?? "default" }

    /// The runtime's call with this chat's bot attached.
    private func rpc(_ method: String, _ params: [String: JSONValue] = [:], timeout: Double = 120) async throws -> JSONValue {
        if let gatewayStandIn { return try await gatewayStandIn(method, params) }
        return try await runtime.rpc(method, params, owner: profile, timeout: timeout)
    }

    /// Answers this chat's calls in place of the gateway; nil in the app. A test says what each
    /// call gets back, and when.
    var gatewayStandIn: (@MainActor (String, [String: JSONValue]) async throws -> JSONValue)?
    /// The wait for the socket before an answer goes, in a test; nil in the app. Nil beside `gatewayStandIn`, it's open.
    var readyStandIn: (@MainActor () async throws -> Void)?

    /// The model the chat last ran with (this device's cache), or its bot's default, until the
    /// attach brings `info`: the chip said "Model" for the first frames of every reopened chat
    /// (2026-10-11). The bot's default is read live: the profiles may land after the open.
    private var cachedModel: String?
    public var modelName: String { pendingModel?.model ?? info?.model ?? cachedModel ?? runtime.profiles.first { $0.name == profileName }?.model ?? "" }
    public var subtitle: String {
        let m = modelName.isEmpty ? "no model" : (modelName.split(separator: "/").last.map(String.init) ?? modelName)
        // Model and context first: on a phone the subtitle truncates at the end, and the profile
        // name is the part the user can most afford to lose.
        if let pct = contextFill.percent { return "\(m) · \(pct)% · \(profileName)" }
        return "\(m) · \(profileName)"
    }
    public var firstCard: PendingCard? { cards.first }
    public var needsAttention: Bool { !cards.isEmpty }

    /// The approval an Approve or Deny from outside the chat was for (a notification, the Live
    /// Activity, the watch): the card `keys` name (`PendingCard.isNamed(by:)`). None once that
    /// request is gone (answered, withdrawn, its turn over) or when nothing is named: another
    /// card is never taken in its place. Going by the first approval shown, a banner left from
    /// an earlier one approved a newer one nobody had read.
    public func approvalCard(named keys: [String]) -> PendingCard? {
        cards.first { card in card.method == "approval" && keys.contains(where: card.isNamed(by:)) }
    }

    /// The approval an Approve or Deny from outside the chat is for: the one `keys` name, and
    /// no other (`approvalCard(named:)`). For one that names none (the Live Activity as an older
    /// Companion last updated it, a notification without a usable id) it's the chat's approval
    /// when it has just one, and whoever asks here asks the person once more before it's answered;
    /// with several, which one was meant is unknown and it's none.
    public func approvalToAnswer(named keys: [String]) -> PendingCard? {
        guard keys.isEmpty else { return approvalCard(named: keys) }
        let approvals = cards.filter { $0.method == "approval" }
        return approvals.count == 1 ? approvals.first : nil
    }

    /// `approvalToAnswer(named:)`, looked for while the chat opens (`wait`): until the approval
    /// named shows, or with none named until any approval does.
    public func approvalToAnswer(named keys: [String], waitingUpTo wait: TimeInterval) async -> PendingCard? {
        let deadline = Date().addingTimeInterval(wait)
        while keys.isEmpty ? !cards.contains(where: { $0.method == "approval" }) : approvalCard(named: keys) == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return approvalToAnswer(named: keys)
    }

    // MARK: Lifecycle

    /// A create's identity, kept per chat: the LEGACY wire's `idempotency_key`
    /// (`tui_gateway/contracts/sessions.py`, #65410). Minted on the first `session.create` of
    /// this chat and reused verbatim on every retry of that same create — a reply lost in
    /// transit must not mint a second draft. Cleared once the create has answered (the chat has
    /// an id, so a NEW create starts a NEW key), and never sent on the canonical wire, which
    /// refuses a key it does not declare (#665).
    @ObservationIgnored private var createIdempotencyKey: String?

    /// The refusal a backend predating #65410 gives for a create key its contract doesn't declare
    /// (`tui_gateway/contracts/registry.py::validate_params`: "invalid params for session.create:
    /// idempotency_key: …"). Matched on the field the refusal names, so a refusal of some other
    /// create field is rethrown, not answered by dropping a key the backend never complained about.
    static func isCreateKeyRefusal(_ e: RPCError) -> Bool {
        e.message.contains("invalid params for session.create: idempotency_key")
    }

    public func create(cwd: String? = nil) async throws {
        // No "cols": Hermes's canonical create (v0.23.0's session authority) refuses a key it doesn't declare, and the
        // legacy create takes the 80 it would have said by default (#665). session.resume still sends it.
        var params: [String: JSONValue] = [:]
        if let cwd, !cwd.isEmpty { params["cwd"] = .string(cwd); params["cwd_explicit"] = .bool(true) }
        // A create whose reply never lands is re-sent as the SAME logical create: the legacy
        // `idempotency_key` makes the owner answer the original draft instead of minting a
        // second one (t_d9e40a18). Canonical refuses an undeclared key, so it rides legacy only.
        if !runtime.sessionAuthority {
            let key = createIdempotencyKey ?? UUID().uuidString
            createIdempotencyKey = key
            params["idempotency_key"] = .string(key)
        }
        let r: JSONValue
        do {
            r = try await rpc("session.create", params)
        } catch let e as RPCError {
            // A backend predating #65410 refuses the key it does not declare: drop it and send
            // the create once more, bare. A working create beats a duplicate-proof one.
            guard !runtime.sessionAuthority, Self.isCreateKeyRefusal(e) else { throw e }
            createIdempotencyKey = nil
            params.removeValue(forKey: "idempotency_key")
            r = try await rpc("session.create", params)
        }
        // Definitive: this chat has an id, so the next create starts a new key.
        createIdempotencyKey = nil
        runtimeID = r["session_id"]?.stringValue ?? ""
        storedID = r["stored_session_id"]?.stringValue ?? runtimeID
        runtime.botChats.noteStarted(storedID)
        noteAttach(r)
        info = try? r["info"]?.decode(SessionLiveInfo.self)
        title = info?.title?.isEmpty == false ? info!.title! : "New chat"
        items = []
        await loadUsage()
        triggerContextBreakdown()
    }

    public func resume() async throws {
        try await resumeFromGateway()
        await loadUsage()
        triggerContextBreakdown()
    }

    /// The session's snapshot (`session.resume`), applied as a list of open questions read no
    /// earlier than the call went out. The gateway reads them last, just before it answers, and
    /// an answer sent from here meanwhile may reach it after that: taken as read when the reply
    /// came, a card answered then came back.
    ///
    /// Several can be out at once: the opening's, a reconnect's, an edit's. Only the one sent last counts (`attachesSent`).
    /// An older one's answer changes nothing, also when it was here already and its rows were still being made: applied
    /// then, it put its thread and its live id over the chat while the newer one was on its way. Whoever waits for the
    /// older one hears what came of the newest, so if that fails the chat isn't attached, and its tries go on.
    /// An attach that worked counts only while the connection its answer came on is up.
    /// A closed or deleted chat isn't attached again, whoever asks (#988). `timeout`: how long the gateway may take.
    /// The first one waits until it's known whose chat it is, if only the gateway can say (`takeItsBot`).
    private func resumeFromGateway(timeout: Double = 120) async throws {
        if runtimeID.isEmpty, !closed { try await takeItsBot() }
        guard !closed else { throw CancellationError() }
        let asked = Date()
        let asking = askingForList(at: asked)
        attachesSent += 1
        let mine = attachesSent
        newestAttachEnd = nil
        var end: Result<Void, Error> = .success(())
        var connection = connectionsLost, letGoBefore = timesLetGo
        do {
            let r = try await rpc("session.resume", ["session_id": .string(storedID), "cols": 80], timeout: timeout)
            // Let go again from here on, it's the new live id that is over.
            letGoBefore = timesLetGo
            connection = connectionsLost
            await apply(snapshot: r, listedAt: asked, attach: mine)
            // Lost while the rows were made, and the attach with it. A new one may be up by now.
            if connection != connectionsLost { throw SocketError.notConnected }
        } catch { end = .failure(error) }
        listCame(asking)
        guard mine == attachesSent else { return try await newestAttach() }
        newestAttachEnd = (end, connection)
        let waiting = attachWaiters
        attachWaiters = [:]
        for w in waiting.values { w.resume() }
        try end.get()
        // Another attach's rows may still be made, with the word that this live id is over held until then.
        let overAlready = heldEvents.contains { Self.isAbout(runtimeID, $0.event) && $0.event.type == "session.reclaimed" }
        if letGo, timesLetGo == letGoBefore, !overAlready { attachedAgain() }
    }

    /// Before the first attach: if it's a bot's Bot Chat, it's that bot's, whoever was named where it was opened. Under another bot the
    /// gateway doesn't refuse: it copies the chat to that one and puts the original away (#991).
    ///
    /// A notification, a widget or a link opens a chat without its title and can name a bot that's out of date. Only such a one, and
    /// one called "Bot Chat", waits for the gateway's first list of this run, `BotChats.limit` at most once the connection is up. If that one
    /// goes meanwhile, the next is asked too, once: the attach would go out on it, under a name nobody had checked. Any
    /// other, and one whose list doesn't come, goes on under the name it has. Not on the Watch, which doesn't read that list.
    private func takeItsBot() async throws {
        let store = runtime.botChats
        #if !os(watchOS)
        // A test that answers the chat's calls itself has a list only if it says so.
        let asks = gatewayStandIn == nil || store.gateway?.isOpen() == true
        if asks, !store.isKnown, BotChats.isUntitled(title) || title.localizedCaseInsensitiveContains(BotChats.title) {
            for _ in 0..<2 {
                guard !closed else { throw CancellationError() }
                try await answerReady()
                if try await store.firstAnswer() { break }
            }
        }
        #endif
        guard runtimeID.isEmpty, let bot = store.bot(of: storedID, for: profile), bot != profile else { return }
        profile = bot
        // What was read of it under the other bot's name, if anything, isn't this chat's.
        if isResuming, hasOnlyPrefetchedRows { Task { [weak self] in await self?.prefetchFromREST(instead: true) } }
    }

    /// The attaches sent so far, each with its number.
    @ObservationIgnored private var attachesSent = 0
    /// What came of the newest one, and the connection its answer came on (`connectionsLost`); nil while it's out.
    @ObservationIgnored private var newestAttachEnd: (result: Result<Void, Error>, connection: Int)?
    /// The older ones whose answer came while it's out.
    @ObservationIgnored private var attachWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// How often the connection was lost (`socketWent`). An attach that worked counts only until the next time.
    @ObservationIgnored private var connectionsLost = 0

    /// Whether `attach` is still the one sent last. A snapshot applied on its own has no number.
    private func isNewest(_ attach: Int?) -> Bool { attach == nil || attach == attachesSent }

    /// What comes of the newest attach, for one it took the place of. One that was given up on (its time was up, a newer try
    /// ended it, the page was left, the app went away) says nothing about the chat, and a newer one is often about to go out:
    /// whoever asks waits a second for that, then hears that no answer came. Anything else is said as it is.
    private func newestAttach() async throws {
        while true {
            guard let last = newestAttachEnd else { try await attachEnds(); continue }
            switch last.result {
            case .success:
                guard last.connection == connectionsLost else { throw SocketError.notConnected }
                return
            case .failure(let error):
                guard SocketError.isCancellation(error) else { throw error }
                let sent = attachesSent
                try await attachEnds(orNoneIn: 1)
                if attachesSent == sent { throw SocketError.timeout("session.resume") }
            }
        }
    }

    /// Waits until the newest attach has ended. With `seconds`, also ends when no newer one has gone out by then.
    private func attachEnds(orNoneIn seconds: Double? = nil) async throws {
        let id = UUID(), sent = attachesSent
        let timer = seconds.map { s in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(s))
                guard let self, self.attachesSent == sent else { return }
                self.attachWaiters.removeValue(forKey: id)?.resume()
            }
        }
        defer { timer?.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { attachWaiters[id] = c }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.attachWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    // MARK: A chat the gateway let go (#988)

    /// The gateway let the chat go (`session.reclaimed`): its live id is over. Nothing attaches then. The next thing sent
    /// attaches the chat first, and goes under its new id.
    @ObservationIgnored private var letGo = false
    /// How often it was let go: one that comes while an attach's rows are made is about that attach's id.
    @ObservationIgnored private var timesLetGo = 0
    /// What the banners that came of it say. One with these words goes once the chat is attached.
    @ObservationIgnored private var letGoWords: Set<String> = []
    /// The attach a message, an edit or a command asked for, while it's out.
    @ObservationIgnored private var attachAsked: Task<String?, Never>?
    /// Why the last one of those failed, until the chat is attached.
    @ObservationIgnored private var whyNotAttached: String?
    /// Whoever sent a held message and waits to hear how it went, with the words it had then and the time it has.
    @ObservationIgnored private var heldSends: [UUID: (words: String, race: TryRace, time: SendTime?)] = [:]

    /// Attaches a chat the gateway let go, once for all who ask meanwhile. Why it couldn't, or nil; also nil when there was
    /// nothing to do.
    private func attachLetGo() async -> String? {
        guard letGo else { return nil }
        // In a task of its own: whoever asked first may give up, and the others still wait for it.
        let asked: Task<String?, Never>
        if let attachAsked { asked = attachAsked } else { asked = Task { await attachForSending() }; attachAsked = asked }
        if let why = await asked.value { return why }
        return letGo ? Self.closedAgainLine : nil
    }

    private func attachForSending() async -> String? {
        defer { attachAsked = nil }
        var why = Self.closedAgainLine
        // Twice at most: it can be let go again meanwhile, and a newer attach that took this one's place can be given up on.
        for _ in 0..<2 {
            do {
                try await resumeFromGateway(timeout: ReattachSchedule.tryTimeout(try: 1))
                guard letGo else {
                    if !isResuming { reattached() }
                    return nil
                }
                why = Self.closedAgainLine
            } catch {
                // Another attach brought it back, and the connection went right after: that's as in any chat now.
                guard letGo else { return nil }
                if closed { why = Self.closedLine; break }
                let words = error.localizedDescription
                if Self.isGone(words) { foundGone(); why = Self.goneBanner; break }
                why = Self.notOpenedLine(words)
                guard case .failure(let end)? = newestAttachEnd?.result, SocketError.isCancellation(end) else { break }
            }
        }
        whyNotAttached = why
        letGoWords.insert(why)
        // Behind a message on its way they come back after it (`sendNext`).
        if setOut == nil { giveBackHeld(why) }
        return why
    }

    /// Attached again, whatever brought it: the banner goes, and what waits in the queue goes out, the oldest first.
    private func attachedAgain() {
        letGo = false
        attachGone = false
        whyNotAttached = nil
        unsay { $0 == .letGo || $0 == .gone }
        if let shown = banner, letGoWords.contains(where: { shown.contains($0) }) { banner = nil }
        letGoWords = []
        if isRunning { holdEnds(); return }
        // One on its way goes first. An edit behind what waited wouldn't be the chat's last message any more.
        if setOut != nil { setOut?.attachedAgain = true } else { sendWhatWaited() }
    }

    /// The first of what waits here goes out, and the rest behind it, each at a reply's end. The gateway's own waiting message
    /// is the gateway's to run.
    private func sendWhatWaited(before: Set<UUID>? = nil) {
        guard !closed, !letGo, !isRunning, setOut == nil, let i = queue.firstIndex(where: { !$0.fromGateway }) else { return }
        sendQueued(at: i, before: before, hadTheTurn: true)
    }

    /// A message in a chat the gateway let go: in the queue while the chat attaches, in sight and behind what waits there.
    /// Whoever sent it hears how it went. If a reply runs before its turn comes, it waits like any other from then on.
    private func sendHeld(_ text: String, voice: VoiceTurn?, files: Set<String>, within time: SendTime?) async -> SendLeft? {
        let race = TryRace(), id = UUID()
        keep(text, of: id, within: time)
        heldSends[id] = (text, race, time)
        enqueue(text, voice: voice, files: files, held: id)
        _ = await attachLetGo()
        if case .failure(let error) = await race.wait() { return .notSent(error.localizedDescription) }
        if !text.isEmpty { composerHistory.append(text) }
        return nil
    }

    /// The words of a message that waits for its chat, on disk. The demo writes nothing. Nor does the Watch app: nothing there reads it.
    private func keep(_ words: String, of id: UUID, within time: SendTime?) {
        #if !os(watchOS)
        if !runtime.isEphemeral, time?.keepsWords != false { HeldWords.keep(words, of: id, in: storedID) }
        #endif
    }

    /// Whether a held message may not set out any more. One edited in the queue is the person's here, whoever sent it.
    private func isLate(_ message: QueuedMessage) -> Bool {
        guard let sent = heldSends[message.id], sent.words == message.text else { return false }
        return sent.time?.isUp == true
    }

    /// Tells whoever sent a held message how it went. Every way out of the queue comes here.
    private func heard(_ id: UUID, _ why: String? = nil) {
        HeldWords.drop(id.uuidString)
        heldSends.removeValue(forKey: id)?.race.settle(why.map { .failure(NotSent(why: $0)) } ?? .success(()))
    }

    /// A reply runs: what was held waits like any other message now, unless its time is up.
    private func holdEnds() {
        giveBackHeld(Self.timeUpLine, onlyLate: true)
        for i in queue.indices where queue[i].held {
            queue[i].held = false
            heard(queue[i].id)
        }
    }

    /// The chat isn't attached: what was held for it is its sender's again, words and files, the oldest first. One that was
    /// edited in the queue meanwhile stays there, and the line above the box says why.
    private func giveBackHeld(_ why: String, onlyLate: Bool = false) {
        for message in queue where message.held && (!onlyLate || isLate(message)) {
            guard let sent = heldSends[message.id] else { continue }
            if sent.words == message.text {
                queue.removeAll { $0.id == message.id }
                heard(message.id, why)
            } else {
                heard(message.id)
                banner = why
            }
        }
    }

    private nonisolated static func notOpenedLine(_ why: String) -> String { "This chat could not be opened on the gateway: \(why)" }
    private nonisolated static let closedAgainLine = notOpenedLine("it closed the chat again.")
    private nonisolated static let movedLine = "The connection to this chat changed twice while the files were on their way."
    private nonisolated static let timeUpLine = "Vory ran out of time in the background."
    nonisolated static let offerGoneLine = "The model wasn't changed. The gateway closed this chat in the meantime."

    /// The commands the app does itself, with no need of the chat.
    private nonisolated static let appsOwnCommands: Set<String> = ["approve", "deny", "stop", "new", "reset", "clear", "help", "commands"]
    /// In a Bot Chat, `/new` and `/reset` are the gateway's to do (`dispatchSlash`).
    private func isAppsOwn(_ command: String) -> Bool {
        let name = command.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        return Self.appsOwnCommands.contains(name) && !(["new", "reset"].contains(name) && isBotChat)
    }

    /// The chat its bot keeps for good (#725), as far as the gateway has said.
    public var isBotChat: Bool { runtime.botChats.isBotChat(storedID, of: knownBot) }

    // MARK: Re-attach (#641)

    /// The banner's words, from a minute of trouble; the error's own text goes to the log only.
    public nonisolated static let reattachFailedLine = "This chat isn't connected. Vory keeps trying."
    /// Said to VoiceOver when a chat whose banner had come is attached again.
    public nonisolated static let reattachBackLine = "This chat is connected again."

    public var isOnScreen: Bool { screens > 0 }
    /// In trouble, and not a chat the gateway no longer has: the runtime's triggers try it.
    var needsReattach: Bool { troubleSince != nil && !attachGone }
    private var socketOpen: Bool { gatewayStandIn != nil || runtime.socketState.isOpen }
    /// Whether what happens in the chat is heard here, so that its own state and cards count.
    var isHeard: Bool { !runtimeID.isEmpty && !isResuming && !letGo && !closed && troubleSince == nil }
    /// Whether the thread here has all that's in the chat, so that a copy of it can be kept (#725): attached, and nothing missed since. Never on
    /// the older protocol, where it isn't known whether the gateway sends here what was begun elsewhere.
    public var isComplete: Bool {
        subscriptionID != nil && !isResuming && !letGo && !closed && resumeError == nil && troubleSince == nil && gapReattach == nil && snapshotsBuilding == 0
    }

    /// A view of this chat came up. One that comes up while the chat isn't attached gets a try at once, and the
    /// schedule from then. One whose opening failed is opened again instead: the tap that brings it here asks for that too,
    /// and whichever comes second finds it on its way, so the gateway gets one request (#985).
    public func cameOnScreen() {
        screens += 1
        if screens == 1 { runtime.keepOneBotChat(of: knownBot) }
        if screens == 1, needsReattach, !retryFailedAttach() { reattachNow() }
    }

    /// A view of this chat went. Off screen, no more scheduled tries: the runtime's triggers try it once each.
    public func wentOffScreen() {
        screens = max(0, screens - 1)
        if screens == 0 { reattachTimer?.cancel(); runtime.keepOneBotChat(of: knownBot) }
    }

    /// The socket left .open: a chat attached until now has lost its live attach, and waits for the socket. A chat whose
    /// open failed, or is still opening, keeps its own path (`retryFailedAttach`).
    func socketWent() {
        connectionsLost += 1
        guard !attachGone, resumeError == nil, !isResuming else { return }
        waitingForSocket = true
        if troubleSince == nil { troubleSince = reattachClock.now(); updateShow() }
    }

    /// Try again (the banner's button): the socket's wait between attempts cut short, and a try now. In a chat still opening
    /// a new opening takes the slow one's place, so a message that waits for it goes on waiting.
    public func tryAgain() {
        let socket = runtime.socket
        Task { await socket?.retryNow() }
        if isResuming, openingSince != nil { beginResume() } else { reattachNow() }
    }

    /// The app went away: the tries and the clock stop, and a replay gap's re-attach with them (the runtime's own
    /// re-attach on the way back covers it).
    func wentAwayForReattach() {
        reattachGeneration += 1
        reattachTimer?.cancel(); reattachTimer = nil
        showTimer?.cancel(); showTimer = nil
        stopGapReattach()
    }

    /// The app came back: a chat still in trouble counts from now (a fresh minute of the quiet line before any banner),
    /// and its tries start over. The runtime then tries it at once. One still opening counts from now too, and is left to it.
    func cameBackForReattach() {
        if openingSince != nil { openingSince = reattachClock.now(); updateShow() }
        guard needsReattach else { return }
        troubleSince = reattachClock.now()
        reattachFailures = 0
        updateShow()
    }

    /// A trigger for a chat on screen: a try now, then the schedule while it fails and the chat stays on screen. While the
    /// socket isn't open, the chat waits for it instead.
    func reattachNow() {
        guard !attachGone, !closed else { return }
        if troubleSince == nil { troubleSince = reattachClock.now() }
        reattachGeneration += 1
        let g = reattachGeneration
        reattachTimer?.cancel()
        updateShow()
        guard socketOpen else { waitingForSocket = true; return }
        reattachTimer = Task { [weak self] in await self?.runTries(generation: g) }
    }

    /// One try, waited on: after a reconnect for a chat off screen (the runtime runs them one at a time), and the Live
    /// Activity's re-read. A chat on screen goes on with the schedule if it fails.
    public func reattachAfterReconnect() async {
        guard !attachGone, !closed else { return }
        if troubleSince == nil { troubleSince = reattachClock.now() }
        reattachGeneration += 1
        let g = reattachGeneration
        reattachTimer?.cancel()
        updateShow()
        guard await oneTry(generation: g) == .failed, isOnScreen, g == reattachGeneration else { return }
        reattachTimer = Task { [weak self] in
            guard let self else { return }
            guard await self.waitOut(generation: g) else { return }
            await self.runTries(generation: g)
        }
    }

    /// A replay gap (`session.replay_gap`): the gateway ended this socket's subscription to the chat, its event backlog
    /// having overflowed, and no more of the chat's events come until it attaches again. The socket itself is up. So the
    /// chat attaches again as after a reconnect, on screen by itself and off screen by the runtime's pass
    /// (`reattachForGap`), and the resume brings back its state, its subscription and the turn's later events. Paced by
    /// `GapPacing`: never two at once for a chat, and a socket that keeps falling behind waits the reconnect schedule's
    /// delays.
    func noteReplayGap() {
        guard !attachGone, !closed else { return }
        let now = reattachClock.now()
        let (decision, streak) = GapPacing.decision(lastGapAt: lastGapAt, streak: gapStreak, inFlight: gapReattach != nil, now: now)
        lastGapAt = now
        gapStreak = streak
        switch decision {
        case .afterTheOneInFlight: gapPending = true
        case .now: startGapReattach(after: 0)
        case .after(let wait): startGapReattach(after: wait)
        }
    }

    private func startGapReattach(after wait: Double) {
        gapRun += 1
        let run = gapRun
        gapReattach = Task { [weak self] in await self?.reattachForGap(run: run, after: wait) }
    }

    /// The gap's re-attach: its wait, spread by the schedule's jitter, then the re-attach. One marked meanwhile follows
    /// it, after the schedule's wait for the stretch so far.
    /// - On screen, the chat re-attaches itself, as after a reconnect.
    /// - Off screen, it joins the runtime's off-screen pass instead (`GatewayRuntime.reattachOffScreen`), as a chat in
    ///   trouble: one slow socket can end every chat's subscription at once, and the pass keeps it to one off-screen
    ///   resume in flight across them all, as #641 does for a reconnect. Coming on screen first, it re-attaches then.
    private func reattachForGap(run: Int, after wait: Double) async {
        // Not beside an opening that's still on its way.
        await awaitResume()
        if wait > 0 {
            let spread = wait * Double.random(in: (1 - ReattachSchedule.jitter)...(1 + ReattachSchedule.jitter))
            do { try await reattachClock.sleep(spread) } catch { return }
        }
        guard run == gapRun, !Task.isCancelled else { return }
        // That opening can have found the chat gone: there's nothing to attach. Nothing of this gap stays either, or a later one, once the
        // chat is found again, would wait for it.
        guard !closed, !attachGone else { return stopGapReattach() }
        if isOnScreen {
            await reattachAfterReconnect()
        } else {
            if troubleSince == nil { troubleSince = reattachClock.now(); updateShow() }
            runtime.reattachOffScreen()
        }
        guard run == gapRun, !Task.isCancelled else { return }
        gapReattach = nil
        if gapPending {
            gapPending = false
            startGapReattach(after: ReattachSchedule.delay(afterFailures: max(1, gapStreak - 1)))
        }
    }

    /// No replay gap's re-attach any more, in flight, waiting or marked: the chat closed, or the app went away.
    private func stopGapReattach() {
        gapRun += 1
        gapReattach?.cancel(); gapReattach = nil
        gapPending = false
    }

    private func runTries(generation g: Int) async {
        while !Task.isCancelled, g == reattachGeneration {
            guard await oneTry(generation: g) == .failed, isOnScreen, await waitOut(generation: g) else { return }
        }
    }

    /// The schedule's wait after the failures so far, spread by its jitter; false when superseded meanwhile.
    private func waitOut(generation g: Int) async -> Bool {
        let d = ReattachSchedule.delay(afterFailures: reattachFailures)
            * Double.random(in: (1 - ReattachSchedule.jitter)...(1 + ReattachSchedule.jitter))
        do { try await reattachClock.sleep(d) } catch { return false }
        return !Task.isCancelled && g == reattachGeneration
    }

    private enum TryOutcome { case attached, gone, waitingForSocket, failed, superseded }

    /// One session.resume, given up on after the try's timeout (30 s, then 60, then 120). The resume runs in a task of its
    /// own, so the timeout can end the wait without waiting on it, and the caller's cancellation reaches it.
    private func oneTry(generation g: Int) async -> TryOutcome {
        let timeout = ReattachSchedule.tryTimeout(try: reattachFailures + 1)
        let clock = reattachClock
        let race = TryRace()
        let work = Task { [weak self] in
            guard let self else { race.settle(.failure(CancellationError())); return }
            do { try await self.resumeFromGateway(); race.settle(.success(())) } catch { race.settle(.failure(error)) }
        }
        let timer = Task {
            do { try await clock.sleep(timeout) } catch { return }
            race.settle(.failure(SocketError.timeout("session.resume")))
            work.cancel()
        }
        let result = await withTaskCancellationHandler { await race.wait() } onCancel: { work.cancel(); timer.cancel() }
        timer.cancel()
        // A try a newer trigger or reconnect superseded, or a cancelled one: whatever it threw is dropped, so it says
        // nothing (a cancelled ready wait throws the socket's timeout, "gateway.ready (cancelled)", not a cancellation).
        guard !Task.isCancelled, g == reattachGeneration else {
            // The chat isn't attached all the same, unless a newer try did it: whoever asked to know if a reply runs (the Live
            // Activity) must not take it for idle.
            if case .failure = result, needsReattach || resumeError != nil { stale = true }
            return .superseded
        }
        switch result {
        case .success:
            reattached()
            return .attached
        case .failure(let error):
            if error is CancellationError { return .superseded }
            stale = true
            if case SocketError.notConnected = error { waitingForSocket = true; return .waitingForSocket }
            // The chat waited on the socket's ready itself (the Live Activity's re-read) and the socket didn't come: it
            // waits for the socket, never a banner on its own.
            if case SocketError.timeout(let what) = error, what.hasPrefix("gateway.ready") { waitingForSocket = true; return .waitingForSocket }
            let why = error.localizedDescription
            if Self.isGone(why) {
                foundGone()
                if resumeError != nil { resumeError = why; openFailure = error is RPCError ? .noSuchChat : nil }
                return .gone
            }
            reattachFailures += 1
            log.info("re-attach try \(self.reattachFailures) failed: \(why, privacy: .public)")
            return .failed
        }
    }

    /// Attached, at its opening or again: the trouble over, and the line, the banner and a reconnect's own banner gone.
    private func reattached() {
        stale = false
        troubleSince = nil
        openingSince = nil
        openingFailedBefore = false
        reattachFailures = 0
        waitingForSocket = false
        reattachGeneration += 1
        showTimer?.cancel(); showTimer = nil
        reattachShow = .none
        unsay { $0 == .gone }
        // Its opening had failed, and a try attached it: a send is no longer refused, and the usage an opening reads is read.
        if resumeError != nil {
            resumeError = nil
            openFailure = nil
            Task { [weak self] in
                await self?.loadUsage()
                self?.triggerContextBreakdown()
            }
        }
    }

    /// What shows now, from how long the trouble has lasted, and a timer to the next change (the line at 2 s, the
    /// banner at 60 s). A chat still opening counts from its opening, and only with messages on screen: they read as a chat
    /// that's ready (#985). Its line comes at 8 s, or at 2 s once an opening has failed. Nothing new comes while the app is
    /// away: the way back counts afresh (`cameBackForReattach`).
    private func updateShow() {
        showTimer?.cancel(); showTimer = nil
        let opening = items.isEmpty ? nil : openingSince
        guard let since = troubleSince ?? opening, !attachGone else { reattachShow = .none; return }
        guard !runtime.isAway else { return }
        let lineAfter = troubleSince == nil && !openingFailedBefore ? ReattachSchedule.openingLineAfter : ReattachSchedule.lineAfter
        let elapsed = reattachClock.now().timeIntervalSince(since)
        let now = ReattachSchedule.show(after: elapsed, lineAfter: lineAfter)
        if reattachShow != now { reattachShow = now }
        let next = elapsed < lineAfter ? lineAfter
            : elapsed < ReattachSchedule.bannerAfter ? ReattachSchedule.bannerAfter : nil
        guard let next else { return }
        let clock = reattachClock
        showTimer = Task { [weak self] in
            do { try await clock.sleep(next - elapsed) } catch { return }
            guard let self, !Task.isCancelled, (self.troubleSince ?? self.openingSince) == since else { return }
            self.updateShow()
        }
    }

    /// The opening failed (#985). With messages on screen the chat is in trouble from the opening on, as one that lost its
    /// attach: the line, and the tries while it's on screen. With nothing to show, its page says why. While the app is away
    /// only the trouble is noted, and the way back shows and tries it.
    private func openingFailed() {
        troubleSince = attachGone || items.isEmpty ? nil : openingSince ?? reattachClock.now()
        openingSince = nil
        openingFailedBefore = false
        updateShow()
        guard troubleSince != nil, !runtime.isAway else { return }
        reattachFailures += 1
        reattachGeneration += 1
        guard isOnScreen else { return }
        guard socketOpen else { waitingForSocket = true; return }
        let g = reattachGeneration
        reattachTimer?.cancel()
        reattachTimer = Task { [weak self] in
            guard let self else { return }
            guard await self.waitOut(generation: g) else { return }
            await self.runTries(generation: g)
        }
    }

    /// A one-off run (a scheduled task, say) the gateway never kept, one it dropped on restart,
    /// or a chat deleted elsewhere: said so instead of quoting the error.
    public nonisolated static let goneBanner = "The gateway no longer has this chat. It may have been a one-off run, or the gateway restarted without it. Start a new chat to carry on."
    /// The gateway's answer for a chat it does not have ("session not found", 4007).
    static func isGone(_ why: String) -> Bool { why.localizedCaseInsensitiveContains("not found") }

    /// The gateway has no such chat, as a try or a message's own attach found: nothing tries it any more, and the banner says so
    /// whoever asked, the Watch too (#988).
    private func foundGone() {
        runtime.botChats.noteGone(storedID)
        attachGone = true
        reattachGeneration += 1
        reattachTimer?.cancel(); reattachTimer = nil
        troubleSince = nil
        showTimer?.cancel(); showTimer = nil
        reattachShow = .none
        say(Self.goneBanner, .gone)
    }

    /// The last attach failed because the gateway has no such chat: a connection that comes up
    /// later cannot attach it, so it is not tried again on its own (a reopen still tries).
    private var attachGone = false

    /// Why the last attach failed, where the chat's page has words of its own for it; nil for any other reason.
    public enum OpenFailure: Sendable {
        /// The gateway answered that it has no such chat.
        case noSuchChat
        /// The gateway didn't answer: it's down, restarting or out of reach.
        case noAnswer

        /// What an error says of itself; nil for any other reason. A chat that waits for the socket gets `notConnected` or a
        /// timeout however the attempts end: the socket's state tells those apart (`SocketState.failsThoughAnswered`).
        public init?(_ error: Error) {
            if case .notConnected? = error as? SocketError { self = .noAnswer; return }
            guard ConnectProblem.of(error)?.isAway == true else { return nil }
            self = .noAnswer
        }
    }
    public private(set) var openFailure: OpenFailure?

    /// Who waits for this chat to open (`GatewayRuntime.openChat`), and whether someone who doesn't wait asked for it, as a
    /// page does. What becomes of it if that fails hangs on both (#1003).
    @ObservationIgnored var openersWaiting = 0
    @ObservationIgnored var wantedAnyway = false { didSet { visitsThen = isOnScreen ? -1 : visits } }
    @ObservationIgnored private var visitsThen = -1
    /// Asked for by a page that hasn't come up yet (#725). One that asks again while the chat is on screen, as a page does each time it comes
    /// back, isn't waited for.
    var isExpected: Bool { wantedAnyway && visits == visitsThen }
    /// Whether something would be lost with this chat: words or files that haven't gone, a message on its way, or a question of
    /// the bot's that waits for its answer here (#1003).
    var holdsUnsent: Bool {
        !taps.isEmpty || !stagings.isEmpty || !staged.isEmpty || !unsent.isEmpty || setOut != nil || !inlineAnswers.isEmpty
            || queue.contains { !$0.fromGateway }
    }

    /// Also what only this one knows, and the chat on the gateway doesn't say: a model that waits for the person's word, a shortening that's
    /// under way, and what came of something done here, which is said only once (#725).
    var holdsAnything: Bool { holdsUnsent || pendingModelConfirmation != nil || isShortening || bannerKind == .done }

    /// Attaches again a chat whose attach failed, as it was opened (`beginResume`); a chat
    /// attached, attaching, or one the gateway does not have is left alone. Whether it did.
    @discardableResult public func retryFailedAttach() -> Bool {
        guard resumeError != nil, !isResuming, !attachGone, !closed, !storedID.isEmpty else { return false }
        beginResume()
        return true
    }

    /// A connection came up during an opening: that opening is left to finish, and begun again at once if it fails. Only the
    /// one on its way now: had each of several connections waited for the next opening too, a gateway that refuses would get
    /// one after the other without the schedule's waits (#985). While the app is away, a chat the way back tries is left to it.
    func retryIfThisOpeningFails() {
        guard let opening = resumeTask else { return }
        let run = openingRun
        Task { [weak self] in
            await opening.value
            guard let self, run == self.openingRun, !(self.runtime.isAway && self.needsReattach) else { return }
            self.retryFailedAttach()
        }
    }

    // MARK: Instant open

    /// Shows the last transcript this device saw for the session while `resume()` runs, or a REST
    /// page of it when nothing is cached; `resume()` then replaces both with the live snapshot.
    /// Begun again after a failure, or in a slow one's place, the wait goes on from the first opening, and an attach still on
    /// its way ends, so there's never a second one beside it (#985).
    public func beginResume() {
        guard !closed else { return }
        openingFailedBefore = openingFailedBefore || troubleSince != nil
        openingSince = troubleSince ?? openingSince ?? reattachClock.now()
        troubleSince = nil
        reattachGeneration += 1
        reattachTimer?.cancel(); reattachTimer = nil
        openingRun += 1
        let run = openingRun
        resumeTask?.cancel()
        // What's kept goes by the id alone. With another bot's chat open under it, it can be that one's (#1065).
        let mayKeep = !runtime.isEphemeral && !runtime.registry.all.contains { $0 !== self && $0.storedID == storedID }
        if items.isEmpty, mayKeep, let cached = TranscriptCache.load(connection: runtime.connection.id, storedID: storedID), !cached.isEmpty {
            items = TranscriptItem.fromHistory(cached)
            fetchedRowIDs = Set(items.map(\.id))
        }
        if info == nil, cachedModel == nil, mayKeep {
            cachedModel = TranscriptCache.loadInfo(connection: runtime.connection.id, storedID: storedID)?.model
            // No cache and no bots yet (a first launch whose profile load failed and was not
            // asked again): the bot's default model needs the list.
            if cachedModel == nil, runtime.profiles.isEmpty { Task { [runtime] in await runtime.loadProfiles() } }
        }
        // The fill this device last read for the chat, drawn as an estimate from the first frame, unless it was read
        // under another model than the chat's now. Nothing is written from here.
        if keptFill == nil, keepsFill,
           let kept = TranscriptCache.loadFill(connection: runtime.connection.id, storedID: storedID, bot: profile) {
            let model = info?.model ?? cachedModel ?? ""
            if model.isEmpty || (kept.model ?? "").isEmpty || kept.model == model {
                keptFill = kept
                rememberedFill = kept
            }
        }
        isResuming = true
        resumeError = nil
        openFailure = nil
        updateShow()
        let needsPrefetch = items.isEmpty
        resumeTask = Task { [weak self] in
            guard let self else { return }
            if needsPrefetch { Task { [weak self] in await self?.prefetchFromREST() } }
            do {
                try await resumeFromGateway()
                guard run == openingRun else { return }
                attachGone = false
                reattached()
                // The opening is over here. While the usage is read the chat is an attached one: a connection lost then is a
                // lost attach, said and tried like any other (#1000).
                Task { [weak self] in
                    await self?.loadUsage()
                    self?.triggerContextBreakdown()
                }
            } catch {
                guard run == openingRun else { return }
                let why = error.localizedDescription
                resumeError = why
                // A chat the gateway does not have opened with its cached rows: they read as the
                // chat, and a send was the first sign it is gone (#422).
                attachGone = Self.isGone(why)
                openFailure = attachGone && error is RPCError ? .noSuchChat : OpenFailure(error)
                if attachGone {
                    say(Self.goneBanner, .gone)
                    runtime.botChats.noteGone(storedID)
                }
                openingFailed()
            }
            isResuming = false
            runtime.keepOneBotChat(of: knownBot)
        }
    }

    /// Waits for the live attach before anything that needs the runtime session id; also for the opening that took the
    /// place of the one waited for.
    public func awaitResume() async {
        while let opening = resumeTask {
            let run = openingRun
            await opening.value
            if run == openingRun { return }
        }
    }

    /// The rows that came so, as long as the chat opens.
    @ObservationIgnored private var prefetchedRowIDs: Set<String> = []
    /// Whether nothing else is shown: no kept page either.
    private var hasOnlyPrefetchedRows: Bool { items.allSatisfy { prefetchedRowIDs.contains($0.id) } }

    /// `instead`: in place of the rows that were read under another bot's name (`takeItsBot`).
    private func prefetchFromREST(instead: Bool = false) async {
        let bot = profile
        guard let r: JSONValue = try? await runtime.api.get("/api/sessions/\(storedID)/messages",
                                                            query: [URLQueryItem(name: "order", value: "latest"), URLQueryItem(name: "limit", value: "60")],
                                                            profile: profile) else { return }
        // Its bot became known meanwhile: these are the other's, and the right ones are on their way.
        guard isResuming, bot == profile, instead ? hasOnlyPrefetchedRows : items.isEmpty else { return }
        let msgs = (r["messages"]?.arrayValue ?? []).compactMap { try? $0.decode(TranscriptMessage.self) }
        items = TranscriptItem.fromHistory(msgs)
        fetchedRowIDs = Set(items.map(\.id))
        prefetchedRowIDs = fetchedRowIDs
        // They read as a chat that's ready: the line, if its time has come (#985).
        updateShow()
    }

    private func saveTranscriptCache() {
        // The demo's chats are never written to this device's cache.
        guard !runtime.isEphemeral else { return }
        TranscriptCache.save(items, connection: runtime.connection.id, storedID: storedID)
        if let info { TranscriptCache.saveInfo(info, connection: runtime.connection.id, storedID: storedID) }
    }

    /// Whether a snapshot's in-flight prompt is already the last user row of its messages. With
    /// the turn's start time known, that row must be from this turn; without it the text decides.
    public nonisolated static func inflightPromptIsListed(prompt: String, lastUserText: String?, lastUserAt: Double?, turnStart: Double) -> Bool {
        guard let lastUserText, lastUserText == prompt else { return false }
        guard turnStart > 0, let lastUserAt else { return true }
        return lastUserAt >= turnStart - 1
    }

    /// A snapshot's rows under the ids of the rows already shown that say the same thing. The
    /// gateway numbers a turn's rows once it has stored them, so a turn that was watched as it
    /// streamed (its rows named on the way in) came back under new ids in the next snapshot, and
    /// the thread took out every one of those rows and put it back. Rows are paired in order,
    /// looking a few rows ahead for the notes only this device shows.
    #if os(iOS)
    /// On iPhone and iPad, rows that are surely the same are paired first, in order. From the top,
    /// as long as the two lists agree row for row (one id, or the same command for a tool, or the
    /// same words), each row keeps the shown row's id; a note only this device shows is passed over.
    /// After that, where the lists differ, a tool row whose command (its name and its context)
    /// appears exactly once among the snapshot's rows there and exactly once among the rows shown
    /// there is paired with that row. Every other row is then paired as before, by what it says (a
    /// tool by its name), only within the stretch between the rows already paired, so no pair
    /// crosses one. A tool row missing on one side (a running tool a snapshot left out) used to put
    /// every later tool of the same name onto its neighbor's id; now it stays apart.
    public nonisolated static func keepingIDs(_ built: [TranscriptItem], from shown: [TranscriptItem]) -> [TranscriptItem] {
        func said(_ item: TranscriptItem) -> String? {
            switch item.kind {
            case .user(let t, _): return "u" + t.trimmingCharacters(in: .whitespacesAndNewlines)
            // A step that only thought goes by its reasoning's start (by its empty words every such
            // step said the same); the start only, as a step's reasoning can run to megabytes.
            case .assistant(_, let r, false) where item.isThinkingOnly: return "r" + StreamAssembler.normalized(String((r ?? "").prefix(600))).prefix(300)
            case .assistant(let t, _, let streaming): return streaming ? nil : "a" + t.trimmingCharacters(in: .whitespacesAndNewlines)
            case .tool(let act): return "t" + act.name
            default: return nil
            }
        }
        // A tool row's command: its name and its context with each run of white space made one space,
        // the first 80 characters (a live context may be the whole command, a stored one a preview of
        // it). Nil for any other row and for a tool with no context.
        func command(_ item: TranscriptItem) -> String? {
            guard case .tool(let act) = item.kind, let context = act.context else { return nil }
            let words = context.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !words.isEmpty else { return nil }
            return act.name + "\n" + String(words.prefix(80))
        }
        // Two rows that are surely the same: one id, or for a tool the same command, or for any other
        // row the same words.
        func same(_ a: TranscriptItem, _ b: TranscriptItem) -> Bool {
            if a.id == b.id { return true }
            if case .tool = a.kind { let c = command(a); return c != nil && c == command(b) }
            if case .tool = b.kind { return false }
            let words = said(a)
            return words != nil && words == said(b)
        }
        var paired: [Int: Int] = [:]
        // Where the lists agree from the top, row for row. A shown row that says nothing and is not a
        // tool (a note only this device shows) is passed over; anything else that differs ends it.
        var a = 0, b = 0
        while a < built.count, b < shown.count {
            if same(built[a], shown[b]) {
                paired[a] = b
                a += 1
                b += 1
            } else if said(shown[b]) == nil {
                b += 1
            } else {
                break
            }
        }
        // Past that, a command once on each side pairs its two rows, kept only in order.
        var builtCount: [String: Int] = [:], shownCount: [String: Int] = [:], shownAt: [String: Int] = [:]
        for row in built[a...] { if let c = command(row) { builtCount[c, default: 0] += 1 } }
        for j in shown.indices[b...] { if let c = command(shown[j]) { shownCount[c, default: 0] += 1; shownAt[c] = j } }
        var last = b - 1
        for i in built.indices[a...] {
            guard let c = command(built[i]), builtCount[c] == 1, shownCount[c] == 1, let j = shownAt[c], j > last else { continue }
            paired[i] = j
            last = j
        }
        // Each row's stretch ends at the shown row the next row already paired took (the list's end after the last).
        var end = Array(repeating: shown.count, count: built.count)
        var bound = shown.count
        for i in built.indices.reversed() {
            end[i] = bound
            if let j = paired[i] { bound = j }
        }
        var out = built
        var next = 0
        var taken = Set<String>()
        for i in out.indices {
            if let j = paired[i] {
                if !taken.contains(shown[j].id) {
                    out[i].id = shown[j].id
                } else if taken.contains(out[i].id) {
                    out[i].id += "-\(i)"
                }
                next = j + 1
            } else if let words = said(out[i]),
               let j = shown[next..<max(next, end[i])].prefix(6).firstIndex(where: { said($0) == words }), !taken.contains(shown[j].id) {
                out[i].id = shown[j].id
                next = j + 1
            } else if taken.contains(out[i].id) {
                // Its own id went to an earlier row (rows shifted under it): never two rows with one id.
                out[i].id += "-\(i)"
            }
            taken.insert(out[i].id)
        }
        return out
    }
    #else
    public nonisolated static func keepingIDs(_ built: [TranscriptItem], from shown: [TranscriptItem]) -> [TranscriptItem] {
        func said(_ item: TranscriptItem) -> String? {
            switch item.kind {
            case .user(let t, _): return "u" + t.trimmingCharacters(in: .whitespacesAndNewlines)
            // A step that only thought goes by its reasoning's start (by its empty words every such
            // step said the same); the start only, as a step's reasoning can run to megabytes.
            case .assistant(_, let r, false) where item.isThinkingOnly: return "r" + StreamAssembler.normalized(String((r ?? "").prefix(600))).prefix(300)
            case .assistant(let t, _, let streaming): return streaming ? nil : "a" + t.trimmingCharacters(in: .whitespacesAndNewlines)
            case .tool(let act): return "t" + act.name
            default: return nil
            }
        }
        var out = built
        var next = 0
        var taken = Set<String>()
        for i in out.indices {
            if let words = said(out[i]),
               let j = shown[next...].prefix(6).firstIndex(where: { said($0) == words }), !taken.contains(shown[j].id) {
                out[i].id = shown[j].id
                next = j + 1
            } else if taken.contains(out[i].id) {
                // Its own id went to an earlier row (rows shifted under it): never two rows with one id.
                out[i].id += "-\(i)"
            }
            taken.insert(out[i].id)
        }
        return out
    }
    #endif

    /// Snapshots whose rows are being made off the main actor; events wait meanwhile.
    private var snapshotsBuilding = 0
    var isBuildingSnapshot: Bool { snapshotsBuilding > 0 }
    /// Events that arrived while a snapshot was being made, and when each came, handled after it
    /// in their order.
    private var heldEvents: [(event: GatewayEvent, at: Date)] = []
    /// How many of the held events came before the reply of the snapshot applied last. That
    /// snapshot shows them already: handled again on top of it, a tool call came twice and a
    /// reply's text doubled.
    private var heldShownBySnapshot = 0
    /// Cards the snapshot applied last left up without listing them, asked after it was asked
    /// for and before its reply came (`applyCards`): the turn's end among those events ends the
    /// ones up before it came (`settleLeftUpBySnapshot`).
    private var leftUpBySnapshot: Set<String> = []
    /// Snapshot replies in the order they came, and the newest one applied. Two can be in
    /// flight for one chat (a reconnect and the return to the app both re-read it); the older
    /// one finishing last must not put the thread back as it was.
    private var snapshotsAnswered = 0
    private var newestSnapshotApplied = 0
    /// The rows the last snapshot put in (or a REST page, or the cached copy of the chat). A row
    /// that appears while a snapshot is being made and is not one of these was added here (a
    /// message sent, its error): the snapshot was taken before it.
    private var fetchedRowIDs: Set<String> = []
    /// On Hermes's session authority, the input ids this chat's own prompts were sent under, so its own entry in a
    /// `session.info` pending list is never shown a second time (`showOthersPrompts`).
    private var sentInputIDs: Set<String> = []
    /// The admissions another client sent that this chat has shown, each with the id of its row. A transcript fetched
    /// again puts the stored message in that row's place; the admission stays here, so it is never shown twice.
    private var shownAdmissions: [String: String] = [:]
    /// Runs before each snapshot's rows are made, off the main actor; nil in the app. A test
    /// holds a build here to say what arrives while it runs.
    var beforeSnapshotRows: (@Sendable (JSONValue) async -> Void)?

    /// The rows of a snapshot's history, and the same rows under the ids of the rows shown that
    /// say the same thing (`keepingIDs`). Decoding and building a long chat's history took the
    /// main thread for seconds: a tester's app froze when it came back to a long turn and every
    /// open chat was re-read at once. Nothing here touches the chat, so it runs off the main actor.
    nonisolated static func snapshotRows(_ r: JSONValue, running: Bool, shown: [TranscriptItem], streamingID: String?) -> (built: [TranscriptItem], paired: [TranscriptItem]) {
        let history = (try? r["messages"]?.decode([TranscriptMessage].self)) ?? []
        // The gateway's transcript has no attachments; keep the ones this app sent (a photo in
        // the bubble vanished when the snapshot replaced the items).
        var keptAttachments: [String: [AttachmentPreview]] = [:]
        for it in shown { if case .user(let t, let a) = it.kind, !a.isEmpty { keptAttachments[t] = a } }
        // Replies already finished on screen stay replies while another turn starts.
        let settled = Set(shown.compactMap { item -> String? in
            if case .assistant(let t, _, false) = item.kind, !t.isEmpty { return StreamAssembler.normalized(t) }
            return nil
        })
        let built = TranscriptItem.fromHistory(history, running: running, settled: settled).map { item -> TranscriptItem in
            var item = item
            if case .user(let t, let a) = item.kind, a.isEmpty, let k = keptAttachments[t] { item.kind = .user(text: t, attachments: k) }
            return item
        }
        // The reply streaming now is put back under its own id; it is not history's.
        return (built, keepingIDs(built, from: shown.filter { $0.id != streamingID }))
    }

    /// A snapshot of the session from the gateway. Its rows are made off the main actor
    /// (`snapshotRows`); events that arrive meanwhile wait, and are handled after it in the
    /// order they came, as they were when the snapshot was applied the moment it arrived.
    /// `listedAt`: when the snapshot was asked for; nil takes it as read when its reply came.
    /// `attach`: the number of the attach it answers (`resumeFromGateway`). When a newer one has gone out, nothing of the
    /// chat changes: that's asked as the reply comes, and again once the rows are made.
    func apply(snapshot r: JSONValue, listedAt: Date? = nil, attach: Int? = nil) async {
        guard isNewest(attach) else { return }
        // The reply's ids are the chat's at once. Events are routed to a chat by its runtime id
        // (`GatewayRuntime.handle(event:)`): taken only after the rows were made, every event of
        // a turn already running went nowhere meanwhile, on a chat just opened (no id yet) or
        // one the gateway gave a new id, and a reply that finished then never ended here.
        if let rid = r["session_id"]?.stringValue, !rid.isEmpty { runtimeID = rid }
        if let sid = r["stored_session_id"]?.stringValue, !sid.isEmpty {
            // Asked for under one id, answered with another: both are this chat's.
            if sid != storedID { runtime.botChats.noteSame(storedID, sid, of: knownBot) }
            storedID = sid
        }
        runtime.noteAttachedID()
        // On Hermes's session authority, its execution, revision and this socket's subscription (#666).
        noteAttach(r)
        snapshotsAnswered += 1
        let order = snapshotsAnswered
        // Events held so far came before this reply: the snapshot shows them already.
        let heldBefore = heldEvents.count
        let answeredAt = Date()
        let listedAt = listedAt ?? answeredAt
        // Its list of open questions is still to come until it is applied (`listsAskedAt`).
        let asking = askingForList(at: listedAt)
        defer { listCame(asking) }
        let snapInfo = try? r["info"]?.decode(SessionLiveInfo.self)
        let running = r["running"]?.boolValue ?? snapInfo?.running ?? false
        let shown = items
        let streamingID = streamingItemID
        let beforeRows = beforeSnapshotRows
        let signpost = GatewayRuntime.signposter.beginInterval("snapshot")
        snapshotsBuilding += 1
        let rows = await Task.detached(priority: .userInitiated) {
            await beforeRows?(r)
            return Self.snapshotRows(r, running: running, shown: shown, streamingID: streamingID)
        }.value
        snapshotsBuilding -= 1
        // Left out when a newer snapshot was applied while this one's rows were made: that one
        // shows everything this one does, and more. And when a newer attach went out meanwhile; the events held here are
        // handled all the same.
        if order > newestSnapshotApplied, isNewest(attach) {
            newestSnapshotApplied = order
            heldShownBySnapshot = heldBefore
            // Rows added here while the rows were made (a message sent, its error): the
            // snapshot was taken before them, so they stay, after its rows. A snapshot or page
            // put in meanwhile is the gateway's, not this device's.
            let unchanged = items == shown
            let shownIDs = unchanged ? [] : Set(shown.map(\.id))
            let added = unchanged ? [] : items.filter { !shownIDs.contains($0.id) && !fetchedRowIDs.contains($0.id) }
            let addedIDs = Set(added.map(\.id))
            // The thread changed here while the rows were made: they are paired with the
            // thread as it is now, leaving out the rows that stay as they are.
            let paired = unchanged && streamingItemID == streamingID ? rows.paired
                : Self.keepingIDs(rows.built, from: items.filter { $0.id != streamingItemID && !addedIDs.contains($0.id) })
            apply(snapshot: r, info: snapInfo, rows: paired, listedAt: listedAt, answeredAt: answeredAt, added: added)
        }
        GatewayRuntime.signposter.endInterval("snapshot", signpost)
        if snapshotsBuilding == 0 {
            let held = heldEvents
            let shownBy = heldShownBySnapshot
            heldEvents = []
            heldShownBySnapshot = 0
            // Those the snapshot shows still do what it cannot show (`handleShownBySnapshot`).
            for h in held.prefix(shownBy) { handleShownBySnapshot(h.event, arrivedAt: h.at) }
            leftUpBySnapshot = []
            for h in held.dropFirst(shownBy) { handle(event: h.event) }
        }
    }

    /// `listedAt`: when the snapshot was asked for. `answeredAt`: when its reply came; a question
    /// asked since is newer than it. `added`: rows this device added after the reply, which go
    /// after the snapshot's.
    private func apply(snapshot r: JSONValue, info snapInfo: SessionLiveInfo?, rows: [TranscriptItem], listedAt: Date, answeredAt: Date, added: [TranscriptItem]) {
        info = snapInfo
        // The snapshot's own usage has the window when the chat's agent is resident: drawn now, before stats answers.
        if let u = snapInfo?.usage, (u.contextMax ?? 0) > 0 { usage = u }
        if let t = info?.title, !t.isEmpty { title = t }
        var keptAttachments: [String: [AttachmentPreview]] = [:]
        for it in items { if case .user(let t, let a) = it.kind, !a.isEmpty { keptAttachments[t] = a } }
        let shown = items
        items = rows
        toolIndex = [:]
        // A message sent here since is a turn the snapshot cannot know about yet.
        let sentSince = startedHere && added.contains { if case .user = $0.kind { return true }; return false }
        isRunning = (r["running"]?.boolValue ?? info?.running ?? false) || sentSince
        if !sentSince { awaitsTurn = false }
        if let inflight = r["inflight"], !inflight.isNull {
            let user = inflight["user"]?.stringValue ?? ""
            let lastUser = items.last(where: { if case .user = $0.kind { return true }; return false })
            let lastUserText: String? = lastUser.flatMap { if case .user(let t, _) = $0.kind { return t }; return nil }
            // Where this turn begins in `messages`: mid-turn the gateway has already flushed the
            // turn's tool and assistant rows while the prompt is still "inflight", so the prompt
            // goes in front of the first row stamped after the turn started (else after the last
            // reply), and the turn's rows sit under it instead of above it.
            let turnStart = r["turn_started_at"]?.doubleValue ?? 0
            let turnAt: Int = {
                if turnStart > 0, let i = items.firstIndex(where: { $0.timestamp.timeIntervalSince1970 >= turnStart - 1 }) { return i }
                if let la = items.lastIndex(where: { if case .assistant = $0.kind { return !$0.isThinkingOnly }; return false }) { return la + 1 }
                return items.count
            }()
            // The prompt is already among the messages only when the last user row is this
            // turn's own. The same words sent twice in a row are two prompts: going by the text
            // alone, the second never appeared on a device that was watching.
            let alreadyListed = Self.inflightPromptIsListed(prompt: user, lastUserText: lastUserText,
                                                            lastUserAt: lastUser?.timestamp.timeIntervalSince1970, turnStart: turnStart)
            if !user.isEmpty, !alreadyListed {
                // One id per turn: an earlier turn's prompt may still be shown under its own.
                var promptID = "inflight-user-\(Int(turnStart))"
                if items.contains(where: { $0.id == promptID }) { promptID += "-\(items.count)" }
                var prompt = TranscriptItem(id: promptID, kind: .user(text: user, attachments: keptAttachments[user] ?? []))
                if turnStart > 0 { prompt.timestamp = Date(timeIntervalSince1970: turnStart) }
                items.insert(prompt, at: turnAt)
            }
            let partial = inflight["assistant"]?.stringValue ?? ""
            let streaming = inflight["streaming"]?.boolValue ?? false
            if let err = inflight["error"]?.stringValue, !err.isEmpty {
                items.append(TranscriptItem(id: "inflight-error", kind: .error(text: err)))
            } else if streaming || !partial.isEmpty {
                // The partial may already be in `messages` as the last assistant row (a flushed
                // prefix): the streaming bubble takes that row's place instead of repeating it.
                if let idx = items.indices.last(where: { if case .assistant = items[$0].kind { return !items[$0].isThinkingOnly }; return false }),
                   idx > turnAt, case .assistant(let t, _, _) = items[idx].kind, !t.isEmpty, partial.hasPrefix(t) || t.hasPrefix(partial) {
                    items.remove(at: idx)
                }
                assembler.start()
                assembler.appendDelta(partial)
                // A reply already streaming here (a turn adopted from another device: its first
                // event made the row, then this snapshot arrived) keeps its row: under a new id
                // the thread's last row would be taken out and put back while it is pinned to it.
                let id = streamingItemID ?? "stream-\(UUID().uuidString)"
                streamingItemID = id
                items.append(TranscriptItem(id: id, kind: .assistant(text: partial, reasoning: nil, streaming: streaming)))
                if !streaming { finishStreaming(finalText: nil) }
            }
        }
        // No reply streams in this snapshot: the one this device was drawing is history's row
        // now. Its id kept, the next turn's text went into a row no longer there, and its end
        // added the answer a second time.
        if let id = streamingItemID, !items.contains(where: { $0.id == id }) { streamFlush?.cancel(); streamFlush = nil; streamingItemID = nil; assembler.reset() }
        if runtime.sessionAuthority { putPending(of: r, from: shown) }
        fetchedRowIDs = Set(items.map(\.id))
        noteGatewaysQueued(r["queued"]?["user"]?.stringValue ?? "")
        items += added
        applyCards(of: r, listedAt: listedAt, answeredAt: answeredAt)
        if isRunning {
            activity.start(for: self)
            // A card up before the activity was (one the snapshot brought, announced to no
            // activity yet, or one asked before the turn was known here): an activity started
            // now said "Thinking…" while the bot waited on it. Shown with no alert: the card was
            // announced when it came, and an activity taken over may have announced it already.
            if !cards.isEmpty { activity.showCards(for: self) }
        }
        saveTranscriptCache()
        Task { await pollPendingApprovals() }
    }

    /// The gateway's own waiting message, as a snapshot has it, stands ahead of those written here, which no snapshot lists:
    /// they stay (#993). One a snapshot named earlier goes once its words are in the thread as a message of the person's that
    /// came after it was put in: the bot has had it. Otherwise it stays, as a gateway that restarted may have lost it.
    private func noteGatewaysQueued(_ words: String) {
        func said(_ item: TranscriptItem) -> String? {
            if case .user(let text, _) = item.kind { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return nil
        }
        queue.removeAll { row in
            guard row.fromGateway, row.text != words else { return false }
            var since = items[...]
            if let last = row.gatewaysAfter {
                // In a thread that was shortened meanwhile nobody can tell what is new. Only its last message counts then, and not
                // with the marked one's own words: that can be the marked one.
                guard let from = items.firstIndex(where: { $0.id == last.id && said($0) == last.words }).map({ $0 + 1 })
                    ?? items.lastIndex(where: { said($0) != nil }).flatMap({ said(items[$0]) == last.words ? nil : $0 })
                else { return false }
                since = items[from...]
            }
            return since.contains { said($0) == row.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard !words.isEmpty, !queue.contains(where: { $0.fromGateway && $0.text == words }) else { return }
        var theirs = QueuedMessage(text: words)
        theirs.fromGateway = true
        if let last = items.last(where: { said($0) != nil }), let words = said(last) { theirs.gatewaysAfter = .init(id: last.id, words: words) }
        queue.insert(theirs, at: 0)
    }

    /// The cards a snapshot leaves: those it lists, and those that came since it was asked for.
    /// A card shown already stays as it was, announced once (put back each time a snapshot
    /// listed it, it buzzed or notified again and the gateway was told again that it arrived).
    /// One the snapshot no longer has goes with what was posted for it, and with the chat's call
    /// for attention when it was the last (`cardWent`).
    private func applyCards(of r: JSONValue, listedAt: Date, answeredAt: Date) {
        // Its questions, less those taken down here since it was asked for: the gateway reads
        // them at some point before it answers, so one answered here meanwhile may still be on
        // it (`removedHereAt`).
        var listed: [PendingCard] = []
        for o in r["open_requests"]?.arrayValue ?? [] {
            guard let id = o["id"]?.stringValue, let method = o["method"]?.stringValue, !listed.contains(where: { $0.id == id }),
                  !removedHere(id, since: listedAt), !removedHere(o["params"]?["request_id"]?.stringValue, since: listedAt) else { continue }
            listed.append(PendingCard(id: id, method: method, params: o["params"] ?? .object([:])))
        }
        if let pa = r["pending_approval"], !pa.isNull, let rid = pa["request_id"]?.stringValue,
           !listed.contains(where: { $0.approval?.requestId == rid }), !removedHere(rid, since: listedAt) {
            var params = pa.objectValue ?? [:]
            params["session_id"] = .string(runtimeID)
            listed.append(PendingCard(id: "queue-\(rid)", method: "approval", params: .object(params), viaApprovalRPC: true))
        }
        // Hermes's session authority lists its open prompts (approvals, questions) with the turn's execution (#665).
        if runtime.sessionAuthority {
            noteGeneration(r["execution_generation"]?.intValue)
            for prompt in r["prompts"]?.arrayValue ?? [] {
                guard let card = Self.promptCard(prompt, sessionID: runtimeID), !listed.contains(where: { $0.id == card.id }),
                      !removedHere(card.id, since: listedAt) else { continue }
                listed.append(card)
            }
        }
        // One question, under its own id or the approval queue's.
        func same(_ a: PendingCard, _ b: PendingCard) -> Bool {
            if a.id == b.id { return true }
            guard let rid = a.approval?.requestId else { return false }
            return rid == b.approval?.requestId
        }
        let before = cards
        // A question that came after the snapshot was asked for (an approval, a clarify, a
        // password) may be newer than its list, so it stays: the gateway reads its open
        // questions on the way to its reply, and one asked after that read comes before the
        // reply without being on it. Cleared, the bot waited out the question with nothing on
        // screen to answer it. One asked before the snapshot was, and not on it, is over.
        let kept = before.filter { card in (cardAsOf[card.id] ?? .distantPast) >= listedAt || listed.contains { same($0, card) } }
        let fresh = listed.filter { card in !before.contains { same($0, card) } }
        let dropped = before.filter { card in !kept.contains { $0.id == card.id } }
        // One approval kept under both ids (`areTwins`): the request's own stays, where the
        // first of the two was. The question is still open, so nothing is taken down for the
        // other.
        var shown: [PendingCard] = []
        for card in kept {
            guard let i = shown.firstIndex(where: { Self.areTwins($0, card) }) else { shown.append(card); continue }
            let (own, queued) = card.viaApprovalRPC ? (shown[i], card) : (card, shown[i])
            shown[i] = own
            carryOver(from: queued, to: own)
        }
        cards = shown + fresh
        for card in shown where listed.contains(where: { same($0, card) }) { cardAsOf[card.id] = max(cardAsOf[card.id] ?? .distantPast, answeredAt) }
        let now = Date()
        for card in fresh { cardShownAt[card.id] = now; cardAsOf[card.id] = answeredAt }
        cardShownAt = cardShownAt.filter { id, _ in cards.contains { $0.id == id } }
        cardAsOf = cardAsOf.filter { id, _ in cards.contains { $0.id == id } }
        // Up though the snapshot does not list them, asked before its reply came: a turn that
        // ended before the reply, its end held while the rows were made, ends those up before it
        // (`handleShownBySnapshot`). Left up, the chat said it needed you after the turn was over.
        leftUpBySnapshot = Set(cards.filter { card in
            (cardAsOf[card.id] ?? .distantPast) < answeredAt && !listed.contains { same($0, card) }
        }.map(\.id))
        // The gateway waits on these no more (answered on another device, withdrawn, the turn
        // over). Left as they were, the chat still said it needed you (the chat list, the tab,
        // the Dashboard, the widget, the watch) with nothing to answer, and the notification
        // still offered Approve. An older list still on its way does not put one back.
        for card in dropped {
            noteRemovedHere(card)
            runtime.cardNotifier?.cardSettled(card, chat: self)
            // Whoever waits on it here is let go with nothing sent (nil): should the gateway
            // still have the question after all, it stays open there and the next list brings
            // it back. Answered with nothing (`.null`), the gateway took it as answered: a
            // clarify as cancelled, a password as skipped, an approval as a deny.
            inlineAnswers.removeValue(forKey: card.id)?.resume(returning: nil)
        }
        if !dropped.isEmpty { cardWent() }
        for card in fresh { announce(card) }
    }

    /// The fallback the gateway offers for a missed approval frame: anything still waiting on
    /// this session becomes a card answered through `approval.respond`.
    public func pollPendingApprovals() async { _ = await readPendingApprovals() }

    /// The same, and whether the gateway gave its list.
    public func readPendingApprovals() async -> Bool {
        // The session authority's prompts come and go by event, and its list carries no execution to answer with.
        guard !runtime.sessionAuthority else { return true }
        let asked = Date()
        lastApprovalCheck = asked
        let asking = askingForList(at: asked)
        defer { listCame(asking) }
        guard let r = try? await rpc("approval.pending", ["session_id": .string(runtimeID)], timeout: 10) else { return false }
        // The gateway's own list of what still waits, when it sent one (an older gateway
        // answers with a single approval, which says nothing about the others).
        let waiting = r["approvals"]?.arrayValue ?? r["pending"]?.arrayValue
        if let waiting {
            // An approval this device still shows that the gateway no longer lists was answered
            // somewhere else (another device with the chat open, the dashboard, a terminal):
            // nothing tells the other clients, so the card stayed up here for good. A card
            // younger than the question is left alone: it may have arrived after the gateway
            // made its list.
            let open = Set(waiting.compactMap { $0["request_id"]?.stringValue })
            let held = cards.filter { $0.method == "approval" }.compactMap { $0.approval?.requestId }
            log.notice("approval.pending: gateway lists \(open.sorted().joined(separator: ","), privacy: .public); held \(held.joined(separator: ","), privacy: .public)")
            for card in cards where card.method == "approval" {
                guard let rid = card.approval?.requestId, !open.contains(rid),
                      let shown = cardShownAt[card.id], shown.addingTimeInterval(Self.cardGrace) < asked else { continue }
                settleElsewhere(card)
            }
        }
        let list = waiting ?? (r["request_id"] != nil ? [r] : [])
        for pa in list {
            guard let rid = pa["request_id"]?.stringValue, !cards.contains(where: { $0.approval?.requestId == rid }),
                  !removedHere(rid, since: asked) else { continue }
            var params = pa.objectValue ?? [:]
            params["session_id"] = .string(runtimeID)
            // Asked by the time the reply came (`cardAsOf`), not by `asked`: the list was read
            // after that, and a snapshot asked for in between may have been read before it.
            addCard(PendingCard(id: "queue-\(rid)", method: "approval", params: .object(params), viaApprovalRPC: true))
        }
        return true
    }

    public func loadUsage() async {
        // Taken only if no usage was written while it was asked for (a live tick is newer), and never a figure with no
        // window over one with a window.
        let asked = usageGeneration
        func take(_ u: Usage) {
            guard usageGeneration == asked else { return }
            if (u.contextMax ?? 0) <= 0, (usage?.contextMax ?? 0) > 0 { return }
            usage = u
        }
        if runtime.sessionAuthority {
            // Hermes's session authority doesn't serve session.usage: the counters come from session.stats, shown as its
            // own status bar shows them (#666). The live session.usage tick is the same on both wires.
            if let stats = try? await rpc("session.stats", ["session_id": .string(runtimeID)]) { take(Usage(stats: stats)) }
            return
        }
        if let u: Usage = try? (await rpc("session.usage", ["session_id": .string(runtimeID)])).decode() { take(u) }
    }

    public func contextBreakdown() async throws -> ContextBreakdown {
        try await rpc("session.context_breakdown", ["session_id": .string(runtimeID)]).decode()
    }

    /// Reads the usage again, then waits for a fresh context breakdown. The breakdown's error, if any: none when the
    /// gateway doesn't serve the breakdown, since there's nothing to fix.
    @discardableResult
    public func refreshUsageAndContext() async -> Error? {
        await loadUsage()
        guard asksForContextBreakdown else { return nil }
        return await breakdownRefresher.refresh()
    }

    /// Asks for a fresh context breakdown without waiting for it: the ring has a figure between turns, before any
    /// live usage arrives.
    func triggerContextBreakdown() {
        guard asksForContextBreakdown else { return }
        breakdownRefresher.trigger()
    }

    /// Only a chat the gateway knows has a breakdown to ask for: not a draft, and not one before its attach.
    private var asksForContextBreakdown: Bool { !isDraft && !runtimeID.isEmpty }

    // MARK: Sending

    /// What a send leaves with its caller.
    public enum SendLeft: Equatable, Sendable {
        /// A command's words for the reply bar.
        case prefill(String)
        /// The chat isn't attached: nothing was sent, and the words are still the caller's. This is why.
        case notSent(String)

        /// Either one's words, for a place with no reply bar.
        public var said: String {
            switch self { case .prefill(let s), .notSent(let s): return s }
        }
    }

    /// Words for the reply bar of the page that shows this chat, oldest first, until it takes them (#924).
    public var unsent: [UnsentWords] = []
    /// The banner of a message that couldn't go. Its words are in the reply bar again.
    public nonisolated static func notSentLine(_ why: String) -> String { "Your message wasn't sent. " + why }

    /// Sends text, queued behind a running turn. `voice` marks a spoken turn: the gateway then answers in short plain
    /// sentences, with the recent spoken exchange in mind. `takingFiles`: with the files that stand in the reply bar, for the
    /// bar itself and voice mode in its chat. Words from anywhere else (the Watch, a notification, Siri) leave those to the
    /// message they were staged for (#1008). `time`: how long those may still set out. Returns nil unless it leaves something.
    @discardableResult
    public func send(_ rawText: String, voice: VoiceTurn? = nil, takingFiles: Bool = false, within time: SendTime? = nil) async -> SendLeft? {
        sendsBegun += 1
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // The files in the bar are this message's from the tap on, and so is one still staging (#981): waited for before
        // anything is decided, so a message of only that file is not taken for an empty one.
        let mine = tapBegan(takingFiles: takingFiles)
        defer { tapEnded(mine) }
        await stagingSettled(for: mine)
        let hasFiles = tapHasFiles(mine)
        guard !text.isEmpty || hasFiles else { return nil }
        // A command isn't a message: it neither waits for one nor holds one up.
        let command = text.hasPrefix("/") && !hasFiles
        // On disk while it waits for a chat that's still opening, too (#988).
        if !command, isResuming || letGo { keep(text, of: mine, within: time) }
        if command { tapEnded(mine) } else { await tapsBefore(mine) }
        await awaitResume()
        HeldWords.drop(mine.uuidString)
        if closed { return .notSent(Self.closedLine) }
        if let e = resumeError { return .notSent(Self.notOpenedLine(e)) }
        // A chat the gateway let go is attached first (#988). The app's own commands don't need that.
        if command, !isAppsOwn(text) {
            if let why = await attachLetGo() { return .notSent(why) }
            if closed { return .notSent(Self.closedLine) }
        }
        if time?.isUp == true { return .notSent(Self.timeUpLine) }
        if letGo, !command { return await sendHeld(text, voice: voice, files: tapEnded(mine), within: time) }
        if !text.isEmpty { composerHistory.append(text) }
        if command { return (await dispatchSlash(text)).map { .prefill($0) } }
        let files = tapEnded(mine)
        // Behind a message on its way too, or it would overtake it (#981).
        if isRunning || setOut != nil {
            enqueue(text, voice: voice, files: files)
            return nil
        }
        setsOut(with: files)
        guard case .undone(let why) = await submit(text: text, queued: false, voice: voice, files: files) else { return nil }
        if composerHistory.last == text { composerHistory.removeLast() }
        return .notSent(why)
    }

    private nonisolated static let closedLine = "This chat was closed."

    /// Puts a message at the queue's end, with its files.
    private func enqueue(_ text: String, voice: VoiceTurn?, files: Set<String>, held: UUID? = nil) {
        var message = QueuedMessage(text: text, voice: voice)
        message.files = files
        if let held { message.id = held; message.held = true }
        queue.append(message)
    }

    // MARK: Which message has which file, and whose turn it is (#981)

    /// One tap on Send: the files it takes along, and the stagings under way then, whose files are its as well.
    private struct Tap {
        let id = UUID()
        var files: Set<String>
        var stagings: Set<Staging>
        /// Edit & resend's: it goes in place of the chat's last message, so it passes nothing that waits in the queue.
        var isEdit = false
    }

    private struct SetOut {
        /// What waited in the queue already when it set out. Not what is only held until the chat is attached (#988): that goes
        /// after this one, however it ends.
        var before: Set<UUID>
        /// It was its turn in the queue. Not so for one from the bar, or one that goes in place of another that didn't.
        var hadTheTurn = false
        /// A reply ended meanwhile, and the queue's next message was held back for this one.
        var queueIsDue = false
        /// The chat was attached again meanwhile (#988): what waits in the queue is due as well, unless this one is an edit whose
        /// old message was taken back. Then only what was held goes.
        var attachedAgain = false
        var tookBack = false
        /// Why what waits behind it doesn't go by itself, when it's not clear that only this one wasn't taken (`isAboutThatOne`).
        var holdsUp: String?
    }

    /// Whether it's clear that only the message or file that failed like this wasn't taken, so that what waits behind it may go.
    /// It is when the gateway says something about that one: it's wrong itself, or was sent before. Of a file the older gateway says
    /// so by number: missing, damaged, too big, or of a kind it doesn't take. It's also clear for a file this device can't read.
    /// After anything else the next one waits: it would meet the same refusal (the gateway stops, the chat isn't attached, the
    /// queue is full), or nobody knows what became of this one (no answer, a fault inside the gateway). "Not connected" says
    /// nothing either, also while the connection counts as open: a write that failed ends like that too.
    private nonisolated static func isAboutThatOne(_ error: Error, file: Bool = false) -> Bool {
        guard let answer = error as? RPCError else { return file && error is CocoaError }
        return ["invalid_params", "admission_conflict"].contains(answer.reason) || (file && (4015...4019).contains(answer.code))
    }

    /// Whether it's sure that the gateway didn't take a message that failed like this: it says so by a number, and by a reason if it gives one,
    /// that mean nothing else. 4001 and 4090 stand for several things, so without a reason they say nothing. With any other answer, or none, it may
    /// have it (#725).
    private nonisolated static func isRefused(_ error: Error) -> Bool {
        guard let answer = error as? RPCError, [4001, 4007, 4009, 4090, 4122, 5035, 5070, 5071, 5072, 5122].contains(answer.code) else { return false }
        guard let why = answer.data?["reason"]?.stringValue else { return ![4001, 4090].contains(answer.code) }
        return ["invalid_params", "not_found", "permission_denied", "profile_mismatch", "runtime_draining",
                "MAX_CONCURRENT_SESSIONS", "SESSION_COORDINATION_UNAVAILABLE", "SESSION_NOT_OWNED", "SESSION_OWNER_BUSY"].contains(why)
    }

    /// `why` for whoever sent a message that comes back. The newer gateway refuses with a bare code, which says nothing to a person:
    /// then it's what the app says for that code already, or that the chat isn't connected.
    private nonisolated static func inWords(_ why: String) -> String {
        guard !why.contains(" ") else { return why }
        return SessionMutation.message(for: HermesAPIError.http(status: 0, detail: why)) ?? SocketError.notConnected.localizedDescription
    }

    /// A tap on Send takes what stands in the bar. What is added after it is the next message's. Words that take no files
    /// wait their turn among the taps too.
    private func tapBegan(takingFiles: Bool = true, isEdit: Bool = false) -> UUID {
        let taken = taps.reduce(into: Set<Staging>()) { $0.formUnion($1.stagings) }
        var tap = takingFiles ? Tap(files: Set(stagedForNext.map(\.id)), stagings: stagings.subtracting(taken)) : Tap(files: [], stagings: [])
        tap.isEdit = isEdit
        taps.append(tap)
        if !tap.files.isEmpty { uploading.formUnion(tap.files) }
        return tap.id
    }

    private func tapHasFiles(_ id: UUID) -> Bool { taps.first { $0.id == id }?.files.isEmpty == false }

    /// Returns once no older tap waits any more: messages go in the order they were tapped.
    private func tapsBefore(_ id: UUID) async {
        while let first = taps.first, first.id != id, taps.contains(where: { $0.id == id }) {
            await withCheckedContinuation { tapWaiters.append($0) }
        }
    }

    /// The tap's wait is over. Its files are back in the bar, unless the caller gives them to a message at once.
    @discardableResult private func tapEnded(_ id: UUID) -> Set<String> {
        guard let i = taps.firstIndex(where: { $0.id == id }) else { return [] }
        let files = taps.remove(at: i).files
        if !files.isEmpty { uploading.subtract(files) }
        let waiting = tapWaiters
        tapWaiters = []
        for w in waiting { w.resume() }
        return files
    }

    /// A message is on its way with these files: said in the same turn as it's decided, before any wait. `before` is given
    /// for one that goes in place of another that didn't: what waited before that one, not all that waits now.
    private func setsOut(with files: Set<String>, before: Set<UUID>? = nil, hadTheTurn: Bool = false) {
        setOut = SetOut(before: before ?? waitingIDs, hadTheTurn: hadTheTurn)
        if !files.isEmpty { uploading.formUnion(files) }
    }

    /// What waits in the queue for a reply's end.
    private var waitingIDs: Set<UUID> { Set(queue.filter { !$0.held }.map(\.id)) }

    /// The message on its way has arrived, or it didn't go.
    private func setOutEnded() -> SetOut {
        defer { setOut = nil }
        return setOut ?? SetOut(before: waitingIDs)
    }

    /// After a message that didn't go: no reply's end comes to send what was queued behind it, so that goes now.
    /// - It was its turn in the queue: the turn is the next one's, so nothing passes an older one. If nothing was sent
    ///   behind it the queue rests, as each failed send would use up one more. A tap that still waits, for its file say,
    ///   was sent behind it too: it would pass the queue once it's ready. One with nothing left to send hands its turn on
    ///   in any case.
    /// - It came from the bar: the older ones wait on, unless a reply ended meanwhile. Then the turn is theirs.
    /// - The chat was attached again meanwhile: the older ones were due then, so they go now (#988).
    /// Nothing goes in a chat that isn't attached: what was only held for that is its sender's again.
    /// Nor when the one before may be at the gateway, or the next one would be refused as well (`holdsUp`). Sent then, it could go out
    /// ahead of the attach: the gateway refuses it there and the attach takes it off the screen, or takes it and shows it as
    /// waiting, and it goes twice. So it stays in the queue, and the next reply's end sends it.
    /// Which ones are older is handed on, so when the next one doesn't go either, the one behind that does.
    private func sendNext(after out: SetOut, hadNothingLeft: Bool = false) {
        guard !letGo else {
            if setOut == nil, attachAsked == nil { giveBackHeld(whyNotAttached ?? Self.closedAgainLine) }
            return
        }
        guard !closed, !isRunning, setOut == nil else { return }
        let attached = socketOpen && troubleSince == nil && gapReattach == nil
        if let why = out.holdsUp ?? (attached ? nil : SocketError.notConnected.localizedDescription) { return giveBackHeld(Self.inWords(why)) }
        if out.attachedAgain, !out.tookBack { return sendWhatWaited(before: out.before) }
        let behind = queue.firstIndex { !out.before.contains($0.id) && !$0.fromGateway }
        let sentBehind = behind != nil || taps.contains { !$0.isEdit }
        if out.queueIsDue || (out.hadTheTurn && (hadNothingLeft || sentBehind)) { drainQueue(before: out.before); return }
        if let behind { sendQueued(at: behind, before: out.before) }
    }

    // MARK: Edit & resend (#556)

    /// The message the composer holds to be edited (Edit & resend): its item id, nil when none. Only the chat's last
    /// message of the person's own can be (`lastResendableID`), since the gateway takes a chat back from its last user
    /// turn. It ends on Cancel, on a resend that went, on leaving the chat, and when a turn starts meanwhile (a reply from
    /// another device): not for the turn its own resend starts (`resending`).
    public private(set) var editingID: String?
    /// While `resend` runs: the turn it starts leaves the edit alone; `resend` ends it itself.
    public private(set) var resending = false

    /// The chat's last message of the person's own, when it can be edited and sent again: plain words, no attachments (a
    /// resend sends words only). A notice the gateway put in the person's seat (a background process reporting, another
    /// bot's message) standing last means none, since the gateway would take back from its own last user turn instead.
    public var lastResendableID: String? {
        guard let last = items.last(where: { if case .user = $0.kind { return true }; return false }),
              case .user(let text, let attachments) = last.kind, attachments.isEmpty,
              InjectedNote.parse(text) == nil, AgentMessage.parse(text) == nil else { return nil }
        return last.id
    }

    /// Starts editing `id` in the composer, if it's the chat's last message of the person's own and no reply runs.
    @discardableResult public func beginEdit(_ id: String) -> Bool {
        guard !isRunning, !runtime.undoUnsupported, id == lastResendableID else { return false }
        editingID = id
        return true
    }

    /// Ends the edit (Cancel, leaving the chat). Not while a resend is on its way: that ends it itself.
    public func cancelEdit() {
        guard !resending else { return }
        editingID = nil
    }

    /// How a resend ended. Only `sent` sent anything; every other case leaves the edited words to the composer.
    public enum ResendOutcome: Equatable, Sendable {
        case sent
        /// A reply was running, here or on the gateway (4009).
        case busy
        /// The message isn't the chat's last of the person's own any more.
        case notLast
        /// The gateway had nothing to take back (`removed` 0).
        case nothingRemoved
        /// The gateway doesn't know `session.undo`: Copy to message from now on.
        case unsupported
        /// The old message was taken back, but the chat couldn't be read again: the words stay to send as a new message.
        case reloadFailed(String)
        /// The old message was taken back and the chat read again, but the new words didn't go: they stay, to send as a new
        /// message.
        case sendFailed
        /// Anything else, in the gateway's words.
        case failed(String)

        /// What the person is told, or nil for a resend that went.
        public var message: String? {
            switch self {
            case .sent: return nil
            case .busy: return "A reply is running. Stop it, then send your edited message."
            case .notLast: return "Only your last message can be edited and sent again. Your words are still in the box."
            case .nothingRemoved: return "The gateway had no message to take back, so nothing was sent. Your words are still in the box."
            case .unsupported: return "This gateway can't take back a sent message. Your words are still in the box: send them as a new message."
            case .reloadFailed(let why): return "Your message was taken back, but the chat couldn't be read again (\(why)). Your words are still in the box: send them as a new message."
            case .sendFailed: return "Your message was taken back, but the new one didn't go. Your words are still in the box: send them as a new message."
            case .failed(let why): return "Your message couldn't be edited (\(why)). Nothing was sent; your words are still in the box."
            }
        }
    }

    /// Sends `rawText` in place of the message being edited (`editingID`): the gateway takes that turn and everything after
    /// it back (`session.undo`, said as a retry), the chat is read again so the old turn leaves as one change, then the
    /// words go as a new turn. Anything that stops it before the gateway took the turn back keeps the edit; once it did,
    /// the edit ends whatever follows, so a second Send never takes back the turn before it.
    public func resend(_ rawText: String) async -> ResendOutcome {
        sendsBegun += 1
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = editingID, !text.isEmpty else { return .failed("nothing to send") }
        // The files in the bar go along, as with a new message.
        let mine = tapBegan(isEdit: true)
        defer { tapEnded(mine) }
        await awaitResume()
        if closed { return .failed(Self.wasClosed) }
        if let e = resumeError { return .failed(e) }
        // Nor past a message on its way, or one tapped before this (#981).
        guard !isRunning, setOut == nil, taps.first?.id == mine else { return .busy }
        guard id == lastResendableID else { return .notLast }
        resending = true
        defer { resending = false }
        setsOut(with: [])
        if let stopped = await takeBack(id) {
            var out = setOutEnded()
            switch stopped {
            // That's about the edit alone.
            case .notLast, .nothingRemoved, .unsupported: break
            case .failed(let why), .reloadFailed(let why): out.holdsUp = why
            case .busy, .sendFailed, .sent: out.holdsUp = Self.turnFailureWords["session_busy", default: "session_busy"]
            }
            sendNext(after: out)
            return stopped
        }
        composerHistory.append(text)
        await stagingSettled(for: mine)
        let files = tapEnded(mine)
        if !files.isEmpty { uploading.formUnion(files) }
        switch await submit(text: text, queued: false, files: files) {
        case .went: return .sent
        case .refused: return .sendFailed
        case .undone(let why): return closed ? .sendFailed : .reloadFailed(why)
        }
    }

    /// `resend`'s first half: the gateway takes the edited message and what followed it back, and the chat is read again.
    /// Nil once that's done, otherwise how the resend ends.
    private func takeBack(_ id: String) async -> ResendOutcome? {
        // A chat the gateway let go is attached first (#988), and its thread may say something else by now.
        if letGo {
            let why = await attachLetGo()
            if closed { return .failed(Self.wasClosed) }
            if let why { return .failed(why) }
            guard !isRunning else { return .busy }
            guard id == lastResendableID else { return .notLast }
        }
        if runtime.sessionAuthority {
            if let stopped = await rewindForResend(id) { return stopped }
        } else {
            do {
                let r = try await rpc("session.undo", ["session_id": .string(runtimeID), "intent": "retry"])
                guard (r["removed"]?.intValue ?? 0) > 0 else { return .nothingRemoved }
            } catch let e as RPCError where e.code == RPCError.methodNotFound {
                runtime.undoUnsupported = true
                editingID = nil
                return .unsupported
            } catch let e as RPCError where e.code == 4009 {
                return .busy
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        editingID = nil
        setOut?.tookBack = true
        do { try await resumeFromGateway() } catch { return .reloadFailed(closed ? Self.wasClosed : error.localizedDescription) }
        return nil
    }

    /// Edit & resend's take-back on Hermes's session authority, which has no session.undo: a rewind to the edited
    /// message's row, which takes it and everything after it back (session.mutate, #666). A message sent from here has no
    /// row until the chat is read again, so it's read first; a chat that moved on meanwhile (its last message of the
    /// person's own isn't these words any more) is "not last". Nil once the gateway took the turn back, otherwise how
    /// the resend ends.
    private func rewindForResend(_ id: String) async -> ResendOutcome? {
        guard case .user(let words, _)? = items.first(where: { $0.id == id })?.kind else { return .notLast }
        var known = items.first(where: { $0.id == id })?.rowID
        if known == nil {
            do { try await resumeFromGateway() } catch { return .failed(closed ? Self.wasClosed : error.localizedDescription) }
            // Closed while it was read: its last message stays, as the new one wouldn't go.
            guard !closed else { return .failed(Self.wasClosed) }
            guard let last = lastOwnMessage(), Self.says(last, words) else { return .notLast }
            known = last.rowID
        }
        guard let row = known else { return .nothingRemoved }
        do {
            let r = try await mutate("rewind", ["target_message_id": .number(Double(row))], needsGeneration: true) { [unowned self] in
                // A fence moved: the chat is read again, and the rewind goes once more only if the message is still the last.
                try await self.resumeFromGateway()
                guard !self.closed else { throw ResendStop.closed }
                guard let last = self.lastOwnMessage(), Self.says(last, words), last.rowID == row else { throw ResendStop.notLast }
            }
            return (r["rewound_count"]?.intValue ?? 0) > 0 ? nil : .nothingRemoved
        } catch ResendStop.closed {
            return .failed(Self.wasClosed)
        } catch ResendStop.notLast {
            return .notLast
        } catch let e as RPCError where e.code == RPCError.methodNotFound {
            runtime.undoUnsupported = true
            editingID = nil
            return .unsupported
        } catch let e as RPCError where e.message == "session_busy" {
            return .busy
        } catch let e as RPCError where e.message == "invalid_params" && e.data?["field"]?.stringValue == "target_message_id" {
            return .nothingRemoved
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private enum ResendStop: Error { case notLast, closed }
    private nonisolated static let wasClosed = "the chat was closed"

    /// The chat's last message of the person's own that could be edited (`lastResendableID`'s item).
    private func lastOwnMessage() -> TranscriptItem? { lastResendableID.flatMap { last in items.first { $0.id == last } } }

    private nonisolated static func says(_ item: TranscriptItem, _ words: String) -> Bool {
        if case .user(let t, _) = item.kind { return t == words }
        return false
    }

    /// A turn's input id: a fresh uuid as lowercase hex, 32 characters (#682).
    nonisolated static func newInputID() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// How a message that had set out ended.
    private enum Submitted {
        case went
        /// The gateway didn't take it, or nothing was left to send. The thread says so.
        case refused
        /// Nothing of it was sent, and nothing of it is in the thread (#988): words and files are the person's again. This is
        /// why.
        case undone(String)
    }

    /// Sends the message that has set out (`setsOut`), with its files. When it doesn't go, what waits behind it is on its way
    /// then. `row`: the message from the queue that it is.
    @discardableResult private func submit(text: String, queued: Bool, voice: VoiceTurn? = nil, files own: Set<String> = [],
                                           from row: QueuedMessage? = nil) async -> Submitted {
        // Let go before its turn came: attached first (#988).
        if letGo, let why = await attachLetGo() { return undone(why, files: own, from: row) }
        // The chat was closed before this one's turn came. Once its upload has begun it goes.
        guard !closed else { return undone(Self.closedLine, files: own, from: row) }
        interruptCause = nil
        var authority = runtime.sessionAuthority
        let files = staged.filter { own.contains($0.id) }
        var up = await uploads(of: files, with: text, authority: authority)
        // The old wire keeps a picture or PDF in the live session it went to. If the chat has another live id by now, they went
        // with the old one: once more under the new one, so that the message doesn't go without them (#988). A message without
        // files waits for none of this. The same if the gateway is of the other kind by now, which keeps files another way.
        var again = false
        while !files.isEmpty, letGo || runtime.sessionAuthority != authority || (runtimeID != up.liveID && (!authority || up.lacksSome)) {
            if again { return undone(Self.movedLine, files: own, rows: up.rows, from: row) }
            if letGo, let why = await attachLetGo() { return undone(why, files: own, rows: up.rows, from: row) }
            // There the message itself names its pictures and files, whatever the live id. One that wasn't taken under the old id
            // goes up again there too.
            if authority, runtime.sessionAuthority, !up.lacksSome { break }
            authority = runtime.sessionAuthority
            again = true
            items.removeAll { up.rows.contains($0.id) }
            up = await uploads(of: files, with: text, authority: authority)
        }
        // The step in which it goes (#988): not any more once its sender's time is up, and from here its words aren't on disk.
        if let row {
            if isLate(row) { return undone(Self.timeUpLine, files: own, rows: up.rows, from: row) }
            HeldWords.drop(row.id.uuidString)
        }
        // Only these: one added while they uploaded is the next message's. A message without files changes neither.
        if !own.isEmpty {
            staged.removeAll { own.contains($0.id) }
            uploading.subtract(own)
        }
        // Asked after the last wait, for every way in: a queued message may have been edited down to nothing, and none of a
        // message's files may have been taken (each says so above). Nothing empty goes to the gateway.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !up.previews.isEmpty else {
            sendNext(after: setOutEnded(), hadNothingLeft: true)
            return .refused
        }
        // From here on `isRunning` holds the others back.
        var out = setOutEnded()
        messagesSent += 1
        let number = messagesSent
        let inputID = Self.newInputID(); items.append(TranscriptItem(id: inputID, kind: .user(text: text, attachments: up.previews)))
        startedHere = true
        isRunning = true
        statusLine = "Sending…"
        do {
            var params: [String: JSONValue] = ["session_id": .string(runtimeID), "text": .string(up.outgoing)]
            if queued { params["queued"] = true }
            voice?.apply(to: &params)
            // On Hermes's session authority each turn names itself (#682): it admits a prompt.submit only with a non-empty
            // submission_id or input_id (gateway/session_controls.py submission()). The id is made once per turn, here: a
            // new message, a queued one sent, a spoken turn and Edit & resend each get their own. The legacy handler
            // refuses a key its contract doesn't declare, and declares neither, so that wire's submit stays as it was.
            // Kept, so this chat knows its own prompt when the authority lists it to every viewer (`showOthersPrompts`).
            if runtime.sessionAuthority { sentInputIDs.insert(inputID); params["input_id"] = .string(inputID) }
            // The staged pictures, exactly as the authority's admission takes them, and never an empty list. Only that
            // wire stages one, so the legacy submit never carries the key.
            if let attachments = Self.submitAttachments(up.pictures).param { params["attachments"] = attachments }
            let r = try await rpc("prompt.submit", params)
            lastSubmitStatus = r["status"]?.stringValue
            // A legacy gateway answers "queued" when the message waits behind a running turn. Hermes's session authority
            // admits every message to its own queue and answers "queued" even when the turn starts at once (#682), so
            // there the turn's own events set the line.
            if lastSubmitStatus == "queued" && !runtime.sessionAuthority { statusLine = "Queued on the gateway" }
            // Behind a lost message nothing runs, and nothing would end it.
            if lostMessage == nil { activity.start(for: self) }
            runtime.pushRegistrar?.noteSend(session: storedID, runtime: runtime)
            // Its reply runs, and what was held waits for that one's end. Also when an error came before this answer: the gateway
            // mostly sends the end behind it, and a message that went in between would wait there with nobody to run it.
            if startedHere || (number == messagesSent && !letGo && setOut == nil) { holdEnds() }
            return .went
        } catch {
            items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: error.localizedDescription)))
            // Left while its message was at the gateway, this one shows nothing any more: the words go to the bot's open chat (#725).
            if let stayed, !stayed.closed {
                var line = Self.isRefused(error) ? Self.notSentLine(Self.inWords(error.localizedDescription)) : "Your message may not have been sent. Check the chat before you send it again."
                if !files.isEmpty { line += (line.hasSuffix(".") ? "" : ".") + " You'll need to add its files again." }
                runtime.wordsCameBack?(text, stayed, line)
            }
            // A reply can end before this answer comes. The one that runs now is the next message's then, or another
            // device's, and its end sends what waits.
            guard number == messagesSent else { return .refused }
            if startedHere {
                startedHere = false
                isRunning = false
                statusLine = nil
            }
            if !Self.isAboutThatOne(error) { out.holdsUp = error.localizedDescription }
            sendNext(after: out)
            return .refused
        }
    }

    /// A message that had set out isn't sent after all: its files are out of the way again, and so are its words. Whoever waits
    /// to hear of it gets both back, and what waits behind it has its turn. With nobody waiting it stands in the queue again,
    /// and the line above the box says why.
    private func undone(_ why: String, files own: Set<String>, rows: [String] = [], from row: QueuedMessage?) -> Submitted {
        if !rows.isEmpty { items.removeAll { rows.contains($0.id) } }
        if !own.isEmpty { uploading.subtract(own) }
        let out = setOutEnded()
        if let row, !closed {
            guard let sent = heldSends[row.id], sent.words == row.text else {
                heard(row.id)
                queue.insert(row, at: queue.firstIndex { !$0.fromGateway } ?? queue.endIndex)
                banner = Self.notSentLine(why)
                // Nothing passes it: what was held behind it is its sender's again, and the rest waits.
                giveBackHeld(why)
                return .undone(why)
            }
        }
        if let row { heard(row.id, why) }
        sendNext(after: out)
        return .undone(why)
    }

    /// What a message's files came to at the gateway, under one live id.
    private struct Uploads {
        let liveID: String
        /// The words, with a line for each file that is named in them.
        var outgoing: String
        /// The files the gateway took.
        var previews: [AttachmentPreview] = []
        /// Pictures Hermes's session authority staged for this turn: they go with the submit, not in its text.
        var pictures: [StagedPicture] = []
        /// The rows of the files that weren't taken.
        var rows: [String] = []
        /// The chat moved on before all had their turn.
        var stopped = false
        var lacksSome: Bool { stopped || !rows.isEmpty }
    }

    private func uploads(of files: [AttachmentPreview], with text: String, authority: Bool) async -> Uploads {
        var up = Uploads(liveID: runtimeID, outgoing: text)
        func notTaken(_ words: String) {
            let row = TranscriptItem(id: UUID().uuidString, kind: .error(text: words))
            items.append(row)
            up.rows.append(row.id)
        }
        for a in files {
            // The rest would go to a live id that's over, or go twice. The next pass takes them all.
            if letGo || runtimeID != up.liveID || runtime.sessionAuthority != authority { up.stopped = true; break }
            // That authority takes at most ten pictures a message: the rest aren't sent, and each says so.
            if authority, a.kind == .image, up.pictures.count >= Self.picturesPerMessage {
                notTaken(Self.pictureLimitWords(name: a.name))
                continue
            }
            do {
                switch try await upload(a, to: up.liveID, authority: authority) {
                case .nothing: break
                case .ref(let ref): up.outgoing += (up.outgoing.isEmpty ? "" : "\n") + ref
                case .picture(let p): up.pictures.append(p)
                }
                up.previews.append(a)
            } catch {
                if !Self.isAboutThatOne(error, file: true) { setOut?.holdsUp = error.localizedDescription }
                // One the gateway refused says so here, in its own words: a PDF's file.attach on the authority as well. That
                // PDF went as a file, so its row is a file's: the PDF tool's words are the legacy pdf.attach's.
                notTaken(Self.attachmentFailure(name: a.name, kind: authority && a.kind == .pdf ? .file : a.kind, error: error))
            }
        }
        return up
    }

    /// Uploads one staged attachment through the gateway and returns the text reference to append (for files).
    /// The error row for an attachment the gateway did not take. A gateway missing the tool it
    /// reads a kind of file with says so in its own words ("pdftoppm not installed
    /// (poppler-utils package required)"), which read as the app being broken ("attachments
    /// seem to be broken", a tester on 1.4 (8)); those are put in plain words, with what still
    /// works. Anything else is quoted as it came.
    nonisolated static func attachmentFailure(name: String, kind: AttachmentPreview.Kind, error: Error) -> String {
        let why = error.localizedDescription
        let lower = why.lowercased()
        let missingTool = lower.contains("not installed") || lower.contains("package required") || lower.contains("no such file")
            || lower.contains("command not found") || lower.contains("not found: ")
        guard missingTool else { return "Attachment \(name) failed: \(why)" }
        switch kind {
        case .pdf:
            return "Attachment \(name) was not taken: the gateway is missing the tool it reads PDFs with (the poppler-utils package). Pictures and text files still go through. The gateway said: \(why)"
        case .image:
            return "Attachment \(name) was not taken: the gateway is missing a tool it needs for pictures. The gateway said: \(why)"
        case .audio, .video, .file:
            return "Attachment \(name) was not taken: the gateway is missing a tool it needs for this kind of file. The gateway said: \(why)"
        }
    }

    /// A picture Hermes's session authority has staged for the next turn (`image.attach_bytes`): the turn gets it only
    /// through `prompt.submit`'s `attachments`, by the path and mime the gateway answered.
    struct StagedPicture: Equatable, Sendable {
        var path: String
        var mime: String
    }

    /// Hermes's session authority admits at most ten pictures with one message (`_ATTACHMENT_LIMIT`), of these four
    /// types (`_ATTACHMENT_MIMES`, the ones `image.attach_bytes` sniffs).
    nonisolated static let picturesPerMessage = 10
    nonisolated static let stagedPictureMimes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// The error row for a picture past that limit.
    nonisolated static func pictureLimitWords(name: String) -> String {
        "Attachment \(name) was not sent: a message takes at most \(picturesPerMessage) pictures."
    }

    /// `prompt.submit`'s `attachments` for a message's staged pictures: each exactly its path and mime, in order; nil
    /// with none, since the gateway refuses an empty list. `over` is the indexes past the gateway's limit.
    nonisolated static func submitAttachments(_ pictures: [StagedPicture]) -> (param: JSONValue?, over: [Int]) {
        let sent = pictures.prefix(picturesPerMessage)
        guard !sent.isEmpty else { return (nil, []) }
        return (.array(sent.map { .object(["path": .string($0.path), "mime": .string($0.mime)]) }), Array(sent.count..<pictures.count))
    }

    /// What one upload leaves for its message: nothing more (the legacy wire keeps a picture or PDF in the session
    /// itself), a reference to append to its text (a file, and a PDF on the session authority), or a picture the
    /// authority staged for the turn.
    private enum Uploaded { case nothing, ref(String), picture(StagedPicture) }

    private func upload(_ a: AttachmentPreview, to liveID: String, authority: Bool) async throws -> Uploaded {
        guard let url = a.localURL else { throw CocoaError(.fileNoSuchFile) }
        let kind = a.kind
        let name = a.name

        enum UploadPayload: Sendable {
            case imageOrPdf(b64: String, filename: String, isImage: Bool)
            case file(dataUrl: String, filename: String)
        }

        let payload = try await Task.detached(priority: .userInitiated, operation: { () -> UploadPayload in
            let data = try Data(contentsOf: url)
            let b64 = data.base64EncodedString()
            switch kind {
            case .image:
                return .imageOrPdf(b64: b64, filename: name, isImage: true)
            case .pdf:
                // Hermes's session authority has no pdf.attach (it answers "session not found" there): a PDF goes as a
                // file, by its own file.attach, and the agent reads it with its file tools.
                if authority { return .file(dataUrl: "data:application/pdf;base64,\(b64)", filename: name) }
                return .imageOrPdf(b64: b64, filename: name, isImage: false)
            case .audio, .video, .file:
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                return .file(dataUrl: "data:\(mime);base64,\(b64)", filename: name)
            }
        }).value

        switch payload {
        case .imageOrPdf(let b64, let filename, let isImage):
            let method = isImage ? "image.attach_bytes" : "pdf.attach"
            let r = try await rpc(method, ["session_id": .string(liveID), "content_base64": .string(b64), "filename": .string(filename)])
            // On the session authority attach_bytes only stages the picture, and answers its path with a mime; the turn
            // gets it only through the submit's attachments. The legacy wire's answer has no mime: it queued the picture
            // in the session, as before.
            if isImage, authority, let path = r["path"]?.stringValue, !path.isEmpty,
               let mime = r["mime"]?.stringValue, Self.stagedPictureMimes.contains(mime) {
                return .picture(StagedPicture(path: path, mime: mime))
            }
            return .nothing
        case .file(let dataUrl, let filename):
            let r = try await rpc("file.attach", ["session_id": .string(liveID), "data_url": .string(dataUrl), "name": .string(filename)])
            return r["ref_text"]?.stringValue.map(Uploaded.ref) ?? .nothing
        }
    }

    /// Set by the app: turns an image the gateway cannot take (HEIC from the photo library, say)
    /// into one it can, returning the new bytes and file name. Nil leaves the image as it is.
    nonisolated(unsafe) public static var imageTranscoder: (@Sendable (Data, String) -> (Data, String)?)?

    /// `outer`: the staging this file comes out of, when one began before its bytes were in hand.
    public func stageAttachment(data: Data, name: String, kind: AttachmentPreview.Kind, within outer: Staging? = nil) {
        if data.count > 512 * 1024 {
            // Counted now, not when the task gets to run: a send right after this waits for it.
            let staging = stagingBegan(within: outer)
            Task { [weak self] in
                await self?.stageOffMain(data: data, name: name, kind: kind, staging: staging)
                self?.stagingEnded(staging)
            }
            return
        }

        var data = data, name = name
        if kind == .image, let t = Self.imageTranscoder?(data, name) { data = t.0; name = t.1 }
        let dir = runtime.scratchDirectory.appendingPathComponent("staged-\(runtimeID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(UUID().uuidString + "-" + name)
        do {
            try data.write(to: url)
            stage(AttachmentPreview(id: url.lastPathComponent, name: name, serverPath: nil, kind: kind, localURL: url, byteCount: data.count), of: outer)
        } catch {
            banner = "Could not stage \(name): \(error.localizedDescription)"
        }
    }

    /// Asynchronous staging for large payloads off @MainActor. A send made meanwhile waits for it.
    public func stageAttachmentAsync(data: Data, name: String, kind: AttachmentPreview.Kind, within outer: Staging? = nil) async {
        let staging = stagingBegan(within: outer)
        await stageOffMain(data: data, name: name, kind: kind, staging: staging)
        stagingEnded(staging)
    }

    /// One staging under way. Which one matters (#981): under way at a tap on Send, its files are that message's; begun
    /// after it, the next one's.
    public struct Staging: Hashable, Sendable {
        private let id = UUID()
        fileprivate init() {}
    }

    /// A staging that starts before its bytes are in hand (a drop, a file being read, photos loading): counted from
    /// now, so a send made meanwhile waits for it. Each `stagingBegan` is matched by one `stagingEnded`, when the
    /// file is staged or given up. One `within` another is the same message's.
    @discardableResult public func stagingBegan(within outer: Staging? = nil) -> Staging {
        let staging = Staging()
        stagings.insert(staging)
        if let i = tapIndex(of: outer) { taps[i].stagings.insert(staging) }
        return staging
    }

    public func stagingEnded(_ staging: Staging) { stagings.remove(staging) }

    /// The tap on Send this staging's files go with.
    private func tapIndex(of staging: Staging?) -> Int? {
        staging.flatMap { s in taps.firstIndex { $0.stagings.contains(s) } }
    }

    private func stage(_ file: AttachmentPreview, of staging: Staging?) {
        if let i = tapIndex(of: staging) {
            taps[i].files.insert(file.id)
            uploading.insert(file.id)
        }
        staged.append(file)
    }

    /// Returns once none of the tap's stagings (with no tap, none at all) is under way, or after `seconds` at most: a
    /// staging that never ends (a drop whose provider never answers) holds one message up for that long, never every
    /// message after it, since what is still counted then is given up. A file that comes of it later is the next message's.
    func stagingSettled(for tap: UUID? = nil, upTo seconds: Double = 60) async {
        func waitedFor() -> Set<Staging> { tap == nil ? stagings : taps.first { $0.id == tap }?.stagings ?? [] }
        let deadline = Date().addingTimeInterval(seconds)
        // Slept in a task of its own: in one that's canceled a sleep ends at once, and this would spin without letting the
        // staging finish.
        while !stagings.isDisjoint(with: waitedFor()), Date() < deadline { await Task { try? await Task.sleep(for: .milliseconds(50)) }.value }
        let over = waitedFor()
        stagings.subtract(over)
        for i in taps.indices { taps[i].stagings.subtract(over) }
    }

    private func stageOffMain(data: Data, name: String, kind: AttachmentPreview.Kind, staging: Staging) async {
        let dir = runtime.scratchDirectory.appendingPathComponent("staged-\(runtimeID)", isDirectory: true)
        let transcoder = Self.imageTranscoder
        let result: Result<AttachmentPreview, Error> = await Task.detached(priority: .userInitiated) {
            var data = data, name = name
            if kind == .image, let t = transcoder?(data, name) { data = t.0; name = t.1 }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(UUID().uuidString + "-" + name)
                try data.write(to: url)
                return .success(AttachmentPreview(id: url.lastPathComponent, name: name, serverPath: nil, kind: kind, localURL: url, byteCount: data.count))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let preview):
            stage(preview, of: staging)
        case .failure(let error):
            banner = "Could not stage \(name): \(error.localizedDescription)"
        }
    }

    /// Takes a file out of the bar. One that belongs to a message already, on its way or queued, stays with it (#981).
    public func removeStaged(_ id: String) {
        guard stagedForNext.contains(where: { $0.id == id }) else { return }
        if let a = staged.first(where: { $0.id == id }), let u = a.localURL { try? FileManager.default.removeItem(at: u) }
        staged.removeAll { $0.id == id }
    }

    /// Stop: the running turn interrupted. On Hermes's session authority a Stop names the turn by its execution, as a
    /// steer does: without it, or with an older one, the gateway refuses it (`stale_generation`) and the turn runs on
    /// (#683). A Stop the gateway doesn't take is said in the banner, on either wire, not dropped, and its words are given
    /// back, for a Stop made elsewhere (the Watch's, through this iPhone) to be answered with them (#684); nil for a Stop
    /// taken or one whose call was cancelled. A Stop taken, or the turn's end, clears an earlier Stop's refusal from the
    /// banner, and only that.
    @discardableResult
    public func stop() async -> String? {
        streamFlush?.cancel(); streamFlush = nil
        interruptCause = .stopped
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        if runtime.sessionAuthority, let generation = executionGeneration { params["execution_generation"] = .number(Double(generation)) }
        do {
            _ = try await rpc("session.interrupt", params)
        } catch {
            // A Stop whose call was cancelled may have reached the gateway: nothing is said, and the cause stays.
            guard !(error is CancellationError) else { return nil }
            interruptCause = nil
            let words = stopRefusal(error)
            banner = words
            stopRefusalShown = words
            return words
        }
        // "Couldn't be stopped" stayed on screen after a later Stop had stopped the reply (#684).
        clearStopRefusal()
        return nil
    }

    /// A refused Stop's words gone from the banner, once a Stop is taken or the turn has ended (#684). Only those: another
    /// banner put up since has other words, and stays.
    private func clearStopRefusal() {
        if let shown = stopRefusalShown, banner == shown { banner = nil }
        stopRefusalShown = nil
    }

    /// What a refused Stop says, in plain words (#683). The authority's stale_generation means the reply moved on (a newer
    /// execution) between what the chat knew and the tap: pressing Stop again names the newer one. A reason in words is
    /// quoted; a bare code (permission_denied, not_found) isn't, and goes to the log.
    private func stopRefusal(_ error: Error) -> String {
        let reason = (error as? RPCError)?.message ?? error.localizedDescription
        if reason == "stale_generation" { return "The reply couldn't be stopped. Try Stop again." }
        if reason.range(of: "^[a-z0-9_]*$", options: .regularExpression) != nil {
            log.notice("session.interrupt refused: \(reason, privacy: .public)")
            return "The reply couldn't be stopped."
        }
        return "The reply couldn't be stopped: \(reason)"
    }

    /// The composer's Steer now: `text` into the running turn. Gives back the words for the composer to put back, as a
    /// failed send does: the text itself when the steer failed (said in the banner), and when no turn took it (the
    /// gateway's "rejected": the turn had ended) whatever sending it as the next message gives back, or the text if that
    /// couldn't go (said in the banner too).
    @discardableResult
    public func steer(_ text: String) async -> String? {
        sendsBegun += 1
        do {
            guard try await steerSending(text) == "rejected" else { return nil }
            return await sendRefusedSteer(text)
        } catch let e as RPCError where runtime.sessionAuthority && e.reason == "stale_generation" {
            // The turn ended between the tap and the call (#666): the words go as the next message. The reason is read as
            // `setModel` reads its own (#811).
            return await sendRefusedSteer(text)
        } catch {
            banner = error.localizedDescription
            return text
        }
    }
    private func sendRefusedSteer(_ text: String) async -> String? {
        switch await send(text) {
        case nil: return nil
        case .prefill(let words)?: return words
        case .notSent(let why)?:
            banner = Self.notSentLine(why)
            return text
        }
    }

    /// A queued message sent into the running turn (#546), as the composer's Steer now sends one. It leaves the queue
    /// first, so the turn's end (`drainQueue`) can't send it as well. One the gateway doesn't take ("rejected": its turn
    /// had ended) goes back where it was and is the next message. A steer that fails goes back too: still queued, said,
    /// while the turn runs; sent as the next message if the turn ended while the steer was out.
    /// Answers the words to say to VoiceOver (#811): the Steer's row went away with the focused button while it was out, so
    /// a refusal (`steerRefusedNote`) or a failure (the banner's words) is said; nil when the Steer was taken or nothing
    /// changed.
    @discardableResult
    public func steerQueued(_ id: UUID) async -> String? {
        // A steer is words only: a message with files waits its turn (#981).
        guard isRunning, let i = queue.firstIndex(where: { $0.id == id }), queue[i].files.isEmpty else { return nil }
        var message = queue.remove(at: i)
        // Its sender waits no more: from here on it's the reply's, or a queued message like any other (#988).
        message.held = false
        heard(id)
        do {
            guard try await steerSending(message.text) == "rejected" else { return nil }
            return putBackRefused(message, at: i)
        } catch let e as RPCError where runtime.sessionAuthority && e.reason == "stale_generation" {
            // The turn ended between the tap and the call (#666), or the reply this client still shows had ended without
            // it hearing: the words wait their turn in the queue. The reason is read as `setModel` reads its own, so a
            // gateway that words the message differently is still heard.
            return putBackRefused(message, at: i)
        } catch {
            // An earlier refusal's note is out of date: the failure is the banner's, and said.
            var back = message
            back.note = nil
            queue.insert(back, at: min(i, queue.count))
            if isRunning { banner = error.localizedDescription; return error.localizedDescription }
            drainQueue()
            return nil
        }
    }

    /// What a queued message's row says when the running reply didn't take a Steer on it (#811): it stays queued, and the
    /// queue goes on as it always has. It promises no time: a reply whose end never reaches this chat sends nothing.
    nonisolated public static let steerRefusedNote = "Couldn't steer. It's still queued."

    /// A Steer the gateway refused ("rejected", `stale_generation`): the message goes back where it was. While the reply
    /// still runs here its row says so (`steerRefusedNote`); once the reply has ended it has no note and goes now, as the
    /// next message (`drainQueue`, as before).
    private func putBackRefused(_ message: QueuedMessage, at i: Int) -> String? {
        var back = message
        back.note = isRunning ? Self.steerRefusedNote : nil
        queue.insert(back, at: min(i, queue.count))
        if !isRunning { drainQueue() }
        return back.note
    }

    /// #811: once no reply runs, a refused Steer's note is out of date: it was about that reply.
    private func clearSteerNotes() {
        if queue.contains(where: { $0.note != nil }) { queue = queue.map { var m = $0; m.note = nil; return m } }
    }

    /// #811: whether the words a Steer answered (`steerQueued`) still say what the chat shows, a moment later: that message
    /// still queued with that note, or that failure still the banner. A reply's end meanwhile clears the note and may have
    /// sent the message, so VoiceOver is told only while this holds.
    public func steerWordsStillShown(_ words: String, for id: UUID) -> Bool {
        queue.contains { $0.id == id && $0.note == words } || banner == words
    }

    /// session.steer, and the gateway's answer: "queued" when the running turn takes the words (they go in after its
    /// current tool calls), "rejected" when no turn takes them, for the client to send as its next prompt. A steer row
    /// only for words a turn took.
    ///
    /// On Hermes's session authority (#666) a steer names the running turn by its execution, and a plain "rejected" may
    /// have reached the bot (one whose acknowledgement came late): only one no agent saw (`delivered: false`) is
    /// "rejected" here, to be sent again. The other is "unsure": not sent again, and said in the chat.
    private func steerSending(_ text: String) async throws -> String {
        var params: [String: JSONValue] = ["session_id": .string(runtimeID), "text": .string(text)]
        if runtime.sessionAuthority {
            guard let generation = executionGeneration else {
                throw RPCError(code: 4001, message: "stale_generation", data: ["reason": "stale_generation"])
            }
            params["execution_generation"] = .number(Double(generation))
        }
        let r = try await rpc("session.steer", params)
        if r["voice_stopped"]?.boolValue == true { return "stopped" }
        var status = r["status"]?.stringValue ?? "queued"
        if runtime.sessionAuthority, status == "rejected", r["delivered"]?.boolValue != false {
            status = "unsure"
            items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: Self.steerUnsureLine, symbol: "questionmark.circle")))
        } else if status != "rejected" {
            items.append(TranscriptItem(id: UUID().uuidString, kind: .steer(text: text, status: status)))
        }
        return status
    }

    nonisolated static let steerUnsureLine = "This may not have reached the bot. It was sent as the turn ended."

    /// Its files are the next message's again, in the bar (`barFiles`).
    public func removeQueued(_ id: UUID) {
        queue.removeAll { $0.id == id }
        heard(id)
    }
    /// An edited message's row loses a refused Steer's note (#811): the words it was about are gone.
    /// Kept as Send keeps words: without the spaces around them.
    public func updateQueued(_ id: UUID, text: String) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[i].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        queue[i].note = nil
        if heldSends[id] != nil { keep(queue[i].text, of: id, within: nil) }
    }

    /// Voice mode is on for this chat with this state line (nil: it ended); the platform's turn
    /// surface shows it.
    public func noteVoiceMode(_ line: String?) { activity.voiceMode(for: self, line: line) }

    private func drainQueue(before: Set<UUID>? = nil) {
        // Nor under the live id of a chat the gateway let go (#988): what waits goes once it's attached (`attachedAgain`).
        guard !closed, !letGo, !isRunning, !queue.isEmpty else { return }
        // Not past a message on its way (#981): its own reply's end sends the next, or its failure does (`sendNext`).
        guard setOut == nil else { setOut?.queueIsDue = true; return }
        sendQueued(at: 0, before: before, hadTheTurn: true)
    }

    private func sendQueued(at i: Int, before: Set<UUID>? = nil, hadTheTurn: Bool = false) {
        let next = queue.remove(at: i)
        // On its way before the task gets to run: nothing sent meanwhile passes it, or takes its files.
        setsOut(with: next.files, before: before, hadTheTurn: hadTheTurn)
        // One that was only held goes as a new message does, and its sender hears how it went.
        Task {
            await submit(text: next.text, queued: !next.held, voice: next.voice, files: next.files, from: next)
            heard(next.id)
        }
    }

    // MARK: Slash commands

    /// The last catalog fetched for this chat (the composer asks for it); tells which commands a
    /// phone may run.
    public private(set) var catalogCache: CommandsCatalog?

    public func commandsCatalog() async -> CommandsCatalog? {
        // A draft has no session: the catalog is the gateway's own, asked for without one.
        let c: CommandsCatalog? = try? (await rpc("commands.catalog", runtimeID.isEmpty ? [:] : ["session_id": .string(runtimeID)])).decode()
        if let c { catalogCache = c }
        return c
    }

    private func systemLine(_ text: String, symbol: String = "terminal") {
        items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: text, symbol: symbol)))
    }

    /// The commands `dispatchSlash` runs itself, by name, and whether one runs as it is (true)
    /// or wants what follows it (false). The composer's chooser lists these even when the
    /// gateway marks them for another surface (/approve is "messaging" there, /model is kept out
    /// of its desktop menu for a picker of its own), and runs the bare ones on a pick.
    nonisolated public static let localCommands: [String: Bool] = [
        "approve": true, "deny": true, "stop": true, "new": true, "reset": true, "clear": true,
        "help": true, "commands": true,
        "title": false, "rename": false, "model": false, "reasoning": false, "effort": false,
    ]

    /// The model for this chat, from a typed `/model name` or the composer's model chooser:
    /// the session-scoped switch, then a line in the thread saying so (or what went wrong).
    public func switchModel(provider: String?, model: String) async {
        if isDraft { pendingModel = ModelPick(provider: provider, model: model); return }
        do {
            try await setModel(provider: provider, model: model)
            // The gateway asks first: the line waits for the person's answer and says what came of it.
            if let asked = pendingModelConfirmation {
                if await modelConfirmationAnswer(asked) { systemLine("Model set to \(asked.model)", symbol: "cpu") } else { noteModelKept() }
                return
            }
            systemLine("Model set to \(model)", symbol: "cpu")
        }
        catch { items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "/model: \(error.localizedDescription)"))) }
    }

    /// A pick the gateway asked about wasn't used (cancelled, refused, or dropped): the thread says which model stays.
    public func noteModelKept() {
        systemLine("Model unchanged: \(modelName)", symbol: "cpu")
    }

    /// Local refusal line for a slash command that the gateway marks off-limits on this surface
    /// (`desktop` or `desktop_subcommands`), or nil when the command may run in the app.
    nonisolated public static func localRefusalReason(name: String, arg: String?, meta: CommandsCatalog.Meta?) -> String? {
        guard let meta else { return nil }
        if let why = meta.desktop, why != "hidden" {
            let reason: String
            switch why {
            case "terminal": reason = "it needs the terminal"
            case "settings": reason = "use Settings instead"
            case "composer-voice": reason = "use the mic button instead"
            case "messaging": reason = "it belongs to the messaging setup"
            default: reason = "it is not available in the app"
            }
            return "/\(name): \(reason)."
        }
        if let allowed = meta.desktopSubcommands {
            let sub = arg?.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() }
            let allowedSet = Set(allowed.map { $0.lowercased() })
            if let sub, allowedSet.contains(sub) { return nil }
            let label = sub.map { "/\(name) \($0)" } ?? "/\(name)"
            return "\(label): it needs the terminal."
        }
        return nil
    }

    /// Whether a `slash.exec` RPC error asks the client to retry through `command.dispatch`.
    nonisolated public static func shouldFallbackToCommandDispatch(_ error: RPCError) -> Bool {
        guard error.code == 4018 else { return false }
        return error.message.hasPrefix("skill command: use command.dispatch")
            || error.message.contains("use command.dispatch for /backup snapshot restore")
            || error.message.contains("use command.dispatch for /snapshot restore")
    }

    /// Slash commands, the way the terminal and the desktop run them: a few are the app's own
    /// (approve, stop, title, model…), the rest go to `slash.exec`, the gateway's general
    /// runner for built-ins, plugins and quick commands. `command.dispatch` only knows quick,
    /// plugin, bundle and skill commands, so it is the fallback the gateway asks for (skills)
    /// and the whole path on a gateway too old to have `slash.exec`.
    private func dispatchSlash(_ text: String, depth: Int = 0) async -> String? {
        let body = String(text.dropFirst())
        // A tab or a line break ends a command's name as well: past here the gateway would take "/title" or "/new" with one after it.
        let first = body.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        let named = Self.appsOwnCommands.union(["title", "rename", "compress", "compact"]).contains(first)
        let parts = named ? body.split(maxSplits: 1, whereSeparator: \.isWhitespace) : body.split(separator: " ", maxSplits: 1)
        let name = parts.first.map { String($0).lowercased() } ?? ""
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: named ? .whitespacesAndNewlines : .whitespaces) : nil
        switch name {
        case "approve":
            if let card = cards.first(where: { $0.method == "approval" }) { await respond(card: card, result: ["choice": "once"]) }
            else { banner = "No approval is waiting." }
            return nil
        case "deny":
            if let card = cards.first(where: { $0.method == "approval" }) { await respond(card: card, result: ["choice": "deny"]) }
            return nil
        case "stop":
            await stop(); return nil
        case "title", "rename":
            if let arg, !arg.isEmpty {
                if await rename(arg) { systemLine("Renamed to \(arg)", symbol: "pencil") }
                return nil
            }
            // A bare one has the gateway find a name.
            guard await mayRename() else { return nil }
        case "model":
            if let arg, !arg.isEmpty { await switchModel(provider: nil, model: arg); return nil }
        case "reasoning", "effort":
            if let arg, !arg.isEmpty {
                do { try await setReasoning(arg); systemLine("Reasoning set to \(arg)", symbol: "brain") }
                catch { items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "/\(name): \(error.localizedDescription)"))) }
                return nil
            }
        case "new", "reset", "clear":
            if isBotChat {
                // It goes on for good, so the gateway makes it shorter instead, as in its own apps: with the command its list has for
                // that, if an app may send it. What's said is in the banner, since a line in the chat can be hidden.
                guard name != "clear" else { banner = "A Bot Chat isn't cleared. /compact makes it shorter."; return nil }
                guard let list = await commandsCatalog() else { banner = "Vory couldn't ask the gateway how to shorten this chat. Try again."; return nil }
                guard let shorter = list.canon?["/compact"] ?? list.canon?["/compress"],
                      Self.localRefusalReason(name: shorter, arg: nil, meta: list.commands?[shorter]) == nil else {
                    banner = "This gateway doesn't offer a way to shorten a Bot Chat from here."
                    return nil
                }
                return await dispatchSlash(shorter, depth: depth + 1)
            }
            // A fresh chat with this bot opens on top; this one stays as it is. The page that shows it passes that on.
            NotificationCenter.default.post(name: .hermesNewChatRequested, object: self, userInfo: ["profile": profileName])
            return nil
        case "help", "commands":
            var cat = catalogCache
            if cat == nil { cat = await commandsCatalog() }
            if let c = cat {
                let lines = (c.categories ?? []).map { cat in "\(cat.name ?? "Commands")\n" + (cat.pairs ?? []).map { "  " + $0.joined(separator: "  ") }.joined(separator: "\n") }
                systemLine(lines.isEmpty ? c.allPairs.map { "/\($0.name)  \($0.description)" }.joined(separator: "\n") : lines.joined(separator: "\n\n"), symbol: "questionmark.circle")
            }
            return nil
        default: break
        }
        // Commands the gateway marks as terminal-only (or Settings-only, or outside desktop_subcommands) are said so, not run.
        let meta = catalogCache?.commands?["/" + name] ?? catalogCache?.commands?[name]
        if let refusal = Self.localRefusalReason(name: name, arg: arg, meta: meta) {
            systemLine(refusal, symbol: "info.circle")
            return nil
        }
        let shortens = ["compress", "compact"].contains(name)
        do {
            let params: [String: JSONValue] = ["session_id": .string(runtimeID), "command": .string(body)]
            guard let r = try await shortens ? shortened(params, about: arg) : rpc("slash.exec", params) else { return nil }
            if r["type"]?.stringValue != nil, let d = try? r.decode(CommandDispatchResult.self) {
                return await apply(d, name: name, arg: arg, depth: depth)
            }
            var out = r["output"]?.stringValue ?? ""
            if let w = r["warning"]?.stringValue, !w.isEmpty { out = out.isEmpty ? w : w + "\n\n" + out }
            systemLine(out.isEmpty ? "/\(name) done" : out)
            return nil
        } catch let e as RPCError where Self.shouldFallbackToCommandDispatch(e) {
            return await dispatchViaCommand(name: name, arg: arg, depth: depth)
        } catch let e as RPCError where e.code == RPCError.methodNotFound {
            return await dispatchViaCommand(name: name, arg: arg, depth: depth)
        } catch {
            let why = SessionMutation.message(for: error) ?? error.localizedDescription
            items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "/\(name): \(why)")))
            return nil
        }
    }

    /// Has the gateway make this chat shorter, and gives its answer; nil while it's at it already. A model writes the summary, which
    /// can take minutes: Hermes's desktop app waits as long. All that time the banner says so, and nothing else shows the chat as busy.
    /// The thread keeps what it shows.
    private func shortened(_ command: [String: JSONValue], about focus: String?) async throws -> JSONValue? {
        let words = isBotChat ? "A Bot Chat goes on for good. The gateway is making it shorter." : "The gateway is making this chat shorter."
        banner = words
        guard !isShortening else { return nil }
        isShortening = true
        defer { isShortening = false; if banner == words { banner = nil } }
        var sent = false
        do {
            try await answerReady()
            sent = true
            guard runtime.sessionAuthority else { return try await rpc("slash.exec", command, timeout: 660) }
            // The session authority refuses the command. There it's a change of the chat, as a model pick is, and its answer has the
            // report that the terminal prints.
            let r = try await mutate("compress", focus.map { ["focus": .string($0)] } ?? [:], needsGeneration: true, timeout: 660)
            await loadUsage()
            triggerContextBreakdown()
            let report = r["lines"]?.arrayValue ?? ["headline", "token_line", "note"].compactMap { r["summary"]?[$0] }
            return .object(["output": .string(report.compactMap(\.stringValue).joined(separator: "\n"))])
        } catch let e as SocketError {
            // Once it's out, the gateway carries it through without the connection. In the banner, since the next attach draws the chat's
            // lines anew.
            let lost = switch e {
            case .timeout: sent ? "The gateway hasn't answered yet. It may still be making this chat shorter." : "Not connected to the gateway."
            default: e.localizedDescription + (sent ? " The gateway may still be making this chat shorter." : "")
            }
            // What came of something else that was done here stays, and this waits behind it. The gateway's own words wait behind this.
            let other = banner == words ? nil : banner, stays = other != nil && _bannerKind == .done
            if let other { behindBanner = stays ? (lost, .done) : (other, _bannerKind) }
            if !stays { put(lost, .done) }
            return nil
        }
    }
    @ObservationIgnored private var isShortening = false

    private func dispatchViaCommand(name: String, arg: String?, depth: Int) async -> String? {
        do {
            var params: [String: JSONValue] = ["name": .string(name), "session_id": .string(runtimeID)]
            if let arg { params["arg"] = .string(arg) }
            let r: CommandDispatchResult = try await rpc("command.dispatch", params).decode()
            return await apply(r, name: name, arg: arg, depth: depth)
        } catch {
            items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "/\(name): \(error.localizedDescription)")))
        }
        return nil
    }

    /// A typed dispatch result (from either runner) applied to the chat.
    private func apply(_ r: CommandDispatchResult, name: String, arg: String?, depth: Int) async -> String? {
        do {
            switch r.type {
            case "exec", "plugin":
                items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: r.display ?? r.output ?? r.notice ?? "/\(name) done", symbol: "terminal")))
            case "send", "skill":
                if let m = r.message, !closed {
                    // Behind a running reply and a message on its way, as any other (#981). It takes no files along: those in
                    // the bar are the next message's.
                    if isRunning || setOut != nil { enqueue(m, voice: nil, files: []) } else {
                        setsOut(with: [])
                        if case .undone(let why) = await submit(text: m, queued: false) {
                            items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "/\(name): \(why)")))
                        }
                    }
                }
            case "prefill":
                return r.message
            case "alias":
                // An alias that points at itself, or a ring of them, must not recurse without
                // end (a stack overflow on the phone the moment the command was sent).
                if let t = r.target, t != name, depth < 4 {
                    return await dispatchSlash("/" + t + (arg.map { " " + $0 } ?? ""), depth: depth + 1)
                }
                banner = "/\(name) points at /\(r.target ?? name), which leads back to itself."
                return nil
            default:
                if let n = r.notice ?? r.display { items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: n, symbol: "info.circle"))) }
            }
            if let notice = r.notice, r.type != "exec" { banner = notice }
        }
        return nil
    }

    // MARK: Model / effort / fast / yolo (session-scoped)

    /// A model pick the gateway asks the person to confirm before it applies.
    public struct ModelConfirmation: Hashable, Sendable, Identifiable {
        public var model: String
        public var provider: String?
        public var message: String
        /// Which offer this is, so an answer reaches only the offer it was shown for.
        public var id = UUID()
    }

    /// The pick waiting for the person's answer, if any.
    public private(set) var pendingModelConfirmation: ModelConfirmation?
    /// What the pending pick sends once confirmed: the pick and the gateway's one-use token for it.
    private var pendingModelPick: (provider: String?, model: String, token: String)?

    /// How the last offer ended: its id, and whether the person's yes took it.
    @ObservationIgnored private var lastModelConfirmationAnswer: (id: UUID, used: Bool)?
    /// The send of the last yes from the alert, true once applied: what waits on the answer goes on after it.
    @ObservationIgnored private var confirmedModelPick: Task<Bool, Never>?
    /// Whatever waits on the pending offer's answer (`modelConfirmationAnswer`).
    @ObservationIgnored private var modelConfirmationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// The person said yes to the pending pick: it's sent with the gateway's token.
    public func confirmModel() async throws {
        guard let p = pendingModelPick else { return }
        confirmedModelPick = nil
        endModelConfirmation(used: true)
        try await pickByMutation(provider: p.provider, model: p.model, confirm: p.token)
    }

    /// The alert's yes, for the offer it showed: taken at once if that offer is still the one waiting, so the alert
    /// closes, then sent, with a refusal said in the banner. False, and nothing sent, when the offer no longer waits
    /// (cancelled, dropped by a reconnect, or replaced by another pick).
    @discardableResult public func acceptModelConfirmation(_ shown: ModelConfirmation) -> Bool {
        guard pendingModelConfirmation?.id == shown.id, let p = pendingModelPick else { return false }
        confirmedModelPick = Task { [weak self] in
            do { try await self?.pickByMutation(provider: p.provider, model: p.model, confirm: p.token); return true }
            catch { self?.banner = error.localizedDescription; return false }
        }
        endModelConfirmation(used: true)
        return true
    }

    /// The person said no: nothing is applied or sent.
    public func cancelModelConfirmation() { endModelConfirmation(used: false) }

    /// The pending offer stops waiting: the alert closes, and whatever waits on its answer goes on.
    private func endModelConfirmation(used: Bool) {
        if let c = pendingModelConfirmation { lastModelConfirmationAnswer = (c.id, used) }
        pendingModelConfirmation = nil
        pendingModelPick = nil
        let waiting = modelConfirmationWaiters.values
        modelConfirmationWaiters = [:]
        for w in waiting { w.resume() }
    }

    /// Waits for the person's answer to `asked`, the offer a pick came back with, and for a yes to be sent. True when
    /// the yes was applied; false when the offer was cancelled, dropped (another pick, a reconnect, the chat's close),
    /// its yes was refused, or the waiting task was cancelled, which leaves the offer waiting.
    public func modelConfirmationAnswer(_ asked: ModelConfirmation) async -> Bool {
        while pendingModelConfirmation?.id == asked.id, !Task.isCancelled {
            let key = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled { c.resume() } else { modelConfirmationWaiters[key] = c }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.modelConfirmationWaiters.removeValue(forKey: key)?.resume() }
            }
        }
        guard !Task.isCancelled, let a = lastModelConfirmationAnswer, a.id == asked.id, a.used else { return false }
        return await confirmedModelPick?.value ?? true
    }

    /// A pending pick belongs to this chat as it was: a reconnect drops it, since its token may no longer hold.
    func noteReconnected() { cancelModelConfirmation() }

    /// The gateway asks before this pick applies: shown to the person, and kept with its token until they answer.
    func offerModelConfirmation(_ c: ModelConfirmation, provider: String?, model: String, token: String) {
        // One still waiting is over: what waits on it goes on, unanswered.
        if pendingModelConfirmation != nil { endModelConfirmation(used: false) }
        pendingModelConfirmation = c
        pendingModelPick = (provider, model, token)
    }

    /// A model pick on a gateway whose session authority takes it only as a mutation (`session.mutate` operation
    /// `model`, with the generation fence). Its answers: a confirmation to ask for, a pick deferred to the next turn,
    /// or applied (the model line then follows the gateway's session.info).
    private func pickByMutation(provider: String?, model: String, confirm: String?) async throws {
        var payload: [String: JSONValue] = ["model": .string(model)]
        if let provider, !provider.isEmpty { payload["provider"] = .string(provider) }
        if let confirm { payload["confirm"] = .string(confirm) }
        let r = try await mutate("model", payload, needsGeneration: true)
        switch r["status"]?.stringValue {
        case "confirmation_required":
            guard let token = r["confirm"]?.stringValue, !token.isEmpty else { return }
            let target = r["target_model"]?.stringValue ?? model
            let message = r["confirm_message"]?.stringValue ?? "The gateway asks you to confirm this model before it's used."
            offerModelConfirmation(ModelConfirmation(model: target, provider: r["target_provider"]?.stringValue ?? provider, message: message),
                                   provider: provider, model: model, token: token)
        case "deferred":
            put("Model change applies at the next turn.", .other)
        default:
            break
        }
        await loadUsage()
        triggerContextBreakdown()
    }

    public func setModel(provider: String?, model: String) async throws {
        if isDraft { pendingModel = ModelPick(provider: provider, model: model); return }
        // Another pick replaces one still waiting for the person's answer.
        cancelModelConfirmation()
        var value = model
        if let provider, !provider.isEmpty { value += " --provider \(provider)" }
        value += " --session"
        let r: JSONValue
        do {
            r = try await rpc("config.set", ["key": "model", "value": .string(value), "session_id": .string(runtimeID)])
        } catch let e as RPCError where e.reason == "use_session_mutation_model" {
            // A gateway whose session authority takes a model pick only as a mutation.
            try await pickByMutation(provider: provider, model: model, confirm: nil)
            return
        }
        if r["confirm_required"]?.boolValue == true {
            _ = try await rpc("config.set", ["key": "model", "value": .string(value), "session_id": .string(runtimeID), "confirm_expensive_model": true])
        }
        if let i = try? r["info"]?.decode(SessionLiveInfo.self) { info = i }
        if let w = r["warning"]?.stringValue, !w.trimmingCharacters(in: .whitespaces).isEmpty { put(w, .other) }
        if r["deferred"]?.boolValue == true { put("Model change applies at the next turn.", .other) }
        await loadUsage()
        triggerContextBreakdown()
    }

    public func setReasoning(_ effort: String) async throws {
        if isDraft { pendingReasoning = effort; return }
        _ = try await rpc("config.set", ["key": "reasoning", "value": .string(effort), "session_id": .string(runtimeID), "scope": "session"])
    }

    public func setFast(_ on: Bool) async throws {
        _ = try await rpc("config.set", ["key": "fast", "value": .string(on ? "on" : "off"), "session_id": .string(runtimeID)])
    }

    public func setYolo(_ on: Bool) async throws {
        let value: JSONValue = .string(on ? "on" : "off")
        do {
            _ = try await rpc("config.set", ["key": "yolo", "value": value, "session_id": .string(runtimeID), "scope": "session"])
        } catch let e as RPCError where runtime.sessionAuthority && e.reason == "invalid_params" {
            // Hermes's session authority takes a scope here only as "global"; with none, the call reaches this session's
            // own approval bypass. So the scope is left out only there, and never sent as "global": on the legacy wire a
            // missing scope isn't known to be this session's.
            _ = try await rpc("config.set", ["key": "yolo", "value": value, "session_id": .string(runtimeID)])
        }
    }

    // MARK: Quick answers (voice)

    /// Voice mode is running with this chat's reasoning turned down and fast replies on.
    public private(set) var quickAnswersOn = false
    /// What voice mode puts back, kept on disk per session so an app killed mid-voice can
    /// restore it on the next open (`restoreQuickAnswersIfNeeded`).
    private static func quickRestoreKey(_ storedID: String) -> String { "voice.quick.restore." + storedID }
    /// The effort voice mode runs with; the gateway's levels go none … ultra.
    public static let quickEffort = "low"

    /// Voice mode begins: low reasoning and fast replies for this chat only, with what it had
    /// remembered so typed turns after are unaffected. Nothing when the setting is off.
    public func beginQuickAnswers() async {
        guard VoiceSettings.quickAnswers, !quickAnswersOn else { return }
        let before = ["reasoning": info?.reasoningEffort ?? "", "fast": (info?.fast ?? false) ? "on" : "off"]
        if !storedID.isEmpty, !runtime.isEphemeral { UserDefaults.standard.set(before, forKey: Self.quickRestoreKey(storedID)) }
        quickAnswersOn = true
        try? await setReasoning(Self.quickEffort)
        try? await setFast(true)
    }

    /// Voice mode ended: the chat's own reasoning and fast come back.
    public func endQuickAnswers() async {
        guard quickAnswersOn else { return }
        quickAnswersOn = false
        await restoreQuickAnswers(storedID.isEmpty ? nil : UserDefaults.standard.dictionary(forKey: Self.quickRestoreKey(storedID)) as? [String: String])
    }

    /// A chat opened after the app was killed mid-voice: what voice mode changed is put back.
    public func restoreQuickAnswersIfNeeded() async {
        guard !storedID.isEmpty, let before = UserDefaults.standard.dictionary(forKey: Self.quickRestoreKey(storedID)) as? [String: String] else { return }
        await restoreQuickAnswers(before)
    }

    private func restoreQuickAnswers(_ before: [String: String]?) async {
        if !storedID.isEmpty { UserDefaults.standard.removeObject(forKey: Self.quickRestoreKey(storedID)) }
        // Only what was recorded goes back; a chat that reported no effort of its own is left
        // to the gateway's own default rather than guessed at.
        if let effort = before?["reasoning"], !effort.isEmpty { try? await setReasoning(effort) }
        if let fast = before?["fast"] { try? await setFast(fast == "on") }
    }

    /// Whether it goes by the new name now. When it doesn't, the banner says why: a row in the chat isn't seen with "Show
    /// system notes" off.
    @discardableResult
    public func rename(_ newTitle: String) async -> Bool {
        guard await mayRename() else { return false }
        do {
            // Hermes's session authority renames by session.mutate (#666). A refusal is said, without its code.
            let r = try await runtime.sessionAuthority
                ? mutate("rename", ["title": .string(newTitle)])
                : rpc("session.title", ["session_id": .string(runtimeID), "title": .string(newTitle)])
            if let t = r["title"]?.stringValue { title = t }
        } catch {
            banner = Self.renameFailedLine
            return false
        }
        if !runtime.isEphemeral { Self.markRenamedByPerson(storedID) }
        // The chat list draws the gateway's stored rows, read again on this notice: without it
        // the row kept the old name until the next open or close (seen at once on the Mac,
        // where the list sits beside the chat).
        NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
        return true
    }

    /// A Bot Chat keeps its name (#725).
    private func mayRename() async -> Bool {
        changesAsked += 1
        defer { changesAsked -= 1 }
        do {
            try await runtime.botChats.allow(.rename, storedID, bot: knownBot ?? "", tap: runtime.chatTap())
            return true
        } catch {
            banner = error.localizedDescription
            return false
        }
    }

    /// Chats the person named themselves (by stored id): a name given by the person always
    /// wins over a title made on the device (#303).
    public static let renamedByPersonKey = "chats.renamedByPerson"
    public static func renamedByPerson(_ storedID: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: renamedByPersonKey) ?? []).contains(storedID)
    }
    public static func markRenamedByPerson(_ storedID: String) {
        guard !storedID.isEmpty else { return }
        var ids = UserDefaults.standard.stringArray(forKey: renamedByPersonKey) ?? []
        guard !ids.contains(storedID) else { return }
        ids.append(storedID)
        if ids.count > 500 { ids.removeFirst(ids.count - 500) }
        UserDefaults.standard.set(ids, forKey: renamedByPersonKey)
    }

    // MARK: Server → client requests

    /// Whether the gateway lists this question as open in this chat's stream. The call only reads: it attaches nothing, and without a mark
    /// it brings no events either. A chat that never was attached, or whose call fails, attaches again once it can, and
    /// that brings its open questions (`applyCards`). Never a closed one: nobody can answer there.
    func isAsked(_ id: String) async -> Bool {
        guard !closed, stream != nil, let r = try? await rpc("session.events.since", ["session_id": .string(runtimeID)], timeout: 20), !closed else { noteReplayGap(); return false }
        return r["open_requests"]?.arrayValue?.contains { $0["id"]?.stringValue == id } == true
    }

    public func answer(serverRequest req: ServerRequest) async -> JSONValue? {
        guard ["approval", "clarify", "sudo", "secret", "vault.unlock_prompt", "vault.save_login", "vault.code"].contains(req.method) else { return nil }
        let card = PendingCard(id: req.id, method: req.method, params: req.params)
        addCard(card)
        // The same request id asked twice (a gateway retry): the first waiter is answered
        // empty rather than left hanging under the new one.
        inlineAnswers.removeValue(forKey: req.id)?.resume(returning: nil)
        return await withCheckedContinuation { (c: CheckedContinuation<JSONValue?, Never>) in
            inlineAnswers[req.id] = c
        }
    }

    /// A card for one of the session authority's prompts (an event's payload, or an entry of a snapshot's `prompts`),
    /// in the shape the cards read: an approval's `request_id` is its prompt id, so a notification or the watch that
    /// names the request finds it. Nil for anything else (#665).
    nonisolated static func promptCard(_ prompt: JSONValue, sessionID: String) -> PendingCard? {
        guard let id = prompt["prompt_id"]?.stringValue, !id.isEmpty, let generation = prompt["execution_generation"]?.intValue else { return nil }
        var params: [String: JSONValue] = ["session_id": .string(sessionID)]
        let method: String
        switch prompt["kind"]?.stringValue {
        case "approval":
            method = "approval"
            params["request_id"] = .string(id)
            for key in ["command", "description", "choices", "timeout_s"] { if let v = prompt[key], !v.isNull { params[key] = v } }
        case "clarify":
            method = "clarify"
            for key in ["question", "choices", "multi_select", "timeout_s"] { if let v = prompt[key], !v.isNull { params[key] = v } }
        default:
            return nil
        }
        var card = PendingCard(id: id, method: method, params: .object(params))
        card.promptID = id
        card.generation = generation
        return card
    }

    /// The newest execution the session authority has shown this chat. A prompt card from an earlier one can't be
    /// answered any more (the gateway would say `stale_generation`), so it goes, as the gateway's own settle would
    /// take it.
    private func noteGeneration(_ generation: Int?) {
        guard let generation, generation > (executionGeneration ?? Int.min) else { return }
        executionGeneration = generation
        for card in cards where card.viaPrompt && (card.generation ?? generation) < generation { noLongerWaiting(card) }
    }

    /// A prompt card whose turn is over: it goes, with a line saying so.
    private func noLongerWaiting(_ card: PendingCard) {
        noteRemovedHere(card)
        cards.removeAll { $0.id == card.id }
        cardShownAt[card.id] = nil
        cardWent()
        runtime.cardNotifier?.cardSettled(card, chat: self)
        items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: Self.noLongerWaitingLine(card), symbol: "clock")))
    }

    nonisolated static func noLongerWaitingLine(_ card: PendingCard) -> String {
        card.method == "approval" ? "This approval is no longer waiting" : "This question is no longer waiting"
    }

    /// When each card appeared here.
    private var cardShownAt: [String: Date] = [:]
    /// When the gateway last said each card's question was waiting: when the question came, or
    /// when the reply of a list that had it came (a snapshot, the pending approvals). It had
    /// been asked by then, so a list asked for later that no longer has it was read after it was
    /// asked, and the question is over.
    private var cardAsOf: [String: Date] = [:]
    /// When this device took each card down (answered it, or found it answered elsewhere), by
    /// card id and by request id. A list of open questions asked for before then (a snapshot,
    /// the pending approvals) may still have it: put back, an answered card asked for attention
    /// again and a second tap answered a request already closed.
    private var removedHereAt: [String: Date] = [:]
    /// The names (`names(of:)`) of each card whose answer is on its way (`respond`). Until the gateway has it, it may
    /// go on listing the card, however late the list was asked for (`removedHere`).
    private var answersOut: [UUID: [String]] = [:]
    /// When each list of open questions still to come was asked for (a snapshot, a look at the
    /// pending approvals). Looks overlap: kept only past the newest one, a card taken down
    /// between an older look and the newest was forgotten, and the older look, coming back
    /// last, put it back.
    private var listsAskedAt: [UUID: Date] = [:]
    private var lastApprovalCheck = Date.distantPast
    /// The newest execution the session authority has shown this chat (a snapshot, a prompt): a prompt card from an
    /// earlier one can no longer be answered (#665).
    private(set) var executionGeneration: Int?
    /// The session's revision as the session authority last showed it (a create, a resume, `session.info`, a mutate's
    /// answer): what a `session.mutate` presents (#666).
    private(set) var revision: Int?
    /// This socket's subscription to the session, from the create or the last resume: what `session.detach` names (#666).
    private(set) var subscriptionID: String?
    /// The mark of its stream of events (`GatewayEvent.stream`), as its last attach was told; nil where the gateway names none.
    @ObservationIgnored private(set) var stream: String?

    private func noteRevision(_ r: Int?) {
        guard let r, r > (revision ?? Int.min) else { return }
        revision = r
    }

    /// What a create's or a resume's answer says of the session on the authority's wire: its execution, its revision,
    /// and this socket's subscription (#666).
    private func noteAttach(_ r: JSONValue) {
        guard runtime.sessionAuthority else { return }
        takeFences(revision: r["revision"]?.intValue, generation: r["execution_generation"]?.intValue)
        if let s = r["subscription_id"]?.stringValue, !s.isEmpty { subscriptionID = s }
        if let s = r["replay_epoch"]?.stringValue, !s.isEmpty { stream = s; runtime.noteMarks(of: self) }
        noteLost(in: r)
    }

    // MARK: A message the gateway lost track of (#1038)

    /// The oldest one, by the gateway's last list. Nothing more starts in the chat until somebody discards it.
    public private(set) var lostMessage: LostMessage?
    /// Whether a Discard is out.
    public private(set) var discarding = false
    /// Whether a tap has to wait: for the last one's answer, or for a chat that has lost its connection.
    public var discardWaits: Bool { discarding || troubleSince != nil }
    /// Whether the last one failed, until the next tap or anything new about that message.
    public private(set) var discardRefused = false
    /// What the gateway has discarded for this chat. A list that was made before can still have it.
    @ObservationIgnored private var discarded: Set<String> = []
    /// What the dock says of it. Not while it says that the chat isn't connected: Discard can do nothing then, and the list may be old.
    public var lostMessageLine: LostMessage.Line? { reattachShow == .none ? lostMessage?.line(refused: discardRefused) : nil }

    /// By an attach's answer, or a word that has the list. One without it says nothing about this.
    private func noteLost(in r: JSONValue) {
        guard r["pending"]?.arrayValue != nil else { return }
        let lost = LostMessage(in: r)
        if lost != lostMessage, !discarded.contains(lost?.id ?? "") { (lostMessage, discardRefused) = (lost, false) }
    }

    /// The person gives the message up. The gateway never runs it again, and starts what waits behind it. The words stay in Message History: if the
    /// gateway went before it wrote them down, its thread doesn't have them. `id`: the one whose line they saw, as no other is given up. A second
    /// tap meanwhile does nothing. Whether the message is gone.
    @discardableResult public func discardLost(_ id: String) async -> Bool {
        guard !closed, troubleSince == nil, let lost = lostMessage, lost.id == id, !lost.isChecked, !discarding else { return false }
        (discarding, discardRefused) = (true, false)
        defer { discarding = false }
        var refused = await attachLetGo() != nil
        // Only the message as it was tapped, in a chat that can send. How many wait behind it changes nothing.
        if !refused, !closed, troubleSince == nil, let now = lostMessage, now.admissions == lost.admissions, now.generation == lost.generation, !now.isChecked {
            do {
                _ = try await rpc("prompt.resolve_unknown", ["session_id": .string(runtimeID), "admission_id": .string(id),
                                                             "execution_generation": .number(Double(lost.generation))], timeout: 30)
                discarded.formUnion(lost.admissions)
                if lostMessage?.id == id { lostMessage = nil }
            } catch { refused = error is RPCError }
            // Also without an answer: the gateway may have done it.
            if !refused { composerHistory += lost.texts.filter { !composerHistory.contains($0) } }
            // What stands now, whatever came of it: another device may have been faster, or the answer was lost. In trouble the chat's own tries do it.
            if !closed, troubleSince == nil { do { try await resumeFromGateway(timeout: ReattachSchedule.tryTimeout(try: 1)) } catch { reattachNow() } }
        }
        discardRefused = refused && lostMessage?.id == id
        return lostMessage?.id != id
    }

    /// The gateway's present word on the session (an attach's answer, a refusal's data), which comes in socket order:
    /// taken as it is, lower or not, since a gateway that restarted counts again from its own numbers. `session.info`
    /// and a mutate's answer only move them on (`noteRevision`, `noteGeneration`) (#666).
    private func takeFences(revision r: Int?, generation g: Int?) {
        if let r { revision = r }
        guard let g else { return }
        if let old = executionGeneration, g < old {
            // The executions this chat knew are gone: their prompt cards go quietly, and the snapshot's `prompts` bring
            // back any still open.
            forgetPromptCards()
            executionGeneration = g
        } else {
            noteGeneration(g)
        }
    }

    /// Every card of the session authority's prompts goes, with no line and nothing kept as answered here.
    private func forgetPromptCards() {
        let gone = cards.filter(\.viaPrompt)
        guard !gone.isEmpty else { return }
        cards.removeAll { $0.viaPrompt }
        for card in gone {
            cardShownAt[card.id] = nil
            runtime.cardNotifier?.cardSettled(card, chat: self)
        }
        cardWent()
    }

    /// A `session.mutate` of this chat, with its fences; the answer's revision is kept (#666).
    private func mutate(_ operation: String, _ payload: [String: JSONValue], needsGeneration: Bool = false, timeout: Double = 120,
                        beforeRetry: (@MainActor () async throws -> Void)? = nil) async throws -> JSONValue {
        let r = try await SessionMutation.send(
            call: { [unowned self] method, params in try await self.rpc(method, params, timeout: timeout) },
            sessionID: runtimeID, operation: operation, payload: payload, revision: revision, generation: executionGeneration,
            needsGeneration: needsGeneration, beforeRetry: beforeRetry,
            fences: { [unowned self] rev, gen in self.takeFences(revision: rev, generation: gen) })
        noteRevision(r["revision"]?.intValue)
        return r
    }

    /// This one isn't used any more, whatever becomes of the chat on the gateway: nothing is sent or attached from here.
    func leave() {
        // What still waits here isn't sent any more (#981).
        closed = true
        giveBackHeld(Self.closedLine)
        // A pick still waiting for the person's answer leaves with the chat, and so do its tries and a replay gap's re-attach.
        cancelModelConfirmation()
        wentAwayForReattach()
    }

    /// Leaves the chat on the gateway (the chat list's close; `GatewayRuntime.closeChat`). On the session authority's
    /// wire it detaches this socket's subscription, ending the chat as the old wire's close does ("tui_close", #666);
    /// a late detach of an old subscription only answers `detached: false`. On the old wire, `session.close`, sent as
    /// before. Nobody waits on its answer.
    func close() async {
        // One that was left isn't the chat's any more: another open one can have its live id (#725).
        guard !closed else { return }
        leave()
        if runtime.sessionAuthority {
            guard let subscriptionID else { return }
            _ = try? await rpc("session.detach", ["session_id": .string(runtimeID), "subscription_id": .string(subscriptionID),
                                                  "end_reason": "tui_close"])
        } else {
            // As closeChat sent it: straight to the socket, without waiting for a ready, so a late close can't land on
            // the chat opened again meanwhile.
            _ = try? await runtime.socket.call("session.close", params: GatewayRuntime.params(["session_id": .string(runtimeID)], owner: profile))
        }
    }

    nonisolated static let renameFailedLine = "The chat couldn't be renamed."

    /// The name of the one tool call still running in this turn, nil when none or several (#666). Only the turn's own
    /// count, those after the person's last message: a row an earlier turn left running (an interrupt, a dropped
    /// socket) isn't asking.
    private func soleRunningTool() -> String? {
        let start = items.lastIndex { if case .user = $0.kind { return true }; return false }.map { $0 + 1 } ?? 0
        let running = items[start...].compactMap { item -> String? in
            if case .tool(let a) = item.kind, a.status == .running { return a.name }
            return nil
        }
        return running.count == 1 ? running[0] : nil
    }
    /// A card this fresh is never taken for answered elsewhere.
    static let cardGrace: TimeInterval = 2

    private func noteRemovedHere(_ card: PendingCard) {
        let now = Date()
        for key in Self.names(of: card) { removedHereAt[key] = now }
    }

    /// What a list of open questions may have a card under: its own id, and its request's.
    private static func names(of card: PendingCard) -> [String] {
        [card.id, card.params["request_id"]?.stringValue].compactMap { $0 }
    }

    /// A list of open questions asked for at `at`; `listCame` once it has been applied or failed.
    private func askingForList(at: Date) -> UUID {
        let id = UUID()
        listsAskedAt[id] = at
        return id
    }

    /// A card taken down before the oldest list still to come was asked for is right on every
    /// one of them, so it is forgotten.
    private func listCame(_ id: UUID) {
        listsAskedAt[id] = nil
        let oldest = listsAskedAt.values.min() ?? Date()
        removedHereAt = removedHereAt.filter { $0.value >= oldest }
    }

    /// Whether the card or request `key` was taken down here at or after `asOf`, when a list
    /// that still has it was asked for, or its answer is still on its way (`answersOut`).
    private func removedHere(_ key: String?, since asOf: Date) -> Bool {
        guard let key else { return false }
        if answersOut.values.contains(where: { $0.contains(key) }) { return true }
        guard let at = removedHereAt[key] else { return false }
        return at >= asOf
    }

    /// A card this device shows was answered on another one (or its turn ended without it):
    /// it goes, whoever waits on it here is released, and the chat stops asking for attention.
    private func settleElsewhere(_ card: PendingCard) {
        guard cards.contains(where: { $0.id == card.id }) else { return }
        noteRemovedHere(card)
        cards.removeAll { $0.id == card.id }
        cardShownAt[card.id] = nil
        // The gateway's reply slot stays open: answering it with nothing here read as a deny
        // when the gateway's list had simply missed the card (a tester's Once came back as
        // "Answered on another device" and a refusal). If the gateway really has its answer
        // it ignores a late one; the turn's end releases whatever still waits.
        cardWent()
        runtime.cardNotifier?.cardSettled(card, chat: self)
        items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: card.method == "approval" ? "Answered on another device" : "No longer waiting for an answer", symbol: "checkmark.shield")))
    }

    /// The turn is moving again while an approval card is showing: the bot was waiting on it,
    /// so it has probably been answered elsewhere. Asked at once rather than at the next poll.
    private func checkApprovalsIfTurnMovedOn() {
        guard cards.contains(where: { $0.method == "approval" }), Date().timeIntervalSince(lastApprovalCheck) > 1.5 else { return }
        lastApprovalCheck = Date()
        Task { await pollPendingApprovals() }
    }

    /// `asOf`: when the gateway last said the question was waiting (`cardAsOf`); now, as the
    /// question or the reply of the list that had it came.
    private func addCard(_ card: PendingCard, asOf: Date = Date()) {
        guard !cards.contains(where: { $0.id == card.id }) else { return }
        if let i = cards.firstIndex(where: { Self.areTwins($0, card) }) {
            // Up already under the other id: the queue's card adds nothing, and the request's
            // own takes the queue card's place (its waiter is here, `answer(serverRequest:)`).
            guard !card.viaApprovalRPC else { return }
            let queued = cards[i]
            cards[i] = card
            carryOver(from: queued, to: card, asOf: asOf)
            acknowledge(card)
            return
        }
        cardShownAt[card.id] = Date()
        cardAsOf[card.id] = asOf
        cards.append(card)
        announce(card)
    }

    /// One approval under the approval queue's id and its request's own. The gateway queues an
    /// approval a moment before it asks, and a list read in between (the pending approvals, a
    /// snapshot's `pending_approval`) put the queue's card up: two cards for one question, and
    /// a tap on one left the other asking.
    private static func areTwins(_ a: PendingCard, _ b: PendingCard) -> Bool {
        guard a.viaApprovalRPC != b.viaApprovalRPC, let rid = a.approval?.requestId else { return false }
        return rid == b.approval?.requestId
    }

    /// The request's own card in its twin's place (`areTwins`): shown since the first of them
    /// was, and announced with it.
    private func carryOver(from queued: PendingCard, to own: PendingCard, asOf: Date? = nil) {
        cardShownAt[own.id] = [cardShownAt[own.id], cardShownAt.removeValue(forKey: queued.id)].compactMap { $0 }.min() ?? Date()
        cardAsOf[own.id] = [cardAsOf[own.id], cardAsOf.removeValue(forKey: queued.id), asOf].compactMap { $0 }.max()
    }

    /// A card new on this device: the chat asks for attention, the platform says so (a buzz, a
    /// notification), and the gateway hears that an approval reached a client.
    private func announce(_ card: PendingCard) {
        runtime.setAttention(for: self, needed: true)
        activity.update(for: self, attention: true)
        acknowledge(card)
        runtime.cardNotifier?.cardArrived(card, chat: self)
    }

    /// The gateway hears that the approval's request reached this client (one only the approval
    /// queue listed was never sent as a request).
    private func acknowledge(_ card: PendingCard) {
        if card.method == "approval", let rid = card.approval?.requestId, !card.viaApprovalRPC {
            Task { _ = try? await rpc("approval.received", ["session_id": .string(runtimeID), "request_id": .string(rid)]) }
        }
    }

    /// What came of an answer to a card, as far as this device can tell.
    public enum AnswerOutcome: Sendable {
        /// The gateway took it. The answer to a request of the bot's own gets no reply: once it has left, it counts as
        /// taken.
        case taken
        /// Nothing waited for it any more: answered elsewhere, or over.
        case over
        /// The gateway refused it, or it never left for want of a connection. The card is back.
        case notTaken
        /// It went out and no reply came (a timeout, a connection lost), so it may have been taken. The card is back.
        case unknown
    }

    /// Answers a card, and gives back what came of it.
    @discardableResult public func respond(card: PendingCard, result: JSONValue) async -> AnswerOutcome {
        // The card up now for its question. An approval's queue card gives way to the request's
        // own when that comes (`addCard`), and whoever took it before (the watch, a confirmation)
        // still holds the queue's: answered as that, nothing was taken down and the answer went
        // through the approval queue while the bot's request waited. After a reconnect it can be
        // the other way round, and the two share only the request's id.
        let card = approvalCard(named: [card.id]) ?? (card.approval?.requestId).flatMap { approvalCard(named: [$0]) } ?? card
        let asOf = cardAsOf[card.id]
        noteRemovedHere(card)
        cards.removeAll { $0.id == card.id }
        cardShownAt[card.id] = nil
        cardWent()
        if card.method == "approval" {
            runtime.pushRegistrar?.noteAnswer(requestID: card.approval?.requestId ?? card.id, session: storedID, runtime: runtime)
        }
        // Until the answer is out, no list brings the card back.
        let answer = UUID()
        answersOut[answer] = Self.names(of: card)
        defer { answersOut[answer] = nil }
        if card.viaPrompt, let promptID = card.promptID, let generation = card.generation {
            let outcome = await respondToPrompt(card, promptID: promptID, generation: generation, result: result, asOf: asOf)
            if outcome == .taken || outcome == .over { answerSettled(card) }
            return outcome
        }
        if card.viaApprovalRPC, let rid = card.approval?.requestId {
            var params: [String: JSONValue] = ["session_id": .string(runtimeID), "request_id": .string(rid)]
            params["choice"] = result["choice"] ?? "deny"
            var sent = false
            do {
                try await answerReady()
                sent = true
                let r = try await rpc("approval.respond", params)
                // How many waiting approvals the answer settled: none when this one was answered elsewhere, or is over.
                // An older gateway doesn't say.
                let taken = r["resolved"]?.intValue != 0
                let line = taken ? "Approval: \(result["choice"]?.stringValue ?? "?")" : "Answered on another device"
                items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: line, symbol: "checkmark.shield")))
                answerSettled(card)
                return taken ? .taken : .over
            } catch {
                restoreCard(card, asOf: asOf)
                items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: error.localizedDescription)))
                return Self.outcome(of: error, sent: sent)
            }
        }
        // The bot's own request: its answer gets no reply, so it counts as taken once it has left. If it can't leave, the
        // card is back at once and nothing goes later by itself: by then the person may want something else (#997).
        let waiter = inlineAnswers.removeValue(forKey: card.id)
        guard await answerLeaves(result, to: card.id) else {
            waiter?.resume(returning: nil)
            restoreCard(card, asOf: asOf)
            items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: "Your answer didn't go through.")))
            return .notTaken
        }
        waiter?.resume(returning: result)
        answerSettled(card)
        if card.method == "approval" {
            items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: "Approval: \(result["choice"]?.stringValue ?? "?")", symbol: "checkmark.shield")))
        }
        return .taken
    }

    /// The gateway took a card's answer, or nothing waited for it any more. It counts as answered here from now on, so that
    /// a list asked for while the answer was on its way doesn't bring it back. The card, or the other one of its approval
    /// (`areTwins`), can have come up meanwhile all the same, as the bot's own request does. It goes, and whoever waits on
    /// it here is let go with nothing sent.
    private func answerSettled(_ card: PendingCard) {
        noteRemovedHere(card)
        for up in cards where up.id == card.id || Self.areTwins(up, card) {
            noteRemovedHere(up)
            cards.removeAll { $0.id == up.id }
            cardShownAt[up.id] = nil
            cardWent()
            runtime.cardNotifier?.cardSettled(up, chat: self)
            inlineAnswers.removeValue(forKey: up.id)?.resume(returning: nil)
        }
    }

    /// The socket open for an answer, as `rpc` waits for it. Waited for apart from the call, so that an answer that never
    /// left can be told from one that got no reply.
    private func answerReady() async throws {
        if let readyStandIn { return try await readyStandIn() }
        if gatewayStandIn == nil { try await runtime.socket.waitUntilReady() }
    }

    /// Sends the answer to a request of the bot's own. Whether it left.
    private func answerLeaves(_ result: JSONValue, to id: String) async -> Bool {
        if let readyStandIn { return (try? await readyStandIn()) != nil }
        if gatewayStandIn != nil { return true }
        return await runtime.socket.respond(to: id, result: result)
    }

    /// What came of an answer that failed. The error alone doesn't say: the socket fails a call it loses with the same
    /// `SocketError.notConnected` as one it never took, and both waits end in a timeout. `sent`: the socket was open for it.
    private static func outcome(of error: Error, sent: Bool) -> AnswerOutcome {
        (!sent || error is RPCError) ? .notTaken : .unknown
    }

    /// An answer to one of the session authority's prompts: the four keys it takes and no other (#665). A turn already
    /// over leaves the card down with a line; one answered elsewhere says so; a socket not attached again yet (an
    /// answer from a notification right after a reconnect) waits once for the chat's re-attach. Anything else puts the
    /// card back, with why.
    private func respondToPrompt(_ card: PendingCard, promptID: String, generation: Int, result: JSONValue, asOf: Date?) async -> AnswerOutcome {
        let isApproval = card.method == "approval"
        var params: [String: JSONValue] = ["session_id": .string(runtimeID), "execution_generation": .number(Double(generation)),
                                           "prompt_id": .string(promptID)]
        if isApproval { params["choice"] = result["choice"] ?? "deny" } else { params["answer"] = result["answer"] ?? "" }
        for attempt in 0..<2 {
            var sent = false
            do {
                try await answerReady()
                sent = true
                let r = try await rpc(isApproval ? "approval.respond" : "clarify.respond", params)
                if r["status"]?.stringValue == "already_resolved" {
                    items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: "Answered on another device", symbol: "checkmark.shield")))
                    return .over
                } else if isApproval {
                    items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: "Approval: \(result["choice"]?.stringValue ?? "?")", symbol: "checkmark.shield")))
                }
                return .taken
            } catch let e as RPCError where e.message == "stale_generation" {
                items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: Self.noLongerWaitingLine(card), symbol: "clock")))
                return .over
            } catch let e as RPCError where e.message == "permission_denied" && attempt == 0 {
                let deadline = Date().addingTimeInterval(10)
                while isResuming, Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
            } catch {
                restoreCard(card, asOf: asOf)
                items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: error.localizedDescription)))
                return Self.outcome(of: error, sent: sent)
            }
        }
        restoreCard(card, asOf: asOf)
        return .notTaken
    }

    /// A card whose answer didn't go: up again, asking for attention, with no second notification. Not beside the other
    /// card of its approval (`areTwins`), which may have come meanwhile; and an older list still on its way doesn't take
    /// it for one answered here. `asOf`: its `cardAsOf` from before the answer, since the gateway hasn't listed it anew.
    private func restoreCard(_ card: PendingCard, asOf: Date?) {
        guard !cards.contains(where: { $0.id == card.id || Self.areTwins($0, card) }) else { return }
        for key in Self.names(of: card) { removedHereAt[key] = nil }
        cards.append(card)
        cardShownAt[card.id] = Date()
        cardAsOf[card.id] = asOf
        runtime.setAttention(for: self, needed: true)
        activity.update(for: self, attention: true)
        // Left while the answer was on its way: the card is up in the bot's open chat, which hears that the answer failed, and not what it was.
        if let stayed, !stayed.closed { runtime.wordsCameBack?("", stayed, "Your answer may not have gone through.") }
    }

    private func cancelCard(id: String, reason: String) {
        guard let card = cards.first(where: { $0.id == id }) else {
            // Its card went already (taken for answered elsewhere, `settleElsewhere`) and left
            // its waiter open; withdrawn now, the request is over and the waiter let go.
            inlineAnswers.removeValue(forKey: id)?.resume(returning: .null)
            return
        }
        // Never while a snapshot is made (its event waits), but a look at the pending
        // approvals may be on its way back.
        noteRemovedHere(card)
        cards.removeAll { $0.id == id }
        cardShownAt[id] = nil
        // What was posted for it goes too, as for a card answered elsewhere: left, a withdrawn
        // approval's notification still offered Approve and the activity said "Approval needed".
        cardWent()
        runtime.cardNotifier?.cardSettled(card, chat: self)
        if let c = inlineAnswers.removeValue(forKey: id) { c.resume(returning: .null) }
        items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: "Request withdrawn (\(reason)).", symbol: "xmark.circle")))
    }

    /// A card went. The last one: the chat stops asking for attention, and the activity says
    /// the turn runs on. With others left the activity shows the one now first, its words and
    /// the request its Approve answers: left as it was, it showed the card that went, its
    /// Approve named a request no longer waiting, and a question was offered Approve or Deny.
    private func cardWent() {
        if cards.isEmpty { runtime.setAttention(for: self, needed: false); activity.update(for: self, attention: false) }
        else { activity.showCards(for: self) }
    }

    // MARK: Events

    /// What a failed turn says, from its message.complete: the transcript's row, and the turn's end for the
    /// notification. Nil for a turn that didn't fail.
    /// - The gateway's `error` when it sends one, as the legacy wire does.
    /// - Else, for status "error" with no text of its own (Hermes's session authority sends no error string and an
    ///   empty text): the words for its `failure_reason` code, which it sends only for some turns, else for its
    ///   `error_surface` code, which it always sends; else plain words. A code is never shown as it is.
    /// - A failed turn that left its own words (a compute host's "Error: ...") says nothing more, as before.
    nonisolated static func turnFailure(_ p: JSONValue) -> String? {
        if let e = p["error"]?.stringValue, !e.isEmpty { return e }
        guard p["status"]?.stringValue == "error",
              (p["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        for code in [p["failure_reason"]?.stringValue, p["error_surface"]?["code"]?.stringValue] {
            if let code, let words = turnFailureWords[code.trimmingCharacters(in: .whitespacesAndNewlines)] { return words }
        }
        return "The turn failed."
    }

    /// Words for the codes a failed turn carries: `failure_reason`'s, as Hermes sets them (session_busy,
    /// gateway_connection, content_policy_blocked), and the provider failure codes in `error_surface.code` that Hermes's
    /// own clients have words for (tui_gateway/user_messages.py). Any other code says only that the turn failed.
    nonisolated static let turnFailureWords: [String: String] = [
        "session_busy": "Your bot is busy with another turn. Try again in a moment.",
        "gateway_connection": "Couldn't reach your gateway.",
        "content_policy_blocked": "The model declined this request.",
        "auth": "The model provider rejected the API key.",
        "auth_permanent": "The model provider rejected the API key.",
        "billing": "The model provider reports no credit left.",
        "billing_unverified": "The model provider reports no credit left.",
        "rate_limit": "The model provider is limiting requests. Try again in a moment.",
        "upstream_rate_limit": "The model provider is limiting requests. Try again in a moment.",
        "overloaded": "The model provider is overloaded. Try again in a moment.",
        "server_error": "The model provider had an internal error. Try again in a moment.",
        "timeout": "The model provider didn't answer in time.",
        "context_overflow": "This chat is too long for the model.",
        "payload_too_large": "This request is too large for the model.",
        "model_not_found": "The model provider doesn't offer this model.",
        "local_runtime_unavailable": "The local model server isn't running.",
    ]

    public func handle(event ev: GatewayEvent) {
        // An end with nothing running can be that of this device's message, taken out of a line that's held. The next turn is somebody else's then.
        if ev.type == "message.complete", !isRunning, !awaitsTurn, !isInLine { startedHere = false }
        // The end of a message that waited: taken back, gone into a reply that ran, or a background job's result that gave way to a newer one. A
        // reply's own end always has a status. It ends nothing here but the wait of this device's own message, whose turn hasn't begun and which the
        // gateway's line doesn't have any more (#1026).
        if ev.type == "message.complete", ev.payload["outcome"] != nil, ev.payload["status"] == nil, !awaitsTurn || isInLine || ev.payload["outcome"]?.stringValue == "steered" { return }
        // A snapshot is being made: this comes after it (see `apply(snapshot:)`).
        if snapshotsBuilding > 0 { heldEvents.append((ev, Date())); return }
        let p = ev.payload
        if !startedHere, !isRunning, !adoptingTurn, !isResuming, Self.turnOpeners.contains(ev.type) { adoptTurnStartedElsewhere() }
        if ev.type == "message.complete" || ev.type == "error" { startedHere = false }
        if Self.turnSigns.contains(ev.type) { awaitsTurn = false }
        if Self.turnMovers.contains(ev.type) { checkApprovalsIfTurnMovedOn() }
        switch ev.type {
        case "message.start":
            beginStreaming()
        case "message.delta":
            if streamingItemID == nil { beginStreaming() }
            if statusLine != "Writing…" { statusLine = "Writing…" }   // the Live Activity follows this
            let delta = p["text"]?.stringValue ?? ""
            streamedCharactersThisTurn += delta.count
            assembler.appendDelta(delta)
            scheduleStreamingUpdate()
            if !delta.isEmpty { NotificationCenter.default.post(name: .hermesStreamDelta, object: nil, userInfo: ["storedID": storedID, "count": delta.count, "text": delta]) }
        case "reasoning.delta":
            if streamingItemID == nil { beginStreaming() }
            if statusLine != "Thinking…" { statusLine = "Thinking…" }
            assembler.appendReasoning(p["text"]?.stringValue ?? "")
            scheduleStreamingUpdate()
        case "thinking.delta":
            // The gateway's wait and spinner notices, not the model's reasoning: the status line
            // says so, the card stays the model's own thinking.
            if streamingItemID == nil { beginStreaming() }
            if statusLine != "Thinking…" { statusLine = "Thinking…" }
        case "reasoning.available":
            // Despite its name this is the reply's own text again (its first 500 characters),
            // sent after each model response: it put the opening of the answer, a table cut off
            // halfway, in the Reasoning card. The reply streams and completes on its own events.
            break
        case "message.interim":
            let text = p["text"]?.stringValue ?? ""
            if p["already_streamed"]?.boolValue == true { finishStreaming(finalText: text.isEmpty ? nil : text) }
            else if !text.isEmpty {
                finishStreaming(finalText: nil)
                items.append(TranscriptItem(id: UUID().uuidString, kind: .assistant(text: text, reasoning: nil, streaming: false)))
            }
        case "message.complete":
            let text = p["text"]?.stringValue
            let lastAssistantIndex = finishStreaming(finalText: text, gatewayReasoning: p["reasoning"]?.stringValue,
                                                     previewed: p["response_previewed"]?.boolValue == true)
            if let spoken = text, !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, p["status"]?.stringValue != "interrupted" {
                NotificationCenter.default.post(name: .hermesReplyCompleted, object: nil, userInfo: ["storedID": storedID, "text": spoken])
            }
            if let u = try? p["usage"]?.decode(Usage.self) { usage = u }
            triggerContextBreakdown()
            if let idx = lastAssistantIndex, let started = turnStartedAt {
                items[idx].stats = TurnStats.make(outputBefore: outputTokensAtTurnStart, outputAfter: usage?.output,
                                                  streamedCharacters: streamedCharactersThisTurn + (text?.count ?? 0),
                                                  seconds: Date().timeIntervalSince(started))
            }
            turnStartedAt = nil
            let status = p["status"]?.stringValue
            if let err = Self.turnFailure(p) { appendError(err) }
            // The gateway's own "Operation interrupted." message is shown as a card that says as much.
            else if status == "interrupted", InterruptedTurn.parse(text ?? "") == nil { items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: "Interrupted", symbol: "stop.circle"))) }
            if let w = p["warning"]?.stringValue, !w.isEmpty { say(w, .other) }
            // A finished turn waits for nothing: a card still showing was answered elsewhere.
            for card in cards { settleElsewhere(card) }
            endPhase = (status == "error" || p["error"]?.stringValue?.isEmpty == false) ? "error" : "done"
            let finalPhase = endPhase
            isRunning = false
            statusLine = nil
            activityEndTask?.cancel(); activityEndTask = nil
            activity.end(for: self, phase: finalPhase)
            runtime.cardNotifier?.turnFinished(chat: self, error: Self.turnFailure(p))
            saveTranscriptCache()
            drainQueue()
        case "session.usage":
            if let u = try? p["usage"]?.decode(Usage.self) { usage = u; activity.update(for: self, attention: !cards.isEmpty) }
        case "session.info":
            // Hermes's session authority's are mostly partial (a claim's: the running state, the generation, the
            // revision), so they're merged; the old wire's are the whole projection, taken as they are (#666).
            if let i = try? p.decode(SessionLiveInfo.self) {
                info = runtime.sessionAuthority ? SessionLiveInfo.merging(info, i) : i
                if let t = i.title, !t.isEmpty { title = t }; if let r = i.running { gatewaySays(running: r, in: p) }
                if let u = i.usage, (u.contextMax ?? 0) > 0 { usage = u }
            }
            if runtime.sessionAuthority {
                noteGeneration(p["execution_generation"]?.intValue); noteRevision(p["revision"]?.intValue)
                showOthersPrompts(p["pending"]?.arrayValue ?? [])
                noteLost(in: p)
            }
        case "session.updated":
            // Hermes's session authority's receipt for an applied edit, sent to the chat's viewers: its fences, and a
            // rename's title as the gateway stored it. Its other fields aren't read.
            guard runtime.sessionAuthority else { break }
            noteGeneration(p["execution_generation"]?.intValue)
            noteRevision(p["revision"]?.intValue)
            if let t = p["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { title = t }
        case "session.replay_gap":
            // This socket's subscription to the chat ended (its backlog overflowed); the socket itself is up.
            noteReplayGap()
        case "session.title":
            if let t = p["title"]?.stringValue { title = t }
        case "status.update":
            let kind = p["kind"]?.stringValue ?? ""
            let text = p["text"]?.stringValue ?? ""
            if kind == "compacting" { items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: text.isEmpty ? "Compressing context…" : text, symbol: "arrow.down.right.and.arrow.up.left"))) }
            else { statusLine = text.isEmpty ? nil : text }
        case "tool.start":
            let id = p["tool_id"]?.stringValue ?? UUID().uuidString
            let act = ToolActivity(id: id, name: p["name"]?.stringValue ?? "tool", context: p["context"]?.stringValue ?? p["preview"]?.stringValue, argsText: p["args_text"]?.stringValue ?? p["args"]?.prettyPrinted)
            let itemID = "tool-\(id)"
            toolIndex[id] = itemID
            sealStreamingForTool()
            items.append(TranscriptItem(id: itemID, kind: .tool(act)))
            currentToolName = act.name
            statusLine = "Running \(act.displayName)…"
            activity.update(for: self, attention: false, detail: "Running \(act.displayName)")
        case "tool.generating":
            statusLine = "Preparing \(p["name"]?.stringValue ?? "tool")…"
        case "tool.complete":
            let id = p["tool_id"]?.stringValue ?? ""
            currentToolName = nil
            // Rows a turn's events are about sit at the end: looked for from there (from the
            // top, each of a long turn's hundreds of tool calls walked the whole thread).
            if let itemID = toolIndex[id], let idx = items.lastIndex(where: { $0.id == itemID }), case .tool(var act) = items[idx].kind {
                act.status = .done
                act.summary = p["summary"]?.stringValue
                act.resultText = p["result_text"]?.stringValue ?? p["result"]?.stringValue ?? p["result"].map { $0.isNull ? "" : $0.prettyPrinted }
                act.durationSeconds = p["duration_s"]?.doubleValue
                items[idx].kind = .tool(act)
            }
            statusLine = "Thinking…"
        case "tool.output_risk":
            let id = p["tool_id"]?.stringValue ?? ""
            if let itemID = toolIndex[id], let idx = items.lastIndex(where: { $0.id == itemID }), case .tool(var act) = items[idx].kind {
                act.risk = p["risk"]?.stringValue
                items[idx].kind = .tool(act)
            }
        case let t where t.hasPrefix("subagent."):
            updateSubagent(t, p)
        case "error":
            streamFlush?.cancel(); streamFlush = nil
            appendError(p["message"]?.stringValue ?? "Unknown error")
            endPhase = "error"
            isRunning = false
            activityEndTask?.cancel(); activityEndTask = nil
            activity.end(for: self, phase: "error")
        case "notice":
            items.append(TranscriptItem(id: UUID().uuidString, kind: .system(text: p["message"]?.stringValue ?? "", symbol: "info.circle")))
        case "notification.show":
            if let t = p["text"]?.stringValue, !t.trimmingCharacters(in: .whitespaces).isEmpty { say(t, .notice(key: p["key"]?.stringValue)) }
        case "notification.clear":
            let key = p["key"]?.stringValue
            // The gateway takes back its own notice with that key, and nobody else's words.
            unsay { if case .notice(let its) = $0 { key == nil || its == nil || its == key } else { false } }
        case "approval.request", "clarify.request":
            // Hermes's session authority asks by event, not by request (#665).
            guard runtime.sessionAuthority, var card = Self.promptCard(p, sessionID: runtimeID) else { break }
            noteGeneration(card.generation)
            guard !removedHere(card.id, since: .distantPast), (card.generation ?? 0) >= (executionGeneration ?? 0) else { break }
            // The authority's approval names no tool. It's asked from inside a tool call whose start this chat has,
            // so the one tool still running is the one asking; with none or several, the card has no tool line (#666).
            if card.method == "approval", let tool = soleRunningTool(), case .object(var params) = card.params, params["tool_name"] == nil {
                params["tool_name"] = .string(tool)
                card.params = .object(params)
            }
            addCard(card)
        case "approval.settled", "clarify.settled":
            // Answered here, the card went already; answered elsewhere, timed out or its turn over, it goes now.
            guard runtime.sessionAuthority, let id = p["prompt_id"]?.stringValue, let card = cards.first(where: { $0.id == id }) else { break }
            settleElsewhere(card)
        case "request.cancel":
            cancelCard(id: p["id"]?.stringValue ?? "", reason: p["reason"]?.stringValue ?? "cancelled")
        case "session.reclaimed":
            streamFlush?.cancel(); streamFlush = nil
            stale = true
            // This device's own reply is over with it, however a call that's still out for it is answered.
            startedHere = false
            isRunning = false
            letGo = true
            timesLetGo += 1
            let words = "The gateway reclaimed this session (\(p["reason"]?.stringValue ?? "idle")). It will resume on your next message."
            letGoWords.formUnion([words, Self.closedAgainLine])
            // What a pick was asked about is over with the live id: its yes would go nowhere.
            if pendingModelConfirmation != nil {
                cancelModelConfirmation()
                say(Self.offerGoneLine, .done)
            }
            say(words, .letGo)
            // Held behind a message that has gone: nobody is left to send it.
            if setOut == nil, attachAsked == nil { giveBackHeld(Self.closedAgainLine) }
        case "session.resume_progress":
            statusLine = p["message"]?.stringValue
        case "review.summary", "todo.updated", "voice.status", "voice.transcript", "reaction", "message.reaction", "skin.changed":
            break
        default:
            log.debug("unhandled event \(ev.type, privacy: .public)")
        }
    }

    /// Whether an event is about this live id. One that was held can be about an earlier one of the chat's.
    private nonisolated static func isAbout(_ liveID: String, _ ev: GatewayEvent) -> Bool {
        (ev.payload["session_id"]?.stringValue ?? ev.sessionID) == liveID
    }

    /// An event held while a snapshot was made that came before the reply of the one applied
    /// (`heldShownBySnapshot`). What it did to the thread, the cards and whether the turn runs,
    /// the snapshot shows; the rest is still done. Left out with it, a turn that ended then
    /// never sent the message queued behind it and voice, Siri and the watch never heard its
    /// reply; a question withdrawn then kept its waiter here for good, and its card when the
    /// snapshot left it up; a card the snapshot left up outlived the turn it waited on.
    /// `arrivedAt`: when the event came here.
    private func handleShownBySnapshot(_ ev: GatewayEvent, arrivedAt: Date) {
        let p = ev.payload
        switch ev.type {
        case "message.delta":
            // Hands-free speaks a reply as it streams.
            let delta = p["text"]?.stringValue ?? ""
            if !delta.isEmpty { NotificationCenter.default.post(name: .hermesStreamDelta, object: nil, userInfo: ["storedID": storedID, "count": delta.count, "text": delta]) }
        case "message.complete":
            let text = p["text"]?.stringValue
            if let spoken = text, !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, p["status"]?.stringValue != "interrupted" {
                NotificationCenter.default.post(name: .hermesReplyCompleted, object: nil, userInfo: ["storedID": storedID, "text": spoken])
            }
            if let u = try? p["usage"]?.decode(Usage.self) { usage = u }
            triggerContextBreakdown()
            if let w = p["warning"]?.stringValue, !w.isEmpty { say(w, .other) }
            // Its timing and its sealed text are not the next turn's.
            turnStartedAt = nil
            sealedTurnText = ""
            // The snapshot may have the next turn running already; if not, this one ends here.
            if !isRunning {
                startedHere = false
                statusLine = nil
                settleLeftUpBySnapshot(upBefore: arrivedAt)
                activityEndTask?.cancel(); activityEndTask = nil
                activity.end(for: self, phase: (p["status"]?.stringValue == "error" || p["error"]?.stringValue?.isEmpty == false) ? "error" : "done")
            }
            runtime.cardNotifier?.turnFinished(chat: self, error: Self.turnFailure(p))
            drainQueue()
        case "error":
            if !isRunning {
                startedHere = false
                settleLeftUpBySnapshot(upBefore: arrivedAt)
                activityEndTask?.cancel(); activityEndTask = nil
                activity.end(for: self, phase: "error")
            }
        case "request.cancel":
            // A withdrawn request never comes back. Its card went with the snapshot, which no
            // longer lists it, and whoever waits on it here is let go; or it is still shown, the
            // snapshot read before the withdrawal or asked for before the question came, and it
            // goes now.
            cancelCard(id: p["id"]?.stringValue ?? "", reason: p["reason"]?.stringValue ?? "cancelled")
        case "session.reclaimed":
            // Only when the snapshot is of the session that went: a resume after it is on a new one.
            if Self.isAbout(runtimeID, ev) { handle(event: ev) }
        case "session.usage", "notification.show", "notification.clear", "approval.settled", "clarify.settled":
            handle(event: ev)
        default:
            // The rest change only what the snapshot shows.
            break
        }
    }

    /// The turn ended before the reply of the snapshot applied (its end came here at `end`),
    /// and the snapshot has nothing running: a card it left up only for being asked after it
    /// was asked for (`leftUpBySnapshot`), up before that end came, waited on that turn and goes
    /// as at a turn's end (`settleElsewhere`). One asked since is the next turn's, which the
    /// gateway had not begun when it read the snapshot: taken down with the turn before it, the
    /// bot waited on it with nothing on screen to answer.
    private func settleLeftUpBySnapshot(upBefore end: Date) {
        for card in cards where leftUpBySnapshot.contains(card.id) && (cardShownAt[card.id] ?? .distantPast) < end { settleElsewhere(card) }
    }

    /// One row per helper, made on whichever `subagent.*` event comes first and kept up to date
    /// by the rest (the official TUI does the same). The row used to be made on `start` and
    /// touched again only on `complete`, so a helper's tools and progress went nowhere.
    private func updateSubagent(_ type: String, _ p: JSONValue) {
        let rowID = SubagentActivity.rowID(for: p) ?? "sub-" + UUID().uuidString
        let idx = items.lastIndex { $0.id == rowID }
        let current: SubagentActivity? = idx.flatMap { if case .subagent(let a) = items[$0].kind { return a }; return nil }
        let act = SubagentActivity.applying(type, p, to: current)
        if let idx { items[idx].kind = .subagent(act) } else {
            // As with a tool call: what the bot says after its helpers goes in a new bubble below them.
            sealStreamingForTool()
            items.append(TranscriptItem(id: rowID, kind: .subagent(act)))
        }
    }

    /// The gateway repeats the same failure on agent init, on the turn and on completion; keep one row.
    private func appendError(_ text: String) {
        if let last = items.last, case .error(let t) = last.kind, t == text { return }
        items.append(TranscriptItem(id: UUID().uuidString, kind: .error(text: text)))
    }

    /// The messages that an attach's answer has in `pending` alone, since the bot hasn't written them down yet. The answer's rows take the place of
    /// those here, so each such message keeps the row it had, or gets one (#1081). Whether it's written down goes by the ids it was sent and taken
    /// under, which its stored row carries, and not by its words: the same ones can be sent twice in a row. One that's in neither is gone.
    private func putPending(of r: JSONValue, from shown: [TranscriptItem]) {
        let stored = Set((r["messages"]?.arrayValue ?? []).flatMap(Self.sentAs))
        for entry in r["pending"]?.arrayValue ?? [] {
            guard let admission = entry["admission_id"]?.stringValue, ["queued", "started"].contains(entry["status"]?.stringValue) else { continue }
            let ids = [admission, entry["input_id"]?.stringValue ?? admission], row = shown.first { ids.contains($0.id) || $0.id == shownAdmissions[admission] }
            shownAdmissions[admission] = stored.isDisjoint(with: ids) ? row?.id : admission
            // A stored message was taken for this one by its words and has its row's id (`keepingIDs`). One that names its own ids is another message.
            // It gets a new id: one made of this row's could be there already, from an earlier attach.
            if let row, shownAdmissions[admission] == row.id, let i = items.firstIndex(where: { $0.id == row.id }), let n = items[i].rowID, r["messages"]?.arrayValue?.contains(where: { $0["row_id"]?.intValue == n && !Self.sentAs($0).isEmpty }) == true { items[i].id = UUID().uuidString }
            if let row, shownAdmissions[admission] == row.id, !items.contains(where: { $0.id == row.id }) { items.append(row) }
            showOthersPrompts([entry])
        }
    }

    /// The ids a stored message was sent and taken under: its own, and with several sent as one turn each one's.
    private nonisolated static func sentAs(_ message: JSONValue) -> [String] {
        let more = message["display_metadata"]
        return ([message["message_id"], more?["submission_id"]] + (more?["submission_ids"]?.arrayValue ?? [])).compactMap { $0?.stringValue }
    }

    /// Hermes's session authority lists a session's pending admissions to every viewer in `session.info`, each with its
    /// public `text` and the `input_id` its sender named it by; the claim's `message.start` carries nothing of a person's
    /// prompt. So a prompt another client sent shows here only from that list: once its entry reads `started`, as an
    /// ordinary user row, one per admission, never this chat's own, in front of the reply its claim began. A prompt this
    /// chat already shows for the turn (a snapshot's inflight one: the last user row, with no finished reply after it)
    /// is taken as the admission's row. Queued entries wait for their claim, and a steering one (a queued admission in
    /// transfer to the running turn, which reads `started` too) is never shown: it is a steer, not a turn's prompt.
    /// Neither is what no person wrote, by the entry's own `automation` or its `display_kind` "hidden" (#1081).
    private func showOthersPrompts(_ pending: [JSONValue]) {
        for entry in pending {
            guard entry["status"]?.stringValue == "started", entry["steering"]?.boolValue != true,
                  entry["automation"]?.boolValue != true, entry["display_kind"]?.stringValue != "hidden",
                  let admission = entry["admission_id"]?.stringValue, !admission.isEmpty,
                  shownAdmissions[admission] == nil, let text = entry["text"]?.stringValue, !text.isEmpty else { continue }
            if let input = entry["input_id"]?.stringValue, sentInputIDs.contains(input) { continue }
            if let last = items.lastIndex(where: { if case .user = $0.kind { return true }; return false }),
               case .user(let shownText, _) = items[last].kind, shownText == text,
               !items[(last + 1)...].contains(where: { if case .assistant(let t, _, let streaming) = $0.kind { return !streaming && !t.isEmpty }; return false }) {
                shownAdmissions[admission] = items[last].id
                continue
            }
            let row = TranscriptItem(id: "pending-user-\(admission)", kind: .user(text: text, attachments: []))
            shownAdmissions[admission] = row.id
            if let s = streamingItemID, let i = items.firstIndex(where: { $0.id == s }) { items.insert(row, at: i) } else { items.append(row) }
        }
    }

    private func beginStreaming() {
        streamFlush?.cancel(); streamFlush = nil
        if streamingItemID == nil && !isRunning { sealedTurnText = "" }
        if turnStartedAt == nil {
            turnStartedAt = Date()
            outputTokensAtTurnStart = usage?.output
            streamedCharactersThisTurn = 0
        }
        assembler.start()
        isRunning = true
        let id = "stream-\(UUID().uuidString)"
        streamingItemID = id
        items.append(TranscriptItem(id: id, kind: .assistant(text: "", reasoning: nil, streaming: true)))
        statusLine = "Thinking…"
        activity.start(for: self)
    }

    /// How long the streaming row waits for more before it is redrawn. Every redraw parses and
    /// lays out the whole reply so far, so a long one (a report of tens of kilobytes at the end
    /// of a long turn) took the main thread for most of each 40 ms and the app stopped answering
    /// taps; the wait grows with the reply, keeping the cost per second about level. A short
    /// reply still comes in about 25 times a second.
    nonisolated static func streamingInterval(utf8Count: Int) -> Duration {
        .milliseconds(min(250, max(40, utf8Count / 128)))
    }

    private func scheduleStreamingUpdate() {
        guard streamFlush == nil else { return }
        // Nobody sees the thread while the app is away, but each redraw of a long reply still
        // parsed and laid out all of it, and in the background (where the parsed copies are let
        // go) that kept the main thread so busy that the system's "time is up" for the app's
        // background time could not be answered: the app was ended ("crashed in background").
        // The text keeps gathering; the row is drawn once on the way back (`cameBack`). The Live
        // Activity, which is on screen meanwhile, still hears about the turn once a second.
        if runtime.isAway {
            if Date().timeIntervalSince(lastActivityUpdate) > 1 { lastActivityUpdate = Date(); activity.update(for: self, attention: !cards.isEmpty) }
            return
        }
        let wait = Self.streamingInterval(utf8Count: assembler.text.utf8.count + assembler.reasoning.utf8.count)
        streamFlush = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            self.streamFlush = nil
            self.updateStreamingItem()
        }
    }

    /// The app is back in front: the reply that streamed while it was away is drawn, and the
    /// views are told of everything else that changed meanwhile, in one update.
    func cameBack() {
        catchingUp = false
        if streamingItemID != nil, streamFlush == nil { updateStreamingItem() }
        tellOwedChanges()
    }

    private func updateStreamingItem() {
        streamFlush?.cancel(); streamFlush = nil
        guard let id = streamingItemID, let idx = items.lastIndex(where: { $0.id == id }) else { return }
        items[idx].kind = .assistant(text: assembler.text, reasoning: assembler.reasoning.isEmpty ? nil : assembler.reasoning, streaming: true)
        if let started = turnStartedAt, Date().timeIntervalSince(lastStatsUpdate) > 0.5 {
            lastStatsUpdate = Date()
            items[idx].stats = TurnStats.make(outputBefore: nil, outputAfter: nil, streamedCharacters: streamedCharactersThisTurn, seconds: Date().timeIntervalSince(started))
        }
        // Keep the Live Activity's token count and elapsed state fresh: about once a second while streaming.
        if Date().timeIntervalSince(lastActivityUpdate) > 1 { lastActivityUpdate = Date(); activity.update(for: self, attention: false) }
    }

    private func sealStreamingForTool() {
        streamFlush?.cancel(); streamFlush = nil
        guard let id = streamingItemID, let idx = items.lastIndex(where: { $0.id == id }) else { return }
        sealedTurnText += assembler.text
        // A step that only thought keeps its row, the Reasoning card alone (`isThinkingOnly`):
        // taken out here, a step's reasoning went the moment its tool began (#424).
        if assembler.text.isEmpty && assembler.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.remove(at: idx) } else {
            items[idx].kind = .assistant(text: assembler.text, reasoning: assembler.reasoning.isEmpty ? nil : assembler.reasoning, streaming: false)
        }
        streamingItemID = nil
        assembler.reset()
    }

    /// Returns the index of the turn's final assistant bubble, if one is on screen.
    @discardableResult
    private func finishStreaming(finalText: String?, gatewayReasoning: String? = nil, previewed: Bool = false) -> Int? {
        streamFlush?.cancel(); streamFlush = nil
        // The final reply already went out as an interim message (some runtimes send every
        // finished message that way) and nothing streamed since: the gateway says so with
        // `response_previewed`, and the bubble on screen is the reply. Appending it again showed
        // the answer twice.
        if previewed, let finalText, assembler.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let idx = items.lastIndex(where: { if case .assistant(let t, _, false) = $0.kind { return !t.isEmpty }; return false }),
           case .assistant(let shown, _, _) = items[idx].kind,
           shown.trimmingCharacters(in: .whitespacesAndNewlines) == finalText.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let id = streamingItemID { items.removeAll { $0.id == id } }
            streamingItemID = nil
            sealedTurnText = ""
            assembler.reset()
            return items.lastIndex { if case .assistant(let t, _, false) = $0.kind { return !t.isEmpty }; return false }
        }
        // `finalText` is the whole assistant turn. When tool calls split the stream, the leading
        // part is already on screen in earlier bubbles, so only the remainder belongs in the
        // trailing one — otherwise the entire reply is rendered twice.
        let tail = finalText.map { StreamAssembler.tail(ofFinalText: $0, alreadySealed: sealedTurnText) }
        var result: Int?
        if let id = streamingItemID, let idx = items.lastIndex(where: { $0.id == id }) {
            let streamed = assembler.text
            let text = assembler.complete(finalText: tail)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.remove(at: idx) }
            else {
                // An answer that came as reasoning (the gateway promoted it) is the reply, not a card.
                let reasoning = StreamAssembler.settledReasoning(streamedText: streamed, reasoning: assembler.reasoning, finalText: text, gatewayReasoning: gatewayReasoning)
                items[idx].kind = .assistant(text: text, reasoning: reasoning, streaming: false); result = idx
            }
        } else if let tail, !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(TranscriptItem(id: UUID().uuidString, kind: .assistant(text: tail, reasoning: nil, streaming: false)))
            result = items.count - 1
        }
        if result == nil { result = items.lastIndex { if case .assistant = $0.kind { return !$0.isThinkingOnly }; return false } }
        streamingItemID = nil
        sealedTurnText = ""
        assembler.reset()
        return result
    }
}
