import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Vory
@testable import VoryCore

/// Deleting a bot: which can go, which bot the app goes to, and what changes once the gateway has answered. The
/// gateway's answers are made in process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct BotDeleteTests {
    final class Gateway: URLProtocol {
        /// What becomes of a delete: done and answered; refused, in the answer or as an error; done with the answer lost, or
        /// with an error of the gateway's own; not done, with no answer or with such an error.
        enum Delete { case done, refused, refusedAsError, answerLost, doneWithError, dropped, failed }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var delete = Delete.done
        nonisolated(unsafe) private static var listAnswersAfter = true
        nonisolated(unsafe) private static var bots: [String] = []
        nonisolated(unsafe) private static var deletes: [String] = []
        nonisolated(unsafe) private static var reads = 0
        /// `listAnswersAfter`: whether the list can still be read once a delete was asked for.
        static func start(_ names: [String], delete what: Delete, listAnswersAfter answers: Bool) {
            lock.withLock { bots = names; delete = what; listAnswersAfter = answers; deletes = []; reads = 0 }
        }
        static var asked: [String] { lock.withLock { deletes } }
        /// The gateway's bots from now on, as changed on another device.
        static func has(_ names: [String]) { lock.withLock { bots = names } }
        /// How often the list was asked for after the first delete.
        static var readsAfter: Int { lock.withLock { reads } }

        /// DELETE /api/profiles/{name} takes the bot off the list, or doesn't (`Delete`); the list is what is left. Nil: no answer.
        private static func answer(_ method: String, _ path: String) -> (status: Int, body: String)? {
            lock.withLock {
                if method == "DELETE" {
                    let name = String(path.split(separator: "/").last ?? "")
                    deletes.append(name)
                    if [.done, .answerLost, .doneWithError].contains(delete) { bots.removeAll { $0 == name } }
                    switch delete {
                    case .done: return (200, #"{"ok":true}"#)
                    case .refused: return (200, #"{"ok":false,"error":"the folder is in use"}"#)
                    case .refusedAsError: return (409, #"{"detail":"the folder is in use"}"#)
                    case .doneWithError, .failed: return (500, #"{"detail":"settlement pending"}"#)
                    case .answerLost, .dropped: return nil
                    }
                }
                // As for one bot's chats: the rows don't say whose they are.
                if path == "/api/sessions" { return (200, #"{"sessions":[{"id":"s1"}]}"#) }
                guard path == "/api/profiles" else { return (200, "{}") }
                if !deletes.isEmpty {
                    reads += 1
                    if !listAnswersAfter { return nil }
                }
                return (200, #"{"profiles":["# + bots.map { #"{"name":"\#($0)","is_default":\#($0 == "default")}"# }.joined(separator: ",") + "]}")
            }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            guard let answer = Self.answer(request.httpMethod ?? "GET", url.path) else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let r = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// Each test's own defaults, taken away at its end.
    private let domain = "dev.vory.tests.botdelete." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A runtime on "coder", with the bots "archivist", "coder" and "default", and a chat of each but the last.
    private func runtime(delete: Gateway.Delete = .done, listAnswersAfter: Bool = true) async -> GatewayRuntime {
        Gateway.start(["archivist", "coder", "default"], delete: delete, listAnswersAfter: listAnswersAfter)
        let rt = runtime(of: GatewayConnection.demoID)
        await rt.loadProfiles()
        rt.registry.add(ChatSession(runtime: rt, storedID: "chat-archivist", title: nil, profile: "archivist"))
        rt.registry.add(ChatSession(runtime: rt, storedID: "chat-coder", title: nil, profile: "coder"))
        return rt
    }
    /// One of this saved gateway, which hasn't read its bots yet. It keeps nothing, like the demo's.
    private func runtime(of gateway: UUID) -> GatewayRuntime {
        var connection = GatewayConnection.demo
        connection.id = gateway
        connection.lastProfile = "coder"
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }, isInProcess: true))
        rt.socketEnabled = false
        return rt
    }

    @Test func theDefaultBotAndTheDemosBotsStay() {
        #expect(BotDelete.canDelete(ProfileInfo(name: "coder"), isEphemeral: false))
        #expect(!BotDelete.canDelete(ProfileInfo(name: "coder"), isEphemeral: true))
        #expect(!BotDelete.canDelete(ProfileInfo(name: "main", isDefault: true), isEphemeral: false))
        // A gateway that doesn't say which is the default still has it under this name.
        #expect(!BotDelete.canDelete(ProfileInfo(name: "default"), isEphemeral: false))
    }

    @Test func theNextBotIsTheOneSetAsDefaultThenTheGatewaysThenTheFirst() {
        let bots = [ProfileInfo(name: "archivist"), ProfileInfo(name: "coder"), ProfileInfo(name: "default", isDefault: true), ProfileInfo(name: "writer")]
        #expect(BotDelete.next(after: "coder", defaultBot: "writer", bots: bots) == "writer")
        #expect(BotDelete.next(after: "coder", defaultBot: nil, bots: bots) == "default")
        // The one set as default is the one that went.
        #expect(BotDelete.next(after: "writer", defaultBot: "writer", bots: bots) == "default")
        #expect(BotDelete.next(after: "coder", defaultBot: nil, bots: [ProfileInfo(name: "coder"), ProfileInfo(name: "writer")]) == "writer")
        #expect(BotDelete.next(after: "coder", defaultBot: nil, bots: [ProfileInfo(name: "coder")]) == nil)
    }

    @Test func deletingTheCurrentBotMovesToTheDefaultAndClosesItsChats() async throws {
        defer { clear() }
        let rt = await runtime()
        #expect(rt.selectedProfile == "coder")
        #expect(try await BotDelete.delete("coder", runtime: rt, inUse: rt))
        #expect(Gateway.asked == ["coder"])
        expectCoderGone(rt)
    }

    /// Everything that follows a delete.
    private func expectCoderGone(_ rt: GatewayRuntime, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(rt.selectedProfile == "default", sourceLocation: sourceLocation)
        #expect(rt.profiles.map(\.name) == ["archivist", "default"], sourceLocation: sourceLocation)
        #expect(rt.chats.map(\.storedID) == ["chat-archivist"], sourceLocation: sourceLocation)
    }
    /// Nothing has changed.
    private func expectCoderThere(_ rt: GatewayRuntime, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(rt.selectedProfile == "coder", sourceLocation: sourceLocation)
        #expect(rt.profiles.map(\.name) == ["archivist", "coder", "default"], sourceLocation: sourceLocation)
        #expect(rt.chats.map(\.storedID) == ["chat-archivist", "chat-coder"], sourceLocation: sourceLocation)
    }
    /// What a delete of "coder" that fails says; nil when it went through.
    private func words(_ rt: GatewayRuntime) async -> String? {
        do { try await BotDelete.delete("coder", runtime: rt, inUse: rt); return nil } catch { return BotDelete.failure("Coder", error) }
    }

    @Test func deletingAnotherBotLeavesTheCurrentOneAlone() async throws {
        defer { clear() }
        let rt = await runtime()
        try await BotDelete.delete("archivist", runtime: rt, inUse: rt)
        #expect(Gateway.asked == ["archivist"])
        #expect(rt.selectedProfile == "coder")
        #expect(rt.chats.map(\.storedID) == ["chat-coder"])
    }

    /// The gateway's own words, and no second look at its bots.
    @Test func aRefusedDeleteSaysWhyAndChangesNothing() async {
        defer { clear() }
        for (refusal, says) in [(Gateway.Delete.refused, "the folder is in use"), (.refusedAsError, "the folder is in use (HTTP 409)")] {
            let rt = await runtime(delete: refusal)
            #expect(await words(rt) == "Could not delete Coder: \(says)")
            #expect(Gateway.asked == ["coder"])
            #expect(Gateway.readsAfter == 0)
            expectCoderThere(rt)
        }
    }

    /// The answer got lost, or came as an error of the gateway's own: its bots say that the delete went through.
    @Test func aDeleteWithoutItsAnswerIsDoneWhenTheBotIsGone() async {
        defer { clear() }
        for lost in [Gateway.Delete.answerLost, .doneWithError] {
            let rt = await runtime(delete: lost)
            #expect(await words(rt) == nil)
            #expect(Gateway.asked == ["coder"])
            expectCoderGone(rt)
        }
    }

    /// The gateway can still be at it, so it isn't called a failure.
    @Test func aDeleteWithoutAnAnswerMayStillGoThroughWhileTheBotIsThere() async {
        defer { clear() }
        let rt = await runtime(delete: .dropped)
        #expect(await words(rt) == "The gateway didn't answer in time, and Coder is still there. The delete may still finish. Check Bots again in a minute.")
        #expect(Gateway.readsAfter == 1)
        expectCoderThere(rt)
    }

    @Test func anErrorOfTheGatewaysIsItsWordsWhileTheBotIsThere() async {
        defer { clear() }
        let rt = await runtime(delete: .failed)
        #expect(await words(rt) == "Could not delete Coder: settlement pending (HTTP 500)")
        #expect(Gateway.readsAfter == 1)
        expectCoderThere(rt)
    }

    @Test func aDeleteNobodyCanSayAnythingAboutIsNotCalledAFailure() async {
        defer { clear() }
        for lost in [Gateway.Delete.answerLost, .dropped] {
            let rt = await runtime(delete: lost, listAnswersAfter: false)
            #expect(await words(rt) == "The gateway didn't answer. Check Bots before you try again.")
            expectCoderThere(rt)
        }
    }

    @Test func aDeletedBotIsOffTheListWhenItCantBeReadAgain() async {
        defer { clear() }
        let rt = await runtime(listAnswersAfter: false)
        #expect(await words(rt) == nil)
        #expect(Gateway.readsAfter == 1)
        expectCoderGone(rt)
    }

    @Test func aBotWhoseDeleteIsOnItsWayIsNotDeletedAgain() async throws {
        defer { clear() }
        let rt = await runtime(), id = rt.connection.id
        #expect(BotDeletes.shared.start("coder", on: id))
        defer { BotDeletes.shared.end("coder", on: id) }
        #expect(try await !BotDelete.delete("coder", runtime: rt, inUse: rt))
        #expect(Gateway.asked.isEmpty)
        // Another gateway's bot of that name isn't held up, nor this one's other bots.
        #expect(!BotDeletes.shared.contains("coder", on: UUID()))
        #expect(try await BotDelete.delete("archivist", runtime: rt, inUse: rt))
        #expect(!BotDeletes.shared.contains("archivist", on: id))
        BotDeletes.shared.end("coder", on: id)
        #expect(try await BotDelete.delete("coder", runtime: rt, inUse: rt))
        #expect(Gateway.asked == ["archivist", "coder"])
        #expect(!BotDeletes.shared.contains("coder", on: id))
    }

    /// Asked on a gateway, answered once Vory is on another, which has a bot of that name: the page goes when its own gateway
    /// is back and has said which bots it has.
    @Test func aPageGoesOnceItsOwnGatewayIsBack() async throws {
        defer { clear() }
        Gateway.start(["coder", "default"], delete: .done, listAnswersAfter: true)
        let first = UUID(), asked = runtime(of: first), other = runtime(of: UUID())
        await asked.loadProfiles()
        await other.loadProfiles()
        let page = await BotDeletes.shared.page(of: "coder", on: asked)
        #expect(!BotDeletes.shared.isGone(page, inUse: asked))
        #expect(try await BotDelete.delete("coder", runtime: asked, inUse: asked))
        #expect(!BotDeletes.shared.isGone(page, inUse: other))
        #expect(!BotDeletes.shared.isGone(page, inUse: nil))
        let back = runtime(of: first)
        #expect(!BotDeletes.shared.isGone(page, inUse: back), "before its list is read")
        await back.loadProfiles()
        #expect(BotDeletes.shared.isGone(page, inUse: back))
    }

    /// Back on the gateway before the answer came, with a list that still has the bot, and that list can't be read again: the
    /// bot is off it all the same, and the app is on another one.
    @Test func aBotDeletedWhileItsGatewayWasLeftIsOffTheListInUse() async throws {
        defer { clear() }
        Gateway.start(["archivist", "coder", "default"], delete: .done, listAnswersAfter: false)
        let first = UUID(), sender = runtime(of: first), back = runtime(of: first)
        await sender.loadProfiles()
        await back.loadProfiles()
        #expect(back.selectedProfile == "coder" && back.profiles.count == 3)
        #expect(try await BotDelete.delete("coder", runtime: sender, inUse: sender))
        let again = try #require(BotDelete.needsList(back, after: sender, on: first))
        BotDelete.takeOff("coder", from: again)
        await again.loadProfiles()
        #expect(Gateway.readsAfter == 2)
        #expect(back.selectedProfile == "default")
        #expect(back.profiles.map(\.name) == ["archivist", "default"])
    }

    /// Back on the gateway before the answer came: the list read then still had the bot, so it is read again.
    @Test func aListReadWhileTheDeleteWasOnItsWayIsReadAgain() async {
        defer { clear() }
        Gateway.start(["default"], delete: .done, listAnswersAfter: true)
        let first = UUID(), sender = runtime(of: first), back = runtime(of: first)
        #expect(BotDelete.needsList(back, after: sender, on: first) === back)
        // The delete reads its own list itself, and another gateway's has nothing to do with it.
        #expect(BotDelete.needsList(sender, after: sender, on: first) == nil)
        #expect(BotDelete.needsList(runtime(of: UUID()), after: sender, on: first) == nil)
        #expect(BotDelete.needsList(nil, after: sender, on: first) == nil)
    }

    @Test func aPageStaysWhenAnotherGatewaysBotOfThatNameGoes() async throws {
        defer { clear() }
        Gateway.start(["coder", "default"], delete: .done, listAnswersAfter: true)
        let here = runtime(of: UUID()), there = runtime(of: UUID())
        await here.loadProfiles()
        await there.loadProfiles()
        let page = await BotDeletes.shared.page(of: "coder", on: here), theirs = await BotDeletes.shared.page(of: "coder", on: there)
        #expect(try await BotDelete.delete("coder", runtime: there, inUse: there))
        #expect(BotDeletes.shared.isGone(theirs, inUse: there))
        #expect(!BotDeletes.shared.isGone(page, inUse: there))
        #expect(!BotDeletes.shared.isGone(page, inUse: here))
    }

    /// The Duo takes a tab's page down while another tab is in front.
    @Test func aPageThatWasAwayGoesAsItComesUpAgain() async throws {
        defer { clear() }
        Gateway.start(["coder", "default"], delete: .done, listAnswersAfter: true)
        let rt = runtime(of: UUID())
        await rt.loadProfiles()
        #expect(try await BotDelete.delete("coder", runtime: rt, inUse: rt))
        let page = await BotDeletes.shared.page(of: "coder", on: rt)
        #expect(BotDeletes.shared.isGone(page, inUse: rt))
    }

    /// A new bot of that name, or another one renamed to it, also on another device, where the list here can't know yet.
    @Test func aBotOfThatNameMadeAgainKeepsItsPages() async throws {
        defer { clear() }
        Gateway.start(["coder", "default", "writer"], delete: .done, listAnswersAfter: true)
        let rt = runtime(of: UUID())
        await rt.loadProfiles()
        #expect(try await BotDelete.delete("coder", runtime: rt, inUse: rt))
        Gateway.has(["coder", "default", "writer"])
        let made = await BotDeletes.shared.page(of: "coder", on: rt)
        #expect(!BotDeletes.shared.isGone(made, inUse: rt))

        #expect(try await BotDelete.delete("coder", runtime: rt, inUse: rt))
        #expect(BotDeletes.shared.isGone(made, inUse: rt))
        // "writer" was renamed.
        Gateway.has(["coder", "default"])
        let renamed = await BotDeletes.shared.page(of: "coder", on: rt)
        #expect(!BotDeletes.shared.isGone(renamed, inUse: rt))
    }

    /// Home's recent chats name their bot under "This bot" too: the page opened from a row goes by it.
    @Test func homesChatsSayWhoseTheyAre() async throws {
        defer { clear() }
        let rt = await runtime()
        #expect(try await DashboardView.chats(rt, allBots: false).map(\.profile) == ["coder"])
        #expect(try await Set(DashboardView.chats(rt, allBots: true).map(\.profile)) == ["archivist", "coder", "default"])
    }

    /// What Bots reads beside the bots, when the gateway is left at each of the waits: nothing that comes later is shown.
    @Test func botsKeepsNothingOfAGatewayThatWasLeft() async {
        for waits in 0...3 {
            var left = waits, shown: [String] = []
            await BotsView.read(canRename: { true }, call: { method, _ in
                method == "groups.list" ? ["rooms": [["room_id": "r1", "name": "Standup", "members": [], "updated_at": 1]]] : ["driver": true]
            }, inUse: { left -= 1; return left >= 0 }) { part in
                switch part {
                case .canRename: shown.append("rename")
                case .groups(let r, let driver): shown.append("groups \(r.count), driver \(driver == true)")
                case .error: shown.append("error")
                }
            }
            #expect(shown == Array(["rename", "groups 1, driver true", "error"].prefix(waits == 3 ? 3 : min(waits, 1))), "left after \(waits)")
        }
        // An error that comes late isn't shown either.
        var shown = 0, asked = 0
        await BotsView.read(canRename: { true }, call: { method, _ in
            if method == "groups.list" { throw URLError(.timedOut) }
            return ["driver": true]
        }, inUse: { asked += 1; return asked < 3 }) { _ in shown += 1 }
        #expect(asked == 3 && shown == 1)
    }

    /// New Chat put a chat of its own into the page of another bot's, and that one couldn't be opened again: the page is New
    /// Chat's bot's, whatever its route says.
    @Test func aPageWhereNewChatFailedStaysWhenTheBotBeforeGoes() async throws {
        #expect(try await isLeft(pageOf: "coder", withNewChatOf: "archivist"), "closed for the bot of the chat before")
    }
    @Test func aPageWhereNewChatFailedGoesWithNewChatsBot() async throws {
        #expect(try await !isLeft(pageOf: "archivist", withNewChatOf: "coder"), "still there without its bot")
    }
    /// A bot that isn't known is none that was deleted.
    @Test func aPageWhereNewChatFailedStaysWhenItsBotIsNotKnown() async throws {
        #expect(try await isLeft(pageOf: "coder", withNewChatOf: nil), "closed for the bot of the chat before")
    }
    /// It failed on the gateway before, in a page whose route names no bot. The one in use has a bot of that name too.
    @Test func aPageWhereNewChatFailedStaysWhenAnotherGatewaysBotOfThatNameGoes() async throws {
        defer { clear() }
        let before = runtime(of: UUID()), now = await runtime(), model = AppModel(), start = ChatStart(on: before)
        model.useForTests(before)
        let route = ChatRoute(storedID: "chat-link", title: nil)
        model.chatPath.append(route)
        before.selectedProfile = "coder"
        start.put(ChatSession(runtime: before, storedID: "chat-new", title: nil))
        model.chatFailed(route, inChats: true, isNewChats: start.isNewChats, bot: start.bot(on: before.connection.id))
        try #require(model.showsChat(of: "coder", connectionID: before.connection.id, path: model.chatPath), "the page isn't New Chat's bot's")
        model.useForTests(now)
        try #require(await words(now) == nil, "the delete didn't go through")
        #expect(model.chatPath.count == 1, "closed for another gateway's bot")
    }

    /// Whether the page in the Chats path is still there once "coder" is deleted. It came up for a chat of `first`, and New Chat
    /// made one in it with `new`, the current bot then: no bot is named for such a chat. Nil: the page doesn't know that bot.
    private func isLeft(pageOf first: String, withNewChatOf new: String?) async throws -> Bool {
        defer { clear() }
        let rt = await runtime(), model = AppModel(), start = ChatStart(on: rt)
        model.useForTests(rt)
        let route = ChatRoute(storedID: "chat-\(first)", title: nil, profile: first)
        model.chatPath.append(route)
        rt.selectedProfile = new ?? first
        start.put(ChatSession(runtime: rt, storedID: "chat-new", title: nil))
        model.chatFailed(route, inChats: true, isNewChats: start.isNewChats, bot: new == nil ? nil : start.bot(on: rt.connection.id))
        try #require(model.chatPath.count == 1)
        try #require(await words(rt) == nil, "the delete didn't go through")
        return !model.chatPath.isEmpty
    }

    /// The chat open on Chats goes back to the list when its bot is deleted; another bot's stays, and so does one of another
    /// gateway's bot of that name.
    @Test func onlyTheDeletedBotsOpenChatIsClosed() async {
        defer { clear() }
        for (bot, goes) in [("coder", true), ("archivist", false)] {
            let rt = await runtime()
            let model = AppModel(), chat = rt.registry.byStored("chat-\(bot)")
            let route = ChatRoute(storedID: "chat-\(bot)", title: nil, profile: bot)
            model.chatPath.append(route)
            if let chat { model.chatAppeared(chat, page: UUID(), chatsRoute: route) }
            #expect(model.showsChat(of: bot, connectionID: rt.connection.id, path: model.chatPath))
            NotificationCenter.default.post(name: .hermesBotDeleted, object: nil, userInfo: ["name": bot, "connectionID": UUID()])
            #expect(model.chatPath.count == 1)
            #expect(await words(rt) == nil)
            #expect(model.chatPath.isEmpty == goes)
        }
    }

    #if os(iOS)
    /// `/new` on Home, twice with one bot, over another bot's chat: both go when their bot is deleted. Exactly those two go, and
    /// the other bot's page, the same one, is in front again.
    @Test func bothChatsOfTheDeletedBotGoAndTheOneUnderThemStays() async throws {
        try await onHome(["archivist", "coder", "coder"]) { home in
            let before = home.nav.viewControllers
            #expect(try await BotDelete.delete("coder", runtime: home.rt, inUse: home.rt))
            try await home.until("both pages gone") { home.nav.viewControllers.count <= 2 && home.nav.transitionCoordinator == nil }
            // A page too many would go by now.
            try await Task.sleep(for: .seconds(1))
            let left = home.nav.viewControllers
            #expect(left == Array(before.prefix(2)), "not just the two pages went: \(left.count) are left")
            #expect(home.stack.path.count == 1)
            #expect(home.rt.chats.map(\.profileName) == ["archivist"])
        }
    }

    /// Another bot's chat over the deleted one's: it stays, the same page, in front. Back from it leads Home, not to the deleted
    /// bot's chat, which isn't opened again. With a third chat, of the deleted bot, over it: that one goes, and the rest is the
    /// same.
    @Test(arguments: [["coder", "archivist"], ["coder", "archivist", "coder"]])
    func anotherBotsChatOverTheDeletedOnesStaysAndBackLeadsHome(bots: [String]) async throws {
        try await onHome(bots) { home in
            let before = home.nav.viewControllers, made = home.wire.made
            #expect(try await BotDelete.delete("coder", runtime: home.rt, inUse: home.rt))
            if bots.count == 3 {
                try await home.until("the page on top gone") { home.nav.viewControllers.count <= 3 && home.nav.transitionCoordinator == nil }
            }
            // A page too many would go by now.
            try await Task.sleep(for: .seconds(1))
            #expect(home.nav.viewControllers.last === before[2], "the other bot's page isn't the one in front")
            #expect(home.nav.viewControllers.count == 3 && home.stack.path.count == 2)
            #expect(home.rt.chats.map(\.profileName) == ["archivist"])

            home.nav.popViewController(animated: true)
            try await home.until("Home") { home.nav.viewControllers.count == 1 && home.nav.transitionCoordinator == nil }
            // A chat made or opened by the page Back led to would be there by now.
            try await Task.sleep(for: .seconds(1))
            #expect(home.nav.viewControllers == Array(before.prefix(1)) && home.stack.path.isEmpty)
            #expect(!home.rt.chats.contains { $0.profileName == "coder" }, "the deleted bot has a chat again")
            #expect(home.wire.made == made && home.wire.sends.isEmpty, "a chat was made or written to on the way back")
        }
    }

    /// What went wrong on a gateway stands over its list, and goes with it: the next one isn't connected, so no answer takes the line away.
    @Test func theLastGatewaysErrorGoesWithIt() async throws {
        defer { clear() }
        try await SharedSessionGate.run {
            let wire = CountingGateway("home"), rt = try await runtime(over: wire), next = runtime(of: UUID()), model = AppModel()
            model.useForTests(rt)
            model.selectedTab = .bots
            wire.refuseOnce("groups.capabilities")
            var failure: (any Error)?
            do {
                try await inWindow(BotsView().environment(model)) { nav in
                    @MainActor func list(in view: UIView) -> UICollectionView? {
                        if let found = view as? UICollectionView { return found }
                        for one in view.subviews { if let found = list(in: one) { return found } }
                        return nil
                    }
                    @MainActor func rows() -> Int {
                        guard let found = list(in: nav.view) else { return -1 }
                        return (0..<found.numberOfSections).reduce(0) { $0 + found.numberOfItems(inSection: $1) }
                    }
                    @MainActor func until(_ what: String, _ there: () -> Bool) async throws {
                        for _ in 0..<200 where !there() { try await Task.sleep(for: .milliseconds(50)) }
                        try #require(there(), "NOT TESTED: never came: \(what); \(rows()) rows, asked \(wire.methods)")
                    }
                    try await until("three bots and the line") { rows() == 4 }
                    // Two bots there, so that its list is told apart.
                    Gateway.has(["coder", "default"])
                    // As its start does it. Without that its list knows no bots.
                    next.botsKept.attach(next)
                    await next.loadProfiles()
                    try #require(next.profiles.count == 2 && !next.socketState.isOpen, "NOT TESTED: the next gateway isn't as it should be")
                    model.useForTests(next)
                    try await until("the next one's list") { rows() < 4 }
                    try await Task.sleep(for: .milliseconds(300))
                    #expect(rows() == 2, "the last one's line is over it")
                }
            } catch { failure = error }
            await rt.stop()
            if let failure { throw failure }
        }
    }

    /// Home's stack in a window, with what's needed to look at it.
    @MainActor private struct Home {
        let nav: UINavigationController
        let stack: HomeStack
        let rt: GatewayRuntime
        let wire: CountingGateway
        func until(_ what: String, _ there: () -> Bool) async throws {
            for _ in 0..<200 where !there() { try await Task.sleep(for: .milliseconds(50)) }
            let seen = "pages \(nav.viewControllers.count), on the path \(stack.path.count), chats \(rt.chats.map(\.profileName))"
            try #require(there(), "never came: \(what); \(seen)")
        }
    }

    /// Runs `body` with a new chat on Home's stack for each of `bots`, the last in front.
    private func onHome(_ bots: [String], _ body: (Home) async throws -> Void) async throws {
        defer { clear() }
        try await SharedSessionGate.run {
            let wire = CountingGateway("home"), rt = try await runtime(over: wire)
            let model = AppModel(), stack = HomeStack()
            model.useForTests(rt)
            model.selectedTab = .dashboard
            var failure: (any Error)?
            do {
                try await inWindow(HomeStackView(stack: stack).environment(model)) { nav in
                    let home = Home(nav: nav, stack: stack, rt: rt, wire: wire)
                    for (chats, bot) in zip(1..., bots) {
                        model.newChatRequest = .init(profile: bot)
                        try await home.until("chat \(chats), with \(bot)") {
                            nav.viewControllers.count == chats + 1 && nav.transitionCoordinator == nil && rt.chats.count == chats
                        }
                    }
                    #expect(rt.chats.map(\.profileName).sorted() == bots.sorted())
                    #expect(stack.path.count == bots.count)
                    // Each page has noted its bot by now.
                    try await Task.sleep(for: .milliseconds(500))
                    try await body(home)
                }
            } catch { failure = error }
            await rt.stop()
            if let failure { throw failure }
        }
    }

    /// The stack of a tab as Home has it, its path the test's to read.
    @MainActor @Observable final class HomeStack { var path = NavigationPath() }
    private struct HomeStackView: View {
        @Bindable var stack: HomeStack
        var body: some View { DuoTabNavigationStack(tab: .dashboard, path: $stack.path) { Text("Home") } }
    }

    /// A gateway with the bots "archivist", "coder" and "default", on which chats can be made: `wire` answers for them, and this
    /// suite's protocol for the rest.
    private func runtime(over wire: CountingGateway) async throws -> GatewayRuntime {
        Gateway.start(["archivist", "coder", "default"], delete: .done, listAnswersAfter: true)
        let connection = GatewayConnection(name: "home", gateway: try GatewayURL.normalize("https://home.example.test"), authMode: .sessionToken)
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { _, _ in wire.pipe() }, isInProcess: true))
        await rt.start()
        try #require(rt.socketState.isOpen && rt.profiles.count == 3, "the gateway inside the test isn't there")
        return rt
    }

    /// Shows `view` in a window an iPhone's size while `body` runs with its navigation stack.
    private func inWindow(_ view: some View, _ body: (UINavigationController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wasDuo = DuoState.shared.isDuo
        DuoState.shared.isDuo = false
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.isHidden = false
        func stack(in controller: UIViewController) -> UINavigationController? {
            if let nav = controller as? UINavigationController { return nav }
            for child in controller.children { if let nav = stack(in: child) { return nav } }
            return nil
        }
        for _ in 0..<100 where stack(in: host) == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await body(try #require(stack(in: host), "no navigation stack came up"))
    }
    #endif
}
