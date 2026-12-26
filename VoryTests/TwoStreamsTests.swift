import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// On the newer protocol a chat's live id is its stored one. Two bots' chats under one id have one live id then, and only the mark of
/// its stream (`replay_epoch`) says whose an event is (#1065).
@MainActor
@Suite struct TwoStreamsTests {
    private static let id = "pair"

    /// One bot's chat, as the gateway has it.
    @MainActor private final class Side {
        let bot: String
        /// What an attach is told of its stream; nil where a gateway doesn't say.
        var mark: String?
        /// What an attach calls it. The live id is the one that both bots' chats have, but for a third chat.
        var storedAs = TwoStreamsTests.id, liveID = TwoStreamsTests.id
        /// The replies it has stored, and whether one runs.
        var stored: [String] = [], isRunning = false
        /// Its open questions: the gateway's own requests, and the ones that come as events.
        var open: [JSONValue] = [], prompts: [JSONValue] = []
        /// An attach is put together as it's asked for, and answered only once this is over.
        var holds = false
        var refusesAttach = false, refusesReads = false
        /// The gateway has no such chat any more.
        var isGone = false
        /// What's open is answered only once this is over.
        var holdsReads = false
        private(set) var attaches = 0, reads = 0, submits = 0

        init(_ bot: String, mark: String?) {
            self.bot = bot
            self.mark = mark
        }

        func answer(_ method: String) async throws -> JSONValue {
            if method == "session.events.since" {
                reads += 1
                if refusesReads { throw SocketError.timeout(method) }
                while holdsReads { try await Task.sleep(for: .milliseconds(5)) }
                return .object(["events": .array([]), "open_requests": .array(open)])
            }
            if method == "prompt.submit" {
                submits += 1
                return .object(["status": .string("streaming")])
            }
            guard method == "session.resume" else { return .object([:]) }
            attaches += 1
            if refusesAttach { throw SocketError.timeout(method) }
            var r: [String: JSONValue] = [
                "session_id": .string(liveID), "stored_session_id": .string(storedAs), "running": .bool(isRunning),
                "messages": .array(stored.map { .object(["role": .string("assistant"), "text": .string($0)]) }),
                "open_requests": .array(open), "prompts": .array(prompts)
            ]
            if let mark { r["replay_epoch"] = .string(mark) }
            while holds { try await Task.sleep(for: .milliseconds(5)) }
            if isGone { throw RPCError(code: 4007, message: "session not found") }
            return .object(r)
        }
    }

    /// What the app answers one of the gateway's own requests with. Nil sends nothing.
    @MainActor private final class Reply {
        var said: JSONValue?
        var isBack = false
    }

    /// The default bot's original, put away, and gizmo's copy.
    private func gateway() throws -> TwoBots {
        let p = try TwoBots(bots: ["default", "gizmo"])
        p.rt.selectedProfile = "default"
        p.rt.sessionAuthority = true
        BotRows.add(BotRows.Stores(Self.id, ["default": true, "gizmo": false]), for: p.host)
        return p
    }

    private func begin(_ p: TwoBots, _ side: Side, as id: String = TwoStreamsTests.id) async throws -> ChatSession {
        let c = try await p.rt.openChat(storedID: id, title: "Logs", profile: side.bot)
        // Before its opening has its first turn, or its attach would go to the real address.
        try #require(c.gatewayStandIn == nil && c.runtimeID.isEmpty && c.isResuming, "NOT TESTED: it isn't a new chat that's being opened; \(p.soFar)")
        c.gatewayStandIn = { method, _ in try await side.answer(method) }
        return c
    }

    private func open(_ p: TwoBots, _ side: Side) async throws -> ChatSession {
        let c = try await begin(p, side)
        await c.awaitResume()
        try #require(c.runtimeID == Self.id && c.resumeError == nil, "NOT TESTED: it isn't attached; \(p.soFar)")
        return c
    }

    /// Both, the first one's bot named. Theirs are the marks "one" and "two", in the order they're opened.
    private func pair(first: String) -> (Side, Side) {
        (Side(first, mark: "one"), Side(first == "gizmo" ? "default" : "gizmo", mark: "two"))
    }

    /// As it comes over the wire.
    private func event(_ type: String, _ mark: String?, _ payload: [String: JSONValue] = [:], in chat: String = TwoStreamsTests.id) throws -> GatewayEvent {
        var params: [String: JSONValue] = ["type": .string(type), "session_id": .string(chat), "payload": .object(payload)]
        if let mark { params["replay_epoch"] = .string(mark) }
        let frame: JSONValue = .object(["jsonrpc": .string("2.0"), "method": .string("event"), "params": .object(params)])
        guard case .event(let e) = InboundFrame.parse(frame) else { throw CancellationError() }
        return e
    }

