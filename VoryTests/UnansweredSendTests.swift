import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A gateway whose connection can go before an answer is back. A call made while it's away waits for the next connection, and
/// fails with each attempt that fails, as the app's own calls do.
@MainActor final class FlakyGateway {
    /// The newer protocol takes a message only from a chat that's attached on the connection it comes over. The older one takes
    /// it from any, and lists the one that waits for a reply's end.
    let newer: Bool
    /// Every message that reached it, taken or not.
    private(set) var submits: [String] = []
    /// What the bot was given, in this order.
    private(set) var ran: [String] = []
    /// Every attach is refused with this from now on.
    var refusesAttach: RPCError?
    /// It's being stopped: every message is refused with this from now on.
    var stopping: RPCError?
    /// The call whose answer it holds back: a message's text, or a method.
    var holds: String?

    private var history: [JSONValue] = []
    private var running = false
    private var waiting: [String] = []
    private var live = 1
    private var attached = false
    var isAttached: Bool { attached }
    private var up = true
    private var held: [CheckedContinuation<Void, Error>] = []
    private var unsent: [CheckedContinuation<Void, Error>] = []
    private weak var chat: ChatSession?

    init(newer: Bool) { self.newer = newer }

    func answer(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        if !up { try await withCheckedThrowingContinuation { unsent.append($0) } }
        switch method {
        case "session.resume":
            try await holdBack(method)
            if let refusesAttach { throw refusesAttach }
            attached = true
            var says: [String: JSONValue] = ["session_id": .string("rt\(live)"), "stored_session_id": params["session_id"] ?? .null,
                                             "running": .bool(running), "messages": .array(rows)]
            if !newer, let next = waiting.first { says["queued"] = .object(["user": .string(next)]) }
            return .object(says)
        case "prompt.submit":
            let text = params["text"]?.stringValue ?? "?"
            submits.append(text)
            if newer, !attached { throw RPCError(code: 4001, message: "permission_denied", data: ["reason": "permission_denied"]) }
            if let stopping { throw stopping }
            if running { waiting.append(text) } else { run(text) }
            try await holdBack(text)
            return .object(["status": .string("queued")])
        case "file.attach":
            try await holdBack(method)
            return .object(["ref_text": .string("[\(params["name"]?.stringValue ?? "?")]")])
        case "session.undo", "session.mutate":
            try await holdBack(method)
            return .object(["removed": .number(2), "rewound_count": .number(2)])
        default:
            return .object([:])
        }
    }

    /// The newer protocol takes a message back by its row, so there each has one.
    private var rows: [JSONValue] {
        guard newer else { return history }
        return history.enumerated().map { i, row in
            var row = row.objectValue ?? [:]
            row["row_id"] = .number(Double(i + 1))
            return .object(row)
        }
    }

    private func run(_ text: String) {
        running = true
        ran.append(text)
        history.append(["role": "user", "text": .string(text)])
    }

    private func holdBack(_ call: String) async throws {
        guard call == holds else { return }
        holds = nil
        try await withCheckedThrowingContinuation { held.append($0) }
    }

    var isHolding: Bool { !held.isEmpty }
    func heldAnswerComes() {
        let calls = held
        held = []
        for c in calls { c.resume() }
    }

    /// The answer is an error. After a refusal the gateway doesn't have the message.
    func heldAnswerIs(_ error: any Error, taken: Bool) {
        if !taken {
            running = false
            ran.removeLast()
            history.removeLast()
        }
        let calls = held
        held = []
        for c in calls { c.resume(throwing: error) }
    }

    /// The held answer, an upload's or that of taking a message back, is an error.
    func heldCallFails(with error: any Error) { heldAnswerIs(error, taken: true) }

    /// It ends this chat's subscription, and says so. The connection stays up.
    func hasAGap() {
        attached = false
        guard let chat else { return }
        chat.handle(event: GatewayEvent(type: "session.replay_gap", sessionID: chat.runtimeID, payload: .object([:])))
    }

    /// The connection goes, and with it every answer that isn't back.
    func connectionGoes() {
        up = false
        attached = false
        chat?.socketWent()
        let calls = held
        held = []
        for c in calls { c.resume(throwing: SocketError.notConnected) }
    }

