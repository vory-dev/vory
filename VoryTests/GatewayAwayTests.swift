import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A chat that can't be opened because its gateway doesn't answer (#915): the page names the gateway and says what to check,
/// with none of the connection's own words. Any other reason reads as it did.
@MainActor
@Suite struct GatewayAwayTests {
    private let away = "Check that the gateway is running and that this device can connect to it."

    /// A chat whose attach ends with `error`. Its runtime is on the demo's transport, inside the app, and isn't started, so
    /// nothing connects.
    private func opened(failing error: Error) async throws -> ChatSession {
        let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.away." + UUID().uuidString))
        let c = GatewayConnection(name: "Studio", gateway: try GatewayURL.normalize("https://studio.example.com"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: c, store: ConnectionStore(defaults: defaults, connections: [c], keepsNothing: true),
                                transport: .demo(DemoGateway()))
        let chat = ChatSession(runtime: rt, storedID: "20261001_000000_nobody", title: nil, profile: "default")
        chat.gatewayStandIn = { _, _ in throw error }
        chat.beginResume()
        await chat.awaitResume()
        return chat
    }
    private func words(_ chat: ChatSession, gateway: String = "Studio", state: SocketState? = nil) throws -> ChatNotOpened {
        ChatNotOpened(why: try #require(chat.resumeError), failure: chat.openFailure, gateway: gateway, stray: false, state: state)
    }

    @Test func aGatewayThatDoesNotAnswerIsNamedWithWhatToCheck() async throws {
        let errors: [Error] = [SocketError.timeout("gateway.ready"), SocketError.timeout("session.resume"), SocketError.notConnected,
                               SocketError.closed(code: 1006, reason: "Could not connect to the server."), SocketError.closed(code: 1013, reason: ""),
                               SocketError.refused(status: 530, location: nil, cloudflare: true, html: true),
                               HermesAPIError.transport("The Internet connection appears to be offline."),
                               HermesAPIError.http(status: 503, detail: "gateway_not_ready")]
        for e in errors {
            let chat = try await opened(failing: e)
            #expect(chat.openFailure == .noAnswer, "\(e)")
            let w = try words(chat)
            #expect(w.title == "Couldn't reach Studio" && w.detail == away, "\(e)")
        }
    }

    @Test func anyOtherReasonReadsAsItDid() async throws {
        let errors: [Error] = [SocketError.refused(status: 403, location: nil, cloudflare: true, html: true), SocketError.closed(code: 4401, reason: "no"),
                               HermesAPIError.unauthorized(""), HermesAPIError.sessionExpired, HermesAPIError.http(status: 500, detail: "boom"),
                               HermesAPIError.decoding("no rows")]
        for e in errors {
            let chat = try await opened(failing: e)
            #expect(chat.openFailure == nil, "\(e)")
            let w = try words(chat)
            #expect(w.title == "Could not open chat" && w.detail == e.localizedDescription, "\(e)")
        }
        // The gateway's own answer that it has no such chat, with no notification behind it.
        let gone = ChatNotOpened(why: "session not found", failure: .noSuchChat, gateway: "Studio", stray: false)
        #expect(gone.title == "Could not open chat" && gone.detail == "session not found")
    }

    /// A chat that waits for the socket gets one of these two however the attempts end: what the socket's state says decides.
    /// With no reason named yet, as in the first tries and with no network, it's out of reach as far as anyone can tell.
    @Test func whatTheSocketSaysTellsAGatewayOutOfReachFromOneThatAnswered() async throws {
        let outOfReach: [SocketState] = [.idle, .connecting, .open, .reconnecting(attempt: 2, delay: 1), .failed("x")]
            + [ConnectProblem.noAnswer, .restarting, .cloudflareOrigin(status: 530)].map { .unreachable($0, attempt: 4) }
        let answered: [SocketState] = [.authRejected("no")]
            + [ConnectProblem.cloudflareSignIn, .webPage(status: 200), .insecureRedirect, .http(status: 500)].map { .unreachable($0, attempt: 4) }
        for error in [SocketError.notConnected, .timeout("gateway.ready")] {
            let chat = try await opened(failing: error)
            for state in outOfReach {
                let w = try words(chat, state: state)
                #expect(w.title == "Couldn't reach Studio" && w.detail == away, "\(state), \(error)")
            }
            for state in answered {
                let w = try words(chat, state: state)
                #expect(w.title == "Could not open chat" && w.detail == error.localizedDescription, "\(state), \(error)")
            }
        }
    }

    /// No gateway was in use, or the one asked has no name: there's none to put in the title.
    @Test func withNoNameToGiveTheWordsStayPlain() async throws {
        let chat = try await opened(failing: SocketError.notConnected)
        let w = try words(chat, gateway: "")
        #expect(w.title == "Could not open chat" && w.detail == SocketError.notConnected.localizedDescription)
        let stray = ChatNotOpened(why: "session not found", failure: .noSuchChat, gateway: "", stray: true)
        #expect(stray.title == "Could not open chat" && stray.detail == "session not found" && stray.allows(banner: ChatSession.goneBanner))
    }

    /// Tried again and opened, or failed another way: what the try before said is gone.
    @Test func theNextTrySaysItsOwn() async throws {
        let chat = try await opened(failing: SocketError.timeout("gateway.ready"))
        #expect(chat.openFailure == .noAnswer)
        chat.gatewayStandIn = { _, _ in throw HermesAPIError.http(status: 500, detail: "boom") }
        #expect(chat.retryFailedAttach())
        #expect(chat.openFailure == nil)
        await chat.awaitResume()
        #expect(chat.openFailure == nil && chat.resumeError != nil)
    }
}
