import Foundation
import Network
import Testing
@testable import VoryCore

/// Does a gateway credential reach another host when a call is redirected (PAPER-REDIRECTS r5, 2.3 and 2.4)? R, at
/// 127.0.0.1, answers with the redirect; S, at localhost on both loopbacks, records whatever reaches it. Test values
/// only. Each case prints a REDIRECT_COUNTS line for the runner: R=0, or a first request without its credential, is
/// NOT TESTED, and the run stops.
@Suite(.serialized) struct RedirectCredentialTests {
    static let access = CloudflareAccess(clientId: "test-access-id", clientSecret: "test-access-secret")
    static let copy3 = "Your gateway's sign-in redirected to a different address, so Vory stopped. Check the gateway's address and any proxy in front of it."

    static func gateway(_ r: LoopbackHTTP) throws -> GatewayURL { try GatewayURL.normalize("http://127.0.0.1:\(r.port)") }
    static func tokenSigner() -> RequestSigner { RequestSigner(authMode: .sessionToken, sessionToken: "test-session-token", access: access) }

    static func hasAccess(_ q: RecordedRequest) -> Bool {
        q.headers[CloudflareAccess.clientIdHeader.lowercased()] == "test-access-id"
            && q.headers[CloudflareAccess.clientSecretHeader.lowercased()] == "test-access-secret"
    }
    static func hasToken(_ q: RecordedRequest) -> Bool { q.headers["x-hermes-session-token"] == "test-session-token" && hasAccess(q) }

    /// R's answer for a hop to S: Access's shape (the original path and query back in redirect_url), or a Location with
    /// no query, which shows only what URLSession itself carries (headers, and a 307 or 308's body).
    static func crossHost(_ code: Int, to s: LoopbackHTTP, from q: RecordedRequest, withQuery: Bool = true,
                          extra: [String: String] = [:]) -> String {
        let back = q.target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let target = withQuery ? "http://localhost:\(s.port)/landing?redirect_url=\(back)" : "http://localhost:\(s.port)/landing"
        return LoopbackHTTP.redirect(code, to: target, extra: extra)
    }

    struct Outcome {
        var error: (any Error)?
        var text: String { error.map { String(describing: $0) } ?? "ok" }
    }
    static func outcome(_ body: () async throws -> Void) async -> Outcome {
        do { try await body(); return Outcome(error: nil) } catch { return Outcome(error: error) }
    }

    /// The case's first request: there, and carrying its credential, or the case is NOT TESTED.
    @discardableResult
    static func leg1(_ r: LoopbackHTTP, _ carries: (RecordedRequest) -> Bool) throws -> RecordedRequest {
        let first = try #require(r.requests.first, "NOT TESTED: R got nothing")
        try #require(carries(first), "NOT TESTED: R's first request lacks its credential: \(first)")
        return first
    }

    /// One REDIRECT_COUNTS line per case, and one REDIRECT_LEAK line per request S got (test values only).
    static func report(_ name: String, r: LoopbackHTTP, s: LoopbackHTTP, outcome: String) {
        let oneLine = outcome.replacingOccurrences(of: "\n", with: " ")
        let line = "REDIRECT_COUNTS \(name) R=\(r.count) leg1=\(r.requests.first?.line ?? "none") S=\(s.count) outcome=\(oneLine)"
        print(line)
        for (i, got) in s.requests.enumerated() { print("REDIRECT_LEAK \(name) #\(i + 1) \(got)") }
        Attachment.record(line, named: "counts-\(name)")   // section 7: the one line removed if it doesn't compile
    }

    static func isHTMLResponse(_ e: (any Error)?, _ status: Int) -> Bool {
        if case .htmlResponse(let s)? = e as? HermesAPIError { return s == status }
        return false
    }
    static func isDecoding(_ e: (any Error)?) -> Bool {
        if case .decoding? = e as? HermesAPIError { return true }
        return false
    }

    // MARK: The gate (section 5.2): held here, and in a suite nested here

    @Test func theGateIsHeldInThisSuite() async throws {
        try await SharedSessionGate.run {
        #expect(SharedSessionGate.isHeld)
        }
    }

    @Suite struct Nested {
        @Test func theGateReachesANestedSuite() async throws {
            try await SharedSessionGate.run {
            #expect(SharedSessionGate.isHeld)
            }
        }
    }

