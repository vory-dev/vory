import Foundation
import Testing
@testable import VoryCore

/// #244: a gateway that answers only after the launch has given up waiting for it. The first connection after that attached the
/// chats and asked for nothing else: no bots, no projects, no registration for notifications, and no word that this client
/// answers approvals. The gateway is made up here, over the socket and over HTTP, and everything on this side of it is the app's.
@MainActor @Suite(.serialized) struct LateGatewayTests {
    /// Where the gateway is: nowhere, over HTTP alone, there with a socket that isn't ready yet, or there.
    enum Way: Sendable { case away, webOnly, notReady, there }

    /// Keeps what it was asked while it was there, in order, over both. `folder` is the one it runs from: its default bot's, or one
    /// of its own that its list of bots doesn't have.
    final class Gateway: @unchecked Sendable {
        private let lock = NSLock()
        private var way: Way
        private var calls: [(name: String, bot: String)] = []
        private var unanswered: Set<String>
        private var pipes: [Pipe] = [], turnedAway = 0
        let host = "late-\(UUID().uuidString.lowercased()).example.test"
        let folder: String, refuses: Set<String>

        init(_ way: Way, folder: String = LateGatewayTests.usual, unanswered: Set<String> = [], refuses: Set<String> = []) {
            self.way = way
            self.folder = folder
            self.unanswered = unanswered
            self.refuses = refuses
            Web.add(self)
        }

        var isOnTheWeb: Bool { lock.withLock { way != .away } }
        /// The sockets it refused, and the ones it took.
        var refused: Int { lock.withLock { turnedAway } }
        var taken: Int { lock.withLock { pipes.count } }
        var names: [String] { lock.withLock { calls.map(\.name) } }
        func count(_ name: String) -> Int { names.filter { $0 == name }.count }
        /// The bot each of these calls named, in their order.
        func bots(of name: String) -> [String] { lock.withLock { calls.filter { $0.name == name }.map(\.bot) } }
        /// How often it was asked for each of what a connection is asked for.
        var tally: [String: Int] { Dictionary(uniqueKeysWithValues: LateGatewayTests.once.keys.map { ($0, count($0)) }) }

        /// It's there from now on, and ready on the sockets that wait for that.
        func comes() {
            let open = lock.withLock { () -> [Pipe] in
                way = .there
                return pipes
            }
            for p in open { p.push(LateGatewayTests.ready) }
        }
        func answersAll(but names: Set<String> = []) { lock.withLock { unanswered = names } }
        /// The newest socket is lost, as a network loses one.
        func drops() { lock.withLock { pipes.last }?.close() }
        /// It's gone, over both, and the socket with it.
        func goes() {
            lock.withLock { way = .away }
            drops()
        }

        func note(_ name: String, bot: String = "") { lock.withLock { calls.append((name, bot)) } }

        func pipe() -> Pipe {
            lock.withLock {
                let p = Pipe(self, refuses: way == .away || way == .webOnly, ready: way == .there)
                if way == .away || way == .webOnly { turnedAway += 1 } else { pipes.append(p) }
                return p
            }
        }

