import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// Which bots work or wait in their Bot Chats while those chats aren't open here, by the gateway's list of live chats (#725).
@MainActor
@Suite struct WhoWorksTests {
    /// The gateway's live chats, and who was asked about.
    @MainActor final class Live {
        /// Each bot's, by id and status.
        var chats: [String: [(id: String, status: String?)]] = [:]
        /// These bots' calls fail; "" is the one for all bots.
        var fails: Set<String> = []
        var holds = false
        private(set) var asked: [String?] = []
        private var held: [CheckedContinuation<Void, Never>] = []

        func release() { holds = false; held.forEach { $0.resume() }; held = [] }
        var soFar: String { "asked about \(asked.map { $0 ?? "all" }), \(held.count) held" }

        /// The answer is made as it's asked, and comes once it's let go.
        func answer(_ bot: String?) async throws -> JSONValue {
            asked.append(bot)
            let said = bot.map { chats[$0] ?? [] } ?? chats.keys.sorted().flatMap { chats[$0] ?? [] }
            let isRefused = fails.contains(bot ?? "")
            if holds { await withCheckedContinuation { held.append($0) } }
            if isRefused { throw RPCError(code: 4030, message: "profile_mismatch") }
            return .object(["sessions": .array(said.map { chat in
                var row: [String: JSONValue] = ["id": "live", "session_key": .string(chat.id), "title": "Bot Chat"]
                row["status"] = chat.status.map { .string($0) }
                return .object(row)
            })])
        }
    }

    /// A store that knows these bots' Bot Chats, each with its time.
    private func store(_ live: Live, _ bots: [(name: String, id: String, now: String, at: Double)]) async throws -> (s: BotChats, g: BotChatGateway) {
        let g = BotChatGateway(), s = BotChats()
        name(bots, on: g)
        s.gateway = g.gateway
        s.gateway?.active = { bot, _ in try await live.answer(bot) }
        try await s.load()
        try #require(s.rows.count == bots.count, "NOT TESTED: the store knows \(s.rows.map(\.bot))")
        return (s, g)
    }
    private func name(_ bots: [(name: String, id: String, now: String, at: Double)], on g: BotChatGateway) {
        g.list = .json(.object(["profiles": .array(bots.map { b in
            .object(["name": .string(b.name), "canonical_session": .object(["id": .string(b.id), "resolved_id": .string(b.now), "title": "Bot Chat",
                                                                            "last_active": .number(b.at)])])
        })]))
    }
    private let start = 1_796_000_000.0
    private var two: [(name: String, id: String, now: String, at: Double)] { [("gizmo", "bc", "bc", start), ("ada", "ada-bc", "ada-bc", start - 60)] }

    /// What the store says of each bot, for a line that says what went wrong.
    private func says(_ s: BotChats) -> String {
        s.rows.map { "\($0.bot) \(s.needsYou($0.bot) ? "waits" : s.isWorking($0.bot) ? "works" : "rests")" }.joined(separator: ", ")
    }

    /// Waits until this many calls are out, 10 s at most.
    private func until(_ live: Live, asked n: Int, at place: SourceLocation = #_sourceLocation) async {
        let end = Date().addingTimeInterval(10)
        while live.asked.count < n, Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        if live.asked.count < n { Issue.record("Waited 10 s for call \(n). By then: \(live.soFar)", sourceLocation: place) }
    }

    // MARK: What the gateway says

