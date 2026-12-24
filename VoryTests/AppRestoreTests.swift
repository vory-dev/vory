#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// #371: a cold launch after the system ended the app in the background opens the chat that was
/// open (within the hour, on the same gateway), and not after two launches in a row that ended
/// in front within a minute.
@Suite struct AppRestoreTests {
    private let gateway = UUID()
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private let address = "https://gateway.example.com"

    private func saved(minutesAgo: Double, on connection: UUID? = nil, at gatewayAddress: String? = nil) -> AppRestore.Saved {
        AppRestore.Saved(storedID: "20261013_101500_abc123", profile: "workshop", connectionID: connection ?? gateway,
                         gateway: gatewayAddress ?? address, leftAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    private func reopening(_ s: AppRestore.Saved?, connection: UUID?, gateway: String? = nil, shortLaunches: Int = 0) -> AppRestore.Saved? {
        AppRestore.reopening(s, now: now, connection: connection, gateway: gateway, shortLaunches: shortLaunches)
    }

    @Test func aChatLeftWithinTheHourOnTheSameGatewayIsOpenedAgain() {
        let s = saved(minutesAgo: 20)
        #expect(reopening(s, connection: gateway) == s)
        #expect(reopening(saved(minutesAgo: 59), connection: gateway) != nil)
        // The same address under a new connection (the demo copy re-adds its gateway each launch).
        #expect(reopening(s, connection: UUID(), gateway: address) == s)
    }

    @Test func notAfterAnHourNotAnotherGatewayNotNothing() {
        #expect(reopening(saved(minutesAgo: 61), connection: gateway) == nil)
        #expect(reopening(saved(minutesAgo: 5, on: UUID()), connection: gateway, gateway: "https://other.example.com") == nil)
        #expect(reopening(saved(minutesAgo: 5), connection: nil, gateway: address) == nil)
        #expect(reopening(nil, connection: gateway) == nil)
        // A clock set back: a time in the future is not trusted.
        #expect(reopening(saved(minutesAgo: -10), connection: gateway) == nil)
    }

    @Test func oneShortLaunchStillRestoresTwoDoNot() {
        #expect(reopening(saved(minutesAgo: 5), connection: gateway, shortLaunches: 1) != nil)
        #expect(reopening(saved(minutesAgo: 5), connection: gateway, shortLaunches: 2) == nil)
    }

    @Test func launchesThatEndInFrontWithinAMinuteAreCountedInARow() throws {
        let name = "AppRestoreTests-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        func short() -> Int { d.integer(forKey: AppRestore.shortLaunchesKey) }

        AppRestore.startLaunch(defaults: d)         // first launch ever
        #expect(short() == 0)
        AppRestore.startLaunch(defaults: d)         // the one before ended in front, still marked
        #expect(short() == 1)
        AppRestore.startLaunch(defaults: d)
        #expect(short() == 2)
        AppRestore.lasted(defaults: d)              // this one lasted (or left the screen)
        #expect(short() == 0)
        #expect(d.object(forKey: AppRestore.launchedAtKey) == nil)
        AppRestore.startLaunch(defaults: d)         // the one before lasted: the count starts over
        #expect(short() == 0)
        AppRestore.lasted(defaults: d)
        AppRestore.lasted(defaults: d)              // twice is harmless
        #expect(short() == 0)
    }

    /// #986: where the chat's bot isn't known, the app starts on the list. Opened under another bot, the gateway would move
    /// the chat into that bot's store.
    @Test func aRecordWithoutTheChatsBotOpensNothing() {
        var s = saved(minutesAgo: 5)
        s.profile = nil
        #expect(reopening(s, connection: gateway) == nil)
        s.profile = ""
        #expect(reopening(s, connection: gateway) == nil)
    }

    /// Call #33: swiping the app away starts fresh. The system drops the scene's storage then, and
    /// the chat reopens only when the scene still holds it.
    @Test func theSceneMustStillHoldTheChat() {
        let s = saved(minutesAgo: 5)
        #expect(AppRestore.sceneAgrees(s, sceneChat: s.storedID))
        #expect(!AppRestore.sceneAgrees(s, sceneChat: ""), "a swiped-away app reopened its chat")
        #expect(!AppRestore.sceneAgrees(s, sceneChat: nil))
        #expect(!AppRestore.sceneAgrees(s, sceneChat: "20261013_090000_other1"))
    }

    @Test func whatIsSavedReadsBack() throws {
        let s = saved(minutesAgo: 3)
        let back = try JSONDecoder().decode(AppRestore.Saved.self, from: try JSONEncoder().encode(s))
        #expect(back == s)
    }

    /// The title rides along for the reopened header (#378); a record saved before it had one reads nil.
    @Test func theTitleIsSavedAndAnOlderRecordStillReads() throws {
        var s = saved(minutesAgo: 5)
        s.title = "Rewrite the nightly export job"
        let back = try JSONDecoder().decode(AppRestore.Saved.self, from: try JSONEncoder().encode(s))
        #expect(back.title == "Rewrite the nightly export job")
        var old = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(saved(minutesAgo: 5))) as! [String: Any]
        old["title"] = nil
        let older = try JSONDecoder().decode(AppRestore.Saved.self, from: try JSONSerialization.data(withJSONObject: old))
        #expect(older.storedID == "20261013_101500_abc123")
        #expect(older.title == nil)
    }
}

/// #986: what the app keeps of the chat on screen as it leaves the screen: the chat's own id and bot, as they are then. Kept
/// under its old id with the bot selected at that moment, the chat was opened again under another bot, and the gateway moves
/// a chat into the store of the bot it's opened under.
@MainActor @Suite struct AppRestoreKeptTests {
    /// The app on a gateway with this bot selected. Nothing connects.
    private func app(selected: String?) throws -> (model: AppModel, runtime: GatewayRuntime) {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        rt.selectedProfile = selected
        let m = AppModel()
        m.useForTests(rt)
        return (m, rt)
    }

