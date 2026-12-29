import Foundation
import Testing
@testable import VoryCore

/// An answer to a request of the bot's own (an approval, a question) gets no reply, so one that never left was taken for one
/// that went (#997). The line to the gateway is made up here, and everything on this side of it is the app's.
@MainActor @Suite struct LostAnswerTests {
    /// One connection: it keeps what was sent on it, and says what the test has it say.
    final class Line: GatewayFramePipe, @unchecked Sendable {
        private enum Next { case frame(String), closed, wait }
        private let lock = NSLock()
        private var coming: [String], sent: [String] = []
        private var waiting: CheckedContinuation<String, Error>?
        private var closed = false, broken = false
        init(_ coming: [String]) { self.coming = coming }

        func resume() {}
        func send(_ text: String) async throws {
            try lock.withLock {
                guard !closed, !broken else { throw URLError(.networkConnectionLost) }
                sent.append(text)
            }
        }
        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                let next: Next = lock.withLock {
                    if closed { return .closed }
                    if !coming.isEmpty { return .frame(coming.removeFirst()) }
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
        var closeInfo: (code: Int, reason: String) { (1001, "") }

        func say(_ frame: String) {
            let c: CheckedContinuation<String, Error>? = lock.withLock {
                guard let w = waiting else { coming.append(frame); return nil }
                waiting = nil
                return w
            }
            c?.resume(returning: frame)
        }
        /// Nothing more goes out on it, and nobody has noticed yet.
        func breaks() { lock.withLock { broken = true } }
        /// The requests sent on it for `method`: what each asked with.
        func asked(_ method: String) -> [JSONValue] {
            lock.withLock { sent }.compactMap { text in
                guard let f = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), f["method"]?.stringValue == method else { return nil }
                return f["params"] ?? "no parameters"
            }
        }
        /// The answers sent on it to the request `id`.
        func answers(to id: String) -> [JSONValue] {
            lock.withLock { sent }.compactMap { text in
                guard let f = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                      f["id"]?.stringValue == id, f["method"] == nil else { return nil }
                return f["result"] ?? "no result"
            }
        }
    }
    /// Every connection made. A new one says it's ready at once, unless `slow`.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [Line] = [], slow = false
        func make() -> Line {
            lock.withLock {
                let line = Line(slow ? [] : [LostAnswerTests.ready])
                made.append(line)
                return line
            }
        }
        func staySlow() { lock.withLock { slow = true } }
        var all: [Line] { lock.withLock { made } }
        func answers(to id: String) -> [JSONValue] { all.flatMap { $0.answers(to: id) } }
        func asked(_ method: String) -> [JSONValue] { all.flatMap { $0.asked(method) } }
    }
    /// Answers nothing but an empty object, so no request leaves the test.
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
    @MainActor final class Notes: CardNotifying {
        var arrived: [String] = []
        func cardArrived(_ card: PendingCard, chat: ChatSession) { arrived.append(card.id) }
        func cardSettled(_ card: PendingCard, chat: ChatSession) {}
        func turnFinished(chat: ChatSession, error: String?) {}
    }

    nonisolated static let ready = #"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","session_id":"","payload":{}}}"#
    private static let failed = "Your answer didn't go through."

    /// The bot's question: its method, what the person answers, and the frame it comes in.
    private func question(_ method: String) -> (params: JSONValue, answer: JSONValue, frame: String) {
        method == "approval"
            ? (["session_id": "s1", "request_id": "ap-1", "command": "rm -rf build", "choices": ["once", "deny"]], ["choice": "once"],
               #"{"jsonrpc":"2.0","id":"srq-1","method":"approval","params":{"session_id":"s1","request_id":"ap-1","command":"rm -rf build","choices":["once","deny"]}}"#)
            : (["session_id": "s1", "question": "Which disk?"], ["answer": "The second one"],
               #"{"jsonrpc":"2.0","id":"srq-1","method":"clarify","params":{"session_id":"s1","question":"Which disk?"}}"#)
    }
    /// What the gateway says of the chat; `open` is the question it still waits on.
    private func snapshot(open method: String? = nil) -> JSONValue {
        let waiting: [JSONValue] = method.map { [["id": "srq-1", "method": .string($0), "params": question($0).params]] } ?? []
        return ["session_id": "s1", "stored_session_id": "stored-1", "running": true, "messages": [], "open_requests": .array(waiting)]
    }

    private let domain = "dev.vory.tests.lostanswer." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A chat on an open connection, with the bot's question up: come as a request, or from a list after a reconnect.
    private func asked(_ method: String, listed: Bool = false, _ lines: Lines, notes: Notes? = nil) async throws -> (ChatSession, PendingCard) {
        let connection = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [], keepsNothing: true)
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Empty.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { _, _ in lines.make() }))
        rt.cardNotifier = notes
        let c = ChatSession(runtime: rt, storedID: "stored-1", title: nil)
        rt.registry.add(c)
        await rt.socket.connect()
        try await until("the connection is open") { await rt.socket.state == .open && rt.socketState == .open }
        await c.apply(snapshot: snapshot(open: listed ? method : nil))
        if !listed { try #require(lines.all.last).say(question(method).frame) }
        try await until("the card is up, not \(c.cards.map(\.id))") { c.cards.map(\.id) == ["srq-1"] }
        return (c, try #require(c.cards.first))
    }
    private func until(_ what: @autoclosure () -> String, _ done: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("NOT TESTED: waited 10 s until \(what())")
        throw CancellationError()
    }
    private func errors(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .error(let text) = $0.kind { return text }; return nil }
    }
    private func notes(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .system(let text, _) = $0.kind { return text }; return nil }
    }

    /// The ways a connection can be missing: there's none, a new one isn't ready yet, or it broke and nobody has noticed.
    private func lose(_ how: String, _ c: ChatSession, _ lines: Lines) async throws {
        let socket: GatewaySocket = c.runtime.socket
        switch how {
        case "none":
            await socket.disconnect()
        case "coming back":
            lines.staySlow()
            try #require(lines.all.last).close()
            try await until("a second connection is on its way, not \(lines.all.count) made") { await socket.state != .open && lines.all.count == 2 }
        default:
            try #require(lines.all.last).breaks()
        }
    }

    @Test(arguments: ["none", "coming back", "broken"], [false, true])
    func anAnswerThatCantLeavePutsTheCardBack(how: String, listed: Bool) async throws {
        defer { clear() }
        for method in ["approval", "clarify"] {
            let lines = Lines(), (c, card) = try await asked(method, listed: listed, lines)
            try await lose(how, c, lines)
            let end = await c.respond(card: card, result: question(method).answer)
            #expect(end == .notTaken, "\(method)")
            #expect(c.cards.map(\.id) == ["srq-1"], "\(method): the card is back")
            #expect(errors(c) == [Self.failed], "\(method)")
            #expect(notes(c) == [], "\(method): nothing says it went")
            #expect(c.runtime.needsAttention.contains("stored-1"), "\(method)")
            try await Task.sleep(for: .milliseconds(200))
            #expect(lines.answers(to: "srq-1") == [], "\(method): nothing went after all")
            await c.runtime.socket.disconnect()
        }
    }

    /// The connection is back. The gateway still has the question, and the card is the one that's up. The person answers
    /// again, differently this time.
    @Test func onlyTheSecondAnswerGoesOnceTheConnectionIsBack() async throws {
        defer { clear() }
        let lines = Lines(), notes = Notes(), (c, card) = try await asked("approval", lines, notes: notes)
        try await lose("coming back", c, lines)
        #expect(await c.respond(card: card, result: ["choice": "once"]) == .notTaken)
        try #require(lines.all.last).say(Self.ready)
        let socket: GatewaySocket = c.runtime.socket
        try await until("the connection is back") { await socket.state == .open }
        await c.apply(snapshot: snapshot(open: "approval"))
        #expect(c.cards.map(\.id) == ["srq-1"])
        #expect(notes.arrived == ["srq-1"], "announced once")
        #expect(lines.answers(to: "srq-1") == [], "the first answer went by itself")
        let again = try #require(c.cards.first)
        #expect(await c.respond(card: again, result: ["choice": "deny"]) == .taken)
        try await until("an answer is out") { !lines.answers(to: "srq-1").isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        #expect(lines.answers(to: "srq-1") == [["choice": "deny"]])
        #expect(c.cards.isEmpty)
        #expect(self.notes(c) == ["Approval: deny"])
        #expect(!c.runtime.needsAttention.contains("stored-1"))
        await socket.disconnect()
    }

    /// With a connection an answer leaves once, however the question came.
    @Test(arguments: ["approval", "clarify"], [false, true])
    func anAnswerLeavesOnce(method: String, listed: Bool) async throws {
        defer { clear() }
        let lines = Lines(), (c, card) = try await asked(method, listed: listed, lines)
        #expect(await c.respond(card: card, result: question(method).answer) == .taken)
        try await until("an answer is out") { !lines.answers(to: "srq-1").isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        #expect(lines.answers(to: "srq-1") == [question(method).answer])
        #expect(c.cards.isEmpty)
        #expect(errors(c) == [])
        #expect(notes(c) == (method == "approval" ? ["Approval: once"] : []))
        await c.runtime.socket.disconnect()
    }

    /// A question the gateway took back still gets its empty answer, as before.
    @Test func aQuestionTakenBackGetsItsEmptyAnswer() async throws {
        defer { clear() }
        let lines = Lines(), (c, _) = try await asked("clarify", lines)
        try #require(lines.all.last).say(#"{"jsonrpc":"2.0","method":"event","params":{"type":"request.cancel","session_id":"s1","payload":{"id":"srq-1","reason":"timeout"}}}"#)
        try await until("an answer is out") { !lines.answers(to: "srq-1").isEmpty }
        #expect(lines.answers(to: "srq-1") == [.null])
        #expect(c.cards.isEmpty)
        await c.runtime.socket.disconnect()
    }
}