    /// Without a "message.start" before it nothing is read again: a turn that begins and wasn't sent from here makes the chat read its state once,
    /// by an attach, and that takes the place of what it shows.
    private func text(_ words: String, _ mark: String?) throws -> GatewayEvent { try event("message.delta", mark, ["text": .string(words)]) }
    private func end(_ mark: String?) throws -> GatewayEvent { try event("message.complete", mark, ["status": .string("complete")]) }

    private func replies(_ c: ChatSession?) -> [String] {
        (c?.items ?? []).compactMap { item in
            if case .assistant(let text, _, _) = item.kind { return text }
            return nil
        }
    }

    // MARK: Replies

    /// Both bots write at once, and it all comes in one batch, with pieces of the two side by side. Also where the first one's stored id
    /// isn't its live one.
    @Test(arguments: ["default", "gizmo"], ["pair", "later"]) func eachReplyIsInItsOwnChat(first: String, storedAs: String) async throws {
        let p = try gateway(), (one, two) = pair(first: first)
        one.storedAs = storedAs
        let a = try await open(p, one), b = try await open(p, two)
        p.rt.handle(batch: [
            try event("message.start", "one"), try event("message.start", "two"), try text("Ap", "one"), try text("Pe", "two"),
            try text("ar", "two"), try text("ple", "one"), try end("one"), try end("two")
        ])
        #expect(replies(a) == ["Apple"] && replies(b) == ["Pear"], "the first's \(replies(a)), the second's \(replies(b))")
        #expect(one.attaches == 1 && two.attaches == 1, "attached \(one.attaches) and \(two.attaches) times")
    }

    /// The second one's bot is writing as it's opened. What comes ahead of its attach's answer never shows in the first, and the first
    /// one's own reply goes on there.
    @Test(arguments: ["default", "gizmo"]) func whatComesBeforeTheSecondIsAttachedIsNotInTheFirst(first: String) async throws {
        let p = try gateway(), (one, two) = pair(first: first)
        let a = try await open(p, one)
        (two.holds, two.isRunning) = (true, true)
        defer { two.holds = false }
        let b = try await begin(p, two)
        await p.until { two.attaches == 1 }
        p.rt.handle(batch: [try text("Ap", "one"), try text("Pe", "two"), try text("ple", "one"), try end("one")])
        #expect(replies(a) == ["Apple"], "in the first: \(replies(a))")
        two.holds = false
        await b.awaitResume()
        p.rt.handle(batch: [try text("ar", "two"), try event("message.complete", "two", ["status": .string("complete"), "text": .string("Pear")])])
        #expect(replies(a) == ["Apple"] && replies(b) == ["Pear"], "in the first \(replies(a)), in the second \(replies(b))")
        #expect(one.attaches == 1 && two.attaches == 1, "attached \(one.attaches) and \(two.attaches) times")
    }

    // MARK: A mark that's missing or unknown

    enum Unmarked: CaseIterable, Sendable { case nowhere, onlyInTheAttach, oneChatAlone }

