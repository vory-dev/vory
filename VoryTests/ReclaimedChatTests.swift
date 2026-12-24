import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A gateway that can let the chat go: calls under the old live id are refused then, and the next attach gives a new one.
@MainActor final class ReclaimingGateway {
    /// `queued`: the message says that it waited behind a reply.
    struct Call: Equatable { var method: String, session: String, said: String, queued = false }
    private static let watched: Set<String> = ["session.resume", "session.undo", "session.steer", "prompt.submit", "file.attach",
                                               "image.attach_bytes", "pdf.attach", "slash.exec", "session.mutate"]
    private(set) var calls: [Call] = []
    private(set) weak var chat: ChatSession?
    private var live = 1
    private var gone = false
    var holdsAttach = false
    /// How many attaches ended while they were held, as whoever asked had given up.
    private(set) var givenUp = 0
    var refusesAttach = false
    var refusal = "not now"
    /// The next attach is answered only when a test says so, whatever became of the one who asked.
    var holdsOneBack = false
    private var heldBack: CheckedContinuation<Void, Never>?
    func answerHeldBack() { heldBack?.resume(); heldBack = nil }
    /// How many messages it refuses, from the next one on, each as wrong itself.
    var refusesSubmits = 0
    var holdsSubmits = false
    /// The uploads that are answered only once a test takes them out, counted from 1.
    var heldUploads: Set<Int> = []
    /// Whether it has a turn to take back.
    var takesBack = true
    var messages: [JSONValue] = []
    /// What an attach's answer says beside the usual.
    var alsoSays: [String: JSONValue] = [:]

    /// The chat's live id is over. Without the notice that's a gateway that has restarted.
    func letGo() { gone = true }
    func forgetCalls() { calls = [] }

    func answer(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        guard Self.watched.contains(method) else { return .object([:]) }
        let session = params["session_id"]?.stringValue ?? ""
        let said = params["text"]?.stringValue ?? params["name"]?.stringValue ?? params["filename"]?.stringValue ?? params["command"]?.stringValue ?? ""
        calls.append(Call(method: method, session: session, said: said, queued: params["queued"]?.boolValue == true))
        if method == "session.resume" {
            if holdsOneBack {
                holdsOneBack = false
                await withCheckedContinuation { heldBack = $0 }
                return .object(["session_id": .string("rt-late"), "stored_session_id": .string(session), "running": .bool(false), "messages": .array([])])
            }
            while holdsAttach {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { givenUp += 1; throw error }
            }
            if refusesAttach { throw RPCError(code: 5000, message: refusal) }
            if gone { gone = false; live += 1 }
            let says: [String: JSONValue] = ["session_id": .string("rt\(live)"), "stored_session_id": .string(session),
                                             "running": .bool(false), "messages": .array(messages)]
            return .object(says.merging(alsoSays) { $1 })
        }
        if method == "prompt.submit" {
            while holdsSubmits { try await Task.sleep(for: .milliseconds(5)) }
            if refusesSubmits > 0 { refusesSubmits -= 1; throw RPCError(code: 4001, message: "not now", data: ["reason": "invalid_params"]) }
        }
        guard !gone, session == "rt\(live)" else { throw RPCError(code: 4006, message: "unknown session") }
        switch method {
        case "file.attach", "image.attach_bytes", "pdf.attach":
            let n = uploads.count
            while heldUploads.contains(n) { try await Task.sleep(for: .milliseconds(5)) }
            return .object(method == "file.attach" ? ["ref_text": .string("[\(said)]")] : ["path": .string("/kept/\(said)"), "mime": .string("image/png")])
        case "session.undo":
            guard takesBack else { return .object(["removed": .number(0)]) }
            messages.removeLast(min(2, messages.count))
            return .object(["removed": .number(2)])
        case "session.mutate":
            messages.removeLast(min(2, messages.count))
            return .object(["rewound_count": .number(2)])
        case "slash.exec": return .object(["output": .string("all well")])
        default: return .object(["status": .string(method == "session.steer" ? "queued" : "streaming")])
        }
    }

