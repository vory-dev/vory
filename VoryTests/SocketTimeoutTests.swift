import Foundation
import Network
import Testing
@testable import VoryCore

/// A gateway socket that stops answering without closing: what a suspended app's socket looks
/// like when the phone's radio has forgotten it. The socket's timeouts have to fire on it, or
/// the heartbeat never sees the connection as lost and every resume and send waits for good
/// (testers came back to a long turn and found the app stuck, 1.4 (7) and (8)).
///
/// A WebSocket server of our own on the loopback: it completes the handshake, sends what the
/// test tells it to, and otherwise says nothing.
@Suite struct SocketTimeoutTests {
    /// Accepts one WebSocket connection and sends `greeting` on it; answers nothing unless told to. A busy gateway:
    /// `chatterEvery` sends an event that often, and `answerPingsAfter` answers each ping that much later.
    final class SilentServer: @unchecked Sendable {
        let listener: NWListener
        private(set) var port: UInt16 = 0
        private var connections: [NWConnection] = []
        private var stopped = false
        private let queue = DispatchQueue(label: "dev.vory.tests.silent-server")

        static let busyEvent = #"{"jsonrpc":"2.0","method":"event","params":{"type":"session.usage","session_id":"","payload":{}}}"#

        static func send(_ text: String, on c: NWConnection) {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
            c.send(content: Data(text.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }

        /// The id of a ping the client sent, if this message is one.
        static func pingID(in data: Data?) -> Int? {
            guard let data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  o["method"] as? String == "ping" else { return nil }
            return (o["id"] as? NSNumber)?.intValue
        }

        private func chatter(on c: NWConnection, every s: Double) {
            queue.asyncAfter(deadline: .now() + s) { [self] in
                guard !stopped else { return }
                Self.send(Self.busyEvent, on: c)
                chatter(on: c, every: s)
            }
        }

        init(greeting: String?, on fixedPort: UInt16? = nil, chatterEvery: Double? = nil, answerPingsAfter: Double? = nil) throws {
            let params = NWParameters.tcp
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            listener = try NWListener(using: params, on: fixedPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { state in
                if case .ready = state { ready.signal() }
                if case .failed = state { ready.signal() }
            }
            listener.newConnectionHandler = { [self] c in
                queue.async { self.connections.append(c) }
                c.stateUpdateHandler = { [self] state in
                    guard case .ready = state else { return }
                    if let greeting { Self.send(greeting, on: c) }
                    if let chatterEvery { chatter(on: c, every: chatterEvery) }
                }
                // Read everything the client sends, so the stream keeps flowing; answer pings only when told to.
                func drain() {
                    c.receiveMessage { [self] data, _, _, error in
                        guard error == nil else { return }
                        if let answerPingsAfter, let id = Self.pingID(in: data) {
                            queue.asyncAfter(deadline: .now() + answerPingsAfter) {
                                Self.send(#"{"jsonrpc":"2.0","id":\#(id),"result":{}}"#, on: c)
                            }
                        }
                        drain()
                    }
                }
                c.start(queue: queue)
                drain()
            }
            listener.start(queue: queue)
            _ = ready.wait(timeout: .now() + 5)
            port = listener.port?.rawValue ?? 0
        }

        func stop() {
            queue.sync { stopped = true }
            listener.cancel()
            queue.sync { for c in connections { c.cancel() } }
        }
    }

    private func socket(port: UInt16) -> GatewaySocket {
        GatewaySocket(urlProvider: { (URL(string: "ws://127.0.0.1:\(port)/api/ws")!, [:]) },
                      onEvent: { _ in }, onState: { _ in }, onServerRequest: { _ in nil }, onReconnected: {})
    }

    static let ready = #"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","session_id":"","payload":{}}}"#

    @Test func aCallOnASocketThatStoppedAnsweringTimesOut() async throws {
        let server = try SilentServer(greeting: Self.ready)
        defer { server.stop() }
        #expect(server.port != 0)
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        await #expect(throws: SocketError.self) {
            _ = try await s.call("ping", params: [:], timeout: 1)
        }
        let took = Date().timeIntervalSince(began)
        #expect(took < 5, "the call took \(took) s to time out")
        await s.disconnect()
    }

    @Test func waitingForReadyOnAServerThatNeverSaysSoTimesOut() async throws {
        let server = try SilentServer(greeting: nil)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        let began = Date()
        await #expect(throws: SocketError.self) {
            try await s.waitUntilReady(timeout: 1)
        }
        let took = Date().timeIntervalSince(began)
        #expect(took < 5, "the wait took \(took) s to time out")
        await s.disconnect()
    }

    @Test func comingBackToASocketThatStoppedAnsweringTearsItDown() async throws {
        let server = try SilentServer(greeting: Self.ready)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        #expect(await s.state == .open)
        let began = Date()
        await s.checkAlive(timeout: 1)
        #expect(await s.state != .open, "a socket that answers no ping is still open")
        #expect(Date().timeIntervalSince(began) < 5)
        await s.disconnect()
    }

    /// Busy, not gone: the gateway keeps sending while it works through calls made before the ping, and answers the
    /// ping after the short limit. The socket stays open.
    @Test func aBusyGatewayThatAnswersThePingLateStaysConnected() async throws {
        let server = try SilentServer(greeting: Self.ready, chatterEvery: 0.2, answerPingsAfter: 2)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        await s.checkAlive(timeout: 1, busyLimit: 6)
        let took = Date().timeIntervalSince(began)
        #expect(await s.state == .open, "a busy gateway that answered the ping late was torn down")
        #expect(took > 1.5 && took < 6, "the check took \(took) s")
        await s.disconnect()
    }

    /// Busy and never answering: the ping gets the busy limit in all, then the socket is torn down.
    @Test func aBusyGatewayThatNeverAnswersIsTornDownAtTheBusyLimit() async throws {
        let server = try SilentServer(greeting: Self.ready, chatterEvery: 0.2)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        await s.checkAlive(timeout: 1, busyLimit: 3)
        let took = Date().timeIntervalSince(began)
        #expect(await s.state != .open, "a gateway that never answered the ping is still open")
        #expect(took > 2.5 && took < 6, "the check took \(took) s")
        await s.disconnect()
    }

    /// A frame from before the check began (the greeting) doesn't make a silent socket look busy: it's still torn
    /// down at the short limit, not the busy one.
    @Test func aFrameFromBeforeTheCheckDoesNotCount() async throws {
        let server = try SilentServer(greeting: Self.ready)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        await s.checkAlive(timeout: 1, busyLimit: 6)
        let took = Date().timeIntervalSince(began)
        #expect(await s.state != .open, "a silent socket is still open")
        #expect(took < 3, "the check took \(took) s: it waited as if the gateway were busy")
        await s.disconnect()
    }

    /// A check that is itself canceled (the app going away again) loses nothing: the socket stays as it was.
    @Test func aCanceledCheckLosesNothing() async throws {
        let server = try SilentServer(greeting: Self.ready)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        let check = Task { await s.checkAlive(timeout: 5, busyLimit: 20) }
        try await Task.sleep(for: .milliseconds(300))
        check.cancel()
        await check.value
        #expect(await s.state == .open, "a canceled check tore the socket down")
        #expect(Date().timeIntervalSince(began) < 3)
        await s.disconnect()
    }

    @Test func aCallThatIsCancelledReturnsAtOnce() async throws {
        let server = try SilentServer(greeting: Self.ready)
        defer { server.stop() }
        let s = socket(port: server.port)
        await s.connect()
        try await s.waitUntilReady(timeout: 10)
        let began = Date()
        let t = Task { try await s.call("session.resume", params: [:], timeout: 120) }
        try await Task.sleep(for: .milliseconds(200))
        t.cancel()
        await #expect(throws: Error.self) { _ = try await t.value }
        #expect(Date().timeIntervalSince(began) < 5)
        await s.disconnect()
    }
}

/// First open with the route still coming up (#305): the socket keeps trying quickly and
/// quietly, and is connected within a second or two of the gateway becoming reachable.
@Suite struct FirstOpenRetryTests {
    @Test func theFirstRetriesAreQuickAndThenBackOff() {
        #expect(GatewaySocket.retryDelay(attempt: 1) == 1)
        #expect(GatewaySocket.retryDelay(attempt: 2) == 1)
        #expect(GatewaySocket.retryDelay(attempt: 3) == 1)
        #expect(GatewaySocket.retryDelay(attempt: 4) == 2)
        #expect(GatewaySocket.retryDelay(attempt: 5) == 4)
        #expect(GatewaySocket.retryDelay(attempt: 8) == 30)
        #expect(GatewaySocket.retryDelay(attempt: 40) == 30)
    }