    /// An attempt to connect again fails, and what waited for it does too.
    func attemptFails() {
        let calls = unsent
        unsent = []
        for c in calls { c.resume(throwing: SocketError.notConnected) }
    }

    /// The connection is back. What waited for it goes out first, and the chat is attached a moment later, as in the app.
    func comesBack() async throws {
        up = true
        let calls = unsent
        unsent = []
        for c in calls { c.resume() }
        try await aMoment()
        await chat?.reattachAfterReconnect()
    }

    /// It lets the chat go, and says so.
    func letsGo() {
        live += 1
        attached = false
        guard let chat else { return }
        chat.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: chat.runtimeID, payload: .object(["reason": .string("idle")])))
    }

    /// The reply that runs ends. What comes at once goes first; then it runs what waited.
    func endReply() async throws {
        running = false
        history.append(["role": "assistant", "text": "Done."])
        if let chat { SendGateway.endReply(chat) }
        try await aMoment()
        if !running, !waiting.isEmpty { run(waiting.removeFirst()) }
    }

    func aMoment() async throws { try await Task.sleep(for: .milliseconds(200)) }

    /// What reached it, what the bot was given, and what still waits in Vory.
    var soFar: String {
        "reached it: \(submits); the bot was given: \(ran); waits there: \(waiting); waits in Vory: \(chat?.queue.map(\.text) ?? [])"
    }

    /// Waits up to 5 s for `done`. When that runs out it says how far it had come.
    func until(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), "never came: \(what); \(soFar)", sourceLocation: sourceLocation)
    }

    /// An attached chat, with one message in it that has its reply.
    static func attachedChat(newer: Bool) async throws -> (ChatSession, FlakyGateway) {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let runtime = GatewayRuntime(connection: conn, store: ConnectionStore())
        let c = ChatSession(runtime: runtime, storedID: "flaky-" + UUID().uuidString, title: nil)
        let g = FlakyGateway(newer: newer)
        g.history = [["role": "user", "text": "earlier"], ["role": "assistant", "text": "Done."]]
        g.chat = c
        c.gatewayStandIn = { try await g.answer($0, $1) }
        c.beginResume()
        await c.awaitResume()
        try #require(c.runtimeID == "rt1" && !c.isRunning, "NOT TESTED: never attached")
        runtime.sessionAuthority = newer
        return (c, g)
    }
}

/// What waits behind a message goes by itself only when it's clear that just that one wasn't taken. When the connection goes before
/// the answer is back, nobody knows; and a gateway that's being stopped refuses the next one as well. Then it stays in the queue,
/// and goes at the next reply's end.
@MainActor @Suite struct UnansweredSendTests {
    /// Sends "one", types "two" behind it, and the connection goes before the answer to "one". `fromQueue`: "one" waited for a
    /// reply's end itself.
    private func loseTheAnswer(_ c: ChatSession, _ g: FlakyGateway, fromQueue: Bool, behind: [String] = ["two"]) async throws {
        g.holds = "one"
        var one: Task<ChatSession.SendLeft?, Never>?
        if fromQueue {
            for words in ["zero", "one"] { _ = await c.barSend(words) }
            try #require(c.queue.map(\.text) == ["one"], "NOT TESTED: it didn't wait; \(g.soFar)")
            try await g.endReply()
        } else {
            one = await SendGateway.tap(c, "one")
        }
        try await g.until("the first message") { g.isHolding }
        for words in behind { _ = await c.barSend(words) }
        try #require(c.queue.map(\.text) == behind, "NOT TESTED: they don't wait behind it; \(g.soFar)")
        g.connectionGoes()
        if let one { _ = await one.value }
        try await g.aMoment()
    }