    var wire: [String] { calls.map(\.method) }
    var attaches: Int { wire.filter { $0 == "session.resume" }.count }
    var submits: [Call] { calls.filter { $0.method == "prompt.submit" } }
    var uploads: [Call] { calls.filter { ["file.attach", "image.attach_bytes", "pdf.attach"].contains($0.method) } }

    /// The gateway's calls with the session each went to, and what the chat shows.
    var soFar: String {
        let went = calls.map { "\($0.method)\($0.said.isEmpty ? "" : " “\($0.said)”") to \($0.session)" }
        return "the calls so far: \(went.isEmpty ? "none" : went.joined(separator: ", ")); the queue: \(chat?.queue.map(\.text) ?? []); "
            + "the live id: \(chat?.runtimeID ?? "none"); the banner: \(chat?.banner ?? "none")"
    }

    /// A chat attached under rt1, with `messages` as its history.
    static func attachedChat(_ messages: [JSONValue] = []) async throws -> (ChatSession, ReclaimingGateway) {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let c = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: "reclaimed-" + UUID().uuidString, title: nil)
        let gateway = ReclaimingGateway()
        gateway.messages = messages
        gateway.chat = c
        c.gatewayStandIn = { try await gateway.answer($0, $1) }
        c.beginResume()
        await c.awaitResume()
        try #require(c.runtimeID == "rt1", "never attached")
        gateway.forgetCalls()
        return (c, gateway)
    }

    /// Now it lets the chat go, and says so.
    func letsGo(_ c: ChatSession) {
        letGo()
        c.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: c.runtimeID, payload: .object(["reason": .string("idle")])))
    }

    static func reclaimedChat(_ messages: [JSONValue] = []) async throws -> (ChatSession, ReclaimingGateway) {
        let (c, gateway) = try await attachedChat(messages)
        gateway.letsGo(c)
        try #require(c.banner?.contains("reclaimed this session") == true, "never let go")
        return (c, gateway)
    }

    /// Something a test waits for.
    @MainActor final class Flag { var up = false }

    /// The reply that runs ends in an error, with no other end after it.
    static func failReply(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "error", sessionID: c.runtimeID, payload: .object(["message": .string("no agent")])))
    }

    static func endReply(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
    }

    /// Waits up to 5 s for `done`. When that runs out it says what went out instead.
    func until(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), "never came: \(what); \(soFar)", sourceLocation: sourceLocation)
    }

    static let history: [JSONValue] = [
        ["role": "user", "text": "Clear the old logs"], ["role": "assistant", "text": "Done."],
        ["role": "user", "text": "Now the cache"], ["role": "assistant", "text": "Cleared."],
    ]

    /// A chat that was let go with its last message in the bar to be edited.
    static func editedChat() async throws -> (ChatSession, ReclaimingGateway, String) {
        let (c, gateway) = try await reclaimedChat(history)
        let last = try #require(c.lastResendableID, "nothing to edit")
        try #require(c.beginEdit(last))
        return (c, gateway, last)
    }

    /// The gateway restarts, and a reconnect attaches the chat under another live id.
    func movesOn(_ c: ChatSession, to id: String) async throws {
        letGo()
        await c.reattachAfterReconnect()
        try #require(c.runtimeID == id, "NOT TESTED: the live id stayed; \(soFar)")
    }
}

extension ChatSession {
    /// The old wire keeps a PDF, like a picture, in the live session it went to.
    func stagePDF() { stageAttachment(data: Data("a".utf8), name: "a.pdf", kind: .pdf) }

    /// The files of each message in the thread.
    var sentFiles: [[String]] {
        items.compactMap { if case .user(_, let attachments) = $0.kind { attachments.map(\.name) } else { nil } }
    }
}

/// A chat the gateway let go (`session.reclaimed`, #988): its live id is over. The banner promises that it goes on with the
/// next message, so that message attaches the chat first and goes under the new id, behind what waited already. When the
/// attach fails, nothing went, and words, files and an edit are back where they were.
@MainActor @Suite struct ReclaimedChatTests {
    typealias Gateway = ReclaimingGateway

