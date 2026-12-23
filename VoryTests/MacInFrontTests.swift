#if os(macOS)
import AppKit
import Testing
import UserNotifications
@testable import Vory
@testable import VoryCore

/// A notification for what waits while another app is in front, whether Vory's window is open or not. There's no window here: the
/// app's delegate is told as AppKit tells it. Nothing is posted, and nothing connects.
@MainActor @Suite struct MacInFrontTests {
    private let domain = "dev.vory.tests.infront." + UUID().uuidString

    /// Runs to its end in one turn of the main queue, so no other test sees the stand-in or where the app is.
    @Test func withAnotherAppInFrontAnApprovalMakesOneNotification() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        try #require(!LocalNotifier.companionDelivers, "the Companion's own would be shown")
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true)
        let chat = ChatSession(runtime: GatewayRuntime(connection: .demo, store: store), storedID: "s1", title: "Disk cleanup")
        let card = PendingCard(id: "a1", method: "approval", params: ["request_id": "a1", "session_id": "s1", "command": "ls"], viaApprovalRPC: true)
        let was = LocalNotifier.isForeground
        var posted: [String] = []
        LocalNotifier.postForTests = { posted.append($0.identifier) }
        defer { LocalNotifier.postForTests = nil; LocalNotifier.isForeground = was }
        let delegate: any NSApplicationDelegate = MacAppDelegate()

        LocalNotifier.isForeground = true
        LocalNotifier.cardArrived(card, chat: chat)
        #expect(posted == [], "shown while Vory is in front")

        delegate.applicationDidResignActive?(Notification(name: NSApplication.didResignActiveNotification))
        LocalNotifier.cardArrived(card, chat: chat)
        #expect(posted == ["card-a1"], "nothing says that an approval waits")

        delegate.applicationDidBecomeActive?(Notification(name: NSApplication.didBecomeActiveNotification))
        LocalNotifier.cardArrived(card, chat: chat)
        #expect(posted.count <= 1, "shown while Vory is in front again")
    }
}
#endif