    private func errors(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .error(let text) = $0.kind { text } else { nil } }
    }

    // MARK: A message whose answer is lost

    /// The newer protocol refuses what comes before the attach, and the attach then takes the refused message off the screen.
    @Test(arguments: [false, true]) func theNextMessageIsNotLostOnTheNewerProtocol(fromQueue: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: true)
        try await loseTheAnswer(c, g, fromQueue: fromQueue)
        try await g.comesBack()
        try #require(c.isRunning, "NOT TESTED: the reply to the first doesn't run after the attach; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"], "gone from the queue; \(g.soFar)")
        try await g.endReply()
        try await g.endReply()
        let before = fromQueue ? ["zero"] : []
        #expect(g.ran == before + ["one", "two"], "the bot never got it, or not once; \(g.soFar)")
        #expect(c.queue.isEmpty, "\(g.soFar)")
    }

    /// The older protocol takes it, and lets it wait behind the first one's reply. The attach shows it as the gateway's own
    /// waiting message, and at the reply's end it went once more.
    @Test(arguments: [false, true]) func theNextMessageDoesNotGoTwiceOnTheOlderProtocol(fromQueue: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: false)
        try await loseTheAnswer(c, g, fromQueue: fromQueue)
        try await g.comesBack()
        try #require(c.isRunning, "NOT TESTED: the reply to the first doesn't run after the attach; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"] && c.queue.allSatisfy({ !$0.fromGateway }), "the gateway has it already; \(g.soFar)")
        try await g.endReply()
        try await g.endReply()
        try await g.endReply()
        let before = fromQueue ? ["zero"] : []
        #expect(g.submits == before + ["one", "two"], "it went twice; \(g.soFar)")
        #expect(g.ran == before + ["one", "two"], "the bot got it twice; \(g.soFar)")
        #expect(c.queue.isEmpty, "\(g.soFar)")
    }

    /// Each attempt to connect that fails used one of them up.
    @Test(arguments: [false, true]) func noneOfThemIsUsedUpWhileTheConnectionStaysAway(newer: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: newer)
        try await loseTheAnswer(c, g, fromQueue: false, behind: ["two", "three", "four"])
        for _ in 0..<3 {
            g.attemptFails()
            try await g.aMoment()
        }
        #expect(c.queue.map(\.text) == ["two", "three", "four"], "used up; \(g.soFar)")
        #expect(errors(c).count == 1, "\(errors(c)); \(g.soFar)")
        try await g.comesBack()
        for _ in 0..<4 { try await g.endReply() }
        #expect(g.ran == ["one", "two", "three", "four"], "\(g.soFar)")
    }

    // MARK: The other ways in

    /// A message that's only a file, whose upload is cut off: nothing is left to send. What was typed behind it stays too.
    @Test(arguments: [false, true]) func nothingGoesWhenTheFileBeforeItIsCutOff(newer: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: newer)
        g.holds = "file.attach"
        c.stageSmall("a.txt")
        let file = await SendGateway.tap(c, "")
        try await g.until("the upload") { g.isHolding }
        _ = await c.barSend("two")
        try #require(c.queue.map(\.text) == ["two"], "NOT TESTED: it doesn't wait behind the file; \(g.soFar)")
        g.connectionGoes()
        _ = await file.value
        try await g.aMoment()
        try await g.comesBack()
        #expect(g.submits.isEmpty, "it went ahead of the attach; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"], "gone from the queue; \(g.soFar)")
        _ = await c.barSend("three")
        try await g.endReply()
        try await g.endReply()
        #expect(g.ran == ["three", "two"], "\(g.soFar)")
    }

    /// Edit & resend in a chat the gateway had let go: what waited there would go once the chat is attached, behind the edit. The
    /// connection goes while the old message is taken back, and it waits on.
    @Test func nothingGoesWhenAnEditIsCutOff() async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: false)
        g.letsGo()
        c.queue = [QueuedMessage(text: "older")]
        #expect(c.beginEdit(try #require(c.lastResendableID, "NOT TESTED: nothing to edit")))
        g.holds = "session.undo"
        let edit = Task { await c.resend("changed") }
        try await g.until("the old message taken back") { g.isHolding }
        try #require(c.runtimeID == "rt2", "NOT TESTED: the chat wasn't attached again; \(g.soFar)")
        g.connectionGoes()
        #expect(await edit.value == .failed(SocketError.notConnected.localizedDescription))
        try await g.aMoment()
        try await g.comesBack()
        #expect(g.submits.isEmpty, "it went ahead of the attach; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["older"], "gone from the queue; \(g.soFar)")
    }

    /// The same, and the gateway says that it can't take the old message back now: a reply runs there, or it's being stopped. That
    /// would meet the next message too.
    @Test(arguments: [4009, 5035]) func nothingGoesWhenAnEditIsRefusedForNow(code: Int) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: false)
        g.letsGo()
        c.queue = [QueuedMessage(text: "older")]
        #expect(c.beginEdit(try #require(c.lastResendableID, "NOT TESTED: nothing to edit")))
        g.holds = "session.undo"
        let edit = Task { await c.resend("changed") }
        try await g.until("the old message taken back") { g.isHolding }
        g.heldCallFails(with: RPCError(code: code, message: "not now"))
        #expect(await edit.value == (code == 4009 ? .busy : .failed("not now")))
        try await g.aMoment()
        #expect(g.submits.isEmpty, "it went by itself; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["older"], "gone from the queue; \(g.soFar)")
    }

    /// The old message was taken back, and then the chat can't be read again. Nobody can say what the chat looks like now, so a
    /// message that was held for the attach doesn't go by itself, also when the gateway's answer reads like one about that call
    /// alone: whoever sent it gets the words back.
    @Test(arguments: [false, true]) func nothingGoesWhenTheChatCannotBeReadAfterAnEdit(newer: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: newer)
        #expect(c.beginEdit(try #require(c.lastResendableID, "NOT TESTED: nothing to edit")))
        g.letsGo()
        g.holds = "session.resume"
        let held = await SendGateway.tap(c, "held")
        try await g.until("the attach") { g.isHolding }
        let edit = Task { await c.resend("changed") }
        try await g.until("the edit on its way") { c.resending }
        g.holds = newer ? "session.mutate" : "session.undo"
        g.heldAnswerComes()
        try await g.until("the old message taken back") { c.runtimeID == "rt2" && g.isHolding }
        try #require(c.queue.map(\.text) == ["held"], "NOT TESTED: nothing is held behind the edit; \(g.soFar)")
        g.refusesAttach = RPCError(code: 4001, message: "invalid_params", data: ["reason": "invalid_params"])
        g.heldAnswerComes()
        #expect(await edit.value == .reloadFailed("invalid_params"))
        try await g.aMoment()
        #expect(g.submits.isEmpty, "it went by itself; \(g.soFar)")
        #expect(c.queue.isEmpty, "\(g.soFar)")
        #expect(await held.value == .notSent(SocketError.notConnected.localizedDescription), "its sender heard something else; \(g.soFar)")
    }

    /// Typed after the connection went, a message goes out ahead of the attach, and the newer protocol refuses it. That's an
    /// answer, but the chat isn't attached: the one behind it isn't refused as well.
    @Test func nothingFollowsAMessageRefusedAheadOfTheAttach() async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: true)
        g.connectionGoes()
        let one = await SendGateway.tap(c, "one")
        try await g.until("the first message on its way") { c.isRunning }
        _ = await c.barSend("two")
        try #require(c.queue.map(\.text) == ["two"], "NOT TESTED: it doesn't wait behind the first; \(g.soFar)")
        try await g.comesBack()
        _ = await one.value
        try await g.aMoment()
        #expect(g.submits == ["one"], "it was refused as well; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"], "gone from the queue; \(g.soFar)")
    }

    /// How the first one ends while the second is only held for the attach.
    enum HeldEnd: CaseIterable, Sendable {
        case connectionGoes, stopping, stoppingInACode, notAttached
        var newer: Bool { self == .stoppingInACode || self == .notAttached }
        /// The gateway's answer, or nil when the connection goes before it.
        var refusal: RPCError? {
            switch self {
            case .connectionGoes: nil
            case .stopping: RPCError(code: 5035, message: "backend is retiring; reconnect to continue")
            case .stoppingInACode: RPCError(code: 4001, message: "runtime_draining", data: ["reason": "runtime_draining"])
            case .notAttached: RPCError(code: 4001, message: "permission_denied", data: ["reason": "permission_denied"])
            }
        }
        /// What the second one's sender reads: never a bare code.
        var why: String {
            switch self {
            case .connectionGoes, .notAttached: "Not connected to the gateway."
            case .stopping: "backend is retiring; reconnect to continue"
            case .stoppingInACode: "Hermes is busy right now. Try again in a moment."
            }
        }
    }

    /// The gateway lets the chat go while a file uploads, and a second message is held for the next attach. The first one's
    /// answer is lost after that, or it's refused in a way the second would be as well: whoever sent the second gets the words
    /// back with the reason, and doesn't wait for good.
    @Test(arguments: HeldEnd.allCases) func whatWasOnlyHeldForTheAttachIsItsSendersAgain(_ end: HeldEnd) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: end.newer)
        g.holds = "file.attach"
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { g.isHolding }
        g.letsGo()
        let two = await SendGateway.tap(c, "two")
        try await g.until("the attach") { c.runtimeID == "rt2" && c.queue.map(\.text) == ["two"] }
        g.holds = "one\n[a.txt]"
        g.heldAnswerComes()
        try await g.until("the first message") { g.submits == ["one\n[a.txt]"] && g.isHolding }
        if let refusal = end.refusal { g.heldAnswerIs(refusal, taken: false) } else { g.connectionGoes() }
        _ = await one.value
        try await g.aMoment()
        #expect(c.queue.isEmpty, "\(end); \(g.soFar)")
        try await g.comesBack()
        #expect(await two.value == .notSent(end.why), "\(end): its sender heard something else; \(g.soFar)")
        #expect(g.submits == ["one\n[a.txt]"], "\(end): it went by itself; \(g.soFar)")
    }

    // MARK: A gateway that's being stopped

    /// It refuses each message until its connections close. The first refusal sent the next one, which was refused as well, and so
    /// on, and the next attach took them all off the screen. `fromQueue`: the first one waited for a reply's end, with two behind it,
    /// and one more is typed while it's on its way.
    @Test(arguments: [false, true], [false, true]) func aGatewayThatStopsUsesUpOnlyTheFirst(newer: Bool, fromQueue: Bool) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: newer)
        let refusal = newer ? RPCError(code: 4001, message: "runtime_draining", data: ["reason": "runtime_draining"])
            : RPCError(code: 5035, message: "backend is retiring; reconnect to continue")
        g.holds = "one"
        var one: Task<ChatSession.SendLeft?, Never>?
        if fromQueue {
            for words in ["zero", "one", "two", "three"] { _ = await c.barSend(words) }
            try #require(c.queue.map(\.text) == ["one", "two", "three"], "NOT TESTED: they don't wait; \(g.soFar)")
            try await g.endReply()
        } else {
            one = await SendGateway.tap(c, "one")
        }
        try await g.until("the first message") { g.isHolding }
        for words in fromQueue ? ["four"] : ["two", "three"] { _ = await c.barSend(words) }
        let before = fromQueue ? ["zero"] : [], waiting = fromQueue ? ["two", "three", "four"] : ["two", "three"]
        try #require(c.queue.map(\.text) == waiting, "NOT TESTED: they don't wait behind it; \(g.soFar)")
        g.stopping = refusal
        g.heldAnswerIs(refusal, taken: false)
        if let one { _ = await one.value }
        try await g.aMoment()
        #expect(g.submits == before + ["one"], "the next one was refused as well; \(g.soFar)")
        #expect(c.queue.map(\.text) == waiting, "used up; \(g.soFar)")
        #expect(errors(c).count == 1, "\(errors(c)); \(g.soFar)")
        // It's back, and the chat is attached again.
        g.connectionGoes()
        g.stopping = nil
        try await g.comesBack()
        #expect(c.queue.map(\.text) == waiting, "gone after the attach; \(g.soFar)")
        _ = await c.barSend("last")
        for _ in 0...waiting.count { try await g.endReply() }
        #expect(g.ran == before + ["last"] + waiting, "\(g.soFar)")
    }

    // MARK: A gap in what the gateway sends

    /// After a gap the chat is no longer attached, though the connection is up. A second gap soon after the first waits a moment
    /// before the chat is attached again. A file refused meanwhile, for itself, sent the next message into that wait.
    @Test func nothingGoesBetweenAGapAndTheNextAttach() async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: true)
        let clock = ReattachTests.ManualClock()
        c.reattachClock = clock.reattach
        c.cameOnScreen()
        g.hasAGap()
        try await g.until("the attach after the first gap") { g.isAttached }
        try await g.aMoment()
        g.holds = "file.attach"
        c.stageSmall("a.txt")
        let file = await SendGateway.tap(c, "")
        try await g.until("the upload") { g.isHolding }
        _ = await c.barSend("two")
        try #require(c.queue.map(\.text) == ["two"], "NOT TESTED: it doesn't wait behind the file; \(g.soFar)")
        g.hasAGap()
        try await g.aMoment()
        try #require(!g.isAttached, "NOT TESTED: attached again at once; \(g.soFar)")
        g.heldCallFails(with: RPCError(code: 4001, message: "invalid_params", data: ["reason": "invalid_params"]))
        _ = await file.value
        try await g.aMoment()
        #expect(g.submits.isEmpty, "it went ahead of the attach; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"], "gone from the queue; \(g.soFar)")
        await clock.advance(10)
        try await g.until("the attach after the second gap") { g.isAttached }
        _ = await c.barSend("three")
        try await g.endReply()
        #expect(g.ran == ["three", "two"], "\(g.soFar)")
    }

    // MARK: What's clear, and what isn't

    /// Ends of a message that say nothing of that one alone. `newer`: the newer protocol says so. `taken`: the gateway has it.
    enum Unclear: CaseIterable, Sendable {
        /// Nobody knows what became of it.
        case writeFailed, noAnswerInTime, givenUp, faultInTheGateway, faultInItsAnswer, storeOutOfReach, olderStoreOutOfReach, ownerDidNotConfirm
        /// The next one would be refused as well.
        case notAttached, queueFull, aNewReason, busy, notSaved, anotherNumber
        var newer: Bool { [.storeOutOfReach, .notAttached, .queueFull, .aNewReason].contains(self) }
        var taken: Bool { ![.notAttached, .queueFull, .aNewReason, .busy, .notSaved, .anotherNumber].contains(self) }
        var error: any Error {
            switch self {
            case .writeFailed: SocketError.notConnected
            case .noAnswerInTime: SocketError.timeout("prompt.submit")
            case .givenUp: CancellationError()
            case .faultInTheGateway: RPCError(code: -32000, message: "handler error: disk")
            case .faultInItsAnswer: RPCError(code: -32603, message: "internal error")
            case .storeOutOfReach: RPCError(code: 5001, message: "storage_unavailable", data: ["reason": "storage_unavailable"])
            // With the reason in its message only.
            case .olderStoreOutOfReach: RPCError(code: 5070, message: "storage_unavailable")
            case .ownerDidNotConfirm:
                RPCError(code: 4090, message: "It may already be queued there.", data: ["reason": "SESSION_OWNER_UNCONFIRMED"])
            case .notAttached: RPCError(code: 4001, message: "permission_denied", data: ["reason": "permission_denied"])
            case .queueFull: RPCError(code: 4001, message: "queue_full", data: ["reason": "queue_full"])
            case .aNewReason: RPCError(code: 4001, message: "something_new", data: ["reason": "something_new"])
            case .busy: RPCError(code: 4009, message: "session disconnect interrupt settling")
            case .notSaved: RPCError(code: 5070, message: "Session storage could not be written: the disk is full.")
            case .anotherNumber: RPCError(code: 5000, message: "not now")
            }
        }
    }

    /// The gateway's word about that one message.
    enum AboutThatOne: String, CaseIterable, Sendable {
        case wrongItself = "invalid_params", sentBefore = "admission_conflict"
        var error: any Error { RPCError(code: 4001, message: rawValue, data: ["reason": .string(rawValue)]) }
    }

    /// Sends "one", which ends in `error`, with "two" and "three" typed behind it.
    private func sendThree(newer: Bool, firstEndsIn error: any Error, taken: Bool) async throws -> (ChatSession, FlakyGateway) {
        let (c, g) = try await FlakyGateway.attachedChat(newer: newer)
        g.holds = "one"
        let one = await SendGateway.tap(c, "one")
        try await g.until("the first message") { g.isHolding }
        for words in ["two", "three"] { _ = await c.barSend(words) }
        try #require(c.queue.map(\.text) == ["two", "three"], "NOT TESTED: they don't wait behind it; \(g.soFar)")
        g.heldAnswerIs(error, taken: taken)
        _ = await one.value
        try await g.aMoment()
        return (c, g)
    }

    @Test(arguments: Unclear.allCases) func whatIsBehindStaysWhenItIsNotClear(_ end: Unclear) async throws {
        let (c, g) = try await sendThree(newer: end.newer, firstEndsIn: end.error, taken: end.taken)
        #expect(g.submits == ["one"], "\(end): the next one went by itself; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two", "three"], "\(end); \(g.soFar)")
        // The next reply's end sends it: the first one's own, or that of what the person sends next.
        let next = end.taken ? [] : ["four"]
        for words in next { _ = await c.barSend(words) }
        try await g.endReply()
        #expect(g.submits == ["one"] + next + ["two"], "\(end): the reply's end didn't send the next one; \(g.soFar)")
    }

    @Test(arguments: AboutThatOne.allCases) func whatIsBehindGoesWhenOnlyThatOneWasRefused(_ end: AboutThatOne) async throws {
        let (c, g) = try await sendThree(newer: true, firstEndsIn: end.error, taken: false)
        #expect(g.submits == ["one", "two"], "\(end); \(g.soFar)")
        #expect(c.queue.map(\.text) == ["three"], "\(end); \(g.soFar)")
    }

    /// Ends of a file's upload. `goes`: they're about that file, so what waits behind it goes.
    enum FileEnd: CaseIterable, Sendable {
        case tooBig, damaged, wrongItself, cannotBeRead, noTool, notAttached, stopping
        var newer: Bool { self == .wrongItself || self == .notAttached }
        var goes: Bool { [.tooBig, .damaged, .wrongItself, .cannotBeRead].contains(self) }
        var error: any Error {
            switch self {
            // The second file is the one this device can't read.
            case .tooBig, .cannotBeRead: RPCError(code: 4018, message: "file too large")
            case .damaged: RPCError(code: 4017, message: "data is not valid base64")
            case .wrongItself: RPCError(code: 4001, message: "invalid_params", data: ["reason": "invalid_params"])
            // The same number stands for a full disk there.
            case .noTool: RPCError(code: 5028, message: "pdftoppm not installed (poppler-utils package required)")
            case .notAttached: RPCError(code: 4001, message: "permission_denied", data: ["reason": "permission_denied"])
            case .stopping: RPCError(code: 5035, message: "backend is retiring; reconnect to continue")
            }
        }
    }

    /// A message that's only a file, or two of them, and nothing of it was taken.
    @Test(arguments: FileEnd.allCases) func whatIsBehindAFileGoesOnlyWhenItWasAboutThatFile(_ end: FileEnd) async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: end.newer)
        g.holds = "file.attach"
        c.stageSmall("a.txt")
        if end == .cannotBeRead {
            c.stageSmall("b.txt")
            try FileManager.default.removeItem(at: try #require(c.staged.last?.localURL, "NOT TESTED: no second file"))
        }
        let file = await SendGateway.tap(c, "")
        try await g.until("the upload") { g.isHolding }
        _ = await c.barSend("two")
        try #require(c.queue.map(\.text) == ["two"], "NOT TESTED: it doesn't wait behind the file; \(g.soFar)")
        g.heldCallFails(with: end.error)
        _ = await file.value
        try await g.aMoment()
        try #require(errors(c).count == (end == .cannotBeRead ? 2 : 1), "NOT TESTED: \(errors(c)); \(g.soFar)")
        #expect(g.submits == (end.goes ? ["two"] : []), "\(end); \(g.soFar)")
        #expect(c.queue.map(\.text) == (end.goes ? [] : ["two"]), "\(end); \(g.soFar)")
    }

    /// Words with a file. The gateway's disk is full, say, so the file isn't taken, and the words go without it. That they're refused
    /// for themselves then says nothing of the disk: the next one stays.
    @Test func whatIsBehindStaysWhenTheFileFailedAndThenTheWordsWereRefused() async throws {
        let (c, g) = try await FlakyGateway.attachedChat(newer: true)
        g.holds = "file.attach"
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { g.isHolding }
        _ = await c.barSend("two")
        try #require(c.queue.map(\.text) == ["two"], "NOT TESTED: it doesn't wait behind the first; \(g.soFar)")
        g.holds = "one"
        g.heldCallFails(with: RPCError(code: 5028, message: "No space left on device"))
        try await g.until("the words without the file") { g.isHolding }
        g.heldAnswerIs(AboutThatOne.wrongItself.error, taken: false)
        _ = await one.value
        try await g.aMoment()
        try #require(errors(c).count == 2, "NOT TESTED: \(errors(c)); \(g.soFar)")
        #expect(g.submits == ["one"], "the next one went by itself; \(g.soFar)")
        #expect(c.queue.map(\.text) == ["two"], "\(g.soFar)")
    }
}
