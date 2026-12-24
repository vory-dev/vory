import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Several attaches of one chat (`session.resume`) can be out at once: as it opens, a reconnect's try, the one on the way back
/// to the app. Only the one sent last counts. An older one's answer was applied all the same, also when it was here already
/// and its rows were still being made: its thread and its live id came over the chat, and the chat read as attached, while
/// the newer one was on its way.
@MainActor @Suite struct NewestAttachTests {
    /// How a call that its caller gave up on ends. The first two are the socket's own words for it: during the call, and while
    /// it still waits for the connection.
    enum GivenUp: CaseIterable, Sendable {
        case duringTheCall, beforeTheConnection, asItself
        var error: SocketError {
            switch self {
            case .duringTheCall: .timeout("session.resume (cancelled)")
            case .beforeTheConnection: .timeout("gateway.ready (cancelled)")
            case .asItself: .cancelled
            }
        }
    }

    /// The gateway's side: every attach waits until the test answers it, by its number from 1.
    @MainActor private final class Gateway {
        private var out: [Int: CheckedContinuation<JSONValue, Error>] = [:]
        private(set) var sent = 0
        private(set) var usageAsked = 0
        /// What went out and what came of each, in order. The older one's answer is good wherever it says "answered".
        private(set) var attaches: [String] = []
        /// The calls a message makes, in order, each with the live id it went to.
        private(set) var messageCalls: [String] = []
        let stored: String
        let givenUp: GivenUp
        init(stored: String = "s1", givenUp: GivenUp = .duringTheCall) { self.stored = stored; self.givenUp = givenUp }