    /// A gateway that names no mark, or not with its events, loses no reply: it goes where it always went. And with one chat under the
    /// id a mark says nothing, whatever it is.
    @Test(arguments: Unmarked.allCases) func withoutAMarkNothingChanges(how: Unmarked) async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        if how == .nowhere { (one.mark, two.mark) = (nil, nil) }
        let a = try await open(p, one)
        var b: ChatSession?
        if how != .oneChatAlone { b = try await open(p, two) }
        let mark = how == .oneChatAlone ? "begun anew" : nil
        p.rt.handle(batch: [try text("Apple", mark), try end(mark)])
        #expect(replies(a) == ["Apple"] && replies(b).isEmpty, "\(replies(a)), \(replies(b))")
        try await Task.sleep(for: .milliseconds(200))
        #expect(one.attaches == 1 && two.attaches == (b == nil ? 0 : 1), "attached \(one.attaches) and \(two.attaches) times")
    }

    /// The gateway has begun one chat's stream anew, and nobody has heard of the new mark. Both read their state again, so what has gone to
    /// the wrong one doesn't stay there, and from then on the mark is known.
    @Test(arguments: [true, false]) func aNewMarkMakesBothReadAgain(isTheFirsts: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        let a = try await open(p, one), b = try await open(p, two)
        let side = isTheFirsts ? one : two, its = isTheFirsts ? a : b, other = isTheFirsts ? b : a
        side.mark = "begun anew"
        side.stored = ["Late."]
        p.rt.handle(batch: [try text("Late.", "begun anew")])
        await p.until { one.attaches >= 2 && two.attaches >= 2 && replies(its) == ["Late."] && replies(other).isEmpty }
        p.rt.handle(batch: [try event("message.start", "begun anew"), try text("More.", "begun anew"), try end("begun anew")])
        #expect(replies(its) == ["Late.", "More."] && replies(other).isEmpty, "in its own \(replies(its)), in the other \(replies(other))")
    }

    /// The second one couldn't be opened. From then on the first has every piece again, also one with a mark that nobody knows, and once.
    @Test func afterAFailedOpeningAnUnknownMarkGoesWhereItWent() async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        let a = try await open(p, one)
        two.refusesAttach = true
        let b = try await begin(p, two)
        await b.awaitResume()
        try #require(!b.isResuming && b.resumeError != nil && b.runtimeID.isEmpty, "NOT TESTED: the second is open; \(p.soFar)")
        one.mark = "begun anew"
        one.stored = ["Apple"]
        p.rt.handle(batch: [try event("message.start", "begun anew"), try text("Ap", "begun anew"), try text("ple", "begun anew"), try end("begun anew")])
        #expect(replies(a) == ["Apple"] && replies(b).isEmpty, "in the first \(replies(a)), in the second \(replies(b))")
        await p.until { one.attaches >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(replies(a) == ["Apple"], "after it read again: \(replies(a))")
    }

    // MARK: One of the two is closed

    /// Closed by the person, or let go as its bot has a new name.
    enum Goes: CaseIterable, Sendable { case closed, renamed }

    /// One of the two goes while its bot is writing, and a piece still comes whose end never does. It's nobody's: the other one doesn't take
    /// itself to be working, and what's typed there goes. A question of the one that's gone doesn't come up there either.
    @Test(arguments: Goes.allCases, [true, false]) func whatStillComesOfOneThatIsGoneIsNobodys(how: Goes, second: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), marks = second ? (gone: "two", stays: "one") : (gone: "one", stays: "two")
        let a = try await open(p, one), b = try await open(p, two)
        let gone = second ? two : one, side = second ? one : two, stays = second ? a : b
        if how == .closed { p.rt.closeChat(second ? b : a) } else { p.rt.forgetChats(of: gone.bot) }
        try #require(p.rt.registry.all.count == 1, "NOT TESTED: \(p.rt.registry.all.count) chats are open")
        p.rt.handle(batch: [try text("Pe", marks.gone)])
        #expect(!stays.isRunning && replies(stays).isEmpty, "working \(stays.isRunning), in it \(replies(stays))")
        _ = await stays.barSend("Next")
        #expect(side.submits == 1 && stays.queue.isEmpty, "sent \(side.submits), waiting \(stays.queue.map(\.text))")
        p.rt.handle(batch: [try event("message.start", marks.stays), try text("Apple", marks.stays), try end(marks.stays)])
        try ask(.approval, p, gone, marks.gone, Reply())
        #expect(replies(stays) == ["Apple"] && !stays.isRunning && stays.cards.isEmpty,
                "in it \(replies(stays)), working \(stays.isRunning), cards \(stays.cards.map(\.id))")
    }

    /// The second one is closed before its attach was answered. There's nothing to detach from then, and the gateway goes on sending it what's
    /// its own. Once the answer has come, that's nobody's.
    @Test func whatComesOfOneThatWasClosedAsItOpenedIsNobodys() async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        let a = try await open(p, one)
        two.holds = true
        defer { two.holds = false }
        let b = try await begin(p, two)
        await p.until { two.attaches == 1 }
        p.rt.closeChat(b)
        two.holds = false
        await b.awaitResume()
        try #require(b.runtimeID == Self.id && p.rt.registry.all.count == 1, "NOT TESTED: not answered, or not closed; \(p.soFar)")
        p.rt.handle(batch: [try text("Pe", "two")])
        #expect(!a.isRunning && replies(a).isEmpty, "working \(a.isRunning), in it \(replies(a))")
    }

    /// Closed and opened again, it has its stream's mark as before. From its attach on it has everything that's its own, beside the other
    /// one and also alone.
    @Test func aClosedOneThatIsOpenedAgainHasItsOwn() async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        let a = try await open(p, one), b = try await open(p, two)
        p.rt.closeChat(b)
        let c = try await open(p, two)
        try #require(c !== b, "NOT TESTED: it was never closed")
        p.rt.handle(batch: [
            try event("message.start", "two"), try text("Pear", "two"), try end("two"),
            try event("message.start", "one"), try text("Apple", "one"), try end("one")
        ])
        #expect(replies(a) == ["Apple"] && replies(c) == ["Pear"], "in the first \(replies(a)), in the second \(replies(c))")
        p.rt.closeChat(a)
        p.rt.handle(batch: [try event("message.start", "two"), try text("Plum", "two"), try end("two"), try text("Ap", "one")])
        #expect(replies(c) == ["Pear", "Plum"] && !c.isRunning, "alone it has \(replies(c)), working \(c.isRunning)")
    }

    /// When one of the two was closed: before the other was opened, open itself or still being opened, or while the other was.
    enum Earlier: CaseIterable, Sendable { case open, beingOpened, besideTheOthersOpening }

    /// The two were never open together, so it's its closing that counts, or the answer that comes after that. What still comes of it is
    /// nobody's, and the other one has its own. Also where its stored id isn't its live one: the events name only that.
    @Test(arguments: Earlier.allCases, ["pair", "later"]) func whatComesOfOneThatWasClosedEarlierIsNobodys(when: Earlier, storedAs: String) async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        one.storedAs = storedAs
        (one.holds, two.holds) = (when == .beingOpened, when == .besideTheOthersOpening)
        defer { (one.holds, two.holds) = (false, false) }
        let a = try await when == .beingOpened ? begin(p, one) : open(p, one)
        if when == .beingOpened { await p.until { one.attaches == 1 } }
        var b: ChatSession?
        if when == .besideTheOthersOpening {
            b = try await begin(p, two)
            await p.until { two.attaches == 1 }
        }
        p.rt.closeChat(a)
        one.holds = false
        await a.awaitResume()
        if b == nil { b = try await begin(p, two) }
        two.holds = false
        let stays = try #require(b)
        await stays.awaitResume()
        try #require(a.runtimeID == Self.id && stays.runtimeID == Self.id && p.rt.registry.all.count == 1, "NOT TESTED: not answered, or not closed; \(p.soFar)")
        p.rt.handle(batch: [try text("Pe", "one")])
        #expect(!stays.isRunning && replies(stays).isEmpty, "working \(stays.isRunning), in it \(replies(stays))")
        p.rt.handle(batch: [try event("message.start", "two"), try text("Apple", "two"), try end("two")])
        #expect(replies(stays) == ["Apple"] && !stays.isRunning && two.attaches == 1,
                "in it \(replies(stays)), working \(stays.isRunning), attached \(two.attaches) times")
    }

    /// An ordinary chat, closed as it opened and opened again at once. Whichever answer comes first, and whether its stream has the same mark
    /// or a new one: it has everything that's its own. Only a late piece of the stream before, by then known as a closed one's, is nobody's.
    @Test(arguments: [true, false], [true, false]) func oneClosedAsItOpenedAndOpenedAgainHasItsOwn(sameMark: Bool, inOrder: Bool) async throws {
        let p = try gateway(), before = Side("default", mark: "one"), after = Side("default", mark: sameMark ? "one" : "begun anew")
        (before.holds, after.holds) = (true, true)
        defer { (before.holds, after.holds) = (false, false) }
        let closed = try await begin(p, before)
        await p.until { before.attaches == 1 }
        p.rt.closeChat(closed)
        let c = try await begin(p, after)
        await p.until { after.attaches == 1 }
        for (side, chat) in inOrder ? [(before, closed), (after, c)] : [(after, c), (before, closed)] {
            side.holds = false
            await chat.awaitResume()
        }
        try #require(closed !== c && closed.runtimeID == Self.id && c.runtimeID == Self.id, "NOT TESTED: not both are answered; \(p.soFar)")
        let mark = after.mark
        p.rt.handle(batch: [try event("message.start", mark), try text("Apple", mark), try end(mark)])
        #expect(replies(c) == ["Apple"] && !c.isRunning && after.attaches == 1, "in it \(replies(c)), attached \(after.attaches) times")
        guard !sameMark, inOrder else { return }
        p.rt.handle(batch: [try text("Pe", "one")])
        #expect(replies(c) == ["Apple"] && !c.isRunning, "in it \(replies(c)), working \(c.isRunning)")
    }

    /// One chat on two pages, opened by the two ids it has (#1059). Its stream has begun anew between the two attaches, so everything comes
    /// under a mark that only the newer page was told. That one is closed, open or still being opened: the older page goes on hearing its chat.
    @Test(arguments: [true, false]) func ofOneChatOnTwoPagesTheOlderGoesOnHearingIt(asItOpens: Bool) async throws {
        let p = try gateway(), older = Side("default", mark: "one"), newer = Side("default", mark: "begun anew")
        let a = try await open(p, older)
        newer.holds = asItOpens
        defer { newer.holds = false }
        let b = try await begin(p, newer, as: "later")
        if asItOpens { await p.until { newer.attaches == 1 } } else { await b.awaitResume() }
        try #require(a !== b && p.rt.registry.all.count == 2, "NOT TESTED: it isn't open twice; \(p.soFar)")
        p.rt.closeChat(b)
        newer.holds = false
        await b.awaitResume()
        try #require(b.runtimeID == Self.id, "NOT TESTED: the newer page wasn't answered; \(p.soFar)")
        p.rt.handle(batch: [try event("message.start", "begun anew"), try text("Apple", "begun anew"), try end("begun anew")])
        #expect(replies(a) == ["Apple"] && !a.isRunning, "on the older page \(replies(a)), working \(a.isRunning)")
    }

    /// Of a pair one was closed and opened again, and its stream has begun anew meanwhile. A late piece of the old stream is nobody's, and
    /// nobody has missed anything by it: neither chat attaches again.
    @Test func aLatePieceOfAClosedOneMakesNobodyReadAgain() async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), again = Side("gizmo", mark: "begun anew")
        let a = try await open(p, one)
        let b = try await open(p, two)
        p.rt.closeChat(b)
        let c = try await open(p, again)
        p.rt.handle(batch: [try text("Pe", "two")])
        try await Task.sleep(for: .milliseconds(300))
        #expect(one.attaches == 1 && again.attaches == 1, "attached \(one.attaches) and \(again.attaches) times")
        #expect(replies(a).isEmpty && replies(c).isEmpty && !a.isRunning && !c.isRunning, "in the first \(replies(a)), in the second \(replies(c))")
    }

    // MARK: Questions

    /// An approval and a single choice come as events, with the mark. A set of choices comes as the gateway's own request, which names
    /// neither a bot nor a mark.
    enum Asked: CaseIterable, Sendable { case approval, choice, request }

    /// The bot of `side` asks. For a request, `reply` is what the app answers.
    private func ask(_ how: Asked, _ p: TwoBots, _ side: Side, _ mark: String, _ reply: Reply) throws {
        guard how != .request else { return request(p, side, reply) }
        let isApproval = how == .approval
        let prompt: [String: JSONValue] = [
            "prompt_id": .string("q-1"), "execution_generation": .number(1), "kind": .string(isApproval ? "approval" : "clarify"),
            "command": .string("ls"), "question": .string("Keep the newest log?")
        ]
        side.prompts = [.object(prompt)]
        p.rt.handle(batch: [try event(isApproval ? "approval.request" : "clarify.request", mark, prompt)])
    }

    /// `side`: nil where the gateway lists it for nobody.
    private func request(_ p: TwoBots, _ side: Side?, _ reply: Reply) {
        let params: JSONValue = .object(["session_id": .string(Self.id), "question": .string("Keep the newest log?")])
        side?.open = [.object(["id": .string("q-1"), "method": .string("clarify"), "params": params])]
        reply.said = .string("nothing yet")
        Task {
            reply.said = await p.rt.answer(serverRequest: ServerRequest(id: "q-1", method: "clarify", params: params))
            reply.isBack = true
        }
    }

    /// Settled elsewhere: nobody waits for an answer any more, wherever the card came up.
    private func settle(_ p: TwoBots) throws {
        for mark in ["one", "two"] {
            p.rt.handle(batch: [try event("request.cancel", mark, ["id": .string("q-1"), "reason": .string("resolved")])])
        }
    }

    /// A reply that's running in the other chat isn't touched.
    @Test(arguments: Asked.allCases, [true, false]) func aQuestionComesUpInItsOwnChat(how: Asked, ofTheFirst: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        let a = try await open(p, one), b = try await open(p, two)
        let its = ofTheFirst ? a : b, other = ofTheFirst ? b : a, mark = ofTheFirst ? "one" : "two", others = ofTheFirst ? "two" : "one"
        p.rt.handle(batch: [try text("Ap", others)])
        try ask(how, p, ofTheFirst ? one : two, mark, reply)
        await p.until { !a.cards.isEmpty || !b.cards.isEmpty }
        #expect(its.cards.map(\.id) == ["q-1"] && other.cards.isEmpty, "in its own \(its.cards.map(\.id)), in the other \(other.cards.map(\.id))")
        p.rt.handle(batch: [try text("ple", others), try end(others)])
        #expect(replies(other) == ["Apple"] && replies(its).isEmpty, "the other's \(replies(other)), its own \(replies(its))")
        #expect(one.attaches == 1 && two.attaches == 1, "attached \(one.attaches) and \(two.attaches) times")
        try settle(p)
        if how == .request { await p.until { reply.isBack } }
    }

    /// The second one's bot asks while the chat is still being opened, and the attach's answer was put together before that. The card is in
    /// its chat once it's open, never in the first, and the first one's reply goes on.
    @Test(arguments: Asked.allCases) func aQuestionDuringTheOpeningIsInItsOwnChatAfterwards(how: Asked) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        let a = try await open(p, one)
        (two.holds, two.isRunning) = (true, true)
        defer { two.holds = false }
        let b = try await begin(p, two)
        await p.until { two.attaches == 1 }
        p.rt.handle(batch: [try text("Ap", "one")])
        try ask(how, p, two, "two", reply)
        // Nobody is asked about a chat that isn't attached yet, and there's no second attach beside its opening.
        try await Task.sleep(for: .milliseconds(200))
        #expect(a.cards.isEmpty && b.cards.isEmpty && two.reads == 0 && two.attaches == 1,
                "cards \(a.cards.count) and \(b.cards.count), read \(two.reads) times, attached \(two.attaches) times")
        two.holds = false
        await p.until { !a.cards.isEmpty || !b.cards.isEmpty }
        #expect(b.cards.map(\.id) == ["q-1"] && a.cards.isEmpty, "in the first \(a.cards.map(\.id)), in the second \(b.cards.map(\.id))")
        p.rt.handle(batch: [try text("ple", "one"), try end("one")])
        #expect(replies(a) == ["Apple"] && one.attaches == 1, "in the first \(replies(a)), attached \(one.attaches) times")
        try settle(p)
        if how == .request { await p.until { reply.isBack } }
    }

    /// The gateway can't be asked whose it is. Both attach again, and the one it's for has it by that.
    @Test(arguments: [true, false]) func aQuestionIsNotLostIfTheGatewayCannotBeAsked(ofTheFirst: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        let a = try await open(p, one), b = try await open(p, two)
        (one.refusesReads, two.refusesReads) = (true, true)
        request(p, ofTheFirst ? one : two, reply)
        await p.until { !a.cards.isEmpty || !b.cards.isEmpty }
        let its = ofTheFirst ? a : b, other = ofTheFirst ? b : a
        #expect(its.cards.map(\.id) == ["q-1"] && other.cards.isEmpty, "in its own \(its.cards.map(\.id)), in the other \(other.cards.map(\.id))")
        try settle(p)
        await p.until { reply.isBack }
    }

    /// Neither has it, as when it was answered elsewhere meanwhile. No card comes up, and nothing is answered.
    @Test func aQuestionOfNeitherComesUpNowhere() async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        let a = try await open(p, one), b = try await open(p, two)
        request(p, nil, reply)
        await p.until { reply.isBack || !a.cards.isEmpty || !b.cards.isEmpty }
        #expect(reply.isBack && reply.said == nil && a.cards.isEmpty && b.cards.isEmpty,
                "answered \(String(describing: reply.said)), cards \(a.cards.count) and \(b.cards.count)")
        #expect(one.reads == 1 && two.reads == 1 && one.attaches == 1 && two.attaches == 1,
                "read \(one.reads) and \(two.reads) times, attached \(one.attaches) and \(two.attaches) times")
        try settle(p)
        await p.until { reply.isBack }
    }

    /// Both are still being opened as one's bot asks, so neither has a mark yet, and both answers were put together before the question. No card
    /// comes up. Each attaches once more after its opening, and the card is in its own chat.
    @Test(arguments: Asked.allCases, [true, false]) func aQuestionWhileBothAreOpenedIsInItsOwnChatAfterwards(how: Asked, ofTheFirst: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        (one.holds, two.holds) = (true, true)
        defer { (one.holds, two.holds) = (false, false) }
        let a = try await begin(p, one), b = try await begin(p, two)
        await p.until { one.attaches == 1 && two.attaches == 1 }
        try ask(how, p, ofTheFirst ? one : two, ofTheFirst ? "one" : "two", reply)
        try await Task.sleep(for: .milliseconds(200))
        #expect(a.cards.isEmpty && b.cards.isEmpty && one.reads + two.reads == 0 && one.attaches == 1 && two.attaches == 1,
                "cards \(a.cards.count) and \(b.cards.count), read \(one.reads + two.reads) times, attached \(one.attaches) and \(two.attaches) times")
        (one.holds, two.holds) = (false, false)
        await p.until { one.attaches == 2 && two.attaches == 2 && !(a.cards.isEmpty && b.cards.isEmpty) }
        let its = ofTheFirst ? a : b, other = ofTheFirst ? b : a
        #expect(its.cards.map(\.id) == ["q-1"] && other.cards.isEmpty, "in its own \(its.cards.map(\.id)), in the other \(other.cards.map(\.id))")
        #expect(one.attaches == 2 && two.attaches == 2, "attached \(one.attaches) and \(two.attaches) times")
        try settle(p)
        if how == .request { await p.until { reply.isBack } }
    }

    /// Neither has a live id until its first attach is answered. A request that names none isn't theirs for that: it's for the chat it names by
    /// its stored id, a third one here, whose opening isn't answered yet either. The card is there, and nobody else reads its state again.
    @Test func aRequestWithoutALiveIDIsForTheChatItNames() async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), third = Side("default", mark: "three"), reply = Reply()
        (third.storedAs, third.liveID) = ("third", "third")
        let sides = [one, two, third]
        for side in sides { side.holds = true }
        defer { for side in sides { side.holds = false } }
        let a = try await begin(p, one), b = try await begin(p, two), c = try await begin(p, third, as: "third")
        await p.until { sides.allSatisfy { $0.attaches == 1 } }
        Task {
            let asks: JSONValue = .object(["stored_session_id": .string("third"), "question": .string("Keep the newest log?")])
            reply.said = await p.rt.answer(serverRequest: ServerRequest(id: "q-1", method: "clarify", params: asks))
            reply.isBack = true
        }
        try await Task.sleep(for: .milliseconds(200))
        for side in sides { side.holds = false }
        await p.until { !c.cards.isEmpty || reply.isBack }
        #expect(c.cards.map(\.id) == ["q-1"] && a.cards.isEmpty && b.cards.isEmpty, "in the third \(c.cards.map(\.id)), in the two \(a.cards.count + b.cards.count)")
        try await Task.sleep(for: .milliseconds(200))
        #expect(sides.map(\.attaches) == [1, 1, 1] && sides.map(\.reads) == [0, 0, 0], "attached \(sides.map(\.attaches)), read \(sides.map(\.reads)) times")
        p.rt.handle(batch: [try event("request.cancel", "three", ["id": .string("q-1"), "reason": .string("resolved")], in: "third")])
        await p.until { reply.isBack }
    }

    /// The gateway's word that it's there names no chat, but a mark of its own. Two whose openings have failed don't read their state again for
    /// it: they're tried again in their own time.
    @Test func theGatewaysReadyIsNobodysEvent() async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        (one.refusesAttach, two.refusesAttach) = (true, true)
        let a = try await begin(p, one), b = try await begin(p, two)
        await a.awaitResume()
        await b.awaitResume()
        try #require(a.runtimeID.isEmpty && b.runtimeID.isEmpty && !a.isResuming && !b.isResuming && one.attaches == 1 && two.attaches == 1,
                     "NOT TESTED: not two whose openings failed; attached \(one.attaches) and \(two.attaches) times")
        p.rt.handle(batch: [try event("gateway.ready", nil, ["session_authority": .bool(true), "replay_epoch": .string("ready")], in: "")])
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.rt.sessionAuthority && one.attaches == 1 && two.attaches == 1, "attached \(one.attaches) and \(two.attaches) times")
    }

    /// Closed and opened again beside the other, it's asked something under the mark it had before. That's its own question, so the mark of a
    /// closed one doesn't stop it: the card is there once the chat is open.
    @Test(arguments: [Asked.approval, .choice]) func aQuestionOfOneThatIsOpenedAgainIsInItAfterwards(how: Asked) async throws {
        let p = try gateway(), (one, two) = pair(first: "default")
        let a = try await open(p, one)
        let b = try await open(p, two)
        p.rt.closeChat(b)
        two.holds = true
        defer { two.holds = false }
        let c = try await begin(p, two)
        await p.until { two.attaches == 2 }
        try ask(how, p, two, "two", Reply())
        try await Task.sleep(for: .milliseconds(200))
        #expect(a.cards.isEmpty && c.cards.isEmpty && two.attaches == 2, "cards \(a.cards.count) and \(c.cards.count), attached \(two.attaches) times")
        two.holds = false
        await p.until { !a.cards.isEmpty || !c.cards.isEmpty }
        #expect(c.cards.map(\.id) == ["q-1"] && a.cards.isEmpty && one.attaches == 1,
                "in the first \(a.cards.map(\.id)), in the second \(c.cards.map(\.id)), the first attached \(one.attaches) times")
        try settle(p)
    }

    /// The second one's bot asks, and that chat is closed while the gateway is asked whose question it is: about the first, or already about
    /// this one. A closed chat isn't asked about, and shows nothing. The question stays open at the gateway.
    @Test(arguments: [true, false]) func aChatThatIsClosedMeanwhileTakesNoQuestion(whileItsOwnIsRead: Bool) async throws {
        let p = try gateway(), (one, two) = pair(first: "default"), reply = Reply()
        let a = try await open(p, one), b = try await open(p, two), read = whileItsOwnIsRead ? two : one
        read.holdsReads = true
        defer { read.holdsReads = false }
        request(p, two, reply)
        await p.until { read.reads == 1 }
        p.rt.closeChat(b)
        // Once more, to wait for it: the first one runs by itself.
        await b.close()
        read.holdsReads = false
        await p.until { reply.isBack || !b.cards.isEmpty }
        #expect(reply.isBack && reply.said == nil && a.cards.isEmpty && b.cards.isEmpty,
                "answered \(String(describing: reply.said)), cards \(a.cards.count) and \(b.cards.count)")
        #expect(two.reads == (whileItsOwnIsRead ? 1 : 0) && one.attaches == 1 && two.attaches == 1,
                "read \(two.reads) times, attached \(one.attaches) and \(two.attaches) times")
    }

    // MARK: One chat

    /// An ordinary chat that's being opened anew, and a gap in what it's sent comes meanwhile. It's mended by one more attach after the
    /// opening, never by one beside it, and that brings what the opening's own answer didn't have yet.
    @Test(arguments: [true, false]) func aGapDuringAnOpeningIsMendedAfterIt(onScreen: Bool) async throws {
        let p = try gateway(), side = Side("default", mark: "one")
        let c = try await open(p, side)
        if onScreen { c.cameOnScreen() }
        side.holds = true
        defer { side.holds = false }
        c.beginResume()
        await p.until { side.attaches == 2 }
        try #require(c.isResuming && side.attaches == 2, "NOT TESTED: it isn't being opened anew; attached \(side.attaches) times")
        side.stored = ["Apple"]
        // As the gateway says it: the mark stands in what it brings.
        p.rt.handle(batch: [try event("session.replay_gap", nil, ["replay_epoch": .string("one"), "latest_seq": .number(40)])])
        try await Task.sleep(for: .milliseconds(200))
        #expect(side.attaches == 2, "attached beside its opening, \(side.attaches) times in all")
        side.holds = false
        await p.until { side.attaches == 3 && replies(c) == ["Apple"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(side.attaches == 3 && !c.isResuming, "attached \(side.attaches) times, still being opened \(c.isResuming)")
        #expect(replies(c) == ["Apple"], "in the chat: \(replies(c))")
    }

    /// The same, and the gateway has no such chat any more. Nothing is attached then, and nothing of that gap stays. Two minutes later the chat
    /// is there again: it opens like any other, without a word of trouble, and its next gap is mended.
    @Test(arguments: [true, false]) func aGapDuringAnOpeningThatFindsNoChatLeavesNothing(onScreen: Bool) async throws {
        let p = try gateway(), side = Side("default", mark: "one"), clock = ReattachTests.ManualClock()
        side.stored = ["Before."]
        let c = try await open(p, side)
        c.reattachClock = clock.reattach
        if onScreen { c.cameOnScreen() }
        (side.holds, side.isGone) = (true, true)
        defer { side.holds = false }
        c.beginResume()
        await p.until { side.attaches == 2 }
        try #require(c.isResuming && side.attaches == 2, "NOT TESTED: it isn't being opened anew; attached \(side.attaches) times")
        let gap = try event("session.replay_gap", nil, ["replay_epoch": .string("one"), "latest_seq": .number(40)])
        p.rt.handle(batch: [gap])
        // Time for one beside the opening, which would find the chat gone too.
        try await Task.sleep(for: .milliseconds(200))
        side.holds = false
        await c.awaitResume()
        await clock.settle()
        await clock.advance(120)
        try #require(c.openFailure == .noSuchChat, "NOT TESTED: the chat was found; \(c.resumeError ?? "no error")")
        #expect(side.attaches == 2, "attached \(side.attaches) times")
        // Tapped again, and this opening fails for another reason: its trouble counts from now, and not from that gap two minutes ago.
        (side.isGone, side.refusesAttach) = (false, true)
        c.beginResume()
        await c.awaitResume()
        try #require(c.resumeError != nil && c.openFailure != .noSuchChat && side.attaches == 3, "NOT TESTED: it didn't fail so; attached \(side.attaches) times, \(c.resumeError ?? "no error")")
        #expect(c.reattachShow == .none, "it says \(c.reattachShow) at once")
        side.refusesAttach = false
        c.beginResume()
        #expect(c.reattachShow == .none, "it opens with \(c.reattachShow)")
        side.stored = ["Before.", "Apple"]
        await c.awaitResume()
        try #require(c.resumeError == nil && side.attaches == 4 && replies(c) == ["Before.", "Apple"], "NOT TESTED: it isn't open again; \(replies(c))")
        side.stored = ["Before.", "Apple", "Pear"]
        p.rt.handle(batch: [gap])
        await p.until { side.attaches == 5 && replies(c).count == 3 }
        #expect(side.attaches == 5 && replies(c) == ["Before.", "Apple", "Pear"], "attached \(side.attaches) times, in the chat: \(replies(c))")
    }
}
