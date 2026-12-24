import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A message that's on its way, or waits, as the gateway lets the chat go or the chat gets another live id: its files go up
/// again under the new one, or it ends with nothing sent and nothing lost (#988).
@MainActor @Suite struct ReclaimedOnTheWayTests {
    typealias Gateway = ReclaimingGateway

    /// Time for a call to go out, if one does.
    private func aMoment() async throws { try await Task.sleep(for: .milliseconds(200)) }

    // MARK: Another live id during the upload

    /// It ends there: the words are the sender's again, the file is in the bar, and nothing of it is in the thread.
    @Test func aSecondChangeGivesWordsAndFileBack() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.stagePDF()
        gateway.heldUploads = [1, 2]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        try await gateway.movesOn(c, to: "rt2")
        gateway.heldUploads.remove(1)
        try await gateway.until("the second upload") { gateway.uploads.count == 2 }
        try await gateway.movesOn(c, to: "rt3")
        gateway.heldUploads.remove(2)
        guard case .notSent? = await sent.value else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(gateway.submits.isEmpty && gateway.uploads.count == 2, "\(gateway.soFar)")
        #expect(c.stagedForNext.map(\.name) == ["a.pdf"], "the file isn't the next message's")
        #expect(c.items.isEmpty && c.queue.isEmpty && c.composerHistory.isEmpty && !c.isRunning)
        // Nothing stays behind that would hold the next one up.
        #expect(await c.barSend("look at this") == nil)
        #expect(gateway.uploads.last?.session == "rt3")
        #expect(gateway.submits.map(\.session) == ["rt3"])
        #expect(c.sentFiles == [["a.pdf"]])
    }

    /// Nobody waits to hear of a queued message. It's back in its place, with its file, and the line above the box says why.
    @Test func aQueuedMessageIsBackInItsPlaceAfterASecondChange() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        _ = await c.barSend("start")
        c.stagePDF()
        _ = await c.barSend("look at this")
        _ = await c.barSend("and then")
        gateway.heldUploads = [1, 2]
        Gateway.endReply(c)
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        try await gateway.movesOn(c, to: "rt2")
        gateway.heldUploads.remove(1)
        try await gateway.until("the second upload") { gateway.uploads.count == 2 }
        try await gateway.movesOn(c, to: "rt3")
        gateway.heldUploads.remove(2)
        try await gateway.until("the message in its place") { c.queue.map(\.text) == ["look at this", "and then"] }
        #expect(c.queue.map(\.files.count) == [1, 0], "it lost its file")
        #expect(c.barFiles.isEmpty)
        #expect(c.banner?.hasPrefix("Your message wasn't sent. ") == true, "nothing says why")
        try await aMoment()
        #expect(gateway.submits.map(\.said) == ["start"], "\(gateway.soFar)")
        _ = await c.barSend("go on")
        Gateway.endReply(c)
        try await gateway.until("the queued message") { gateway.submits.count == 3 }
        #expect(gateway.submits.map(\.said) == ["start", "go on", "look at this"])
        #expect(gateway.uploads.last?.session == "rt3")
    }

    /// Two files, and the chat gets another live id or is let go while the first is on its way. The second one waits for the
    /// new id then: each goes up there once.
    @Test(arguments: [false, true]) func eachFileGoesUpOnceUnderTheNewLiveID(letGo: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        try await twoPDFs(of: c, on: gateway, letGo: letGo)
        #expect(gateway.uploads.map { "\($0.said) to \($0.session)" } == ["a.pdf to rt1", "a.pdf to rt2", "b.pdf to rt2"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
    }

    /// There a file that's up counts under any live id. The second one hadn't had its turn, and the message still has both.
    @Test(arguments: [false, true]) func onTheSessionAuthorityNoFileIsLeftBehind(letGo: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.runtime.sessionAuthority = true
        try await twoPDFs(of: c, on: gateway, letGo: letGo)
        #expect(gateway.submits.map(\.said) == ["look at these\n[a.pdf]\n[b.pdf]"], "\(gateway.soFar)")
    }

    /// Sends two files, and the chat moves on to rt2 while the first is on its way.
    private func twoPDFs(of c: ChatSession, on gateway: Gateway, letGo: Bool) async throws {
        c.stagePDF()
        c.stageAttachment(data: Data("b".utf8), name: "b.pdf", kind: .pdf)
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at these") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        if letGo { gateway.letsGo(c) } else { try await gateway.movesOn(c, to: "rt2") }
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        #expect(c.sentFiles == [["a.pdf", "b.pdf"]])
        #expect(c.staged.isEmpty)
    }

    // MARK: Another kind of gateway during the upload

    /// One kind keeps a file in its session, the other has it named in the message.
    @Test(arguments: [false, true]) func aFileGoesUpAgainWhenTheGatewayIsOfTheOtherKindMeanwhile(authority: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.runtime.sessionAuthority = !authority
        c.stagePDF()
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        c.runtime.sessionAuthority = authority
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        let ways = authority ? ["pdf.attach", "file.attach"] : ["file.attach", "pdf.attach"]
        #expect(gateway.uploads.map(\.method) == ways, "it went without its file: \(gateway.soFar)")
        #expect(gateway.submits.map(\.said) == [authority ? "look at this\n[a.pdf]" : "look at this"])
        #expect(c.sentFiles == [["a.pdf"]])
    }

    /// And once more during the second upload: words and file are the sender's again.
    @Test func aSecondChangeOfTheKindGivesWordsAndFileBack() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.stagePDF()
        gateway.heldUploads = [1, 2]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        c.runtime.sessionAuthority = true
        gateway.heldUploads.remove(1)
        try await gateway.until("the second upload") { gateway.uploads.count == 2 }
        c.runtime.sessionAuthority = false
        gateway.heldUploads.remove(2)
        guard case .notSent? = await sent.value else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(gateway.submits.isEmpty && gateway.uploads.count == 2, "\(gateway.soFar)")
        #expect(c.stagedForNext.map(\.name) == ["a.pdf"], "the file isn't the next message's")
        #expect(c.items.isEmpty && c.queue.isEmpty && !c.isRunning)
    }

    /// Words only: they go at once, also while an attach is out.
    @Test func aMessageWithoutFilesWaitsForNothingNew() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        gateway.holdsAttach = true
        c.cameOnScreen()
        c.reattachNow()
        try await gateway.until("the reconnect's attach") { gateway.attaches == 1 }
        #expect(await c.send("hello") == nil)
        #expect(gateway.wire == ["session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt1"])
        gateway.holdsAttach = false
    }

    // MARK: Let go during the upload

    @Test func letGoDuringTheUploadTheFileGoesUpAgain() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.stagePDF()
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        gateway.letsGo(c)
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        #expect(gateway.wire == ["pdf.attach", "session.resume", "pdf.attach", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
        #expect(c.banner == nil)
    }

    /// There the message itself names its pictures, so one that's there already isn't sent up twice.
    @Test func onTheSessionAuthorityThePictureGoesUpOnce() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.runtime.sessionAuthority = true
        c.stageAttachment(data: Data("a".utf8), name: "a.png", kind: .image)
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        gateway.letsGo(c)
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        #expect(gateway.wire == ["image.attach_bytes", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
    }

    /// It was on its way under the old live id, and the gateway didn't take it there any more. It goes up once more, whether
    /// this message attaches the chat or something else has meanwhile.
    @Test(arguments: [false, true]) func onTheSessionAuthorityAPictureThatWasNotTakenGoesUpAgain(attachedAlready: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.runtime.sessionAuthority = true
        c.gatewayStandIn = { method, params in
            let answer = try await gateway.answer(method, params)
            if method == "image.attach_bytes", params["session_id"]?.stringValue == "rt1" { throw RPCError(code: 4006, message: "unknown session") }
            return answer
        }
        c.stageAttachment(data: Data("a".utf8), name: "a.png", kind: .image)
        gateway.heldUploads = [1]
        let sent = Task { await c.barSend("look at this") }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        if attachedAlready { try await gateway.movesOn(c, to: "rt2") } else { gateway.letsGo(c) }
        gateway.heldUploads = []
        #expect(await sent.value == nil)
        #expect(gateway.uploads.map(\.session) == ["rt1", "rt2"], "it went without its picture: \(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
        #expect(c.sentFiles == [["a.png"]])
        #expect(!c.items.contains { if case .error = $0.kind { true } else { false } }, "the thread says that it wasn't taken")
        #expect(c.staged.isEmpty)
    }

    /// The older one was on its way, the newer one held behind it. Neither can go, and they come back in their order.
    @Test func whatWasOnItsWayComesBackBeforeWhatWasHeldBehindIt() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        defer { ComposerDrafts.save("", for: c) }
        c.cameOnScreen()
        c.stagePDF()
        gateway.heldUploads = [1]
        let older = Task { await c.sendFromBar(UnsentWords("older")) }
        try await gateway.until("the upload") { gateway.uploads.count == 1 }
        gateway.refusesAttach = true
        gateway.letsGo(c)
        let newer = Task { await c.sendFromBar(UnsentWords("newer")) }
        try await gateway.until("the newer one's attach") { gateway.attaches == 1 }
        try await aMoment()
        #expect(c.queue.map(\.text) == ["newer"], "back before the older one")
        gateway.heldUploads = []
        #expect(await !older.value)
        #expect(await !newer.value)
        #expect(gateway.submits.isEmpty && c.queue.isEmpty && c.items.isEmpty, "\(gateway.soFar)")
        #expect(c.stagedForNext.map(\.name) == ["a.pdf"])
        #expect(c.takeUnsent(into: "", quote: "", comingUp: false).words == "older\n\nnewer")
    }

    /// The command was run, and the chat goes before the message it has for the bot.
    @Test(arguments: [false, true]) func aCommandsMessageAttachesAChatLetGoMeanwhile(attachFails: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        gateway.refusesAttach = attachFails
        c.gatewayStandIn = { method, params in
            guard method == "slash.exec" else { return try await gateway.answer(method, params) }
            gateway.letsGo(c)
            return .object(["type": .string("send"), "message": .string("Tidy up")])
        }
        _ = await c.send("/tidy")
        guard attachFails else {
            #expect(gateway.submits == [Gateway.Call(method: "prompt.submit", session: "rt2", said: "Tidy up")], "\(gateway.soFar)")
            return
        }
        #expect(gateway.submits.isEmpty, "\(gateway.soFar)")
        guard case .error(let why)? = c.items.last?.kind else { Issue.record("nothing says that it didn't go"); return }
        #expect(why.hasPrefix("/tidy: ") && why.contains("not now"), "\(why)")
    }

    // MARK: An edit and what waits

    /// The edit took the chat's old message back and then failed. What was held had been promised to go; what waited before
    /// waits on.
    @Test func afterAnEditThatFailedOnlyWhatWasHeldGoes() async throws {
        let (c, gateway, _) = try await Gateway.editedChat()
        c.queue = [QueuedMessage(text: "older")]
        gateway.holdsAttach = true
        let held = Task { await c.send("held") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let edit = Task { await c.resend("Edited") }
        try await gateway.until("the edit on its way") { c.resending }
        gateway.refusesSubmits = 1
        gateway.holdsAttach = false
        #expect(await edit.value == .sendFailed, "\(gateway.soFar)")
        #expect(await held.value == nil)
        #expect(gateway.submits.map(\.said) == ["Edited", "held"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.queued) == [false, false])
        #expect(c.queue.map(\.text) == ["older"])
    }

    /// The gateway has nothing to take back, so the edit sends nothing. The chat is attached, and what waited goes.
    @Test func afterAnEditThatTookNothingBackWhatWaitedGoes() async throws {
        let (c, gateway, _) = try await Gateway.editedChat()
        c.queue = [QueuedMessage(text: "older")]
        gateway.takesBack = false
        #expect(await c.resend("Edited") == .nothingRemoved, "\(gateway.soFar)")
        try await gateway.until("what waited") { !gateway.submits.isEmpty }
        #expect(gateway.submits.map(\.said) == ["older"])
    }

    /// Held behind the first one, it goes into that one's reply instead. Whoever sent it isn't left waiting.
    @Test func whoeverSentAHeldMessageHearsOfItsSteer() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let one = Task { await c.send("one") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let heard = Gateway.Flag()
        Task { _ = await c.send("two"); heard.up = true }
        try await gateway.until("both in the queue") { c.queue.map(\.text) == ["one", "two"] }
        gateway.holdsSubmits = true
        gateway.holdsAttach = false
        try await gateway.until("the first one on its way") { gateway.submits.count == 1 }
        #expect(!heard.up, "NOT TESTED: its sender had heard before the Steer")
        _ = await c.steerQueued(try #require(c.queue.first?.id))
        try await gateway.until("word for its sender") { heard.up }
        #expect(c.queue.isEmpty)
        gateway.holdsSubmits = false
        _ = await one.value
        #expect(gateway.submits.map(\.said) == ["one"], "\(gateway.soFar)")
    }

    enum End: CaseIterable, Sendable { case errorThenAnswer, errorThenRefusal, reply }

    /// The first one's reply is over before the gateway has answered it. The next one goes once, and its sender isn't left
    /// waiting: at the end that follows an error, at once when the first one is refused, and at a reply's own end.
    @Test(arguments: End.allCases) func whatWasHeldGoesWhenTheFirstOnesReplyIsOverBeforeItsAnswer(end: End) async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        gateway.holdsSubmits = true
        let one = Task { await c.send("one") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        let heard = Gateway.Flag()
        Task { _ = await c.send("two"); heard.up = true }
        try await gateway.until("two in the queue") { c.queue.map(\.text) == ["one", "two"] }
        Task { _ = await c.send("three") }
        try await gateway.until("all three in the queue") { c.queue.map(\.text) == ["one", "two", "three"] }
        gateway.holdsAttach = false
        try await gateway.until("the first one on its way") { gateway.submits.count == 1 }
        if end == .reply { Gateway.endReply(c) } else { Gateway.failReply(c) }
        if end == .errorThenRefusal { gateway.refusesSubmits = 1 }
        gateway.holdsSubmits = false
        _ = await one.value
        try await gateway.until("word for its sender") { heard.up }
        if end == .errorThenAnswer {
            try await aMoment()
            #expect(gateway.submits.map(\.said) == ["one"], "sent before the end: \(gateway.soFar)")
            #expect(c.queue.map(\.text) == ["two", "three"])
            Gateway.endReply(c)
        }
        try await gateway.until("the second message") { gateway.submits.count == 2 }
        try await aMoment()
        #expect(gateway.submits.map(\.said) == ["one", "two"], "\(gateway.soFar)")
        #expect(c.queue.map(\.text) == ["three"] && c.isRunning)
    }

    // MARK: Together with the tries of a chat in trouble (#641, #985)

    /// A reconnect's try is on its way as the message comes. Its late answer changes nothing.
    @Test func aTryOnItsWayChangesNothingOnceAMessageAttachesTheChat() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsOneBack = true
        c.cameOnScreen()
        c.reattachNow()
        try await gateway.until("the try") { gateway.attaches == 1 }
        #expect(await c.send("hello") == nil)
        #expect(gateway.wire == ["session.resume", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        gateway.answerHeldBack()
        try await aMoment()
        #expect(c.runtimeID == "rt2", "the late answer took the chat's id")
        #expect(c.isRunning, "the late answer ended the reply")
        #expect(c.reattachShow == .none && c.banner == nil)
    }

    /// The other way around: the reconnect comes while the message attaches the chat. Its attach is the newer one, and the
    /// message goes once, when that has its answer.
    @Test func aTryThatComesMeanwhileTakesTheMessagesPlace() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let sent = Task { await c.send("hello") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        c.cameOnScreen()
        c.reattachNow()
        try await gateway.until("the reconnect's") { gateway.attaches == 2 }
        gateway.holdsAttach = false
        #expect(await sent.value == nil)
        try await aMoment()
        #expect(gateway.wire == ["session.resume", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
        #expect(c.isRunning && c.reattachShow == .none && c.banner == nil)
    }

    /// The reconnect's is given up on, as the app goes away. That says nothing about the chat: the message asks once more.
    @Test func aTryGivenUpMeanwhileDoesNotFailTheMessage() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let sent = Task { await c.send("hello") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        c.cameOnScreen()
        c.reattachNow()
        try await gateway.until("the reconnect's") { gateway.attaches == 2 }
        c.wentAwayForReattach()
        try await gateway.until("its end") { gateway.givenUp == 1 }
        gateway.holdsAttach = false
        #expect(await sent.value == nil)
        #expect(gateway.wire == ["session.resume", "session.resume", "session.resume", "prompt.submit"], "\(gateway.soFar)")
        #expect(gateway.submits.map(\.session) == ["rt2"])
    }

    /// A try and the message's attach are answered with the same live id, and that one is over before the rows of either are
    /// made. The word of it waits as long as the older one's are.
    @Test func aLiveIDThatIsOverBeforeTheRowsAreMadeIsNotUsed() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        c.cameOnScreen()
        c.reattachNow()
        try await gateway.until("the try") { gateway.attaches == 1 }
        await gate.begun(1)
        let sent = Task { await c.send("hello") }
        try await gateway.until("the message's attach") { gateway.attaches == 2 }
        await gate.begun(2)
        try #require(c.runtimeID == "rt2", "NOT TESTED: the live id isn't the new one; \(gateway.soFar)")
        gateway.letsGo(c)
        await gate.release(1)
        await gate.release(2)
        #expect(await sent.value == nil)
        #expect(gateway.submits.map(\.session) == ["rt3"], "sent under the id that's over: \(gateway.soFar)")
        #expect(gateway.attaches == 3)
        await gate.release(0)
        try await aMoment()
        #expect(c.isRunning && c.banner == nil && c.queue.isEmpty, "\(gateway.soFar)")
    }

    /// A chat that lost its attach while on screen, with its line up. `clock` runs its tries.
    private func inTrouble(_ clock: ReattachTests.ManualClock) async throws -> (ChatSession, Gateway) {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        c.reattachClock = clock.reattach
        c.cameOnScreen()
        c.socketWent()
        gateway.refusesAttach = true
        c.reattachNow()
        await clock.settle()
        await clock.advance(3)
        try #require(c.reattachShow == .reconnecting, "NOT TESTED: no line; \(gateway.soFar)")
        gateway.refusesAttach = false
        gateway.forgetCalls()
        return (c, gateway)
    }

    private func anotherDevicesReplyBegins(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
    }

    /// The chat is read again for a reply asked for on another device, and the gateway lets it go meanwhile. So it isn't
    /// attached: the line stays, and the tries go on.
    @Test func aChatLetGoWhileItIsReadAgainForAReplyStaysInTrouble() async throws {
        let clock = ReattachTests.ManualClock()
        let (c, gateway) = try await inTrouble(clock)
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        anotherDevicesReplyBegins(c)
        try await gateway.until("the chat read again") { gateway.attaches == 1 }
        await gate.begun(1)
        gateway.letsGo(c)
        await gate.release(0)
        await gate.release(1)
        try await gateway.until("word that it was let go") { c.banner?.contains("reclaimed this session") == true }
        try await aMoment()
        #expect(c.reattachShow == .reconnecting && c.needsReattach, "said to be attached: \(gateway.soFar)")
        for _ in 0..<40 where gateway.attaches < 2 { await clock.advance(0.5) }
        try await gateway.until("the line gone") { c.reattachShow == .none }
        #expect(c.runtimeID == "rt2" && c.banner == nil, "\(gateway.soFar)")
    }

    /// The same read, and an opening begins before it's answered. The older answer changes nothing: the opening says how it ends.
    @Test(arguments: [false, true]) func anOpeningBegunMeanwhileSaysHowItEnds(refused: Bool) async throws {
        let clock = ReattachTests.ManualClock()
        let (c, gateway) = try await inTrouble(clock)
        gateway.holdsOneBack = true
        anotherDevicesReplyBegins(c)
        try await gateway.until("the chat read again") { gateway.attaches == 1 }
        gateway.holdsAttach = true
        c.beginResume()
        try await gateway.until("the opening") { gateway.attaches == 2 }
        gateway.answerHeldBack()
        try await aMoment()
        #expect(c.isResuming && c.reattachShow == .reconnecting, "the older answer ended the line")
        #expect(c.runtimeID == "rt1", "the older answer took the chat's id")
        gateway.refusesAttach = refused
        gateway.holdsAttach = false
        await c.awaitResume()
        try await aMoment()
        if refused {
            #expect(c.resumeError != nil && c.reattachShow == .reconnecting, "nothing says that it isn't attached")
        } else {
            #expect(c.resumeError == nil && c.reattachShow == .none && !c.needsReattach, "\(gateway.soFar)")
        }
    }

    /// A message's failed attach leaves the schedule as it is, and the chat still comes back by itself.
    @Test func theTriesGoOnAfterAMessagesAttachFailed() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        let clock = ReattachTests.ManualClock()
        c.reattachClock = clock.reattach
        gateway.refusesAttach = true
        c.cameOnScreen()
        c.reattachNow()
        await clock.settle()
        try #require(gateway.attaches == 1, "no try went out")
        guard case .notSent? = await c.send("hello") else { Issue.record("the words are gone: \(gateway.soFar)"); return }
        #expect(gateway.attaches == 2)
        gateway.refusesAttach = false
        await clock.advance(1.5)
        #expect(gateway.attaches == 2, "tried again before its time")
        await clock.advance(1)
        try await gateway.until("a try of its own") { c.runtimeID == "rt2" }
        #expect(gateway.wire == ["session.resume", "session.resume", "session.resume"], "\(gateway.soFar)")
        try await gateway.until("the line gone") { c.reattachShow == .none }
        #expect(c.banner == nil)
    }

    /// Said once, and nothing tries for it any more.
    @Test func aMessageThatFindsTheChatGoneEndsTheTries() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        let clock = ReattachTests.ManualClock()
        c.reattachClock = clock.reattach
        gateway.refusesAttach = true
        c.cameOnScreen()
        c.reattachNow()
        await clock.settle()
        try #require(gateway.attaches == 1, "no try went out")
        gateway.refusal = "session not found"
        #expect(await c.send("hello") == .notSent(ChatSession.goneBanner))
        for _ in 0..<80 { await clock.advance(0.5) }
        #expect(gateway.attaches == 2, "still tried: \(gateway.soFar)")
        #expect(c.reattachShow == .none)
    }

    // MARK: A chat closed or deleted

    /// A connection came up while the chat was opening, so a failed opening would begin a new one (#985). The chat is closed
    /// before it fails.
    @Test func aClosedChatIsNotOpenedAgainAfterAFailedOpening() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        gateway.refusesAttach = true
        gateway.holdsAttach = true
        c.beginResume()
        try await gateway.until("the opening") { gateway.attaches == 1 }
        c.retryIfThisOpeningFails()
        await c.close()
        gateway.holdsAttach = false
        await c.awaitResume()
        try await aMoment()
        #expect(gateway.attaches == 1, "attached a closed chat: \(gateway.soFar)")
    }

    @Test func aMessageHeldAsTheChatIsClosedComesBack() async throws {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        let sent = Task { await c.send("hello") }
        try await gateway.until("the attach") { gateway.attaches == 1 }
        await c.close()
        gateway.holdsAttach = false
        #expect(await sent.value == .notSent("This chat was closed."))
        try await aMoment()
        #expect(gateway.submits.isEmpty, "a message went to a closed chat")
        #expect(c.queue.isEmpty)
    }

    /// Closed while an edit waits for it: the old message stays, as the new one wouldn't go. On the session authority the chat
    /// is read again before anything is taken back, elsewhere it's attached first when the gateway had let it go.
    @Test(arguments: [false, true]) func anEditInAChatClosedMeanwhileTakesNothingBack(onTheAuthority: Bool) async throws {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        c.runtime.sessionAuthority = onTheAuthority
        if onTheAuthority {
            gateway.messages = [
                ["role": "user", "text": "Clear the old logs", "row_id": 1], ["role": "assistant", "text": "Done.", "row_id": 2],
                ["role": "user", "text": "Now the cache", "row_id": 3], ["role": "assistant", "text": "Cleared.", "row_id": 4],
            ]
        } else {
            gateway.letsGo(c)
        }
        let last = try #require(c.lastResendableID, "nothing to edit")
        try #require(c.beginEdit(last))
        gateway.holdsAttach = true
        let sent = Task { await c.resend("Edited") }
        try await gateway.until("the chat read again") { gateway.attaches == 1 }
        await c.close()
        gateway.holdsAttach = false
        #expect(await sent.value == .failed("the chat was closed"))
        #expect(gateway.wire == ["session.resume"], "taken back all the same: \(gateway.soFar)")
    }
}
