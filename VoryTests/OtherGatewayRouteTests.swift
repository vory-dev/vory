import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

extension DemoNoTraceTests {
    /// A chat asked for on another gateway than the one in use (#907): it waits for its own, and what the gateway before left
    /// on Chats doesn't stand in for it. The demo is the gateway in use here, since it runs inside the app; the saved ones
    /// are in memory, and past the demo the stand-in takes them, so nothing connects. Inside DemoNoTraceTests, whose tests
    /// run one at a time: the demo sets the app's own looks and list.
    @MainActor
    @Suite struct OtherGateway {
        private let chat = "20261014_093500_sprout"

        private func saved(_ name: String) throws -> GatewayConnection {
            GatewayConnection(name: name, gateway: try GatewayURL.normalize("https://\(name).example.com"), authMode: .sessionToken)
        }
        /// The models a test makes, each with these gateways saved, in a store that keeps nothing.
        @MainActor private final class Models {
            private(set) var made: [AppModel] = []
            func model(_ gateways: [GatewayConnection] = []) throws -> AppModel {
                let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.othergateway." + UUID().uuidString))
                let m = AppModel(store: ConnectionStore(defaults: defaults, connections: gateways, keepsNothing: true))
                made.append(m)
                return m
            }
        }
        /// `body` by itself, and then its end, however it came: what its notifications set off is over and no demo is left before
        /// the stand-in goes. Anything later would find none, and connect to a saved gateway for real. No message asks the
        /// system's notification question.
        private func alone(_ body: (Models) async throws -> Void) async throws {
            try await SharedSessionGate.run {
                let models = Models()
                AppModel.demoNotificationsAskForTests = {}
                AppModel.activateStandInForTests = nil
                var failure: Error?
                do { try await body(models) } catch { failure = error }
                AppModel.activateStandInForTests = { _ in }
                for m in models.made {
                    await m.routing?.value
                    await m.endDemo()
                }
                AppModel.activateStandInForTests = nil
                AppModel.demoNotificationsAskForTests = nil
                if let failure { throw failure }
            }
        }
        private func notification(_ about: [String: String]) -> [AnyHashable: Any] {
            ["hermes": about.merging(["session_id": chat]) { named, _ in named }]
        }
        private func path(of m: AppModel) -> Binding<NavigationPath> { Binding(get: { m.chatPath }, set: { m.chatPath = $0 }) }
        /// What the list does with a chat it takes.
        private func open(in m: AppModel, beside: Bool) -> Bool {
            guard let r = m.takeRoute(gatewayUp: true) else { return false }
            m.openInChats(ChatRoute(storedID: r.storedSessionID, profile: r.profile), path: path(of: m), beside: beside, coming: .stored(r.storedSessionID))
            return r.storedSessionID == chat
        }

        /// Named by its id here, or by its address alone.
        @Test func aNotificationForAnotherGatewayWaitsUntilItIsBroughtUp() async throws {
            try await alone { models in
                for byID in [true, false] {
                    let one = try saved("one"), two = try saved("two"), m = try models.model([one, two])
                    AppModel.activateStandInForTests = nil
                    await m.startDemo()
                    try #require(m.runtime?.connection.isDemo == true)
                    var handed: [UUID] = []
                    AppModel.activateStandInForTests = { handed.append($0.id) }
                    m.route(from: notification(byID ? ["connection_id": two.id.uuidString] : ["gateway": two.gateway.description]), action: nil)
                    #expect(m.takeRoute(gatewayUp: true) == nil, "taken on the gateway in use, by id \(byID)")
                    #expect(m.pendingRoute?.storedSessionID == chat && m.chatIsComing, "the request was lost, by id \(byID)")
                    #expect(handed.isEmpty)
                    await m.routing?.value
                    #expect(!m.routeWaits, "it waits forever, by id \(byID)")
                    #expect(handed == [two.id])
                    #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
                    #expect(m.takeRoute(gatewayUp: true) == nil)
                    #expect(!m.isInDemo && m.runtime == nil)
                }
            }
        }

        /// Its own gateway comes up: there is one to open the chat on, and it's the right one.
        @Test func theRequestIsTakenOnceItsGatewayIsInUse() async throws {
            try await alone { models in
                let m = try models.model()
                m.store.activeConnectionID = GatewayConnection.demoID
                m.route(from: notification(["connection_id": GatewayConnection.demoID.uuidString]), action: nil)
                #expect(m.routeWaits && m.runtime == nil)
                await m.routing?.value
                #expect(!m.routeWaits)
                #expect(m.runtime?.connection.isDemo == true)
                #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
            }
        }

