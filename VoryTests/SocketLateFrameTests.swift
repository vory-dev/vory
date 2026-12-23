import Foundation
import Testing
@testable import VoryCore

/// #825: a frame that comes in on a socket after the socket let it go reaches nothing. A pipe's receive can return a
/// frame already in flight after the close, and the receive loop's own check ran before the wait, not after: a late
/// gateway.ready opened a socket that had been disconnected, and a late frame of any kind made a new, silent socket
/// look alive to the check made on coming back. And the check's watchdog, canceled on its way onto the socket, does
/// nothing.
@Suite struct SocketLateFrameTests {
    /// A pipe the test feeds by hand. With `keepsReceiveOnClose`, closing it leaves a receive that is waiting as it
    /// is, so the test can hand that receive a frame after the teardown: the late frame. Otherwise closing ends it.
    final class ScriptedPipe: GatewayFramePipe, @unchecked Sendable {
        private enum Next { case frame(String), closed, wait }
        private let lock = NSLock()
        private var queued: [String]
        private var waiting: CheckedContinuation<String, Error>?
        private var isClosed = false
        private var pings = 0
        private let keepsReceiveOnClose: Bool

        init(frames: [String], keepsReceiveOnClose: Bool = false) {
            queued = frames
            self.keepsReceiveOnClose = keepsReceiveOnClose
        }

        func resume() {}
        /// Counts the pings the socket sends on this pipe (a JSON-RPC request whose method is "ping"); nothing else.
        func send(_ text: String) async throws {
            guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  o["method"] as? String == "ping" else { return }
            lock.withLock { pings += 1 }
        }

