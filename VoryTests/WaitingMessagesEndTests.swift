import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Hermes's session authority ends a message that waits in a chat's line with a `message.complete` of its own, without words and without a status:
/// "cancelled" when somebody took it back, "steered" when it went into a reply that ran (gateway/session_authority.py `_settle_cancelled`). Every device
/// with the chat open hears it, also while a reply runs. That reply isn't over by it (#1026).
@MainActor @Suite struct WaitingMessagesEndTests {
    private static let first = "What did the backup say?", second = "And the one before?"

    /// A chat on the newer protocol, in memory, with a stand-in for the gateway.
    private func gateway() -> IdleBeforeTheTurnTests.Hermes {
        let store = ConnectionStore(defaults: UserDefaults(suiteName: "dev.vory.tests.waitingend." + UUID().uuidString)!, connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick)))
        rt.handle(batch: [GatewayEvent(type: "gateway.ready", sessionID: "", payload: ["change_events": true, "heartbeat": true, "session_authority": true])])
        return .init(ChatSession(runtime: rt, storedID: "waiting-end-" + UUID().uuidString, title: nil))
    }

    /// Another device's message, that waited behind the reply, is over.
    private func theirsEnds(_ hermes: IdleBeforeTheTurnTests.Hermes, _ outcome: String) {
        hermes.tell("message.complete", ["text": "", "content": "", "admission_id": "adm-theirs", "outcome": .string(outcome)])
    }

    /// This device's own message, that waited in the gateway's line, is over: somebody took it back.
    private func ownEnds(_ hermes: IdleBeforeTheTurnTests.Hermes) {
        hermes.tell("message.complete", ["text": "", "content": "", "admission_id": .string("adm-" + (hermes.submitted.first?.input ?? "")), "outcome": "cancelled"])
    }

    /// A message in the gateway's line.
    private func queued(_ input: String) -> JSONValue { IdleBeforeTheTurnTests.Hermes.row(input, status: "queued") }

    private func comes(_ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        return done()
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    private func lines(_ chat: ChatSession) -> [String] {
        chat.items.compactMap { if case .system(let text, _) = $0.kind { return text }; return nil }
    }

    /// A reply runs and waits for an approval, and one more message waits here. All of it stays as it is until the reply's own end, also with an outcome
    /// that no Hermes sends today.
    @Test(arguments: ["cancelled", "steered", "superseded"]) func aReplyThatRunsGoesOn(outcome: String) async throws {
        let hermes = gateway(), chat = hermes.chat
        _ = await chat.send(Self.first)
        hermes.begin("I'll look")
        _ = await chat.send(Self.second)
        hermes.tell("approval.request", ["kind": "approval", "prompt_id": "p-1", "execution_generation": 1, "command": "ls /backup", "description": "List the backups",
                                         "choices": ["once", "deny"]])
        try #require(chat.isRunning && chat.cards.count == 1 && chat.queue.count == 1,
                     "NOT TESTED: running \(chat.isRunning), cards \(chat.cards.count), waiting \(chat.queue.count)")
        theirsEnds(hermes, outcome)
        await settle()
        #expect(chat.isRunning, "the reply was taken for finished")
        #expect(chat.cards.map(\.id) == ["p-1"] && !lines(chat).contains("Answered on another device"), "cards \(chat.cards.map(\.id)), lines \(lines(chat))")
        #expect(hermes.submitted.map(\.text) == [Self.first], "the next message didn't wait for the reply")
        hermes.finish("I'll look. All of them are there.")
        let went = await comes { hermes.submitted.count == 2 }
        #expect(went && chat.cards.isEmpty, "sent \(hermes.submitted.map(\.text)), cards \(chat.cards.map(\.id))")
    }

    /// A message that went into a reply is over right behind that reply. What waited here is on its way by then, and its own reply is still to come.
    @Test func theNextMessageGoesOnBehindOneThatWentIntoTheReply() async throws {
        let hermes = gateway(), chat = hermes.chat
        hermes.tellsAtOnce = false
        _ = await chat.send(Self.first)
        hermes.begin("I'll look")
        _ = await chat.send(Self.second)
        hermes.tell("message.complete", ["text": "All of them are there.", "status": "complete"])
        let went = await comes { hermes.submitted.count == 2 }
        await settle()
        try #require(went && chat.isRunning, "NOT TESTED: sent \(hermes.submitted.count), running \(chat.isRunning)")
        theirsEnds(hermes, "steered")
        #expect(chat.isRunning, "the message on its way was taken for answered")
        hermes.begin("That one too.")
        hermes.finish("That one too.")
        #expect(!chat.isRunning, "its reply is over")
    }

    /// A reply that was stopped is "cancelled" as well. Its end has a status, and it's over.
    @Test func aReplyThatWasStoppedIsOver() async {
        let hermes = gateway(), chat = hermes.chat
        _ = await chat.send(Self.first)
        hermes.begin("I'll look")
        hermes.tell("message.complete", ["text": "I'll look", "content": "I'll look", "admission_id": .string("adm-" + (hermes.submitted.first?.input ?? "")),
                                         "outcome": "cancelled", "status": "interrupted"])
        #expect(!chat.isRunning && lines(chat).contains("Interrupted"), "running \(chat.isRunning), lines \(lines(chat))")
    }

    /// This device's message waits in the gateway's line, behind another one. When that one goes, this one waits on, and so does what waits here for it.
    /// Its own end counts.
    @Test func anothersEndIsNotItsOwn() async throws {
        let hermes = gateway(), chat = hermes.chat
        _ = await chat.send(Self.first)
        _ = await chat.send(Self.second)
        let own = queued(hermes.submitted.first?.input ?? "")
        hermes.info(running: false, pending: [queued("theirs"), own])
        try #require(chat.isRunning && chat.queue.count == 1, "NOT TESTED: running \(chat.isRunning), waiting \(chat.queue.count)")
        hermes.info(running: false, pending: [own])
        theirsEnds(hermes, "cancelled")
        #expect(chat.isRunning, "another one's end was taken for its own")
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first], "the next one went, and this one is still in line")
        hermes.info(running: false, pending: [])
        ownEnds(hermes)
        let went = await comes { hermes.submitted.count == 2 }
        #expect(went, "its own end didn't count: sent \(hermes.submitted.map(\.text)), waiting \(chat.queue.count), running \(chat.isRunning)")
    }

    enum Stands: CaseIterable, Sendable { case held, behindALostOne }

    /// The gateway's line stands still: somebody's Stop holds it, or it's behind a lost message. This device's message is taken out of it. What waits here
    /// doesn't go into it then: a new message would take the Stop off.
    @Test(arguments: Stands.allCases) func nothingGoesIntoALineThatStands(why: Stands) async throws {
        let hermes = gateway(), chat = hermes.chat, held = why == .held
        _ = await chat.send(Self.first)
        _ = await chat.send(Self.second)
        try #require(chat.isRunning && chat.queue.count == 1, "NOT TESTED: running \(chat.isRunning), waiting \(chat.queue.count)")
        let lost: JSONValue = ["admission_id": "adm-lost", "input_id": "other", "status": "unknown", "text": "Clean up the cache", "sequence": 1, "execution_generation": 1]
        let ahead = held ? queued("theirs") : lost
        hermes.info(running: false, pending: [ahead, queued(hermes.submitted.first?.input ?? "")], held: held)
        #expect(!chat.isRunning, "the line stands")
        hermes.info(running: false, pending: [ahead], held: held)
        ownEnds(hermes)
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first] && chat.queue.count == 1, "sent \(hermes.submitted.map(\.text)), waiting \(chat.queue.count)")
    }

    /// The end of another one's message comes while an attach's answer is being put in, behind the beginning of this device's turn. Both wait for that
    /// answer, and the reply goes on.
    @Test func anEndBehindAnAttachsAnswerEndsNoReply() async throws {
        let hermes = gateway(), chat = hermes.chat, gate = SnapshotBuildGate()
        hermes.tellsAtOnce = false
        _ = await chat.send(Self.first)
        chat.beforeSnapshotRows = gate.step
        let answer: JSONValue = ["session_id": .string(chat.runtimeID), "stored_session_id": .string(chat.storedID), "running": false, "messages": []]
        let attach = Task { await chat.apply(snapshot: answer) }
        let builds = await comes { chat.isBuildingSnapshot }
        try #require(builds, "NOT TESTED: no answer of an attach is being put in")
        hermes.begin("I'll look")
        theirsEnds(hermes, "cancelled")
        _ = await chat.send(Self.second)
        await gate.release(0)
        await attach.value
        #expect(chat.isRunning, "the reply was taken for finished")
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first], "the next message didn't wait for the reply")
        hermes.finish("I'll look. All of them are there.")
        let went = await comes { hermes.submitted.count == 2 }
        #expect(went, "sent \(hermes.submitted.map(\.text)), running \(chat.isRunning)")
    }

    /// The gateway's line is held, and this device's message waits in it behind another one, which goes. If this device's message goes as well, the next
    /// turn is somebody else's, and the chat is read again for what began it. If it stays, the next turn is its own.
    @Test(arguments: [true, false]) func theNextTurnIsReadOnlyIfAnotherBeganIt(goes: Bool) async throws {
        let hermes = gateway(), chat = hermes.chat
        _ = await chat.send(Self.first)
        let own = queued(hermes.submitted.first?.input ?? "")
        hermes.info(running: false, pending: [queued("theirs"), own], held: true)
        hermes.info(running: false, pending: [own], held: true)
        theirsEnds(hermes, "cancelled")
        if goes {
            hermes.info(running: false, pending: [], held: true)
            ownEnds(hermes)
        }
        hermes.attaches = [["session_id": .string(chat.runtimeID), "stored_session_id": .string(chat.storedID), "running": true, "messages": []]]
        try #require(!chat.isRunning, "NOT TESTED: something runs already")
        hermes.tell("message.start", .object([:]))
        if goes { _ = await comes { hermes.attaches?.isEmpty == true } }
        await settle()
        #expect(hermes.attaches?.isEmpty == goes, "its own message is gone: \(goes), attaches left to answer: \(hermes.attaches?.count ?? -1)")
    }
}
