import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A chat the Watch, Siri or a bot's question asked for, whose opening failed (#1003). Whoever waited hears that. The chat goes
/// only if nothing else uses it.
@MainActor @Suite struct FailedOpeningTests {
    typealias Gateway = ReclaimingGateway
    typealias Opening = Task<ChatSession, any Error>

    /// The gateway's connection, and a chat on it that's being opened for someone who waits. Its attach is out, unanswered.
    private func asked() async throws -> (rt: GatewayRuntime, chat: ChatSession, gateway: Gateway, opening: Opening) {
        let connection = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: connection, store: ConnectionStore()), gateway = Gateway(), id = "opening-" + UUID().uuidString
        gateway.holdsAttach = true
        let opening = waits(for: id, on: rt)
        for _ in 0..<100 where rt.chatForStored(id) == nil { await Task.yield() }
        // Before its opening has its first turn, or its attach would go to the real address.
        let c = try #require(rt.chatForStored(id), "NOT TESTED: no chat was made")
        c.gatewayStandIn = { try await gateway.answer($0, $1) }
        try await until("the attach", rt, c) { gateway.attaches == 1 }
        return (rt, c, gateway, opening)
    }

    private func waits(for id: String, on rt: GatewayRuntime) -> Opening {
        Task { try await rt.openChat(storedID: id, title: nil, profile: "default", waitForResume: true) }
    }

    /// Whether the chat is still one of the open ones, and the same.
    private func isHere(_ c: ChatSession, _ rt: GatewayRuntime) -> Bool { rt.chats.contains { $0 === c } }

    private func says(_ rt: GatewayRuntime, _ c: ChatSession) -> String {
        "here: \(isHere(c, rt)); opening: \(c.isResuming); the error: \(c.resumeError ?? "none"); live id: \(c.runtimeID)"
    }
    private func until(_ what: String, _ rt: GatewayRuntime, _ c: ChatSession, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), "never came: \(what); \(says(rt, c))")
    }

    /// The attach is refused. What whoever waited heard: the reason, thrown or in the chat they got, or nil.
    private func refused(_ gateway: Gateway, _ openings: Opening...) async -> [String?] {
        gateway.refusesAttach = true
        gateway.holdsAttach = false
        var heard: [String?] = []
        for one in openings {
            do { heard.append(try await one.value.resumeError) } catch { heard.append(error.localizedDescription) }
        }
        return heard
    }

    /// A connection comes up, and the gateway takes the attach now.
    private func connectsAgain(_ rt: GatewayRuntime, _ c: ChatSession, _ gateway: Gateway) async throws {
        gateway.refusesAttach = false
        rt.reattachChats(all: true)
        try await until("the attach after the reconnect", rt, c) { c.runtimeID == "rt1" && c.resumeError == nil }
    }

    enum Use: CaseIterable { case page, tapped, firstFrame }

    /// A page of the chat: up, only just asked for, or up before it has asked.
    @Test(arguments: Use.allCases) func aChatWithAPageStaysAndConnectsAgain(use: Use) async throws {
        let (rt, c, gateway, opening) = try await asked()
        if use != .firstFrame { #expect(try await rt.openChat(storedID: c.storedID, title: nil, profile: "default") === c) }
        if use != .tapped { c.cameOnScreen() }
        let heard = await refused(gateway, opening)
        #expect(heard.first??.contains("not now") == true, "whoever waited heard: \(heard)")
        #expect(isHere(c, rt), "\(says(rt, c))")
        try await connectsAgain(rt, c, gateway)
    }

    /// It was asked for by a page once: as today when the page was first, it stays.
    @Test func aPageThatWasLeftAgainStillCounts() async throws {
        let (rt, c, gateway, opening) = try await asked()
        _ = try await rt.openChat(storedID: c.storedID, title: nil, profile: "default")
        c.cameOnScreen()
        c.wentOffScreen()
        _ = await refused(gateway, opening)
        #expect(isHere(c, rt), "\(says(rt, c))")
    }

    @Test func aChatNothingUsesGoes() async throws {
        let (rt, c, gateway, opening) = try await asked()
        let heard = await refused(gateway, opening)
        #expect(heard.first??.contains("not now") == true, "whoever waited heard: \(heard)")
        #expect(rt.chats.isEmpty, "\(says(rt, c))")
    }

    @Test func bothWhoWaitHearItAndThenItGoes() async throws {
        let (rt, c, gateway, first) = try await asked()
        let second = waits(for: c.storedID, on: rt)
        for _ in 0..<20 { await Task.yield() }
        let heard = await refused(gateway, first, second)
        #expect(heard.allSatisfy { $0?.contains("not now") == true }, "they heard: \(heard)")
        #expect(rt.chats.isEmpty && gateway.attaches == 1, "\(says(rt, c))")
    }

    /// Three wait, and two of them have a question of the bot's for the chat, which they put there if they get the chat. So in
    /// whichever order they hear of the failure, a question is there before the last one hears, and keeps the chat for both. A card
    /// is never in a chat that's out: nobody could answer it there.
    @Test func aQuestionIsNeverLeftInAChatThatIsOut() async throws {
        let (rt, c, gateway, first) = try await asked()
        // The chat is got and used in one step, as the app does it (`GatewayRuntime.answer`).
        func asks(_ id: String) -> Task<JSONValue?, Never> {
            let question = ServerRequest(id: id, method: "approval", params: .object(["session_id": .string(c.storedID), "request_id": .string("req-" + id), "command": "ls"]))
            return Task { await (try? rt.openChat(storedID: c.storedID, title: nil, profile: "default", waitForResume: true))?.answer(serverRequest: question) }
        }
        let second = asks("q1"), third = asks("q2")
        for _ in 0..<20 { await Task.yield() }
        try #require(c.openersWaiting == 3, "NOT TESTED: \(c.openersWaiting) wait")
        _ = await refused(gateway, first)
        try await until("the failure, for all three", rt, c) { c.openersWaiting == 0 }
        #expect(Set(c.cards.map(\.id)) == ["q1", "q2"] && isHere(c, rt), "\(c.cards.count) card(s); \(says(rt, c))")
        for card in c.cards { await c.respond(card: card, result: .object(["choice": .string("once")])) }
        _ = await second.value
        _ = await third.value
    }

    /// A message of words only, its page left, behind one whose file is still being read in: it's still waiting when whoever
    /// opened the chat hears that it failed.
    @Test func aChatWithAMessageThatStillWaitsStays() async throws {
        let (rt, c, gateway, opening) = try await asked()
        c.cameOnScreen()
        let file = c.stagingBegan()
        let sends = [Task { await c.send("with a file", takingFiles: true) }]
        for _ in 0..<20 { await Task.yield() }
        let words = Task { await c.send("only words") }
        for _ in 0..<20 { await Task.yield() }
        c.wentOffScreen()
        _ = await refused(gateway, opening)
        #expect(isHere(c, rt), "\(says(rt, c))")
        c.stagingEnded(file)
        for one in sends + [words] {
            guard case .notSent(let why)? = await one.value else { Issue.record("a message was neither sent nor given back"); continue }
            #expect(why.contains("not now"))
        }
        #expect(gateway.submits.isEmpty)
        try await connectsAgain(rt, c, gateway)
    }

    /// The message hears of it on the same step as whoever opened the chat. Whichever comes first, the words are in the draft.
    @Test func theWordsAreInTheDraftWhoeverHearsItFirst() async throws {
        let (rt, c, gateway, opening) = try await asked()
        defer { ComposerDrafts.save("", for: c) }
        c.cameOnScreen()
        let words = Task {
            if case .notSent? = await c.send("only words") { c.putBack(UnsentWords("only words")) }
        }
        for _ in 0..<20 { await Task.yield() }
        c.wentOffScreen()
        _ = await refused(gateway, opening)
        await words.value
        #expect(ComposerDrafts.load(for: c) == "only words", "\(says(rt, c))")
        #expect(gateway.submits.isEmpty)
    }

    /// A question of the bot's came for the chat while it opened. Its card stays where it can be answered, and the answer gets there.
    @Test func aChatWithAQuestionThatWaitsStays() async throws {
        let (rt, c, gateway, opening) = try await asked()
        let question = ServerRequest(id: "q1", method: "approval", params: .object(["session_id": .string(c.storedID), "command": "ls"]))
        let answer = Task { await c.answer(serverRequest: question) }
        try await until("the card", rt, c) { c.cards.count == 1 }
        _ = await refused(gateway, opening)
        #expect(isHere(c, rt) && c.cards.count == 1, "\(says(rt, c))")
        let card = try #require(c.cards.first, "the card is gone: \(says(rt, c))")
        await c.respond(card: card, result: .object(["choice": .string("once")]))
        #expect(await answer.value?["choice"]?.stringValue == "once")
    }
}
