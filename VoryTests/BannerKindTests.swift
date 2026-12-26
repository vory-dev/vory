import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Whose words stand above the message box, for a page that has something to offer beside them.
@MainActor @Suite struct BannerKindTests {
    typealias Gateway = ReclaimingGateway

    @Test func eachSaysWhoseItIs() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        #expect(c.bannerKind == nil)
        c.handle(event: GatewayEvent(type: "notification.show", sessionID: c.runtimeID, payload: ["text": "Low disk space", "key": "a"]))
        #expect(c.bannerKind == .notice(key: "a"))
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: ["status": "complete", "warning": "Cut short"]))
        #expect(c.bannerKind == .other && c.banner == "Cut short")
        gateway.letsGo(c)
        #expect(c.bannerKind == .letGo)
        gateway.refusesAttach = true
        gateway.refusal = "session not found"
        #expect(await c.send("hello") == .notSent(ChatSession.goneBanner), "\(gateway.soFar)")
        #expect(c.bannerKind == .gone)
        c.banner = "Your message wasn't sent."
        #expect(c.bannerKind == .done)
        c.banner = nil
        #expect(c.banner == nil && c.bannerKind == nil)
    }

    /// What comes up from behind has its own kind again.
    @Test func whatComesUpHasItsOwnKind() async throws {
        let (c, gateway) = try await Gateway.attachedChat()
        c.banner = "Your message wasn't sent."
        gateway.letsGo(c)
        #expect(c.bannerKind == .done)
        c.banner = nil
        #expect(c.bannerKind == .letGo)
    }
}