    nonisolated static let statuses: [(status: String?, says: String)] = [
        ("working", "gizmo works, ada rests"), ("waiting", "gizmo waits, ada rests"), ("starting", "gizmo rests, ada rests"),
        ("idle", "gizmo rests, ada rests"), ("Working", "gizmo rests, ada rests"), (nil, "gizmo rests, ada rests"),
    ]
    /// Only these two words count. One that's starting may only have been opened.
    @Test(arguments: Self.statuses, [false, true]) func byItsStatus(one: (status: String?, says: String), each: Bool) async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", one.status)]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == one.says, "\(live.soFar)")
        #expect(live.asked == (each ? ["gizmo", "ada"] : [nil]))
    }

    /// Whichever of its ids the live chat goes by, and of two live ones the one that waits counts.
    @Test(arguments: ["bc", "bc-2"], [false, true]) func underAnyOfItsIDs(id: String, each: Bool) async throws {
        let live = Live(), s = try await store(live, [("gizmo", "bc", "bc-2", start)]).s
        live.chats = ["gizmo": [("other", "waiting"), (id, "working")]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == "gizmo works")
        live.chats = ["gizmo": [("bc", "idle"), (id, "working"), ("bc-2", "waiting")]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == "gizmo waits")
    }

    /// Two bots can each have a chat under one id. One call for all can't tell whose is live, so it says nothing; a call for one bot can.
    @Test(arguments: [false, true]) func anIDThatTwoBotsHave(each: Bool) async throws {
        let live = Live(), s = try await store(live, [("gizmo", "bc", "bc", start), ("ada", "bc", "bc", start), ("pixel", "p", "p", start)]).s
        live.chats = ["gizmo": [("bc", "waiting")], "pixel": [("p", "working")]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == (each ? "gizmo waits, ada rests, pixel works" : "gizmo rests, ada rests, pixel works"))
    }

    // MARK: How long it holds

    @Test func workIsSaidForHalfAMinute() async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", "working")], "ada": [("ada-bc", "waiting")]]
        #expect(s.workingUntil == nil)
        let before = ContinuousClock.now
        await s.askWhoWorks(each: false) { _ in false }
        let after = ContinuousClock.now
        #expect(s.isWorking("gizmo", at: before + .seconds(29)) && !s.isWorking("gizmo", at: after + .seconds(31)))
        let end = try #require(s.workingUntil, "nobody is said to work: \(says(s))")
        #expect(end >= before + .seconds(30) && end <= after + .seconds(30))
        #expect(s.needsYou("ada") && !s.isWorking("ada", at: after))
        // Only the one that waits is left: there's no time to look again at.
        live.chats["gizmo"] = nil
        await s.askWhoWorks(each: false) { _ in false }
        #expect(s.workingUntil == nil && says(s) == "gizmo rests, ada waits")
    }

    /// What was said stands if the gateway doesn't answer, and one bot's refusal is only that bot's.
    @Test(arguments: [false, true]) func aCallThatFailsChangesNothing(each: Bool) async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", "waiting")]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == "gizmo waits, ada rests")
        live.chats = ["ada": [("ada-bc", "working")]]
        live.fails = [each ? "gizmo" : ""]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == (each ? "gizmo waits, ada works" : "gizmo waits, ada rests"), "\(live.soFar)")
        live.fails = []
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == "gizmo rests, ada works", "\(live.soFar)")
    }

    /// Put away or deleted elsewhere: nobody waits in it any more.
    @Test func aBotWithoutABotChatNeedsNobody() async throws {
        let live = Live(), (s, g) = try await store(live, two)
        live.chats = ["gizmo": [("bc", "waiting")]]
        await s.askWhoWorks(each: true) { _ in false }
        #expect(s.needsYou("gizmo"), "\(live.soFar)")
        name([two[1]], on: g)
        try await s.load()
        try #require(s.rows.map(\.bot) == ["ada"], "NOT TESTED: the store knows \(s.rows.map(\.bot))")
        await s.askWhoWorks(each: true) { _ in false }
        #expect(!s.needsYou("gizmo"))
    }

    // MARK: Whom it asks

    /// A call for each: those active within two minutes of the newest one, and whoever worked or waited, however long ago.
    @Test func onlyThoseThatMayBeAtWork() async throws {
        let live = Live(), (s, g) = try await store(live, [("gizmo", "g", "g", start), ("ada", "a", "a", start - 119), ("pixel", "p", "p", start - 121), ("nova", "n", "n", 0)])
        live.chats = ["ada": [("a", "waiting")]]
        await s.askWhoWorks(each: true) { _ in false }
        #expect(live.asked == ["gizmo", "ada"])
        name([("gizmo", "g", "g", start + 9000), ("ada", "a", "a", start - 119), ("pixel", "p", "p", start - 121), ("nova", "n", "n", 0)], on: g)
        try await s.load()
        await s.askWhoWorks(each: true) { _ in false }
        #expect(live.asked.dropFirst(2).map { $0 ?? "all" }.sorted() == ["ada", "gizmo"])
    }

    /// Five calls a round. Whoever worked or waited comes first, and whoever was left out is first the next time.
    @Test func fiveARound() async throws {
        let names = (1...8).map { "bot\($0)" }
        let live = Live(), (s, g) = try await store(live, [("bot8", "8", "8", start)])
        live.chats = ["bot8": [("8", "waiting")]]
        // The one that waits is known from a call for all.
        await s.askWhoWorks(each: false) { _ in false }
        name(names.map { ($0, String($0.dropFirst(3)), String($0.dropFirst(3)), start) }, on: g)
        try await s.load()
        try #require(s.rows.count == 8, "NOT TESTED: the store knows \(s.rows.map(\.bot))")
        #expect(s.needsYou("bot8"), "\(says(s))")
        await s.askWhoWorks(each: true) { _ in false }
        let first = live.asked.dropFirst().compactMap(\.self)
        #expect(first.count == 5 && first.first == "bot8", "\(live.soFar)")
        await s.askWhoWorks(each: true) { _ in false }
        let second = live.asked.dropFirst(6).compactMap(\.self), left = Set(names).subtracting(first)
        #expect(second.count == 5 && Set(second.prefix(3)) == left, "\(live.soFar)")
        #expect(second.dropFirst(3).first == "bot8", "\(live.soFar)")
        #expect(s.needsYou("bot8"))
    }

    /// The list asks on a clock: a round that's still out isn't joined by another.
    @Test func oneRoundAtATime() async throws {
        let live = Live(), s = try await store(live, two).s
        live.holds = true
        let first = Task { await s.askWhoWorks(each: false) { _ in false } }
        await until(live, asked: 1)
        let second = Task { await s.askWhoWorks(each: false) { _ in false } }
        for _ in 0..<20 { await Task.yield() }
        #expect(live.asked.count == 1, "\(live.soFar)")
        live.release()
        _ = (await first.value, await second.value)
        await s.askWhoWorks(each: false) { _ in false }
        #expect(live.asked.last == .some(nil) && live.asked.count == 2, "\(live.soFar)")
    }

    // MARK: One that's open here

    /// Its own page knows better: it isn't asked about, and what was said of it is gone.
    @Test(arguments: [false, true]) func oneThatIsOpenHereSpeaksForItself(each: Bool) async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", "waiting")], "ada": [("ada-bc", "working")]]
        await s.askWhoWorks(each: each) { _ in false }
        #expect(says(s) == "gizmo waits, ada works", "\(live.soFar)")
        await s.askWhoWorks(each: each) { $0 == "gizmo" }
        #expect(says(s) == "gizmo rests, ada works")
        #expect(live.asked.dropFirst(each ? 2 : 1) == (each ? ["ada"] : [nil]), "\(live.soFar)")
    }

    @MainActor private final class Page {
        var isOpen: Bool
        init(isOpen: Bool) { self.isOpen = isOpen }
    }
    enum Opened: CaseIterable, Sendable { case asItWasAsked, meanwhile, meanwhileAndClosed }
    /// Asked before the person answered it here: the old answer doesn't bring it back.
    @Test(arguments: Opened.allCases, [false, true]) func anOldAnswerDoesNotBringItBack(opened: Opened, each: Bool) async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", "waiting")], "ada": [("ada-bc", "waiting")]]
        live.holds = true
        let page = Page(isOpen: opened == .asItWasAsked)
        let round = Task { await s.askWhoWorks(each: each) { $0 == "gizmo" && page.isOpen } }
        await until(live, asked: 1)
        switch opened {
        case .asItWasAsked: page.isOpen = false
        case .meanwhile: page.isOpen = true
        case .meanwhileAndClosed: s.noteOpen("gizmo")
        }
        live.release()
        await round.value
        #expect(says(s) == "gizmo rests, ada waits", "\(live.soFar)")
        // The next round counts again.
        await s.askWhoWorks(each: false) { _ in false }
        #expect(says(s) == "gizmo waits, ada waits")
    }

    /// Nothing was asked over this connection yet.
    @Test(arguments: [false, true]) func anAnswerFromBeforeTheConnectionWentDoesNotCount(each: Bool) async throws {
        let live = Live(), s = try await store(live, two).s
        live.chats = ["gizmo": [("bc", "waiting")], "ada": [("ada-bc", "working")]]
        live.holds = true
        let round = Task { await s.askWhoWorks(each: each) { _ in false } }
        await until(live, asked: 1)
        s.noteDropped()
        live.release()
        await round.value
        #expect(!s.needsYou("gizmo") && !s.isWorking("ada"), "\(live.soFar)")
    }

    /// The rows look at this. A round that says the same of a bot at rest draws nothing.
    @Test func aRoundWithoutNewsDrawsNothing() async throws {
        let live = Live(), s = try await store(live, two).s
        @MainActor final class Told { var times = 0 }
        let told = Told()
        withObservationTracking { _ = (s.needsYou("gizmo"), s.isWorking("ada")) } onChange: { MainActor.assumeIsolated { told.times += 1 } }
        await s.askWhoWorks(each: true) { _ in false }
        s.noteOpen("gizmo")
        #expect(told.times == 0 && live.asked.count == 2, "\(live.soFar)")
        live.chats = ["gizmo": [("bc", "waiting")]]
        await s.askWhoWorks(each: true) { _ in false }
        #expect(told.times == 1)
    }

    // MARK: The runtime and the demo

    /// One call for all on the older protocol, one for each bot on the newer. A Bot Chat that's attached here isn't asked about, and as it
    /// opens, what was said of it goes.
    @Test(arguments: [false, true]) func theRuntimeAsks(newer: Bool) async throws {
        let p = try TwoBots(), live = Live(), attaches = Attaches()
        p.rt.sessionAuthority = newer
        name(two, on: p.store)
        p.s.gateway?.active = { bot, _ in try await live.answer(bot) }
        try await p.s.load()
        live.chats = ["gizmo": [("bc", "waiting")], "ada": [("ada-bc", "working")]]
        await p.rt.askWhoWorks()
        #expect(live.asked == (newer ? ["gizmo", "ada"] : [nil]), "\(live.soFar)")
        #expect(says(p.s) == "gizmo waits, ada works")
        let c = try await p.open("bc", "Bot Chat", of: "gizmo", attaches)
        await p.until { !c.isResuming }
        try #require(!c.runtimeID.isEmpty && c.resumeError == nil, "NOT TESTED: \(p.soFar)")
        #expect(says(p.s) == "gizmo rests, ada works")
        let before = live.asked.count
        await p.rt.askWhoWorks()
        #expect(live.asked.dropFirst(before) == (newer ? ["ada"] : [nil]), "\(live.soFar)")
        #expect(says(p.s) == "gizmo rests, ada works")
    }

    /// The real call, over the demo's own connection: a reply that stands still for an approval waits for the person.
    @Test func theDemoSaysItToo() async throws {
        let suite = "dev.vory.tests.whoworks." + UUID().uuidString
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick)))
        await rt.start()
        defer { Task { await rt.stop(); UserDefaults.standard.removePersistentDomain(forName: suite) } }
        let s = rt.botChats
        let found = try await rt.botChat(of: "gizmo")
        let c = try #require(found, "NOT TESTED: the demo has no Bot Chat")
        await s.askWhoWorks(each: false) { _ in false }
        #expect(!s.needsYou("gizmo") && !s.isWorking("gizmo"))
        _ = await c.send("What's taking up the most space on my server?")
        let end = Date().addingTimeInterval(15)
        while c.cards.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        try #require(c.isRunning && !c.cards.isEmpty, "NOT TESTED: no approval came in 15 s; running \(c.isRunning), \(c.items.count) rows")
        await s.askWhoWorks(each: false) { _ in false }
        #expect(s.needsYou("gizmo"))
        // The list in front leaves it to the open chat.
        await rt.askWhoWorks()
        #expect(!s.needsYou("gizmo"))
        for card in c.cards { await c.respond(card: card, result: .object(["choice": .string("deny")])) }
    }
}
