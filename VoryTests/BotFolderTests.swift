import Foundation
import Testing
@testable import VoryCore

/// Files and Projects open in the folder of the bot in use. The Companion's files have one of their own.
@MainActor @Suite struct BotFolderTests {
    @Test func theBotInUseHasItsOwnFolder() throws {
        let domain = "dev.vory.tests.botfolder." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let gateway = GatewayConnection(name: "folders", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true)
        let rt = GatewayRuntime(connection: gateway, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [LostAnswerTests.Empty.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { _, _ in LostAnswerTests.Line([]) }))
        rt.socketEnabled = false
        rt.profiles = [ProfileInfo(name: "default", path: "/srv/hermes"), ProfileInfo(name: "work", path: "/srv/hermes/profiles/work")]
        rt.profileHome = "/srv/hermes"
        rt.selectedProfile = "work"
        #expect(rt.botHome == "/srv/hermes/profiles/work", "Files would open in \(rt.botHome ?? "none")")
        #expect(rt.profileHome == "/srv/hermes", "the Companion's files would go to \(rt.profileHome ?? "none")")
        // A list that doesn't say where the bot is: the gateway's folder.
        rt.profiles = [ProfileInfo(name: "work")]
        #expect(rt.botHome == "/srv/hermes", "Files would open in \(rt.botHome ?? "none")")
    }
}