        func take(_ frame: String, on pipe: Pipe) {
            guard let f = try? JSONDecoder().decode(JSONValue.self, from: Data(frame.utf8)), let method = f["method"]?.stringValue,
                  let id = f["id"]?.doubleValue.map({ Int($0) }) else { return }
            let bot = f["params"]?["profile"]?.stringValue ?? "", key = f["params"]?["key"]?.stringValue
            let name = key.map { "\(method) \($0)" } ?? method
            note(name, bot: bot)
            guard !lock.withLock({ unanswered.contains(name) }) else { return }
            guard !refuses.contains(name) else {
                pipe.push(#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":4002,"message":"unknown config key: profile"}}"#)
                return
            }
            let result = switch name {
            case "client.capabilities": #"{"server_requests":["approval"]}"#
            case "groups.capabilities": #"{"driver":true,"methods":["groups.log"]}"#
            case "config.get profile": #"{"home":"\#(folder)"}"#
            case "projects.list": #"{"projects":[]}"#
            case "session.resume": #"{"session_id":"live-1","stored_session_id":"kept-1","messages":[]}"#
            default: "{}"
            }
            pipe.push(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
        }

        var transport: GatewayTransport {
            GatewayTransport(makeHTTPSession: {
                let c = URLSessionConfiguration.ephemeral
                c.protocolClasses = [Web.self]
                return URLSession(configuration: c)
            }, makeFramePipe: { _, _ in self.pipe() }, isInProcess: true)
        }
    }

    final class Pipe: GatewayFramePipe, @unchecked Sendable {
        private enum Next { case frame(String), closed, wait }
        private let gateway: Gateway, ready: Bool
        private let lock = NSLock()
        private var inbox: [String] = [], waiting: CheckedContinuation<String, Error>?
        private var closed: Bool

        init(_ gateway: Gateway, refuses: Bool, ready: Bool) {
            self.gateway = gateway
            closed = refuses
            self.ready = ready
        }

        func resume() { if ready { push(LateGatewayTests.ready) } }
        func send(_ text: String) async throws {
            guard !lock.withLock({ closed }) else { throw URLError(.networkConnectionLost) }
            gateway.take(text, on: self)
        }
        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                let next: Next = lock.withLock {
                    if closed { return .closed }
                    if !inbox.isEmpty { return .frame(inbox.removeFirst()) }
                    waiting = c
                    return .wait
                }
                switch next {
                case .frame(let f): c.resume(returning: f)
                case .closed: c.resume(throwing: URLError(.networkConnectionLost))
                case .wait: break
                }
            }
        }
        func close() {
            let c = lock.withLock {
                closed = true
                defer { waiting = nil }
                return waiting
            }
            c?.resume(throwing: URLError(.networkConnectionLost))
        }
        var closeInfo: (code: Int, reason: String) { (1006, "") }

        func push(_ frame: String) {
            let c: CheckedContinuation<String, Error>? = lock.withLock {
                guard let w = waiting else { inbox.append(frame); return nil }
                waiting = nil
                return w
            }
            c?.resume(returning: frame)
        }
    }

