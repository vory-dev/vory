import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// #665: on a socket served by Hermes's session authority (v0.23.0, and a gateway-hosted listener on 0.22.7), a new
/// chat's session.create is checked against CanonicalCreateParams before any handler runs, and a key it doesn't declare
/// is refused: 4001 "invalid_params", the key in data.fields. The legacy create takes the same keys and defaults
/// "cols" to 80, so a create sends only declared keys, and never "cols", which only session.resume declares.
@MainActor @Suite struct Hermes023ContractTests {
    /// CanonicalCreateParams' fields at v0.23.0 (tui_gateway/contracts/canonical_sessions.py), with ProfileParams'
    /// "profile"; the same in v0.22.7.
    static let createDeclared: Set<String> = [
        "accept_hooks", "api_key", "base_url", "checkpoints", "client_env", "cwd", "cwd_explicit", "editor",
        "follow_profile_config", "hidden", "ignore_rules", "ignore_user_config", "max_turns", "model", "pass_session_id",
        "profile", "provider", "reasoning", "request_id", "row_cwd", "run_budget", "safe_mode", "service_tier", "skills",
        "source", "title", "toolsets", "verbose", "yolo",
    ]
    /// The legacy create's declared fields (tui_gateway/contracts/sessions.py): the same, plus
    /// `idempotency_key` (#65410) — the legacy wire's create identity, which the canonical wire
    /// does not declare and this app therefore never sends there (t_d9e40a18).
    static let legacyCreateDeclared: Set<String> = createDeclared.union(["idempotency_key"])

    private func runtime(authority: Bool = false) throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        rt.sessionAuthority = authority
        return rt
    }

    /// The params of each session.create a new chat sends while `open` runs; every other call is answered empty.
    private func creates(authority: Bool = false, _ open: @MainActor (ChatSession) async throws -> Void) async throws -> [[String: JSONValue]] {
        let chat = ChatSession.draft(runtime: try runtime(authority: authority), profile: "work")
        var sent: [[String: JSONValue]] = []
        chat.gatewayStandIn = { method, params in
            guard method == "session.create" else { return .object([:]) }
            sent.append(params)
            return .object(["session_id": "rt-665", "stored_session_id": "st-665"])
        }
        try await open(chat)
        #expect(chat.runtimeID == "rt-665")
        return sent
    }

    @Test func aNewChatsCreateSendsOnlyKeysHermesDeclares() async throws {
        let sent = try await creates { try await $0.create() }
        #expect(sent.count == 1)
        for params in sent {
            let undeclared = Set(params.keys).subtracting(Self.legacyCreateDeclared).sorted()
            #expect(undeclared.isEmpty, "session.create sent keys Hermes v0.23.0 refuses: \(undeclared)")
            #expect(params["cols"] == nil)
            // The legacy wire's create identity rides every create (t_d9e40a18).
            #expect(params["idempotency_key"]?.stringValue?.isEmpty == false)
        }
    }

    @Test func aNewChatInAFolderSendsOnlyKeysHermesDeclares() async throws {
        let sent = try await creates { try await $0.create(cwd: "/work/site") }
        #expect(sent.count == 1)
        for params in sent {
            let undeclared = Set(params.keys).subtracting(Self.legacyCreateDeclared).sorted()
            #expect(undeclared.isEmpty, "session.create sent keys Hermes v0.23.0 refuses: \(undeclared)")
            #expect(params["cwd"] == .string("/work/site"))
            #expect(params["cwd_explicit"] == .bool(true))
            #expect(params["cols"] == nil)
        }
    }

    /// t_d9e40a18: the canonical wire refuses a key it does not declare (#665), so the create
    /// identity is a LEGACY-wire thing: on a session-authority gateway no `idempotency_key` goes
    /// out, and the frame carries only the keys CanonicalCreateParams declares.
    @Test func aCanonicalCreateSendsNoKeyTheAuthorityDoesNotDeclare() async throws {
        let sent = try await creates(authority: true) { try await $0.create(cwd: "/work/site") }
        #expect(sent.count == 1)
        for params in sent {
            let undeclared = Set(params.keys).subtracting(Self.createDeclared).sorted()
            #expect(undeclared.isEmpty, "session.create sent keys the session authority refuses: \(undeclared)")
            #expect(params["idempotency_key"] == nil)
        }
    }
}
