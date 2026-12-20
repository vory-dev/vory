import Foundation
import Testing
@testable import VoryCore

/// Which create a New Chat joins: only its own. One New Chat's asks are one target; another New Chat for the same folder and
/// bot is another, and so is a call with no New Chat behind it.
@Suite struct NewChatIntentTests {
    @Test func onlyTheSameNewChatSharesACreate() {
        let one = UUID(), another = UUID()
        let mine = GatewayRuntime.newChatTarget(cwd: "/w", profile: "work", intent: one)
        #expect(mine == GatewayRuntime.newChatTarget(cwd: "/w", profile: "work", intent: one))
        #expect(mine != GatewayRuntime.newChatTarget(cwd: "/w", profile: "work", intent: another), "another New Chat joins this one's create")
        #expect(mine != GatewayRuntime.newChatTarget(cwd: "/w", profile: "work"))
    }
}