        func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
            if method == "session.usage" { usageAsked += 1 }
            if ["file.attach", "prompt.submit"].contains(method) { messageCalls.append("\(method) to \(params["session_id"]?.stringValue ?? "none")") }
            if method == "file.attach" { return .object(["ref_text": "[disk.log]"]) }
            guard method == "session.resume" else { return .object([:]) }
            sent += 1
            let n = sent
            attaches.append("\(n) sent")
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { out[n] = $0 }
            } onCancel: {
                Task { @MainActor in self.end(n, .failure(self.givenUp.error), "given up on") }
            }
        }

        func answer(_ n: Int, running: Bool = false) { end(n, .success(NewestAttachTests.snapshot(n, of: stored, running: running)), "answered") }
        func refuse(_ n: Int, _ error: Error = SocketError.closed(code: 1011, reason: "server error")) { end(n, .failure(error), "refused") }
        /// The connection is lost: the chat hears of it, and every call that's out ends.
        func loseTheConnection(_ c: ChatSession) {
            attaches.append("connection lost")
            c.socketWent()
            for n in out.keys.sorted() { end(n, .failure(SocketError.notConnected), "ended with it") }
        }
        /// No call is left waiting when a test ends.
        func refuseTheRest() { for n in Array(out.keys) { refuse(n) } }

        private func end(_ n: Int, _ with: Result<JSONValue, Error>, _ how: String) {
            guard let call = out.removeValue(forKey: n) else { return }
            attaches.append("\(n) \(how)")
            call.resume(with: with)
        }
    }

    /// Each attach's answer has a live id and a reply of its own.
    private static func snapshot(_ n: Int, of stored: String, running: Bool) -> JSONValue {
        let messages: [JSONValue] = [.object(["role": "user", "text": "Check the disk"]), .object(["role": "assistant", "text": .string("Answer \(n)")])]
        return .object(["session_id": .string("live-\(n)"), "stored_session_id": .string(stored), "running": .bool(running), "messages": .array(messages)])
    }

    private func chat(_ g: Gateway, _ gate: SnapshotBuildGate? = nil) throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let c = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: g.stored, title: nil)
        c.gatewayStandIn = { method, params in try await g.call(method, params) }
        c.beforeSnapshotRows = gate?.step
        return c
    }

    private func replies(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .assistant(let t, _, _) = $0.kind { return t }; return nil }
    }

    /// Neither opening, nor with an opening that failed, nor in trouble.
    private func isAttached(_ c: ChatSession) -> Bool { !c.isResuming && c.resumeError == nil && !c.needsReattach }

    /// Waits until `done`, 5 s at most. One that runs out fails there and says what there was by then.
    private func until(_ g: Gateway, _ c: ChatSession, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        guard !done() else { return }
        Issue.record("""
            Waited 5 s. By then: attaches \(g.attaches), usage asked \(g.usageAsked) times, a message's calls \(g.messageCalls), \
            the thread \(replies(c)), live id "\(c.runtimeID)", \(c.isResuming ? "opening" : "not opening"), \
            \(isAttached(c) ? "attached" : "not attached"), \(c.isBuildingSnapshot ? "rows being made" : "no rows being made"), \
            files \(c.staged.map(\.name)), opening's error "\(c.resumeError ?? "none")", banner "\(c.banner ?? "none")"
            """, sourceLocation: place)
    }

    /// Time for an answer that must change nothing to have changed something.
    private func aMoment(_ g: Gateway, _ c: ChatSession, at place: SourceLocation = #_sourceLocation) async {
        try? await Task.sleep(for: .milliseconds(150))
        await until(g, c, at: place) { !c.isBuildingSnapshot }
    }

    @MainActor private final class Flag { var on = false }

    /// Whether `task` ends soon.
    private func ends(_ task: Task<Void, Never>, _ g: Gateway, _ c: ChatSession, at place: SourceLocation = #_sourceLocation) async -> Bool {
        let ended = Flag()
        Task { await task.value; ended.on = true }
        await until(g, c, at: place) { ended.on }
        return ended.on
    }

    /// Where an attach goes out while an older one's answer is being applied.
    enum Place: CaseIterable, Sendable { case opening, trigger, reconnect, away }

    /// The older one's answer is here, and its rows are being made, when a newer attach goes out. The four places that start
    /// one, the way back from away among them.
    @Test(arguments: Place.allCases)
    func anAnswerWhoseRowsAreBeingMadeChangesNothingAnymore(place: Place) async throws {
        let g = Gateway(), gate = SnapshotBuildGate(), c = try chat(g, gate)
        let older = Task { await c.reattachAfterReconnect() }
        await until(g, c) { g.sent == 1 }
        g.answer(1)
        await gate.begun(1)
        await gate.release(1)
        switch place {
        case .opening: c.beginResume()
        case .trigger: c.reattachNow()
        case .reconnect: Task { await c.reattachAfterReconnect() }
        case .away:
            c.wentAwayForReattach()
            c.cameBackForReattach()
            c.reattachNow()
        }
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        await gate.release(0)
        await aMoment(g, c)
        #expect(replies(c) == [], "the older answer's thread came into the chat")
        #expect(!isAttached(c), "the chat reads as attached by the older answer")
        g.answer(2)
        await until(g, c) { replies(c) == ["Answer 2"] }
        #expect(replies(c) == ["Answer 2"] && c.runtimeID == "live-2")
        #expect(await ends(older, g, c))
        g.refuseTheRest()
    }

    /// The older one's answer comes once the newer attach is out: before the newer one's own answer, or after it.
    @Test(arguments: [false, true])
    func anAnswerToAnOlderAttachChangesNothing(newestAnsweredFirst: Bool) async throws {
        let g = Gateway(), c = try chat(g)
        let older = Task { await c.reattachAfterReconnect() }
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        if newestAnsweredFirst {
            g.answer(2)
            await until(g, c) { replies(c) == ["Answer 2"] }
        }
        g.answer(1)
        await aMoment(g, c)
        #expect(replies(c) == (newestAnsweredFirst ? ["Answer 2"] : []))
        #expect(c.runtimeID == (newestAnsweredFirst ? "live-2" : ""), "the chat took the older answer's live id")
        g.answer(2)
        await until(g, c) { replies(c) == ["Answer 2"] }
        #expect(replies(c) == ["Answer 2"] && c.runtimeID == "live-2" && !c.needsReattach)
        #expect(await ends(older, g, c))
        g.refuseTheRest()
    }

    /// The events that came while the older answer's rows were being made are handled though it's dropped, in their order.
    @Test func theEventsHeldMeanwhileAreHandledInTheirOrder() async throws {
        let g = Gateway(), gate = SnapshotBuildGate(), c = try chat(g, gate)
        let older = Task { await c.reattachAfterReconnect() }
        await until(g, c) { g.sent == 1 }
        g.answer(1)
        await gate.begun(1)
        await gate.release(1)
        for words in ["One", ", two", ", three"] {
            c.handle(event: GatewayEvent(type: "message.delta", sessionID: "live-1", payload: .object(["text": .string(words)])))
        }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        #expect(replies(c) == [], "held")
        await gate.release(0)
        await until(g, c) { replies(c) == ["One, two, three"] }
        #expect(replies(c) == ["One, two, three"])
        g.answer(2)
        await until(g, c) { replies(c) == ["Answer 2"] }
        #expect(replies(c) == ["Answer 2"] && !c.isRunning)
        #expect(await ends(older, g, c))
        g.refuseTheRest()
    }

    /// The opening's answer comes while a newer attach is out: the chat is still opening, and is up with the newest one's.
    @Test func anOpeningWaitsForTheNewestAttach() async throws {
        let g = Gateway(), c = try chat(g)
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        #expect(c.isResuming && replies(c) == [], "the opening ended with the older answer")
        g.answer(2)
        await until(g, c) { !c.isResuming && !c.needsReattach }
        #expect(!c.isResuming && c.resumeError == nil && !c.needsReattach)
        #expect(replies(c) == ["Answer 2"] && c.runtimeID == "live-2")
        g.refuseTheRest()
    }

    /// A newer trigger ends the try the opening waits for, which isn't a failure: the opening goes on with the newer one.
    @Test func anOpeningGoesOnWaitingWhenANewerTryTakesOver() async throws {
        let g = Gateway(), c = try chat(g)
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        c.reattachNow()
        await until(g, c) { g.sent == 3 }
        try #require(g.sent == 3)
        // Past the second a waiting one is given.
        try? await Task.sleep(for: .seconds(1.3))
        #expect(c.isResuming && c.resumeError == nil && replies(c) == [], "the opening ended with a try that a newer one took over")
        g.answer(3)
        await until(g, c) { !c.isResuming && !c.needsReattach }
        #expect(!c.isResuming && c.resumeError == nil && !c.needsReattach)
        #expect(replies(c) == ["Answer 3"] && c.runtimeID == "live-3")
        g.refuseTheRest()
    }

    /// The try the opening waits for ends and no newer one comes, the chat's page left or the app gone away: the opening
    /// doesn't wait for ever. It hears that no answer came, however the call that was given up on ends.
    @Test(arguments: [false, true], GivenUp.allCases)
    func anOpeningIsToldWhenNoNewerTryComes(away: Bool, givenUp: GivenUp) async throws {
        let g = Gateway(givenUp: givenUp), c = try chat(g)
        c.cameOnScreen()
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        if away { c.wentAwayForReattach() } else { c.wentOffScreen() }
        await until(g, c) { !c.isResuming }
        #expect(!c.isResuming, "the opening waits on for nothing")
        #expect(c.resumeError == "Timed out waiting for session.resume.")
        #expect(g.attaches == ["1 sent", "2 sent", "1 answered", "2 given up on"])
        #expect(!isAttached(c) && replies(c) == [])
        g.refuseTheRest()
    }

    /// The page is left and the try ended before the opening's own answer comes. That answer doesn't count, but a newer try
    /// often follows at once: the opening waits a second for it. The page comes back in that second, or it doesn't.
    @Test(arguments: [false, true])
    func anAnswerAfterTheNewestWasGivenUpOnWaitsForTheNextTry(back: Bool) async throws {
        let g = Gateway(), c = try chat(g)
        c.cameOnScreen()
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        c.wentOffScreen()
        await until(g, c) { g.attaches.last == "2 given up on" }
        let answered = Date()
        g.answer(1)
        try? await Task.sleep(for: .milliseconds(150))
        let opening = c.isResuming, wrong = c.resumeError, took = Date().timeIntervalSince(answered)
        try #require(took < 0.9, "NOT TESTED: the second was over before it was looked at (\(took) s)")
        #expect(opening && wrong == nil && replies(c) == [], "the opening ended at once: error \(wrong ?? "none"), the thread \(replies(c))")
        if back {
            c.cameOnScreen()
            await until(g, c) { g.sent == 3 }
            #expect(g.attaches == ["1 sent", "2 sent", "2 given up on", "1 answered", "3 sent"])
            g.answer(3)
        }
        await until(g, c) { !c.isResuming && isAttached(c) == back }
        #expect(c.resumeError == (back ? nil : "Timed out waiting for session.resume."))
        #expect(isAttached(c) == back && replies(c) == (back ? ["Answer 3"] : []) && c.runtimeID == (back ? "live-3" : ""))
        g.refuseTheRest()
    }

    /// The gateway has no such chat, and the page is left in the same moment: the opening that waited for that try hears what the
    /// gateway said, not that no answer came.
    @Test func whatTheGatewaySaidIsHeardAlsoWhenThePageIsLeftThen() async throws {
        let g = Gateway(), c = try chat(g)
        c.cameOnScreen()
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        // One after the other with nothing between them: the try is ended with the answer already here.
        g.refuse(2, RPCError(code: 4007, message: "session not found"))
        c.wentOffScreen()
        await until(g, c) { !c.isResuming }
        #expect(g.attaches == ["1 sent", "2 sent", "1 answered", "2 refused"])
        #expect(c.resumeError == "session not found", "the opening heard: \(c.resumeError ?? "nothing")")
        #expect(c.banner == ChatSession.goneBanner && !c.needsReattach)
        if case .noSuchChat? = c.openFailure {} else { Issue.record("the page has no words for it: \(String(describing: c.openFailure))") }
        g.refuseTheRest()
    }

    /// The way back to the app reads a chat that looks idle again, before its Live Activity is ended. The page's own try takes
    /// that read's place and is ended too, the page left or the app gone away. The gateway's answer was that a reply runs.
    /// It doesn't count then, so the chat has to say that it couldn't be asked: idle and asked, its Live Activity ends.
    @Test(arguments: [false, true])
    func aReadForTheLiveActivitySaysThatItCouldNotAsk(away: Bool) async throws {
        let g = Gateway(), c = try chat(g)
        let read = Task { await c.reattachAfterReconnect() }
        await until(g, c) { g.sent == 1 }
        c.cameOnScreen()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1, running: true)
        await aMoment(g, c)
        if away { c.wentAwayForReattach() } else { c.wentOffScreen() }
        #expect(await ends(read, g, c))
        #expect(g.attaches == ["1 sent", "2 sent", "1 answered", "2 given up on"])
        #expect(c.isRunning || c.stale, "the Live Activity ends while its reply runs")
        // Attached again, it's idle: the mark goes with the trouble.
        if away { c.cameBackForReattach(); c.reattachNow() } else { c.cameOnScreen() }
        await until(g, c) { g.sent == 3 }
        g.answer(3)
        await until(g, c) { !c.needsReattach }
        #expect(!c.isRunning && !c.stale && replies(c) == ["Answer 3"])
        g.refuseTheRest()
    }

    /// When the connection is lost that the newest attach came on.
    enum Lost: CaseIterable, Sendable { case onceItWorked, asItsRowsAreMade }

    /// The newest attach works while the opening is out, and the connection is lost before the opening's own answer. What worked
    /// is gone with it: the opening has failed, so the next connection opens the chat again.
    @Test(arguments: Lost.allCases)
    func whatWorkedOnALostConnectionDoesNotOpenTheChat(lost: Lost) async throws {
        let g = Gateway(), gate = SnapshotBuildGate(), c = try chat(g, gate)
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(2)
        await gate.begun(1)
        switch lost {
        case .onceItWorked:
            await gate.release(0)
            await until(g, c) { replies(c) == ["Answer 2"] && !c.needsReattach }
            g.loseTheConnection(c)
        case .asItsRowsAreMade:
            g.loseTheConnection(c)
            try? await Task.sleep(for: .milliseconds(150))
            await gate.release(0)
        }
        await until(g, c) { !c.isResuming }
        await aMoment(g, c)
        #expect(g.attaches == ["1 sent", "2 sent", "2 answered", "connection lost", "1 ended with it"])
        #expect(c.resumeError == "Not connected to the gateway.", "the chat reads as open")
        // As the next connection does it.
        #expect(c.retryFailedAttach(), "the next connection leaves the chat as it is")
        await until(g, c) { g.sent == 3 }
        await gate.release(1)
        g.answer(3)
        await until(g, c) { !c.isResuming }
        #expect(c.resumeError == nil && replies(c) == ["Answer 3"] && c.runtimeID == "live-3")
        g.refuseTheRest()
    }

    /// An opening by itself: its answer is here, and the connection is lost while its rows are made. The opening has failed, so the
    /// next connection opens the chat again. It read as open, and that connection left it as it was, attached to nothing.
    @Test func anOpeningWhoseConnectionIsLostAsItsRowsAreMadeIsBegunAgain() async throws {
        let g = Gateway(), gate = SnapshotBuildGate(), c = try chat(g, gate)
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        try #require(g.sent == 1)
        g.answer(1)
        await gate.begun(1)
        g.loseTheConnection(c)
        await gate.release(0)
        await until(g, c) { !c.isResuming }
        #expect(g.attaches == ["1 sent", "1 answered", "connection lost"])
        #expect(c.resumeError == "Not connected to the gateway.", "the chat reads as open")
        // As the next connection does it.
        let again = c.retryFailedAttach()
        try #require(again, "the next connection leaves the chat as it is")
        await until(g, c) { g.sent == 2 }
        await gate.release(1)
        g.answer(2)
        await until(g, c) { !c.isResuming }
        #expect(c.resumeError == nil && replies(c) == ["Answer 2"] && c.runtimeID == "live-2")
        g.refuseTheRest()
    }

    /// The newest attach is refused, or gets no answer in its time: the chat isn't attached, though the older one was answered.
    /// It says why, its tries go on, and the first that works brings it up.
    @Test(arguments: [false, true])
    func aNewestAttachThatFailsLeavesTheChatNotAttached(timedOut: Bool) async throws {
        let g = Gateway(), c = try chat(g), clock = ReattachTests.ManualClock()
        c.reattachClock = clock.reattach
        c.cameOnScreen()
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        if timedOut { await clock.advance(30.5) } else { g.refuse(2) }
        await until(g, c) { !c.isResuming }
        #expect(!c.isResuming && !isAttached(c), "the chat reads as attached by the older answer")
        #expect(c.resumeError == (timedOut ? "Timed out waiting for session.resume." : "WebSocket closed (1011): server error"))
        #expect(replies(c) == [])
        // The schedule's next try, about 2 s after the failed one.
        await until(g, c) { !c.isBuildingSnapshot }
        await clock.settle()
        await clock.advance(3)
        await until(g, c) { g.sent == 3 }
        #expect(g.sent == 3, "the tries didn't go on")
        g.answer(3)
        await until(g, c) { replies(c) == ["Answer 3"] && !c.needsReattach }
        #expect(replies(c) == ["Answer 3"] && c.runtimeID == "live-3")
        #expect(c.resumeError == nil && c.openFailure == nil && !c.needsReattach)
        await until(g, c) { g.usageAsked > 0 }
        #expect(g.usageAsked == 1, "the usage an opening reads isn't read")
        #expect(await c.send("still there?") == nil, "a message to the chat is refused")
        g.refuseTheRest()
    }

    /// A message with a file waits for an opening that waits for a newer try, and the page is left: that try ends too. If the page
    /// is back at once, the message goes out, once, on the attach it comes back with. If it stays away, nothing goes: the words are
    /// in the box when the page comes back, the file is still picked, and the banner says why, also once the chat is attached.
    @Test(arguments: [false, true])
    func aMessageThatWaitedForTheOpeningGoesOrComesBack(backAtOnce: Bool) async throws {
        let g = Gateway(stored: "newest-attach-" + UUID().uuidString), c = try chat(g)
        // These drafts are kept in the app's defaults.
        defer { ComposerDrafts.save("", for: c) }
        c.cameOnScreen()
        c.beginResume()
        await until(g, c) { g.sent == 1 }
        c.reattachNow()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        c.stageAttachment(data: Data("94% used".utf8), name: "disk.log", kind: .file)
        await until(g, c) { !c.staged.isEmpty || !g.messageCalls.isEmpty }
        try #require(c.staged.map(\.name) == ["disk.log"])
        let words = "Is this the log that fills the disk?"
        let send = Task { _ = await c.sendFromBar(UnsentWords(words)) }
        await aMoment(g, c)
        #expect(g.messageCalls == [], "the message didn't wait: \(g.messageCalls)")
        // The page goes, and the try with it.
        c.wentOffScreen()
        await until(g, c) { g.attaches.contains("2 given up on") }
        let left = Date()
        if !backAtOnce {
            await until(g, c) { !c.isResuming }
            #expect(await ends(send, g, c), "the message still waits")
            // As opening a chat does it: one whose opening failed is opened again.
            if c.resumeError != nil { c.beginResume() }
        }
        c.cameOnScreen()
        try #require(!backAtOnce || Date().timeIntervalSince(left) < 0.9, "NOT TESTED: the page wasn't back within the second")
        let bar = c.takeUnsent(into: "", quote: "", comingUp: true)
        await until(g, c) { g.sent >= 3 }
        if !backAtOnce { await aMoment(g, c) }
        try #require(g.sent >= 3)
        for n in 3...g.sent { g.answer(n) }
        await until(g, c) { !c.isResuming && !c.needsReattach }
        #expect(!c.isResuming && !c.needsReattach && c.resumeError == nil, "the chat isn't attached again")
        #expect(await ends(send, g, c), "the message still waits")
        await aMoment(g, c)
        let there = "calls \(g.messageCalls), attaches \(g.attaches), box '\(bar.words)', files \(c.staged.map(\.name)), banner '\(c.banner ?? "")'"
        print("NEWEST ATTACH: the page \(backAtOnce ? "back at once" : "away"): \(there)")
        if backAtOnce {
            #expect(g.messageCalls == ["file.attach to live-3", "prompt.submit to live-3"], "\(there)")
            #expect(bar.words.isEmpty && c.unsent.isEmpty && c.staged.isEmpty && c.banner == nil, "it went, and is here as well: \(there)")
        } else {
            #expect(g.messageCalls == [], "\(there)")
            #expect(bar.words == words && c.unsent.isEmpty, "the words are gone: \(there)")
            #expect(c.staged.map(\.name) == ["disk.log"], "the file is gone: \(there)")
            #expect(c.banner == "Your message wasn't sent. This chat could not be opened on the gateway: Timed out waiting for session.resume.")
        }
        g.refuseTheRest()
    }

    /// One that waits for the newest attach can be ended by itself.
    @Test func anOlderAttachThatWaitsCanBeEnded() async throws {
        let g = Gateway(), c = try chat(g)
        let older = Task { await c.reattachAfterReconnect() }
        await until(g, c) { g.sent == 1 }
        c.beginResume()
        await until(g, c) { g.sent == 2 }
        try #require(g.sent == 2)
        g.answer(1)
        await aMoment(g, c)
        older.cancel()
        #expect(await ends(older, g, c))
        #expect(c.isResuming, "the newest one ended with it")
        g.answer(2)
        await until(g, c) { !c.isResuming }
        #expect(c.resumeError == nil && replies(c) == ["Answer 2"])
        g.refuseTheRest()
    }
}
