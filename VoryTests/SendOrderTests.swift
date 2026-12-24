import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A stand-in for the gateway: it keeps what was asked of it, holds the opening and the uploads while a test wants that, and
/// refuses what the test names.
@MainActor final class SendGateway {
    enum Failure: CaseIterable, Sendable {
        case refused, noConnection
        var error: any Error { self == .refused ? RPCError(code: 5000, message: "refused") : SocketError.notConnected }
    }

    private(set) var calls: [String] = []
    private(set) var uploads: [String] = []
    /// Every message's text, as it reached the gateway.
    private(set) var submits: [String] = []
    var holdsOpening = false
    var failsOpening = false
    var holdsUploads = false
    var refusesUploads = false
    var refusesUndo = false
    var refusesSteer = false
    /// Whether a command's answer waits.
    var holdsCommand = false
    /// Whether the chat, read again, has a reply running.
    var replyRuns = false
    /// Whether the first message's answer waits.
    var holdsFirstSubmit = false
    /// What the next messages fail with, the first one first.
    var failures: [Failure] = []

    func answer(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        calls.append(method)
        switch method {
        case "session.resume":
            while holdsOpening { try await Task.sleep(for: .milliseconds(5)) }
            if failsOpening { throw Failure.refused.error }
            return .object(["session_id": .string("rt1"), "stored_session_id": .string("s1"), "messages": .array([]), "running": .bool(replyRuns)])
        case "file.attach":
            let name = params["name"]?.stringValue ?? "?"
            uploads.append(name)
            while holdsUploads { try await Task.sleep(for: .milliseconds(5)) }
            if refusesUploads { throw Failure.refused.error }
            return .object(["ref_text": .string("[\(name)]")])
        case "prompt.submit":
            submits.append(params["text"]?.stringValue ?? "?")
            if submits.count == 1 { while holdsFirstSubmit { try await Task.sleep(for: .milliseconds(5)) } }
            if !failures.isEmpty { throw failures.removeFirst().error }
        case "session.undo":
            if refusesUndo { throw Failure.refused.error }
            return .object(["removed": .number(1)])
        case "session.steer":
            return .object(["status": .string(refusesSteer ? "rejected" : "queued")])
        case "slash.exec":
            while holdsCommand { try await Task.sleep(for: .milliseconds(5)) }
            return .object(["type": .string("send"), "message": .string("Tidy up")])
        default: break
        }
        return .object([:])
    }

    /// A chat whose calls come here, opened unless the test holds that.
    func chat(opened: Bool = true) async throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let c = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: "s1", title: nil)
        c.gatewayStandIn = { [self] in try await answer($0, $1) }
        session = c
        c.beginResume()
        if opened { await c.awaitResume() }
        return c
    }
    private weak var session: ChatSession?

    /// Waits up to 5 s for `done`. When that runs out it says what had gone out and what still waited by then.
    func until(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), "never came: \(what); by then uploads \(uploads), submits \(submits), the queue \(session?.queue.map(\.text) ?? [])", sourceLocation: sourceLocation)
    }

    /// Taps Send, and is back once the tap has been taken: the message then waits for whatever it has to. Not `inBar`: words
    /// from the Watch, a notification or Siri.
    static func tap(_ c: ChatSession, _ words: String, inBar: Bool = true) async -> Task<ChatSession.SendLeft?, Never> {
        let tapped = Tapped()
        let sending = Task { tapped.yes = true; return inBar ? await c.barSend(words) : await c.send(words) }
        while !tapped.yes { await Task.yield() }
        return sending
    }

    @MainActor private final class Tapped { var yes = false }

    static func endReply(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
    }
}

extension ChatSession {
    func stageSmall(_ name: String) { stageAttachment(data: Data(name.utf8), name: name, kind: .file) }
}

/// One message is on its way at a time, in the order they were sent, each with its own files, and none of them empty (#981).
@MainActor @Suite struct SendOrderTests {
    // MARK: Whose file it is

