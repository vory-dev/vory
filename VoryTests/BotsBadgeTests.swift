#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The numbers on the Chats and Bots tabs (#725). A chat that waits for the person counts on one of the two, and on Bots as the list's rows say it.
@MainActor
@Suite struct BotsBadgeTests {
    private typealias Tab = AppModel.AppTab

    /// Two bots the gateway has named, each with its Bot Chat: "bc" is gizmo's, "ada-bc" is ada's.
    private func gateway() async throws -> TwoBots {
        let p = try TwoBots(answers: [ProfilesAnswer.self])
        p.rt.sessionAuthority = true
        p.rt.botsKept.attach(p.rt)
        try await name(p, ["ada", "gizmo"])
        try await p.s.load()
        try #require(p.s.ids(of: "gizmo") == ["bc"] && p.s.ids(of: "ada") == ["ada-bc"], "NOT TESTED: the store knows \(p.s.rows)")
        return p
    }
    private func name(_ p: TwoBots, _ bots: [String]) async throws {
        ProfilesAnswer.set(p.host, #"{"profiles": ["# + bots.map { #"{"name": "\#($0)"}"# }.joined(separator: ", ") + "]}")
        await p.rt.loadProfiles()
        try #require(p.rt.botsKept.bots.map(\.name) == bots, "NOT TESTED: the list has \(p.rt.botsKept.bots.map(\.name))")
    }

    /// A chat that's open here and attached.
    private func open(_ p: TwoBots, _ id: String = "bc", _ title: String = "Bot Chat", of bot: String = "gizmo") async throws -> ChatSession {
        let attaches = Attaches()
        attaches.title = title
        let c = try await p.open(id, title, of: bot, attaches), usual = c.gatewayStandIn
        c.gatewayStandIn = { method, params in
            guard let usual, case .object(var answer) = try await usual(method, params) else { throw CancellationError() }
            if method == "session.resume" { answer["subscription_id"] = "sub-1" }
            return .object(answer)
        }
        await c.awaitResume()
        try #require(c.isHeard, "NOT TESTED: the chat isn't attached; \(p.soFar)")
        return c
    }
    private func ask(_ c: ChatSession, _ id: String = "p-1") throws {
        c.handle(event: GatewayEvent(type: "approval.request", sessionID: c.runtimeID, payload: [
            "kind": "approval", "prompt_id": .string(id), "execution_generation": 3, "command": "echo made-up", "description": "Made up", "choices": ["once", "deny"]]))
        try #require(c.cards.contains { $0.id == id }, "NOT TESTED: no card came up, there are \(c.cards.map(\.id))")
    }
    /// Another device answered it.
    private func settle(_ c: ChatSession, _ id: String = "p-1") {
        c.handle(event: GatewayEvent(type: "approval.settled", sessionID: c.runtimeID, payload: ["prompt_id": .string(id), "execution_generation": 3]))
    }

    /// What the two tabs say, and that the number on Bots is that of the rows with "Needs you".
    private func expect(_ p: TwoBots, chats: Int, bots: Int, _ when: String, at place: SourceLocation = #_sourceLocation) {
        let bar: [Tab] = [.dashboard, .chats, .bots, .settings], kept = p.rt.botsKept
        let now = [Tab.chats, .bots].map { $0.badgeCount(of: p.rt, in: bar, settingsReasons: []) }
        let rows = kept.bots.map(\.name).filter { kept.doing($0) == .needsYou }
        #expect(now == [chats, bots], "\(when): Chats shows \(now[0]) and Bots \(now[1]); rows that say Needs you: \(rows)", sourceLocation: place)
        #expect(now[1] == rows.count, "\(when): Bots shows \(now[1]); rows that say Needs you: \(rows)", sourceLocation: place)
    }

    // MARK: Where a question counts

    /// Two questions in one chat are one row, and one in the number. Answered on another device they're gone from both.
    @Test func aBotChatsQuestionCountsOnBots() async throws {
        let p = try await gateway(), c = try await open(p)
        expect(p, chats: 0, bots: 0, "before")
        try ask(c)
        expect(p, chats: 0, bots: 1, "one question")
        try ask(c, "p-2")
        expect(p, chats: 0, bots: 1, "two questions")
        settle(c)
        settle(c, "p-2")
        try #require(c.cards.isEmpty, "NOT TESTED: still there: \(c.cards.map(\.id))")
        expect(p, chats: 0, bots: 0, "answered")
    }

    @Test func anyOtherChatsCountsOnChats() async throws {
        let p = try await gateway()
        try ask(try await open(p, "s1", "Logs"))
        expect(p, chats: 1, bots: 0, "gizmo's other chat")
        try ask(try await open(p), "p-2")
        expect(p, chats: 1, bots: 1, "and its Bot Chat")
    }

    /// The gateway says it of a Bot Chat that isn't open here, and later that nobody waits any more.
    @Test func oneThatIsNotOpenHereCounts() async throws {
        let p = try await gateway()
        p.s.gateway?.active = { _, _ in ["sessions": [["id": "live-2", "session_key": "ada-bc", "title": "Bot Chat", "status": "waiting"]]] }
        await p.s.askWhoWorks(each: false) { _ in false }
        try #require(p.s.needsYou("ada"), "NOT TESTED: the gateway's word didn't come")
        expect(p, chats: 0, bots: 1, "ada waits")
        p.s.gateway?.active = { _, _ in ["sessions": []] }
        await p.s.askWhoWorks(each: false) { _ in false }
        expect(p, chats: 0, bots: 0, "answered elsewhere")
    }

    enum Rowless: CaseIterable { case itsBotIsNotKnown, itsBotIsNotListed, aFormerOne }
    /// It counts as a Bot Chat, and no row says that it waits. Then it stays on Chats, so that no question counts nowhere.
    @Test(arguments: Rowless.allCases) func oneWithoutARowStaysOnChats(why: Rowless) async throws {
        let p = try await gateway(), c: ChatSession
        defer { p.store.releaseLookups() }
        switch why {
        case .itsBotIsNotKnown:
            // Opened while nobody was picked. Only then the gateway names it as gizmo's.
            p.rt.selectedProfile = nil
            c = ChatSession(runtime: p.rt, storedID: "later", title: "Logs", profile: nil)
            c.gatewayStandIn = { method, _ in
                method == "session.resume" ? ["session_id": "live", "stored_session_id": "later", "subscription_id": "sub-1", "running": false, "messages": []] : [:]
            }
            p.rt.registry.add(c)
            c.beginResume()
            await c.awaitResume()
            p.store.bots = [("gizmo", "later", "later")]
            try await p.s.load()
            try #require(c.knownBot == nil, "NOT TESTED: it knows its bot, \(c.knownBot ?? "")")
        case .itsBotIsNotListed:
            c = try await open(p)
            try await name(p, ["ada"])
        case .aFormerOne:
            // What came after it is still being asked.
            c = try await open(p)
            p.store.holdsLookups = true
            p.store.bots = [("gizmo", "another", "another")]
            try await p.s.load()
            try #require(p.s.ids(of: "gizmo") == ["another"], "NOT TESTED: gizmo's are \(p.s.ids(of: "gizmo"))")
        }
        try #require(c.isBotChat, "NOT TESTED: it doesn't count as a Bot Chat; \(p.soFar)")
        try ask(c)
        expect(p, chats: 1, bots: 0, "\(why)")
    }

    /// Where the bar has no Bots, Chats counts them all.
    @Test func withoutBotsInTheBarTheyAllCountOnChats() async throws {
        let p = try await gateway(), bar: [Tab] = [.dashboard, .chats, .settings]
        try ask(try await open(p))
        try ask(try await open(p, "s1", "Logs"), "p-2")
        #expect(Tab.chats.badgeCount(of: p.rt, in: bar, settingsReasons: []) == 2)
        #expect(Tab.settings.badgeCount(of: p.rt, in: bar, settingsReasons: [.restartNeeded]) == 1)
    }

    // MARK: Without a connection

    /// The row says nothing then, and the number goes with it.
    @Test func aBotChatsNumberGoesWithItsRowsWords() async throws {
        let p = try await gateway(), c = try await open(p)
        try ask(c)
        expect(p, chats: 0, bots: 1, "connected")
        c.socketWent()
        try #require(!c.isHeard && c.cards.count == 1, "NOT TESTED: heard \(c.isHeard), \(c.cards.count) cards")
        expect(p, chats: 0, bots: 0, "without a connection")
    }

    /// Any other chat's stays, as it always did.
    @Test func anotherChatsNumberStays() async throws {
        let p = try await gateway(), c = try await open(p, "s1", "Logs")
        try ask(c)
        expect(p, chats: 1, bots: 0, "connected")
        c.socketWent()
        try #require(!c.isHeard && c.cards.count == 1, "NOT TESTED: heard \(c.isHeard), \(c.cards.count) cards")
        expect(p, chats: 1, bots: 0, "without a connection")
    }
}
#endif