        /// Another one is picked while the request's own is on its way (here the demo, once the stand-in has the request's): the
        /// chat isn't asked for there, and the reply isn't sent there. A later request stays.
        @Test func aRequestWhoseGatewayLostToAnotherOneGoes() async throws {
            let words = "Two bags then", later = "20261014_101500_fern"
            for (action, asksAgain) in [(nil, false), (LocalNotifier.replyAction, false), (nil, true)] as [(String?, Bool)] {
                try await alone { models in
                    let two = try saved("two"), m = try models.model([two])
                    await m.startDemo()
                    try #require(m.runtime?.connection.isDemo == true)
                    var handed: [UUID] = [], picked: Task<Void, Never>?
                    AppModel.activateStandInForTests = { c in
                        handed.append(c.id)
                        AppModel.activateStandInForTests = nil
                        // Up to its start, so that it's in use when the request's own try ends.
                        picked = Task.immediate { await m.startDemo() }
                        if asksAgain { m.openStoredChat(id: later, profile: nil) }
                    }
                    m.route(from: notification(["connection_id": two.id.uuidString]), action: action, replyText: action == nil ? nil : words)
                    #expect(m.routeWaits == (action == nil))
                    await m.routing?.value
                    await picked?.value
                    try #require(handed == [two.id] && m.runtime?.connection.isDemo == true, "no other gateway was in use")
                    #expect(!m.routeWaits)
                    #expect(m.pendingRoute?.storedSessionID == (asksAgain ? later : nil), "\(action ?? "tapped"), asked again \(asksAgain)")
                    let sent = m.runtime?.chatForStored(chat)?.items.contains { if case .user(let text, _) = $0.kind { return text == words }; return false }
                    #expect(sent != true, "the reply went to the gateway picked meanwhile")
                }
            }
        }

        /// The one in use, one that names no gateway, and one whose gateway was deleted on this device: nothing to wait for.
        @Test func aNotificationForTheGatewayInUseOrADeletedOneIsTakenAtOnce() async throws {
            try await alone { models in
                let m = try models.model([try saved("one")])
                await m.startDemo()
                try #require(m.runtime?.connection.isDemo == true)
                var handed: [UUID] = []
                AppModel.activateStandInForTests = { handed.append($0.id) }
                for about in [["connection_id": GatewayConnection.demoID.uuidString], [:],
                              ["connection_id": UUID().uuidString, "gateway": "https://deleted.example.com"]] {
                    m.route(from: notification(about), action: nil)
                    #expect(!m.routeWaits)
                    #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat, "\(about)")
                    await m.routing?.value
                }
                #expect(handed.isEmpty && m.isInDemo)
            }
        }

        /// A chat on its way when the gateway went: the same one asked for on the next opens there.
        @Test func aChatOnItsWayOnTheGatewayBeforeIsNotOnItsWayHere() async throws {
            try await alone { models in
                let m = try models.model()
                await m.startDemo()
                m.openStoredChat(id: chat, profile: nil)
                #expect(open(in: m, beside: false))
                #expect(m.comingChat == .stored(chat))
                AppModel.activateStandInForTests = { _ in }
                await m.endDemo()
                #expect(m.comingChat == nil)
                m.openStoredChat(id: chat, profile: nil)
                #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
            }
        }