        /// How many pings the socket has sent on this pipe.
        var pingCount: Int { lock.withLock { pings } }

        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                let next: Next = lock.withLock {
                    if !queued.isEmpty { return .frame(queued.removeFirst()) }
                    if isClosed { return .closed }
                    waiting = c
                    return .wait
                }
                switch next {
                case .frame(let f): c.resume(returning: f)
                case .closed: c.resume(throwing: SocketError.notConnected)
                case .wait: break
                }
            }
        }

        /// A receive is waiting for the next frame.
        var isWaiting: Bool { lock.withLock { waiting != nil } }

        /// The other end sends `frame`: to the receive waiting for it (true), or queued for the next one (false).
        @discardableResult func deliver(_ frame: String) -> Bool {
            let c: CheckedContinuation<String, Error>? = lock.withLock {
                guard let w = waiting else { queued.append(frame); return nil }
                waiting = nil
                return w
            }
            c?.resume(returning: frame)
            return c != nil
        }

        func close() {
            let c: CheckedContinuation<String, Error>? = lock.withLock {
                isClosed = true
                guard !keepsReceiveOnClose, let w = waiting else { return nil }
                waiting = nil
                return w
            }
            c?.resume(throwing: SocketError.notConnected)
        }

        /// Ends the pipe: a receive waiting now fails, and so does every later one, so no continuation outlives the
        /// test.
        func finish() {
            let c: CheckedContinuation<String, Error>? = lock.withLock {
                isClosed = true
                queued = []
                defer { waiting = nil }
                return waiting
            }
            c?.resume(throwing: SocketError.notConnected)
        }

        var closeInfo: (code: Int, reason: String) { (1000, "") }
    }

    /// Hands out the given pipes in order, then silent ones, and keeps every pipe it made. After `finishAll`, every
    /// pipe it hands out is already finished, so a reconnect after the test can't leave a receive waiting.
    final class Pipes: @unchecked Sendable {
        private let lock = NSLock()
        private var next: [ScriptedPipe]
        private var made: [ScriptedPipe] = []
        private var finished = false
        init(_ pipes: [ScriptedPipe]) { next = pipes }
        func make(_ request: URLRequest) -> any GatewayFramePipe {
            let (p, done): (ScriptedPipe, Bool) = lock.withLock {
                let p = (finished || next.isEmpty) ? ScriptedPipe(frames: []) : next.removeFirst()
                made.append(p)
                return (p, finished)
            }
            if done { p.finish() }
            return p
        }
        var count: Int { lock.withLock { made.count } }
        func finishAll() {
            let all: [ScriptedPipe] = lock.withLock { finished = true; return made }
            for p in all { p.finish() }
        }
    }

    /// A socket on the test's pipes. The address is never dialed: every pipe is a ScriptedPipe.
    private func socket(_ pipes: Pipes) -> GatewaySocket {
        GatewaySocket(urlProvider: { (URL(string: "ws://127.0.0.1:9/api/ws")!, [:]) },
                      onEvent: { _ in }, onState: { _ in }, onServerRequest: { _ in nil }, onReconnected: {},
                      makePipe: { pipes.make($0) })
    }

    private func waitForWaitingReceive(_ p: ScriptedPipe) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !p.isWaiting, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(p.isWaiting, "the socket never waited for a frame on this pipe")
    }

    private func waitForPing(_ p: ScriptedPipe, after count: Int) async throws {
        let deadline = Date().addingTimeInterval(2)
        while p.pingCount <= count, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(p.pingCount > count, "the check never sent its ping on the new pipe")
    }

    private func waitFor(_ s: GatewaySocket, seconds: Double, _ match: @escaping (SocketState) -> Bool) async -> SocketState {
        let deadline = Date().addingTimeInterval(seconds)
        var last = await s.state
        while Date() < deadline {
            last = await s.state
            if match(last) { return last }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return last
    }

    /// A gateway.ready that comes in on a socket after it was disconnected doesn't open it again.
    @Test func aLateReadyOnADisconnectedSocketDoesNotOpenIt() async throws {
        let first = ScriptedPipe(frames: [SocketTimeoutTests.ready], keepsReceiveOnClose: true)
        let pipes = Pipes([first])
        defer { pipes.finishAll() }
        let s = socket(pipes)
        await s.connect()
        try await s.waitUntilReady(timeout: 5)
        try await waitForWaitingReceive(first)
        await s.disconnect()
        #expect(await s.state == .idle)
        // The frame in flight, handed to the receive that was waiting when the socket let the pipe go.
        #expect(first.deliver(SocketTimeoutTests.ready), "no receive was waiting on the torn-down pipe")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await s.state == .idle, "a frame from the torn-down pipe opened the socket again")
        #expect(pipes.count == 1)
        await s.disconnect()
    }

    /// A late frame on the lost socket doesn't make the new one look alive: a check on coming back still tears a silent
    /// new socket down at its short limit, not the busy one.
    @Test func aLateFrameOnTheLostSocketDoesNotMakeTheNewOneLookAlive() async throws {
        let first = ScriptedPipe(frames: [SocketTimeoutTests.ready], keepsReceiveOnClose: true)
        let second = ScriptedPipe(frames: [SocketTimeoutTests.ready])
        let pipes = Pipes([first, second])
        defer { pipes.finishAll() }
        let s = socket(pipes)
        await s.connect()
        try await s.waitUntilReady(timeout: 5)
        try await waitForWaitingReceive(first)
        // The first pipe answers nothing: the check loses it, and the socket opens again on the second.
        await s.checkAlive(timeout: 0.5, busyLimit: 2)
        let reopened = await waitFor(s, seconds: 5) { $0 == .open }
        #expect(reopened == .open, "the socket didn't open again on the second pipe: \(reopened)")
        #expect(pipes.count == 2)
        try await waitForWaitingReceive(second)
        // A check on the new, silent socket. The late frame on the old one comes in once the check's ping is on the new
        // pipe, so it always lands after the check began.
        let pingsBefore = second.pingCount
        let began = Date()
        let check = Task { await s.checkAlive(timeout: 1, busyLimit: 6) }
        try await waitForPing(second, after: pingsBefore)
        #expect(first.deliver(SocketTimeoutTests.SilentServer.busyEvent), "no receive was waiting on the lost pipe")
        await check.value
        let took = Date().timeIntervalSince(began)
        #expect(await s.state != .open, "the silent new socket is still open")
        #expect(took < 3, "the check took \(took) s: the old socket's late frame made the new one look busy")
        await s.disconnect()
    }

    /// The watchdog's decision (`GatewaySocket.silenceIsLoss`): silence loses the socket only for a check still
    /// running, on the socket it began on, while it is open, with nothing heard since the check began.
    @Test func silenceIsALossOnlyForALiveCheckOnItsOwnOpenSocket() {
        let began = ContinuousClock.now
        let before = began - .seconds(1)
        let after = began + .seconds(1)
        #expect(GatewaySocket.silenceIsLoss(cancelled: false, sameSocket: true, open: true, heard: before, since: began))
        #expect(GatewaySocket.silenceIsLoss(cancelled: false, sameSocket: true, open: true, heard: nil, since: began))
        #expect(!GatewaySocket.silenceIsLoss(cancelled: false, sameSocket: true, open: true, heard: after, since: began))
        #expect(!GatewaySocket.silenceIsLoss(cancelled: false, sameSocket: false, open: true, heard: before, since: began))
        #expect(!GatewaySocket.silenceIsLoss(cancelled: false, sameSocket: true, open: false, heard: before, since: began))
        // A check canceled while its watchdog was on its way onto the socket.
        #expect(!GatewaySocket.silenceIsLoss(cancelled: true, sameSocket: true, open: true, heard: before, since: began),
                "a canceled check's watchdog tore the socket down")
    }
}
