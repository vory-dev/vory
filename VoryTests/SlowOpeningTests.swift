import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// #985: a chat opened with messages on screen whose attach is slow or fails. The messages look like a chat that's ready,
/// so the line above the message field says that it isn't connected. While the answer is still out, a message sent waits
/// and goes later: the line comes after 8 s. Once the attach has failed, a message sent fails: the line comes after 2 s, as
/// for a chat that lost its attach (`ReattachTests`), both counted from the opening. Either way it's the banner from a
/// minute, and once shown it stays until the chat is attached. A chat with nothing to show has other words for it (its
/// title, or the page of a chat that didn't open), and gets no line.
@MainActor @Suite struct SlowOpeningTests {
    /// The gateway, for one chat: each session.resume is held until the test answers it, or refused while `refusing` says so.
    @MainActor private final class Gateway {
        var hold = false
        var refusing: (() -> Error?)?
        private(set) var resumes = 0
        /// How many it has answered with the chat.
        private(set) var attached = 0
        private var held: [CheckedContinuation<Void, Error>] = []
        var waiting: Int { held.count }
        /// The messages it was sent, the live id each went to, and how often it was asked for the chat's usage.
        private(set) var submits: [String] = []
        private(set) var submittedTo: [String] = []
        private(set) var usageReads = 0

        /// Whether the read of a chat's usage, which follows its attach, waits for `endUsage`.
        var holdUsage = false
        private var usageHeld: [CheckedContinuation<Void, Error>] = []
        var usageWaiting: Int { usageHeld.count }

        /// Ends every read of the usage held, answered or with `error`, and holds no more.
        func endUsage(_ error: Error? = nil) {
            holdUsage = false
            let all = usageHeld
            usageHeld = []
            for c in all { if let error { c.resume(throwing: error) } else { c.resume() } }
        }

        /// The nth attach is answered with the live id "rtn" and a reply "Answer n", so a test can tell whose answer the chat took.
        func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
            if method == "prompt.submit" {
                submits.append(params["text"]?.stringValue ?? "")
                submittedTo.append(params["session_id"]?.stringValue ?? "")
            }
            if method == "session.usage" {
                usageReads += 1
                if holdUsage { try await withCheckedThrowingContinuation { usageHeld.append($0) } }
            }
            guard method == "session.resume" else { return .object([:]) }
            resumes += 1
            let n = resumes
            if let error = refusing?() { throw error }
            if hold { try await withCheckedThrowingContinuation { held.append($0) } }
            attached += 1
            return ["session_id": .string("rt\(n)"), "running": false, "messages": [
                ["role": "user", "text": "Is the export done?", "timestamp": 1_000, "row_id": 1],
                ["role": "assistant", "text": .string("Answer \(n)"), "timestamp": 1_010, "row_id": 2],
            ]]
        }

        /// Answers every call held, and holds no more.
        func answer() {
            hold = false
            let all = held
            held = []
            for c in all { c.resume() }
        }

        /// Answers the call held longest, and goes on holding.
        func answerFirst() {
            if !held.isEmpty { held.removeFirst().resume() }
        }

        /// Refuses every call held, and holds no more.
        func refuse() {
            hold = false
            let all = held
            held = []
            for c in all { c.resume(throwing: Self.refusal) }
        }

