import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The bots read again quietly, as the New Chat sheet opens (#968): a default model changed on the gateway comes in, the bot
/// in use stays and where it was, and a read that fails changes nothing, `lastError` included. A loud read that fails still
/// says so. The gateway's answers are made in process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct QuietBotsReadTests {
    final class Gateway: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var bots: [(name: String, model: String)] = []
        nonisolated(unsafe) private static var answering = true
        static func start(_ list: [(name: String, model: String)]) { lock.withLock { bots = list; answering = true } }
        /// A bot's default model, as changed on the gateway (`/model … --global`).
        static func runs(_ model: String, on bot: String) {
            lock.withLock { bots = bots.map { (name: $0.name, model: $0.name == bot ? model : $0.model) } }
        }
        /// Whether the list is answered from now on: no, and the request fails as a lost connection.
        static func answers(_ yes: Bool) { lock.withLock { answering = yes } }

        private static func answer(_ path: String) -> String? {
            lock.withLock {
                guard path == "/api/profiles" else { return "{}" }
                guard answering else { return nil }
                return #"{"profiles":["# + bots.map { #"{"name":"\#($0.name)","model":"\#($0.model)","is_default":\#($0.name == "default")}"# }
                    .joined(separator: ",") + "]}"
            }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            guard let body = Self.answer(url.path) else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// Each test's own defaults, taken away at its end.
    private let domain = "dev.vory.tests.quietbots." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A runtime on "coder", the middle one of three bots, with the bots read once.
    private func runtime() async throws -> GatewayRuntime {
        Gateway.start([("archivist", "model-a"), ("coder", "model-a"), ("default", "model-a")])
        var connection = GatewayConnection.demo
        connection.id = UUID()
        connection.lastProfile = "coder"
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }, isInProcess: true))
        rt.socketEnabled = false
        await rt.loadProfiles()
        try #require(rt.profilesLoaded && rt.selectedProfile == "coder" && rt.profiles.map(\.name) == ["archivist", "coder", "default"])
        return rt
    }

    private func bots(_ rt: GatewayRuntime) -> [String] { rt.profiles.map { "\($0.name)=\($0.model ?? "-")" } }

    @Test func aQuietReadBringsTheNewModelAndKeepsTheBotInUseWhereItWas() async throws {
        defer { clear() }
        let rt = try await runtime()
        Gateway.runs("model-b", on: "coder")
        await rt.loadProfiles(quietly: true)
        #expect(rt.profiles.first { $0.name == "coder" }?.model == "model-b", "the old model stays: \(bots(rt))")
        #expect(rt.selectedProfile == "coder")
        #expect(rt.profiles.firstIndex { $0.name == "coder" } == 1, "the bot in use moved: \(bots(rt))")
    }

    @Test func aQuietReadThatFailsChangesNothing() async throws {
        defer { clear() }
        let rt = try await runtime()
        rt.lastError = "said before"
        let before = bots(rt)
        Gateway.runs("model-b", on: "coder")
        Gateway.answers(false)
        await rt.loadProfiles(quietly: true)
        #expect(bots(rt) == before)
        #expect(rt.selectedProfile == "coder")
        #expect(rt.lastError == "said before", "a quiet read's failure was said: \(rt.lastError ?? "nil")")
    }

    @Test func aLoudReadThatFailsStillSaysSo() async throws {
        defer { clear() }
        let rt = try await runtime()
        rt.lastError = "said before"
        Gateway.answers(false)
        await rt.loadProfiles()
        #expect(rt.lastError != nil && rt.lastError != "said before", "the failure wasn't said: \(rt.lastError ?? "nil")")
        #expect(rt.selectedProfile == "coder")
    }
}
