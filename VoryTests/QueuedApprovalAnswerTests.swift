import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// An approval the gateway's queue listed, answered through that queue (#916): what the chat shows once the answer went,
/// and that the card is back, with why, when it didn't.
@MainActor @Suite struct QueuedApprovalAnswerTests {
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
    /// The gateway's side: the answers it was sent, and the approvals it says are waiting. The rest is what a test saw
    /// while an answer was out.
    @MainActor final class Answers {
        var sent: [[String: JSONValue]] = []
        var waiting: [JSONValue] = [QueuedApprovalAnswerTests.asked]
        /// The cards up after each list.
        var up: [[String]] = []
        var listAskedAt: Date?
        var request: Request?
    }
    /// The cards that were announced and that went, each time.
    @MainActor final class Notes: CardNotifying {
        var arrived: [String] = []
        var settled: [String] = []
        func cardArrived(_ card: PendingCard, chat: ChatSession) { arrived.append(card.id) }
        func cardSettled(_ card: PendingCard, chat: ChatSession) { settled.append(card.id) }
        func turnFinished(chat: ChatSession, error: String?) {}
    }
    /// The bot's own request, as the socket hands it over: whether the chat let go of it, and with what.
    @MainActor final class Request {
        var done = false
        var reply: JSONValue?
    }

    private static let refusal = RPCError(code: 4001, message: "session not found")
    fileprivate static let asked: JSONValue = [
        "session_id": "live-1", "request_id": "req-1", "command": "rm -rf build", "description": "Delete the build folder",
        "tool_name": "terminal", "choices": ["once", "session", "always", "deny"], "allow_session": true, "allow_permanent": true,
    ]
    /// A snapshot with the approval in the gateway's queue.
    private static let listed: JSONValue = ["messages": [], "pending_approval": asked]

    private let domain = "dev.vory.tests.queuedapproval." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A chat with the queue's card up. `answer` is what the gateway gives for an answer to it, that answer already in
    /// `sent`.
    private func chat(_ answer: @escaping @MainActor (ChatSession, Answers) async throws -> JSONValue) async throws -> (ChatSession, Answers) {
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Empty.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        let s = ChatSession(runtime: rt, storedID: "stored-1", title: "Chat", profile: "default"), answers = Answers()
        // Only an open chat counts as waiting.
        rt.registry.add(s)
        s.gatewayStandIn = { [weak s] method, params in
            switch method {
            case "approval.pending":
                return ["approvals": .array(answers.waiting)]
            case "approval.respond":
                answers.sent.append(params)
                guard let s else { throw SocketError.cancelled }
                return try await answer(s, answers)
            default:
                return [:]
            }
        }
        await s.pollPendingApprovals()
        try #require(s.cards.map(\.id) == ["queue-req-1"])
        try #require(s.cards.first?.viaApprovalRPC == true)
        try #require(s.items.isEmpty)
        return (s, answers)
    }

    /// "Allow once" on the card that's up: what came of the answer.
    private func allowOnce(_ s: ChatSession) async throws -> ChatSession.AnswerOutcome {
        let card = try #require(s.cards.first)
        return await s.respond(card: card, result: ["choice": "once"])
    }

    /// The bot asks for the same approval itself, over the socket. Back once its card is up.
    private static func ask(_ s: ChatSession) async -> Request {
        let request = Request()
        Task {
            request.reply = await s.answer(serverRequest: ServerRequest(id: "srq-1", method: "approval", params: asked))
            request.done = true
        }
        await until { s.cards.contains { $0.id == "srq-1" } }
        return request
    }
    /// Lets the chat's own tasks run until `done` holds (or a while has passed).
    private static func until(_ done: () -> Bool) async {
        for _ in 0..<1000 where !done() { await Task.yield() }
    }

    private func errors(_ s: ChatSession) -> [String] {
        s.items.compactMap { item -> String? in
            if case .error(let text) = item.kind { return text }
            return nil
        }
    }
    private func lines(_ s: ChatSession) -> [String] {
        s.items.compactMap { item -> String? in
            if case .system(let text, _) = item.kind { return text }
            return nil
        }
    }
    private func needsYou(_ s: ChatSession) -> Bool { s.runtime.needsAttention.contains(s.storedID) }

    // MARK: It didn't go

