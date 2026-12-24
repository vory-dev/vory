import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The chats that wait for the person, as the runtime lists them: the one that began first comes first, and each counts, also
/// two that are under one id.
@MainActor @Suite struct ChatsWaitingTests {
    private static let approval: JSONValue = ["request_id": "req-1", "command": "rm -rf build", "description": "Delete the build folder"]
    private static let question: JSONValue = ["id": "ask-1", "method": "clarify", "params": ["question": "Keep the newest log?"]]

    private func runtime() throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return GatewayRuntime(connection: conn, store: ConnectionStore())
    }

    private func snapshot(_ id: String, live: String, open: [JSONValue] = []) -> JSONValue {
        ["session_id": .string(live), "stored_session_id": .string(id), "messages": [], "pending_approval": Self.approval, "open_requests": .array(open)]
    }

    private func waitingChat(_ rt: GatewayRuntime, _ id: String) async throws -> ChatSession {
        let c = ChatSession(runtime: rt, storedID: id, title: "Chat", profile: "ada")
        rt.registry.add(c)
        c.gatewayStandIn = { method, _ in method == "approval.respond" ? ["resolved": 1] : [:] }
        await c.apply(snapshot: snapshot(id, live: "live-" + id))
        try #require(c.cards.map(\.id) == ["queue-req-1"])
        return c
    }

    private func answerFirst(_ c: ChatSession) async throws {
        _ = await c.respond(card: try #require(c.cards.first), result: ["choice": "once"])
    }

    /// One more card doesn't move a chat back, and one card less doesn't take it out while another is up.
    @Test func theOneThatBeganFirstComesFirst() async throws {
        let rt = try runtime()
        let first = try await waitingChat(rt, "one"), second = try await waitingChat(rt, "two")
        #expect(rt.chatsWaiting.map(\.storedID) == ["one", "two"])
        await first.apply(snapshot: snapshot("one", live: "live-one", open: [Self.question]))
        try #require(first.cards.count == 2)
        #expect(rt.chatsWaiting.map(\.storedID) == ["one", "two"])
        try await answerFirst(first)
        try #require(first.cards.count == 1)
        #expect(rt.chatsWaiting.map(\.storedID) == ["one", "two"])
        try await answerFirst(second)
        #expect(rt.chatsWaiting.map(\.storedID) == ["one"])
    }

    /// An attach can bring a chat the id another open one has. By ids alone the two were one, and one's answer took both marks.
    @Test func twoUnderOneIDAreTwo() async throws {
        let rt = try runtime()
        let first = try await waitingChat(rt, "one"), second = try await waitingChat(rt, "two")
        await second.apply(snapshot: snapshot("one", live: "live-two"))
        try #require(first.storedID == "one" && second.storedID == "one")
        #expect(rt.chatsWaiting.count == 2)
        #expect(rt.needsAttention == ["one"])
        try await answerFirst(first)
        #expect(rt.chatsWaiting.count == 1 && rt.chatsWaiting.first === second)
        #expect(rt.needsAttention == ["one"], "the other one still waits")
        try await answerFirst(second)
        #expect(rt.chatsWaiting.isEmpty && rt.needsAttention.isEmpty)
    }

    /// The same chat opened anew takes the place of the one that was open, which can't be answered any more.
    @Test func aChatThatWasReplacedNoLongerWaits() async throws {
        let rt = try runtime()
        _ = try await waitingChat(rt, "one")
        let again = ChatSession(runtime: rt, storedID: "one", title: "Chat", profile: "ada")
        rt.registry.add(again)
        #expect(rt.chatsWaiting.isEmpty && rt.needsAttention.isEmpty)
    }
}
