import Foundation
import Observation
import OSLog

/// One "New chat" target's create (t_d9e40a18): whoever asks first creates, and whoever asks
/// again while it is still running waits for that SAME create instead of sending another
/// `session.create`. A create whose outcome is still UNKNOWN (a timeout: the request may have
/// landed) can be run again on the SAME chat, so the retry carries the same
/// `idempotency_key` and the owner answers the original draft instead of a second one.
@MainActor final class NewChatRace {
    let session: ChatSession
    private var settled: Result<Void, Error>?
    private var running = false
    private var waiters: [CheckedContinuation<Result<Void, Error>, Never>] = []

    init(session: ChatSession) { self.session = session }

    /// The first caller creates. One that arrives while it runs waits; one that arrives after
    /// an UNKNOWN failure retries the same create. A settled SUCCESS never runs again.
    func run(cwd: String?) async {
        guard !running else { return }
        if case .success = settled { return }
        if case let .failure(error) = settled, !GatewayRuntime.unknownCreateFailure(error) { return }
        settled = nil
        running = true
        do {
            try await session.create(cwd: cwd)
            settled = .success(())
        } catch {
            settled = .failure(error)
        }
        running = false
        settleWaiters()
    }

    func wait() async -> Result<Void, Error> {
        if let settled { return settled }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func settleWaiters() {
        guard let settled else { return }
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: settled) }
    }
}

/// Everything live for the active gateway: REST client, WebSocket, profiles, open chats and pending attention.
@MainActor
@Observable
public final class GatewayRuntime {
    public let connection: GatewayConnection
    /// How this runtime reaches its gateway: the network, or in process for the demo.
    public let transport: GatewayTransport
    /// The demo (#392): nothing it does is saved or synced. The one check every persistence path asks: the demo
    /// connection, or any runtime on the in-process demo transport (onboarding's tour makes one of its own, #388).
    public var isEphemeral: Bool { connection.isDemo || transport.isInProcess }
    /// Where this runtime keeps files for the moment (staged attachments, downloads, fetched pictures): the system's
    /// temporary folder, or for the demo a folder of its own that `stop()` removes, so leaving the demo leaves no file.
    public let scratchDirectory: URL
    /// Pictures and files fetched for the chats: the shared cache, or for the demo one in `scratchDirectory`.
    public let media: MediaStore
    /// The address in use: the gateway's own, or for a gateway with a backup address (#283) the
    /// one that answered when the socket last connected.
    public private(set) var address: GatewayURL
    /// The address in use in words, for where the gateway is named; nil with only one address.
    public var addressLabel: String? { connection.alternate == nil ? nil : AddressChooser.label(for: address) }
    /// Tests stand in for the status probe here; nil asks the addresses themselves.
    public var addressProbe: AddressChooser.Probe?
    private let addressMemory = AddressMemory()
    /// The chosen address's index and identity, kept once the socket has opened with it.
    private var chosenAddress: AddressChooser.Choice?
    private var pathWatch: Task<Void, Never>?
    /// The status probe's session: one for the runtime's life, invalidated in `stop()`.
    private var probeSession: URLSession?
    public private(set) var secrets: GatewaySecrets
    public let api: HermesAPI
    public private(set) var socket: GatewaySocket!
    private let store: ConnectionStore
    private let log = Logger(subsystem: "Vory", category: "runtime")