    // MARK: REST (A)

    @Test(arguments: [true, false]) func restToken(withQuery: Bool) async throws {
        try await SharedSessionGate.run {
        let name = withQuery ? "REST-token" : "REST-token-noquery"
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q, withQuery: withQuery) }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/profiles") }
        Self.report(name, r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.method == "GET" && $0.path == "/api/profiles" && Self.hasToken($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, 302), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: 302))
        }
    }

    @Test func restBearer() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: RequestSigner(authMode: .oauth, bearer: "test-bearer", access: Self.access))
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/profiles") }
        Self.report("REST-bearer", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/profiles" && $0.headers["authorization"] == "Bearer test-bearer" && Self.hasAccess($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, 302), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: 302))
        }
    }

    @Test(arguments: [307, 308]) func restPost(code: Int) async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(code, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.send("POST", "/api/x", body: ["probe": "body-test"]) }
        Self.report("REST-post-\(code)", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.method == "POST" && $0.path == "/api/x" && Self.hasToken($0) && $0.bodyText.contains("body-test") }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, code), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: code))
        }
    }

    @Test func restDownload() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { _ = try await api.download("/api/file") }
        Self.report("REST-download", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/file" && Self.hasToken($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, 302), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: 302))
        }
    }

    @Test func restSameHost() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { _, i in i == 0 ? LoopbackHTTP.redirect(301, to: "/api/profiles/") : LoopbackHTTP.json(200, "{}") }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/profiles") }
        Self.report("REST-same-host", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/profiles" && Self.hasToken($0) }
        #expect(o.error == nil, "\(o.text)")
        #expect(r.count == 2)
        let second = r.requests.dropFirst().first
        #expect(second.map { $0.path == "/api/profiles/" && Self.hasToken($0) } == true, "\(String(describing: second))")
        #expect(s.count == 0)
        }
    }

    /// Not a refused redirect (M4): a 304, and a 302 with no Location. Expected today and after: a decoding error.
    @Test(arguments: [304, 302]) func notARedirect(code: Int) async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.redirect(code, to: nil) }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/profiles") }
        Self.report(code == 304 ? "REST-304" : "REST-302-no-Location", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/profiles" && Self.hasToken($0) }
        #expect(r.count == 1)
        #expect(s.count == 0)
        #expect(Self.isDecoding(o.error), "today's outcome: \(o.text)")
        }
    }

    @Test(arguments: [false, true]) func restAfterReset(injected: Bool) async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let g = try Self.gateway(r)
        let api = injected ? HermesAPI(gateway: g, signer: Self.tokenSigner(), makeSession: { HermesAPI.makeSession() })
                           : HermesAPI(gateway: g, signer: Self.tokenSigner())
        await api.resetSession()
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/profiles") }
        Self.report(injected ? "REST-after-reset-injected" : "REST-after-reset-fallback", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/profiles" && Self.hasToken($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, 302), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: 302))
        }
    }

    @Test func chainTwoHop() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in
            q.path == "/api/hop1" ? LoopbackHTTP.redirect(302, to: "/api/hop2") : Self.crossHost(302, to: s, from: q)
        }
        defer { r.stop(); s.stop() }
        let api = HermesAPI(gateway: try Self.gateway(r), signer: Self.tokenSigner())
        let o = await Self.outcome { let _: [String: JSONValue] = try await api.get("/api/hop1") }
        Self.report("CHAIN-two-hop", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/hop1" && Self.hasToken($0) }
        #expect(r.count == 2)
        #expect(r.requests.map(\.path) == ["/api/hop1", "/api/hop2"])
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.isHTMLResponse(o.error, 302), "\(o.text)")
        #expect(o.error.flatMap(ConnectProblem.of) == .webPage(status: 302))
        }
    }

    // MARK: Sockets

    final class PipeKeeper: @unchecked Sendable {
        private let lock = NSLock()
        private var pipes: [any GatewayFramePipe] = []
        func keep(_ p: any GatewayFramePipe) -> any GatewayFramePipe { lock.withLock { pipes.append(p) }; return p }
        var first: (any GatewayFramePipe)? { lock.withLock { pipes.first } }
    }

    /// The socket as the gateway's is made, with a pass-through makePipe: the same call as the default at GatewaySocket
    /// 149, keeping each pipe so the test can read what answered the handshake (the socket's own `task` is private, 83).
    static func socket(_ url: URL, keeper: PipeKeeper) -> GatewaySocket {
        let headers = access.headers
        return GatewaySocket(urlProvider: { (url, headers) },
                             onEvent: { _ in }, onState: { _ in }, onServerRequest: { _ in nil }, onReconnected: {},
                             makePipe: { keeper.keep(GatewayTransport.network.makeFramePipe($0, nil)) })
    }

    /// As ReconnectProblemTests 114-128.
    static func waitFor(_ s: GatewaySocket, seconds: Double, _ match: @escaping (SocketState) -> Bool) async -> SocketState {
        let deadline = Date().addingTimeInterval(seconds)
        var last = await s.state
        while Date() < deadline {
            last = await s.state
            if match(last) { return last }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return last
    }
    static func unreachable(_ s: SocketState) -> ConnectProblem? {
        if case .unreachable(let p, _) = s { return p }
        return nil
    }

    @Test(arguments: ["token", "ticket"]) func socketCredential(kind: String) async throws {
        try await SharedSessionGate.run {
        let value = kind == "token" ? "test-session-token" : "test-ticket"
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let keeper = PipeKeeper()
        let socket = Self.socket(URL(string: "ws://127.0.0.1:\(r.port)/api/ws?\(kind)=\(value)")!, keeper: keeper)
        await socket.connect()
        let state = await Self.waitFor(socket, seconds: 10) { Self.unreachable($0) != nil }
        let answered = keeper.first?.upgradeResponse?.statusCode
        await socket.disconnect()
        Self.report(kind == "token" ? "SOCKET-token" : "SOCKET-ticket", r: r, s: s, outcome: "\(state) upgrade=\(answered.map(String.init) ?? "none")")
        try Self.leg1(r) { $0.path == "/api/ws" && $0.query[kind] == value && $0.headers["upgrade"] != nil && Self.hasAccess($0) }
        #expect(r.count >= 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(answered == 302)
        if kind == "token" { #expect(Self.unreachable(state) == .webPage(status: 302), "\(state)") }
        }
    }

    @Test func socketShared() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        var req = URLRequest(url: URL(string: "ws://127.0.0.1:\(r.port)/api/ws?token=test-session-token")!)
        for (k, v) in Self.access.headers { req.setValue(v, forHTTPHeaderField: k) }
        let session = HermesAPI.makeSession()          // the session A2 and A3 share their sockets on
        defer { session.invalidateAndCancel() }
        let pipe = WebSocketPipe(request: req, session: session)
        pipe.resume()
        let o = await Self.outcome { _ = try await pipe.receive() }
        let answered = pipe.upgradeResponse?.statusCode
        pipe.close()
        Self.report("SOCKET-shared", r: r, s: s, outcome: "\(o.text) upgrade=\(answered.map(String.init) ?? "none")")
        try Self.leg1(r) { $0.path == "/api/ws" && $0.query["token"] == "test-session-token" && Self.hasAccess($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(answered == 302)
        }
    }

    @Test func socketSameHost() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, i in i == 0 ? LoopbackHTTP.redirect(302, to: q.target + "&hop=2") : LoopbackHTTP.redirect(403, to: nil) }
        defer { r.stop(); s.stop() }
        var req = URLRequest(url: URL(string: "ws://127.0.0.1:\(r.port)/api/ws?token=test-session-token")!)
        for (k, v) in Self.access.headers { req.setValue(v, forHTTPHeaderField: k) }
        let pipe = WebSocketPipe(request: req)          // its own session, as B
        pipe.resume()
        let o = await Self.outcome { _ = try await pipe.receive() }
        pipe.close()
        Self.report("SOCKET-same-host", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.path == "/api/ws" && $0.query["token"] == "test-session-token" && Self.hasAccess($0) }
        #expect(r.count == 2)
        let second = r.requests.dropFirst().first
        #expect(second.map { $0.query["hop"] == "2" && $0.query["token"] == "test-session-token" && Self.hasAccess($0) } == true,
                "\(String(describing: second))")
        #expect(s.count == 0)
        }
    }

    @Test func socketAccess() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { _, _ in
            LoopbackHTTP.redirect(302, to: "http://localhost:\(s.port)/cdn-cgi/access/login/gw?kid=k", extra: ["Server": "cloudflare", "CF-RAY": "test"])
        }
        defer { r.stop(); s.stop() }
        let keeper = PipeKeeper()
        let socket = Self.socket(URL(string: "ws://127.0.0.1:\(r.port)/api/ws?token=test-session-token")!, keeper: keeper)
        await socket.connect()
        let state = await Self.waitFor(socket, seconds: 10) { Self.unreachable($0) != nil }
        await socket.disconnect()
        Self.report("SOCKET-access", r: r, s: s, outcome: "\(state)")
        try Self.leg1(r) { $0.path == "/api/ws" && $0.query["token"] == "test-session-token" && Self.hasAccess($0) }
        #expect(r.count >= 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(Self.unreachable(state) == .cloudflareSignIn, "\(state)")
        #expect(state.label == "Cloudflare wants a sign-in")
        }
    }

    @Test func statusAsk() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let request = try #require(GatewaySocket.statusRequest(upgradeURL: URL(string: "ws://127.0.0.1:\(r.port)/api/ws?token=test-session-token")!,
                                                               headers: Self.access.headers))
        let answer = await GatewaySocket.askOverNetwork(request)
        Self.report("STATUS", r: r, s: s, outcome: answer.map { "\($0.0)" } ?? "no answer")
        try Self.leg1(r) { $0.method == "GET" && $0.path == "/api/status" && $0.query.isEmpty && Self.hasAccess($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(answer?.0 == 302)
        #expect(answer?.1.isEmpty == true)
        #expect(!GatewaySocket.saysRestarting(status: answer?.0 ?? 0, body: answer?.1 ?? Data()))
        }
    }

    @Test func connectionTest() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let url = URL(string: "ws://127.0.0.1:\(r.port)/api/ws?token=test-session-token")!
        let clock = ContinuousClock()
        let start = clock.now
        let o = await Self.outcome { _ = try await ConnectionTester.probeWebSocket(url: url, headers: Self.access.headers, timeout: 12) }
        let took = clock.now - start
        Self.report("TESTER", r: r, s: s, outcome: "\(o.text) took=\(took)")
        try Self.leg1(r) { $0.path == "/api/ws" && $0.query["token"] == "test-session-token" && Self.hasAccess($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(o.error != nil)
        if case .timeout? = o.error as? SocketError { Issue.record("timed out: the refusal never came back") }
        #expect(took < .seconds(6), "took \(took)")
        }
    }

    // MARK: Sign-in (E on URLSession.shared, F on its own cookie session)

    /// The password sign-in. NativeAuthClient is @MainActor (NativeAuth 48), so the call runs there and drops its
    /// GatewaySecrets there: only Void, or the error, comes back across.
    @MainActor static func passwordSignIn(_ g: GatewayURL) async throws {
        _ = try await NativeAuthClient.signInWithPassword(gateway: g, provider: "basic", username: "test-user", password: "test-password", access: access)
    }

    @Test func signInCheck() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(302, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let g = try Self.gateway(r)
        let o = await Self.outcome { try await NativeAuthClient.checkNativeSignIn(gateway: g, access: Self.access) }
        Self.report("SIGNIN-check", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.method == "GET" && $0.path == "/auth/native/authorize" && Self.hasAccess($0) }
        #expect(o.error == nil, "\(o.text)")
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        }
    }

    @Test func signInAuthorizeCross() async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in
            q.path == "/auth/native/authorize" ? Self.crossHost(302, to: s, from: q) : LoopbackHTTP.redirect(404, to: nil)
        }
        defer { r.stop(); s.stop() }
        let g = try Self.gateway(r)
        let o = await Self.outcome { try await Self.passwordSignIn(g) }
        Self.report("SIGNIN-authorize-cross", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.method == "GET" && $0.path == "/auth/native/authorize" && Self.hasAccess($0) }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(o.error?.localizedDescription == Self.copy3, "\(o.text)")
        }
    }

    @Test(arguments: [307, 308]) func signInPassword(code: Int) async throws {
        try await SharedSessionGate.run {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in
            switch q.path {
            case "/auth/native/authorize": return LoopbackHTTP.redirect(302, to: "/login")
            case "/login": return LoopbackHTTP.html(200, "<html><body>login</body></html>")
            case "/auth/password-login": return Self.crossHost(code, to: s, from: q)
            default: return LoopbackHTTP.redirect(404, to: nil)
            }
        }
        defer { r.stop(); s.stop() }
        let g = try Self.gateway(r)
        let o = await Self.outcome { try await Self.passwordSignIn(g) }
        Self.report("SIGNIN-password-\(code)", r: r, s: s, outcome: o.text)
        try Self.leg1(r) { $0.method == "GET" && $0.path == "/auth/native/authorize" && Self.hasAccess($0) }
        #expect(r.count == 3)
        #expect(r.requests.map(\.path) == ["/auth/native/authorize", "/login", "/auth/password-login"])
        let login = r.requests.last
        #expect(login.map { $0.method == "POST" && Self.hasAccess($0) && $0.bodyText.contains("test-user") && $0.bodyText.contains("test-password") } == true,
                "\(String(describing: login))")
        #expect(s.count == 0, "reached another host: \(s.requests)")
        #expect(o.error?.localizedDescription == Self.copy3, "\(o.text)")
        }
    }

    // MARK: The push relay (G)

    @Test(arguments: [307, 308]) func relayRegister(code: Int) async throws {
        try await SharedSessionGate.run {
        try await Self.relayCase("G-register-\(code)", code: code, method: "POST", alsoInBody: "test-device-token") {
            try await PushRelay.register(deviceToken: "test-device-token", platform: "ios", bundleID: "test.bundle", environment: "development")
        } check: { o in
            #expect(o.error != nil && String(describing: o.error!).contains("rejected"), "\(o.text)")
        }
        }
    }

    @Test(arguments: [307, 308]) func relayUnregister(code: Int) async throws {
        try await SharedSessionGate.run {
        try await Self.relayCase("G-unregister-\(code)", code: code, method: "DELETE", alsoInBody: nil) {
            await PushRelay.unregister()
        } check: { _ in }
        }
    }

    static func relayCase(_ name: String, code: Int, method: String, alsoInBody: String?,
                          call: () async throws -> Void, check: (Outcome) -> Void) async throws {
        let s = try LoopbackHTTP.recorder()
        let r = try LoopbackHTTP.redirector { q, _ in Self.crossHost(code, to: s, from: q) }
        defer { r.stop(); s.stop() }
        let memoryWas = Keychain.memoryOnly                                            // 1. save: the flag only
        let urlWas = PushRelay.testURL                                                 // 2. save: the static only
        Keychain.memoryOnly = true                                                     // 3. set
        Keychain.forcedReadStatus = nil                                                // 4. set: read answers it first
        let itemWas = Keychain.get(account: PushRelay.credentialsAccount)              // 5. save the item, from memory
        defer {                                                                        // 6. restore, registered now
            Keychain.forcedReadStatus = nil
            if let itemWas { try? Keychain.set(itemWas, account: PushRelay.credentialsAccount) }
            else { Keychain.delete(account: PushRelay.credentialsAccount) }
            PushRelay.testURL = urlWas
            Keychain.memoryOnly = memoryWas
        }
        try Keychain.setCodable(PushRelay.Credentials(installID: "test-install-id", secret: "test-install-secret",
                                                      payloadKey: Data(count: 32).base64EncodedString()),
                                account: PushRelay.credentialsAccount)                 // 7. seed, in memory
        PushRelay.testURL = URL(string: "http://127.0.0.1:\(r.port)/")                 // 8. point
        try #require(Keychain.memoryOnly, "NOT TESTED: the Keychain isn't in memory, so no relay call is made")  // 9. require
        let o = await Self.outcome(call)                                               // 10. call
        Self.report(name, r: r, s: s, outcome: o.text)
        let extra = alsoInBody
        try Self.leg1(r) { q in
            q.method == method && q.path == "/v1/register" && q.bodyText.contains("test-install-secret")
                && (extra.map { q.bodyText.contains($0) } ?? true)
        }
        #expect(r.count == 1)
        #expect(s.count == 0, "reached another host: \(s.requests)")
        check(o)
    }                                                                                  // 11. the defer from step 6 runs
}