    @Test func aRefusedAnswerPutsTheCardBackAndSaysWhy() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in throw Self.refusal }
        let outcome = try await allowOnce(s)
        #expect(outcome == .notTaken)
        #expect(answers.sent.count == 1)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
        #expect(errors(s) == ["session not found"])
        #expect(lines(s) == [])
        #expect(needsYou(s))
    }

    @Test func anAnswerWithNoConnectionPutsTheCardBackAndSaysWhy() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in ["resolved": 1] }
        s.readyStandIn = { throw SocketError.notConnected }
        let outcome = try await allowOnce(s)
        #expect(outcome == .notTaken)
        #expect(answers.sent.isEmpty)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
        #expect(errors(s) == ["Not connected to the gateway."])
        #expect(lines(s) == [])
        #expect(needsYou(s))
    }

    @Test func anAnswerWhoseConnectionNeverCameWasNotTaken() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in ["resolved": 1] }
        s.readyStandIn = { throw SocketError.timeout("gateway.ready") }
        let outcome = try await allowOnce(s)
        #expect(outcome == .notTaken)
        #expect(answers.sent.isEmpty)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
    }

    @Test func anAnswerThatTimedOutPutsTheCardBackAndIsUnknown() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in throw SocketError.timeout("approval.respond") }
        let outcome = try await allowOnce(s)
        #expect(outcome == .unknown)
        #expect(answers.sent.count == 1)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
        #expect(errors(s) == ["Timed out waiting for approval.respond."])
    }

    /// The socket says the same of a call it loses as of one it never took.
    @Test func anAnswerWhoseConnectionWasLostPutsTheCardBackAndIsUnknown() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in throw SocketError.notConnected }
        let outcome = try await allowOnce(s)
        #expect(outcome == .unknown)
        #expect(answers.sent.count == 1)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
        #expect(errors(s) == ["Not connected to the gateway."])
    }

    @Test func aCardPutBackCanBeAnsweredAgain() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, answers in
            if answers.sent.count == 1 { throw SocketError.notConnected }
            return ["resolved": 1]
        }
        let first = try await allowOnce(s)
        let second = try await allowOnce(s)
        #expect(first == .unknown)
        #expect(second == .taken)
        #expect(answers.sent.count == 2)
        #expect(s.cards.isEmpty)
        #expect(lines(s) == ["Approval: once"])
        #expect(!needsYou(s))
    }

    /// A list of open questions asked for before the answer, and read while it was still open, comes after it.
    @Test func aCardPutBackStaysWhenAnOlderListHasIt() async throws {
        defer { clear() }
        let (s, _) = try await chat { _, _ in throw Self.refusal }
        let asked = Date()
        let outcome = try await allowOnce(s)
        #expect(outcome == .notTaken)
        await s.apply(snapshot: Self.listed, listedAt: asked)
        #expect(s.cards.map(\.id) == ["queue-req-1"])
        #expect(needsYou(s))
    }

    /// The bot's own request for the same approval comes while the answer is out.
    @Test func aFailedAnswerLeavesOneCardForOneApproval() async throws {
        defer { clear() }
        let (s, answers) = try await chat { s, answers in
            answers.request = await Self.ask(s)
            throw Self.refusal
        }
        let outcome = try await allowOnce(s)
        #expect(outcome == .notTaken)
        #expect(s.cards.map(\.id) == ["srq-1"])
        #expect(errors(s) == ["session not found"])
        // The card that's left is the bot's own, and its answer goes to the bot's request.
        _ = try await allowOnce(s)
        await Self.until { answers.request?.done == true }
        #expect(answers.request?.reply?["choice"]?.stringValue == "once")
    }

    // MARK: It went

    @Test func anAcceptedAnswerLeavesItsLine() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in ["resolved": 1] }
        let outcome = try await allowOnce(s)
        #expect(outcome == .taken)
        #expect(answers.sent.map { $0["request_id"]?.stringValue ?? "" } == ["req-1"])
        #expect(answers.sent.map { $0["choice"]?.stringValue ?? "" } == ["once"])
        #expect(s.cards.isEmpty)
        #expect(lines(s) == ["Approval: once"])
        #expect(errors(s) == [])
        #expect(!needsYou(s))
    }

    /// An older gateway doesn't say how many approvals the answer let go on.
    @Test func aGatewayThatDoesNotCountTookTheAnswer() async throws {
        defer { clear() }
        let (s, _) = try await chat { _, _ in ["ok": true] }
        let outcome = try await allowOnce(s)
        #expect(outcome == .taken)
        #expect(s.cards.isEmpty)
        #expect(lines(s) == ["Approval: once"])
        #expect(errors(s) == [])
    }

    @Test func anApprovalNoLongerWaitingSaysSo() async throws {
        defer { clear() }
        let (s, _) = try await chat { _, _ in ["resolved": 0] }
        let outcome = try await allowOnce(s)
        #expect(outcome == .over)
        #expect(s.cards.isEmpty)
        #expect(lines(s) == ["Answered on another device"])
        #expect(errors(s) == [])
        #expect(!needsYou(s))
    }

    // MARK: The approval's other card, and lists that still have it

    /// Siri, the watch or a confirmation holds the card of the bot's own request. After a reconnect the gateway has the
    /// approval in its queue only.
    @Test func theBotsOwnCardHeldAcrossAReconnectAnswersTheQueuesCard() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, _ in ["resolved": 1] }
        answers.waiting = []
        _ = await Self.ask(s)
        let held = try #require(s.cards.first)
        try #require(s.cards.map(\.id) == ["srq-1"])
        await s.apply(snapshot: ["messages": []])
        try #require(s.cards.isEmpty)
        await s.apply(snapshot: Self.listed)
        try #require(s.cards.map(\.id) == ["queue-req-1"])
        let outcome = await s.respond(card: held, result: ["choice": "once"])
        #expect(outcome == .taken)
        #expect(answers.sent.map { $0["request_id"]?.stringValue ?? "" } == ["req-1"])
        #expect(s.cards.isEmpty)
        #expect(!needsYou(s))
    }

    /// The connection came back while the answer waited for it: the chat asks what's open, and the gateway hasn't had
    /// the answer yet.
    @Test func noListPutsTheCardUpWhileItsAnswerIsOut() async throws {
        defer { clear() }
        let (s, answers) = try await chat { s, answers in
            await s.pollPendingApprovals()
            answers.up.append(s.cards.map(\.id))
            await s.apply(snapshot: Self.listed)
            answers.up.append(s.cards.map(\.id))
            answers.waiting = []
            return ["resolved": 1]
        }
        let notes = Notes()
        s.runtime.cardNotifier = notes
        let outcome = try await allowOnce(s)
        #expect(outcome == .taken)
        #expect(answers.up == [[], []])
        #expect(answers.sent.count == 1)
        #expect(notes.arrived == [])
        #expect(s.cards.isEmpty)
        #expect(!needsYou(s))
    }

    /// A snapshot asked for while the answer was out, and read before the gateway had it, comes after the answer ended.
    @Test func aListAskedForWhileTheAnswerWasOutDoesNotBringTheCardBack() async throws {
        defer { clear() }
        let (s, answers) = try await chat { _, answers in
            answers.listAskedAt = Date()
            answers.waiting = []
            return ["resolved": 1]
        }
        let notes = Notes()
        s.runtime.cardNotifier = notes
        let outcome = try await allowOnce(s)
        #expect(outcome == .taken)
        let listAskedAt = try #require(answers.listAskedAt)
        await s.apply(snapshot: Self.listed, listedAt: listAskedAt)
        #expect(s.cards.isEmpty)
        #expect(notes.arrived == [])
        #expect(!needsYou(s))
    }

    /// The bot's own request comes while the answer is out. Once the gateway took the answer, or says that nothing waits
    /// any more, that card goes too.
    @Test func anAnswerThatEndedTakesTheBotsOwnCardDown() async throws {
        let ends: [(resolved: JSONValue, outcome: ChatSession.AnswerOutcome)] = [(1, .taken), (0, .over)]
        for end in ends {
            defer { clear() }
            let (s, answers) = try await chat { s, answers in
                answers.request = await Self.ask(s)
                answers.waiting = []
                return ["resolved": end.resolved]
            }
            let notes = Notes()
            s.runtime.cardNotifier = notes
            let outcome = try await allowOnce(s)
            #expect(outcome == end.outcome)
            #expect(notes.arrived == ["srq-1"])
            #expect(notes.settled == ["srq-1"])
            #expect(s.cards.isEmpty)
            #expect(!needsYou(s))
            // Its request is let go with nothing sent.
            await Self.until { answers.request?.done == true }
            #expect(answers.request?.done == true)
            #expect(answers.request?.reply == nil)
        }
    }
}
