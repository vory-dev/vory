import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// What the list of bots and groups shows beside the gateway's own answers, and what it keeps for the next run (#725).
@MainActor
@Suite struct BotsKeptTests {
    private let start = 1_796_000_000.0

    /// The gateway's list from now on: gizmo's Bot Chat with these words and this time. Nil leaves the key out.
    private func says(_ p: TwoBots, _ words: String?, at: Double? = nil, id: String = "bc", now: String? = nil) {
        var chat: [String: JSONValue] = ["id": .string(id), "resolved_id": .string(now ?? id), "title": "Bot Chat"]
        chat["preview"] = words.map { .string($0) }
        chat["last_active"] = at.map { .number($0) }
        p.store.list = .json(.object(["profiles": .array([.object(["name": "gizmo", "canonical_session": .object(chat)])])]))
    }

    /// What the gateway has of gizmo's Bot Chat. An attach is answered as Hermes's session authority does it (v0.23.4 and v1.0.8): the messages
    /// it has written down by then, and whether a turn runs. The words of a reply that's still being written aren't in that answer.
    @MainActor private final class Written {
        private(set) var messages: [JSONValue] = []
        var isRunning = false
        /// How many attaches were answered.
        var answers = 0
        func add(_ role: String, _ words: String) {
            messages.append(["role": .string(role), "content": .string(words), "row_id": .number(Double(messages.count + 1)),
                             "timestamp": .number(Date.now.timeIntervalSince1970)])
        }
    }

    /// gizmo's Bot Chat, open and attached with nothing missed, and what the gateway has of it.
    private func attached(_ p: TwoBots) async throws -> (chat: ChatSession, there: Written) {
        p.rt.sessionAuthority = true
        let there = Written()
        let c = try await p.open("bc", "Bot Chat", of: "gizmo", Attaches()), usual = c.gatewayStandIn
        c.gatewayStandIn = { method, params in
            guard let usual, case .object(var answer) = try await usual(method, params) else { throw CancellationError() }
            if method == "session.resume" {
                answer["subscription_id"] = "sub-1"
                answer["messages"] = .array(there.messages)
                answer["running"] = .bool(there.isRunning)
                there.answers += 1
            }
            return .object(answer)
        }
        await c.awaitResume()
        try #require(c.isComplete, "NOT TESTED: the chat isn't attached whole; \(p.soFar)")
        return (c, there)
    }

