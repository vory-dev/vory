import Foundation
import Testing
@testable import VoryCore

/// A runtime whose gateway isn't the one in use any more (#900). A restart being waited for ends with a reconnect, which can
/// come after another gateway was picked: it must not open the old one's socket again. The sockets are stand-ins that stay
/// silent, counted as they open.
@MainActor @Suite struct StoppedRuntimeTests {
    final class Opened: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }
    /// Opens, says nothing, and ends its wait when it is closed.
    final class SilentPipe: GatewayFramePipe, @unchecked Sendable {
        private let opened: Opened
        private let closed = AsyncStream<Void>.makeStream()
        init(_ opened: Opened) { self.opened = opened }
        func resume() { opened.add() }
        func send(_ text: String) async throws {}
        func receive() async throws -> String {
            for await _ in closed.stream {}
            throw CancellationError()
        }
        func close() { closed.continuation.finish() }
        var closeInfo: (code: Int, reason: String) { (0, "") }
    }
    /// Answers nothing but an empty object.
    final class Empty: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let r = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let domain = "dev.vory.tests.stoppedruntime." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }
    /// It keeps nothing: a sign-in made here goes to no Keychain.
    private func store() -> ConnectionStore { ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [], keepsNothing: true) }
    /// A runtime that counts the sockets it opens, and the sessions it makes: a reconnect makes one.
    private func runtime(_ connection: GatewayConnection = .demo, store: ConnectionStore, opened: Opened, sessions: Opened = Opened()) -> GatewayRuntime {
        GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            sessions.add()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Empty.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { _, _ in SilentPipe(opened) }))
    }
    /// Gives a socket up to 2 s to open.
    private func settled(_ opened: Opened, beyond n: Int) async throws -> Int {
        for _ in 0..<20 where opened.count <= n { try await Task.sleep(for: .milliseconds(100)) }
        return opened.count
    }

    @Test func aReconnectAfterTheStopOpensNoSocket() async throws {
        defer { clear() }
        let opened = Opened(), rt = runtime(store: store(), opened: opened)
        await rt.reconnectNow()
        let first = try await settled(opened, beyond: 0)
        #expect(first > 0, "a reconnect of the gateway in use opens its socket")
        await rt.stop()
        let before = opened.count
        await rt.reconnectNow()
        #expect(try await settled(opened, beyond: before) == before, "a reconnect after the stop opened a socket")
    }

    /// The other gateway is picked while the reconnect is under way.
    @Test func aStopInTheMiddleOfAReconnectOpensNoSocket() async throws {
        defer { clear() }
        let opened = Opened(), sessions = Opened(), rt = runtime(store: store(), opened: opened, sessions: sessions)
        await rt.reconnectNow()
        #expect(try await settled(opened, beyond: 0) > 0)
        let before = opened.count, made = sessions.count
        let reconnect = Task { await rt.reconnectNow() }
        await Task.yield()
        await rt.stop()
        await reconnect.value
        #expect(sessions.count > made, "the stop came before the reconnect had begun")
        #expect(try await settled(opened, beyond: before) == before, "a reconnect opened a socket after the stop")
    }

    /// A new sign-in is taken even so, and the socket stays closed.
    @Test func aStopInTheMiddleOfASignInOpensNoSocket() async throws {
        defer { clear() }
        let opened = Opened(), rt = runtime(store: store(), opened: opened)
        await rt.reconnectNow()
        #expect(try await settled(opened, beyond: 0) > 0)
        let before = opened.count
        let signIn = Task { await rt.replaceSecrets(GatewaySecrets(sessionToken: "made-up")) }
        await Task.yield()
        await rt.stop()
        await signIn.value
        #expect(rt.secrets.sessionToken == "made-up")
        #expect(try await settled(opened, beyond: before) == before, "a sign-in opened a socket after the stop")
    }

    /// A refused socket is opened again after the app has signed in by itself, unless the gateway was left meanwhile.
    @Test func aStopWhileSigningInByItselfOpensNoSocket() async throws {
        defer { clear() }
        let c = GatewayConnection(name: "left while signing in", gateway: try GatewayURL.normalize("http://gateway.test"), authMode: .password)
        let opened = Opened(), rt = runtime(c, store: store(), opened: opened)
        rt.socketState = .authRejected("The gateway rejected the WebSocket credential (4401).")
        // No refresh token is saved, so the renewal is turned down at once and this is asked.
        var stop: Task<Void, Never>?
        rt.signInAgain = { [weak rt] _, _ in
            // Not waited for here: a stop that is over has taken the refusal with it, and then nothing opens a socket anyway.
            stop = Task { await rt?.stop() }
            return GatewaySecrets(accessToken: "made-up", provider: "basic")
        }
        try await rt.refreshSession()
        #expect(stop != nil)
        await stop?.value
        #expect(rt.secrets.accessToken == "made-up")
        #expect(try await settled(opened, beyond: 0) == 0, "the app's own sign-in opened a socket after the stop")
    }

    /// Started again after a stop, a reconnect opens its socket as before.
    @Test func aStartAfterTheStopConnectsAgain() async throws {
        defer { clear() }
        let opened = Opened(), rt = runtime(store: store(), opened: opened)
        await rt.reconnectNow()
        #expect(try await settled(opened, beyond: 0) > 0)
        await rt.stop()
        let stopped = opened.count
        // It waits for a gateway that stays silent, so it isn't waited for here.
        let start = Task { await rt.start() }
        let started = try await settled(opened, beyond: stopped)
        #expect(started > stopped, "a start after the stop opens the socket")
        await rt.reconnectNow()
        #expect(try await settled(opened, beyond: started) > started, "a reconnect after that start opens it again")
        await rt.stop()
        start.cancel()
    }
}
