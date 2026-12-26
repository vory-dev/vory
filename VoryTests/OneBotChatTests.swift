import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import UIKit
#endif

/// A tap on a bot opens its Bot Chat: one question for all who ask at once, and one open chat for each bot, whichever of its ids is
/// named (#725).
@MainActor
@Suite struct OneBotChatTests {
    /// One tap on a bot, and what came of it.
    @MainActor private final class Tap {
        /// The chat's id, "none", or why not. Nil while it waits.
        private(set) var said: String?
        private(set) var chat: ChatSession?
        init(_ p: TwoBots, on bot: String = "gizmo", _ attaches: Attaches) {
            Task {
                do {
                    chat = try await p.rt.botChat(of: bot)
                    if let c = chat, c.gatewayStandIn == nil {
                        // Before its opening has its first turn, or its attach would go to the real address.
                        if !c.runtimeID.isEmpty || !c.isResuming { Issue.record("NOT TESTED: its opening was under way already") }
                        c.gatewayStandIn = { [weak c] method, _ in
                            guard let c else { throw CancellationError() }
                            return try await attaches.answer(method, for: c)
                        }
                    }
                    said = chat?.storedID ?? "none"
                } catch { said = error.localizedDescription }
            }
        }
        /// Whether it's answered within 3 s.
        func isSoon() async throws -> Bool {
            for _ in 0..<300 where said == nil { try await Task.sleep(for: .milliseconds(10)) }
            return said != nil
        }
    }

    // MARK: The chat, none, or why not

    enum Known: CaseIterable, Sendable { case fresh, changedSince, away }

    /// It opens under the id it has now, and nobody waits for an answer, with a connection or without one. If something may have changed
    /// since, the list is read again behind it.
    @Test(arguments: Known.allCases) func aKnownOneOpensAtOnce(how: Known) async throws {
        let p = try TwoBots()
        p.store.bots = [("gizmo", "bc", "bc-2")]
        try await p.known()
        p.store.holds = true
        p.s.limit = 60
        if how == .changedSince { p.s.noteChange() }
        if how == .away {
            p.store.isOpen = false
            p.s.noteDropped()
        }
        let reads = p.store.reads, one = Tap(p, Attaches())
        defer { p.store.release() }
        #expect(try await one.isSoon(), "it waits; \(p.soFar)")
        #expect(one.said == "bc-2" && one.chat?.profile == "gizmo", "it said \(one.said ?? "nothing"); \(p.soFar)")
        for _ in 0..<300 where how == .changedSince && p.store.reads == reads { try await Task.sleep(for: .milliseconds(10)) }
        if how != .away { #expect(p.store.reads == reads + (how == .fresh ? 0 : 1), "\(p.soFar)") }
    }

    enum Without: CaseIterable, Sendable { case hasNone, keyMissing, notListed, unknownCall }

    /// It has none, or the gateway keeps none: that's no failure, and nothing opens.
    @Test(arguments: Without.allCases) func aBotWithoutOneHasNone(why: Without) async throws {
        let p = try TwoBots()
        switch why {
        case .hasNone: p.store.ada = .null
        case .keyMissing: p.store.ada = nil
        case .notListed: break
        case .unknownCall: p.store.list = .error(RPCError(code: RPCError.methodNotFound, message: "unknown method"))
        }
        let one = Tap(p, on: why == .notListed ? "nobody" : "ada", Attaches())
        await p.until { one.said != nil }
        #expect(one.said == "none" && p.rt.chats.isEmpty, "it said \(one.said ?? "nothing"); \(p.soFar)")
    }

    /// Two taps before the first list is in: one read, one chat, one attach.
    @Test func twoTapsAskOnceAndGetTheSameChat() async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.store.holds = true
        let one = Tap(p, attaches), two = Tap(p, attaches)
        await p.until { p.store.reads > 0 }
        for _ in 0..<50 { await Task.yield() }
        #expect(one.said == nil && two.said == nil && p.rt.chats.isEmpty, "\(p.soFar)")
        p.store.release()
        await p.until { one.said != nil && two.said != nil }
        let c = try #require(one.chat, "it said \(one.said ?? "nothing")")
        await c.awaitResume()
        #expect(two.chat === c && p.rt.chats.count == 1, "\(p.soFar)")
        #expect(p.store.reads == 1 && attaches.bots == ["gizmo"], "attached under \(attaches.bots); \(p.soFar)")
    }

    enum Failure: CaseIterable, Sendable { case error, silence, connectionGoes }

    /// No answer in this run: the tap says so, and opens nothing. The next one asks again.
    @Test(arguments: Failure.allCases) func withoutAnAnswerItSaysWhy(how: Failure) async throws {
        let p = try TwoBots()
        switch how {
        case .error: p.store.list = .error(RPCError(code: 5000, message: "no"))
        case .silence:
            p.store.list = .silence
            p.s.limit = 1
        case .connectionGoes: p.store.holds = true
        }
        let one = Tap(p, Attaches())
        if how == .connectionGoes {
            await p.until { p.store.reads > 0 }
            p.s.noteDropped()
        }
        #expect(try await one.isSoon(), "it waits; \(p.soFar)")
        #expect(one.said == "The gateway didn't answer. Try again." && p.rt.chats.isEmpty, "it said \(one.said ?? "nothing"); \(p.soFar)")
        p.store.release()
        p.store.list = nil
        p.s.limit = 10
        let next = Tap(p, Attaches())
        await p.until { next.said != nil }
        #expect(next.said == "bc", "then it said \(next.said ?? "nothing"); \(p.soFar)")
    }

    /// It had none, and has one now. With a connection the gateway is asked again; without one, what it said last counts, and at once.
    @Test(arguments: [true, false]) func oneThatHadNoneIsAskedAbout(connected: Bool) async throws {
        let p = try TwoBots(), its = p.store.ada
        p.store.ada = .null
        try await p.known()
        p.store.ada = its
        p.s.noteChange()
        p.store.isOpen = connected
        if !connected { p.store.holds = true }
        let reads = p.store.reads, one = Tap(p, on: "ada", Attaches())
        defer { p.store.release() }
        #expect(try await one.isSoon(), "it waits; \(p.soFar)")
        #expect(one.said == (connected ? "ada-bc" : "none") && p.store.reads == reads + (connected ? 1 : 0), "it said \(one.said ?? "nothing"); \(p.soFar)")
    }

    /// A chat that's only called that is another one.
    @Test func itNeverGoesByATitle() async throws {
        let p = try TwoBots()
        try await p.known()
        let other = try await p.open("c9", "Bot Chat", of: "gizmo", Attaches())
        await other.awaitResume()
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        #expect(one.said == "bc" && one.chat !== other && p.rt.chats.count == 2, "it said \(one.said ?? "nothing"); \(p.soFar)")
    }