    /// A turn begins that wasn't sent from here, so the chat attaches again to learn of it. Ends once that answer is in the thread. `words`: the
    /// person's; nil while the gateway hasn't written them down.
    private func begin(_ open: (chat: ChatSession, there: Written), _ words: String?, at place: SourceLocation = #_sourceLocation) async throws {
        let (c, there) = open, before = there.answers
        there.isRunning = true
        if let words { there.add("user", words) }
        c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
        // The row the reply is written into goes with the answer, which doesn't have it.
        @MainActor func isIn() -> Bool {
            there.answers > before && !c.isBuildingSnapshot && !c.items.contains { if case .assistant(_, _, true) = $0.kind { true } else { false } }
        }
        for _ in 0..<500 where !isIn() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isIn() && c.isRunning && c.items.count == there.messages.count,
                     "NOT TESTED: the turn isn't in the thread: \(there.answers - before) answers, running \(c.isRunning), \(c.items.map(\.kind))", sourceLocation: place)
    }

    /// It's over: the reply is written down first, and then the chat hears of it. Without a reply it was stopped.
    private func end(_ open: (chat: ChatSession, there: Written), reply: String?) {
        if let reply { open.there.add("assistant", reply) }
        open.there.isRunning = false
        open.chat.handle(event: GatewayEvent(type: "message.complete", sessionID: open.chat.runtimeID,
                                             payload: reply.map { ["text": .string($0), "status": "complete"] } ?? ["status": "interrupted"]))
    }

    /// A whole turn: the person's words, and the reply.
    private func turn(_ open: (chat: ChatSession, there: Written), _ words: String, reply: String?, at place: SourceLocation = #_sourceLocation) async throws {
        try await begin(open, words, at: place)
        end(open, reply: reply)
    }

    /// Waits until the row says this, 5 s at most, and says what it said last.
    private func row(_ p: TwoBots, says words: String?, at place: SourceLocation = #_sourceLocation) async {
        for _ in 0..<500 where p.rt.botsKept.lastWords(of: "gizmo") != words { try? await Task.sleep(for: .milliseconds(10)) }
        let last = p.rt.botsKept.lastWords(of: "gizmo")
        #expect(last == words, "the row says \(last ?? "nothing")", sourceLocation: place)
    }

    // MARK: Which words are newer

    /// What was said here stands until an answer that was asked for afterward has other words than the gateway had before.
    @Test func whatWasSaidHereStandsUntilTheGatewayHasNewerWords() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "Old words")
        let open = try await attached(p)
        try await turn(open, "How is it going?", reply: "All **done**.")
        await row(p, says: "All done.")
        // Asked for afterward, and the gateway hasn't written it down yet.
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "All done.")
        says(p, "Written elsewhere since", at: start + 60)
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "Written elsewhere since")
        // That holds once and for all: then the gateway's words count, also those it had before.
        try await Task.sleep(for: .milliseconds(200))
        says(p, "Old words", at: start)
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "Old words")
    }

    /// An answer that was on its way knows nothing of it.
    @Test func anAnswerAskedForBeforeChangesNothing() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        let open = try await attached(p)
        says(p, "Words on their way", at: start + 1)
        p.store.holds = true
        let reads = p.store.reads
        let read = Task { try await p.s.load() }
        for _ in 0..<500 where p.store.reads == reads { try await Task.sleep(for: .milliseconds(10)) }
        try #require(p.store.reads == reads + 1, "NOT TESTED: no list is on its way; \(p.soFar)")
        try await turn(open, "And now?", reply: "Here you are.")
        await row(p, says: "Here you are.")
        p.store.release()
        try await read.value
        #expect(p.s.lastWords(of: "gizmo") == "Words on their way")
        #expect(kept.lastWords(of: "gizmo") == "Here you are.")
    }

    /// Stopped before a reply came, and left: the person's own words stay, with nothing in front.
    @Test func aMessageWithoutAReplyIsTheLastThingSaid() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        let open = try await attached(p)
        try await turn(open, "Never mind.", reply: nil)
        await row(p, says: "Never mind.")
        open.chat.leave()
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "Never mind.")
    }

    /// Of a turn begun elsewhere the gateway's answer has no word at first: the person's are written down a moment after it began, the reply's
    /// once it's whole. Until then the row keeps the words it had and says that the bot works. Stopped by then, it's the gateway's list that
    /// brings the person's words.
    @Test(arguments: ["The second reply.", nil]) func aTurnWithoutItsWordsLeavesTheRowAsItWas(reply: String?) async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        let open = try await attached(p)
        try await turn(open, "Hello", reply: "The first reply.")
        await row(p, says: "The first reply.")
        try await begin(open, nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(kept.lastWords(of: "gizmo") == "The first reply.")
        #expect(kept.doing("gizmo") == .working)
        end(open, reply: reply)
        try await Task.sleep(for: .milliseconds(200))
        await row(p, says: reply ?? "The first reply.")
        #expect(kept.doing("gizmo") == .rest)
        guard reply == nil else { return }
        says(p, "Never mind.", at: start + 60)
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == "Never mind.")
    }

    /// A new id of the same chat keeps what was said here. Another chat in its place doesn't have it.
    @Test(arguments: [true, false]) func aNewIDKeepsItAndAReplacedChatDoesNot(same: Bool) async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        try await turn(try await attached(p), "Hello", reply: "Hello yourself.")
        await row(p, says: "Hello yourself.")
        // The same words as before, so that only the id tells the two apart.
        if same { says(p, "Old words", at: start, now: "bc-2") } else { says(p, "Old words", at: start, id: "other") }
        try await p.s.load()
        #expect(kept.lastWords(of: "gizmo") == (same ? "Hello yourself." : "Old words"))
    }

    /// The gateway's time can be behind. The row doesn't go down for it.
    @Test func theTimeIsTheLaterOne() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        kept.attach(p.rt)
        try await p.s.load()
        #expect(kept.lastActive(of: "gizmo")?.timeIntervalSince1970 == start)
        let before = Date.now
        try await turn(try await attached(p), "Hello", reply: "Hello yourself.")
        await row(p, says: "Hello yourself.")
        try #require(before.timeIntervalSince1970 > start || kept.lastActive(of: "gizmo") != nil)
        let at = try #require(kept.lastActive(of: "gizmo")).timeIntervalSince1970
        #expect(at >= max(before.timeIntervalSince1970, start))
        let far = Date.now.addingTimeInterval(3600).timeIntervalSince1970
        says(p, "Newer words", at: far)
        try await p.s.load()
        #expect(try #require(kept.lastActive(of: "gizmo")).timeIntervalSince1970 == far)
    }

    // MARK: What it does

    /// An open chat says itself what its bot does, whatever the gateway said of it before.
    @Test func anOpenChatSpeaksForItself() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        says(p, "Old words", at: start)
        p.s.gateway?.active = { _, _ in ["sessions": [["id": "live", "session_key": "bc", "title": "Bot Chat", "status": "waiting"]]] }
        kept.attach(p.rt)
        try await p.s.load()
        await p.s.askWhoWorks(each: false) { _ in false }
        #expect(kept.doing("gizmo") == .needsYou && kept.doing("ada") == .rest)
        let c = try await attached(p).chat
        #expect(kept.doing("gizmo") == .rest)
        c.handle(event: GatewayEvent(type: "message.start", sessionID: c.runtimeID, payload: .object([:])))
        #expect(kept.doing("gizmo") == .working && kept.heardChat(of: "gizmo") === c)
    }

    // MARK: The next run

    /// The gateway's bots, by the app's own read of them.
    private func names(_ p: TwoBots, _ bots: String = #"{"name": "ada"}, {"name": "gizmo"}"#, at place: SourceLocation = #_sourceLocation) async throws {
        ProfilesAnswer.set(p.host, #"{"profiles": ["# + bots + "]}")
        await p.rt.loadProfiles()
        try #require(p.rt.profilesLoaded, "NOT TESTED: the bots never came", sourceLocation: place)
    }
    private func inOwnRoot(_ body: () async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            TranscriptCache.flush()
            try? FileManager.default.removeItem(at: dir)
        }
        try await TranscriptCache.$testRoot.withValue(dir) { try await body() }
    }
    private func file(_ p: TwoBots) -> BotsKept.File? {
        TranscriptCache.flush()
        return TranscriptCache.loadBots(connection: p.rt.connection.id)
    }
    /// Waits until the file is as wanted, 5 s at most.
    private func written(_ p: TwoBots, at place: SourceLocation = #_sourceLocation, _ done: (BotsKept.File) -> Bool) async {
        for _ in 0..<500 where file(p).map(done) != true { try? await Task.sleep(for: .milliseconds(10)) }
        if file(p).map(done) != true { Issue.record("Waited 5 s. The file by then: \(file(p).map { "\($0)" } ?? "none")", sourceLocation: place) }
    }
    private func room(_ id: String, seq: Int? = 7) -> Room {
        Room(roomId: id, name: "Weekend", members: [RoomMember(memberId: "m1", profile: "gizmo", handle: "gizmo", displayName: "Gizmo")], updatedAt: start, latestSeq: seq)
    }

    /// The answer is written, with a bot's names alone, and the next run begins with it. It counts as none: it doesn't say whose the chat is.
    @Test func theNextRunBeginsWithTheLastAnswer() async throws {
        try await inOwnRoot {
            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self]), kept = p.rt.botsKept
            let bots = #"{"name": "gizmo", "display_name": "Gizmo", "bot_title": "Helper", "model": "demo/model", "path": "/srv/hermes"}"#
            says(p, "Old words", at: start)
            kept.attach(p.rt)
            #expect(file(p) == nil, "written before any answer")
            try await names(p, bots)
            try await p.s.load()
            kept.take(groups: [room("r1")], driver: true)
            kept.take(.init(words: "Gizmo: Hi", at: Date(timeIntervalSince1970: start), seq: 6, kind: "message.member", upTo: 7), of: room("r1"))
            await written(p) { $0.groupSaid["r1"] != nil && $0.said["gizmo"] != nil }
            let url = try #require(TranscriptCache.botsURL(connection: p.rt.connection.id)), text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("demo/model") && !text.contains("hermes"), "\(text)")

            let next = GatewayRuntime(connection: p.rt.connection, store: ConnectionStore(defaults: try #require(UserDefaults(suiteName: "dev.vory.tests.botskept")), connections: []))
            next.botsKept.attach(next)
            #expect(next.botsKept.bots.map(\.name) == ["gizmo"] && next.botsKept.bots.first?.displayName == "Gizmo" && next.profiles.isEmpty)
            #expect(next.botsKept.lastWords(of: "gizmo") == "Old words" && next.botsKept.groups?.map(\.roomId) == ["r1"])
            #expect(next.botsKept.groupSaid["r1"]?.words == "Gizmo: Hi" && next.botsKept.groupSaid["r1"]?.upTo == 7)
            #expect(next.botChats.isBotChat("bc") == nil && next.botsKept.doing("gizmo") == .rest)
        }
    }

    /// A bot or a group that's gone goes from the file with the answer that says so.
    @Test func whoIsGoneIsNotKept() async throws {
        try await inOwnRoot {
            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self]), kept = p.rt.botsKept
            says(p, "Old words", at: start)
            kept.attach(p.rt)
            try await names(p)
            try await p.s.load()
            kept.take(groups: [room("r1"), room("r2")], driver: nil)
            kept.take(.init(words: "Gizmo: Hi", seq: 6), of: room("r2"))
            await written(p) { $0.groups?.count == 2 && $0.groupSaid["r2"] != nil && $0.said["gizmo"] != nil }
            kept.remove(room("r2"))
            await written(p) { $0.groups?.map(\.roomId) == ["r1"] && $0.groupSaid.isEmpty }
            kept.take(groups: [], driver: nil)
            await written(p) { $0.groups?.isEmpty == true }
        }
    }

    /// The demo writes none, a clear takes it, and a broken one reads as none.
    @Test func itGoesWithTheChatsCopies() async throws {
        try await inOwnRoot {
            let demo = try TwoBots(answers: [ProfilesAnswer.self])
            demo.rt.botsKept.attach(demo.rt)
            try await names(demo)
            try await demo.s.load()
            try await Task.sleep(for: .milliseconds(200))
            #expect(file(demo) == nil)

            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self])
            p.rt.botsKept.attach(p.rt)
            try await names(p)
            try await p.s.load()
            await written(p) { !$0.said.isEmpty }
            TranscriptCache.clear(connection: p.rt.connection.id)
            #expect(file(p) == nil)
            let url = try #require(TranscriptCache.botsURL(connection: p.rt.connection.id))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{\"bots\": 3".utf8).write(to: url)
            #expect(file(p) == nil)
        }
    }

    /// Left: what comes after that is written nowhere, so that the folder can go with its gateway.
    @Test func nothingIsWrittenOnceTheGatewayIsLeft() async throws {
        try await inOwnRoot {
            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self])
            p.rt.botsKept.attach(p.rt)
            try await names(p)
            try await p.s.load()
            await written(p) { !$0.said.isEmpty }
            p.rt.botsKept.detach()
            TranscriptCache.clear(connection: p.rt.connection.id)
            p.rt.botsKept.take(groups: [room("r1")], driver: nil)
            try await Task.sleep(for: .milliseconds(200))
            #expect(file(p) == nil)
        }
    }

    /// Deleted from here: the app takes it from the gateway's bots, and the file follows at once, without another answer.
    @Test func aBotDeletedHereGoesFromTheFile() async throws {
        try await inOwnRoot {
            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self])
            says(p, "Old words", at: start)
            p.rt.botsKept.attach(p.rt)
            try await names(p)
            try await p.s.load()
            await written(p) { $0.bots.map(\.name) == ["ada", "gizmo"] && $0.said["gizmo"] != nil }
            let reads = p.store.reads
            p.rt.profiles.removeAll { $0.name == "gizmo" }
            await written(p) { $0.bots.map(\.name) == ["ada"] && $0.said["gizmo"] == nil }
            #expect(p.store.reads == reads && p.rt.botsKept.bots.map(\.name) == ["ada"])
        }
    }

    /// Another gateway is picked while the list of the first loads: its answer comes to nobody, and the second one's stays as it is.
    @Test func anAnswerOfTheGatewayThatWasLeftGoesNowhere() async throws {
        try await inOwnRoot {
            let first = try TwoBots(keeps: true, answers: [ProfilesAnswer.self]), second = try TwoBots(keeps: true, answers: [ProfilesAnswer.self])
            says(first, "The first one's words", at: start)
            first.rt.botsKept.attach(first.rt)
            try await names(first)
            await written(first) { $0.said.isEmpty }
            first.store.holds = true
            let read = Task { try await first.s.load() }
            await first.until { first.store.reads == 1 }

            first.rt.botsKept.detach()
            TranscriptCache.clear(connection: first.rt.connection.id)
            says(second, "The second one's words", at: start)
            second.rt.botsKept.attach(second.rt)
            try await names(second)
            try await second.s.load()
            await written(second) { $0.said["gizmo"]?.words == "The second one's words" }
            let before = file(second)

            first.store.release()
            _ = try? await read.value
            try #require(first.s.lastWords(of: "gizmo") == "The first one's words", "NOT TESTED: the late answer never came; \(first.soFar)")
            try await Task.sleep(for: .milliseconds(200))
            #expect(file(first) == nil && file(second) == before)
            #expect(second.rt.botsKept.lastWords(of: "gizmo") == "The second one's words")
        }
    }

    // MARK: The gateway's word that groups moved

    /// What the gateway has of its groups, and when it was asked.
    @MainActor private final class Listing {
        var rooms: [Room] = [], fails = false
        private(set) var asked: [ContinuousClock.Instant] = []
        func list() async throws -> [Room] {
            asked.append(.now)
            let now = rooms
            try await Task.sleep(for: .milliseconds(20))
            if fails { throw RPCError(code: 5000, message: "It failed") }
            return now
        }
        func forget() { asked = [] }
        /// The shortest time between two reads.
        var apart: Duration? { zip(asked, asked.dropFirst()).map { $0.duration(to: $1) }.min() }
    }

    /// A list that follows, and has heard one word already. Nothing of that one is left.
    private func follow(_ p: TwoBots, _ listing: Listing, apart: Duration = .milliseconds(100), while isWanted: @escaping @MainActor () -> Bool = { true }) async throws -> Task<Void, Never> {
        let kept = p.rt.botsKept
        kept.attach(p.rt)
        let task = Task { await kept.followGroups(apart: apart, while: { isWanted() }) { try await listing.list() } }
        for _ in 0..<200 where listing.asked.isEmpty {
            p.rt.groupsMoved += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!listing.asked.isEmpty, "NOT TESTED: no word was heard in 4 s")
        try await Task.sleep(for: apart * 3 + .milliseconds(200))
        listing.forget()
        return task
    }

    /// With the ids of the groups or without. A type nobody knows says nothing.
    @Test func theGatewaysWordCounts() throws {
        let p = try TwoBots()
        for (type, payload) in [("groups.changed", ["room_ids": ["r1"], "broadcast_id": "e:1"]), ("groups.changed", [:]), ("platforms.changed", [:])] as [(String, JSONValue)] {
            p.rt.handle(batch: [GatewayEvent(type: type, sessionID: "", payload: payload)])
        }
        #expect(p.rt.groupsMoved == 2)
    }

    /// Away nothing is read. Back again the groups are, once, also when no word came meanwhile.
    @Test(arguments: [false, true]) func theWayBackReadsTheGroups(aWordCame: Bool) async throws {
        let p = try TwoBots(), listing = Listing()
        let task = try await follow(p, listing) { !p.rt.isAway }
        defer { task.cancel() }
        p.rt.isAway = true
        if aWordCame { p.rt.groupsMoved += 1 }
        try await Task.sleep(for: .milliseconds(400))
        #expect(listing.asked.isEmpty, "read while away")
        listing.rooms = [room("r1", seq: 9)]
        p.rt.isAway = false
        try await Task.sleep(for: .milliseconds(600))
        #expect(listing.asked.count == 1, "reads after the return: \(listing.asked.count)")
        #expect(p.rt.botsKept.groups?.first?.latestSeq == 9, "shown: \(p.rt.botsKept.groups?.first?.latestSeq ?? -1)")
    }

    /// What changed while the connection was gone wasn't heard. A first connection has missed nothing.
    @Test func aConnectionThatDropsCountsOnce() async throws {
        let lines = LostAnswerTests.Lines(), p = try TwoBots(lines: lines)
        await p.rt.socket.connect()
        await p.until { p.rt.socketState.isOpen }
        try #require(p.rt.socketState.isOpen, "NOT TESTED: never connected")
        #expect(p.rt.groupsMoved == 0)
        try #require(lines.all.last).close()
        await p.until { lines.all.count > 1 && p.rt.socketState.isOpen }
        try #require(lines.all.count > 1, "NOT TESTED: no second connection")
        #expect(p.rt.groupsMoved == 1)
        await p.rt.socket.disconnect()
    }

    /// A busy group: twenty words in a second. The reads keep their distance, and what's shown in the end is what the gateway had after the last.
    @Test func manyWordsFewReads() async throws {
        let p = try TwoBots(), listing = Listing()
        let task = try await follow(p, listing, apart: .milliseconds(300))
        defer { task.cancel() }
        for seq in 1...20 {
            listing.rooms = [room("r1", seq: seq)]
            p.rt.groupsMoved += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        for _ in 0..<300 where p.rt.botsKept.groups?.first?.latestSeq != 20 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(p.rt.botsKept.groups?.first?.latestSeq == 20, "the last word was lost; shown: \(p.rt.botsKept.groups?.first?.latestSeq ?? -1)")
        let apart = try #require(listing.apart, "NOT TESTED: \(listing.asked.count) reads")
        #expect(apart >= .milliseconds(300), "\(listing.asked.count) reads, two of them \(apart) apart")
    }

    /// Two reads overlap: the one that began last counts, whichever is answered first. The earlier one brings no deleted group back and
    /// takes no new one away. Whether the driver runs is known from it alone.
    @Test(arguments: [false, true]) func theReadThatBeganLastCounts(isAnsweredFirst: Bool) throws {
        let p = try TwoBots(), kept = p.rt.botsKept, earlier = kept.ask(), later = kept.ask()
        if isAnsweredFirst { kept.take(groups: [room("r1"), room("new")], driver: nil, asked: later) }
        kept.take(groups: [room("r1"), room("deleted")], driver: false, asked: earlier)
        if !isAnsweredFirst { kept.take(groups: [room("r1"), room("new")], driver: kept.driver, asked: later) }
        #expect(kept.groups?.map(\.roomId) == ["r1", "new"], "shown: \(kept.groups?.map(\.roomId) ?? [])")
        #expect(kept.driver == false)
    }

    /// Its answer is from before the deletion. The next read counts again.
    @Test func aReadThatWasOutAsAGroupIsDeletedHere() throws {
        let p = try TwoBots(), kept = p.rt.botsKept
        kept.take(groups: [room("r1"), room("r2")], driver: true, asked: kept.ask())
        let out = kept.ask()
        kept.remove(room("r2"))
        kept.take(groups: [room("r1"), room("r2")], driver: true, asked: out)
        #expect(kept.groups?.map(\.roomId) == ["r1"], "shown: \(kept.groups?.map(\.roomId) ?? [])")
        kept.take(groups: [room("r3")], driver: true, asked: kept.ask())
        #expect(kept.groups?.map(\.roomId) == ["r3"])
    }

    /// It changes nothing and isn't tried again by itself. The next word asks.
    @Test func aFailedReadWaitsForTheNextWord() async throws {
        let p = try TwoBots(), listing = Listing()
        listing.rooms = [room("r1", seq: 7)]
        let task = try await follow(p, listing)
        defer { task.cancel() }
        (listing.fails, listing.rooms) = (true, [])
        p.rt.groupsMoved += 1
        try await Task.sleep(for: .milliseconds(600))
        #expect(listing.asked.count == 1, "reads: \(listing.asked.count)")
        #expect(p.rt.botsKept.groups?.map(\.roomId) == ["r1"])
        listing.fails = false
        p.rt.groupsMoved += 1
        try await Task.sleep(for: .milliseconds(600))
        #expect(listing.asked.count == 2 && p.rt.botsKept.groups?.isEmpty == true, "reads: \(listing.asked.count)")
    }

    /// The list isn't what the person sees. Nor is anything read for a word that a visit's own read has heard.
    @Test func noReadForAWordThatNobodyNeeds() async throws {
        let p = try TwoBots(), listing = Listing(), kept = p.rt.botsKept, front = Way()
        let task = try await follow(p, listing) { front.isUp }
        defer { task.cancel() }
        front.isUp = false
        p.rt.groupsMoved += 1
        try await Task.sleep(for: .milliseconds(400))
        #expect(listing.asked.isEmpty, "read behind another page")
        front.isUp = true
        p.rt.groupsMoved += 1
        kept.take(groups: [room("r1")], driver: nil, asked: kept.ask())
        try await Task.sleep(for: .milliseconds(400))
        #expect(listing.asked.isEmpty, "read a second time")
        p.rt.groupsMoved += 1
        try await Task.sleep(for: .milliseconds(400))
        #expect(listing.asked.count == 1, "NOT TESTED: it had stopped listening; reads: \(listing.asked.count)")
    }

    /// The rounds of the list bring the same answer again and again. It's written once, and once more after the chats' copies were cleared.
    @Test func theSameAnswerIsWrittenOnce() async throws {
        try await inOwnRoot {
            let p = try TwoBots(keeps: true, answers: [ProfilesAnswer.self])
            // A file that's written again is another one on the disk.
            @MainActor func number() throws -> Int? {
                TranscriptCache.flush()
                let url = try #require(TranscriptCache.botsURL(connection: p.rt.connection.id))
                return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
            }
            says(p, "Old words", at: start)
            p.rt.botsKept.attach(p.rt)
            try await names(p)
            try await p.s.load()
            await written(p) { $0.said["gizmo"]?.words == "Old words" }
            try await Task.sleep(for: .milliseconds(200))
            let first = try #require(try number(), "NOT TESTED: no file"), reads = p.store.reads
            for _ in 0..<5 {
                try await p.s.load()
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(p.store.reads >= reads + 5, "NOT TESTED: not asked again; \(p.soFar)")
            let again = try number()
            #expect(again == first)

            says(p, "New words", at: start + 1)
            try await p.s.load()
            await written(p) { $0.said["gizmo"]?.words == "New words" }
            #expect(try number() != first)

            TranscriptCache.clear(connection: p.rt.connection.id)
            #expect(try number() == nil)
            try await p.s.load()
            await written(p) { $0.said["gizmo"]?.words == "New words" }
        }
    }
}

/// Answers the read of a gateway's bots, by its host.
final class ProfilesAnswer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lists: [String: String] = [:]
    static func set(_ host: String, _ list: String) { lock.withLock { lists[host] = list } }
    private static func list(for request: URLRequest) -> String? {
        guard let url = request.url, url.path == "/api/profiles", let host = url.host() else { return nil }
        return lock.withLock { lists[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool { list(for: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let list = Self.list(for: request),
              let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(list.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