    /// Time for a call to go out, if one does.
    private func aMoment() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private func stageFile(_ c: ChatSession) { c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file) }

    // MARK: A message

    @Test func theNextMessageAttachesFirst() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        #expect(await c.send("hello") == nil)
        #expect(gateway.wire == ["session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"], "sent under the id that's over")
        #expect(gateway.submits.map(\.said) == ["hello"])
        #expect(gateway.submits.first?.queued == false, "it waited behind no reply")
        #expect(c.isRunning && c.queue.isEmpty)
    }

    @Test func theBannerGoesOnceItIsAttached() async throws {
        let (c, _) = try await Gateway.reclaimedChat()
        _ = await c.send("hello")
        #expect(c.banner == nil)
    }

    /// Only a write attaches it: an idle chat the gateway has just let go isn't taken back by itself.
    @Test func nothingAttachesWhenItIsLetGo() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        try await aMoment()
        #expect(gateway.wire.isEmpty)
        #expect(c.banner != nil && !c.isRunning)
    }

    @Test func anOrdinaryMessageAttachesNothing() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        _ = await c.send("hello")
        #expect(gateway.wire == ["prompt.submit"])
    }

    /// The Watch and a reply from a notification look at the chat right after `send`. The message went under the new id, and
    /// it's the gateway's own refusal that stands there.
    @Test func aMessageTheGatewayRefusesIsKnownWhenSendReturns() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.refusesSubmits = 1
        _ = await c.send("hello")
        #expect(gateway.submits.map(\.session) == ["rt2"], "\(gateway.soFar)")
        #expect(!c.isRunning && c.queue.isEmpty)
        guard case .error(let why)? = c.items.last?.kind else { Issue.record("nothing says it wasn't taken: \(gateway.soFar)"); return }
        #expect(why.contains("not now"), "\(why)")
    }

    // MARK: What waited

    @Test func whatWaitedGoesBeforeTheNewMessage() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["older"])
        _ = await c.send("newer")
        #expect(gateway.submits.map(\.said) == ["older"], "\(gateway.soFar)")
        #expect(c.queue.map(\.text) == ["newer"])
        Gateway.endReply(c)
        try await gateway.until("the newer message") { gateway.submits.count == 2 }
        #expect(gateway.submits.map(\.said) == ["older", "newer"])
        #expect(gateway.submits.allSatisfy { $0.session == "rt2" })
    }

    /// A chat with these waiting behind a reply that was cut as the gateway let the chat go.
    private func reclaimedChat(waiting: [String]) async throws -> (ChatSession, Gateway) {
        let (c, gateway) = try await Gateway.attachedChat()
        c.isRunning = true
        c.queue = waiting.map { QueuedMessage(text: $0) }
        gateway.letsGo(c)
        return (c, gateway)
    }

    /// No reply runs then whose end would send the new one.
    @Test func theNewMessageGoesWhenWhatWaitedIsRefused() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["older"])
        gateway.refusesSubmits = 1
        #expect(await c.send("newer") == nil)
        #expect(gateway.submits.map(\.said) == ["older", "newer"], "\(gateway.soFar)")
        #expect(c.queue.isEmpty, "stuck behind no reply")
        #expect(c.isRunning)
    }

    @Test func theOrderStaysWhenTheFirstIsRefused() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["oldest", "older"])
        gateway.refusesSubmits = 1
        _ = await c.send("newer")
        #expect(gateway.submits.map(\.said) == ["oldest", "older"], "\(gateway.soFar)")
        #expect(c.queue.map(\.text) == ["newer"])
        Gateway.endReply(c)
        try await gateway.until("the newer message") { gateway.submits.count == 3 }
        #expect(gateway.submits.last?.said == "newer")
    }

    /// The Watch takes the last row for the end of the message it sent.
    @Test func sendReturnsOnceItsOwnMessageWasAnswered() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["older"])
        gateway.refusesSubmits = 2
        _ = await c.send("newer")
        #expect(gateway.submits.map(\.said) == ["older", "newer"], "\(gateway.soFar)")
        #expect(!c.isRunning && c.queue.isEmpty)
        let said = c.items.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }
        #expect(said == ["older", "newer"])
        guard case .error? = c.items.last?.kind else { Issue.record("nothing says it wasn't taken: \(gateway.soFar)"); return }
    }

    /// Both are on screen while they wait, and in their order. The second is only held for the attach: once the first one's
    /// reply runs, it waits for that one's end like any other.
    @Test func twoMessagesMeanwhileAttachItOnce() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let one = Task { await c.send("one") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let two = Task { await c.send("two") }
        try await gateway.until("both on screen") { c.queue.map(\.text) == ["one", "two"] }
        gateway.holdsAttach = false
        _ = await one.value
        _ = await two.value
        #expect(gateway.attaches == 1)
        #expect(gateway.submits.map(\.said) == ["one"])
        Gateway.endReply(c)
        try await gateway.until("the second message") { gateway.submits.count == 2 }
        #expect(gateway.submits.map(\.said) == ["one", "two"])
        #expect(gateway.submits.map(\.queued) == [false, true], "the second one doesn't say that it waited")
        #expect(c.queue.isEmpty)
    }

    @Test func aMessageDeletedWhileItAttachesIsNotSent() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let one = Task { await c.send("one") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        for q in c.queue { c.removeQueued(q.id) }
        gateway.holdsAttach = false
        #expect(await one.value == nil)
        try await aMoment()
        #expect(gateway.submits.isEmpty)
    }

    // MARK: The gateway's own waiting message

    /// The gateway names one waiting message of its own; those written here aren't in its answer.
    @Test func theGatewaysOwnWaitingMessageDropsNoneOfOurs() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        c.queue = [QueuedMessage(text: "older")]
        gateway.alsoSays = ["running": .bool(true), "queued": .object(["user": .string("theirs")])]
        _ = await c.send("newer")
        #expect(c.queue.map(\.text) == ["theirs", "older", "newer"], "\(gateway.soFar)")
        #expect(gateway.submits.isEmpty, "sent into a running reply")
    }

    /// The same when a chat that was never let go is read again behind a running reply.
    @Test func readAgainTheGatewaysOwnWaitingMessageDropsNoneOfOurs() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.isRunning = true
        c.queue = [QueuedMessage(text: "older")]
        gateway.alsoSays = ["running": .bool(true), "queued": .object(["user": .string("theirs")])]
        try await c.resume()
        #expect(c.queue.map(\.text) == ["theirs", "older"])
        #expect(gateway.submits.isEmpty)
    }

    /// Read again later, the chat no longer names it. With its words at the thread's end the bot has it, and it would go a
    /// second time. Without them a restarted gateway may have lost it, and they'd be nowhere.
    @Test(arguments: [true, false]) func theGatewaysOwnWaitingMessageGoesOnceTheThreadHasIt(inTheThread: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        c.isRunning = true
        gateway.alsoSays = ["running": .bool(true), "queued": .object(["user": .string("theirs")])]
        try await c.resume()
        try #require(c.queue.map(\.text) == ["theirs"], "NOT TESTED: it never waited")
        gateway.alsoSays = ["running": .bool(true)]
        if inTheThread { gateway.messages.append(["role": "user", "text": "theirs"]) }
        try await c.resume()
        #expect(c.queue.map(\.text) == (inTheThread ? [] : ["theirs"]))
    }

    /// Behind a running reply, with `words` as the gateway's own waiting message.
    private func chatWithTheirs(_ words: String) async throws -> (ChatSession, Gateway) {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        c.isRunning = true
        gateway.alsoSays = ["running": .bool(true), "queued": .object(["user": .string(words)])]
        try await c.resume()
        try #require(c.queue.map(\.text) == [words], "NOT TESTED: it never waited")
        gateway.alsoSays = ["running": .bool(true)]
        return (c, gateway)
    }

    /// Two messages ran before the chat is read again, so its words aren't the last ones by then.
    @Test func theGatewaysOwnWaitingMessageGoesWhenAnotherCameAfterIt() async throws {
        let (c, gateway) = try await chatWithTheirs("theirs")
        gateway.messages += [["role": "user", "text": "theirs"], ["role": "assistant", "text": "Yes."], ["role": "user", "text": "And now?"]]
        try await c.resume()
        #expect(c.queue.isEmpty, "it would go a second time: \(gateway.soFar)")
    }

    /// The person had said the same just before. That one says nothing about the one that waits.
    @Test func theGatewaysOwnWaitingMessageStaysWhenOnlyAnOlderOneSaysTheSame() async throws {
        let (c, gateway) = try await chatWithTheirs("Now the cache")
        try await c.resume()
        #expect(c.queue.map(\.text) == ["Now the cache"], "nobody sends it any more: \(gateway.soFar)")
    }

    /// The gateway shortened the chat as it took the message up: nothing in it is where it was. Its last message counts.
    @Test func theGatewaysOwnWaitingMessageGoesInAShortenedThreadThatEndsWithIt() async throws {
        let (c, gateway) = try await chatWithTheirs("theirs")
        gateway.messages = [["role": "assistant", "text": "What came before, in short."], ["role": "user", "text": "theirs"]]
        try await c.resume()
        #expect(c.queue.isEmpty, "it would go a second time: \(gateway.soFar)")
    }

    /// Shortened, the thread ends with the words that wait. The message before it said the same, so they can be that one's.
    @Test func theGatewaysOwnWaitingMessageStaysInAShortenedThreadThatEndsWithTheOneBeforeIt() async throws {
        let (c, gateway) = try await chatWithTheirs("Now the cache")
        gateway.messages = [["role": "assistant", "text": "What came before, in short."], ["role": "user", "text": "Now the cache"]]
        try await c.resume()
        #expect(c.queue.map(\.text) == ["Now the cache"], "nobody sends it any more: \(gateway.soFar)")
    }

    /// Shortened, the thread has another message in the place of the one that stood last. That one tells nothing about what's
    /// new, so the waiting message stays.
    @Test func theGatewaysOwnWaitingMessageStaysWhenNobodyCanTellWhatIsNew() async throws {
        let (c, gateway) = try await chatWithTheirs("theirs")
        gateway.messages = [
            ["role": "assistant", "text": "What came before, in short."], ["role": "assistant", "text": "And the rest of it."],
            ["role": "user", "text": "Start over"], ["role": "user", "text": "theirs"], ["role": "assistant", "text": "Yes."],
            ["role": "user", "text": "And now?"],
        ]
        try await c.resume()
        #expect(c.queue.map(\.text) == ["theirs"], "\(gateway.soFar)")
    }

    // MARK: Let go again while it attaches

    /// It comes while the rows of the attach's answer are made, so it's about the new id.
    @Test func aChatLetGoAgainMeanwhileIsAttachedOnceMore() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        let sent = Task { await c.send("hello") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        await gate.begun(1)
        gateway.letsGo(c)
        await gate.release(0)
        await gate.release(1)
        #expect(await sent.value == nil)
        #expect(gateway.wire == ["session.resume", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt3"], "sent under the id that's over")
        #expect(c.banner == nil && c.queue.isEmpty)
    }

    @Test func aChatLetGoTwiceMeanwhileGivesTheWordsBack() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        let sent = Task { await c.send("hello") }
        for n in 0..<2 {
            try await gateway.until("attach \(n + 1)") { gateway.attaches == n + 1 }
            await gate.begun(n + 1)
            gateway.letsGo(c)
            await gate.release(n)
        }
        guard case .notSent? = await sent.value else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(gateway.wire == ["session.resume", "session.resume"])
        #expect(c.queue.isEmpty && c.items.isEmpty)
        #expect(c.banner?.contains("reclaimed this session") == true, "nothing says that it's gone again")
    }

    /// The old turn is taken back, and the chat goes while it's read again: the edit still goes under an id that lives.
    @Test func anEditIsNotSentUnderAnIDThatWentMeanwhile() async throws {
        let (c, gateway, _) = try await Gateway.editedChat()
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        await gate.release(0)
        await gate.release(2)
        let sent = Task { await c.resend("Edited") }
        try await gateway.until("the chat read again") { gateway.attaches == 2 }
        await gate.begun(2)
        gateway.letsGo(c)
        await gate.release(1)
        #expect(await sent.value == .sent)
        #expect(gateway.wire == ["session.resume", "session.undo", "session.resume", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt3"])
    }

    // MARK: Attached by something else

    @Test func aReconnectAfterItSendsWhatWaited() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["older"])
        c.cameOnScreen()
        await c.reattachAfterReconnect()
        try await gateway.until("the older message") { !gateway.submits.isEmpty }
        #expect(gateway.submits.map(\.session) == ["rt2"])
        #expect(c.banner == nil)
    }

    /// A Steer is on its way as the gateway lets the chat go: its words wait, and aren't sent under the old id.
    @Test func aSteerThatFailsWithItWaitsForTheNextMessage() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.isRunning = true
        let later = QueuedMessage(text: "later")
        c.queue = [later]
        c.gatewayStandIn = { method, params in
            if method == "session.steer" { gateway.letsGo(c) }
            return try await gateway.answer(method, params)
        }
        _ = await c.steerQueued(later.id)
        try await aMoment()
        #expect(gateway.submits.isEmpty, "\(gateway.soFar)")
        #expect(c.queue.map(\.text) == ["later"])
    }

    // MARK: The attach fails

    @Test func aFailedAttachSendsNothing() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.refusesAttach = true
        guard case .notSent(let why)? = await c.send("hello") else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(why.contains("not now"), "\(why)")
        #expect(gateway.wire == ["session.resume"])
        #expect(c.items.isEmpty && c.queue.isEmpty && !c.isRunning)
        // The next one tries again.
        gateway.refusesAttach = false
        #expect(await c.send("hello") == nil)
        #expect(gateway.submits.map(\.session) == ["rt2"])
    }

    @Test func aFailedAttachLosesNeitherTheWordsNorWhatWasTypedSince() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        defer { ComposerDrafts.save("", for: c) }
        c.cameOnScreen()
        gateway.refusesAttach = true
        #expect(await !c.sendFromBar(UnsentWords("hello")), "\(gateway.soFar)")
        #expect(c.banner?.hasPrefix("Your message wasn't sent. ") == true, "nothing says why")
        #expect(c.takeUnsent(into: "typed since", quote: "", comingUp: false).words == "hello\n\ntyped since")
        // The words why go with the next one that's attached.
        gateway.refusesAttach = false
        _ = await c.send("hello")
        #expect(c.banner == nil)
    }

    @Test func twoMessagesAndAFailedAttachComeBackInTheirOrder() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        defer { ComposerDrafts.save("", for: c) }
        c.cameOnScreen()
        gateway.holdsAttach = true
        gateway.refusesAttach = true
        let one = Task { await c.sendFromBar(UnsentWords("one")) }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let two = Task { await c.sendFromBar(UnsentWords("two")) }
        try await gateway.until("both in the queue") { c.queue.map(\.text) == ["one", "two"] }
        gateway.holdsAttach = false
        #expect(await !one.value)
        #expect(await !two.value)
        #expect(gateway.wire == ["session.resume"])
        #expect(c.queue.isEmpty && c.items.isEmpty)
        #expect(c.takeUnsent(into: "typed since", quote: "", comingUp: false).words == "one\n\ntwo\n\ntyped since")
    }

    /// With the page gone only the draft has them: in the order they were sent too, before what was typed since. Also when they
    /// waited for a chat that was still opening.
    @Test(arguments: [false, true]) func withThePageGoneTheDraftHasThemInTheirOrder(opening: Bool) async throws {
        let (c, gateway) = try await (opening ? Gateway.attachedChat() : Gateway.reclaimedChat())
        defer { ComposerDrafts.save("", for: c) }
        gateway.holdsAttach = true
        gateway.refusesAttach = true
        if opening { c.beginResume() }
        let one = Task { await c.sendFromBar(UnsentWords("one", quote: "Which?")) }
        try await gateway.until("the attach") { gateway.attaches == 1 && c.sendsBegun == 1 }
        let two = Task { await c.sendFromBar(UnsentWords("two")) }
        try await gateway.until("the second one") { c.sendsBegun == 2 && (opening || c.queue.count == 2) }
        let three = Task { await c.sendFromBar(UnsentWords("three")) }
        try await gateway.until("the third one") { c.sendsBegun == 3 && (opening || c.queue.count == 3) }
        ComposerDrafts.save("typed since", for: c)
        gateway.holdsAttach = false
        #expect(await !one.value)
        #expect(await !two.value)
        #expect(await !three.value)
        #expect(gateway.submits.isEmpty && c.queue.isEmpty && c.unsent.isEmpty, "\(gateway.soFar)")
        #expect(ComposerDrafts.load(for: c) == "> Which?\n\none\n\ntwo\n\nthree\n\ntyped since")
    }

    /// Said whoever asked: a message from the Watch has no bar of its own here.
    @Test func aChatTheGatewayNoLongerHasSaysSoWhoeverAsked() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.refusesAttach = true
        gateway.refusal = "session not found"
        #expect(await c.send("hello") == .notSent(ChatSession.goneBanner), "\(gateway.soFar)")
        #expect(c.banner == ChatSession.goneBanner)
    }

    /// The person made something else of it while it waited: it stays in the queue, and the line above the box says why.
    @Test func aMessageEditedMeanwhileStaysAndTheLineSaysWhy() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        gateway.refusesAttach = true
        let one = Task { await c.send("one") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        c.updateQueued(try #require(c.queue.first?.id), text: "one and a half")
        gateway.holdsAttach = false
        #expect(await one.value == nil, "the old words came back as well")
        #expect(c.queue.map(\.text) == ["one and a half"])
        #expect(c.banner?.contains("not now") == true, "\(c.banner ?? "no banner")")
        gateway.refusesAttach = false
        await c.reattachAfterReconnect()
        try await gateway.until("the edited message") { !gateway.submits.isEmpty }
        #expect(gateway.submits.map(\.said) == ["one and a half"])
        #expect(c.banner == nil)
    }

    // MARK: Files

    @Test func itIsAttachedBeforeAFileIsUploaded() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        stageFile(c)
        _ = await c.barSend("here it is")
        #expect(gateway.wire == ["session.resume", "file.attach", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.uploads.map(\.session) == ["rt2"])
        #expect(gateway.submits.map(\.said) == ["here it is\n[a.txt]"])
        #expect(c.staged.isEmpty)
    }

    @Test func aFailedAttachKeepsTheFile() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        stageFile(c)
        gateway.refusesAttach = true
        guard case .notSent? = await c.barSend("here it is") else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(gateway.uploads.isEmpty)
        #expect(c.stagedForNext.map(\.name) == ["a.txt"], "the file isn't the next message's")
        gateway.refusesAttach = false
        _ = await c.barSend("here it is")
        #expect(gateway.uploads.map(\.session) == ["rt2"])
        #expect(gateway.submits.map(\.said) == ["here it is\n[a.txt]"])
        #expect(c.sentFiles == [["a.txt"]])
    }

    @Test func aSecondTapWhileItAttachesSendsTheFileOnce() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        stageFile(c)
        gateway.holdsAttach = true
        let first = Task { await c.barSend("here it is") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let second = Gateway.Flag()
        Task { _ = await c.barSend(""); second.up = true }
        try await gateway.until("the second tap's end") { second.up }
        gateway.holdsAttach = false
        _ = await first.value
        #expect(gateway.uploads.count == 1 && gateway.submits.count == 1, "\(gateway.soFar)")
        #expect(c.queue.isEmpty, "an empty message waits")
    }

    @Test func aFileGoesWithItsOwnMessageAndNotWithWhatWaited() async throws {
        let (c, gateway) = try await reclaimedChat(waiting: ["older"])
        stageFile(c)
        _ = await c.barSend("with the file")
        #expect(gateway.submits.map(\.said) == ["older"], "\(gateway.soFar)")
        #expect(gateway.uploads.isEmpty, "the older message took the file")
        Gateway.endReply(c)
        try await gateway.until("the message with the file") { gateway.submits.count == 2 }
        #expect(gateway.submits.last?.said == "with the file\n[a.txt]")
    }

    /// A picture or PDF waits in the live session it went to. The chat has another by the time it is up there.
    @Test func aFileGoesUpAgainWhenTheLiveIDChangedMeanwhile() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.stagePDF()
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        try await gateway.movesOn(c, to: "rt2")
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        #expect(gateway.uploads.map(\.session) == ["rt1", "rt2"], "it went without its file: \(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
        #expect(c.sentFiles == [["a.pdf"]])
        #expect(c.staged.isEmpty)
    }

    // MARK: An edit sent again

    @Test func anEditSentAgainAttachesFirst() async throws {
        let (c, gateway, _) = try await Gateway.editedChat()
        #expect(await c.resend("Now the cache, but keep today's") == .sent)
        #expect(gateway.wire == ["session.resume", "session.undo", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.calls.last?.session == "rt2")
        #expect(c.banner == nil && c.editingID == nil)
    }

    @Test func aFailedAttachKeepsTheEdit() async throws {
        let (c, gateway, last) = try await Gateway.editedChat()
        gateway.refusesAttach = true
        guard case .failed(let why) = await c.resend("Edited") else { Issue.record("not the attach's failure: \(gateway.soFar)"); return }
        #expect(why.contains("not now"), "\(why)")
        #expect(gateway.wire == ["session.resume"], "taken back all the same")
        #expect(c.editingID == last && !c.resending)
    }

    /// It takes the place of the message they wait behind. After them, it wouldn't be the chat's last any more.
    @Test func anEditGoesBeforeWhatWaited() async throws {
        let (c, gateway, _) = try await Gateway.editedChat()
        c.queue = [QueuedMessage(text: "older")]
        #expect(await c.resend("Edited") == .sent)
        #expect(gateway.submits.map(\.said) == ["Edited"], "\(gateway.soFar)")
        #expect(c.queue.map(\.text) == ["older"])
        Gateway.endReply(c)
        try await gateway.until("what waited") { gateway.submits.count == 2 }
        #expect(gateway.submits.last == Gateway.Call(method: "prompt.submit", session: "rt2", said: "older", queued: true))
    }

    // MARK: Commands

    @Test func aCommandAttachesFirst() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        #expect(await c.send("/status") == nil)
        #expect(gateway.wire == ["session.resume", "slash.exec"], "\(gateway.soFar)")
        #expect(gateway.calls.last?.session == "rt2")
    }

    @Test func aFailedAttachGivesTheCommandBack() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.refusesAttach = true
        guard case .notSent? = await c.send("/status") else { Issue.record("the command is gone: \(gateway.soFar)"); return }
        #expect(gateway.wire == ["session.resume"])
    }

    @Test func theAppsOwnCommandsNeedNoAttach() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        _ = await c.send("/help")
        _ = await c.send("/approve")
        #expect(gateway.wire.isEmpty, "\(gateway.soFar)")
    }

    // MARK: A chat closed or deleted

    enum Way: CaseIterable, Sendable { case opening, afterAFailedOpening, trigger, reconnect, gap }

    @Test(arguments: Way.allCases) func aClosedChatStartsNoAttach(way: Way) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.cameOnScreen()
        if way == .afterAFailedOpening {
            gateway.refusesAttach = true
            c.beginResume()
            await c.awaitResume()
            try #require(c.resumeError != nil, "NOT TESTED: the opening didn't fail")
        }
        let before = gateway.attaches
        await c.close()
        switch way {
        case .opening: c.beginResume()
        case .afterAFailedOpening: c.retryFailedAttach()
        case .trigger: c.reattachNow()
        case .reconnect: await c.reattachAfterReconnect()
        case .gap: c.noteReplayGap()
        }
        try await aMoment()
        #expect(gateway.attaches == before, "\(way): attached a closed chat; \(gateway.soFar)")
    }
}
