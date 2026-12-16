import Foundation
import Testing
@testable import VoryCore

/// When the app goes to the default bot by itself: at the first list of bots after connecting, and when the bot in use is
/// gone (#934). The gateway's answers are made in process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct DefaultBotTests {
    final class Gateway: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var names: [String]? = []
        nonisolated(unsafe) private static var lists = 0
        /// The bots from now on; nil: no answer.
        static func set(_ bots: [String]?) { lock.withLock { names = bots } }
        static func reset(_ bots: [String]?) { lock.withLock { names = bots; lists = 0 } }
        /// How often the list was asked for.
        static var asked: Int { lock.withLock { lists } }

        private static func answer(_ path: String) -> String? {
            lock.withLock {
                if path == "/api/profiles/active" { return #"{"active":"default","current":"default"}"# }
                guard path == "/api/profiles" else { return "{}" }
                lists += 1
                return names.map { bots in #"{"profiles":["# + bots.map { #"{"name":"\#($0)","is_default":\#($0 == "default")}"# }.joined(separator: ",") + "]}" }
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
    private let domain = "dev.vory.tests.defaultbot." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A runtime that was last on "coder", with `bot` set as the default one for its own life only.
    private func runtime(defaultBot bot: String, bots: [String]? = ["coder", "default", "writer"]) -> GatewayRuntime {
        Gateway.reset(bots)
        var connection = GatewayConnection.demo
        connection.lastProfile = "coder"
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        rt.defaultProfileChoice = bot
        return rt
    }

    @Test func theFirstListGoesToTheDefaultBotAndLaterOnesStay() async {
        defer { clear() }
        let rt = runtime(defaultBot: "writer")
        await rt.loadProfiles()
        #expect(rt.selectedProfile == "writer")
        rt.selectedProfile = "coder"
        await rt.loadProfiles()
        await rt.loadProfiles()
        #expect(Gateway.asked == 3)
        #expect(rt.selectedProfile == "coder")
        // Asked to, it goes back.
        rt.returnToDefaultProfile()
        #expect(rt.selectedProfile == "writer")
    }

    /// A list that never came isn't the first one.
    @Test func aListThatFailedDoesNotCount() async {
        defer { clear() }
        let rt = runtime(defaultBot: "writer", bots: nil)
        await rt.loadProfiles()
        #expect(Gateway.asked == 1)
        #expect(rt.selectedProfile == "coder")
        Gateway.set(["coder", "default", "writer"])
        await rt.loadProfiles()
        #expect(rt.selectedProfile == "writer")
    }

    @Test func aBotThatIsGoneGivesWayToTheDefaultThenToTheGatewaysOwn() async {
        defer { clear() }
        let rt = runtime(defaultBot: "writer")
        await rt.loadProfiles()
        rt.selectedProfile = "coder"
        Gateway.set(["default", "writer"])
        await rt.loadProfiles()
        #expect(rt.selectedProfile == "writer")
        // The default one gone too.
        Gateway.set(["archivist", "default"])
        await rt.loadProfiles()
        #expect(rt.selectedProfile == "default")
    }

    @Test func withNoDefaultBotSetTheBotInUseStays() async {
        defer { clear() }
        let rt = runtime(defaultBot: "")
        await rt.loadProfiles()
        await rt.loadProfiles()
        #expect(Gateway.asked == 2)
        #expect(rt.selectedProfile == "coder")
    }
}
