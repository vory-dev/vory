import Foundation
import Testing
@testable import VoryCore

/// Which bot Check for updates, Restart gateway and Update ask the gateway about. The answers are made in process, by
/// this suite's own protocol.
@MainActor
@Suite(.serialized) struct MaintenanceProfileTests {
    /// Each request as "METHOD path bot" ("-" when it names none). Every action is done the first time it is asked after.
    final class Recorder: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var seen: [String] = []
        static func reset() { lock.withLock { seen = [] } }
        static func asked(_ path: String) -> [String] { lock.withLock { seen.filter { $0.contains(" \(path) ") } } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            let bot = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value
            let line = "\(request.httpMethod ?? "GET") \(url.path) \(bot ?? "-")"
            Self.lock.withLock { Self.seen.append(line) }
            let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"ok":true,"running":false,"exit_code":0}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// Each test's own defaults, taken away at its end.
    private let domain = "dev.vory.tests.maintenance." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A runtime whose current bot is "writer", with no socket to open.
    private func runtime() -> GatewayRuntime {
        Recorder.reset()
        var connection = GatewayConnection.demo
        connection.lastProfile = "writer"
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Recorder.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        return rt
    }

    @Test func withNoBotNamedTheCurrentOneIsAskedAbout() async {
        defer { clear() }
        let rt = runtime()
        await rt.maintenance.checkForUpdate(runtime: rt, force: false)
        #expect(Recorder.asked("/api/hermes/update/check") == ["GET /api/hermes/update/check writer"])
        await rt.maintenance.restartGateway(runtime: rt)
        #expect(rt.maintenance.phase == .finished("Restarting gateway: done", exitCode: 0))
        #expect(Recorder.asked("/api/gateway/restart") == ["POST /api/gateway/restart writer"])
        #expect(Recorder.asked("/api/actions/gateway-restart/status") == ["GET /api/actions/gateway-restart/status writer"])
        await rt.maintenance.update(runtime: rt)
        #expect(rt.maintenance.phase == .finished("Updating Hermes: done", exitCode: 0))
        #expect(Recorder.asked("/api/hermes/update") == ["POST /api/hermes/update writer"])
        #expect(Recorder.asked("/api/actions/hermes-update/status") == ["GET /api/actions/hermes-update/status writer"])
    }

    /// The gateway keeps one record of an action whichever bot asks, so its status still goes with the current one.
    @Test func aRestartIsForTheBotNamed() async {
        defer { clear() }
        let rt = runtime()
        await rt.maintenance.restartGateway(runtime: rt, profile: "coder")
        #expect(rt.maintenance.phase == .finished("Restarting gateway: done", exitCode: 0))
        #expect(Recorder.asked("/api/gateway/restart") == ["POST /api/gateway/restart coder"])
        #expect(Recorder.asked("/api/actions/gateway-restart/status") == ["GET /api/actions/gateway-restart/status writer"])
        // The app's current bot is left as it was.
        #expect(rt.selectedProfile == "writer")
    }
}