    public var socketState: SocketState = .idle
    /// Goes up when groups may have moved: with each word of the gateway, and as words can have been missed. Whoever shows groups reads them
    /// again when it's another number than their last read began with (`BotsKept.followGroups`).
    public internal(set) var groupsMoved = 0
    /// The app is out of sight (the phone's app in the background): streaming replies gather
    /// their text without being redrawn, and are drawn once when it comes back.
    public var isAway = false {
        didSet {
            if isAway, !oldValue {
                awaySince = Date()
                // Away, the chats' re-attach tries and clock stop (#641).
                for chat in registry.all { chat.wentAwayForReattach() }
            }
            guard oldValue, !isAway else { return }
            // Away long enough for the network under the REST session to have changed (#423): its connections are
            // made afresh before anything is asked of them.
            if let since = awaySince, Date().timeIntervalSince(since) >= Self.awayResetAfter {
                Task { [api] in await api.resetSession() }
            }
            awaySince = nil
            // Suspension can miss sessions.changed even without a socket-state change.
            botChats.noteChange()
            groupsMoved += 1
            owedListRefresh = true
            // The chats' views catch up once, when the app says (`scheduleCatchUp`); they stay
            // held until then, so a live change meanwhile does not have them catch up early.
            for chat in registry.all { chat.beginCatchUp() }
            let catchUp: @MainActor () -> Void = { [weak self] in
                guard let self, !self.isAway else { return }
                for chat in self.registry.all { chat.cameBack() }
            }
            if let scheduleCatchUp { scheduleCatchUp(catchUp) } else { catchUp() }
            // A socket that died quietly while the app was away is found out now, not at the
            // next heartbeat (see `GatewaySocket.checkAlive`). One between attempts tries now (#641).
            Task { [socket] in await socket?.checkAlive(); await socket?.retryNow() }
            // A chat still not attached counts its trouble from now, and is tried at once (#641).
            for chat in registry.all { chat.cameBackForReattach() }
            reattachChats(all: false)
            // What was owed while away, once, after the return's animation (the foreground
            // transition is where the watchdog counts the main thread's seconds).
            owedFlush?.cancel()
            owedFlush = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled, !self.isAway else { return }
                self.payOwedRefreshes()
            }
        }
    }
    /// When the app went out of sight, and how long it must have been away for the REST session to be replaced.
    private var awaySince: Date?
    static let awayResetAfter: TimeInterval = 60

    /// When the chats' views catch up after a return: at once when not set (the Mac's wake, the
    /// tests). The phone runs it just after the return's first frame, out of the scene update,
    /// whose stretch on the main thread it lengthened by drawing the turn that ended away (#371).
    public var scheduleCatchUp: (@MainActor (@escaping @MainActor () -> Void) -> Void)?

    /// Refreshes held back while away (`publishSnapshot`, the sessions-changed notice): a long
    /// turn sends a sessions.changed with every flush, and each one fetched the list, read and
    /// wrote the widget snapshot in the Keychain, reloaded the widgets, and reloaded the chat
    /// list with its Siri and Spotlight catalogs, all on a main thread the system wants quiet
    /// in the background (#371: a quarter to half a core for as long as the turn ran).
    private(set) var owedSnapshot = false
    private(set) var owedSessionsRefresh = false
    private(set) var owedListRefresh = false
    private var owedFlush: Task<Void, Never>?

    private func payOwedRefreshes() {
        if owedListRefresh {
            owedListRefresh = false
            // The grouping too, as the live `sessions.changed` handler below asks for it.
            NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
            projects.requestTree()
        }
        if owedSnapshot { publishSnapshot(refreshSessions: owedSessionsRefresh) }
    }
    /// False where no socket is opened at all (a watch going through its iPhone): start,
    /// reconnect and new credentials leave it closed, and the capability probe skips it.
    public var socketEnabled = true
    /// Whether a sessions list that came back over HTTP counts as reachable for the widget
    /// snapshot (the watch, whose socket is often not allowed to open), not the socket alone.
    public var httpCountsAsOnline = false
    /// Whether this client reaches the gateway through a relay (the watch's iPhone); the
    /// complications then leave the refresh to the app, as they cannot go that way.
    public var throughRelay = false
    private var lastListAnswered = false
    public var profiles: [ProfileInfo] = []
    public var selectedProfile: String? {
        didSet {
            var c = connection; c.lastProfile = selectedProfile; store.updateMetadata(c)
            if oldValue != selectedProfile { Task { await refreshCapabilities() } }
        }
    }
    public var hasBotMode = false
    /// The folder the Companion and its files are in, whichever bot is in use: the gateway's own, or the one its Companion was
    /// put into by hand. Learned once the gateway has said which bot it runs as. A bot's own folder is `botHome`.
    public var profileHome: String?
    /// The folder of the bot the gateway runs as, by its own word. Nil as long as it hasn't said, or its list of bots isn't there.
    public private(set) var ownHome: String?
    /// Whether the Companion hears of this bot's chats. On Hermes's session authority those are only the ones of the bot the
    /// gateway runs as. `ifUnknown`: the answer as long as nobody knows which one that is.
    public func companionHears(_ bot: String, ifUnknown: Bool = false) -> Bool { !sessionAuthority || ownHome.map { own in bot == profiles.first { $0.path == own }?.name } ?? ifUnknown }
    /// The folder of the bot in use, or the gateway's while its list doesn't say.
    public var botHome: String? {
        let own = profiles.first { $0.name == selectedProfile }?.path
        return own?.isEmpty == false ? own : profileHome
    }
    public var lastError: String?
    /// The open chats that have a card waiting for the user, in the order they began to wait.
    public private(set) var chatsWaiting: [ChatSession] = []
    /// Their stored session ids, kept beside them: a row that looks for its own goes through no chats.
    public private(set) var needsAttention: Set<String> = []
    /// The launch or a bot just picked asked for its things with no connection, or lost it on the way. The next one is asked.
    private var owedCapabilities = false
    /// Not private so a test can put a chat in it without a gateway and route events to it.
    var registry = ChatRegistry<ChatSession>() {
        didSet { forgetClosedWaiting() }
    }
    /// A "New chat" that has not answered yet, by target (t_d9e40a18): a second "New chat"
    /// for the SAME folder and bot joins the create in flight instead of minting another
    /// draft. Removed once the create has answered — an UNKNOWN outcome (a timeout) keeps it,
    /// so a retry re-sends that same create with the same `idempotency_key`.
    var newChatRaces: [String: NewChatRace] = [:]
    /// Every open chat, in the order it was opened.
    public var chats: [ChatSession] { registry.all }
    /// This gateway answered `session.undo` with "unknown method": a Hermes without it, where a sent message can't be
    /// taken back, so a bubble offers Copy to message instead of Edit & resend (#556). Learnt from that answer, never
    /// guessed from a version.
    public var undoUnsupported = false
    private var globalEventTask: Task<Void, Never>?
    /// Platform hooks, set by the app that owns this runtime.
    public var pushRegistrar: (any PushRegistrationSyncing)?
    public var cardNotifier: (any CardNotifying)?
    public var activityReporterFactory: @MainActor () -> any TurnActivityReporting = { NoTurnActivity() }
    /// Restart / update runs for this gateway; shared by the System screen and the "restart required" callout.
    public let maintenance = MaintenanceModel()
    /// The dashboard's "Restart required" message when it is serving stale code, else nil. Hermes only
    /// reports this from /api/model/options, so it is probed on connect, profile change and reconnect
    /// rather than discovered by surprise when the model picker opens.
    public var restartRequired: String?

    /// The gateway's projects for the selected bot, and which chat is in which.
    public let projects = ProjectsStore()
    /// The gateway's kanban board (its bundled plugin), when it has one.
    public let kanban = KanbanStore()
    /// Which chats are a bot's Bot Chat, and what isn't done to one.
    public let botChats = BotChats()
    /// What the list of bots shows beside that.
    public let botsKept = BotsKept()
    /// Speech in and out, by the Speech setting: the gateway's providers or this device's engines.
    public let voice = VoiceEngine()

    public init(connection: GatewayConnection, store: ConnectionStore, transport: GatewayTransport = .network) {
        self.connection = connection
        self.transport = transport
        self.store = store
        let ephemeral = connection.isDemo || transport.isInProcess
        if ephemeral {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vory-demo-" + UUID().uuidString, isDirectory: true)
            scratchDirectory = scratch
            media = MediaStore(directory: scratch.appendingPathComponent("media", isDirectory: true))
        } else {
            scratchDirectory = FileManager.default.temporaryDirectory
            media = .shared
        }
        let loadedSecrets = store.secrets(for: connection.id)
        self.secrets = loadedSecrets
        self.selectedProfile = connection.lastProfile
        let addresses = connection.addresses
        let first = AddressMemory().lastGood(for: connection.id).flatMap { addresses.indices.contains($0) ? addresses[$0] : nil } ?? connection.gateway
        self.address = first
        self.api = HermesAPI(gateway: first, signer: RequestSigner(authMode: connection.authMode, secrets: loadedSecrets), urlSession: transport.makeHTTPSession(), makeSession: { [transport] in transport.makeHTTPSession() },
                              downloadDirectory: ephemeral ? scratchDirectory : nil)
        self.socket = GatewaySocket(
            urlProvider: { [weak self] in
                guard let self else { throw SocketError.cancelled }
                return try await self.websocketURL()
            },
            // One trip to the main actor per batch, not per event (see `GatewayEventBatch`).
            onEvents: { [weak self] batch in Task { @MainActor in self?.handle(batch: batch.take()) } },
            onState: { [weak self] s in Task { @MainActor in
                guard let self else { return }
                let wasOpen = self.socketState.isOpen
                self.socketState = s
                if !wasOpen, s.isOpen { self.rememberAddress() }
                // What changes from here on isn't heard, and what this connection said is over.
                if wasOpen, !s.isOpen { self.botChats.noteDropped(); self.groupsMoved += 1 }
                // The chats lost their live attach with it: each waits for the socket (#641).
                if wasOpen, !s.isOpen { for chat in self.registry.all { chat.socketWent() } }
                // The status widget shows whether the gateway is reachable: tell it on every flip.
                // Where HTTP counts too (the watch), a socket that closed asks HTTP afresh rather
                // than keep the last answer.
                if wasOpen != s.isOpen { self.publishSnapshot(refreshSessions: wasOpen && self.httpCountsAsOnline) }
            } },
            onServerRequest: { [weak self] req in
                guard let self else { return nil }
                // What a person answered has left already (`ChatSession.respond`). Only the empty answer to a request
                // that's over goes from here.
                guard let answer = await self.answer(serverRequest: req), answer == .null else { return nil }
                return answer
            },
            onReconnected: { [weak self] in await self?.didReconnect() },
            onFirstConnected: { [weak self] in Task { await self?.didConnectFirst() } },
            ticketed: connection.authMode.usesBearer,
            makePipe: { [transport] in transport.makeFramePipe($0, nil) })
        botChats.gateway = BotChats.Gateway(
            list: { [weak self] timeout in
                guard let socket = self?.socket else { throw SocketError.cancelled }
                try await socket.waitUntilReady(timeout: timeout)
                return try await socket.call("profiles.list", params: [:], timeout: timeout)
            },
            get: { [api] path, bot in try await api.get(path, profile: bot) },
            isOpen: { [weak self] in self?.socketState.isOpen == true },
            version: { [api] in
                let status: GatewayStatusResponse? = try? await api.get("/api/status")
                return status?.version
            },
            active: { [weak self] bot, timeout in
                guard let socket = self?.socket else { throw SocketError.cancelled }
                return try await socket.call("session.active_list", params: bot.map { ["profile": .string($0)] } ?? [:], timeout: timeout)
            })
        // An attempt that got no answer from the ticket's REST call twice in a row, or a network change while
        // waiting: the REST session's connections are made afresh, as quitting the app did (#423).
        Task { [socket, api] in await socket?.setTroubleHandler { _ in await api.resetSession() } }
        Task { await api.setRefresher { [weak self] in
            guard let self else { throw HermesAPIError.sessionExpired }
            return try await self.refreshSigner()
        } }
    }

    // MARK: Auth plumbing

    /// Signs the gateway in again once its session has run out for good (the gateway turned the
    /// refresh token down), from a sign-in the person asked this device to remember; nil leaves
    /// it to the person, as before. Set by the app, never on the watch. Returns the new session,
    /// or nil to fall back to asking.
    public var signInAgain: (@MainActor (GatewayConnection, GatewaySecrets) async -> GatewaySecrets?)?
    /// For a Bot Chat's page: what its other open chat sent before it was left, and what the gateway didn't take, as far as is known. The words of a
    /// message, for the reply bar, and the line that says so (#725). For an answer to a card there's the line alone. Set by the app.
    public var wordsCameBack: (@MainActor (String, ChatSession, String) -> Void)?
    /// The gateway turned the refresh token down and nothing has signed it in since: the
    /// session ended for good. A socket refused while this is false (a 4401 close, a ws-ticket
    /// refused right after a renewal that worked) is not mended by signing in again, so the app
    /// does not use a remembered sign-in for it.
    public private(set) var refreshRefused = false

    private func refreshSigner() async throws -> RequestSigner {
        guard connection.authMode.usesBearer else { throw HermesAPIError.unauthorized("") }
        var refreshed: GatewaySecrets
        var signedInAgain = false
        do {
            refreshed = try await NativeAuthClient.refresh(gateway: address, secrets: secrets)
        } catch HermesAPIError.sessionExpired {
            guard let signInAgain, let renewed = await signInAgain(connection.using(address), secrets) else {
                refreshRefused = true
                throw HermesAPIError.sessionExpired
            }
            refreshed = renewed
            refreshed.access = secrets.access
            signedInAgain = true
        }
        refreshRefused = false
        secrets = refreshed
        store.saveSecrets(refreshed, for: connection.id)
        let signer = RequestSigner(authMode: connection.authMode, secrets: refreshed)
        if signedInAgain { await reopenRefusedSocket(signer) }
        return signer
    }

    /// Signed in again by `signInAgain` while the socket stands refused (a REST call ran into the
    /// ended session first, or the socket was refused again while no prompt could show): opened
    /// again, as `replaceSecrets` does. Nothing else would. A return to the app signs in only
    /// while `refreshRefused`, which this sign-in cleared, so the socket stayed closed and the
    /// banner asked for a sign-in the person had just made.
    private func reopenRefusedSocket(_ signer: RequestSigner) async {
        guard socketEnabled else { return }
        var refused = false
        if case .authRejected = socketState { refused = true }
        // What the socket says itself, in case its last word is still on its way here.
        else if case .authRejected = await socket.state { refused = true }
        guard refused else { return }
        // Its ticket is asked for with the new session, not the one the gateway turned down.
        await api.updateSigner(signer)
        await openSocket()
    }

    /// Renews the session the way a 401 mid-request does, for a caller that got "session
    /// expired" back from an action and wants one more go before asking the user to sign in.
    public func refreshSession() async throws {
        let s = try await refreshSigner()
        await api.updateSigner(s)
    }

    public func replaceSecrets(_ s: GatewaySecrets) async {
        refreshRefused = false
        secrets = s
        store.saveSecrets(s, for: connection.id)
        await api.updateSigner(RequestSigner(authMode: connection.authMode, secrets: s))
        await openSocket()
    }

    private nonisolated func websocketURL() async throws -> (URL, [String: String]) {
        let gateway = await chooseAddress()
        let (authMode, secrets) = await (connection.authMode, self.secrets)
        var ticket: String?
        if authMode.usesBearer {
            // The socket's loop retries by itself, so its ticket call doesn't wait out a restart (`HermesAPI.answered`).
            let r: [String: JSONValue] = try await api.send("POST", "/api/auth/ws-ticket", body: EmptyBody(), directOnly: true, waitsOutRestart: false)
            ticket = r["ticket"]?.stringValue
        }
        let url = RequestSigner.websocketURL(gateway: gateway, token: secrets.sessionToken, ticket: ticket)
        return (url, secrets.access.headers)
    }

    /// A socket URL for a plugin's own endpoint (the kanban event stream), credentialled the
    /// same way as the main socket: a minted ticket for bearer gateways, `?token=` otherwise.
    nonisolated func pluginWebsocketURL(path: String, query: [URLQueryItem]) async throws -> (URL, [String: String]) {
        let (gateway, authMode, secrets) = await (address, connection.authMode, self.secrets)
        var credential: URLQueryItem?
        if authMode.usesBearer {
            // Not waited out either: the kanban stream retries by itself, and a reply's speech can't wait for a restart.
            let r: [String: JSONValue] = try await api.send("POST", "/api/auth/ws-ticket", body: EmptyBody(), directOnly: true, waitsOutRestart: false)
            if let t = r["ticket"]?.stringValue, !t.isEmpty { credential = URLQueryItem(name: "ticket", value: t) }
        } else if let t = secrets.sessionToken, !t.isEmpty {
            credential = URLQueryItem(name: "token", value: t)
        }
        return (gateway.websocket(path, query: query, credential: credential), secrets.access.headers)
    }

    // MARK: Two addresses (#283)

    /// Before each connect, a gateway with a backup address asks both addresses which is
    /// answering (`AddressChooser`: the one that worked last first, briefly, then the first good
    /// answer; no credentials sent). No good answer keeps the address in use, as one address
    /// always does.
    @discardableResult public func chooseAddress() async -> GatewayURL {
        let addresses = connection.addresses
        guard addresses.count > 1 else { return address }
        let probe = addressProbe ?? statusProbe()
        let choice = await AddressChooser.choose(addresses: addresses, lastGood: addressMemory.lastGood(for: connection.id),
                                                 known: addressMemory.identity(for: connection.id), probe: probe)
        chosenAddress = choice
        if let choice, addresses[choice.index] != address {
            address = addresses[choice.index]
            await api.setGateway(address)
            log.info("address: \(AddressChooser.label(for: self.address), privacy: .public)")
        }
        return address
    }

    private func statusProbe() -> AddressChooser.Probe {
        let session = probeSession ?? URLSession(configuration: AddressChooser.probeConfiguration())
        probeSession = session
        return AddressChooser.statusProbe(accessHeaders: connection.hasAccessHeaders ? secrets.access.headers : [:], session: session)
    }

    /// The socket opened, signed in, at `address`: it is this gateway. Remembered on this
    /// device as the address that works and as what the gateway says about itself. When the
    /// probe had no good answer (the gateway's sign-in changed, say), what this address says
    /// now is asked afresh and kept, so the next choice is not stuck on the old answer.
    private func rememberAddress() {
        let addresses = connection.addresses
        guard addresses.count > 1, let index = addresses.firstIndex(of: address) else { return }
        addressMemory.setLastGood(index, for: connection.id)
        if let chosen = chosenAddress, chosen.index == index {
            addressMemory.setIdentity(chosen.identity, for: connection.id)
            return
        }
        let probe = addressProbe ?? statusProbe()
        let id = connection.id, at = address
        Task { [weak self] in
            guard let identity = await probe(at), let self, self.address == at else { return }
            self.addressMemory.setIdentity(identity, for: id)
        }
    }

    /// A change of network: the socket's wait between attempts ends and the chats not attached are tried (#641). With two
    /// addresses it's also checked at once while connected: the address in use may be out of reach from the new network,
    /// and the heartbeat could take half a minute to notice. A socket that does not answer reconnects, and the reconnect
    /// chooses.
    private func watchNetwork() {
        guard pathWatch == nil else { return }
        pathWatch = Task { [weak self] in
            for await _ in NetworkWatch.shared.pathChanges() {
                guard let self, !Task.isCancelled else { return }
                await self.networkChanged()
            }
        }
    }

    /// The network changed: with two addresses, a socket that does not answer within 3 s is dropped, and its reconnect
    /// chooses the address again. A socket between attempts tries now, and the chats not attached are tried (#641).
    func networkChanged() async {
        if connection.alternate != nil, socketState.isOpen { await socket.checkAlive(timeout: 3) }
        await socket.retryNow()
        reattachChats(all: false)
    }

    // MARK: Lifecycle

    /// Another gateway is in use now, or none: a reconnect or a sign-in still on its way doesn't open this one's socket again.
    private var stopped = false

    /// Opens the socket for a runtime that is running already. Asked right before it opens, since the runtime can be stopped
    /// during any wait before that.
    private func openSocket() async {
        guard socketEnabled, !stopped else { return }
        await socket.connect()
    }

    public func start() async {
        stopped = false
        projects.attach(self)
        kanban.attach(self)
        voice.attach(self)
        #if os(iOS)
        botsKept.attach(self)
        #endif
        if socketEnabled { watchNetwork(); await socket.connect() }
        // The first HTTP call waits for the socket, briefly: on first open the route may still
        // be coming up, and a profile list asked for before it failed and put up an error the
        // connect loop was about to make moot (#305). The reconnect loads what this missed.
        if socketEnabled { try? await socket.waitUntilReady(timeout: 8) }
        await loadProfiles()
        await refreshCapabilities()
        publishSnapshot(refreshSessions: true)
    }

    public func stop() async {
        stopped = true
        pathWatch?.cancel(); pathWatch = nil
        probeSession?.invalidateAndCancel(); probeSession = nil
        globalEventTask?.cancel()
        kanban.stopEvents()
        botsKept.detach()
        await socket.disconnect()
        transport.stop()
        // The demo's files for the moment go with it.
        if isEphemeral { try? FileManager.default.removeItem(at: scratchDirectory) }
    }

    public func reconnectNow() async {
        guard !stopped else { return }
        // Everything made afresh, the REST session's connections too: a Reconnect is what quitting the app did (#423).
        await api.resetSession()
        await socket.disconnect()
        await openSocket()
    }

    /// Tells the gateway this socket answers server → client requests (approval, clarify…).
    /// Without it the gateway never writes the approval frame and the agent waits with no card.
    /// The result names what it will send; anything missing "approval" is retried once.
    public private(set) var serverRequestsAdvertised: [String] = []
    public func advertiseCapabilities() async {
        for attempt in 0..<2 {
            if let r = try? await socket.call("client.capabilities", params: ["server_requests": true], timeout: 15) {
                serverRequestsAdvertised = r["server_requests"]?.arrayValue?.compactMap(\.stringValue) ?? []
                log.info("client.capabilities → \(self.serverRequestsAdvertised.joined(separator: ","), privacy: .public)")
                if serverRequestsAdvertised.contains("approval") || attempt == 1 { return }
            } else {
                log.warning("client.capabilities: no answer (attempt \(attempt + 1))")
            }
        }
    }

    private func didReconnect() async {
        noteConnectedForBotChats()
        await advertiseCapabilities()
        reattachChats(all: true)
        // The bots too, if the first load went out before the route was up (#305).
        if owedCapabilities || profiles.isEmpty { Task { await refreshCapabilities() } } else { await probeCodeSkew() }
    }

    /// The chats off screen being re-attached, one at a time; whether a trigger came meanwhile, and whether any of those
    /// was a reconnect (the strongest pending trigger is the one the rerun keeps).
    private var offScreenReattach: Task<Void, Never>?
    private var offScreenAgain = false
    private var offScreenAgainAll = false

    /// A trigger for the chats' re-attach (#641): a reconnect (`all`: every chat, as a reconnect always re-attached them),
    /// or coming to the front and a network change (the chats not attached). The chats on screen start their schedule
    /// now; the others re-attach once each, one at a time, after them, with no timer: at most one off-screen resume is in
    /// flight, and a trigger while they go runs them once more after.
    func reattachChats(all: Bool) {
        // A reconnect drops every chat's model pick still waiting for the person's answer: its token may not hold.
        if all { for chat in registry.all { chat.noteReconnected() } }
        for chat in registry.all where chat.isOnScreen {
            if all { if !attachIfFailed(chat) { chat.reattachNow() } } else if chat.needsReattach { chat.reattachNow() }
        }
        runOffScreenPass(all: all)
    }

    /// The chats off screen that need it re-attached by the same pass, and no others: a replay gap's (`ChatSession`'s
    /// `noteReplayGap`). One slow socket can end every chat's subscription at once; through the pass, at most one
    /// off-screen resume is in flight however many came together.
    func reattachOffScreen() {
        runOffScreenPass(all: false)
    }

    /// The off-screen pass: one at a time, and a trigger while it runs runs it once more after.
    private func runOffScreenPass(all: Bool) {
        if offScreenReattach != nil {
            offScreenAgain = true
            offScreenAgainAll = offScreenAgainAll || all
            return
        }
        offScreenReattach = Task { [weak self] in
            var everyChat = all
            while let self {
                self.offScreenAgain = false
                self.offScreenAgainAll = false
                for chat in self.registry.all where !chat.isOnScreen {
                    if everyChat { if !self.attachIfFailed(chat) { await chat.reattachAfterReconnect() } }
                    else if chat.needsReattach { await chat.reattachAfterReconnect() }
                }
                guard self.offScreenAgain else { break }
                // A reconnect while the pass ran reaches every chat again (a chat whose open failed included).
                everyChat = self.offScreenAgainAll
            }
            self?.offScreenReattach = nil
        }
    }

    /// The bots' Bot Chats are read with each connection, so that a menu knows them. Not by the Watch, which changes no chat.
    private func noteConnectedForBotChats() {
        #if !os(watchOS)
        botChats.noteConnected()
        #endif
    }

    /// The socket's first open. The gateway hears first that this client answers its requests: on some an approval asked for
    /// before that is taken back at once. There is nothing to re-attach, except a chat opened before it
    /// whose attach failed waiting for it (#422: a cold launch restores the chat that was open,
    /// and a gateway unreachable then, whose refused connects fail a waiting attach at once, or
    /// slower than the attach's 20 s wait, left it showing its cached rows with no live attach,
    /// every send refused, until it was closed and opened again).
    private func didConnectFirst() async {
        noteConnectedForBotChats()
        // Once the gateway has answered, or after 2 s: a chat doesn't wait for an answer that isn't coming. `cancel` ends the wait
        // only, so the chats are attached then.
        let attach = Task {
            try? await Task.sleep(for: .seconds(2))
            for chat in registry.all { _ = attachIfFailed(chat) }
        }
        await advertiseCapabilities()
        attach.cancel()
        if owedCapabilities { Task { await refreshCapabilities() } }
    }

    /// A connection is up: a chat whose attach failed is attached as it was opened, which clears
    /// the failure (re-attached as the others are on a reconnect, it stayed failed and every send
    /// was refused); one still attaching is left to finish, and tried again only if that fails.
    /// Whether the chat was seen to here (else it is attached, and a reconnect re-attaches it).
    private func attachIfFailed(_ chat: ChatSession) -> Bool {
        if chat.isResuming {
            chat.retryIfThisOpeningFails()
            return true
        }
        return chat.retryFailedAttach()
    }

    /// One cheap GET; only the 503 skew refusal sets the flag, every other outcome clears it.
    public func probeCodeSkew() async {
        do {
            let _: JSONValue = try await api.get("/api/model/options", profile: selectedProfile)
            restartRequired = nil
        } catch let e as HermesAPIError {
            if case .http(let status, let detail) = e, status == 503, MaintenanceModel.isRestartRequired(detail) { restartRequired = detail }
            else { restartRequired = nil }
        } catch { restartRequired = nil }
    }

    /// Settings › Bots › Default bot: the bot the app comes back to on launch and after a chat
    /// with another one; empty follows the gateway's own active profile.
    public static let defaultProfileKey = "bots.defaultProfile"
    public var defaultProfile: String? {
        let d = defaultProfileChoice
        return d.isEmpty || !profiles.contains(where: { $0.name == d }) ? nil : d
    }
    /// The default bot as Settings shows it ("": follow the gateway). The demo's is its own, for its life only (#494):
    /// the setting is the person's, kept and synced, and a demo bot chosen there stayed after leaving the demo.
    public var defaultProfileChoice: String {
        get { isEphemeral ? ephemeralDefaultProfile : (UserDefaults.standard.string(forKey: Self.defaultProfileKey) ?? "") }
        set { if isEphemeral { ephemeralDefaultProfile = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.defaultProfileKey) } }
    }
    private var ephemeralDefaultProfile = ""
    /// Back to the default bot, when one is chosen and the selection drifted (a chat opened from
    /// another bot's list, a route from a notification).
    public func returnToDefaultProfile() {
        if let d = defaultProfile, selectedProfile != d { selectedProfile = d }
    }

    /// Whether the gateway has answered for its bots yet (an empty list counts): until then
    /// `profiles` is empty because nothing is known, not because there are none.
    public private(set) var profilesLoaded = false

    /// Reads the gateway's bots. The first list after connecting puts the default bot in use. One read again later (a bot
    /// edited, made or deleted, a pull) leaves the bot in use as it is, unless the gateway hasn't got it any more (#934).
    /// `quietly`: one that fails leaves everything as it was, `lastError` too: the New Chat sheet's read as it opens (#968),
    /// which only freshens what the bots run.
    public func loadProfiles(quietly: Bool = false) async {
        do {
            let r: ProfilesResponse = try await api.get("/api/profiles")
            let first = !profilesLoaded
            let before = profiles.map(\.name)
            profiles = r.profiles
            profilesLoaded = true
            // A bot made, renamed or deleted: its Bot Chat with it. The first list comes with the connection's own read.
            if !first, profiles.map(\.name) != before { botChats.noteChange(); botChats.refresh() }
            let there = profiles.contains { $0.name == selectedProfile }
            if first || !there, let d = defaultProfile { if selectedProfile != d { selectedProfile = d } }
            else if !there {
                let active: ActiveProfileResponse? = try? await api.get("/api/profiles/active")
                selectedProfile = active?.current ?? profiles.first(where: { $0.isDefault == true })?.name ?? profiles.first?.name
            }
            // Once the bot in use is settled: the projects of a bot that's gone go with it.
            projects.keepOnly(profiles.map(\.name))
        } catch {
            if !quietly { lastError = error.localizedDescription }
        }
    }

    /// What the app asks a connection for, for the bot in use. That this client answers requests goes with each connection
    /// (`didConnectFirst`, `didReconnect`), not from here.
    public func refreshCapabilities() async {
        guard socketEnabled else { await registerWithoutSocket(); return }
        owedCapabilities = false
        let bot = selectedProfile
        do {
            try await socket.waitUntilReady()
            // The bots, if the launch's load went out before the gateway answered.
            if profiles.isEmpty { lastError = nil; await loadProfiles() }
            // Another bot by now: its own load is on its way.
            guard bot == selectedProfile else { return }
            if let caps: GroupsCapabilities = try? (await socket.call("groups.capabilities", params: profileParams())).decode() {
                hasBotMode = caps.driver ?? false || !(caps.methods ?? []).isEmpty
            } else {
                hasBotMode = false
            }
            // Ahead of the boards, so the folder is mostly known when something is sent: `noteSend` and `noteAnswer` need it. Asked
            // without a bot's name: a newer gateway hands the call to the bot it names, which answers with its own folder. Asked each
            // time, known or not, since a connection lost by now shows here. The next one makes up for it.
            do { try await register(orElse: socket.call("config.get", params: ["key": "profile"])["home"]?.stringValue) }
            catch SocketError.notConnected { owedCapabilities = !httpCountsAsOnline }
            catch { register() }
            // Not waited for: what follows doesn't need them, and a read already running would hold it up.
            projects.requestRefresh()
            await kanban.probe()
            await probeCodeSkew()
        } catch {
            log.warning("capabilities: \(error.localizedDescription, privacy: .public)")
            // The watch's socket is often not allowed to open: register its pushes over HTTP.
            if httpCountsAsOnline { await registerWithoutSocket() } else if bot == selectedProfile { owedCapabilities = true }
        }
    }

    /// The look for the Companion's folder, and this device's file in it. The opening doesn't wait: with many bots and no Companion
    /// it's a read for each. One at a time, since every bot that's put in use asks again. A gateway that was left isn't registered with.
    public private(set) var registering: Task<Void, Never>?
    private func register(orElse own: String? = nil) {
        registering = Task { [last = registering] in
            await last?.value
            if ownHome == nil { await findCompanionHome(orElse: own) }
            if !stopped { await pushRegistrar?.syncRegistration(runtime: self) }
        }
    }

    /// Learns `profileHome`: the folder of the bot the gateway runs as. Where it can't name that one, it's `own`, else the default
    /// bot's, which is a guess: then it's looked for again the next time. A Companion put in by hand can be in another bot's folder.
    /// That one counts when the gateway's own has no heartbeat and this one's names this gateway: a bot with a gateway of its own has
    /// a Companion of its own. In doubt it's the gateway's.
    public func findCompanionHome(orElse own: String? = nil) async {
        let active: ActiveProfileResponse? = try? await api.get("/api/profiles/active")
        let folders = profiles.compactMap(\.path).filter { !$0.isEmpty }
        let named = profiles.first { $0.name == active?.current }?.path
        let usual = profiles.first { $0.isDefault == true }?.path
        guard let first = [named, own, usual].compactMap(\.self).first(where: { !$0.isEmpty }) else { return }
        var found = first
        for folder in [first] + folders.filter({ $0 != first }) where folders.count > 1 {
            do {
                let file: JSONValue = try await api.get("/api/files/read", query: [URLQueryItem(name: "path", value: folder + "/push/status.json")])
                let text = file["data_url"]?.stringValue.flatMap { GatewayVoiceAPI.Speech.decode(dataURL: $0) } ?? Data()
                let gateway = (try? JSONDecoder().decode(JSONValue.self, from: text))?["gateway"]?.stringValue
                guard folder == first || connection.addresses.contains(where: { $0.description == gateway }) else { continue }
                found = folder
                break
            } catch HermesAPIError.http(let status, _) where status == 404 {
                continue
            } catch { break }
        }
        profileHome = found
        if !profiles.isEmpty { ownHome = [named, own].compactMap(\.self).first { !$0.isEmpty } }
    }

    /// Push registration with no socket to ask the bot's home: the gateway's profile list
    /// carries each bot's home too, and it comes over HTTP (through the watch's iPhone when
    /// it has to). Without it the watch's complication pushes were never registered. Waited for, as the system can put the
    /// watch to sleep once the opening is over.
    private func registerWithoutSocket() async {
        if profiles.isEmpty { await loadProfiles() }
        register()
        await registering?.value
    }

    /// Adds `profile` to RPC params when a non-default profile is selected.
    public func profileParams(_ base: [String: JSONValue] = [:], profile: String? = nil) -> JSONValue {
        var p = base
        if let sp = profile ?? selectedProfile, !sp.isEmpty { p["profile"] = .string(sp) }
        return .object(p.compactingNulls)
    }

    /// A chat's own call: the bot that owns the chat and no other. No fallback to the selected
    /// bot, which may have changed since the chat was opened.
    public nonisolated static func params(_ base: [String: JSONValue], owner: String?) -> JSONValue {
        var p = base
        if let owner, !owner.isEmpty { p["profile"] = .string(owner) }
        return .object(p.compactingNulls)
    }

    public func rpc(_ method: String, _ params: [String: JSONValue] = [:], owner: String?, timeout: Double = 120) async throws -> JSONValue {
        try await socket.waitUntilReady()
        return try await socket.call(method, params: Self.params(params, owner: owner), timeout: timeout)
    }

    /// Which bot's store holds a chat, for an open that was not told (a notification without
    /// its bot, a card for a chat started elsewhere). One small request per bot, the selected
    /// one first. Nil only on a gateway without named bots. Throws when no bot has it (a chat seconds old,
    /// or a deleted one) and when the gateway could not be asked: guessing is what moves chats (#991).
    public func ownerProfile(ofStored id: String) async throws -> String? {
        if profiles.isEmpty { await loadProfiles() }
        let names = Self.lookupOrder(profiles: profiles.map(\.name), selected: selectedProfile)
        var found: [(name: String, archived: Bool)] = []
        var failure: Error?
        for name in names {
            do {
                let row: JSONValue = try await api.get("/api/sessions/\(id)", profile: name)
                let archived = row["archived"]?.boolValue ?? ((row["archived"]?.doubleValue ?? 0) != 0)
                found.append((name, archived))
                if !archived { break }
            } catch HermesAPIError.http(let status, _) where status == 404 {
                continue
            } catch {
                failure = error
            }
        }
        // The list of Bot Chats can have come in meanwhile, and it knows more ids than the bots' own answers.
        if let owner = botChats.bot(of: id) ?? Self.owner(among: found) { return owner }
        if let failure { throw failure }
        // The bots couldn't be read, and there's a picked one: there can be others.
        if profiles.isEmpty, !profilesLoaded, selectedProfile != nil { throw HermesAPIError.transport(lastError ?? NoOwner().localizedDescription) }
        // With one bot there's no other it could be.
        guard profiles.count > 1 else { return profiles.first?.name ?? selectedProfile }
        throw NoOwner()
    }

    /// None of the gateway's bots has the chat, or, by its words, the gateway didn't say whether one has.
    struct NoOwner: LocalizedError {
        var errorDescription: String? = "Vory couldn't find which bot this chat belongs to."
    }

    /// The selected bot first (the usual answer), then the rest in the gateway's order.
    public nonisolated static func lookupOrder(profiles: [String], selected: String?) -> [String] {
        guard let selected, profiles.contains(selected) else { return profiles }
        return [selected] + profiles.filter { $0 != selected }
    }

    /// A live copy over an archived one: after the gateway has moved a chat, the store it
    /// left keeps the id as an archived row.
    public nonisolated static func owner(among found: [(name: String, archived: Bool)]) -> String? {
        found.first { !$0.archived }?.name ?? found.first?.name
    }

    /// `profile`: this call's bot instead of the selected one (a read-only look at another
    /// bot's chat keeps the selection where it was).
    public func rpc(_ method: String, _ params: [String: JSONValue] = [:], profile: String? = nil, timeout: Double = 120) async throws -> JSONValue {
        try await socket.waitUntilReady()
        return try await socket.call(method, params: profileParams(params, profile: profile), timeout: timeout)
    }

    // MARK: Chats

    public func chat(runtimeID: String) -> ChatSession? { registry.byRuntime(runtimeID) }
    public func chatForStored(_ storedID: String) -> ChatSession? { registry.byStored(storedID) }
    /// The same when it's `bot`'s chat, nil when only another bot's is open: two bots can each have a chat of that id, and both
    /// can be open. One that doesn't know its bot yet isn't given for any. Without a name, whosever it is.
    func chatForStored(_ storedID: String, of bot: String?) -> ChatSession? {
        storedID.isEmpty ? nil : registry.all.first { $0.storedID == storedID && (bot == nil || $0.knownBot == bot) }
    }

    /// The id under which what was written for a chat is kept, for one that may not be open: its own, or for a Bot Chat under an id
    /// it had, that of its open page, else the one it opens under now.
    public func pageID(of storedID: String) -> String {
        guard chatForStored(storedID) == nil, let now = botChats.currentID(of: storedID) else { return storedID }
        return registry.all.first { botChats.currentID(of: $0.storedID) == now }?.storedID ?? now
    }

    /// The open chat that's meant by this id and this name, for a page to show before it's opened. Two bots can each have a chat under
    /// one id, so it's never another bot's (#1065). Whose a Bot Chat is, the gateway says, whoever is named.
    public func chatMeant(by storedID: String, for bot: String?) -> ChatSession? {
        let owner = botChats.bot(of: storedID, for: bot) ?? bot
        if let owner, botChats.ids(of: owner).contains(storedID), let its = openBotChat(of: owner) { return its }
        return registry.byStored(storedID, of: owner)
    }

    // MARK: One Bot Chat, one open chat (#725)

    /// `bot`'s Bot Chat, opened now or open already, for whoever taps on the bot. Nil when it has none, or the gateway keeps none. It never goes
    /// by a title. Two who ask at once get the same chat.
    public func botChat(of bot: String) async throws -> ChatSession? {
        guard let id = try await botChats.id(of: bot) else { return nil }
        return try await openChat(storedID: id, title: BotChats.title, profile: bot)
    }

    /// The open chat that is `bot`'s Bot Chat, under any id it has or had. Of two, one that's on screen; and of those the one that holds
    /// something, or has voice mode on, or else is attached.
    private func openBotChat(of bot: String) -> ChatSession? {
        let ids = botChats.ids(of: bot), its = registry.all.filter { ids.contains($0.storedID) && $0.knownBot == bot }
        func best(_ these: [ChatSession]) -> ChatSession? {
            these.first { $0.holdsAnything || $0.keepsObserversLive } ?? these.first { !$0.runtimeID.isEmpty } ?? these.first
        }
        return best(its.filter(\.isOnScreen)) ?? best(its)
    }

    /// Asks the gateway once which bots work or wait in their Bot Chats, for the list of bots in front (`BotChats.isWorking`, `needsYou`).
    /// Whoever waits is asked about again from then on, also once the list is out of view, so that a badge doesn't stand for long after somebody
    /// answered elsewhere. Not while the app is away or the connection down, and at most a round a minute.
    public func askWhoWorks(onlyWaiting: Bool = false) async {
        await botChats.askWhoWorks(each: sessionAuthority, onlyWaiting: onlyWaiting) { self.openBotChat(of: $0)?.isHeard == true }
        guard botChats.clock == nil, botChats.asksAgain != nil else { return }
        botChats.clock = Task { [weak self, tick = botChats.tick] in
            while (try? await Task.sleep(for: tick)) != nil, let self, !stopped, let at = botChats.asksAgain {
                if at <= .now, !isAway, botChats.gateway?.isOpen() == true { await askWhoWorks(onlyWaiting: true) }
            }
            self?.botChats.clock = nil
        }
    }

    /// Two are left when it was opened under two ids, or for two bots, before the store knew better. The spare one goes, without a word to the
    /// gateway: both can have one live id. It stays while it's on screen or about to be, has voice mode on, is being opened or waited for, or
    /// holds something, and it's looked at again after each opening of that Bot Chat and as a page of it comes or goes. The other
    /// hears the gateway from now on, and attaches once more if a spare one stood before it, or one that goes had another live id or stream:
    /// which of the two is over isn't known here. Not for one that stays behind it, or it would attach with each visit.
    func keepOneBotChat(of bot: String?) {
        guard let bot, let one = openBotChat(of: bot) else { return }
        if one.isHeard { botChats.noteOpen(bot) }
        let ids = botChats.ids(of: bot), spare = registry.all.filter { $0 !== one && ids.contains($0.storedID) && $0.knownBot == bot }
        guard !spare.isEmpty else { return }
        let before = registry.all.prefix { $0 !== one }.filter { c in spare.contains { $0 === c } }
        if !before.isEmpty { registry.putFirst(one) }
        let going = spare.filter { !$0.isOnScreen && !$0.keepsObserversLive && !$0.isExpected && !$0.isResuming && $0.openersWaiting == 0 && !$0.holdsAnything }
        for c in going {
            c.stayed = one
            registry.remove(c)
            c.leave()
        }
        let elsewhere = going.contains { !$0.runtimeID.isEmpty && ($0.runtimeID != one.runtimeID || $0.stream != one.stream) }
        if elsewhere || before.contains(where: { !$0.runtimeID.isEmpty }) { one.noteReplayGap() }
    }

    /// Whether this bot has a chat under this id, by its row in the bot's own store. The gateway only reads for it: it attaches nothing
    /// and copies nothing. Only its own words are a no, for a chat or a bot it doesn't have: a proxy in front of it can say 404 too, and then the
    /// other bot's chat would be taken for the one that's meant.
    private func has(_ storedID: String, _ bot: String) async throws -> Bool {
        do { let _: JSONValue = try await api.get("/api/sessions/\(storedID)", profile: bot); return true }
        catch HermesAPIError.http(404, let why) where why.lowercased() == "session not found" || why.hasPrefix("Profile '") && why.hasSuffix("' does not exist.") { return false }
        catch HermesAPIError.http(_, let why) where why != "gateway_not_ready" { throw NoOwner(errorDescription: "Vory couldn't check which bot this chat belongs to. Try again.") }
    }

    /// Opens (or returns) the live chat for a stored session id.
    /// Returns immediately with the cached transcript; the live attach runs behind it
    /// (`ChatSession.isResuming` / `resumeError`). Pass `waitForResume` to keep the old blocking contract.
    /// `profile`: the bot whose store holds the chat. When the caller does not know it, the
    /// gateway is asked before anything is resumed: a `session.resume` sent under another bot
    /// does not fail, it makes the gateway move the chat into that bot's store. A Bot Chat's bot is the one the gateway keeps it
    /// for, whoever is named (#991); if that isn't known yet, the chat takes it before its first attach (`ChatSession.takeItsBot`).
    public func openChat(storedID: String, title: String?, profile: String? = nil, waitForResume: Bool = false) async throws -> ChatSession {
        var owner = botChats.bot(of: storedID, for: profile) ?? profile
        if chatMeant(by: storedID, for: owner) == nil {
            // Another bot's is open under this id. The one named can have one of its own, or the name is out of date (#1065).
            if registry.byStored(storedID) != nil, botChats.bot(of: storedID) == nil, let bot = owner, !bot.isEmpty, try await !has(storedID, bot) { owner = nil }
            if owner?.isEmpty != false, chatMeant(by: storedID, for: nil) == nil { owner = try await ownerProfile(ofStored: storedID) }
        }
        // Looked up only now: another open of the same chat may have finished while the gateway was asked.
        if let c = chatMeant(by: storedID, for: owner) { return try await reopen(c, waitForResume: waitForResume) }
        let session = ChatSession(runtime: self, storedID: storedID, title: title, profile: owner)
        registry.add(session)
        session.beginResume()
        // Voice mode's quick answers are put back if the app died with them on.
        Task { await session.awaitResume(); if session.resumeError == nil { await session.restoreQuickAnswersIfNeeded() } }
        if waitForResume {
            await opened(session)
            if let e = session.resumeError { throw HermesAPIError.transport(e) }
        } else { session.wantedAnyway = true }
        return session
    }

    /// An open chat asked for again. One whose attach failed (opened while the socket was
    /// down, which the first connect does not repair) is attached again rather than handed
    /// back as it was: every send to it failed for the rest of the visit.
    private func reopen(_ c: ChatSession, waitForResume: Bool) async throws -> ChatSession {
        if c.resumeError != nil, !c.isResuming { c.beginResume() }
        if waitForResume {
            if await !opened(c), let e = c.resumeError { throw HermesAPIError.transport(e) }
        } else { c.wantedAnyway = true }
        return c
    }

    /// Waits until the chat is open. If that failed, the last who waited takes it out again, unless something still uses it: a
    /// page asked for it or shows it, or it holds what hasn't gone (#1003). Then it stays, and is tried again like any other
    /// chat whose opening failed. Whether it's still here.
    @discardableResult private func opened(_ c: ChatSession) async -> Bool {
        c.openersWaiting += 1
        await c.awaitResume()
        c.openersWaiting -= 1
        guard c.resumeError != nil, c.openersWaiting == 0, !c.wantedAnyway, !c.isOnScreen, !c.holdsUnsent else { return true }
        registry.remove(c)
        return false
    }

    /// `cwd`: a folder on the gateway the chat works in, so it belongs to that project.
    /// `profile`: the bot the chat is with when it is not the selected one (the watch's choice,
    /// without switching the phone's list under the person).
    ///
    /// One create per New Chat at a time (t_d9e40a18): a convoyed `session.create` takes tens of
    /// seconds, and the same New Chat asking again joins the create in flight; one asking after an
    /// UNKNOWN failure re-sends the SAME create (same chat, same `idempotency_key`), which the owner
    /// answers with the original draft.
    /// `intent`: the New Chat asking (`ChatStart`), and only the same one joins. Another New Chat for
    /// the same folder and bot, opened after this one's page was left, is a chat of its own: joined,
    /// it was handed the chat that was left, with the voice mode asked for there. With no intent (every
    /// other caller: a chat's own New Chat, the tour, the watch, Shortcuts, push setup) each call
    /// creates its own.
    public func newChat(cwd: String? = nil, profile: String? = nil, intent: UUID? = nil) async throws -> ChatSession {
        guard let intent else {
            let session = ChatSession(runtime: self, storedID: nil, title: nil, profile: profile)
            try await session.create(cwd: cwd)
            registry.add(session)
            return session
        }
        let target = Self.newChatTarget(cwd: cwd, profile: profile, intent: intent)
        let race: NewChatRace

        if let inFlight = newChatRaces[target] {
            race = inFlight
        } else {
            race = NewChatRace(session: ChatSession(runtime: self, storedID: nil, title: nil, profile: profile))
            newChatRaces[target] = race
        }

        await race.run(cwd: cwd)
        let outcome = await race.wait()

        switch outcome {
        case .success:
            // Definitive: the draft exists, and the next "New chat" is a new intent.
            newChatRaces[target] = nil
            registry.add(race.session)
            return race.session
        case .failure(let error):
            // UNKNOWN keeps the race: a retry re-sends ONE create with the same key. One never
            // retried stays here under its New Chat's intent, which no other New Chat joins. A refusal
            // the gateway answered created nothing, so a fresh tap starts a fresh create.
            if !Self.unknownCreateFailure(error) { newChatRaces[target] = nil }
            throw error
        }
    }

    /// One "New chat" target: the folder it works in, the bot it is with, and the New Chat asking
    /// (`intent`). Asks of the same New Chat are ONE intent; another folder, bot or New Chat is a
    /// different intent and is never coalesced into it.
    nonisolated static func newChatTarget(cwd: String?, profile: String?, intent: UUID? = nil) -> String {
        ([cwd ?? "", profile ?? ""] + (intent.map { [$0.uuidString] } ?? [])).joined(separator: "\u{1F}")
    }

    /// Whether a failed create's outcome is still UNKNOWN: the request may have landed even
    /// though no reply came (a timeout, a socket that went away mid-call). Those keep the race
    /// alive so a retry re-sends the SAME create. Anything the gateway ANSWERED (a refusal)
    /// created nothing, so a fresh tap starts a fresh create.
    nonisolated static func unknownCreateFailure(_ error: Error) -> Bool {
        guard let s = error as? SocketError else { return false }
        switch s {
        case .timeout, .notConnected, .closed, .cancelled: return true
        case .refused, .insecureRedirect: return false
        }
    }

    /// Drops a bot's open chats from the registry without closing them on the gateway: the bot
    /// was renamed (#315), so they are reopened under the new name from the reloaded list.
    public func forgetChats(of profile: String) {
        for c in registry.all where c.knownBot == profile { registry.remove(c) }
    }

    /// Closes a chat without asking whether it's a Bot Chat: after its delete, and with its bot (`closeChats(ofDeletedBot:)`).
    /// Settings, Sessions still does it from the app (#987); everything else there asks with `closeChat(_:closed:)`.
    public func closeChat(_ chat: ChatSession) {
        registry.remove(chat)
        noteMarks(of: chat)
        // A detach on Hermes's session authority, session.close on the old wire (#666).
        Task { await chat.close() }
    }

    /// The gateway took a bot's delete: its chats close with it, its Bot Chat too. Not one that doesn't know its bot yet.
    public func closeChats(ofDeletedBot name: String) {
        for chat in registry.all where chat.knownBot == name { closeChat(chat) }
    }

    // MARK: What isn't done to a Bot Chat (#725)
    //
    // Each asks first (`BotChats.allow`), and sends, closes and forgets nothing before the yes. What a Bot Chat does take has
    // no question here: a pin, and Unarchive.

    /// One tap of the person's, for as many chats as it's about: taken before anything is waited for.
    /// `sessions`: their rows, where the change itself isn't told what they're called.
    public func chatTap(about sessions: [StoredSession] = []) -> ChatTap {
        // Away, no word comes that the chats changed.
        if isAway { botChats.noteChange() }
        // By bot too: two bots can have a chat under one id, once an attach has brought it.
        let open = registry.all.map { (id: $0.storedID, chat: $0) }
        return ChatTap(epoch: botChats.epoch, bot: selectedProfile,
                       sends: Dictionary(uniqueKeysWithValues: open.map { (ObjectIdentifier($0.chat), $0.chat.sendsBegun) }),
                       titled: Set(sessions.filter { $0.title == BotChats.title }.map(\.id)),
                       chat: { [weak self] id, bot in
                           let bot = bot?.isEmpty == true ? nil : bot
                           return open.first { $0.id == id && (bot == nil || $0.chat.knownBot == bot) }?.chat ?? self?.chatForStored(id, of: bot)
                       })
    }

    /// Deletes a chat: closed here, deleted on the gateway, then the copy this device keeps. `title`: what it's called where
    /// it was tapped. `profile`: its bot, else the one that was picked at the tap. An open chat that got another id while the
    /// gateway was asked is deleted under that one.
    public func deleteChat(_ id: String, title: String?, profile: String?, tap: ChatTap) async throws {
        let bot = profile ?? tap.bot
        let now = try await botChats.allow(.delete, id, titles: [title], bot: bot, tap: tap)
        // It can stand open beside the list: what was written in it meanwhile would go with it. Another bot's chat under that id
        // stays open. Without a name, as from a gateway that has none (""), the id alone says. One that doesn't know its bot yet may be
        // this chat: it isn't closed, and what was written in it counts.
        let named = bot.flatMap { $0.isEmpty ? nil : $0 }
        let open = registry.all.filter { $0 === tap.chat(id, bot) || [id, now].contains($0.storedID) && (named == nil || $0.knownBot == nil || $0.knownBot == named) }
        guard open.allSatisfy({ $0.sendsBegun <= tap.sends[ObjectIdentifier($0)] ?? 0 }) else { throw BotChats.Refusal.writtenIn }
        for chat in open where named == nil || chat.knownBot == named { closeChat(chat) }
        try await SessionMutation.deleteAndForget(api, id: now, profile: bot, connection: connection.id)
        if now != id { TranscriptCache.remove(connection: connection.id, storedID: id) }
    }

    /// Archives a chat, and takes its pin off with it (`unpin`): the gateway lists every pinned chat, archived or not.
    public func archiveChat(_ id: String, title: String?, profile: String?, unpin: Bool, tap: ChatTap) async throws {
        let bot = profile ?? tap.bot
        let now = try await botChats.allow(.archive, id, titles: [title], bot: bot, tap: tap)
        var fields: [String: JSONValue] = ["archived": .bool(true)]
        if unpin { fields["pinned"] = .bool(false) }
        try await SessionMutation.patch(api, id: now, profile: bot, fields: fields)
    }

    public func unarchiveChat(_ id: String, profile: String?) async throws {
        try await SessionMutation.patch(api, id: id, profile: profile ?? selectedProfile, fields: ["archived": .bool(false)])
    }

    public func setPinned(_ pinned: Bool, chat id: String, profile: String?) async throws {
        try await SessionMutation.patch(api, id: id, profile: profile ?? selectedProfile, fields: ["pinned": .bool(pinned)])
    }

    /// Closes a chat for the person, and `closed` runs once it is: at once, unless only the gateway can tell that it's no Bot
    /// Chat (`BotChats.closing`). The chat says so then, and says why when it stays. One written in or opened again during
    /// that wait stays open, and a page that was left isn't told.
    public func closeChat(_ chat: ChatSession, closed: @escaping @MainActor () -> Void) {
        // "" for one that doesn't know its bot: then any bot's silence counts, and never the picked one's alone.
        let id = chat.storedID, title = chat.title, bot = chat.knownBot ?? ""
        switch botChats.closing(id, title: title, bot: bot) {
        case .goes:
            closeChat(chat)
            closed()
        case .stays:
            chat.banner = BotChats.Refusal.botChat(.close).errorDescription
        case .asks:
            // A second tap asks nothing new.
            guard !chat.isAskedToClose else { return }
            chat.isAskedToClose = true
            chat.changesAsked += 1
            let tap = chatTap(), shown = chat.isOnScreen, sends = chat.sendsBegun, visits = chat.visits
            Task {
                let why = await botChats.whyNotClose(id, title: title, bot: bot, tap: tap)
                chat.isAskedToClose = false
                chat.changesAsked -= 1
                // Closed meanwhile some other way, with its bot or by its delete.
                guard registry.all.contains(where: { $0 === chat }) else { return }
                if let why { chat.banner = why.errorDescription; return }
                // Something was sent in it since the tap, or it was opened again: it stays open, and there's nothing to say.
                guard chat.sendsBegun == sends, chat.visits == visits else { return }
                closeChat(chat)
                if chat.isOnScreen == shown { closed() }
            }
        }
    }

    // MARK: Events

    /// What the socket gathered since the main actor last looked, with each run of reply text
    /// made one piece and one list refresh of each kind: after a long time away that is
    /// thousands of frames, handled in one pass.
    func handle(batch: [GatewayEvent]) {
        guard !batch.isEmpty else { return }
        let state = Self.signposter.beginInterval("events", "\(batch.count) events")
        for ev in GatewayEvent.droppingRepeatedRefreshes(GatewayEvent.coalescingText(batch)) { handle(event: ev) }
        Self.signposter.endInterval("events", state)
    }

    /// Intervals for Instruments (Points of Interest): event batches and snapshots.
    nonisolated static let signposter = OSSignposter(subsystem: "Vory", category: .pointsOfInterest)

    /// The open chats that can't be told apart by a live id, if there are any. On the newer protocol that's the stored id, and two bots
    /// can each have a chat under one. Their streams have different marks, from each one's first attach on (#1065). None for an
    /// empty id: every chat has that one until its first attach is answered.
    private func sharing(_ id: String) -> [ChatSession] {
        let those = id.isEmpty ? [] : registry.all.filter { $0.storedID == id || $0.runtimeID == id }
        return those.count > 1 && (sessionAuthority || those.contains { $0.stream != those[0].stream }) ? those : []
    }

    /// The marks of closed chats, and of two bots' that were open together, by their live id. What still comes of a closed one mustn't get
    /// into another that has the same live id, now or later: the gateway hears of a closing late, and never of one that's closed before its
    /// attach is answered. Kept as long as this gateway is the one in use: the next has a runtime of its own.
    @ObservationIgnored private var marks: [String: Set<String>] = [:]
    /// As `chat` is closed, and as an attach is answered, also after the closing. One that's open alone needs none noted: it has everything
    /// under its live id. Nor is anything noted while the same bot's chat is open there on another page (#1059): what comes under the one
    /// page's mark can be all that the other page hears.
    func noteMarks(of chat: ChatSession) {
        let others = registry.all.filter { $0 !== chat && $0.runtimeID == chat.runtimeID }, isOpen = registry.all.contains { $0 === chat }
        guard !chat.runtimeID.isEmpty, !isOpen || !others.isEmpty, !others.contains(where: { $0.knownBot == chat.knownBot }) else { return }
        marks[chat.runtimeID, default: []].formUnion((others + [chat]).compactMap(\.stream))
    }

    private func handle(event: GatewayEvent) {
        // Each ready says which wire this socket speaks; a reconnect may reach another gateway.
        if event.type == "gateway.ready" { sessionAuthority = event.payload["session_authority"]?.boolValue == true }
        // Where two chats have one live id, the mark says whose the event is. One that neither has is of a stream that has begun anew, or of
        // the chat that's just being opened. That one's go to nobody, as with any chat before its attach is answered.
        let those = event.stream == nil ? [] : sharing(event.sessionID), its = those.first { $0.stream == event.stream }
        let isEarly = its == nil && those.contains(where: \.isResuming)
        // Of a chat that's closed: nobody's, and nobody has missed anything. An open one's own mark always counts, noted or not. While one is
        // being opened it can be that one's: closed before, and opened again.
        if its == nil, !isEarly, let mark = event.stream, marks[event.sessionID]?.contains(mark) == true, registry.byRuntime(event.sessionID)?.stream != mark { return }
        // Else each reads its state again, so that nothing stays in the wrong one. The one that's being opened does it for a question alone.
        if its == nil, !isEarly || event.type.hasSuffix(".request") { for c in those where !isEarly || c.isResuming { c.noteReplayGap() } }
        if isEarly { return }
        if let chat = its ?? registry.byRuntime(event.sessionID) {
            chat.handle(event: event)
            return
        }
        switch event.type {
        case "session.reclaimed":
            if let sid = event.payload["session_id"]?.stringValue, let chat = registry.byRuntime(sid) { chat.handle(event: event) }
        case "sessions.changed":
            botChats.noteChange()
            publishSnapshot(refreshSessions: true)
            // Away, the lists are read again once on the way back (see `owedListRefresh`).
            guard !isAway else { owedListRefresh = true; break }
            // The grouping is asked for here, not only by the chat list's reload: the Projects tab's
            // counts and a chat's Project menu read it while no list is showing. The store answers
            // each broadcast with a read that begins after it (a trailing one while a read runs) and
            // keeps tree reads at least `treeFloor` apart, so a burst of broadcasts costs at most one
            // `projects.tree` per floor.
            NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
            projects.requestTree()
        case "projects.changed":
            // A project made, renamed or removed can change the grouping too: as for `sessions.changed`, a tree read
            // begins after this broadcast, and the refresh's load shares that read, not an older one.
            projects.requestTree()
            projects.requestRefresh()
            projects.requestOthersAgain()
        case "groups.changed":
            groupsMoved += 1
        case "cron.changed":
            NotificationCenter.default.post(name: .hermesCronChanged, object: nil)
        default:
            break
        }
    }

    /// How many server→client requests (approval, clarify…) this socket has received since it
    /// connected, and the last one: the diagnostics page shows them, so "I cannot see approvals"
    /// can be told apart as "none arrive" versus "they arrive and are not drawn".
    public private(set) var serverRequestsReceived = 0
    /// True when the socket is served by Hermes's session authority (gateway.ready's `session_authority`; Hermes
    /// v0.23.0 on a dashboard the gateway hosts): approvals and single questions come as `approval.request` and
    /// `clarify.request` events and are answered with `approval.respond` and `clarify.respond` (#665).
    public internal(set) var sessionAuthority = false
    public private(set) var lastServerRequest: String?

    /// Nil sends nothing (`GatewaySocket.answer`).
    func answer(serverRequest req: ServerRequest) async -> JSONValue? {
        serverRequestsReceived += 1
        lastServerRequest = "\(req.method) · \(Date().formatted(date: .omitted, time: .shortened))"
        // It says neither the bot nor the stream, so the gateway is asked whose it is. It stays open there until its own chat has it.
        let those = sharing(req.sessionID)
        for c in those { if await c.isAsked(req.id) { return await c.answer(serverRequest: req) } }
        guard those.isEmpty else { return nil }
        if let chat = registry.byRuntime(req.sessionID) ?? registry.byStored(req.sessionID) {
            return await chat.answer(serverRequest: req)
        }
        // An approval for a chat this app has not opened (a cron run, a chat started elsewhere): it's opened, to show the card. One that
        // can't be, as no bot is known to have it, is left alone: the question stays open at the gateway, for any client, and comes with
        // the chat's next attach (`applyCards`). Nobody is named for it on a guess.
        let stored = req.params["stored_session_id"]?.stringValue ?? req.sessionID
        log.warning("server request \(req.method, privacy: .public) for unopened session \(stored, privacy: .public); opening it")
        if let chat = try? await openChat(storedID: stored, title: nil, profile: req.params["profile"]?.stringValue, waitForResume: true) {
            return await chat.answer(serverRequest: req)
        }
        return nil
    }

    /// A chat has a card waiting for the user (`needed`), or its last one went. A closed chat can still get a card while its
    /// close is on the way: it has no row to answer it in, so it doesn't count.
    func setAttention(for chat: ChatSession, needed: Bool) {
        let isIn = chatsWaiting.contains { $0 === chat }
        if needed, !isIn, registry.all.contains(where: { $0 === chat }) { chatsWaiting.append(chat) }
        if !needed, isIn { chatsWaiting.removeAll { $0 === chat } }
        noteWaitingIDs()
        publishSnapshot()
    }

    /// A chat that's closed, deleted or forgotten no longer waits here. Its mark stayed, and the badge, Home, the widget and the
    /// Watch counted a chat that nobody could answer.
    private func forgetClosedWaiting() {
        let open = chatsWaiting.filter { chat in registry.all.contains { $0 === chat } }
        guard open.count < chatsWaiting.count else { return }
        chatsWaiting = open
        noteWaitingIDs()
        publishSnapshot()
    }

    /// An attach brought a chat its id. One that waits under another now takes its mark along: left under the old one, the
    /// answer never took it away.
    func noteAttachedID() {
        if noteWaitingIDs() { publishSnapshot() }
    }

    /// True when the ids changed.
    @discardableResult private func noteWaitingIDs() -> Bool {
        let ids = Set(chatsWaiting.map(\.storedID))
        guard ids != needsAttention else { return false }
        needsAttention = ids
        return true
    }

    /// Called by whoever wants widgets refreshed (`WidgetCenter.reloadAllTimelines` lives in the app).
    public var onSnapshotPublished: (@MainActor (WidgetSnapshot) -> Void)?
    private var recentSessions: [StoredSession] = []

    /// The widget's and the Watch's context figure: a live figure only, never a remembered one, since neither
    /// can say "about". The first running chat's, else the last chat's.
    nonisolated static func snapshotContextPercent(runningFirst: ContextFill?, last: ContextFill?) -> Int? {
        func live(_ f: ContextFill?) -> Int? {
            if case .known(let percent, _, _, let estimated)? = f, !estimated { return percent }
            return nil
        }
        return live(runningFirst) ?? live(last)
    }

    /// Refreshes the recent-sessions list and writes the widget snapshot. Safe to call often.
    ///
    /// Away with a turn running, it is owed rather than run (see `owedSnapshot`), and runs once
    /// when the last turn ends (the state the widgets are left showing) or on the way back.
    public func publishSnapshot(refreshSessions: Bool = false) {
        if isAway, registry.all.contains(where: \.isRunning) {
            owedSnapshot = true
            owedSessionsRefresh = owedSessionsRefresh || refreshSessions
            return
        }
        let refreshSessions = refreshSessions || owedSessionsRefresh
        owedSnapshot = false
        owedSessionsRefresh = false
        Task {
            if refreshSessions || recentSessions.isEmpty {
                if let r: SessionListResponse = try? await api.get("/api/sessions", query: [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: "8")], profile: selectedProfile) {
                    recentSessions = r.sessions
                    lastListAnswered = true
                } else {
                    lastListAnswered = false
                }
            }
            let chats = recentSessions.map { s in
                // A chat not open here is working by the gateway's word, on the watch: without its
                // own socket it opens none, and the complications never showed one at work.
                WidgetSnapshot.Chat(id: s.id, title: s.displayTitle, profile: s.profile ?? selectedProfile ?? "default", lastActive: s.lastActive,
                                    running: chatForStored(s.id)?.isRunning ?? (httpCountsAsOnline && s.isActive == true), needsYou: needsAttention.contains(s.id))
            }
            let ctx = Self.snapshotContextPercent(runningFirst: registry.all.first { $0.isRunning }?.contextFill, last: registry.all.last?.contextFill)
            // The overview numbers are written by Home or the widget; a rewrite here keeps them.
            let kept = WidgetSnapshot.load()?.usage
            var snap = WidgetSnapshot(gatewayName: connection.name, connectionID: connection.id.uuidString, profile: selectedProfile ?? "default",
                                      needsAttention: chatsWaiting.count, chats: chats, contextPercent: ctx,
                                      connected: socketState.isOpen || (httpCountsAsOnline && lastListAnswered), usage: kept)
            snap.throughRelay = throughRelay ? true : nil
            // The demo's chats stay in the app: not in the widgets' stored data, nor on the Watch.
            guard !isEphemeral else { return }
            snap.save()
            onSnapshotPublished?(snap)
        }
    }
}

