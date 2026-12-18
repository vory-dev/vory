import Foundation
import Testing
@testable import VoryCore

/// t_d9e40a18: a `session.create` whose reply never lands is re-sent as ONE logical create.
/// The legacy wire carries the create identity (`idempotency_key`, #65410) so the owner answers
/// the original draft instead of minting a duplicate, and a second "New chat" for the same target
/// joins the create in flight instead of sending another one.
@MainActor @Suite struct CreateIdempotencyTests {
    private func runtime() throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return GatewayRuntime(connection: conn, store: ConnectionStore())
    }

    /// A draft chat whose every `session.create` frame is recorded; `answer` runs for each one.
    private func recorder(answer: @escaping @MainActor () async throws -> Void) async throws -> (ChatSession, () -> [[String: JSONValue]]) {
        let c = ChatSession.draft(runtime: try runtime(), profile: "work")
        var sent: [[String: JSONValue]] = []
        c.gatewayStandIn = { method, params in
            if method == "session.create" {
                sent.append(params)
                try await answer()
            }
            return .object(["session_id": "rt-665", "stored_session_id": "st-665"])
        }
        return (c, { sent })
    }

    @Test func aLegacyCreateRetryReusesTheSameKey() async throws {
        var calls = 0
        let (chat, sent) = try await recorder {
            calls += 1
            if calls == 1 { throw SocketError.timeout("session.create") }
        }

        do {
            try await chat.create()
            Issue.record("the first create should have timed out")
        } catch is SocketError {}

        try await chat.create()
        #expect(sent().count == 2)
        let first = try #require(sent()[0]["idempotency_key"]?.stringValue)
        #expect(sent()[1]["idempotency_key"]?.stringValue == first,
                "a retry of the same create must carry the same key, or the owner mints a second draft")
    }

    @Test func aNewCreateAfterSuccessMintsAFreshKey() async throws {
        let (chat, sent) = try await recorder {}

        try await chat.create()
        try await chat.create()
        #expect(sent().count == 2)
        let first = try #require(sent()[0]["idempotency_key"]?.stringValue)
        let second = try #require(sent()[1]["idempotency_key"]?.stringValue)
        #expect(first != second, "a create that answered is over: the next one is a new intent")
    }

    @Test func aCanonicalCreateCarriesNoKeyTheAuthorityRefuses() async throws {
        let rt = try runtime()
        rt.sessionAuthority = true
        let chat = ChatSession.draft(runtime: rt, profile: "work")
        var sent: [[String: JSONValue]] = []
        chat.gatewayStandIn = { method, params in
            if method == "session.create" { sent.append(params) }
            return .object(["session_id": "rt-665", "stored_session_id": "st-665"])
        }

        try await chat.create()
        #expect(sent.count == 1)
        #expect(sent[0]["idempotency_key"] == nil, "the session authority refuses a key it does not declare (#665)")
    }

    @Test func aBackendThatRefusesTheKeyGetsOneBareResend() async throws {
        var calls = 0
        let (chat, sent) = try await recorder {
            calls += 1
            if calls == 1 {
                // A backend predating #65410 (tui_gateway/contracts/registry.py wording).
                throw RPCError(code: 4000, message: "invalid params for session.create: idempotency_key: Extra inputs are not permitted")
            }
        }

        try await chat.create()
        #expect(sent().count == 2)
        #expect(sent()[0]["idempotency_key"] != nil)
        #expect(sent()[1]["idempotency_key"] == nil, "the refusal is answered by sending the create bare, once")
    }

    @Test func theNewChatTargetIsTheFolderAndTheBot() {
        #expect(GatewayRuntime.newChatTarget(cwd: nil, profile: "work") == GatewayRuntime.newChatTarget(cwd: "", profile: "work"))
        #expect(GatewayRuntime.newChatTarget(cwd: "/w", profile: "work") != GatewayRuntime.newChatTarget(cwd: "/w", profile: "personal"))
        #expect(GatewayRuntime.newChatTarget(cwd: "/w", profile: "work") != GatewayRuntime.newChatTarget(cwd: "/x", profile: "work"))
    }

    @Test func onlyAnUnansweredCreateIsUnknown() {
        #expect(GatewayRuntime.unknownCreateFailure(SocketError.timeout("session.create")))
        #expect(GatewayRuntime.unknownCreateFailure(SocketError.notConnected))
        #expect(GatewayRuntime.unknownCreateFailure(SocketError.closed(code: 1006, reason: "")))
        #expect(GatewayRuntime.unknownCreateFailure(SocketError.cancelled))
        #expect(!GatewayRuntime.unknownCreateFailure(RPCError(code: 4001, message: "invalid_params")))
        #expect(!GatewayRuntime.unknownCreateFailure(
            SocketError.refused(status: 502, location: nil, cloudflare: true, html: false)))
    }

    @Test func aSecondNewChatForTheSameTargetJoinsTheCreateInFlight() async throws {
        let (chat, sent) = try await recorder { try await Task.sleep(for: .milliseconds(40)) }
        let race = NewChatRace(session: chat)

        let first = Task { await race.run(cwd: nil) }
        let second = Task { await race.run(cwd: nil) }
        _ = await first.value
        _ = await second.value

        #expect(sent().count == 1, "a tap while the create runs joins it instead of sending another session.create")
        if case .failure(let error) = await race.wait() { Issue.record("the joined create failed: \(error)") }
        #expect(chat.runtimeID == "rt-665")
    }

    @Test func aRetryAfterAnUnansweredCreateReusesTheSameChat() async throws {
        var calls = 0
        let (chat, sent) = try await recorder {
            calls += 1
            if calls == 1 { throw SocketError.timeout("session.create") }
        }
        let race = NewChatRace(session: chat)

        await race.run(cwd: nil)
        if case .success = await race.wait() { Issue.record("the first create should have timed out") }

        // The retry: same target, so the SAME chat — and therefore the same create key.
        await race.run(cwd: nil)
        if case .failure(let error) = await race.wait() { Issue.record("the retry failed: \(error)") }

        #expect(sent().count == 2)
        #expect(sent()[0]["idempotency_key"]?.stringValue == sent()[1]["idempotency_key"]?.stringValue)
    }
}