        /// The chat open from the gateway before, its page still there or back in view after the switch: asked for here, it gets
        /// a page of its own, over that one or in its place.
        @Test func aChatOpenFromTheGatewayBeforeGetsAPageAnew() async throws {
            try await alone { models in
                for beside in [false, true] {
                    for backInView in [false, true] {
                        let m = try models.model(), asked = ChatRoute(storedID: chat), page = UUID()
                        AppModel.activateStandInForTests = nil
                        await m.startDemo()
                        let before = ChatSession(runtime: try #require(m.runtime), storedID: chat, title: nil)
                        m.chatPath.append(asked)
                        m.chatAppeared(before, page: page, chatsRoute: asked)
                        m.openStoredChat(id: chat, profile: nil)
                        #expect(m.takeRoute(gatewayUp: true) == nil, "open on this gateway")
                        AppModel.activateStandInForTests = { _ in }
                        await m.endDemo()
                        if backInView {
                            AppModel.activateStandInForTests = nil
                            await m.startDemo()
                            m.chatGone(before, page: page)
                            m.chatAppeared(before, page: page, chatsRoute: asked)
                        }
                        let was = m.chatPath
                        m.openStoredChat(id: chat, profile: nil)
                        #expect(open(in: m, beside: beside), "beside \(beside), back in view \(backInView)")
                        #expect(m.chatPath != was && m.chatPath.count == (beside ? 1 : 2), "beside \(beside), back in view \(backInView)")
                        #expect(m.comingChat == .stored(chat))
                        // On its way on this gateway: not opened twice.
                        m.openStoredChat(id: chat, profile: nil)
                        #expect(m.takeRoute(gatewayUp: true) == nil)
                        AppModel.activateStandInForTests = { _ in }
                        await m.endDemo()
                    }
                }
            }
        }

        /// A bot's delete answered once Vory has left its gateway: the chat still open from there is that bot's, and no other
        /// gateway's bot of that name.
        @Test func aChatOpenFromTheGatewayBeforeIsStillItsBots() async throws {
            try await alone { models in
                // One that couldn't open its chat, too: there the route has the bot.
                for opened in [true, false] {
                    let m = try models.model(), asked = ChatRoute(storedID: chat, title: nil, profile: opened ? nil : "gizmo")
                    AppModel.activateStandInForTests = nil
                    await m.startDemo()
                    let before = ChatSession(runtime: try #require(m.runtime), storedID: chat, title: nil, profile: "gizmo")
                    m.chatPath.append(asked)
                    if opened { m.chatAppeared(before, page: UUID(), chatsRoute: asked) } else { m.chatFailed(asked, inChats: true) }
                    AppModel.activateStandInForTests = { _ in }
                    await m.endDemo()
                    #expect(m.showsChat(of: "gizmo", connectionID: GatewayConnection.demoID, path: m.chatPath), "opened \(opened)")
                    #expect(!m.showsChat(of: "quill", connectionID: GatewayConnection.demoID, path: m.chatPath))
                    #expect(!m.showsChat(of: "gizmo", connectionID: UUID(), path: m.chatPath))
                }
            }
        }

        /// A page that couldn't open its chat on the gateway before tries again on this one, with no second page over it.
        @Test func aPageThatFailedOnTheGatewayBeforeTriesAgainHere() async throws {
            try await alone { models in
                for beside in [false, true] {
                    let m = try models.model()
                    AppModel.activateStandInForTests = nil
                    await m.startDemo()
                    m.openStoredChat(id: chat, profile: nil)
                    #expect(open(in: m, beside: beside))
                    m.chatFailed(ChatRoute(storedID: chat), inChats: true)
                    AppModel.activateStandInForTests = { _ in }
                    await m.endDemo()
                    m.openStoredChat(id: chat, profile: nil)
                    #expect(open(in: m, beside: beside))
                    #expect(m.openTries[chat] == 1 && m.chatPath.count == 1, "beside \(beside)")
                }
            }
        }

        /// One that names a bot doesn't: it's the other gateway's bot, and the page would ask for it here. A page anew asks for
        /// the chat as this request does, with none.
        @Test func aPageThatFailedWithABotOfTheGatewayBeforeGetsAPageAnew() async throws {
            try await alone { models in
                for beside in [false, true] {
                    let m = try models.model()
                    AppModel.activateStandInForTests = nil
                    await m.startDemo()
                    m.openStoredChat(id: chat, profile: "sprout")
                    #expect(open(in: m, beside: beside))
                    m.chatFailed(ChatRoute(storedID: chat, profile: "sprout"), inChats: true)
                    AppModel.activateStandInForTests = { _ in }
                    await m.endDemo()
                    let was = m.chatPath
                    m.openStoredChat(id: chat, profile: nil)
                    #expect(open(in: m, beside: beside))
                    #expect(m.openTries[chat] == nil, "it asks for the other gateway's bot, beside \(beside)")
                    #expect(m.chatPath != was && m.chatPath.count == (beside ? 1 : 2), "beside \(beside)")
                    #expect(m.comingChat == .stored(chat))
                }
            }
        }

        /// One that failed with no gateway up yet names a bot of the one that comes up, and tries again there.
        @Test func aPageThatFailedWithNoGatewayUpTriesAgainOnceOneIs() async throws {
            try await alone { models in
                for beside in [false, true] {
                    let m = try models.model()
                    AppModel.activateStandInForTests = nil
                    m.openStoredChat(id: chat, profile: "sprout")
                    #expect(open(in: m, beside: beside))
                    m.chatFailed(ChatRoute(storedID: chat, profile: "sprout"), inChats: true)
                    await m.startDemo()
                    try #require(m.runtime?.connection.isDemo == true)
                    m.openStoredChat(id: chat, profile: "sprout")
                    #expect(open(in: m, beside: beside))
                    #expect(m.openTries[chat] == 1 && m.chatPath.count == 1, "beside \(beside)")
                }
            }
        }
    }
}