    /// Two bots' Bot Chats can have one id: each bot gets its own.
    @Test func twoBotsUnderOneIDEachHaveTheirs() async throws {
        let p = try TwoBots()
        p.store.bots = [("gizmo", "ada-bc", "ada-bc")]
        BotRows.add(BotRows.Stores("ada-bc", ["ada": false, "gizmo": false]), for: p.host)
        #expect(await p.refusal("any") == nil)
        let one = Tap(p, on: "ada", Attaches())
        await p.until { one.said != nil }
        let two = Tap(p, on: "gizmo", Attaches())
        await p.until { two.said != nil }
        #expect(one.chat?.profile == "ada" && two.chat?.profile == "gizmo" && p.rt.chats.count == 2, "\(one.said ?? "nothing"), \(two.said ?? "nothing"); \(p.soFar)")
        // And neither goes for the other, as its page comes up.
        let its = try #require(one.chat), other = try #require(two.chat)
        await its.awaitResume()
        await other.awaitResume()
        visit(its)
        other.cameOnScreen()
        #expect(p.rt.chats.count == 2 && p.rt.chats.contains(where: { $0 === its }), "one is gone; \(p.soFar)")
    }

    // MARK: Whichever id is named

    /// The store has learned them one after the other.
    private func shortenedTwice() async throws -> TwoBots {
        let p = try TwoBots()
        for now in ["bc", "bc-1", "bc-2"] {
            p.store.bots = [("gizmo", "bc", now)]
            p.s.noteChange()
            #expect(await p.refusal("any") == nil)
        }
        try #require(p.s.bot(of: "bc") == "gizmo" && p.s.bot(of: "bc-1") == "gizmo" && p.s.bot(of: "bc-2") == "gizmo", "NOT TESTED: the store doesn't know them")
        return p
    }

    private nonisolated static let ids = ["bc", "bc-1", "bc-2"]

    /// A row, a link, a notification or a tap on the bot: it's the one that's open, whichever id it was opened under.
    @Test(arguments: Self.ids, Self.ids) func everyIDLeadsToTheOpenOne(its: String, named: String) async throws {
        let p = try await shortenedTwice()
        let c = try await p.open(its, "Bot Chat", of: "gizmo", Attaches())
        await c.awaitResume()
        #expect(p.rt.chatMeant(by: named, for: "gizmo") === c && p.rt.chatMeant(by: named, for: nil) === c, "\(p.soFar)")
        let again = try await p.rt.openChat(storedID: named, title: nil)
        if again !== c { again.gatewayStandIn = { _, _ in throw CancellationError() } }
        #expect(again === c && p.rt.chats.count == 1, "\(p.soFar)")
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        #expect(one.chat === c && p.rt.chats.count == 1, "it said \(one.said ?? "nothing"); \(p.soFar)")
    }

    /// On the older protocol a question for a chat that isn't open under that id opens it. The open one gets it instead.
    @Test func aQuestionUnderAnOlderIDComesUpInTheOpenOne() async throws {
        let p = try await shortenedTwice()
        let c = try await p.open("bc-2", "Bot Chat", of: "gizmo", Attaches())
        await c.awaitResume()
        let params: JSONValue = .object(["session_id": "elsewhere", "stored_session_id": "bc", "question": "Keep the newest log?"])
        let asked = Task { await p.rt.answer(serverRequest: ServerRequest(id: "q-1", method: "clarify", params: params)) }
        for _ in 0..<300 where c.cards.isEmpty && p.rt.chats.count == 1 { try await Task.sleep(for: .milliseconds(10)) }
        for other in p.rt.chats where other !== c { other.gatewayStandIn = { _, _ in throw CancellationError() } }
        #expect(c.cards.map(\.id) == ["q-1"] && p.rt.chats.count == 1, "its questions \(c.cards.map(\.id)); \(p.soFar)")
        for one in p.rt.chats { one.handle(event: GatewayEvent(type: "request.cancel", sessionID: one.runtimeID, payload: .object(["id": "q-1"]))) }
        _ = await asked.value
    }

    /// The gateway names another chat for the bot now. The one it named before is a chat of its own, open or not.
    @Test func aReplacedOneIsNotJoinedWithTheNewOne() async throws {
        let p = try TwoBots()
        p.store.bots = [("gizmo", "old", "old")]
        try #require(await p.refusal("any") == nil)
        let old = try await p.open("old", "Bot Chat", of: "gizmo", Attaches())
        await old.awaitResume()
        old.cameOnScreen()
        old.wentOffScreen()
        p.store.bots = [("gizmo", "bc", "bc")]
        p.s.noteChange()
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        // The old one is still known, so the tap opens that. The list is read again behind it, and the next tap has the new one.
        await p.until { p.s.bot(of: "bc") == "gizmo" }
        let next = Tap(p, Attaches())
        await p.until { next.said != nil }
        let new = try #require(next.chat, "it said \(next.said ?? "nothing")")
        await new.awaitResume()
        new.cameOnScreen()
        #expect(next.said == "bc" && new !== old && p.rt.chats.count == 2, "first \(one.said ?? "nothing"), then \(next.said ?? "nothing"); \(p.soFar)")
        #expect(p.rt.chatMeant(by: "old", for: "gizmo") === old, "\(p.soFar)")
    }

    // MARK: Of two, one is left

    /// The bot's chat, opened under two ids while nobody knew that it's one: both attached, under one live id. Then the store knows. `first`:
    /// what becomes of the first one before that; if nothing is given, a page of it came and went, as one of the other did.
    private func two(_ a: Attaches, _ b: Attaches, lines: LostAnswerTests.Lines? = nil, first: (@MainActor (ChatSession) -> Void)? = nil) async throws -> (p: TwoBots, old: ChatSession, new: ChatSession) {
        let p = try TwoBots(lines: lines)
        p.store.bots = [("gizmo", "bc", "bc-2")]
        let old = try await p.open("bc", "Logs", of: "gizmo", a), new = try await p.open("bc-2", "Logs", of: "gizmo", b)
        if !a.holds { await old.awaitResume() }
        await new.awaitResume()
        try #require(!p.s.isKnown && p.rt.chats.count == 2 && (a.holds || old.runtimeID == "live") && new.runtimeID == "live", "NOT TESTED: \(p.soFar)")
        if let first { first(old) } else { visit(old) }
        visit(new)
        try await p.known()
        try #require(p.rt.chats.count == 2, "NOT TESTED: one was gone before its page came; \(p.soFar)")
        return (p, old, new)
    }

    private func visit(_ c: ChatSession) {
        c.cameOnScreen()
        c.wentOffScreen()
    }