    @Test func aGatewayThatAppearsAFewSecondsAfterLaunchIsReachedWithinAMoment() async throws {
        // A port with nothing on it yet: a listener claims one and lets it go.
        let probe = try SocketTimeoutTests.SilentServer(greeting: nil)
        let port = probe.port
        probe.stop()
        try await Task.sleep(for: .milliseconds(300))
        let s = GatewaySocket(urlProvider: { (URL(string: "ws://127.0.0.1:\(port)/api/ws")!, [:]) },
                              onEvent: { _ in }, onState: { _ in }, onServerRequest: { _ in nil }, onReconnected: {})
        let began = Date()
        await s.connect()
        // Refused for two and a half seconds, then the gateway is there.
        try await Task.sleep(for: .milliseconds(2500))
        let server = try SocketTimeoutTests.SilentServer(greeting: SocketTimeoutTests.ready, on: port)
        defer { server.stop() }
        let appeared = Date()
        var open = false
        while Date().timeIntervalSince(appeared) < 6 {
            if await s.state == .open { open = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let after = Date().timeIntervalSince(appeared)
        #expect(open, "not connected \(Int(Date().timeIntervalSince(began))) s after launch, \(Int(after)) s after the gateway appeared")
        #expect(after < 3, "took \(after) s after the gateway appeared")
        await s.disconnect()
    }
}