    /// Staging when Send is tapped, the file is that message's. Added after the tap, it's the next one's.
    @Test func aFileStillStagingAtTheTapGoesWithThatMessageOnly() async throws {
        let g = SendGateway(), c = try await g.chat()
        c.stageAttachment(data: Data(count: 2 * 1024 * 1024), name: "big.bin", kind: .file)
        let one = await SendGateway.tap(c, "one")
        c.stageSmall("b.txt")
        _ = await c.barSend("two")
        _ = await one.value
        #expect(g.submits == ["one\n[big.bin]"])
        #expect(c.queue.map(\.text) == ["two"])
        SendGateway.endReply(c)
        try await g.until("the second message") { g.submits.count >= 2 }
        #expect(g.submits.last == "two\n[b.txt]")
        #expect(g.uploads == ["big.bin", "b.txt"])
        #expect(c.staged.isEmpty)
    }

    @Test func eachQueuedMessageGoesWithItsOwnFile() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.stageSmall("a.txt")
        _ = await c.barSend("with a")
        c.stageSmall("b.txt")
        _ = await c.barSend("with b")
        #expect(c.queue.map(\.text) == ["with a", "with b"])
        SendGateway.endReply(c)
        try await g.until("the first queued message") { g.submits.count >= 2 }
        #expect(g.submits.last == "with a\n[a.txt]")
        SendGateway.endReply(c)
        try await g.until("the second queued message") { g.submits.count >= 3 }
        #expect(g.submits.last == "with b\n[b.txt]")
    }

    /// From the Watch, a notification or Siri: words only. The file in the bar stays for the message it was added to (#1008).
    @Test func wordsFromElsewhereLeaveTheFileInTheBar() async throws {
        let g = SendGateway(), c = try await g.chat()
        c.stageSmall("a.txt")
        _ = await c.send("from the Watch")
        #expect(g.submits == ["from the Watch"])
        #expect(c.staged.map(\.name) == ["a.txt"])
        SendGateway.endReply(c)
        _ = await c.barSend("with a")
        #expect(g.submits.last == "with a\n[a.txt]")
        #expect(g.uploads == ["a.txt"])
    }

    /// "Steer now" with words the running reply doesn't take any more: they go as the next message, and as words only.
    @Test func aRefusedSteerLeavesTheFileInTheBar() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.refusesSteer = true
        _ = await c.barSend("start")
        c.stageSmall("a.txt")
        #expect(await c.steer("shorter") == nil)
        #expect(c.queue.map(\.text) == ["shorter"])
        SendGateway.endReply(c)
        try await g.until("the steer's words") { g.submits.count >= 2 }
        #expect(g.submits == ["start", "shorter"])
        #expect(g.uploads.isEmpty, "the file in the bar went with the steer's words")
        #expect(c.staged.map(\.name) == ["a.txt"])
    }

    // MARK: The order

    /// Right after a reply's end the queued message is on its way, though its task hasn't begun.
    @Test func aMessageSentAsAReplyEndsGoesBehindTheQueuedOne() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.queue = [QueuedMessage(text: "older")]
        SendGateway.endReply(c)
        _ = await c.barSend("newer")
        try await g.until("the queued message") { g.submits.count >= 2 }
        #expect(g.submits == ["start", "older"])
        #expect(c.queue.map(\.text) == ["newer"])
    }

    @Test func aCommandsMessageGoesBehindOneOnItsWay() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        // In a task of its own: sent as words it would wait for the upload.
        let command = await SendGateway.tap(c, "/tidy")
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["Tidy up"])
        #expect(g.submits.isEmpty)
        g.holdsUploads = false
        _ = await first.value
        _ = await command.value
        #expect(g.submits == ["here it is\n[a.txt]"])
    }

    /// Behind a running reply, a command's message waits like any other, after those that wait already.
    @Test func aCommandsMessageWaitsForTheRunningReply() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.queue = [QueuedMessage(text: "older")]
        _ = await c.barSend("/tidy")
        #expect(g.submits == ["start"], "the command's message passed the queue")
        #expect(c.queue.map(\.text) == ["older", "Tidy up"])
    }

    @Test func afterACommandsMessageTheNextGoes() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("/tidy")
        #expect(g.submits == ["Tidy up"])
        SendGateway.endReply(c)
        _ = await c.barSend("next")
        #expect(g.submits == ["Tidy up", "next"])
    }

    // MARK: "/stop" is a command

    @Test func stopIsACommandWhileAFileWaitsInTheQueue() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.stageSmall("a.txt")
        _ = await c.barSend("with a")
        _ = await c.barSend("/stop")
        #expect(g.calls.contains("session.interrupt"), "/stop went as words")
        #expect(c.queue.map(\.text) == ["with a"])
    }

    @Test func stopIsACommandWhileAFileUploads() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        // In a task of its own: sent as words it would wait for the upload.
        let stop = await SendGateway.tap(c, "/stop")
        try await Task.sleep(for: .milliseconds(200))
        #expect(g.calls.contains("session.interrupt"), "/stop went as words")
        g.holdsUploads = false
        _ = await first.value
        _ = await stop.value
        #expect(g.submits == ["here it is\n[a.txt]"])
    }

    // MARK: Nothing empty

    @Test func aMessageWhoseOnlyFileIsRefusedIsNotSentEmpty() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.refusesUploads = true
        c.stageSmall("a.txt")
        _ = await c.barSend("")
        #expect(g.uploads == ["a.txt"])
        #expect(g.submits.isEmpty, "an empty message went to the gateway")
        #expect(!c.isRunning)
        if case .error? = c.items.last?.kind {} else { Issue.record("nothing says that the file wasn't taken") }
        _ = await c.barSend("next")
        #expect(g.submits == ["next"])
    }

    /// No reply comes for it, so none ends to send the next.
    @Test func aQueuedMessageEditedToNothingIsLeftOutAndTheNextGoes() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.queue = [QueuedMessage(text: "a"), QueuedMessage(text: "b")]
        c.updateQueued(c.queue[0].id, text: " ")
        SendGateway.endReply(c)
        try await g.until("the next message") { g.submits.count >= 2 }
        #expect(g.submits == ["start", "b"])
        #expect(c.queue.isEmpty)
    }

    // MARK: A message that doesn't go

    @Test(arguments: SendGateway.Failure.allCases)
    func whatWasSentBehindItGoes(_ failure: SendGateway.Failure) async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [failure]
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let next = await SendGateway.tap(c, "next")
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["next"], "the next one didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await first.value
        _ = await next.value
        try await g.until("the message behind it") { g.submits.count >= 2 }
        #expect(g.submits == ["here it is\n[a.txt]", "next"])
        #expect(g.uploads == ["a.txt"])
        #expect(c.queue.isEmpty)
    }

    /// Three in a row, and the first two don't go: no reply comes to send the third, so the second's failure does. What waited
    /// before the first one waits on.
    @Test(arguments: SendGateway.Failure.allCases)
    func theThirdGoesWhenTheTwoBeforeItDoNot(_ failure: SendGateway.Failure) async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [failure, failure]
        c.queue = [QueuedMessage(text: "older")]
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let two = await SendGateway.tap(c, "two")
        let three = await SendGateway.tap(c, "three")
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older", "two", "three"], "one of them didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await one.value
        _ = await two.value
        _ = await three.value
        try await g.until("the third message") { g.submits.count >= 3 }
        #expect(g.submits == ["one\n[a.txt]", "two", "three"])
        #expect(g.uploads == ["a.txt"])
        #expect(c.queue.map(\.text) == ["older"])
    }

    /// The same, but the second is edited to nothing while it waits: the third goes, and what waited before them waits on.
    @Test func anOlderMessageWaitsOnWhenTheOneInItsPlaceIsEditedToNothing() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [.refused]
        c.queue = [QueuedMessage(text: "older")]
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let two = await SendGateway.tap(c, "two")
        let three = await SendGateway.tap(c, "three")
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older", "two", "three"], "one of them didn't wait for the one on its way")
        if let id = c.queue.first(where: { $0.text == "two" })?.id { c.updateQueued(id, text: " ") }
        g.holdsUploads = false
        _ = await one.value
        _ = await two.value
        _ = await three.value
        try await g.until("the third message") { g.submits.count >= 2 }
        #expect(g.submits == ["one\n[a.txt]", "three"])
        #expect(c.queue.map(\.text) == ["older"])
    }

    // MARK: Whose turn it is in the queue

    /// Two wait behind a reply. The first one's turn comes, a third is sent while its file uploads, and it doesn't go: the
    /// second has the turn, not the third.
    @Test(arguments: SendGateway.Failure.allCases)
    func aQueuedMessageThatDoesNotGoHandsItsTurnToTheNext(_ failure: SendGateway.Failure) async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        g.failures = [failure]
        g.holdsUploads = true
        c.stageSmall("a.txt")
        _ = await c.barSend("one")
        _ = await c.barSend("two")
        SendGateway.endReply(c)
        try await g.until("the upload") { !g.uploads.isEmpty }
        let three = await SendGateway.tap(c, "three")
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["two", "three"], "the third didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await three.value
        try await g.until("the next in the queue") { g.submits.count >= 3 }
        #expect(g.submits == ["start", "one\n[a.txt]", "two"])
        #expect(g.uploads == ["a.txt"])
        #expect(c.queue.map(\.text) == ["three"])
    }

    /// Two older ones, and a reply's end while the one from the bar uploads: the turn is theirs, one after the other, before
    /// what was sent behind it.
    @Test func bothOlderMessagesGoBeforeWhatWasSentBehind() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [.refused, .refused]
        c.queue = [QueuedMessage(text: "older"), QueuedMessage(text: "old")]
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let two = await SendGateway.tap(c, "two")
        SendGateway.endReply(c)
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older", "old", "two"], "one of them didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await one.value
        _ = await two.value
        try await g.until("the second older one") { g.submits.count >= 3 }
        #expect(g.submits == ["one\n[a.txt]", "older", "old"])
        #expect(g.uploads == ["a.txt"])
        #expect(c.queue.map(\.text) == ["two"])
    }

    /// Nothing was sent behind it: the queue rests. With a gateway that's down, each failed send would use up one more.
    @Test func theQueueRestsWhenNothingWasSentBehindTheOneThatDoesNotGo() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.queue = [QueuedMessage(text: "one"), QueuedMessage(text: "two")]
        g.failures = [.noConnection]
        SendGateway.endReply(c)
        try await g.until("the first queued message") { g.submits.count >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(g.submits == ["start", "one"])
        #expect(c.queue.map(\.text) == ["two"])
    }

    /// The first one's turn has come, and a third is tapped whose file is still on its way into the bar. The first doesn't
    /// go: the third was sent behind it all the same, so the second has the turn, and the third waits for it.
    @Test(arguments: SendGateway.Failure.allCases)
    func aMessageStillWaitingForItsFileDoesNotPassTheQueue(_ failure: SendGateway.Failure) async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        g.failures = [failure]
        g.holdsUploads = true
        c.stageSmall("a.txt")
        _ = await c.barSend("one")
        _ = await c.barSend("two")
        SendGateway.endReply(c)
        try await g.until("the upload") { !g.uploads.isEmpty }
        let file = c.barPicks("c.txt")
        let three = await SendGateway.tap(c, "three")
        g.holdsUploads = false
        try await g.until("the first queued message") { g.submits.count >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        file(true)
        _ = await three.value
        try await g.until("the message after it") { g.submits.count >= 3 }
        #expect(g.submits == ["start", "one\n[a.txt]", "two"], "the third passed the second")
        #expect(c.queue.map(\.text) == ["three"])
        SendGateway.endReply(c)
        try await g.until("the last message") { g.submits.count >= 4 }
        #expect(g.submits.last == "three\n[c.txt]")
    }

    /// The same for words from the Watch, a notification or Siri that wait for the chat to be read again.
    @Test func wordsStillWaitingForTheChatDoNotPassTheQueue() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        g.failures = [.refused]
        g.holdsUploads = true
        c.stageSmall("a.txt")
        _ = await c.barSend("one")
        _ = await c.barSend("two")
        SendGateway.endReply(c)
        try await g.until("the upload") { !g.uploads.isEmpty }
        g.holdsOpening = true
        c.beginResume()
        let words = await SendGateway.tap(c, "from the Watch", inBar: false)
        g.holdsUploads = false
        try await g.until("the first queued message") { g.submits.count >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        // The chat read again says what runs by then.
        g.replyRuns = c.isRunning
        g.holdsOpening = false
        _ = await words.value
        #expect(g.submits == ["start", "one\n[a.txt]", "two"], "the words passed the second")
        #expect(c.queue.map(\.text) == ["from the Watch"])
    }

    /// An edit goes in place of the chat's last message, so it passes nothing: while it waits for the chat to be read again
    /// the queue rests.
    @Test func theQueueRestsThoughAnEditStillWaits() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        _ = await c.barSend("first")
        c.stageSmall("a.txt")
        _ = await c.barSend("one")
        _ = await c.barSend("two")
        SendGateway.endReply(c)
        try await g.until("the upload") { !g.uploads.isEmpty }
        #expect(c.beginEdit(try #require(c.lastResendableID)))
        g.holdsOpening = true
        c.beginResume()
        let edit = Task { await c.resend("changed") }
        try await Task.sleep(for: .milliseconds(200))
        g.failures = [.refused]
        g.holdsUploads = false
        try await g.until("the first queued message") { g.submits.count >= 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(g.submits == ["first", "one\n[a.txt]"])
        #expect(c.queue.map(\.text) == ["two"])
        g.holdsOpening = false
        #expect(await edit.value != .busy, "the edit didn't wait for the chat")
    }

    /// The first doesn't go, a reply's end had come for the older one meanwhile, and that one doesn't go either.
    @Test func whatWasSentBehindItGoesWhenAnOlderOneInBetweenDoesNot() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [.refused, .refused]
        c.queue = [QueuedMessage(text: "older")]
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let two = await SendGateway.tap(c, "two")
        SendGateway.endReply(c)
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older", "two"], "one of them didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await one.value
        _ = await two.value
        try await g.until("the last message") { g.submits.count >= 3 }
        #expect(g.submits == ["one\n[a.txt]", "older", "two"])
        #expect(g.uploads == ["a.txt"])
        #expect(c.queue.isEmpty)
    }

    /// The reply that ended meanwhile was the older one's turn, and no other end comes.
    @Test func anOlderMessageHeldBackAtAReplysEndGoesWhenTheOneBeforeItDoesNot() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        g.failures = [.refused]
        c.queue = [QueuedMessage(text: "older")]
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        SendGateway.endReply(c)
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older"], "the older one didn't wait for the one on its way")
        g.holdsUploads = false
        _ = await first.value
        try await g.until("the older message") { g.submits.count >= 2 }
        #expect(g.submits == ["here it is\n[a.txt]", "older"])
        #expect(g.uploads == ["a.txt"])
    }

    /// The gateway's answer to the first is lost, its reply ends, and the next one goes. The late failure is the first one's
    /// alone: the reply that runs is the second one's, and the third waits for its end.
    @Test func aFailureThatComesLateLeavesTheNextOnesReplyAlone() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsFirstSubmit = true
        let one = await SendGateway.tap(c, "one")
        try await g.until("the first message") { !g.submits.isEmpty }
        c.queue = [QueuedMessage(text: "two"), QueuedMessage(text: "three")]
        SendGateway.endReply(c)
        try await g.until("the second message") { g.submits.count >= 2 }
        g.failures = [.noConnection]
        g.holdsFirstSubmit = false
        _ = await one.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.isRunning, "the second one's reply isn't running any more")
        #expect(g.submits == ["one", "two"])
        #expect(c.queue.map(\.text) == ["three"])
        SendGateway.endReply(c)
        try await g.until("the third message") { g.submits.count >= 3 }
        #expect(g.submits.last == "three")
    }

    /// The same, but the reply that runs by then was asked for on another device. It goes on, and what waits here waits for
    /// its end.
    @Test func aFailureThatComesLateLeavesAnotherDevicesReplyAlone() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsFirstSubmit = true
        let one = await SendGateway.tap(c, "one")
        try await g.until("the first message") { !g.submits.isEmpty }
        SendGateway.endReply(c)
        // The other device's: its start is heard here, and the chat is read again.
        g.replyRuns = true
        let read = g.calls.filter { $0 == "session.resume" }.count
        c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
        try await g.until("the chat read again") { g.calls.filter { $0 == "session.resume" }.count > read }
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.isRunning)
        _ = await c.barSend("two")
        g.failures = [.noConnection]
        g.holdsFirstSubmit = false
        _ = await one.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.isRunning, "the other device's reply isn't running any more")
        #expect(g.submits == ["one"])
        #expect(c.queue.map(\.text) == ["two"])
        SendGateway.endReply(c)
        try await g.until("the second message") { g.submits.count >= 2 }
        #expect(g.submits == ["one", "two"])
    }

    // MARK: Edit and send again

    /// "first" sent and answered, and held in the bar to be edited.
    private func editing(_ g: SendGateway) async throws -> ChatSession {
        let c = try await g.chat()
        _ = await c.barSend("first")
        SendGateway.endReply(c)
        let id = try #require(c.lastResendableID)
        #expect(c.beginEdit(id))
        return c
    }

    @Test func anEditDoesNotPassAMessageOnItsWay() async throws {
        let g = SendGateway(), c = try await editing(g)
        g.holdsUploads = true
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        let edit = Task { await c.resend("changed") }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!g.calls.contains("session.undo"), "the edit took a message back past the one on its way")
        g.holdsUploads = false
        #expect(await edit.value == .busy)
        _ = await first.value
        #expect(g.submits == ["first", "here it is\n[a.txt]"])
    }

    @Test func anEditTakesTheFileInTheBarAlong() async throws {
        let g = SendGateway(), c = try await editing(g)
        c.stageSmall("a.txt")
        #expect(await c.resend("changed") == .sent)
        #expect(g.submits == ["first", "changed\n[a.txt]"])
        SendGateway.endReply(c)
        _ = await c.barSend("next")
        #expect(g.submits.last == "next")
    }

    @Test func afterAnEditThatIsNotTakenBackTheNextGoes() async throws {
        let g = SendGateway(), c = try await editing(g)
        g.refusesUndo = true
        #expect(await c.resend("changed") != .sent)
        _ = await c.barSend("next")
        #expect(g.submits == ["first", "next"])
    }

    // MARK: A chat closed or deleted

    @Test func aMessageThatWaitsForTheOpeningDoesNotGoOnceTheChatIsClosed() async throws {
        let g = SendGateway()
        g.holdsOpening = true
        let c = try await g.chat(opened: false)
        let sending = await SendGateway.tap(c, "one")
        await c.close()
        g.holdsOpening = false
        let left = await sending.value
        #expect(g.submits.isEmpty, "a message went to a closed chat")
        if case .notSent? = left {} else { Issue.record("its words weren't given back: \(String(describing: left))") }
    }

    /// The command's answer comes after the close, with a message to send. A reply runs, so it isn't sent at once: it
    /// doesn't go into the closed chat's queue either.
    @Test func aCommandsMessageDoesNotGoOnceTheChatIsClosed() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        g.holdsCommand = true
        let command = await SendGateway.tap(c, "/tidy")
        try await g.until("the command") { g.calls.contains("slash.exec") }
        await c.close()
        g.holdsCommand = false
        _ = await command.value
        #expect(c.isRunning, "NOT TESTED: no reply ran any more")
        #expect(g.submits == ["start"], "a message went to a closed chat")
        #expect(c.queue.isEmpty, "a message waits in a closed chat")
    }

    @Test func aQueuedMessageDoesNotGoOnceTheChatIsClosed() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        c.queue = [QueuedMessage(text: "a"), QueuedMessage(text: "b")]
        // Its turn has come, and the chat closes before it has begun.
        SendGateway.endReply(c)
        await c.close()
        try await Task.sleep(for: .milliseconds(200))
        #expect(g.submits == ["start"], "a message went to a closed chat")
    }

    @Test func aMessageWhoseUploadHasBegunGoesThoughTheChatIsClosed() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        await c.close()
        g.holdsUploads = false
        _ = await first.value
        #expect(g.submits == ["here it is\n[a.txt]"])
    }
}