    /// The one whose page comes up stays, and the other goes. The one that stays has the gateway's events from then on. If it didn't before, it
    /// attaches once more, for what it hasn't heard.
    @Test(arguments: [true, false]) func theOneOnScreenStays(theFirst: Bool) async throws {
        let a = Attaches(), b = Attaches(), (p, old, new) = try await two(a, b)
        let stays = theFirst ? old : new, goes = theFirst ? new : old, its = theFirst ? a : b
        p.rt.setAttention(for: goes, needed: true)
        try #require(p.rt.needsAttention == [goes.storedID], "NOT TESTED: it has no mark")
        stays.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === stays, "\(p.soFar)")
        #expect(p.rt.chat(runtimeID: "live") === stays, "the events go to the one of \(p.rt.chat(runtimeID: "live")?.storedID ?? "nobody")")
        #expect(p.rt.needsAttention.isEmpty && p.rt.chatsWaiting.isEmpty, "marked: \(p.rt.needsAttention)")
        if !theFirst { await p.until { its.bots.count > 1 } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(its.bots.count == (theFirst ? 1 : 2), "attached \(its.bots.count) times")
    }

    /// `open` gives the one that stays, too.
    @Test func theNextTapHasTheOneThatStays() async throws {
        let (p, _, new) = try await two(Attaches(), Attaches())
        new.cameOnScreen()
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        #expect(one.chat === new && p.rt.chats.count == 1, "it said \(one.said ?? "nothing"); \(p.soFar)")
    }

    enum Reason: CaseIterable, Sendable { case onScreen, aboutToBeShown, unsentWords, voiceMode, waitedFor, modelQuestion, wordsUnread }

