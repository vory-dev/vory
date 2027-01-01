import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Hermes's session authority says twice that a chat isn't running although this device's message is on its way: when it has taken the message and
/// not begun its turn (gateway/session_authority.py `_admitted`), and at the end of the turn before, which can come after a queued message has set out
/// (`publish_terminal`). Neither is the end of anything: the reply that follows is the message's own. The chat is a real one with a stand-in for the
/// gateway. Voice mode has the demo's ears and voice, so nothing opens a microphone or makes a sound.
@MainActor @Suite(.serialized) struct IdleBeforeTheTurnTests {
    /// What a gateway hears of one chat, and what it tells it.
    @MainActor final class Hermes {
        let chat: ChatSession
        private(set) var submitted: [(input: String, text: String)] = []
        private(set) var stops = 0
        /// As it takes a message, it tells every viewer that nothing runs, with the message in line. The answer comes after that.
        var tellsAtOnce = true
        /// It says no in place of its answer.
        var refuses = false
        /// What each attach answers, in turn. One with nothing left to answer fails, as when its connection goes. Nil: an answer that says nothing.
        var attaches: [JSONValue]?
        /// Whether voice mode, if it follows the chat, has seen that a turn runs. Asked as the message arrives, before the gateway says anything.
        var follows: () -> Bool = { true }
        private(set) var wasFollowed = false

        init(_ chat: ChatSession) {
            self.chat = chat
            chat.gatewayStandIn = { [weak self] method, params in
                if method == "session.interrupt" { self?.stops += 1 }
                if method == "session.resume", let self, let next = attaches {
                    guard let answer = next.first else { throw SocketError.notConnected }
                    attaches = Array(next.dropFirst())
                    return answer
                }
                guard method == "prompt.submit", let self else { return .object([:]) }
                // It's on its way for a moment: there's a network between the chat's word that a turn runs and the gateway's notice.
                try? await Task.sleep(for: .milliseconds(20))
                wasFollowed = follows()
                let input = params["input_id"]?.stringValue ?? ""
                submitted.append((input, params["text"]?.stringValue ?? ""))
                if tellsAtOnce {
                    info(running: false, pending: [Self.row(input, status: "queued")])
                    // Several reads and writes of its database lie between this and the turn.
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if refuses { throw RPCError(code: 4001, message: "permission_denied", data: ["reason": "permission_denied"]) }
                return ["admission_id": .string("adm-" + input), "status": "queued"]
            }
        }

        static func row(_ input: String, status: String) -> JSONValue {
            ["admission_id": .string("adm-" + input), "input_id": .string(input), "status": .string(status), "text": "What did the backup say?",
             "steering": false, "automation": false, "detached_hold": false]
        }

        func info(running: Bool, pending: [JSONValue], held: Bool = false) {
            tell("session.info", ["stored_session_id": .string(chat.storedID), "pending": .array(pending), "running": .bool(running), "queue_held": .bool(held),
                                  "authority_epoch": 1, "desktop_protocol": "hermes-gateway-v1", "execution_generation": 1, "revision": 1])
        }

        func tell(_ type: String, _ payload: JSONValue) {
            chat.handle(event: GatewayEvent(type: type, sessionID: chat.runtimeID, payload: payload))
        }

        /// The turn begins, with the words of its reply.
        func begin(_ words: String) {
            tell("message.start", .object([:]))
            if let input = submitted.last?.input { info(running: true, pending: [Self.row(input, status: "started")]) }
            tell("message.delta", ["text": .string(words)])
        }

        func finish(_ words: String) {
            tell("message.complete", ["text": .string(words), "status": "complete"])
            info(running: false, pending: [])
        }
    }

