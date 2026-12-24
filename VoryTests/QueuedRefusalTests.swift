import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// #811: a Steer the running reply didn't take (the old wire's "rejected", the session authority's `stale_generation`,
/// read by its reason) puts the message back where it was, with a note on its row while the reply runs, and answers the
/// words for VoiceOver. The note goes once no reply runs. The queue goes on as it always has: at a turn's message.complete,
/// and when a refusal lands after the reply ended; never on a session.info.
@MainActor @Suite struct QueuedRefusalTests {
    static let note = "Couldn't steer. It's still queued."

    private func runtime(authority: Bool) throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        var payload: [String: JSONValue] = ["change_events": true, "heartbeat": true]
        if authority { payload["session_authority"] = true }
        rt.handle(batch: [GatewayEvent(type: "gateway.ready", sessionID: "", payload: .object(payload))])
        return rt
    }

    /// The calls a chat made, by method, with their params.
    final class Calls {
        var sent: [(method: String, params: [String: JSONValue])] = []
        var submitted: [String] { sent.filter { $0.method == "prompt.submit" }.compactMap { $0.params["text"]?.stringValue } }
        var steers: Int { sent.filter { $0.method == "session.steer" }.count }
    }

    /// A chat whose calls are recorded; `answer` says what each call gets back.
    private func chat(authority: Bool,
                      answer: @escaping @MainActor (String, [String: JSONValue]) throws -> JSONValue = { _, _ in .object([:]) }) throws -> (ChatSession, Calls) {
        let calls = Calls()
        let c = ChatSession(runtime: try runtime(authority: authority), storedID: "s1", title: nil)
        c.gatewayStandIn = { method, params in
            calls.sent.append((method, params))
            return try answer(method, params)
        }
        return (c, calls)
    }

    /// The session authority's session.info: the running state and the generation.
    private func info(_ c: ChatSession, generation: Int, running: Bool) {
        c.handle(event: GatewayEvent(type: "session.info", sessionID: c.runtimeID, payload: [
            "stored_session_id": "s1", "pending": [], "running": .bool(running), "authority_epoch": 1,
            "desktop_protocol": "hermes-gateway-v1", "execution_generation": .number(Double(generation)), "revision": 1]))
    }

    private func start(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
    }

    private func complete(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
    }

    /// This chat's own turn, sent and begun: its prompt.submit, then its message.start.
    private func ownTurn(_ c: ChatSession, _ text: String = "t1") async {
        _ = await c.send(text)
        start(c)
    }

    /// The queue's own send (a task) has its moment, as it has between two frames on a socket.
    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    private func steerRows(_ c: ChatSession) -> Int { c.items.filter { if case .steer = $0.kind { true } else { false } }.count }

    // MARK: Each wire's refusal

    /// The old wire: the gateway's "rejected" while the reply still runs here. The message goes back where it was with the
    /// note, the words are answered for VoiceOver, nothing is sent, and there's no banner or steer row.
    @Test func theOldWiresRejectedSteerKeepsTheMessageWithItsNote() async throws {
        let (c, calls) = try chat(authority: false) { method, _ in
            method == "session.steer" ? ["status": "rejected"] : .object([:])
        }
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "a"), QueuedMessage(text: "b")]
        let words = await c.steerQueued(c.queue[1].id)
        await settle()
        #expect(words == Self.note)
        #expect(c.queue.map(\.text) == ["a", "b"])
        #expect(c.queue[1].note == Self.note)
        #expect(c.queue[0].note == nil)
        #expect(calls.submitted == ["t1"])
        #expect(c.banner == nil)
        #expect(steerRows(c) == 0)
    }

    /// The session authority: its `stale_generation`, read by the error's reason, so a message worded otherwise is still
    /// the row's note, not the banner.
    @Test func theAuthoritysStaleGenerationKeepsTheMessageWithItsNote() async throws {
        let (c, calls) = try chat(authority: true) { method, _ in
            if method == "session.steer" {
                throw RPCError(code: 4001, message: "the execution has moved on", data: ["reason": "stale_generation"])
            }
            return .object([:])
        }
        info(c, generation: 7, running: true)
        c.queue = [QueuedMessage(text: "a")]
        let words = await c.steerQueued(c.queue[0].id)
        await settle()
        #expect(words == Self.note)
        #expect(c.queue.map(\.text) == ["a"])
        #expect(c.queue[0].note == Self.note)
        #expect(calls.submitted.isEmpty)
        #expect(c.banner == nil)
    }

    /// The session authority with no generation heard yet: the client's own stale refusal, before any call, does the same.
    @Test func aStaleRefusalHereKeepsTheMessageWithItsNote() async throws {
        let (c, calls) = try chat(authority: true)
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "a")]
        let words = await c.steerQueued(c.queue[0].id)
        await settle()
        #expect(words == Self.note)
        #expect(calls.steers == 0)
        #expect(calls.submitted == ["t1"])
        #expect(c.queue.map(\.text) == ["a"])
        #expect(c.queue[0].note == Self.note)
        #expect(c.banner == nil)
    }

    /// The session authority's "rejected" that no agent saw (`delivered: false`): the same.
    @Test func theAuthoritysUndeliveredRejectionKeepsTheMessageWithItsNote() async throws {
        let (c, calls) = try chat(authority: true) { method, _ in
            method == "session.steer" ? ["status": "rejected", "delivered": false, "execution_generation": 7] : .object([:])
        }
        info(c, generation: 7, running: true)
        c.queue = [QueuedMessage(text: "a")]
        let words = await c.steerQueued(c.queue[0].id)
        #expect(words == Self.note)
        #expect(c.queue[0].note == Self.note)
        #expect(calls.submitted.isEmpty)
    }

    /// The composer's Steer reads the reason too: its words go as the next message (queued behind the reply), with no
    /// banner.
    @Test func theComposersSteerReadsTheReasonToo() async throws {
        let (c, _) = try chat(authority: true) { method, _ in
            if method == "session.steer" {
                throw RPCError(code: 4001, message: "the execution has moved on", data: ["reason": "stale_generation"])
            }
            return .object([:])
        }
        info(c, generation: 7, running: true)
        let back = await c.steer("x")
        #expect(back == nil)
        #expect(c.banner == nil)
        #expect(c.queue.map(\.text) == ["x"])
    }

    /// The reproduction, on each wire: the reply has ended on the gateway, but its end never reached this chat, which still
    /// shows it running. Each Steer is refused (the old wire's "rejected", the authority's `stale_generation`); each time
    /// the note is answered (for VoiceOver) and shows, the message stays queued, and nothing is sent.
    @Test func aLostEndLeavesTheMessageQueuedWithItsNote() async throws {
        for authority in [false, true] {
            let (c, calls) = try chat(authority: authority) { method, _ in
                guard method == "session.steer" else { return .object([:]) }
                if authority { throw RPCError(code: 4001, message: "stale_generation", data: ["reason": "stale_generation"]) }
                return ["status": "rejected"]
            }
            await ownTurn(c)
            if authority { info(c, generation: 7, running: true) }
            _ = await c.send("a")
            #expect(c.queue.map(\.text) == ["a"])
            for tap in 1...3 {
                let words = await c.steerQueued(c.queue[0].id)
                await settle()
                #expect(words == Self.note, "tap \(tap), authority \(authority)")
                #expect(c.queue.map(\.text) == ["a"], "tap \(tap), authority \(authority)")
                #expect(c.queue[0].note == Self.note, "tap \(tap), authority \(authority)")
            }
            #expect(calls.submitted == ["t1"], "authority \(authority)")
            #expect(calls.steers == 3, "authority \(authority)")
            #expect(c.isRunning, "authority \(authority)")
        }
    }

    // MARK: Then the reply ends

    /// The old wire: a refused Steer, then the reply's message.complete: the note goes and the message is sent once; its
    /// own turn's end sends nothing more.
    @Test func aRefusedSteerThenTheNextCompleteSendsItOnce() async throws {
        let (c, calls) = try chat(authority: false) { method, _ in
            method == "session.steer" ? ["status": "rejected"] : .object([:])
        }
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "a")]
        await c.steerQueued(c.queue[0].id)
        #expect(c.queue[0].note == Self.note)
        complete(c)
        await settle()
        #expect(calls.submitted == ["t1", "a"])
        #expect(c.queue.isEmpty)
        start(c)
        complete(c)
        await settle()
        #expect(calls.submitted == ["t1", "a"])
    }

    /// The session authority: the same, through the gateway's `stale_generation`.
    @Test func aStaleRefusalThenTheNextCompleteSendsItOnce() async throws {
        let (c, calls) = try chat(authority: true) { method, _ in
            if method == "session.steer" {
                throw RPCError(code: 4001, message: "stale_generation", data: ["reason": "stale_generation"])
            }
            return .object([:])
        }
        info(c, generation: 7, running: true)
        c.queue = [QueuedMessage(text: "a")]
        await c.steerQueued(c.queue[0].id)
        #expect(c.queue[0].note == Self.note)
        complete(c)
        await settle()
        #expect(calls.submitted == ["a"])
        #expect(c.queue.isEmpty)
        start(c)
        info(c, generation: 8, running: true)
        complete(c)
        await settle()
        #expect(calls.submitted == ["a"])
    }

    /// The old wire: a refused message behind another: the reply's end sends the other, and this one waits, its note gone;
    /// that turn's end sends it, once.
    @Test func aRefusedMessageBehindAnotherWaitsItsTurn() async throws {
        let (c, calls) = try chat(authority: false) { method, _ in
            method == "session.steer" ? ["status": "rejected"] : .object([:])
        }
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "a"), QueuedMessage(text: "b")]
        await c.steerQueued(c.queue[1].id)
        #expect(c.queue[1].note == Self.note)
        complete(c)
        await settle()
        #expect(calls.submitted == ["t1", "a"])
        #expect(c.queue.map(\.text) == ["b"])
        #expect(c.queue[0].note == nil)
        start(c)
        complete(c)
        await settle()
        #expect(calls.submitted == ["t1", "a", "b"])
        #expect(c.queue.isEmpty)
    }

    /// The note goes when no reply runs by any sign, a session.info's running false too; that sends nothing, as before.
    @Test func theNoteGoesWhenNoReplyRunsAndASessionInfoSendsNothing() async throws {
        let (c, calls) = try chat(authority: true) { method, _ in
            method == "session.steer" ? ["status": "rejected", "delivered": false, "execution_generation": 7] : .object([:])
        }
        info(c, generation: 7, running: true)
        c.queue = [QueuedMessage(text: "a")]
        await c.steerQueued(c.queue[0].id)
        #expect(c.queue[0].note == Self.note)
        info(c, generation: 7, running: false)
        await settle()
        #expect(c.queue.map(\.text) == ["a"])
        #expect(c.queue[0].note == nil)
        #expect(calls.submitted.isEmpty)
    }

    // MARK: The race with the reply's end

    /// 11. A refusal that lands after the reply's end: no note, and the message goes, once, as before. Behind another, the
    /// end has sent that one already, and this one waits for that one's reply to end, as every queued message does (#981).
    @Test func aRefusalAfterTheEndHasNoNote() async throws {
        let (c, calls) = try chat(authority: false)
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "late")]
        c.gatewayStandIn = { method, params in
            calls.sent.append((method, params))
            if method == "session.steer" { complete(c); return ["status": "rejected"] }
            return .object([:])
        }
        let words = await c.steerQueued(c.queue[0].id)
        await settle()
        #expect(words == nil)
        #expect(calls.submitted == ["t1", "late"])
        #expect(c.queue.isEmpty)

        let (d, dCalls) = try chat(authority: false)
        await ownTurn(d)
        d.queue = [QueuedMessage(text: "a"), QueuedMessage(text: "b")]
        d.gatewayStandIn = { method, params in
            dCalls.sent.append((method, params))
            if method == "session.steer" { complete(d); return ["status": "rejected"] }
            return .object([:])
        }
        let dWords = await d.steerQueued(d.queue[1].id)
        await settle()
        #expect(dWords == nil)
        #expect(dCalls.submitted == ["t1", "a"])
        #expect(d.queue.map(\.text) == ["b"])
        #expect(d.queue.first?.note == nil)
        start(d)
        complete(d)
        await settle()
        #expect(dCalls.submitted == ["t1", "a", "b"])
        #expect(d.queue.isEmpty)
    }

    // MARK: The row

    /// 4. A message whose Steer was refused once, steered again and taken: it leaves the queue with its note, and a
    /// steer row comes.
    @Test func aRefusedMessageSteeredAgainAndTakenLeavesWithItsNote() async throws {
        let (c, calls) = try chat(authority: false) { method, _ in
            method == "session.steer" ? ["status": "queued"] : .object([:])
        }
        await ownTurn(c)
        var refused = QueuedMessage(text: "a")
        refused.note = Self.note
        c.queue = [refused]
        let words = await c.steerQueued(c.queue[0].id)
        #expect(words == nil)
        #expect(calls.steers == 1)
        #expect(c.queue.isEmpty)
        #expect(steerRows(c) == 1)
        #expect(calls.submitted == ["t1"])
    }

    /// A Steer that fails while the reply runs: the message goes back, the failure is the banner's and is answered (said to
    /// VoiceOver), and an earlier refusal's note goes.
    @Test func aSteerThatFailsIsSaidAndLosesAnOldNote() async throws {
        let (c, _) = try chat(authority: false) { method, _ in
            if method == "session.steer" { throw SocketError.timeout("session.steer") }
            return .object([:])
        }
        await ownTurn(c)
        var refused = QueuedMessage(text: "a")
        refused.note = Self.note
        c.queue = [refused]
        let words = await c.steerQueued(c.queue[0].id)
        #expect(words != nil)
        #expect(words == c.banner)
        #expect(c.queue.map(\.text) == ["a"])
        #expect(c.queue[0].note == nil)
    }

    /// What VoiceOver is told a moment after a Steer is only what still holds then: a refusal while that message is still
    /// queued with its note (not once the reply's end has cleared it and sent the message), a failure while its banner is
    /// still up.
    @Test func theWordsAreSaidOnlyWhileTheyStillHold() async throws {
        let (c, calls) = try chat(authority: false) { method, _ in
            method == "session.steer" ? ["status": "rejected"] : .object([:])
        }
        await ownTurn(c)
        c.queue = [QueuedMessage(text: "a")]
        let id = c.queue[0].id
        let refused = try #require(await c.steerQueued(id))
        #expect(c.steerWordsStillShown(refused, for: id))
        complete(c)
        await settle()
        #expect(calls.submitted == ["t1", "a"])
        #expect(!c.steerWordsStillShown(refused, for: id))

        let (d, _) = try chat(authority: false) { method, _ in
            if method == "session.steer" { throw SocketError.timeout("session.steer") }
            return .object([:])
        }
        await ownTurn(d)
        d.queue = [QueuedMessage(text: "b")]
        let dID = d.queue[0].id
        let failed = try #require(await d.steerQueued(dID))
        #expect(d.steerWordsStillShown(failed, for: dID))
        d.banner = nil
        #expect(!d.steerWordsStillShown(failed, for: dID))
    }

    /// An edited message loses its note: the words it was about are gone.
    @Test func anEditDropsTheNote() async throws {
        let (c, _) = try chat(authority: false)
        await ownTurn(c)
        var refused = QueuedMessage(text: "a")
        refused.note = Self.note
        c.queue = [refused]
        c.updateQueued(c.queue[0].id, text: "a, said better")
        #expect(c.queue[0].text == "a, said better")
        #expect(c.queue[0].note == nil)
    }
}