public extension Notification.Name {
    public static let hermesSessionsChanged = Notification.Name("hermesSessionsChanged")
    /// `/new` in a chat: the app opens a fresh chat with the same bot (userInfo "profile").
    public static let hermesNewChatRequested = Notification.Name("hermesNewChatRequested")
    /// A piece of reply text arrived for a chat (`storedID`, `count` characters).
    public static let hermesStreamDelta = Notification.Name("hermesStreamDelta")
    /// A reply finished (`storedID`, `text`: the whole assistant turn), for reading it aloud.
    public static let hermesReplyCompleted = Notification.Name("hermesReplyCompleted")
    public static let hermesCronChanged = Notification.Name("hermesCronChanged")
    /// A bot's folder was renamed on a gateway (#315): userInfo "old", "new" and the gateway's "connectionID". Open chats
    /// of the old name are stale; the lists reload on `hermesSessionsChanged` as usual.
    public static let hermesBotRenamed = Notification.Name("hermesBotRenamed")
    /// A bot was deleted on a gateway: userInfo "name" and the gateway's "connectionID". What is kept or open for that bot
    /// is done with, also when another bot gets the name later.
    static let hermesBotDeleted = Notification.Name("hermesBotDeleted")
    public static let hermesOpenSession = Notification.Name("hermesOpenSession")
}
