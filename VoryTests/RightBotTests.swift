import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// What a chat's attaches went out under, and what they're answered.
@MainActor final class Attaches {
    /// The bot each `session.resume` names (`ChatSession.profile`, which goes with every call of the chat's).
    private(set) var bots: [String?] = []
    /// The id the gateway answers with; nil for the one it was asked for.
    var id: String?
    var title = "Bot Chat"
    /// It doesn't have the chat.
    var isGone = false

    /// The questions the chat still waits on.
    var open: [JSONValue] = []
    /// It answers only once this is over.
    var holds = false

    func answer(_ method: String, for c: ChatSession) async throws -> JSONValue {
        guard method == "session.resume" else { return .object([:]) }
        bots.append(c.profile)
        while holds { try await Task.sleep(for: .milliseconds(5)) }
        if isGone { throw RPCError(code: 4007, message: "session not found") }
        return .object(["session_id": "live", "stored_session_id": .string(id ?? c.storedID), "running": false,
                        "info": .object(["title": .string(title)]), "messages": .array([]), "open_requests": .array(open)])
    }
}

/// A chat's connection, which the test takes away and gives back.
@MainActor final class Way {
    var isUp = true
    /// How often it was there for one who waited for it.
    private(set) var passed = 0
    func ready() async throws {
        while !isUp { try await Task.sleep(for: .milliseconds(5)) }
        passed += 1
    }
}

