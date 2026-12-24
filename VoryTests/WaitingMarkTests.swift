import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The mark on a chat that waits for the person (the badge, Home, the chat list, the widget, the Watch) goes when the chat
/// does. It was kept by the chat's id apart from the chat: closed, forgotten after its bot's rename, or attached under a new
/// id, the chat left it behind, and the badge counted a chat that nobody could answer.
@MainActor @Suite struct WaitingMarkTests {
    private func runtime() throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return GatewayRuntime(connection: conn, store: ConnectionStore())
    }

    /// What the gateway says of a chat with an approval open.
    private func waiting(_ id: String) -> JSONValue {
        ["session_id": .string("live-" + id), "stored_session_id": .string(id), "messages": [],
         "pending_approval": ["request_id": "req-1", "command": "rm -rf build", "description": "Delete the build folder"]]
    }

    /// An open chat with its approval up. Its answer is taken, unless a test says otherwise.
    private func waitingChat(_ rt: GatewayRuntime, _ id: String, bot: String = "ada") async throws -> ChatSession {
        let c = ChatSession(runtime: rt, storedID: id, title: "Chat", profile: bot)
        rt.registry.add(c)
        c.gatewayStandIn = { method, _ in method == "approval.respond" ? ["resolved": 1] : [:] }
        await c.apply(snapshot: waiting(id))
        try #require(c.cards.map(\.id) == ["queue-req-1"])
        try #require(rt.needsAttention.contains(id))
        return c
    }

    // MARK: The chat goes

    @Test func aClosedChatNoLongerWaits() async throws {
        let rt = try runtime()
        let c = try await waitingChat(rt, "one")
        _ = try await waitingChat(rt, "two")
        rt.closeChat(c)
        #expect(rt.needsAttention == ["two"], "only the chat still open waits")
    }

    @Test func aDeletedBotsChatsNoLongerWait() async throws {
        let rt = try runtime()
        _ = try await waitingChat(rt, "one", bot: "ada")
        _ = try await waitingChat(rt, "two", bot: "ada")
        _ = try await waitingChat(rt, "three", bot: "gizmo")
        rt.closeChats(ofDeletedBot: "ada")
        #expect(rt.needsAttention == ["three"])
    }

    @Test func aRenamedBotsForgottenChatsNoLongerWait() async throws {
        let rt = try runtime()
        _ = try await waitingChat(rt, "one", bot: "ada")
        _ = try await waitingChat(rt, "two", bot: "gizmo")
        rt.forgetChats(of: "ada")
        #expect(rt.needsAttention == ["two"])
    }

    /// The answer is out when its chat is closed, and is refused. The card is up again in a chat that has no row any more.
    @Test func aCardPutBackInAClosedChatDoesNotCount() async throws {
        let rt = try runtime()
        let c = try await waitingChat(rt, "one")
        c.gatewayStandIn = { [weak c] method, _ in
            guard method == "approval.respond", let c else { return [:] }
            c.runtime.closeChat(c)
            throw RPCError(code: 4001, message: "session not found")
        }
        let outcome = await c.respond(card: try #require(c.cards.first), result: ["choice": "once"])
        #expect(outcome == .notTaken)
        #expect(c.cards.map(\.id) == ["queue-req-1"])
        #expect(rt.needsAttention.isEmpty)
    }

    /// The widget and the Watch read a snapshot, and only a new one tells them.
    @Test(arguments: ["close", "forget"])
    func theWidgetHearsThatAWaitingChatWent(way: String) async throws {
        @MainActor final class Told { var last: Int? }
        let rt = try runtime(), told = Told()
        rt.onSnapshotPublished = { told.last = $0.needsAttention }
        let c = try await waitingChat(rt, "one")
        await settle { told.last == 1 }
        try #require(told.last == 1)
        if way == "close" { rt.closeChat(c) } else { rt.forgetChats(of: "ada") }
        await settle { told.last == 0 }
        #expect(told.last == 0)
    }

    private func settle(until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // MARK: The chat stays

    /// A chat that's shortened goes on under a new id, and an attach brings it.
    @Test func aChatWithANewIDTakesItsMarkAlong() async throws {
        let rt = try runtime()
        let c = try await waitingChat(rt, "one")
        await c.apply(snapshot: waiting("one-2"))
        try #require(c.storedID == "one-2" && c.cards.map(\.id) == ["queue-req-1"])
        #expect(rt.needsAttention == ["one-2"])
        let outcome = await c.respond(card: try #require(c.cards.first), result: ["choice": "once"])
        #expect(outcome == .taken)
        #expect(rt.needsAttention.isEmpty, "answered, it waits under neither id")
    }

    @Test func aCardPutBackCountsAgain() async throws {
        @MainActor final class Seen { var whileOut: Set<String>? }
        let rt = try runtime(), seen = Seen()
        let c = try await waitingChat(rt, "one")
        c.gatewayStandIn = { method, _ in
            guard method == "approval.respond" else { return [:] }
            seen.whileOut = rt.needsAttention
            throw RPCError(code: 4001, message: "session not found")
        }
        let outcome = await c.respond(card: try #require(c.cards.first), result: ["choice": "once"])
        #expect(outcome == .notTaken)
        #expect(seen.whileOut?.isEmpty == true, "answered, it doesn't wait")
        #expect(rt.needsAttention == ["one"])
    }
}