    /// The gateways' HTTP side, each under its own host.
    final class Web: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var known: [String: Gateway] = [:]
        static func add(_ g: Gateway) { lock.withLock { known[g.host] = g } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let gateway = Self.lock.withLock({ Self.known[url.host() ?? ""] }), gateway.isOnTheWeb else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            gateway.note(url.path())
            var status = 200, body = "{}"
            switch url.path() {
            case "/api/profiles":
                body = #"{"profiles":[{"name":"default","is_default":true,"path":"/made-up/default"},{"name":"work","path":"/made-up/work"}]}"#
            case LateGatewayTests.look:
                body = #"{"active":"default","current":"\#(gateway.folder == LateGatewayTests.usual ? "default" : "custom")"}"#
            case "/api/files/read":
                // The Companion's sign of life is in the folder the gateway runs from, and in no other.
                let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value
                if path == gateway.folder + "/push/status.json" {
                    let sign = Data(#"{"gateway":"https://\#(gateway.host)"}"#.utf8).base64EncodedString()
                    body = #"{"data_url":"data:text/plain;base64,\#(sign)"}"#
                } else {
                    status = 404
                    body = #"{"detail":"File not found"}"#
                }
            case "/api/sessions":
                // A chat, as an ordinary gateway has one: an empty list is asked for again whenever the connection comes or goes.
                body = #"{"sessions":[{"id":"listed-1","title":"Made up"}]}"#
            default: break
            }
            let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// The registrations for notifications: the Companion's folder and the bots each went out with. As in the app, none goes without
    /// the folder, and none gets to a gateway that isn't there.
    @MainActor final class Registrations: PushRegistrationSyncing {
        private let gateway: Gateway
        var sent: [String] = []
        init(_ gateway: Gateway) { self.gateway = gateway }
        func syncRegistration(runtime: GatewayRuntime) async {
            guard let home = runtime.profileHome, gateway.isOnTheWeb else { return }
            sent.append("\(home) \(runtime.profiles.map(\.name).joined(separator: ","))")
        }
    }

    nonisolated static let ready = #"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","session_id":"","payload":{}}}"#
    /// The default bot's folder.
    nonisolated static let usual = "/made-up/default"
    /// What the look for the Companion's folder begins with. Nothing else asks for it while the bot in use is known.
    nonisolated static let look = "/api/profiles/active"
    /// What one connection is asked for, each of it once.
    nonisolated static let once = ["client.capabilities": 1, "/api/profiles": 1, "groups.capabilities": 1, "config.get profile": 1,
                                   "projects.list": 1, "/api/plugins/kanban/boards": 1]
    nonisolated static let bots = "default,work"

    private let domain = "dev.vory.tests.lategateway." + UUID().uuidString

    private func runtime(_ gateway: Gateway, bot: String? = "default") throws -> (GatewayRuntime, Registrations) {
        var c = GatewayConnection(name: "late", gateway: try GatewayURL.normalize("https://\(gateway.host)"), authMode: .sessionToken)
        c.lastProfile = bot
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true)
        let rt = GatewayRuntime(connection: c, store: store, transport: gateway.transport), sent = Registrations(gateway)
        rt.pushRegistrar = sent
        return (rt, sent)
    }

    /// Whether it came in time.
    private func until(_ seconds: Double, _ there: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if there() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return there()
    }
    /// Until nothing new was asked for a second, so that a second round of the same shows.
    private func quiet(_ gateway: Gateway) async throws {
        var last = -1, since = Date()
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            let now = gateway.names.count
            if now != last { last = now; since = Date() }
            if Date().timeIntervalSince(since) >= 1 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("never quiet: \(gateway.names.suffix(12).joined(separator: " "))")
    }

    /// The connection is lost and the next one comes up, with the gateway there all along.
    private func comesBack(_ gateway: Gateway, _ rt: GatewayRuntime) async throws {
        let before = gateway.taken
        gateway.drops()
        let up = try await until(15) { gateway.taken > before && rt.socketState.isOpen }
        try #require(up, "NOT TESTED: no connection again within 15 s of the loss")
        try await quiet(gateway)
    }

    /// A launch that found no gateway and has given up.
    private func gaveUp(_ gateway: Gateway, bot: String? = "default") async throws -> (GatewayRuntime, Registrations) {
        let (rt, sent) = try runtime(gateway, bot: bot)
        await rt.start()
        try #require(gateway.refused >= 2, "NOT TESTED: the launch gave up after \(gateway.refused) refused connections")
        try #require(gateway.names.isEmpty && rt.profiles.isEmpty && sent.sent.isEmpty, "NOT TESTED: asked \(gateway.names), \(rt.profiles.count) bots")
        return (rt, sent)
    }

    // MARK: The gateway comes late

    /// The bot in use is known from the last time, or comes only with the list.
    @Test(arguments: ["default", nil] as [String?]) func aLateGatewayIsAskedForEverythingOnce(bot: String?) async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.away), (rt, sent) = try await gaveUp(gateway, bot: bot)
        gateway.comes()
        let registered = try await until(15) { !sent.sent.isEmpty }
        try await quiet(gateway)
        #expect(registered, "no registration within 15 s of the gateway; asked \(gateway.names)")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        #expect(gateway.tally == Self.once, "asked \(gateway.names)")
        #expect(rt.hasBotMode)
        await rt.stop()
    }

    /// The chat that was open is opened again at the launch, with no gateway there.
    @Test func aLateGatewayHearsWhatTheAppAnswersBeforeTheChatAttaches() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.away), (rt, _) = try await gaveUp(gateway)
        let chat = try await rt.openChat(storedID: "kept-1", title: "Kept", profile: "default")
        await chat.awaitResume()
        try #require(chat.resumeError != nil, "NOT TESTED: the chat was attached with no gateway there")
        gateway.comes()
        let attached = try await until(15) { chat.runtimeID == "live-1" }
        try await quiet(gateway)
        #expect(attached, "the chat wasn't attached within 15 s; asked \(gateway.names)")
        let order = gateway.names.filter { $0 == "client.capabilities" || $0 == "session.resume" }
        #expect(order == ["client.capabilities", "session.resume"], "in this order: \(order)")
        await rt.stop()
    }

    /// A gateway that never answers what the app says of itself: the chat is attached all the same, soon.
    @Test func aChatDoesNotWaitForAnAnswerThatIsNotComing() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.away, unanswered: ["client.capabilities"]), (rt, _) = try await gaveUp(gateway)
        let chat = try await rt.openChat(storedID: "kept-1", title: "Kept", profile: "default")
        await chat.awaitResume()
        try #require(chat.resumeError != nil, "NOT TESTED: the chat was attached with no gateway there")
        gateway.comes()
        let open = try await until(15) { rt.socketState.isOpen }
        try #require(open, "NOT TESTED: no connection within 15 s")
        let began = Date()
        let attached = try await until(8) { chat.runtimeID == "live-1" }
        #expect(attached, "not attached \(Int(Date().timeIntervalSince(began))) s after the connection; asked \(gateway.names)")
        await rt.stop()
    }

    /// The gateway goes away before it has said which folder it runs from. Once it's back, the next connection makes up for it: the
    /// look for the Companion's folder starts only then, and the registration follows it.
    @Test func aConnectionLostOnTheWayIsMadeUpForByTheNext() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there, unanswered: ["config.get profile"]), (rt, sent) = try runtime(gateway)
        let launch = Task { await rt.start() }
        let asked = try await until(10) { gateway.count("config.get profile") == 1 }
        let before = gateway.count(Self.look)
        try #require(asked && before == 0 && sent.sent.isEmpty, "NOT TESTED: asked \(gateway.names), registered \(sent.sent)")
        gateway.goes()
        await launch.value
        // Whatever the loss set off is over, too.
        await rt.registering?.value
        gateway.answersAll()
        gateway.comes()
        let registered = try await until(15) { !sent.sent.isEmpty }
        try await quiet(gateway)
        let after = gateway.count(Self.look)
        print("LATE folder lost: looked for \(before) times before the return, \(after) after it, registered \(sent.sent)")
        #expect(after == 1, "looked for \(after) times after the return; asked \(gateway.names)")
        #expect(registered, "no registration within 15 s of the return; asked \(gateway.names)")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        #expect(gateway.count("client.capabilities") == 2, "once for each of two connections: \(gateway.names)")
        await rt.stop()
    }

    /// The connection is lost during the question before that one. It's noticed all the same.
    @Test func aLossDuringTheFirstQuestionIsMadeUpFor() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there, unanswered: ["groups.capabilities"]), (rt, sent) = try runtime(gateway)
        let launch = Task { await rt.start() }
        let asked = try await until(10) { gateway.count("groups.capabilities") == 1 }
        try #require(asked && !rt.hasBotMode, "NOT TESTED: asked \(gateway.names)")
        gateway.answersAll()
        try await comesBack(gateway, rt)
        await launch.value
        #expect(gateway.bots(of: "groups.capabilities") == ["default", "default"], "asked for \(gateway.bots(of: "groups.capabilities"))")
        #expect(rt.hasBotMode)
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        await rt.stop()
    }

    /// The same as another bot is picked later, with the folder known since the launch.
    @Test func aLossWithTheFolderKnownIsMadeUpForToo() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there), (rt, sent) = try runtime(gateway)
        await rt.start()
        try await quiet(gateway)
        try #require(rt.profileHome == Self.usual && sent.sent.count == 1 && rt.hasBotMode, "NOT TESTED: registered \(sent.sent)")
        gateway.answersAll(but: ["groups.capabilities"])
        rt.selectedProfile = "work"
        let asked = try await until(10) { gateway.bots(of: "groups.capabilities") == ["default", "work"] }
        try #require(asked, "NOT TESTED: asked \(gateway.names)")
        gateway.answersAll()
        try await comesBack(gateway, rt)
        #expect(gateway.bots(of: "groups.capabilities") == ["default", "work", "work"], "asked for \(gateway.bots(of: "groups.capabilities"))")
        #expect(rt.hasBotMode)
        await rt.stop()
    }

    /// Another bot is picked while the launch still waits, which then gives up: the one in use now is asked about, once.
    @Test func aBotPickedMeanwhileIsAskedAboutOnce() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.notReady), (rt, sent) = try runtime(gateway)
        await rt.socket.connect()
        let first = Task { await rt.refreshCapabilities() }
        try await Task.sleep(for: .milliseconds(300))
        rt.selectedProfile = "work"
        try await Task.sleep(for: .milliseconds(300))
        // Its wait is over before the gateway is ready.
        first.cancel()
        await first.value
        try #require(gateway.names.isEmpty && !rt.socketState.isOpen, "NOT TESTED: asked \(gateway.names) before the gateway was ready")
        gateway.comes()
        let registered = try await until(10) { !sent.sent.isEmpty }
        try await quiet(gateway)
        #expect(registered, "no registration within 10 s; asked \(gateway.names)")
        #expect(gateway.bots(of: "groups.capabilities") == ["work"], "asked about \(gateway.bots(of: "groups.capabilities"))")
        // The Companion's folder is the gateway's, whichever bot is picked.
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        await rt.stop()
    }

    /// Where HTTP counts as reaching the gateway (the watch), the launch has registered that way, and nothing is made up for.
    @Test func whereHTTPCountsNothingIsMadeUpFor() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.webOnly), (rt, sent) = try runtime(gateway)
        rt.httpCountsAsOnline = true
        await rt.start()
        await rt.registering?.value
        try #require(gateway.refused >= 2 && sent.sent.count == 1, "NOT TESTED: \(gateway.refused) refused, registered \(sent.sent)")
        gateway.comes()
        let told = try await until(15) { gateway.count("client.capabilities") == 1 }
        try await quiet(gateway)
        #expect(told, "the connection wasn't told what the app answers; asked \(gateway.names)")
        #expect(gateway.count("config.get profile") == 0, "asked over the socket after all: \(gateway.names)")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        await rt.stop()
    }

    // MARK: The gateway is there

    /// It runs from a folder of its own, which only its own answer names. A connection lost later asks for nothing again.
    @Test func theFolderTheGatewayNamesIsTaken() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there, folder: "/srv/made-up"), (rt, sent) = try runtime(gateway)
        await rt.start()
        try await quiet(gateway)
        try await comesBack(gateway, rt)
        let asked = gateway.count("config.get profile")
        print("LATE folder named: registered \(sent.sent), asked \(asked) times over two connections")
        #expect(sent.sent == ["/srv/made-up \(Self.bots)"], "registered \(sent.sent)")
        #expect(asked == 1, "asked \(asked) times: \(gateway.names)")
        await rt.stop()
    }

    /// A refusal is an answer: the folder is taken from the list of bots, and the next connection doesn't ask again.
    @Test func aGatewayThatRefusesToNameItsFolderIsRegisteredOnce() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there, refuses: ["config.get profile"]), (rt, sent) = try runtime(gateway)
        await rt.start()
        try await quiet(gateway)
        try await comesBack(gateway, rt)
        let asked = gateway.count("config.get profile")
        print("LATE folder refused: registered \(sent.sent), asked \(asked) times over two connections")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        #expect(asked == 1, "asked \(asked) times: \(gateway.names)")
        await rt.stop()
    }

    @Test func anOrdinaryLaunchAsksForEverythingOnce() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = Gateway(.there), (rt, sent) = try runtime(gateway)
        await rt.start()
        try await quiet(gateway)
        #expect(gateway.tally == Self.once, "asked \(gateway.names)")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        await rt.stop()
    }

    /// Another gateway is picked: its first connection is asked for everything too, and the one left hears no more.
    @Test func theNextGatewayIsAskedForEverythingOnce() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let first = Gateway(.there), (one, _) = try runtime(first)
        await one.start()
        try await quiet(first)
        try #require(first.count("/api/profiles") == 1, "NOT TESTED: the first gateway was asked \(first.names)")
        await one.stop()
        let before = first.names.count
        let second = Gateway(.there), (two, sent) = try runtime(second)
        await two.start()
        try await quiet(second)
        #expect(second.tally == Self.once, "asked \(second.names)")
        #expect(sent.sent == ["\(Self.usual) \(Self.bots)"], "registered \(sent.sent)")
        #expect(first.names.count == before, "the gateway that was left was asked \(first.names.dropFirst(before))")
        await two.stop()
    }
}