    /// The app leaves the screen: what it kept, nil for nothing.
    private func leaves(_ m: AppModel) throws -> AppRestore.Saved? {
        let name = "AppRestoreKeptTests-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        AppRestore.leftFront(m, defaults: d)
        return try d.data(forKey: AppRestore.savedKey).map { try JSONDecoder().decode(AppRestore.Saved.self, from: $0) }
    }

    /// The gateway attaches the chat and answers with another id.
    private func moves(_ c: ChatSession, to id: String) async throws {
        await c.apply(snapshot: ["session_id": "rt1", "stored_session_id": .string(id), "messages": []])
        try #require(c.storedID == id, "the chat kept its id")
    }

    @Test func theChatOnScreenIsKept() throws {
        let (m, rt) = try app(selected: "workshop")
        let c = ChatSession(runtime: rt, storedID: "s1", title: "Nightly export", profile: "workshop")
        m.chatAppeared(c, page: UUID())
        let s = try #require(try leaves(m), "nothing was kept")
        #expect(s.storedID == "s1" && s.profile == "workshop" && s.title == "Nightly export" && s.connectionID == rt.connection.id)
    }

    @Test func aChatWithANewIDIsKeptByItsOwnIDAndBot() async throws {
        let (m, rt) = try app(selected: "default")
        let c = ChatSession(runtime: rt, storedID: "s1", title: "Nightly export", profile: "workshop")
        m.chatAppeared(c, page: UUID())
        try await moves(c, to: "s1-next")
        let s = try #require(try leaves(m), "nothing was kept")
        #expect(s.storedID == "s1-next", "kept under \(s.storedID)")
        #expect(s.profile == "workshop", "kept for \(s.profile ?? "no bot")")
    }

    /// Back to the list, where the default bot is selected again.
    @Test func aChatWithANewIDIsNotKeptAfterBack() async throws {
        let (m, rt) = try app(selected: "workshop")
        let c = ChatSession(runtime: rt, storedID: "s1", title: nil, profile: "workshop")
        let p = UUID()
        m.chatAppeared(c, page: p)
        try await moves(c, to: "s1-next")
        m.chatGone(c, page: p)
        rt.selectedProfile = "default"
        let s = try leaves(m)
        #expect(s == nil, "kept \(s?.storedID ?? "") for \(s?.profile ?? "no bot"), with the list on screen")
    }

    /// Another bot's chat opened from a notice only to read: opened again it could be written in.
    @Test func aPageThatOnlyShowsItsChatIsNotKept() throws {
        let (m, rt) = try app(selected: "default")
        let c = ChatSession(runtime: rt, storedID: "s1", title: nil, profile: "workshop")
        m.chatAppeared(c, page: UUID(), chatsRoute: ChatRoute(storedID: "s1", title: nil, profile: "workshop", readOnly: true))
        #expect(try leaves(m) == nil)
    }

    /// A chat opened before the gateway named its bots, which has named none for this chat since.
    @Test func aChatWhoseBotIsNotKnownIsNotKept() throws {
        let (m, rt) = try app(selected: nil)
        let c = ChatSession(runtime: rt, storedID: "s1", title: nil)
        m.chatAppeared(c, page: UUID())
        rt.selectedProfile = "default"
        let s = try leaves(m)
        #expect(s == nil, "kept for \(s?.profile ?? "no bot")")
    }
}
#endif