/// What each bot's store has of a chat: one message that says whose it is. It goes out once the test lets it.
final class BotPages: URLProtocol {
    final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [(bot: String, go: @Sendable () -> Void)] = []
        private var all: [String] = []
        /// The bots that were asked for theirs, in order.
        var asked: [String] { lock.withLock { all } }
        fileprivate func add(_ bot: String, _ go: @escaping @Sendable () -> Void) { lock.withLock { all.append(bot); waiting.append((bot, go)) } }
        func letOut(_ bot: String) {
            let going = lock.withLock { let g = waiting.filter { $0.bot == bot }; waiting.removeAll { $0.bot == bot }; return g }
            for one in going { one.go() }
        }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var shelves: [String: Shelf] = [:]
    static func shelf(_ host: String) -> Shelf { lock.withLock { let s = Shelf(); shelves[host] = s; return s } }
    private static func shelf(of request: URLRequest) -> Shelf? {
        guard let url = request.url, url.path.hasSuffix("/messages"), let host = url.host() else { return nil }
        return lock.withLock { shelves[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool { shelf(of: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let shelf = Self.shelf(of: request) else { return }
        let bot = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value ?? "nobody"
        // Its client is told on the thread it was started on.
        nonisolated(unsafe) let it = self, loop = CFRunLoopGetCurrent()
        shelf.add(bot) {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { it.say(url, #"{"messages": [{"role": "assistant", "content": "\#(bot)'s"}]}"#) }
            CFRunLoopWakeUp(loop)
        }
    }
    private func say(_ url: URL, _ body: String) {
        guard let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A gateway with two bots, "ada" and "gizmo", of which "ada" is picked. Its store of Bot Chats is answered by the test, its other
/// questions with "not found", and nothing goes to a network.
@MainActor struct TwoBots {
    let rt: GatewayRuntime, store = BotChatGateway(), host: String, http: ChatHTTP.Log
    var s: BotChats { rt.botChats }

    /// `lines`: what its socket connects to; without it it isn't connected. `keeps`: this device keeps its chats' messages. Otherwise it's like the
    /// demo's, of which nothing is kept.
    /// `answers`: what answers its requests before the others do.
    init(bots: [String] = ["ada", "gizmo"], lines: LostAnswerTests.Lines? = nil, keeps: Bool = false, answers: [AnyClass] = []) throws {
        host = "h-\(UUID().uuidString.lowercased()).example.test"
        http = ChatHTTP.log(host)
        let transport = GatewayTransport(makeHTTPSession: {
            let c = URLSessionConfiguration.ephemeral
            c.protocolClasses = answers + [BotRows.self, BotPages.self, ChatHTTP.self]
            return URLSession(configuration: c)
        }, makeFramePipe: { request, session in lines?.make() ?? GatewayTransport.network.makeFramePipe(request, session) }, isInProcess: !keeps)
        let connection = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://\(host)"), authMode: .sessionToken)
        let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.rightbot." + UUID().uuidString))
        rt = GatewayRuntime(connection: connection, store: ConnectionStore(defaults: defaults, connections: []), transport: transport)
        rt.profiles = bots.map { ProfileInfo(name: $0) }
        rt.selectedProfile = "ada"
        rt.botChats.gateway = store.gateway
    }

    /// The chats' first messages, each bot's own. Without it nobody has any.
    func pages() -> BotPages.Shelf { BotPages.shelf(host) }

    /// Opened as a notification, a link or the list does it. Its attaches are answered by `attaches`. `ready`: its wait for the connection.
    func open(_ id: String, _ title: String?, of bot: String?, _ attaches: Attaches, ready: (@MainActor () async throws -> Void)? = nil) async throws -> ChatSession {
        let c = try await rt.openChat(storedID: id, title: title, profile: bot)
        // Before its opening has its first turn, or its attach would go to the real address.
        try #require(c.runtimeID.isEmpty && c.isResuming, "NOT TESTED: its opening was under way already")
        c.readyStandIn = ready
        c.gatewayStandIn = { [weak c] method, _ in
            guard let c else { throw CancellationError() }
            return try await attaches.answer(method, for: c)
        }
        return c
    }

    /// What stands against one change, asked with a new tap; nil when it may be made.
    func refusal(_ id: String, _ change: BotChats.Change = .delete, titles: [String?] = []) async -> BotChats.Refusal? {
        do { try await s.allow(change, id, titles: titles, bot: "gizmo", tap: ChatTap(epoch: s.epoch, bot: "gizmo", sends: [:])) } catch {
            if let r = error as? BotChats.Refusal { return r }
            Issue.record("not a refusal: \(error)")
        }
        return nil
    }

    /// The store's first answer is in.
    func known() async throws {
        #expect(await refusal("any") == nil)
        try #require(s.isKnown && s.bot(of: "bc") == "gizmo", "NOT TESTED: the list never came: \(store.soFar)")
    }

    var soFar: String {
        "\(store.soFar); open \(rt.chats.map { "\($0.storedID) of \($0.profile ?? "nobody"), opening \($0.isResuming), \($0.resumeError ?? "no error")" })"
    }

    /// Waits for `done`, 10 s at most, and says what there was by then.
    func until(at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(10)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        if !done() { Issue.record("Waited 10 s. By then: \(soFar)", sourceLocation: place) }
    }
}

/// Under which bot's name a chat is opened (#991). Under another's the gateway doesn't refuse: it copies the chat to that bot and puts
/// the original away.
@MainActor @Suite struct RightBotTests {
    // MARK: Nobody has it

    private func heard(_ p: TwoBots, _ id: String) async -> String {
        do {
            let c = try await p.rt.openChat(storedID: id, title: nil)
            c.gatewayStandIn = { _, _ in .object([:]) }
            return "opened under \(c.profile ?? "no name")"
        } catch { return error.localizedDescription }
    }

    /// No bot has it, and nobody said whose it is: that it isn't the picked one's is all that's known.
    @Test func aChatNoBotHasIsNotOpened() async throws {
        let p = try TwoBots()
        #expect(await heard(p, "nowhere") == "Vory couldn't find which bot this chat belongs to.")
        #expect(p.rt.chats.isEmpty, "\(p.soFar)")
    }

    /// With one bot it can't be another's. The picked one can be gone.
    @Test func withOneBotItIsThatOnes() async throws {
        let p = try TwoBots(bots: ["solo"])
        #expect(await heard(p, "new") == "opened under solo")
    }

    /// Which bots there are couldn't be read.
    @Test func withoutTheListOfBotsNobodyIsNamed() async throws {
        let p = try TwoBots(bots: [])
        let said = await heard(p, "nowhere")
        #expect(!said.hasPrefix("opened"), "\(said)")
        #expect(p.rt.chats.isEmpty, "\(p.soFar)")
    }

    // MARK: A Bot Chat is its bot's

    /// Whoever is named, and also under an id it had before. The bots aren't asked for it.
    @Test(arguments: ["ada", "gizmo", nil], ["bc", "bc-2"]) func theStoresBotWinsOverTheNamedOne(named: String?, id: String) async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.store.bots = [("gizmo", "bc", "bc-2")]
        try await p.known()
        let c = try await p.open(id, "Logs", of: named, attaches)
        await c.awaitResume()
        #expect(attaches.bots == ["gizmo"], "\(p.soFar)")
        #expect(c.profileName == "gizmo")
    }

    /// A notification's chat has no title, and the first list isn't in yet.
    @Test(arguments: [nil, "Bot Chat"]) func oneThatCanBeABotChatWaitsForTheFirstList(title: String?) async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.store.holds = true
        let c = try await p.open("bc", title, of: "ada", attaches)
        await p.until { p.store.reads == 1 || !attaches.bots.isEmpty }
        #expect(attaches.bots.isEmpty, "attached before it was known whose it is, under \(attaches.bots)")
        p.store.release()
        await c.awaitResume()
        #expect(attaches.bots == ["gizmo"], "\(p.soFar)")
        #expect(c.resumeError == nil && c.runtimeID == "live")
    }

    /// Asked for again meanwhile, by a page and by a reply: one chat, one read, one attach.
    @Test func askedForTwiceItWaitsOnce() async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.store.holds = true
        let c = try await p.open("bc", nil, of: "ada", attaches), again = Task { try await p.rt.openChat(storedID: "bc", title: nil, profile: "ada", waitForResume: true) }
        await p.until { p.store.reads == 1 || !attaches.bots.isEmpty }
        for _ in 0..<50 { await Task.yield() }
        p.store.release()
        #expect(try await again.value === c)
        #expect(attaches.bots == ["gizmo"] && p.store.reads == 1 && p.rt.chats.count == 1, "\(attaches.bots); \(p.soFar)")
    }

    /// The connection goes while the first list is read, and stays away for longer than that wait. The chat doesn't go out under the name it
    /// has: the next connection is asked. Only once more: if that one goes too, it goes on.
    @Test(arguments: [1, 2]) func aConnectionThatGoesDuringTheFirstListHasTheNextOneAsked(times: Int) async throws {
        let p = try TwoBots(), attaches = Attaches(), way = Way()
        p.s.limit = 3
        p.store.list = .silence
        _ = try await p.open("bc", nil, of: "ada", attaches, ready: way.ready)
        await p.until { p.store.reads == 1 || !attaches.bots.isEmpty }
        way.isUp = false
        p.s.noteDropped()
        try await Task.sleep(for: .seconds(3.5))
        #expect(attaches.bots.isEmpty, "attached before the next connection was asked, under \(attaches.bots)")
        if times == 1 { p.store.list = nil }
        p.s.limit = 60
        way.isUp = true
        p.s.noteConnected()
        if times == 2 {
            await p.until { way.passed == 2 || !attaches.bots.isEmpty }
            for _ in 0..<50 { await Task.yield() }
            way.isUp = false
            p.s.noteDropped()
        }
        await p.until { !attaches.bots.isEmpty }
        #expect(attaches.bots == [times == 1 ? "gizmo" : "ada"], "passed \(way.passed) times; \(p.soFar)")
    }

    /// Any other title: a list that never comes holds nothing up.
    @Test func anyOtherDoesNotWait() async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.store.list = .silence
        let c = try await p.open("c1", "Logs", of: "ada", attaches)
        await c.awaitResume()
        #expect(attaches.bots == ["ada"] && p.store.reads == 0, "\(p.soFar)")
    }

    enum Without: CaseIterable, Sendable { case silence, failure, unknownCall, noBots }

    /// The list doesn't come, or names nobody: it goes on under the name it was opened with, after `limit` at most.
    @Test(arguments: Without.allCases) func withoutAnAnswerItGoesOnUnderTheNameItHas(without: Without) async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.s.limit = without == .silence ? 0.4 : 60
        p.store.list = switch without {
        case .silence: .silence
        case .failure: .error(RPCError(code: 5061, message: "profiles.list failed"))
        case .unknownCall: .error(RPCError(code: RPCError.methodNotFound, message: "unknown method: profiles.list"))
        case .noBots: .json(.object([:]))
        }
        let clock = ContinuousClock(), start = clock.now
        let c = try await p.open("bc", nil, of: "ada", attaches)
        await c.awaitResume()
        #expect(attaches.bots == ["ada"] && c.resumeError == nil, "\(p.soFar)")
        #expect(clock.now - start < .seconds(20), "it waited for more than the answer: \(clock.now - start)")
    }

    /// Closed while it waits, for the list or for the next connection: nothing is attached for it any more.
    @Test(arguments: [false, true]) func closedWhileItWaitsItIsNotAttached(away: Bool) async throws {
        let p = try TwoBots(), attaches = Attaches(), way = Way()
        p.store.holds = true
        let c = try await p.open("bc", nil, of: "ada", attaches, ready: way.ready)
        await p.until { p.store.reads == 1 || !attaches.bots.isEmpty }
        if away {
            way.isUp = false
            p.s.noteDropped()
        }
        await c.close()
        p.store.release()
        if away {
            way.isUp = true
            p.s.noteConnected()
        }
        await c.awaitResume()
        #expect(attaches.bots.isEmpty, "attached under \(attaches.bots)")
    }

    // MARK: What it shows until it's attached

    private func texts(_ c: ChatSession) -> [String] { c.items.compactMap { if case .assistant(let text, _, _) = $0.kind { text } else { nil } } }

    /// The first messages are asked for at once, under the named bot, and can come before it's known whose the chat is, or after. Under
    /// that name they're another chat's: the right bot's stand there.
    @Test(arguments: [true, false]) func theOtherBotsMessagesDoNotStay(theirsFirst: Bool) async throws {
        let p = try TwoBots(), attaches = Attaches(), pages = p.pages()
        p.store.holds = true
        attaches.holds = true
        defer { attaches.holds = false }
        let c = try await p.open("bc", nil, of: "ada", attaches)
        await p.until { pages.asked == ["ada"] }
        if theirsFirst {
            pages.letOut("ada")
            await p.until { texts(c) == ["ada's"] }
        }
        p.store.release()
        await p.until { pages.asked == ["ada", "gizmo"] }
        if !theirsFirst {
            pages.letOut("ada")
            try await Task.sleep(for: .milliseconds(200))
            #expect(texts(c).isEmpty, "the other bot's messages were put in: \(texts(c))")
        }
        pages.letOut("gizmo")
        await p.until { texts(c) == ["gizmo's"] }
        #expect(texts(c) == ["gizmo's"] && c.isResuming, "\(texts(c)); \(p.soFar)")
    }

    /// A page this device has kept is the chat's own, whichever bot was named.
    @Test func aKeptPageStays() async throws {
        let p = try TwoBots(), attaches = Attaches(), pages = p.pages()
        p.store.holds = true
        attaches.holds = true
        defer { attaches.holds = false }
        let c = try await p.open("bc", nil, of: "ada", attaches)
        c.items = [TranscriptItem(id: "kept", kind: .assistant(text: "kept", reasoning: nil, streaming: false))]
        p.store.release()
        await p.until { !attaches.bots.isEmpty }
        for bot in ["ada", "gizmo"] { pages.letOut(bot) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(texts(c) == ["kept"], "\(texts(c))")
    }

    // MARK: One chat, several ids

    /// The gateway answers an attach with another id than it was asked for: it's still the bot's Bot Chat, whichever came first, the
    /// attach or the list.
    @Test(arguments: [true, false]) func anAttachsOtherIDIsTheSameChats(listFirst: Bool) async throws {
        let p = try TwoBots(), attaches = Attaches()
        attaches.id = "bc-2"
        if listFirst { try await p.known() }
        let c = try await p.open("bc", "Logs", of: "gizmo", attaches)
        await c.awaitResume()
        try #require(c.storedID == "bc-2", "NOT TESTED: \(p.soFar)")
        for id in ["bc", "bc-2"] {
            #expect(await p.refusal(id) == .botChat(.delete), "\(id)")
            #expect(p.s.isBotChat(id) == true && p.s.bot(of: id) == "gizmo", "\(id)")
        }
        // The next list still has only the first.
        p.s.noteChange()
        #expect(await p.refusal("bc-2") == .botChat(.delete))
    }

    enum After: CaseIterable, Sendable { case theNewOne, itself, gone, another, failure }

    /// The list names another chat for the bot than before. What came after the earlier one says what that is now.
    @Test(arguments: After.allCases) func anEarlierIDIsWhatCameAfterIt(after: After) async throws {
        let p = try TwoBots(), path = "/api/sessions/bc/latest-descendant"
        try await p.known()
        p.store.bots = [("gizmo", "new", "new")]
        p.store.paths[path] = switch after {
        case .theNewOne: .json(["session_id": "new"])
        case .itself: .json(["session_id": "bc"])
        case .gone: .notFound
        case .another: .json(["session_id": "elsewhere"])
        case .failure: .error(HermesAPIError.http(status: 500, detail: "no"))
        }
        p.s.noteChange()
        let changes: [BotChats.Change] = [.delete, .archive, .rename, .move]
        var said: [BotChats.Refusal?] = []
        for change in changes { said.append(await p.refusal("bc", change)) }
        switch after {
        case .theNewOne:
            // Shortened: the same chat.
            #expect(said == changes.map { .botChat($0) })
            #expect(p.s.isBotChat("bc") == true && p.s.bot(of: "bc") == "gizmo")
        case .itself, .gone:
            // Put away, and another begun: an ordinary chat.
            #expect(said == changes.map { _ in nil })
            #expect(p.s.isBotChat("bc") == false && p.s.bot(of: "bc") == nil)
        case .another, .failure:
            // Not known. That only holds back.
            #expect(said == changes.map { _ in .unchecked })
            #expect(p.s.isBotChat("bc") == true && p.s.bot(of: "bc") == "gizmo" && p.s.closing("bc", title: "Logs", bot: "gizmo") == .asks)
            // The next tap has it asked again.
            p.store.paths[path] = .json(["session_id": "bc"])
            #expect(await p.refusal("bc") == nil, "\(p.soFar)")
            #expect(p.s.isBotChat("bc") == false)
        }
        #expect(p.s.isBotChat("new") == true && p.s.bot(of: "new") == "gizmo")
    }

    /// Words that didn't go from a notification, for a Bot Chat under an id it had before: they're in its box, that of its open page
    /// if there's one.
    @Test(arguments: [true, false]) func wordsThatDidNotGoAreInTheBotChatsBox(open: Bool) async throws {
        let p = try TwoBots(), one = "bc-" + UUID().uuidString, two = one + "-2", attaches = Attaches()
        defer { for id in [one, two] { UserDefaults.standard.removeObject(forKey: "composerDraft." + id) } }
        p.store.bots = [("gizmo", one, two)]
        _ = await p.refusal("any")
        try #require(p.s.bot(of: one) == "gizmo", "NOT TESTED: \(p.soFar)")
        // Closed, it opens under the id it has now. Open, its page can still have the first one.
        let page: ChatSession, asked = open ? two : one
        if open {
            page = try await p.open(one, "Logs", of: "gizmo", attaches)
            await page.awaitResume()
        } else { page = ChatSession(runtime: p.rt, storedID: two, title: nil, profile: "gizmo") }
        ComposerDrafts.putBack(UnsentWords("Two bags then"), for: asked, on: p.rt)
        #expect(ComposerDrafts.load(for: page) == "Two bags then", "the words are in a box nobody sees")
    }

    // MARK: Two bots' chats under one id

    /// The gateway names these now, in this order, each by its ids, first and last, and the store has it. None: it names no Bot Chat for
    /// that bot.
    private func names(_ bots: KeyValuePairs<String, [String]>, _ p: TwoBots) async {
        p.store.list = .json(.object(["profiles": .array(bots.map { bot, ids in
            .object(["name": .string(bot), "canonical_session": ids.isEmpty ? .null : .object(["id": .string(ids[0]), "resolved_id": .string(ids[ids.count - 1])])])
        })]))
        p.s.noteChange()
        #expect(await p.refusal("any") == nil, "\(p.soFar)")
    }

    /// Since a wrong move two bots have one under the same id, and the gateway names it for both. It opens as that of the bot it's opened
    /// for. One named for a bot that has none under it goes to one that has.
    @Test(arguments: ["ada", "gizmo", "else"], [true, false]) func underOneIDEachBotsIsItsOwn(named: String, known: Bool) async throws {
        let p = try TwoBots(), attaches = Attaches()
        await names(["ada": ["bc"], "gizmo": ["bc"]], p)
        let list = p.store.list, q = try TwoBots()
        q.store.list = list
        let c = try await (known ? p : q).open("bc", "Bot Chat", of: named, attaches)
        await c.awaitResume()
        #expect(attaches.bots == [named == "gizmo" ? "gizmo" : "ada"], "\((known ? p : q).soFar)")
    }

    enum Tapped: CaseIterable, Sendable { case gizmos, gizmosInDoubt, nobodys, adas }

    /// ada's was archived elsewhere, so that the gateway names none for it any more. That lets ada's go, and not gizmo's under the same id,
    /// which is its real one, or may be.
    @Test(arguments: Tapped.allCases) func anotherBotsArchivedOneLetsNoneGo(tapped: Tapped) async throws {
        let p = try TwoBots()
        p.store.paths["/api/sessions/bc"] = .json(["archived": true, "auto_archived": false, "end_reason": .null])
        p.store.paths["/api/sessions/bc/latest-descendant"] = .error(HermesAPIError.http(status: 500, detail: "no"))
        await names(["ada": ["bc"], "gizmo": ["bc"]], p)
        await names(["ada": [], "gizmo": [tapped == .gizmosInDoubt ? "new" : "bc"]], p)
        let bot = switch tapped { case .gizmos, .gizmosInDoubt: "gizmo"; case .nobodys: ""; case .adas: "ada" }
        var said: (any Error)?
        do { try await p.rt.deleteChat("bc", title: "Bot Chat", profile: bot, tap: p.rt.chatTap()) } catch { said = error }
        let went = p.http.changes.map { "\($0.method) \($0.path) \($0.bot ?? "nobody")" }
        if tapped == .adas {
            #expect(said == nil && went == ["DELETE /api/sessions/bc ada"], "\(String(describing: said)), \(went)")
        } else {
            #expect(said as? BotChats.Refusal == .botChat(.delete), "\(String(describing: said))")
            #expect(went.isEmpty, "a Bot Chat was deleted: \(went)")
        }
    }

    /// An attach of ada's chat was answered with another id. gizmo's Bot Chat goes under the first one, and doesn't get ada's other for that.
    @Test func anAttachsOtherIDIsOnlyThatBots() async throws {
        let p = try TwoBots(), attaches = Attaches()
        (attaches.id, attaches.title) = ("ada-2", "Logs")
        let c = try await p.open("bc", "Logs", of: "ada", attaches)
        await c.awaitResume()
        try #require(c.storedID == "ada-2" && attaches.bots == ["ada"], "NOT TESTED: \(p.soFar)")
        try await p.known()
        #expect(p.s.isBotChat("ada-2") == false && p.s.bot(of: "ada-2") == nil, "it's taken for \(p.s.bot(of: "ada-2") ?? "nobody")'s")
        #expect(await p.refusal("ada-2") == nil)
    }

    /// The gateway names another one for gizmo, and for ada one under an id that gizmo's had last. gizmo's earlier ones don't become ada's:
    /// what came after them is asked, for gizmo.
    @Test func anEarlierOneStaysItsBots() async throws {
        let p = try TwoBots()
        p.store.paths["/api/sessions/bc-2/latest-descendant"] = .json(["session_id": "new"])
        await names(["ada": [], "gizmo": ["bc", "bc-2"]], p)
        await names(["ada": ["bc-2"], "gizmo": ["new"]], p)
        #expect(await p.refusal("bc") == .botChat(.delete))
        #expect(p.s.bot(of: "bc") == "gizmo" && p.s.bot(of: "bc-2") == "ada", "bc is \(p.s.bot(of: "bc") ?? "nobody")'s")
        #expect(p.store.asked.map(\.bot) == ["gizmo"], "\(p.soFar)")
    }

    /// Both bots' went under one id, and both have another now: what came after it is asked for each.
    @Test func whatCameAfterIsAskedForEachBot() async throws {
        let p = try TwoBots()
        await names(["ada": ["bc"], "gizmo": ["bc"]], p)
        p.store.holdsLookups = true
        defer { p.store.releaseLookups() }
        await names(["ada": ["ada-new"], "gizmo": ["new"]], p)
        await p.until { !p.store.asked.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        let asked = p.store.asked.map { $0.bot ?? "nobody" }
        #expect(asked.sorted() == ["ada", "gizmo"], "\(p.soFar)")
        guard asked.count == 2 else { return }
        p.store.releaseLookups()
        await p.until { p.s.isBotChat("bc") == false }
    }

    /// The gateway names one for ada under the id that gizmo's goes by: ada's doesn't get the other ids gizmo's had.
    @Test func anotherBotsUnderTheSameIDHasNoneOfItsEarlierOnes() async throws {
        let p = try TwoBots()
        await names(["ada": [], "gizmo": ["bc", "bc-2"]], p)
        await names(["ada": ["bc"], "gizmo": ["bc", "bc-3"]], p)
        #expect(p.s.bot(of: "bc-2") == "gizmo", "it's taken for \(p.s.bot(of: "bc-2") ?? "nobody")'s")
        #expect(p.s.bot(of: "bc-3") == "gizmo" && p.s.bot(of: "bc") == "ada")
    }

    // MARK: One that doesn't know its bot

    /// Opened while nobody was picked, without a name, and its attach didn't say whose it is. "ada" is picked since: it isn't ada's for that.
    private func unnamed(_ p: TwoBots) async throws -> ChatSession {
        p.rt.selectedProfile = nil
        let c = ChatSession(runtime: p.rt, storedID: "s1", title: "Logs", profile: nil)
        p.rt.selectedProfile = "ada"
        let attaches = Attaches()
        attaches.title = "Logs"
        c.gatewayStandIn = { [weak c] method, _ in
            guard let c else { return .null }
            return try await attaches.answer(method, for: c)
        }
        p.rt.registry.add(c)
        c.beginResume()
        await c.awaitResume()
        // `knownBot`, by what it's made of: a tree without the fix has no such name.
        try #require(c.profile == nil && c.info?.profileName == nil, "NOT TESTED: it knows a bot, \(c.profileName ?? "nobody")")
        return c
    }

    @Test func oneThatDoesNotKnowItsBotIsNotClosedWithTheOneThatIsPicked() async throws {
        let p = try TwoBots(), c = try await unnamed(p)
        #expect(p.rt.chatForStored("s1", of: "ada") == nil && p.rt.chatForStored("s1", of: nil) === c)
        p.rt.closeChats(ofDeletedBot: "ada")
        #expect(p.rt.chats.first === c, "closed with a bot that's only picked")
        p.rt.forgetChats(of: "ada")
        #expect(p.rt.chats.first === c, "forgotten with a bot that's only picked")
    }

    /// It can be the chat that's to be deleted, whoever is picked: what was written in it counts, and it isn't closed.
    @Test(arguments: ["ada", "gizmo"]) func whatIsWrittenInOneThatDoesNotKnowItsBotCounts(picked: String) async throws {
        let p = try TwoBots(), c = try await unnamed(p)
        p.rt.selectedProfile = picked
        let tap = p.rt.chatTap()
        _ = await c.send("hello")
        try #require(c.sendsBegun == 1, "NOT TESTED: nothing was sent")
        var said: (any Error)?
        do { try await p.rt.deleteChat("s1", title: "Logs", profile: "ada", tap: tap) } catch { said = error }
        #expect(said as? BotChats.Refusal == .writtenIn, "deleted with what was written in it")
        #expect(p.rt.chats.first === c)
    }

    // MARK: A question from a chat that isn't open here

    /// It names its chat by the live id only, which no bot's store knows. An answer from here, a "no" as well, would settle it for
    /// every client: nothing goes out, and no chat is made for it on a guess. It's there once its chat is opened.
    @Test func aQuestionFromAChatNobodyHasIsLeftOpen() async throws {
        let lines = LostAnswerTests.Lines(), p = try TwoBots(lines: lines), attaches = Attaches()
        await p.rt.socket.connect()
        await p.until { p.rt.socketState.isOpen }
        let line = try #require(lines.all.last, "NOT TESTED: no connection")
        line.say(#"{"jsonrpc":"2.0","id":"srq-1","method":"approval","params":{"session_id":"live-9","request_id":"ap-1","command":"ls"}}"#)
        await p.until { p.http.reads("/api/sessions/live-9").count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(p.rt.chats.isEmpty, "a chat was made for it: \(p.soFar)")
        #expect(lines.answers(to: "srq-1").isEmpty, "it was answered: \(lines.answers(to: "srq-1"))")
        for c in p.rt.chats { await c.close() }

        attaches.open = [["id": "srq-1", "method": "approval", "params": ["session_id": "live", "request_id": "ap-1", "command": "ls"]]]
        let c = try await p.open("c9", "Logs", of: "gizmo", attaches)
        await c.awaitResume()
        #expect(c.cards.map(\.id) == ["srq-1"], "\(c.cards.map(\.id)); \(p.soFar)")
        await p.rt.socket.disconnect()
    }
}