    /// A chat on the newer protocol. In memory, as a demo's is.
    private func chat(older: Bool = false) -> ChatSession {
        let store = ConnectionStore(defaults: UserDefaults(suiteName: "dev.vory.tests.idlebefore." + UUID().uuidString)!, connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick)))
        rt.handle(batch: [GatewayEvent(type: "gateway.ready", sessionID: "", payload: ["change_events": true, "heartbeat": true, "session_authority": .bool(!older)])])
        return ChatSession(runtime: rt, storedID: "idle-before-" + UUID().uuidString, title: nil)
    }

    private func comes(_ seconds: Double = 20, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        return done()
    }

    /// Whoever follows the chat has had its turn, as between two frames on a socket.
    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    private func said(_ voice: HandsFreeSession) -> [String] { voice.transcriptLines.filter { !$0.isPerson }.map(\.text) }

    /// Voice mode on a chat, up to the moment its first message is at the gateway.
    private func talking(_ hermes: Hermes) async throws -> HandsFreeSession {
        let voice = HandsFreeSession()
        voice.demoTiming = .quick
        hermes.follows = { voice.state.phase == .thinking && voice.state.turnRunning }
        voice.start(chat: hermes.chat)
        try #require(voice.isDemo, "NOT TESTED: voice mode has a real microphone")
        let went = await comes { hermes.submitted.count == 1 }
        try #require(went, "NOT TESTED: nothing was sent, voice mode says \(voice.state.title)")
        try #require(hermes.chat.runtime.sessionAuthority, "NOT TESTED: the chat is on the older protocol")
        try #require(hermes.wasFollowed, "NOT TESTED: voice mode hasn't seen that a turn runs, it says \(voice.state.title)")
        // The answer is in too.
        try? await Task.sleep(for: .milliseconds(100))
        return voice
    }

    /// Two sentences: the first one is said as soon as the second begins, the last one only at the end of the reply.
    private static let reply = "The backup went through. Nothing is missing."

    /// The reply to a spoken message is read aloud, whether the notice comes ahead of the gateway's answer or behind it: each has its own way here.
    @Test(arguments: [false, true]) func aSpokenMessagesReplyIsReadAloud(noticeBehindTheAnswer: Bool) async throws {
        let hermes = Hermes(chat())
        hermes.tellsAtOnce = !noticeBehindTheAnswer
        let voice = try await talking(hermes)
        defer { voice.end() }
        if noticeBehindTheAnswer {
            hermes.info(running: false, pending: [Hermes.row(hermes.submitted.first?.input ?? "", status: "queued")])
            await settle()
        }
        #expect(voice.state.phase == .thinking, "voice mode has let go of the message before its turn: \(voice.state.title)")
        hermes.begin(Self.reply)
        let read = await comes(3) { voice.state.phase == .speaking }
        #expect(read, "the reply isn't read aloud: voice mode says \(voice.state.title), read so far \(said(voice))")
        hermes.finish(Self.reply)
        await settle()
        #expect(said(voice) == [Self.reply])
        let listens = await comes(5) { voice.state.phase == .listening }
        #expect(listens, "voice mode doesn't listen again: \(voice.state.title)")
    }

    /// The same without the notice: what the test above rests on.
    @Test func aReplyWhoseTurnBeginsAtOnceIsReadAloud() async throws {
        let hermes = Hermes(chat())
        hermes.tellsAtOnce = false
        let voice = try await talking(hermes)
        defer { voice.end() }
        hermes.begin(Self.reply)
        let read = await comes(3) { voice.state.phase == .speaking }
        #expect(read, "the reply isn't read aloud: voice mode says \(voice.state.title)")
        hermes.finish(Self.reply)
        await settle()
        #expect(said(voice) == [Self.reply])
    }

    /// Siri asks a bot and waits: the answer is that reply, not the one before it.
    @Test func siriDoesNotTakeTheReplyBeforeForTheAnswer() async throws {
        let hermes = Hermes(chat()), chat = hermes.chat
        _ = await chat.send("Is the backup on?")
        hermes.begin("Yes, since last night.")
        hermes.finish("Yes, since last night.")
        await settle()
        try #require(!chat.isRunning && chat.items.count >= 2, "NOT TESTED: there is no reply before")
        let waiter = SiriAsk.ReplyWaiter(storedID: chat.storedID)
        hermes.tellsAtOnce = false
        _ = await chat.send("What did it say?")
        try #require(chat.isRunning, "NOT TESTED: the message isn't out")
        let answer = Task { await waiter.wait(seconds: 10, chat: chat) }
        // It looks every 200 ms: once at the message on its way, then at the notice.
        try? await Task.sleep(for: .milliseconds(300))
        hermes.info(running: false, pending: [Hermes.row(hermes.submitted.last?.input ?? "", status: "queued")])
        try? await Task.sleep(for: .milliseconds(500))
        hermes.begin("Everything went through.")
        hermes.finish("Everything went through.")
        let heard = await answer.value
        #expect(heard == "Everything went through.", "Siri says \(heard ?? "nothing")")
    }

    // MARK: The chat itself

    /// A chat whose waits are on a clock that's turned by hand.
    private func onAClock(older: Bool = false) -> (Hermes, ChatSession, ReattachTests.ManualClock) {
        let hermes = Hermes(chat(older: older)), clock = ReattachTests.ManualClock()
        hermes.chat.reattachClock = clock.reattach
        return (hermes, hermes.chat, clock)
    }

    private static let first = "What did the backup say?", second = "And the one before?"

    /// From the message to the end of its reply the chat never says that nothing runs. What's written meanwhile waits here, and goes once.
    @Test func theChatRunsFromTheMessageToTheEndOfItsReply() async {
        let (hermes, chat, _) = onAClock()
        _ = await chat.send(Self.first)
        #expect(chat.isRunning, "it says that nothing runs, and its message is at the gateway")
        _ = await chat.send(Self.second)
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one didn't wait for the first one's reply")
        hermes.begin("It went through.")
        #expect(chat.isRunning)
        hermes.finish("It went through.")
        #expect(!chat.isRunning, "the reply is over")
        _ = await comes(2) { hermes.submitted.count > 1 }
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first, Self.second])
    }

    /// A message that waited here goes as the reply before it ends. The gateway's word on that end comes behind it, and its list doesn't have it yet.
    @Test func theEndOfTheTurnBeforeIsNotTheQueuedMessagesOwn() async throws {
        let (hermes, chat, _) = onAClock()
        hermes.tellsAtOnce = false
        _ = await chat.send(Self.first)
        hermes.begin("It went through.")
        _ = await chat.send(Self.second)
        hermes.tell("message.complete", ["text": "It went through.", "status": "complete"])
        let went = await comes(5) { hermes.submitted.count == 2 }
        try #require(went && chat.isRunning, "NOT TESTED: the second one isn't out")
        hermes.info(running: false, pending: [])
        #expect(chat.isRunning, "the end of the turn before was taken for its own")
        hermes.begin("That one too.")
        #expect(chat.isRunning)
        hermes.finish("That one too.")
        #expect(!chat.isRunning, "the reply is over")
    }

    /// The turn never begins: ten seconds, and nothing runs. One that begins after that still shows.
    @Test func aTurnThatDoesNotBeginEndsTheWait() async {
        let (hermes, chat, clock) = onAClock()
        _ = await chat.send(Self.first)
        #expect(chat.isRunning, "it says that nothing runs, and its message has just gone")
        _ = await clock.isSleptOn(until: 10)
        await clock.advance(9.5)
        #expect(chat.isRunning, "it gave the turn up before the ten seconds were over")
        await clock.advance(0.5)
        let rests = await comes(2) { !chat.isRunning }
        #expect(rests, "it says that a turn runs, and none began")
        hermes.begin("It went through.")
        #expect(chat.isRunning, "the late turn doesn't show")
        hermes.finish("It went through.")
        #expect(!chat.isRunning)
    }

    /// What was written meanwhile goes behind it then, once.
    @Test func whatWaitedGoesWhenTheWaitIsUp() async {
        let (hermes, chat, clock) = onAClock()
        _ = await chat.send(Self.first)
        _ = await chat.send(Self.second)
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one didn't wait")
        _ = await clock.isSleptOn(until: 10)
        await clock.advance(10)
        _ = await comes(2) { hermes.submitted.count > 1 }
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first, Self.second])
    }

    /// Without its connection nothing goes at the ten seconds. The chat is read again first, and it goes at the end of the reply that runs by then.
    @Test func withoutAConnectionWhatWaitedStays() async {
        let (hermes, chat, clock) = onAClock()
        _ = await chat.send(Self.first)
        _ = await chat.send(Self.second)
        _ = await clock.isSleptOn(until: 10)
        chat.socketWent()
        await clock.advance(10)
        let rests = await comes(2) { !chat.isRunning }
        await settle()
        #expect(rests, "it says that a turn runs, and none began")
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one went without a connection")
        await chat.apply(snapshot: snapshot(of: chat, running: true))
        #expect(chat.isRunning)
        hermes.finish("It went through.")
        _ = await comes(2) { hermes.submitted.count > 1 }
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first, Self.second])
    }

    /// How much longer than asked the next wait on a clock takes, once.
    @MainActor private final class Nap {
        private var left: Double
        init(_ seconds: Double) { left = seconds }
        func rest() -> Double { defer { left = 0 }; return left }
    }

    /// The app itself sleeps an hour in the ten seconds. Whether its connection is still there is known a few seconds after that, and nothing goes before.
    @Test func theAppsOwnSleepIsNotTheGateways() async {
        let (hermes, chat, clock) = onAClock(), hand = clock.reattach, nap = Nap(3600)
        chat.reattachClock = ReattachClock(now: hand.now, sleep: { try await hand.sleep($0 + nap.rest()) })
        _ = await chat.send(Self.first)
        _ = await chat.send(Self.second)
        _ = await clock.isSleptOn(until: 3610)
        await clock.advance(3610)
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one went before anybody knew whether the connection is there")
        _ = await clock.isSleptOn(until: 3620)
        chat.socketWent()
        await clock.advance(10)
        let rests = await comes(2) { !chat.isRunning }
        await settle()
        #expect(rests, "it says that a turn runs, and none began")
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one went without a connection")
    }

    /// A newer message has the whole time for itself, whatever is left of an older one's.
    @Test func aNewerMessageHasItsOwnTime() async {
        let (hermes, chat, clock) = onAClock()
        _ = await chat.send(Self.first)
        _ = await clock.isSleptOn(until: 10)
        hermes.begin("It went through.")
        hermes.finish("It went through.")
        await clock.advance(6)
        _ = await chat.send(Self.second)
        _ = await clock.isSleptOn(until: 16)
        await clock.advance(4)
        await settle()
        #expect(chat.isRunning, "the time of the message before ended it")
        await clock.advance(6)
        let rests = await comes(2) { !chat.isRunning }
        #expect(rests, "it says that a turn runs, and none began")
    }

    /// The gateway says it twice in one wait. The first ten seconds count, and the second ones find nothing to do, also when the next message has gone in between.
    @Test(arguments: [false, true]) func theSecondWordInOneWaitChangesNothing(another: Bool) async {
        let (hermes, chat, clock) = await waiting()
        if another { _ = await chat.send(Self.second) }
        _ = await clock.isSleptOn(until: 10)
        await clock.advance(3)
        hermes.info(running: false, pending: [Hermes.row(hermes.submitted.first?.input ?? "", status: "queued")])
        #expect(chat.isRunning && hermes.submitted.count == 1, "it says that nothing runs, and its message has just gone")
        _ = await clock.isSleptOn(until: 13)
        await clock.advance(7)
        let first = await comes(2) { another ? hermes.submitted.count == 2 : !chat.isRunning }
        #expect(first, "the first ten seconds didn't count")
        if another { _ = await clock.isSleptOn(until: 20) }
        await clock.advance(3)
        await settle()
        #expect(chat.isRunning == another && hermes.submitted.count == (another ? 2 : 1), "the second ten seconds did something")
    }

    enum Opens: CaseIterable, Sendable { case withATool, withAThought, withAWord, withAToolsEnd, withAToolOnTheWay, withWordsInBetween, withAnApproval, withAQuestion }

    /// The turn's first event was missed, and the next one is any other that only a turn has. The ten seconds don't end it.
    @Test(arguments: Opens.allCases) func aTurnThatOpensOtherwiseGoesOn(how: Opens) async {
        let (hermes, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        switch how {
        case .withATool: hermes.tell("tool.start", ["tool_id": "t1", "name": "terminal"])
        case .withAThought: hermes.tell("reasoning.delta", ["text": "Let me look."])
        case .withAWord: hermes.tell("message.delta", ["text": "It went"])
        case .withAToolsEnd: hermes.tell("tool.complete", ["tool_id": "t1", "name": "terminal", "summary": "Done"])
        case .withAToolOnTheWay: hermes.tell("tool.generating", ["name": "terminal"])
        case .withWordsInBetween: hermes.tell("message.interim", ["text": "Let me look."])
        case .withAnApproval:
            hermes.tell("approval.request", ["kind": "approval", "prompt_id": "p-1", "execution_generation": 1, "command": "ls /backup", "description": "List the backups",
                                             "choices": ["once", "deny"]])
        case .withAQuestion: hermes.tell("clarify.request", ["kind": "clarify", "prompt_id": "q-1", "execution_generation": 1, "question": "Which backup?"])
        }
        await clock.advance(10)
        await settle()
        #expect(chat.isRunning, "a turn that runs was given up, and it opened \(how)")
        let asks = how == .withAnApproval || how == .withAQuestion
        #expect(chat.cards.count == (asks ? 1 : 0), "cards \(chat.cards.map(\.id)), and it opened \(how)")
        hermes.finish("It went through.")
        #expect(!chat.isRunning, "the reply is over")
    }

    /// A Stop before the turn has begun stops nothing at the gateway. If the turn comes it shows, and a Stop ends it then. If none comes, nothing runs
    /// after the ten seconds.
    @Test(arguments: [false, true]) func aStopBeforeTheTurnLeavesItToTheGateway(turnComes: Bool) async {
        let (hermes, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        _ = await chat.stop()
        #expect(chat.isRunning && hermes.stops == 1, "nothing has ended yet")
        if turnComes {
            hermes.begin("It went")
            #expect(chat.isRunning)
            _ = await chat.stop()
            hermes.tell("message.complete", ["text": "It went", "status": "interrupted"])
            #expect(!chat.isRunning && hermes.stops == 2, "the turn was stopped")
        } else {
            await clock.advance(10)
            let rests = await comes(2) { !chat.isRunning }
            #expect(rests, "it says that a turn runs, and none began")
        }
    }

    // MARK: What ends it at once

    /// A message has gone, and the gateway has said that nothing runs.
    private func waiting(older: Bool = false) async -> (Hermes, ChatSession, ReattachTests.ManualClock) {
        let (hermes, chat, clock) = onAClock(older: older)
        _ = await chat.send(Self.first)
        return (hermes, chat, clock)
    }

    /// The reply is so short that it's over before the ten seconds are.
    @Test func aShortReplyEndsWithItsOwnEnd() async {
        let (hermes, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        hermes.begin("Yes.")
        hermes.tell("message.complete", ["text": "Yes.", "status": "complete"])
        #expect(!chat.isRunning, "the reply is over")
        await clock.advance(10)
        await settle()
        #expect(!chat.isRunning && hermes.submitted.count == 1)
    }

    enum Fails: CaseIterable, Sendable { case asAnError, asItsEnd }

    /// The turn fails before its first word, and its beginning may have been missed.
    @Test(arguments: Fails.allCases, [true, false]) func aTurnThatFailsEndsWithItsError(how: Fails, begins: Bool) async {
        let (hermes, chat, _) = await waiting()
        if begins { hermes.tell("message.start", .object([:])) }
        switch how {
        case .asAnError: hermes.tell("error", ["message": "The model didn't answer."])
        case .asItsEnd: hermes.tell("message.complete", ["text": "", "status": "error", "error": "The model didn't answer."])
        }
        #expect(!chat.isRunning, "the turn is over")
    }

    /// Somebody takes the message out of the gateway's line.
    @Test func aCancelledMessageEndsIt() async {
        let (hermes, chat, _) = await waiting()
        hermes.info(running: false, pending: [])
        hermes.tell("message.complete", ["text": "", "content": "", "admission_id": .string("adm-" + (hermes.submitted.first?.input ?? "")), "outcome": "cancelled"])
        #expect(!chat.isRunning, "nothing runs any more")
    }

    @Test func aRefusedMessageEndsIt() async {
        let (hermes, chat, _) = onAClock()
        hermes.refuses = true
        _ = await chat.send(Self.first)
        #expect(!chat.isRunning && hermes.submitted.count == 1, "the message was refused")
    }

    @Test func aChatTheGatewayLetsGoEndsIt() async {
        let (hermes, chat, _) = await waiting()
        hermes.tell("session.reclaimed", ["reason": "idle"])
        #expect(!chat.isRunning, "the gateway has let the chat go")
    }

    /// Its turn began, and its end was missed. The next word that nothing runs is about that turn.
    @Test func aTurnThatBeganEndsWithTheNextWord() async {
        let (hermes, chat, _) = await waiting()
        hermes.tell("message.start", .object([:]))
        hermes.tell("message.delta", ["text": "It went"])
        #expect(chat.isRunning)
        hermes.info(running: false, pending: [])
        #expect(!chat.isRunning, "the turn is over")
    }

    /// Its beginning was missed, and the gateway says that it runs. The ten seconds don't end it.
    @Test func aTurnTheGatewaySaysRunsGoesOn() async {
        let (hermes, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        hermes.info(running: true, pending: [Hermes.row(hermes.submitted.first?.input ?? "", status: "started")])
        await clock.advance(10)
        await settle()
        #expect(chat.isRunning, "a turn that runs was given up")
    }

    /// The turn began while the connection was gone: the attach says so, and the ten seconds don't end it.
    @Test func aTurnAnAttachSaysRunsGoesOn() async {
        let (_, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        await chat.apply(snapshot: snapshot(of: chat, running: true))
        await clock.advance(10)
        await settle()
        #expect(chat.isRunning, "a turn that runs was given up")
    }

    @Test func anAttachThatSaysNothingRunsEndsIt() async {
        let (_, chat, _) = await waiting()
        await chat.apply(snapshot: snapshot(of: chat, running: false))
        #expect(!chat.isRunning, "the attach says that nothing runs")
    }

    /// The rows of an attach's answer are being made. Only the test lets them go.
    private func attaching(_ chat: ChatSession, _ attach: @escaping @MainActor () async -> Void) async throws -> (SnapshotBuildGate, Task<Void, Never>) {
        let gate = SnapshotBuildGate()
        chat.beforeSnapshotRows = gate.step
        let task = Task { await attach() }
        let builds = await comes(5) { chat.isBuildingSnapshot }
        try #require(builds, "NOT TESTED: no answer of an attach is being put in")
        return (gate, task)
    }

    /// The ten seconds are up while an attach's answer is being put in, and the turn has begun meanwhile. That answer comes first, then what came behind
    /// it: the turn goes on, and what was written here waits for its end.
    @Test func theTenSecondsLeaveItToAnAttachsAnswer() async throws {
        let (hermes, chat, clock) = await waiting()
        _ = await chat.send(Self.second)
        _ = await clock.isSleptOn(until: 10)
        let (gate, attach) = try await attaching(chat) { await chat.apply(snapshot: snapshot(of: chat, running: false)) }
        hermes.tell("message.start", .object([:]))
        await clock.advance(10)
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one went before the answer was in")
        await gate.release(0)
        await attach.value
        #expect(chat.isRunning, "the turn that began meanwhile doesn't show")
        _ = await clock.isSleptOn(until: 20)
        await clock.advance(10)
        await settle()
        #expect(chat.isRunning, "a turn that runs was given up")
        hermes.finish("It went through.")
        _ = await comes(2) { hermes.submitted.count > 1 }
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first, Self.second])
    }

    /// An answer that a newer attach has taken the place of says nothing about the turn, and here the newer one fails. The next ten seconds end the wait.
    @Test func anAnswerThatNoLongerCountsLeavesTheWaitItsEnd() async throws {
        let (hermes, chat, clock) = await waiting()
        _ = await clock.isSleptOn(until: 10)
        hermes.attaches = [snapshot(of: chat, running: false)]
        let (gate, older) = try await attaching(chat) { await chat.reattachAfterReconnect() }
        await chat.reattachAfterReconnect()
        await clock.advance(10)
        #expect(chat.isRunning, "the turn was given up while the answer was being put in")
        await gate.release(0)
        await older.value
        #expect(chat.isRunning, "an answer that no longer counts ended the wait")
        _ = await clock.isSleptOn(until: 20)
        await clock.advance(10)
        let rests = await comes(2) { !chat.isRunning }
        #expect(rests, "it says that a turn runs, and none began")
    }

    /// A message that goes while an attach's answer is being put in is newer than that answer, which says that nothing runs. It has its own ten seconds.
    @Test func aMessageNewerThanAnAttachsAnswerKeepsItsWait() async throws {
        let (hermes, chat, clock) = onAClock()
        let (gate, attach) = try await attaching(chat) { await chat.apply(snapshot: snapshot(of: chat, running: false)) }
        _ = await chat.send(Self.second)
        try #require(chat.isRunning && hermes.submitted.count == 1, "NOT TESTED: the message isn't out")
        await gate.release(0)
        await attach.value
        #expect(chat.isRunning, "the older answer ended it")
        _ = await clock.isSleptOn(until: 10)
        await clock.advance(9.5)
        #expect(chat.isRunning, "it gave the turn up before the ten seconds were over")
        await clock.advance(0.5)
        let rests = await comes(2) { !chat.isRunning }
        #expect(rests, "it says that a turn runs, and none began")
    }

    /// Somebody's Stop on another device holds the queue. Nothing begins until that's over.
    @Test func aHeldQueueEndsIt() async {
        let (hermes, chat, _) = onAClock()
        hermes.tellsAtOnce = false
        _ = await chat.send(Self.first)
        hermes.info(running: false, pending: [Hermes.row(hermes.submitted.first?.input ?? "", status: "queued")], held: true)
        #expect(!chat.isRunning, "the queue is held")
    }

    /// The Stop comes after the first word. What waits here doesn't go then: a new message would take the hold off.
    @Test func aQueueHeldMeanwhileKeepsWhatWaits() async {
        let (hermes, chat, clock) = await waiting()
        _ = await chat.send(Self.second)
        _ = await clock.isSleptOn(until: 10)
        hermes.info(running: false, pending: [Hermes.row(hermes.submitted.first?.input ?? "", status: "queued")], held: true)
        #expect(!chat.isRunning, "the queue is held")
        await clock.advance(10)
        await settle()
        #expect(hermes.submitted.map(\.text) == [Self.first], "the second one went into a held queue")
    }

    /// The gateway starts nothing behind a message it has lost track of.
    @Test func aLostMessageBeforeItEndsIt() async {
        let (hermes, chat, _) = onAClock()
        hermes.tellsAtOnce = false
        _ = await chat.send(Self.first)
        let lost: JSONValue = ["admission_id": "adm-lost", "input_id": "other", "status": "unknown", "text": "Clean up the cache", "sequence": 1, "execution_generation": 3]
        hermes.info(running: false, pending: [lost, Hermes.row(hermes.submitted.first?.input ?? "", status: "queued")])
        #expect(!chat.isRunning, "it's behind a lost message")
    }

    /// The older protocol says it only when it's so.
    @Test func onTheOlderProtocolTheWordCountsAtOnce() async throws {
        let (_, chat, _) = await waiting(older: true)
        try #require(!chat.runtime.sessionAuthority, "NOT TESTED: the chat is on the newer protocol")
        #expect(!chat.isRunning, "nothing runs")
    }

    /// What an attach answers.
    private func snapshot(of chat: ChatSession, running: Bool) -> JSONValue {
        ["session_id": .string(chat.runtimeID), "stored_session_id": .string(chat.storedID), "running": .bool(running), "info": ["title": "Backup", "running": .bool(running)],
         "messages": [["role": "user", "text": .string(Self.first), "row_id": 1]]]
    }
}