        static let refusal = RPCError(code: 5000, message: "session could not be resumed")
    }

    /// Runs `body` with the transcript cache rooted in a new temporary folder for this task alone.
    private func inOwnRoot(_ body: () async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            TranscriptCache.flush()
            try? FileManager.default.removeItem(at: dir)
        }
        try await TranscriptCache.$testRoot.withValue(dir) {
            try #require(TranscriptCache.root() == dir)
            try await body()
        }
    }

    /// The stored chat "s1", its attach answered by `g` and its waits on `clock`. `kept`: this device has its two messages.
    private func chat(_ g: Gateway, _ clock: ReattachTests.ManualClock, kept: Bool) throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        if kept {
            let rows = TranscriptItem.fromHistory([
                TranscriptMessage(role: "user", text: "Is the export done?", timestamp: 1_000, rowId: 1),
                TranscriptMessage(role: "assistant", text: "It finished at two.", timestamp: 1_010, rowId: 2),
            ])
            TranscriptCache.save(rows, connection: conn.id, storedID: "s1")
            TranscriptCache.flush()
        }
        let c = ChatSession(runtime: rt, storedID: "s1", title: nil)
        c.reattachClock = clock.reattach
        c.gatewayStandIn = { method, params in try await g.call(method, params) }
        return c
    }

    /// Opened as a tap on its row opens it, its page on screen.
    private func open(_ c: ChatSession, _ clock: ReattachTests.ManualClock) async {
        c.beginResume()
        c.cameOnScreen()
        await clock.settle()
    }

    /// Waits until `done` holds, for the work done off the main actor (up to 5 s). When that runs out it says what it saw.
    private func until(_ g: Gateway, _ c: ChatSession, sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        guard !done() else { return }
        Issue.record("the wait ran out: asked \(g.resumes) times, attached \(g.attached), \(g.waiting) held, usage held \(g.usageWaiting); opening \(c.isResuming), the line \(c.reattachShow), the error \(c.resumeError ?? "none")", sourceLocation: sourceLocation)
    }

    /// The bot's words on screen. This device's kept ones are "It finished at two."
    private func replies(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .assistant(let text, _, _) = $0.kind { text } else { nil } }
    }

    @Test func keptMessagesAndNoAnswerSaySo() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try #require(c.items.count == 2, "the kept messages aren't on screen")
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(3)
            #expect(c.reattachShow == .none, "at 3 s")
            await clock.advance(4)
            #expect(c.reattachShow == .none, "at 7 s")
            await clock.advance(2)
            #expect(c.reattachShow == .reconnecting, "at 9 s")
            await clock.advance(52)
            #expect(c.reattachShow == .failed, "at 61 s")
            g.answer()
            try await until(g, c) { !c.isResuming && c.reattachShow == .none }
            #expect(!c.isResuming)
            #expect(c.reattachShow == .none, "attached")
            #expect(c.resumeError == nil)
        }
    }

    @Test func keptMessagesAndARefusalSaySoAndTryAgain() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { clock.elapsed < 15 ? Gateway.refusal : nil }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { g.resumes == 1 && !c.isResuming }
            try #require(c.items.count == 2, "the kept messages aren't on screen")
            try #require(g.resumes == 1, "the opening wasn't refused")
            await clock.advance(1)
            #expect(c.reattachShow == .none, "at 1 s")
            await clock.advance(2)
            #expect(c.reattachShow == .reconnecting, "at 3 s")
            for _ in 0..<80 { await clock.advance(0.5) }
            try await until(g, c) { c.reattachShow == .none && c.resumeError == nil }
            #expect(g.resumes > 1, "not tried again")
            #expect(c.reattachShow == .none, "attached")
            #expect(c.resumeError == nil, "a send would still be refused")
            #expect(c.openFailure == nil)
        }
    }

    /// Slow past 8 s, then refused, refused again, then attached: the line is there at every read until the attach.
    @Test func onceShownTheLineStaysUntilTheChatIsAttached() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try #require(c.items.count == 2, "the kept messages aren't on screen")
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(8.5)
            var gone: [Double] = []
            for step in 0..<60 {
                if step == 8 {
                    g.refusing = { clock.elapsed < 20 ? Gateway.refusal : nil }
                    g.refuse()
                    try await until(g, c) { !c.isResuming }
                }
                if g.attached == 0, c.reattachShow == .none { gone.append(clock.elapsed) }
                await clock.advance(0.5)
            }
            #expect(gone.isEmpty, "no line at \(gone) s")
            #expect(g.resumes > 2, "tried \(g.resumes) times")
            #expect(g.attached == 1)
            try await until(g, c) { c.reattachShow == .none && c.resumeError == nil }
            #expect(c.reattachShow == .none, "attached")
            #expect(c.resumeError == nil, "a send would still be refused")
        }
    }

    /// An attach refused at 5 s: the line at once, as 2 s have passed since the opening.
    @Test func aRefusalAfterTwoSecondsSaysSoAtOnce() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try #require(c.items.count == 2, "the kept messages aren't on screen")
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(5)
            #expect(c.reattachShow == .none, "at 5 s, the answer still out")
            g.refuse()
            try await until(g, c) { !c.isResuming }
            await clock.settle()
            #expect(c.reattachShow == .reconnecting, "at 5 s, refused")
            for _ in 0..<10 { await clock.advance(0.5) }
            try await until(g, c) { c.reattachShow == .none && c.resumeError == nil }
            #expect(g.attached == 1, "not tried again")
            #expect(c.reattachShow == .none, "attached")
        }
    }

    /// Passes before the fix too: a quick opening says nothing, then or later.
    @Test func aQuickOpeningSaysNothing() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(1)
            g.answer()
            try await until(g, c) { !c.isResuming }
            for _ in 0..<130 {
                await clock.advance(0.5)
                #expect(c.reattachShow == .none, "at \(clock.elapsed) s")
            }
            #expect(g.resumes == 1)
        }
    }

    /// Passes before the fix too: the title and the page speak for a chat with nothing to show.
    @Test func nothingToShowGetsNoLine() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: false)
            await open(c, clock)
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(10)
            #expect(c.items.isEmpty)
            #expect(c.showsSyncing)
            #expect(c.reattachShow == .none)
            g.answer()
            try await until(g, c) { !c.isResuming }
        }
    }

    /// Passes before the fix too: the line must not cost the gateway a second attach beside the first.
    @Test func aSlowOpeningIsAskedForOnce() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            for _ in 0..<40 { await clock.advance(0.5) }
            #expect(g.resumes == 1, "asked \(g.resumes) times in 20 s")
            g.answer()
            try await until(g, c) { !c.isResuming }
        }
    }

    /// Passes before the fix too: a chat the gateway no longer has is said at once, and not tried again.
    @Test func aChatThatIsGoneGetsNoLine() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { RPCError(code: 4007, message: "session not found") }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            #expect(c.banner == ChatSession.goneBanner)
            for _ in 0..<20 { await clock.advance(0.5) }
            #expect(c.reattachShow == .none)
            #expect(g.resumes == 1)
        }
    }

    // MARK: The connection lost while the usage is read (#1000)

    /// The chat is attached by then, so it has lost its attach like any other, and says so.
    @Test func aConnectionLostWhileTheUsageIsReadIsSaid() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.holdUsage = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { g.usageWaiting == 1 }
            try #require(g.attached == 1 && g.usageWaiting == 1, "CASE NOT MADE: the chat isn't attached with its usage being read")
            c.socketWent()
            g.endUsage(SocketError.notConnected)
            try await until(g, c) { !c.isResuming }
            // As in `awayAndBackASlowOpeningCountsFromTheReturn`: the wait for the line begins before the clock moves.
            await clock.settle()
            await clock.advance(1)
            #expect(c.reattachShow == .none, "at 1 s")
            await clock.advance(2)
            #expect(c.reattachShow == .reconnecting, "at 3 s, the connection lost")
            #expect(g.resumes == 1)
        }
    }

    /// The connection goes just before the usage is asked for, so that call waits for the new one, and is still out when the
    /// reconnect has the chats attached again. This chat is attached again with them.
    @Test func aReconnectWhileTheUsageIsReadAttachesTheChatAgain() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.holdUsage = true
            let c = try chat(g, clock, kept: true)
            c.runtime.registry.add(c)
            await open(c, clock)
            try await until(g, c) { g.usageWaiting == 1 }
            try #require(g.attached == 1 && g.usageWaiting == 1, "CASE NOT MADE: the chat isn't attached with its usage being read")
            c.socketWent()
            c.runtime.reattachChats(all: true)
            await clock.settle()
            g.endUsage()
            try await until(g, c) { g.attached == 2 && !c.isResuming }
            #expect(g.attached == 2, "not attached on the new connection: asked \(g.resumes) times")
            try await until(g, c) { c.reattachShow == .none && c.runtimeID == "rt2" }
            #expect(c.reattachShow == .none && c.runtimeID == "rt2", "attached")
            #expect(c.resumeError == nil)
        }
    }

    // MARK: Attached for another device's reply

    /// Opened, then its attach lost and two tries refused: the line is there, and the next try is seconds away.
    private func inTrouble(_ g: Gateway, _ clock: ReattachTests.ManualClock) async throws -> ChatSession {
        let c = try chat(g, clock, kept: true)
        await open(c, clock)
        try await until(g, c) { !c.isResuming }
        c.socketWent()
        g.refusing = { Gateway.refusal }
        c.reattachNow()
        try await until(g, c) { g.resumes == 2 }
        await clock.settle()
        await clock.advance(3)
        try #require(g.attached == 1 && g.resumes == 3 && c.reattachShow == .reconnecting, "CASE NOT MADE: asked \(g.resumes) times, the line \(c.reattachShow)")
        return c
    }

    /// A reply begins that was asked for on another device, and the chat is read again for it. That attaches it: the line
    /// goes, and the next try doesn't come.
    @Test func anotherDevicesReplyThatAttachesTheChatEndsTheLine() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            let c = try await inTrouble(g, clock)
            g.refusing = nil
            c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
            try await until(g, c) { g.attached == 2 && c.reattachShow == .none }
            try #require(g.attached == 2, "CASE NOT MADE: the chat wasn't read again for the reply")
            #expect(c.reattachShow == .none, "the line stays though the chat is attached")
            for _ in 0..<80 { await clock.advance(0.5) }
            #expect(g.resumes == 4, "asked \(g.resumes - 4) times more once it was attached")
        }
    }

    /// Passes before the fix too: read again for the reply and refused, the chat isn't attached. The line stays, and the
    /// schedule's next try attaches it.
    @Test func anotherDevicesReplyThatDoesNotAttachTheChatLeavesTheLine() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            let c = try await inTrouble(g, clock)
            c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
            await clock.settle()
            try #require(g.resumes == 4, "CASE NOT MADE: the chat wasn't read again for the reply")
            #expect(c.reattachShow == .reconnecting, "the line went though the chat isn't attached")
            g.refusing = nil
            for _ in 0..<20 { await clock.advance(0.5) }
            try await until(g, c) { c.reattachShow == .none }
            #expect(g.attached == 2 && c.reattachShow == .none, "not tried again: asked \(g.resumes) times")
        }
    }

    /// The gateway said that it no longer has the chat, and then a reply begins in it. It's there after all: the banner goes,
    /// and a connection lost later is said as in any chat.
    @Test func aGoneChatThatAnotherDevicesReplyAttachesIsThereAgain() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { RPCError(code: 4007, message: "session not found") }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            try #require(c.banner == ChatSession.goneBanner, "CASE NOT MADE: the chat isn't said to be gone")
            g.refusing = nil
            c.handle(event: GatewayEvent(type: "message.start", sessionID: "s1", payload: .object([:])))
            try await until(g, c) { g.attached == 1 && c.banner == nil }
            try #require(g.attached == 1, "CASE NOT MADE: the chat wasn't read again for the reply")
            #expect(c.banner == nil, "still said to be gone")
            #expect(c.resumeError == nil, "a send would still be refused")
            c.socketWent()
            await clock.settle()
            await clock.advance(3)
            #expect(c.reattachShow == .reconnecting, "a connection lost later isn't said")
        }
    }

    // MARK: With the fix's own code

    /// A chat whose opening failed while its page wasn't there, tapped in the list: the tap opens it again and its page comes
    /// up, in either order. The gateway gets one request for the two.
    @Test(arguments: [true, false])
    func aFailedChatOpenedFromTheListIsAskedForOnce(pageFirst: Bool) async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { Gateway.refusal }
            let c = try chat(g, clock, kept: true)
            c.runtime.registry.add(c)
            c.beginResume()
            try await until(g, c) { !c.isResuming }
            await clock.advance(3)
            try #require(g.resumes == 1 && c.resumeError != nil, "CASE NOT MADE: the opening didn't fail once")
            g.refusing = nil
            g.hold = true
            if pageFirst { c.cameOnScreen() }
            _ = try await c.runtime.openChat(storedID: "s1", title: nil, profile: "default")
            if !pageFirst { c.cameOnScreen() }
            for _ in 0..<40 { await clock.advance(0.5) }
            #expect(g.resumes == 2, "asked \(g.resumes - 1) times for one tap")
            #expect(c.isResuming)
            g.answer()
            try await until(g, c) { !c.isResuming }
            #expect(c.runtimeID == "rt2" && c.resumeError == nil && c.reattachShow == .none)
        }
    }

    /// Refused, then opened again by a connection that comes up: the time counts on from the first opening, the line never
    /// goes, and the schedule's own tries end.
    @Test func openedAgainAfterAFailureTheTimeCountsOn() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { Gateway.refusal }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            await clock.advance(3)
            try #require(c.reattachShow == .reconnecting, "no line at 3 s")
            g.refusing = nil
            g.hold = true
            let before = g.resumes
            #expect(c.retryFailedAttach())
            #expect(c.reattachShow == .reconnecting, "the line went as the chat was opened again")
            var gone: [Double] = []
            for _ in 0..<112 {
                await clock.advance(0.5)
                if c.reattachShow != .reconnecting { gone.append(clock.elapsed) }
            }
            #expect(gone.isEmpty, "no line at \(gone) s")
            #expect(g.resumes == before + 1, "asked \(g.resumes - before) times")
            await clock.advance(2)
            #expect(c.reattachShow == .failed, "at 61 s")
            g.answer()
            try await until(g, c) { !c.isResuming }
            #expect(c.reattachShow == .none && c.resumeError == nil)
        }
    }

    /// The chat asked for again (its row tapped once more) while a try is on its way: that try ends, and its late answer
    /// isn't taken for the new opening's.
    @Test func askedForAgainDuringATryThatTryEnds() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { Gateway.refusal }
            let c = try chat(g, clock, kept: true)
            c.runtime.registry.add(c)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            g.refusing = nil
            g.hold = true
            await clock.advance(3)
            try #require(g.waiting == 1, "no try is on its way")
            let again = try await c.runtime.openChat(storedID: "s1", title: nil, profile: "default")
            #expect(again === c)
            await clock.settle()
            try #require(g.waiting == 2, "the chat wasn't opened again")
            #expect(c.isResuming && c.reattachShow == .reconnecting)
            g.answerFirst()
            // Its rows would be made off the main actor.
            try await Task.sleep(for: .milliseconds(200))
            await clock.settle()
            #expect(c.isResuming && c.reattachShow == .reconnecting, "the old try's answer ended the opening")
            #expect(c.runtimeID != "rt2", "the chat took the old try's live id")
            #expect(replies(c) == ["It finished at two."], "the chat took the old try's messages")
            g.answerFirst()
            try await until(g, c) { !c.isResuming }
            #expect(c.reattachShow == .none && c.resumeError == nil)
            #expect(c.runtimeID == "rt3")
            #expect(replies(c) == ["Answer 3"])
            for _ in 0..<80 { await clock.advance(0.5) }
            #expect(g.resumes == 3, "asked \(g.resumes) times")
        }
    }

    /// Try again in an opening slow for a minute: a new one takes its place, the old one's late answer ends nothing, and a
    /// message that waited goes once, after the attach.
    @Test func tryAgainTakesTheSlowOpeningsPlace() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(61)
            try #require(c.reattachShow == .failed, "no banner at 61 s")
            let sending = Task { await c.send("Still there?") }
            await clock.settle()
            c.tryAgain()
            await clock.settle()
            #expect(g.waiting == 2, "not tried")
            #expect(c.reattachShow == .failed, "the banner went before the attach")
            g.answerFirst()
            // Its rows would be made off the main actor.
            try await Task.sleep(for: .milliseconds(200))
            await clock.settle()
            #expect(c.isResuming, "the old opening's answer ended the new one")
            #expect(c.runtimeID != "rt1", "the chat took the old opening's live id")
            #expect(replies(c) == ["It finished at two."], "the chat took the old opening's messages")
            #expect(g.submits.isEmpty, "sent before the attach")
            g.answerFirst()
            let left = await sending.value
            #expect(left == nil)
            #expect(g.submits == ["Still there?"])
            #expect(g.submittedTo == ["rt2"])
            #expect(replies(c) == ["Answer 2"])
            #expect(c.reattachShow == .none && c.resumeError == nil)
        }
    }

    /// Away and back during a slow opening: it counts from the return, and isn't asked for twice.
    @Test func awayAndBackASlowOpeningCountsFromTheReturn() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            await clock.advance(9)
            try #require(c.reattachShow == .reconnecting, "no line at 9 s")
            c.wentAwayForReattach()
            await clock.advance(100)
            c.cameBackForReattach()
            #expect(c.reattachShow == .none, "at the return")
            // The wait for the line begins in a task of its own: before the clock moves, or it would count from later.
            await clock.settle()
            await clock.advance(7)
            #expect(c.reattachShow == .none, "7 s after it")
            await clock.advance(2)
            #expect(c.reattachShow == .reconnecting, "9 s after it")
            #expect(g.resumes == 1)
            g.answer()
            try await until(g, c) { !c.isResuming }
            #expect(c.reattachShow == .none)
        }
    }

    /// An opening that fails while the app is away (the phone was locked meanwhile): no line, no banner and no try until the
    /// return, which tries it at once and counts from then.
    @Test func anOpeningThatFailsWhileAwayWaitsForTheReturn() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            c.runtime.registry.add(c)
            await open(c, clock)
            try #require(g.waiting == 1, "the attach isn't waiting")
            await clock.advance(1)
            c.runtime.isAway = true
            await clock.advance(100)
            g.refuse()
            try await until(g, c) { !c.isResuming }
            try #require(c.resumeError != nil, "the opening wasn't refused")
            #expect(c.reattachShow == .none, "as it failed, away")
            await clock.advance(100)
            #expect(c.reattachShow == .none, "later, away")
            #expect(g.resumes == 1, "tried while away")
            g.hold = true
            c.runtime.isAway = false
            #expect(c.reattachShow == .none, "at the return")
            await clock.settle()
            #expect(g.resumes == 2, "not tried at the return")
            await clock.advance(1)
            #expect(c.reattachShow == .none, "1 s after it")
            await clock.advance(2)
            #expect(c.reattachShow == .reconnecting, "3 s after it")
            g.answer()
            try await until(g, c) { c.reattachShow == .none && c.resumeError == nil }
            #expect(c.reattachShow == .none && c.resumeError == nil)
        }
    }

    /// Three reconnects during one slow opening that is then refused: it's begun again once at once, and after that only the
    /// schedule's tries come (the wait after two failures is 5 s, give or take a fifth).
    @Test func severalReconnectsDuringAnOpeningBeginItAgainOnce() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.hold = true
            let c = try chat(g, clock, kept: true)
            c.runtime.registry.add(c)
            await open(c, clock)
            for _ in 0..<3 {
                c.runtime.reattachChats(all: true)
                await clock.settle()
            }
            try #require(g.resumes == 1 && g.waiting == 1, "a reconnect began a second opening beside the first")
            g.refusing = { Gateway.refusal }
            g.refuse()
            try await until(g, c) { g.resumes > 1 && !c.isResuming }
            await clock.settle()
            #expect(g.resumes == 2, "asked \(g.resumes) times at once")
            await clock.advance(3)
            #expect(g.resumes == 2, "asked \(g.resumes) times within 3 s")
            await clock.advance(4)
            #expect(g.resumes == 3, "asked \(g.resumes) times within 7 s")
        }
    }

    /// A message sent right after the refusal, and one while a try is on its way: neither goes, and the words stay with the
    /// person. After the attach a message goes, once, and the chat's usage was read.
    @Test func afterARefusalNothingGoesUntilTheChatIsAttached() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { Gateway.refusal }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            g.refusing = nil
            g.hold = true
            func notSent(_ left: ChatSession.SendLeft?) -> Bool { if case .notSent? = left { true } else { false } }
            let rightAfter = await c.send("Right after")
            #expect(notSent(rightAfter))
            await clock.advance(3)
            try #require(g.waiting == 1, "no try is on its way")
            let during = await c.send("During the try")
            #expect(notSent(during))
            #expect(g.submits.isEmpty && c.items.count == 2)
            g.answer()
            try await until(g, c) { c.resumeError == nil && g.usageReads > 0 }
            #expect(g.usageReads > 0, "the usage wasn't read")
            let after = await c.send("After the attach")
            #expect(after == nil)
            #expect(g.submits == ["After the attach"])
        }
    }

    /// A later try finds that the gateway no longer has the chat: its own banner, no line, no more tries.
    @Test func aTryThatFindsTheChatGoneEndsTheTries() async throws {
        try await inOwnRoot {
            let g = Gateway(), clock = ReattachTests.ManualClock()
            g.refusing = { g.resumes < 2 ? Gateway.refusal : RPCError(code: 4007, message: "session not found") }
            let c = try chat(g, clock, kept: true)
            await open(c, clock)
            try await until(g, c) { !c.isResuming }
            for _ in 0..<80 { await clock.advance(0.5) }
            #expect(c.banner == ChatSession.goneBanner)
            #expect(c.reattachShow == .none)
            #expect(c.openFailure == .noSuchChat && c.resumeError != nil)
            #expect(g.resumes == 2, "asked \(g.resumes) times")
        }
    }
}