    /// Nothing is lost with it, and nobody who waits for it is left alone. Once that's over it goes, as the next page comes or goes.
    @Test(arguments: Reason.allCases) func theOtherOneStaysAsLongAsItIsNeeded(why: Reason) async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()) { c in
            if why != .aboutToBeShown { self.visit(c) }
            switch why {
            case .onScreen: c.cameOnScreen()
            case .aboutToBeShown: break
            case .unsentWords: c.unsent = [UnsentWords("Not gone yet")]
            case .voiceMode: c.keepsObserversLive = true
            case .waitedFor: c.openersWaiting += 1
            case .modelQuestion: c.offerModelConfirmation(.init(model: "big", provider: nil, message: "Sure?"), provider: nil, model: "big", token: "t")
            case .wordsUnread: c.banner = "The photo wasn't sent."
            }
        }
        new.cameOnScreen()
        #expect(p.rt.chats.count == 2 && p.rt.chats.contains(where: { $0 === old }), "it's gone; \(p.soFar)")
        // Whichever stays with it, the one on screen has the events.
        if why != .onScreen { #expect(p.rt.chat(runtimeID: "live") === new, "the events go to \(p.rt.chat(runtimeID: "live")?.storedID ?? "nobody")") }
        switch why {
        case .onScreen: old.wentOffScreen()
        case .aboutToBeShown: visit(old)
        case .unsentWords: old.unsent = []
        case .voiceMode: old.keepsObserversLive = false
        case .waitedFor: old.openersWaiting -= 1
        case .modelQuestion: old.cancelModelConfirmation()
        case .wordsUnread: old.banner = nil
        }
        new.wentOffScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    /// Files or words that haven't gone are found again: the one that holds them is the one that's meant, also while a page of the other is
    /// still on its way out.
    @Test(arguments: [true, false]) func theOneThatHoldsSomethingIsTheOneMeant(besideTheOther: Bool) async throws {
        let (p, old, new) = try await two(Attaches(), Attaches())
        new.unsent = [UnsentWords("Not gone yet")]
        if besideTheOther {
            old.cameOnScreen()
            new.cameOnScreen()
            #expect(p.rt.chat(runtimeID: "live") === new, "the events go to \(p.rt.chat(runtimeID: "live")?.storedID ?? "nobody")")
        }
        #expect(p.rt.chatMeant(by: "bc", for: "gizmo") === new, "\(p.soFar)")
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        #expect(one.chat === new, "it said \(one.said ?? "nothing"); \(p.soFar)")
        guard besideTheOther else { return }
        old.wentOffScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "\(p.soFar)")
    }

    /// Holds an answer back until it's opened.
    @MainActor private final class Gate {
        var isOpen = false
        private(set) var asked = 0
        func pass() async throws {
            asked += 1
            while !isOpen { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// The gateway is making it shorter, for minutes perhaps, and its banner may be closed by then. The other one doesn't know of it, and a
    /// second `/new` could go out from there: this one stays, and it's the one that's meant.
    @Test func theOneThatIsBeingMadeShorterStays() async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()), usual = old.gatewayStandIn, gate = Gate()
        old.gatewayStandIn = { method, params in
            if method == "slash.exec" {
                try await gate.pass()
                return .object(["output": "Done"])
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        old.readyStandIn = {}
        let typed = Task { _ = await old.send("/compact") }
        defer { gate.isOpen = true }
        await p.until { gate.asked == 1 }
        try #require(gate.asked == 1 && old.banner != nil, "NOT TESTED: no shortening is under way; \(p.soFar)")
        old.banner = nil
        new.cameOnScreen()
        #expect(p.rt.chats.contains { $0 === old }, "it's gone; \(p.soFar)")
        new.wentOffScreen()
        let one = Tap(p, Attaches())
        await p.until { one.said != nil }
        #expect(one.chat === old && p.rt.chats.count == 1, "it said \(one.said ?? "nothing"); \(p.soFar)")
        gate.isOpen = true
        await typed.value
    }

    /// A message waits in it until the gateway has the chat again, as the other's page comes up. It stays until that's over, and the message goes
    /// once.
    @Test func oneThatSendsStaysUntilItIsSent() async throws {
        let a = Attaches(), (p, old, new) = try await two(a, Attaches()), usual = old.gatewayStandIn, gate = Gate()
        gate.isOpen = true
        old.gatewayStandIn = { method, params in
            if method == "prompt.submit" {
                try await gate.pass()
                return .object(["status": "streaming"])
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        old.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: "live", payload: .object(["reason": "idle"])))
        a.holds = true
        let typed = Task { _ = await old.send("Hello") }
        defer { a.holds = false }
        await p.until { a.bots.count == 2 }
        try #require(old.holdsUnsent && !old.isResuming && gate.asked == 0, "NOT TESTED: no message waits; it holds \(old.holdsUnsent), opens \(old.isResuming), sent \(gate.asked) times; \(p.soFar)")
        new.cameOnScreen()
        #expect(p.rt.chats.contains { $0 === old }, "it's gone; \(p.soFar)")
        a.holds = false
        await typed.value
        await p.until { gate.asked == 1 && !old.holdsAnything }
        try await Task.sleep(for: .milliseconds(200))
        #expect(gate.asked == 1, "sent \(gate.asked) times")
        new.wentOffScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    enum Answer: CaseIterable, Sendable { case refused, refusedWhileTyping, refusedWithPicture, notAttached, unconfirmed, unknownNumber, noReason, notStored, cutOff, silence, taken }

    /// Its message is at the gateway as the other's page comes up, and it goes. Words that the gateway doesn't take stand in the other one's reply
    /// bar then, in front of what was typed there, and the banner says what's known of them. They're still there once that one is attached again,
    /// and nothing goes out a second time.
    @Test(arguments: Answer.allCases) func wordsThatWereNotTakenComeBackInTheOther(answer: Answer) async throws {
        let b = Attaches(), (p, old, new) = try await two(Attaches(), b), usual = old.gatewayStandIn, gate = Gate()
        p.rt.wordsCameBack = ComposerDrafts.comeBack
        old.gatewayStandIn = { method, params in
            if method == "prompt.submit" {
                try await gate.pass()
                switch answer {
                case .refused, .refusedWhileTyping, .refusedWithPicture: throw RPCError(code: 4009, message: "session busy")
                case .unconfirmed:
                    throw RPCError(code: 4090, message: "It may already be queued there.", data: JSONValue.object(["reason": "SESSION_OWNER_UNCONFIRMED"]))
                case .unknownNumber: throw RPCError(code: 4777, message: "something new")
                // A number that stands for several things, without a word on which.
                case .noReason: throw RPCError(code: 4001, message: "session not found")
                // The newer protocol has one number for all its reasons. One of them can come after the message was written down.
                case .notAttached: throw RPCError(code: 4001, message: "permission_denied", data: JSONValue.object(["reason": "permission_denied"]))
                case .notStored: throw RPCError(code: 4001, message: "storage_unavailable", data: JSONValue.object(["reason": "storage_unavailable"]))
                case .cutOff: throw SocketError.closed(code: 1006, reason: "")
                case .silence: throw SocketError.timeout("prompt.submit")
                case .taken: return .object(["status": "streaming"])
                }
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        let picture = FileManager.default.temporaryDirectory.appending(path: "came-back-\(UUID().uuidString).png")
        if answer == .refusedWithPicture {
            try Data("a picture".utf8).write(to: picture)
            old.staged = [AttachmentPreview(id: "logs", name: "logs.png", kind: .image, localURL: picture)]
        }
        let typed = Task { _ = await old.send("Hello", takingFiles: true) }
        defer {
            b.holds = false
            gate.isOpen = true
            ComposerDrafts.save("", for: new)
            try? FileManager.default.removeItem(at: picture)
        }
        await p.until { gate.asked == 1 }
        try #require(gate.asked == 1, "NOT TESTED: no message is at the gateway; \(p.soFar)")
        b.holds = true
        new.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
        gate.isOpen = true
        await typed.value
        b.holds = false
        await p.until { b.bots.count == 2 && !new.isResuming }
        #expect(b.bots.count == 2 && !new.isResuming, "the other one didn't attach again; \(p.soFar)")
        let said = new.banner, typing = answer == .refusedWhileTyping ? "And the cache" : ""
        let bar = new.takeUnsent(into: typing, quote: "", comingUp: false).words
        let words: String, line: String?
        switch answer {
        case .refused: (words, line) = ("Hello", "Your message wasn't sent. session busy")
        case .refusedWhileTyping: (words, line) = ("Hello\n\nAnd the cache", "Your message wasn't sent. session busy")
        case .refusedWithPicture: (words, line) = ("Hello", "Your message wasn't sent. session busy. You'll need to add its files again.")
        case .notAttached: (words, line) = ("Hello", "Your message wasn't sent. " + SocketError.notConnected.localizedDescription)
        case .unconfirmed, .unknownNumber, .noReason, .notStored, .cutOff, .silence:
            (words, line) = ("Hello", "Your message may not have been sent. Check the chat before you send it again.")
        case .taken: (words, line) = ("", nil)
        }
        #expect(bar == words, "the bar has \"\(bar)\"")
        #expect(said == line, "the banner says \(said ?? "nothing")")
        #expect(gate.asked == 1, "sent \(gate.asked) times")
    }

    /// The bot is deleted while a message of its chat is at the gateway: of the one that was left before that, or of one that's open until then.
    /// The words come back nowhere, and no draft is left of them.
    @Test(arguments: [true, false]) func aDeletedBotsWordsComeBackNowhere(wasLeft: Bool) async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()), usual = old.gatewayStandIn, gate = Gate(), words = "Hello " + UUID().uuidString
        p.rt.wordsCameBack = ComposerDrafts.comeBack
        old.gatewayStandIn = { method, params in
            if method == "prompt.submit" {
                try await gate.pass()
                throw RPCError(code: 4009, message: "session busy")
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        let typed = Task { _ = await old.send(words) }
        defer {
            gate.isOpen = true
            for c in [old, new] { ComposerDrafts.save("", for: c) }
        }
        await p.until { gate.asked == 1 }
        if wasLeft { new.cameOnScreen() }
        try #require(gate.asked == 1 && p.rt.chats.count == (wasLeft ? 1 : 2), "NOT TESTED: \(gate.asked) messages at the gateway; \(p.soFar)")
        // On the newer protocol one that has no subscription says nothing as it closes, so nobody waits for an answer here.
        p.rt.sessionAuthority = true
        p.rt.closeChats(ofDeletedBot: "gizmo")
        for c in [old, new] { await c.close() }
        #expect(p.rt.chats.isEmpty, "still open; \(p.soFar)")
        gate.isOpen = true
        await typed.value
        let drafts = [old, new].map { ComposerDrafts.load(for: $0) ?? "" }
        #expect(!drafts.contains { $0.contains(words) }, "the drafts have \(drafts)")
        #expect(old.unsent.isEmpty && new.unsent.isEmpty, "the bars have \((old.unsent + new.unsent).map(\.words))")
        #expect(old.banner == nil && new.banner == nil, "the banners say \([old, new].map { $0.banner ?? "nothing" })")
    }

    /// A chat whose bot nobody knows is on screen, under the Bot Chat's other id, while a message from the Bot Chat is at the gateway. It doesn't take
    /// that one's place, and hears nothing of its words when they aren't taken.
    @Test func wordsNeverGoToAnUnknownBotsChat() async throws {
        let p = try TwoBots(), gate = Gate(), words = "Hello " + UUID().uuidString
        p.store.bots = [("gizmo", "bc", "bc-2")]
        p.rt.wordsCameBack = ComposerDrafts.comeBack
        let its = try await p.open("bc", "Logs", of: "gizmo", Attaches()), usual = its.gatewayStandIn
        its.gatewayStandIn = { method, params in
            if method == "prompt.submit" {
                try await gate.pass()
                throw RPCError(code: 4009, message: "session busy")
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        await its.awaitResume()
        visit(its)
        try await p.known()
        p.rt.selectedProfile = nil
        let other = ChatSession(runtime: p.rt, storedID: "bc-2", title: "Logs")
        other.gatewayStandIn = { _, _ in .object([:]) }
        p.rt.registry.add(other)
        let typed = Task { _ = await its.send(words) }
        defer {
            gate.isOpen = true
            for c in [its, other] { ComposerDrafts.save("", for: c) }
        }
        await p.until { gate.asked == 1 }
        other.cameOnScreen()
        try #require(gate.asked == 1 && other.knownBot == nil && p.rt.chats.count == 2, "NOT TESTED: \(gate.asked) messages at the gateway, the other one's bot is \(other.knownBot ?? "not known"); \(p.soFar)")
        p.rt.keepOneBotChat(of: "gizmo")
        #expect(p.rt.chats.contains { $0 === its }, "it's gone; \(p.soFar)")
        gate.isOpen = true
        await typed.value
        #expect(other.unsent.isEmpty && other.banner == nil, "the other one has \(other.unsent.map(\.words)), its banner says \(other.banner ?? "nothing")")
        let draft = ComposerDrafts.load(for: other) ?? ""
        #expect(!draft.contains(words), "its draft has \"\(draft)\"")
    }

    enum Question: String, CaseIterable, Sendable { case approval, listedApproval, clarify, sudo, secret }

    /// The answer to a question is on its way from it as the other's page comes up, and it doesn't get through. The question is up in the other
    /// one, whose banner says so. What was typed can be a password: it's in no reply bar, draft, banner or row.
    @Test(arguments: Question.allCases) func anAnswerThatFailedIsNowhereToRead(to question: Question) async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()), theirs = old.gatewayStandIn, usual = new.gatewayStandIn, gate = Gate()
        p.rt.wordsCameBack = ComposerDrafts.comeBack
        let isListed = question == .listedApproval, method = isListed ? "approval" : question.rawValue, value = "made-up-value-9"
        let asks = JSONValue.object(["session_id": "live", "request_id": "r1", "question": "Which logs?", "command": "ls", "description": "List them", "prompt": "It needs a value"])
        new.gatewayStandIn = { called, params in
            guard let usual, case .object(var answer) = try await usual(called, params) else { throw CancellationError() }
            guard called == "session.resume" else { return .object(answer) }
            if isListed { answer["pending_approval"] = asks } else {
                answer["open_requests"] = .array([.object(["id": "ask-1", "method": .string(method), "params": asks])])
            }
            return .object(answer)
        }
        if isListed {
            old.gatewayStandIn = { called, params in
                if called == "approval.respond" {
                    try await gate.pass()
                    throw RPCError(code: 4009, message: "session busy")
                }
                guard let theirs else { throw CancellationError() }
                return try await theirs(called, params)
            }
            old.readyStandIn = {}
            await old.apply(snapshot: .object(["session_id": "live", "stored_session_id": .string(old.storedID), "messages": .array([]), "pending_approval": asks]))
        } else {
            old.readyStandIn = {
                try await gate.pass()
                throw SocketError.notConnected
            }
            Task { _ = await old.answer(serverRequest: ServerRequest(id: "ask-1", method: method, params: asks)) }
        }
        await p.until { old.cards.count == 1 }
        let card = try #require(old.cards.first, "NOT TESTED: no question is up; \(p.soFar)")
        let result: JSONValue = method == "approval" ? ["choice": "once"] : method == "clarify" ? ["answer": .string(value)] : ["value": .string(value)]
        let answering = Task { await old.respond(card: card, result: result) }
        defer {
            gate.isOpen = true
            ComposerDrafts.save("", for: new)
        }
        await p.until { gate.asked == 1 }
        try #require(gate.asked == 1, "NOT TESTED: no answer is on its way; \(p.soFar)")
        new.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
        gate.isOpen = true
        let end = await answering.value
        #expect(end == .notTaken, "it ended as \(end)")
        await p.until { !new.isResuming && !new.cards.isEmpty }
        #expect(new.cards.count == 1, "the other one shows \(new.cards.map(\.id))")
        #expect(new.banner == "Your answer may not have gone through.", "the banner says \(new.banner ?? "nothing")")
        let seen = [old, new].map { "\($0.unsent) \($0.items) \($0.queue) \($0.composerHistory) \($0.banner ?? "") \(ComposerDrafts.load(for: $0) ?? "")" }
        #expect(!seen.contains { $0.contains(value) }, "what was typed can be read")
        let back = new.unsent.map(\.words).filter { !$0.isEmpty }
        #expect(back.isEmpty, "the bar has \(back)")
    }

    /// A message's file is still going up from it as the other's page comes up. It stays until the gateway has that, and the message goes once.
    @Test func aFileOnItsWayKeepsTheChat() async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()), usual = old.gatewayStandIn, file = Gate(), message = Gate()
        message.isOpen = true
        old.gatewayStandIn = { method, params in
            if method == "file.attach" {
                try await file.pass()
                return .object(["ref_text": "[disk.log]"])
            }
            if method == "prompt.submit" {
                try await message.pass()
                return .object(["status": "streaming"])
            }
            guard let usual else { throw CancellationError() }
            return try await usual(method, params)
        }
        let log = FileManager.default.temporaryDirectory.appending(path: "on-its-way-\(UUID().uuidString).log")
        try Data("full".utf8).write(to: log)
        old.staged = [AttachmentPreview(id: "log", name: "disk.log", kind: .file, localURL: log)]
        let typed = Task { _ = await old.send("Look", takingFiles: true) }
        defer {
            file.isOpen = true
            try? FileManager.default.removeItem(at: log)
        }
        await p.until { file.asked == 1 }
        try #require(file.asked == 1 && message.asked == 0, "NOT TESTED: no file is going up; \(p.soFar)")
        new.cameOnScreen()
        #expect(p.rt.chats.contains { $0 === old }, "it's gone; \(p.soFar)")
        file.isOpen = true
        await typed.value
        #expect(message.asked == 1, "sent \(message.asked) times")
        new.wentOffScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    /// Attached under `live` and `mark` first, and as the gateway has the chat now each time after that.
    private func opened(_ id: String, _ p: TwoBots, _ attaches: Attaches, as live: String = "live", _ mark: String? = nil) async throws -> ChatSession {
        let c = try await p.open(id, "Logs", of: "gizmo", attaches), usual = c.gatewayStandIn
        c.gatewayStandIn = { method, params in
            guard let usual, case .object(var answer) = try await usual(method, params) else { throw CancellationError() }
            guard method == "session.resume" else { return .object(answer) }
            if attaches.bots.count == 1 { answer["session_id"] = .string(live) }
            if let mark {
                answer["replay_epoch"] = .string(attaches.bots.count == 1 ? mark : "now")
                answer["subscription_id"] = .string("sub-" + id)
            }
            return .object(answer)
        }
        await c.awaitResume()
        return c
    }

    /// Whether what the gateway sends for the chat gets to this one.
    private func hears(_ c: ChatSession, _ p: TwoBots) -> Bool {
        p.rt.handle(batch: [GatewayEvent(type: "session.title", sessionID: "live", payload: .object(["title": "Heard"]))])
        return c.title == "Heard"
    }

    /// The gateway was started anew between the two attaches, so one of the two live ids is over. Nobody here knows which: the one that stays
    /// attaches once more, and hears the gateway from then on. `itsOwn`: it's the one that stays whose id is over.
    @Test(arguments: [true, false], [true, false]) func oneOfTwoLiveIDsIsOver(itsOwn: Bool, theFirst: Bool) async throws {
        let p = try TwoBots(), a = Attaches(), b = Attaches(), oldIsOver = itsOwn == theFirst
        p.store.bots = [("gizmo", "bc", "bc-2")]
        let old = try await opened("bc", p, a, as: oldIsOver ? "earlier" : "live"), new = try await opened("bc-2", p, b, as: oldIsOver ? "live" : "earlier")
        let stays = theFirst ? old : new, its = theFirst ? a : b
        visit(old)
        visit(new)
        try await p.known()
        try #require(stays.runtimeID == (itsOwn ? "earlier" : "live") && old.runtimeID != new.runtimeID && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        stays.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === stays, "\(p.soFar)")
        await p.until { its.bots.count > 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(its.bots.count == 2, "attached \(its.bots.count) times")
        #expect(hears(stays, p), "it doesn't hear the gateway; it's attached as \(stays.runtimeID)")
    }

    /// On the newer protocol the live id stays, and the stream has another mark after a new start. Where the one that goes had another than the
    /// one that stays, that one attaches once more. The one that goes says nothing to the gateway: both have one live id, so a goodbye could end
    /// the one that stays.
    @Test(arguments: ["now", "earlier"]) func oneOfTwoStreamsIsOver(itsMark: String) async throws {
        let p = try TwoBots(), a = Attaches()
        p.rt.sessionAuthority = true
        p.store.bots = [("gizmo", "bc", "bc-2")]
        let old = try await opened("bc", p, a, as: "live", itsMark), new = try await opened("bc-2", p, Attaches(), as: "live", "now")
        visit(old)
        visit(new)
        try await p.known()
        try #require(old.stream == itsMark && new.stream == "now" && new.subscriptionID != nil && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        var said: [String] = []
        new.gatewayStandIn = { method, _ in said.append(method); return .object([:]) }
        old.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === old, "\(p.soFar)")
        if itsMark != "now" { await p.until { a.bots.count > 1 } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(a.bots.count == (itsMark == "now" ? 1 : 2), "attached \(a.bots.count) times")
        #expect(old.stream == "now", "its mark is \(old.stream ?? "none")")
        #expect(!said.contains("session.detach"), "the other one said \(said)")
    }

    /// On the older protocol, too, the one that goes says nothing: its goodbye is `session.close`, which ends the chat under that live id, and so
    /// the one that stays. It would go out on the connection itself, so that's where it's looked for.
    @Test(arguments: [true, false]) func theOneThatGoesDoesNotCloseTheChat(theFirst: Bool) async throws {
        let lines = LostAnswerTests.Lines(), (p, old, new) = try await two(Attaches(), Attaches(), lines: lines), stays = theFirst ? old : new
        await p.rt.socket.connect()
        await p.until { p.rt.socketState.isOpen }
        try #require(p.rt.socketState.isOpen && !p.rt.sessionAuthority && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        stays.cameOnScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === stays, "\(p.soFar)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(lines.asked("session.close").isEmpty, "it said \(lines.asked("session.close"))")
        // The one that stays says it once it's closed, so a goodbye does show here.
        p.rt.closeChat(stays)
        await p.until { !lines.asked("session.close").isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        let said = lines.asked("session.close").map { $0["session_id"]?.stringValue ?? "no chat" }
        #expect(said == ["live"], "said for \(said)")
    }

    /// Both hold something, so neither goes. The one whose page comes up takes the other's place and attaches once, and not with each visit after
    /// that, also where the two have different live ids.
    @Test(arguments: ["live", "earlier"]) func whereBothStayItAttachesOnce(theOthersID: String) async throws {
        let p = try TwoBots(), a = Attaches(), b = Attaches(), clock = ReattachTests.ManualClock()
        p.store.bots = [("gizmo", "bc", "bc-2")]
        let old = try await opened("bc", p, a, as: theOthersID), new = try await opened("bc-2", p, b)
        new.reattachClock = clock.reattach
        visit(old)
        visit(new)
        try await p.known()
        for c in [old, new] { c.unsent = [UnsentWords("Not gone yet")] }
        try #require(old.runtimeID == theOthersID && new.runtimeID == "live" && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        new.cameOnScreen()
        await p.until { b.bots.count > 1 }
        new.wentOffScreen()
        for _ in 2...5 {
            visit(new)
            try await Task.sleep(for: .milliseconds(50))
        }
        // One that was only put off would come now.
        await clock.advance(120)
        try await Task.sleep(for: .milliseconds(300))
        #expect(p.rt.chats.count == 2, "\(p.soFar)")
        #expect(a.bots.count == 1 && b.bots.count == 2, "the one attached \(b.bots.count) times, the other \(a.bots.count) times")
        #expect(hears(new, p), "it doesn't hear the gateway")
    }

    /// The gateway let go the one that comes up. It attaches once, and nothing is left of that.
    @Test func oneThatWasLetGoIsAttachedAgain() async throws {
        let b = Attaches(), (p, _, new) = try await two(Attaches(), b)
        new.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: "live", payload: .object(["reason": "idle"])))
        try #require(new.bannerKind == .letGo && b.bots.count == 1, "NOT TESTED: it wasn't let go; \(p.soFar)")
        new.cameOnScreen()
        await p.until { b.bots.count > 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(b.bots.count == 2 && new.banner == nil, "attached \(b.bots.count) times, and it says \(new.banner ?? "nothing")")
        #expect(p.rt.chats.count == 1 && hears(new, p), "it doesn't hear the gateway; \(p.soFar)")
    }

    /// A page has asked for it and isn't up yet, and it was on screen before. It stays for that page, and goes once the page has come and gone.
    @Test func oneThatAPageHasAskedForStays() async throws {
        let (p, old, new) = try await two(Attaches(), Attaches())
        let asked = try await p.rt.openChat(storedID: "bc", title: "Logs", profile: "gizmo")
        try #require(asked === old && !old.isOnScreen && p.rt.chats.count == 2, "NOT TESTED: the page gets the other one; \(p.soFar)")
        new.cameOnScreen()
        #expect(p.rt.chats.contains { $0 === old }, "it's gone; \(p.soFar)")
        visit(old)
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    /// A page asks for its chat again each time it comes back into view. Nobody waits for the chat then once that page has gone.
    @Test func oneAskedForOnScreenIsNotWaitedFor() async throws {
        let (p, old, new) = try await two(Attaches(), Attaches())
        new.openersWaiting += 1
        old.cameOnScreen()
        let asked = try await p.rt.openChat(storedID: "bc", title: "Logs", profile: "gizmo")
        new.openersWaiting -= 1
        new.cameOnScreen()
        try #require(asked === old && old.isOnScreen && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        old.wentOffScreen()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    /// One that was left says nothing more to the gateway, whoever closes it afterward: the one that stayed can have the same live id.
    @Test(arguments: [true, false]) func oneThatWasLeftIsNotClosedThere(wasLeft: Bool) async throws {
        let p = try TwoBots()
        p.rt.sessionAuthority = true
        let c = try await p.open("c1", "Logs", of: "ada", Attaches()), usual = c.gatewayStandIn
        var said: [String] = []
        c.gatewayStandIn = { method, params in
            said.append(method)
            guard let usual, case .object(var answer) = try await usual(method, params) else { throw CancellationError() }
            if method == "session.resume" { answer["subscription_id"] = "sub-1" }
            return .object(answer)
        }
        await c.awaitResume()
        try #require(c.subscriptionID == "sub-1", "NOT TESTED: it isn't attached; \(p.soFar)")
        if wasLeft { c.leave() }
        await c.close()
        #expect(said.contains("session.detach") == !wasLeft, "it said \(said)")
    }

    // MARK: Which chat a page counts for

    /// Another chat takes the place of the page's. That one is on screen before the page's own stops being it: with neither there it could be the
    /// spare one, and go.
    @Test func thePagesNextChatIsUpBeforeTheLastOneGoes() async throws {
        let (p, old, new) = try await two(Attaches(), Attaches()), page = ConversationPageLifecycle()
        old.unsent = [UnsentWords("Not gone yet")]
        new.openersWaiting += 1
        page.show(old)
        new.openersWaiting -= 1
        try #require(old.isOnScreen && !new.isOnScreen && p.rt.chats.count == 2, "NOT TESTED: \(p.soFar)")
        page.show(new)
        #expect(p.rt.chats.contains { $0 === new }, "it's gone; \(p.soFar)")
        #expect(new.isOnScreen && !old.isOnScreen, "on screen: \(p.rt.chats.filter(\.isOnScreen).map(\.storedID))")
    }

    /// However often it comes up, a page counts once, and only for the chat it has now.
    @Test func aPageCountsOnce() async throws {
        let p = try TwoBots(), one = try await p.open("c1", "Logs", of: "ada", Attaches()), two = try await p.open("c2", "Logs", of: "ada", Attaches())
        let page = ConversationPageLifecycle()
        page.show(one)
        page.show(one)
        #expect(one.isOnScreen && page.counted === one)
        page.show(two)
        #expect(!one.isOnScreen && two.isOnScreen && page.counted === two, "one \(one.isOnScreen), two \(two.isOnScreen)")
        let gone = page.hide()
        #expect(gone === two, "it gives back \(gone?.storedID ?? "none")")
        #expect(!two.isOnScreen && page.counted == nil)
        // Another page shows it. This one has gone already, and doesn't count for it any more.
        two.cameOnScreen()
        let again = page.hide()
        #expect(two.isOnScreen && again == nil, "it gives back \(again?.storedID ?? "none")")
    }

    /// One that's still being opened is left to it, and looked at once it's done.
    @Test func oneThatIsBeingOpenedGoesAfterwards() async throws {
        let a = Attaches()
        a.holds = true
        let (p, old, new) = try await two(a, Attaches())
        defer { a.holds = false }
        // Before a page of either is up, the one that's attached is meant.
        #expect(p.rt.chatMeant(by: "bc", for: "gizmo") === new, "\(p.soFar)")
        new.cameOnScreen()
        #expect(p.rt.chats.count == 2 && old.isResuming, "it's gone; \(p.soFar)")
        a.holds = false
        await old.awaitResume()
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === new, "it's still there; \(p.soFar)")
    }

    #if os(iOS)
    @MainActor @Observable fileprivate final class Path { var over: [Int] = [] }
    /// The page of the chat's older id, and what lies over it.
    fileprivate struct Pages: View {
        @Bindable var path: Path
        var body: some View {
            NavigationStack(path: $path.over) {
                ConversationView(route: ChatRoute(storedID: "bc", title: "Logs", profile: "gizmo"))
                    .navigationDestination(for: Int.self) { _ in Text("Over it") }
            }
        }
    }

    /// Which chat a page came up with.
    @MainActor private final class First { var chat: ChatSession? }

    /// `asItComesUp`: done as the page has just come up with its first chat, before it opens anything.
    private func putUp(_ path: Path, _ p: TwoBots, asItComesUp: (@MainActor @Sendable () -> Void)? = nil) throws -> (AppModel, UIWindow) {
        let m = AppModel(), scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        m.useForTests(p.rt)
        m.selectedTab = .chats
        if let asItComesUp { withObservationTracking { _ = m.visibleChat } onChange: { MainActor.assumeIsolated { asItComesUp() } } }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: Pages(path: path).environment(m))
        window.isHidden = false
        return (m, window)
    }

    /// The page of the older id's chat is up, and the newer one is kept from going meanwhile.
    private func shown(_ path: Path, _ p: TwoBots, _ old: ChatSession, _ new: ChatSession) async throws -> (AppModel, UIWindow) {
        // Else it would go as the page comes up.
        new.openersWaiting += 1
        let (m, window) = try putUp(path, p)
        await p.until { p.rt.chats.contains { $0.isOnScreen } }
        guard old.isOnScreen, !new.isOnScreen, p.rt.chats.count == 2 else {
            close(window)
            throw NotShown(description: "NOT TESTED: the page has the other one; \(p.soFar)")
        }
        return (m, window)
    }
    private struct NotShown: Error, CustomStringConvertible { let description: String }
    private func close(_ window: UIWindow) {
        window.rootViewController = nil
        window.isHidden = true
    }

    /// A page's chat went while another page lay over it: the page comes back with the one that's left.
    @Test func aPageThatComesBackHasTheOneThatStayed() async throws {
        let path = Path(), (p, old, new) = try await two(Attaches(), Attaches()) { _ in }
        let (m, window) = try await shown(path, p, old, new)
        defer { close(window) }
        path.over = [1]
        await p.until { !old.isOnScreen }
        try #require(!old.isOnScreen, "NOT TESTED: the page never left")
        new.openersWaiting -= 1
        new.cameOnScreen()
        try #require(p.rt.chats.count == 1 && p.rt.chats.first === new, "NOT TESTED: its chat didn't go; \(p.soFar)")
        path.over = []
        await p.until { m.visibleChat === new }
        #expect(m.visibleChat === new && !old.isOnScreen, "it shows \(m.visibleChat?.storedID ?? "nothing"); \(p.soFar)")
        new.wentOffScreen()
        #expect(new.isOnScreen, "the page that shows it doesn't count for it")
    }

    /// The page comes up with the one and is given the other as it opens its chat, because another page shows that one by then and it holds
    /// something. The page counts for that one from then on, and for no other.
    @Test func aPageCountsForTheChatItIsGiven() async throws {
        let path = Path(), (p, old, new) = try await two(Attaches(), Attaches()) { _ in }
        new.openersWaiting += 1
        // Set again as the page asks for its chat and gets this one.
        new.wantedAnyway = false
        let first = First()
        let (m, window) = try putUp(path, p) {
            first.chat = old.isOnScreen ? old : new
            new.unsent = [UnsentWords("Not gone yet")]
            new.cameOnScreen()
        }
        defer { close(window) }
        await p.until { first.chat != nil && new.wantedAnyway }
        try #require(first.chat === old && new.wantedAnyway, "NOT TESTED: the page came up with the other one, or wasn't given it; \(p.soFar)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.visibleChat === new && !old.isOnScreen, "it shows \(m.visibleChat?.storedID ?? "nothing"), and the first one counts as on screen: \(old.isOnScreen)")
        // The other page goes.
        new.wentOffScreen()
        #expect(new.isOnScreen, "the page that shows it doesn't count for it")
        path.over = [1]
        await p.until { !new.isOnScreen }
        #expect(!new.isOnScreen && !old.isOnScreen, "the page has gone, and still counts")
        new.openersWaiting -= 1
    }

    /// Does `then` right after a page put `chat` into view, ahead of the next drawing.
    private func rightAfter(_ m: AppModel, has chat: ChatSession, _ then: @escaping @MainActor @Sendable () -> Void) {
        withObservationTracking { _ = m.visibleChat } onChange: {
            MainActor.assumeIsolated { rightAfter(m, has: chat, then) }
            Task { @MainActor in if m.visibleChat === chat { then() } }
        }
    }

    /// The page goes right after it was given the other one. That one's edit ends, and it isn't the chat in view any more.
    @Test func aPageThatGoesAtOnceLeavesTheChatItWasGiven() async throws {
        let path = Path(), (p, old, new) = try await two(Attaches(), Attaches()) { _ in }
        new.openersWaiting += 1
        let first = First(), given = First()
        let (m, window) = try putUp(path, p) {
            first.chat = old.isOnScreen ? old : new
            new.unsent = [UnsentWords("Not gone yet")]
            new.items = [TranscriptItem(id: "u1", kind: .user(text: "Clear the old logs", attachments: []))]
            new.beginEdit("u1")
            new.cameOnScreen()
        }
        defer { close(window) }
        rightAfter(m, has: new) {
            if new.editingID != nil { given.chat = new }
            window.rootViewController = nil
        }
        await p.until { given.chat != nil }
        try #require(first.chat === old && given.chat === new, "NOT TESTED: the page came up with the other one, or wasn't given it; \(p.soFar)")
        await p.until { m.visibleChat == nil && new.editingID == nil }
        #expect(m.visibleChat == nil && new.editingID == nil, "in view: \(m.visibleChat?.storedID ?? "none"), its edit: \(new.editingID ?? "over")")
        new.openersWaiting -= 1
        new.wentOffScreen()
    }

    /// Another page shows the other one, which is the one that's meant now. This page comes back, asks for its chat again, and keeps the
    /// one it shows.
    @Test func aPageThatShowsItsChatKeepsIt() async throws {
        let path = Path(), (p, old, new) = try await two(Attaches(), Attaches()) { _ in }
        let (m, window) = try await shown(path, p, old, new)
        defer { close(window) }
        new.cameOnScreen()
        new.unsent = [UnsentWords("Not gone yet")]
        old.openersWaiting += 1
        path.over = [1]
        await p.until { !old.isOnScreen }
        try #require(!old.isOnScreen && p.rt.chats.count == 2, "NOT TESTED: the page never left, or its chat went; \(p.soFar)")
        // Set again as somebody asks for it.
        new.wantedAnyway = false
        path.over = []
        await p.until { new.wantedAnyway }
        try #require(new.wantedAnyway, "NOT TESTED: the page didn't ask for its chat again, or got its own; \(p.soFar)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.visibleChat === old && old.isOnScreen, "it shows \(m.visibleChat?.storedID ?? "nothing"); \(p.soFar)")
        old.openersWaiting -= 1
    }
    #endif

    // MARK: Is all of it here?

    enum Lacks: CaseIterable, Sendable { case nothing, olderProtocol, opening, missedEvents, letGo, connection, notOpened, closed }

    /// Whether the thread here is the whole chat, so that a copy of it may be kept.
    @Test(arguments: Lacks.allCases) func aThreadIsCompleteOnlyWithNothingMissed(what: Lacks) async throws {
        let p = try TwoBots(), attaches = Attaches()
        p.rt.sessionAuthority = what != .olderProtocol
        attaches.holds = what == .opening
        attaches.isGone = what == .notOpened
        defer { attaches.holds = false }
        let c = try await p.open("c1", "Logs", of: "ada", attaches), usual = c.gatewayStandIn
        c.gatewayStandIn = { method, params in
            guard let usual, case .object(var answer) = try await usual(method, params) else { throw CancellationError() }
            if method == "session.resume" { answer["subscription_id"] = "sub-1" }
            return .object(answer)
        }
        if what != .opening { await c.awaitResume() } else { await p.until { !attaches.bots.isEmpty } }
        switch what {
        case .nothing, .olderProtocol, .opening, .notOpened: break
        case .missedEvents: c.noteReplayGap()
        case .letGo: c.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: c.runtimeID, payload: .object(["reason": "idle"])))
        case .connection: c.socketWent()
        case .closed: c.leave()
        }
        #expect(c.isComplete == (what == .nothing), "attached as \(c.subscriptionID ?? "nobody"), opening \(c.isResuming), \(c.resumeError ?? "no error")")
    }
}
