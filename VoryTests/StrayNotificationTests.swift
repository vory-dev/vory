import Foundation
import Testing
@testable import Vory
@testable import VoryCore

extension DemoNoTraceTests {
    /// A notification whose gateway isn't found here by its address (#914): the backup address counts too. With no match the
    /// gateway in use is asked, and when it doesn't have the chat nothing is sent or answered, and the page says what may have
    /// happened. The demo is the gateway in use, so nothing connects. Inside DemoNoTraceTests, whose tests run one at a time:
    /// the demo sets the app's own looks and list.
    @MainActor
    @Suite struct StrayNotification {
        private let chat = "20261014_093500_sprout"
        private let nowhere = "20261001_000000_nobody"
        private let elsewhere = "https://elsewhere.example.com"

        private func notification(_ about: [String: String]) -> [AnyHashable: Any] {
            ["hermes": about.merging(["session_id": chat]) { named, _ in named }]
        }
        private func until(_ seconds: Double = 15, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        private func saved(_ name: String, backup: String? = nil) throws -> GatewayConnection {
            var c = GatewayConnection(name: name, gateway: try GatewayURL.normalize("https://\(name).example.com"), authMode: .sessionToken)
            c.alternate = try backup.map { try GatewayURL.normalize($0) }
            return c
        }
        /// `body` with a model on the demo, these gateways saved beside it, and Confirm approvals off. The setting is put back,
        /// and no message asks the system's notification question. `handed`: the gateways brought up after the demo.
        @MainActor private final class Handed { var ids: [UUID] = [] }
        @MainActor private final class Answers { var given: [String] = [] }
        private func onDemo(_ gateways: [GatewayConnection] = [], _ body: (AppModel, GatewayRuntime, Handed) async throws -> Void) async throws {
            try await SharedSessionGate.run {
                let was = UserDefaults.standard.object(forKey: ApprovalConfirm.modeKey)
                UserDefaults.standard.set("off", forKey: ApprovalConfirm.modeKey)
                AppModel.demoNotificationsAskForTests = {}
                AppModel.activateStandInForTests = nil
                let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.stray." + UUID().uuidString))
                let m = AppModel(store: ConnectionStore(defaults: defaults, connections: gateways, keepsNothing: true))
                let handed = Handed()
                var failure: Error?
                do {
                    await m.startDemo()
                    let rt = try #require(m.runtime)
                    try #require(m.isInDemo)
                    AppModel.activateStandInForTests = { handed.ids.append($0.id) }
                    try await body(m, rt, handed)
                } catch { failure = error }
                // What the notification set off is over before the stand-in goes: later, it would connect to a saved gateway.
                AppModel.activateStandInForTests = { _ in }
                await m.routing?.value
                if m.isInDemo { await m.endDemo() }
                AppModel.activateStandInForTests = nil
                AppModel.demoNotificationsAskForTests = nil
                if let was { UserDefaults.standard.set(was, forKey: ApprovalConfirm.modeKey) } else { UserDefaults.standard.removeObject(forKey: ApprovalConfirm.modeKey) }
                if let failure { throw failure }
            }
        }

        @Test func aNotificationThatNamesTheBackupAddressFindsItsGateway() async throws {
            let home = "https://home.example.com:8443", two = try saved("two", backup: home)
            try await onDemo([try saved("one"), two]) { m, _, handed in
                m.route(from: notification(["gateway": try GatewayURL.normalize(home).description]), action: nil)
                #expect(m.routeWaits && m.strayChat == nil)
                await m.routing?.value
                #expect(!m.routeWaits, "it waits forever")
                #expect(handed.ids == [two.id])
            }
        }

        /// The same address written another way: a slash at the end, the host in capitals. Its own or the backup one.
        @Test func anAddressWrittenAnotherWayFindsItsGateway() async throws {
            let two = try saved("two", backup: "https://home.example.com:8443")
            for named in ["https://two.example.com/", "https://TWO.example.com", "https://Home.example.com:8443/"] {
                try await onDemo([try saved("one"), two]) { m, _, handed in
                    m.route(from: notification(["gateway": named]), action: nil)
                    #expect(m.routeWaits && m.strayChat == nil, "\(named)")
                    await m.routing?.value
                    #expect(handed.ids == [two.id], "\(named)")
                }
            }
        }

        /// One gateway's own address goes before another's backup address.
        @Test func anAddressOfItsOwnGoesBeforeABackupAddress() async throws {
            let two = try saved("two"), one = try saved("one", backup: two.gateway.description)
            try await onDemo([one, two]) { m, _, handed in
                m.route(from: notification(["gateway": two.gateway.description]), action: nil)
                await m.routing?.value
                #expect(handed.ids == [two.id] && !m.routeWaits)
            }
        }

        /// The gateway in use is asked, as before: it can be the right one, saved under another address.
        @Test func withNoMatchTheGatewayInUseIsAskedAndOpensItsChat() async throws {
            try await onDemo([try saved("one")]) { m, rt, handed in
                m.route(from: notification(["gateway": elsewhere]), action: nil)
                #expect(!m.routeWaits && m.strayChat == chat)
                #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
                let c = try await rt.openChat(storedID: chat, title: nil, profile: "default")
                await c.awaitResume()
                #expect(c.resumeError == nil && c.openFailure == nil)
                #expect(handed.ids.isEmpty && m.isInDemo)
            }
        }

        /// The gateway answers that it has no such chat. The words are only for a chat such a notification asked for.
        @Test func aChatTheGatewayInUseDoesNotHaveHasWordsOfItsOwn() async throws {
            try await onDemo([try saved("one")]) { m, rt, _ in
                m.route(from: notification(["session_id": nowhere, "gateway": elsewhere]), action: nil)
                #expect(m.strayChat == nowhere)
                await m.routing?.value
                let c = try await rt.openChat(storedID: nowhere, title: nil, profile: "default")
                await c.awaitResume()
                let why = try #require(c.resumeError)
                #expect(c.openFailure == .noSuchChat, "\(why)")
                let words = ChatNotOpened(why: why, failure: c.openFailure, gateway: "Studio", stray: m.strayChat == nowhere)
                #expect(words.title == "This chat isn't on Studio")
                #expect(words.detail == "The notification may be from a gateway that isn't saved on this device, or that has a different address here.")
                // The banner that the gateway no longer has the chat isn't beside them. Any other one is.
                #expect(c.banner == ChatSession.goneBanner && !words.allows(banner: ChatSession.goneBanner) && words.allows(banner: "Not sent"))
                // Asked for again from the app, or by a notification of a gateway that is saved: as before.
                m.openStoredChat(id: nowhere, profile: nil)
                #expect(m.strayChat == nil)
                m.route(from: notification(["session_id": nowhere, "connection_id": GatewayConnection.demoID.uuidString]), action: nil)
                #expect(m.strayChat == nil)
                let plain = ChatNotOpened(why: why, failure: c.openFailure, gateway: "Studio", stray: false)
                #expect(plain.title == "Could not open chat" && plain.detail == why && plain.allows(banner: ChatSession.goneBanner))
                // Any other reason, a stray notification or not.
                let other = ChatNotOpened(why: "Why", failure: nil, gateway: "Studio", stray: true)
                #expect(other.title == "Could not open chat" && other.detail == "Why")
            }
        }

        /// The words go with the notification's own try. Once the chat came up here, one opened from the list that fails later
        /// reads as any other does. Another chat coming up says nothing about this one.
        @Test func onceTheChatCameUpItIsNoStrayAnyMore() async throws {
            try await onDemo([try saved("one")]) { m, _, _ in
                m.route(from: notification(["gateway": elsewhere]), action: nil)
                #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat && m.strayChat == chat)
                m.chatCameUp(nowhere)
                m.chatCameUp(nil)
                #expect(m.strayChat == chat)
                m.chatCameUp(chat)
                #expect(m.strayChat == nil)
            }
        }

        /// Nor once another gateway is in use, unless the request still waits to be taken there.
        @Test func onAnotherGatewayItIsNoStrayUnlessItStillWaits() async throws {
            for taken in [true, false] {
                try await onDemo([try saved("one")]) { m, _, _ in
                    m.route(from: notification(["session_id": nowhere, "gateway": elsewhere]), action: nil)
                    await m.routing?.value
                    if taken { #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == nowhere) }
                    #expect(m.strayChat == nowhere)
                    await m.endDemo()
                    try #require(m.runtime == nil)
                    #expect(m.strayChat == (taken ? nil : nowhere), "taken \(taken)")
                }
            }
        }

        /// A notification that names no gateway, or only the address of the machine it was sent from. With just one saved it's from
        /// that one as far as anyone can tell, so the words stay as they were.
        @Test func aNotificationThatNamesNoGatewayMayBeFromAnotherOnlyWithTwoSaved() async throws {
            let one = try saved("one"), two = try saved("two")
            for address in [nil, "", " ", "http://127.0.0.1:9119", "http://localhost:9119", "http://[::1]:9119"] {
                for gateways in [[one], [one, two]] {
                    try await onDemo(gateways) { m, _, _ in
                        var about = ["session_id": nowhere]
                        about["gateway"] = address
                        m.route(from: notification(about), action: nil)
                        #expect(m.pendingRoute?.storedSessionID == nowhere)
                        #expect(m.strayChat == (gateways.count == 1 ? nil : nowhere), "\(address ?? "none named"), \(gateways.count) saved")
                    }
                }
            }
        }

        /// Saved under such an address, as on the machine itself, a gateway is found by it.
        @Test func aGatewaySavedUnderTheMachinesOwnAddressIsFoundByIt() async throws {
            let here = GatewayConnection(name: "here", gateway: try GatewayURL.normalize("http://127.0.0.1:9119"), authMode: .sessionToken)
            try await onDemo([try saved("one"), here]) { m, _, handed in
                m.route(from: notification(["gateway": here.gateway.description]), action: nil)
                #expect(m.routeWaits && m.strayChat == nil)
                await m.routing?.value
                #expect(handed.ids == [here.id] && !m.routeWaits, "it waits forever")
            }
        }

        /// `openChat` gives a chat here all the same, since it attaches behind it. Nothing goes out, and the approval that waits
        /// in another chat of this gateway isn't answered in its place.
        @Test func nothingIsSentOrAnsweredOnAGatewayThatDoesNotHaveTheChat() async throws {
            for action in [LocalNotifier.replyAction, LocalNotifier.approveOnceAction, LocalNotifier.denyAction] {
                try await onDemo([try saved("one")]) { m, rt, _ in
                    let answers = Answers()
                    let here = try await rt.openChat(storedID: chat, title: nil, profile: "default", waitForResume: true)
                    let asked = ServerRequest(id: "req-1", method: "approval",
                                              params: .object(["session_id": .string(here.runtimeID), "request_id": "ap-1",
                                                               "command": "rm -rf /tmp/cache", "description": "Clear the cache"]))
                    Task { answers.given.append(await here.answer(serverRequest: asked)?["choice"]?.stringValue ?? "nothing") }
                    try #require(await until { here.cards.count == 1 })
                    let rows = here.items.count
                    m.selectedTab = .dashboard
                    m.route(from: notification(["session_id": nowhere, "profile": "default", "gateway": elsewhere, "request_id": "ap-1"]),
                            action: action, replyText: action == LocalNotifier.replyAction ? "Yes, go ahead" : nil)
                    await m.routing?.value
                    #expect(m.pendingRoute?.storedSessionID == nowhere, "nothing says that it didn't go, \(action)")
                    let stray = try #require(rt.chatForStored(nowhere), "openChat gave no chat, \(action)")
                    #expect(stray.openFailure == .noSuchChat && stray.runtimeID.isEmpty)
                    #expect(stray.items.isEmpty && !stray.isRunning && stray.queue.isEmpty, "something was sent, \(action)")
                    #expect(answers.given.isEmpty && here.cards.count == 1 && here.items.count == rows, "answered in another chat, \(action)")
                    #expect(m.strayChat == nowhere)
                }
            }
        }
    }
}
