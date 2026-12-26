import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import UIKit
#endif

/// The bots' own stores, asked for the row of one chat (`GET /api/sessions/{id}`): a bot that has it answers with it, any other with
/// 404, as the gateway does.
final class BotRows: URLProtocol {
    /// `anothers404`: something in front of the gateway says that it doesn't know the address. `bare404`: the same without a word.
    enum Answers: Sendable { case asItIs, refused, noNetwork, anothers404, bare404 }
    final class Stores: @unchecked Sendable {
        let chat: String
        private let lock = NSLock()
        /// The bots that have it, and whether it's archived there.
        private let rows: [String: Bool]
        private var all: [String] = []
        private var waiting: [@Sendable () -> Void] = []
        private var holds = false
        private var how = Answers.asItIs
        init(_ chat: String, _ rows: [String: Bool]) { (self.chat, self.rows) = (chat, rows) }

        /// What was asked, in order: the method and the bot.
        var asked: [String] { lock.withLock { all } }
        func answers(_ how: Answers) { lock.withLock { self.how = how } }
        /// It's asked, and doesn't answer before `letOut`.
        func hold() { lock.withLock { holds = true } }
        func letOut() {
            let going = lock.withLock { let w = waiting; (waiting, holds) = ([], false); return w }
            for go in going { go() }
        }
        fileprivate func add(_ method: String, _ bot: String, _ go: @escaping @Sendable () -> Void) {
            let now = lock.withLock { all.append("\(method) \(bot)"); if holds { waiting.append(go) }; return !holds }
            if now { go() }
        }
        /// nil: there's no answer.
        fileprivate func answer(for bot: String) -> (status: Int, body: String)? {
            lock.withLock {
                switch how {
                case .noNetwork: return nil
                case .refused: return (500, #"{"detail": "no"}"#)
                case .anothers404: return (404, #"{"detail": "Not Found"}"#)
                case .bare404: return (404, "")
                case .asItIs:
                    if bot == "gone" { return (404, #"{"detail": "Profile 'gone' does not exist."}"#) }
                    guard let archived = rows[bot] else { return (404, #"{"detail": "Session not found"}"#) }
                    return (200, #"{"id": "\#(chat)", "profile": "\#(bot)", "archived": \#(archived)}"#)
                }
            }
        }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var all: [String: Stores] = [:]
    static func add(_ stores: Stores, for host: String) { lock.withLock { all[host] = stores } }
    private static func stores(of request: URLRequest) -> Stores? {
        guard let url = request.url, let host = url.host(), let stores = lock.withLock({ all[host] }) else { return nil }
        return url.path == "/api/sessions/\(stores.chat)" ? stores : nil
    }

    override class func canInit(with request: URLRequest) -> Bool { stores(of: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let stores = Self.stores(of: request) else { return }
        let bot = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value ?? "nobody"
        // Its client is told on the thread it was started on.
        nonisolated(unsafe) let it = self, loop = CFRunLoopGetCurrent()
        stores.add(request.httpMethod ?? "GET", bot) {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { it.say(url, stores.answer(for: bot)) }
            CFRunLoopWakeUp(loop)
        }
    }
    private func say(_ url: URL, _ answer: (status: Int, body: String)?) {
        guard let answer, let r = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Two bots with a chat under one id (#1065). The gateway makes such a pair itself: a chat of the default bot's that's resumed under
/// another one is copied there with its id, and the original is put away, unless it has gone on since.
@MainActor
@Suite struct TwoBotsOneIDTests {
    /// What one open chat asked the gateway for, and under which bot.
    @MainActor private final class Calls {
        let attaches = Attaches()
        private(set) var said: [String] = []
        func answer(_ method: String, _ params: [String: JSONValue], for c: ChatSession) async throws -> JSONValue {
            guard method == "prompt.submit" else { return try await attaches.answer(method, for: c) }
            said.append("\(c.profile ?? "nobody"): \(params["text"]?.stringValue ?? "?")")
            return ["status": "streaming"]
        }
    }

    private static let id = "pair"

    /// The default bot is picked. `rows`: the bots that have the chat, and whether it's archived there.
    private func gateway(_ rows: [String: Bool], keeps: Bool = false) throws -> (TwoBots, BotRows.Stores) {
        let p = try TwoBots(bots: ["default", "gizmo"], keeps: keeps), stores = BotRows.Stores(Self.id, rows)
        p.rt.selectedProfile = "default"
        BotRows.add(stores, for: p.host)
        return (p, stores)
    }

    /// Asked for as the list, a page or a notification does it. One that's made for it is answered by `calls`.
    private func begin(_ p: TwoBots, as bot: String?, _ calls: Calls) async throws -> ChatSession {
        let c = try await p.rt.openChat(storedID: Self.id, title: "Logs", profile: bot)
        guard c.gatewayStandIn == nil else { return c }
        // Before its opening has its first turn, or its attach would go to the real address.
        try #require(c.runtimeID.isEmpty && c.isResuming, "NOT TESTED: its opening was under way already; \(p.soFar)")
        c.gatewayStandIn = { [weak c] method, params in
            guard let c else { throw CancellationError() }
            return try await calls.answer(method, params, for: c)
        }
        return c
    }

    /// The same, and it's attached.
    private func open(_ p: TwoBots, as bot: String?, _ calls: Calls) async throws -> ChatSession {
        let c = try await begin(p, as: bot, calls)
        await c.awaitResume()
        return c
    }

    // MARK: Each bot's is its own

    @Test(arguments: [true, false], ["default", "gizmo"]) func aCopyAndItsOriginalAreTwoChats(archived: Bool, first: String) async throws {
        let (p, stores) = try gateway(["default": archived, "gizmo": false])
        let other = first == "gizmo" ? "default" : "gizmo", one = Calls(), two = Calls()
        let a = try await open(p, as: first, one)
        _ = await a.send("one")
        let b = try await open(p, as: other, two)
        _ = await b.send("two")
        #expect(a !== b, "\(other)'s opened \(first)'s; \(p.soFar)")
        #expect(one.said == ["\(first): one"] && two.said == ["\(other): two"], "\(one.said), \(two.said)")
        // Asked for again, each is there, and nothing is attached anew.
        let againA = try await open(p, as: first, Calls()), againB = try await open(p, as: other, Calls())
        #expect(againA === a && againB === b && p.rt.chats.count == 2, "\(p.soFar)")
        #expect(one.attaches.bots == [first] && two.attaches.bots == [other], "\(one.attaches.bots), \(two.attaches.bots); asked \(stores.asked)")
    }

    /// Tapped twice while the gateway is still asked: one chat, one attach.
    @Test func tappedTwiceMeanwhileItIsOneChat() async throws {
        let (p, stores) = try gateway(["default": true, "gizmo": false])
        let mine = try await open(p, as: "default", Calls()), calls = Calls(), back = ReclaimingGateway.Flag()
        stores.hold()
        let taps = (0..<2).map { _ in Task { defer { back.up = true }; return try await open(p, as: "gizmo", calls) } }
        await p.until { stores.asked.count == 2 || back.up }
        stores.letOut()
        let one = try await taps[0].value, two = try await taps[1].value
        #expect(one !== mine && one === two, "\(p.soFar)")
        #expect(calls.attaches.bots == ["gizmo"] && p.rt.chats.count == 2, "\(calls.attaches.bots); \(p.soFar)")
    }

    /// Asked for without a name, and it's gizmo's by the gateway's word. The default bot's, opened while the gateway was asked, isn't it.
    @Test func oneOpenedMeanwhileIsNotTakenForAnothers() async throws {
        let (p, stores) = try gateway(["default": true, "gizmo": false]), theirs = Calls(), calls = Calls()
        stores.hold()
        let asked = Task { try await open(p, as: nil, calls) }
        await p.until { !stores.asked.isEmpty }
        let mine = try await open(p, as: "default", theirs)
        stores.letOut()
        let c = try await asked.value
        #expect(c !== mine && c.profile == "gizmo", "\(p.soFar)")
        #expect(calls.attaches.bots == ["gizmo"] && theirs.attaches.bots == ["default"], "\(calls.attaches.bots), \(theirs.attaches.bots)")
    }

    /// Both are open, and it's asked for without a name: the gateway says whose is meant, the one that isn't archived, else the picked
    /// bot's. Not the one that was opened first.
    @Test(arguments: [true, false]) func ofTwoOpenOnesTheGatewaySaysWhich(archived: Bool) async throws {
        let (p, stores) = try gateway(["default": archived, "gizmo": false]), first = archived ? "default" : "gizmo"
        _ = try await open(p, as: first, Calls())
        _ = try await open(p, as: first == "gizmo" ? "default" : "gizmo", Calls())
        let c = try await open(p, as: nil, Calls())
        #expect(c.profile == (archived ? "gizmo" : "default"), "asked \(stores.asked); \(p.soFar)")
    }

    /// This device keeps a chat's messages by the id alone. With the default bot's open, gizmo's doesn't begin with what can be that
    /// one's: it waits for its own. Alone it begins with what's kept, as any chat.
    @Test(arguments: [true, false]) func itDoesNotBeginWithTheOthersMessages(besideTheOther: Bool) async throws {
        let (p, _) = try gateway(["default": true, "gizmo": false], keeps: true), calls = Calls(), kept = p.rt.connection.id
        defer { TranscriptCache.clear(connection: kept) }
        if besideTheOther { _ = try await open(p, as: "default", Calls()) }
        TranscriptCache.save([TranscriptItem(id: "kept", kind: .assistant(text: "kept", reasoning: nil, streaming: false))], connection: kept, storedID: Self.id)
        TranscriptCache.flush()
        try #require(TranscriptCache.load(connection: kept, storedID: Self.id)?.count == 1, "NOT TESTED: nothing is kept")
        calls.attaches.holds = true
        defer { calls.attaches.holds = false }
        let c = try await begin(p, as: "gizmo", calls)
        #expect(c.profile == "gizmo" && c.items.count == (besideTheOther ? 0 : 1), "\(c.items.count) messages; \(p.soFar)")
        // Attached before what's kept is cleared, or its own would be kept after that.
        calls.attaches.holds = false
        await c.awaitResume()
    }

    /// A gateway whose home is a folder without a valid name calls it "custom", and its list of bots doesn't have that. It keeps chats of
    /// its own there. So a tap on a row of the list isn't about the open one: the gateway is asked, and that bot's opens beside it.
    @Test(arguments: ["default", "gizmo"]) func aNameTheListDoesNotHaveIsABotOfItsOwn(tapped: String) async throws {
        let (p, stores) = try gateway(["default": false, "gizmo": false]), one = Calls(), two = Calls()
        let mine = try await open(p, as: "custom", one)
        try #require(mine.profile == "custom", "NOT TESTED: it's under \(mine.profile ?? "no name")")
        let theirs = try await open(p, as: tapped, two)
        #expect(theirs !== mine && theirs.profile == tapped && p.rt.chats.count == 2, "\(p.soFar)")
        _ = await theirs.send("two")
        #expect(one.said.isEmpty && two.said == ["\(tapped): two"], "\(one.said), \(two.said)")
        #expect(stores.asked == ["GET \(tapped)"] && one.attaches.bots == ["custom"] && two.attaches.bots == [tapped],
                "asked \(stores.asked), attached \(one.attaches.bots) and \(two.attaches.bots)")
    }

    /// The list of bots isn't there yet, or it couldn't be read. A pair is two chats all the same.
    @Test func withoutTheListOfBotsAPairIsTwoChatsToo() async throws {
        let (p, _) = try gateway(["default": true, "gizmo": false]), one = Calls(), two = Calls()
        p.rt.profiles = []
        let a = try await open(p, as: "default", one), b = try await open(p, as: "gizmo", two)
        _ = await b.send("two")
        try #require(p.rt.profiles.isEmpty, "NOT TESTED: a list came in")
        #expect(a !== b && one.said.isEmpty && two.said == ["gizmo: two"], "\(one.said), \(two.said); \(p.soFar)")
    }

    // MARK: When the gateway is asked

    /// An ordinary tap on an open chat doesn't wait for the gateway.
    @Test(arguments: [nil, "", "default"]) func theOnlyOneOpenIsThereAtOnce(named: String?) async throws {
        let (p, stores) = try gateway(["default": false]), calls = Calls()
        let mine = try await open(p, as: "default", calls)
        stores.hold()
        defer { stores.letOut() }
        let c = try await open(p, as: named, Calls())
        #expect(c === mine && stores.asked.isEmpty && calls.attaches.bots == ["default"], "asked \(stores.asked); \(p.soFar)")
    }

    /// An old notification names a bot that doesn't have the chat, or one that's gone. Resumed under that name the chat would be copied
    /// there: it's the open one, and nothing goes out under the name.
    @Test(arguments: ["gizmo", "gone"]) func underANameThatHasNoneItIsTheOpenOne(named: String) async throws {
        let (p, stores) = try gateway(["default": false]), calls = Calls(), others = Calls()
        let mine = try await open(p, as: "default", calls)
        let c = try await open(p, as: named, others)
        #expect(c === mine && p.rt.chats.count == 1, "\(p.soFar)")
        #expect(calls.attaches.bots == ["default"] && others.attaches.bots.isEmpty, "\(others.attaches.bots)")
        let changes = p.http.changes.count, asked = stores.asked.filter { !$0.hasPrefix("GET ") }
        #expect(changes == 0 && asked.isEmpty, "it did more than read: \(asked), \(p.http.changes)")
    }

    /// Without the gateway's own answer it isn't known which chat is meant. None opens, it says why, and the next tap asks again.
    @Test(arguments: [BotRows.Answers.refused, .noNetwork, .anothers404, .bare404]) func withoutAnAnswerNoneOpens(how: BotRows.Answers) async throws {
        let (p, stores) = try gateway(["default": true, "gizmo": false]), calls = Calls()
        let mine = try await open(p, as: "default", Calls())
        stores.answers(how)
        var why: (any Error)?
        do { _ = try await open(p, as: "gizmo", calls) } catch { why = error }
        guard let why else { Issue.record("it opened one; \(p.soFar)"); return }
        if how != .noNetwork {
            #expect(why.localizedDescription == "Vory couldn't check which bot this chat belongs to. Try again.")
        } else {
            #expect(ChatSession.OpenFailure(why) == .noAnswer, "\(why)")
        }
        #expect(p.rt.chats.count == 1 && p.rt.chats.first === mine && calls.attaches.bots.isEmpty, "\(p.soFar)")
        stores.answers(.asItIs)
        let c = try await open(p, as: "gizmo", calls)
        #expect(c !== mine && calls.attaches.bots == ["gizmo"], "\(calls.attaches.bots); \(p.soFar)")
    }

    /// A Bot Chat is its bot's by the gateway's own word, whoever is named, also under the id its attach was answered with. The bots
    /// aren't asked for it.
    @Test(arguments: ["ada", "gizmo", nil], [true, false]) func aBotChatIsFoundUnderTheIDItHasNow(named: String?, listFirst: Bool) async throws {
        let p = try TwoBots(), stores = BotRows.Stores("bc-2", ["ada": true, "gizmo": false]), attaches = Attaches()
        BotRows.add(stores, for: p.host)
        attaches.id = "bc-2"
        if listFirst { try await p.known() }
        let c = try await p.open("bc", "Logs", of: "gizmo", attaches)
        await c.awaitResume()
        if !listFirst { try await p.known() }
        try #require(c.storedID == "bc-2" && p.s.bot(of: "bc-2") == "gizmo", "NOT TESTED: \(p.soFar)")
        let again = try await p.rt.openChat(storedID: "bc-2", title: nil, profile: named)
        #expect(again === c && attaches.bots == ["gizmo"] && stores.asked.isEmpty, "asked \(stores.asked); \(p.soFar)")
    }

    // MARK: Its page

    #if os(iOS)
    /// A chat's page over this gateway, in a window of its own.
    private func page(_ p: TwoBots, as bot: String?) throws -> (AppModel, UIWindow) {
        let m = AppModel(), scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        m.useForTests(p.rt)
        m.selectedTab = .chats
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let route = ChatRoute(storedID: Self.id, title: "Logs", profile: bot)
        window.rootViewController = UIHostingController(rootView: AnyView(NavigationStack { ConversationView(route: route) }.environment(m)))
        window.isHidden = false
        return (m, window)
    }

    /// Whether a thread is up, by the view it keeps behind its rows. The reply bar comes and goes with it.
    private func hasThread(_ view: UIView) -> Bool {
        String(describing: type(of: view)) == "ProbeView" || view.subviews.contains { hasThread($0) }
    }

    /// While the gateway is asked, the page is only opening: nothing of the other bot's chat, and nowhere to write. Then it's gizmo's
    /// own, or, if gizmo has none, the one that's open.
    @Test(arguments: [true, false]) func whileTheGatewayIsAskedThePageShowsNoChat(hasOne: Bool) async throws {
        let (p, stores) = try gateway(hasOne ? ["default": true, "gizmo": false] : ["default": false])
        let mine = try await open(p, as: "default", Calls())
        stores.hold()
        let (m, window) = try page(p, as: "gizmo")
        defer {
            stores.letOut()
            window.rootViewController = nil
            window.isHidden = true
        }
        await p.until { !stores.asked.isEmpty || m.visibleChat != nil }
        // Time enough for it to show one.
        for _ in 0..<100 where m.visibleChat == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(m.visibleChat == nil && !hasThread(window), "it shows \(m.visibleChat?.profile ?? "nobody")'s; asked \(stores.asked)")
        guard m.visibleChat == nil else { return }
        stores.letOut()
        await p.until { m.visibleChat != nil && hasThread(window) }
        #expect((m.visibleChat === mine) == !hasOne && m.visibleChat?.profile == (hasOne ? "gizmo" : "default"), "\(p.soFar)")
    }

    /// The page of the chat that's open has it without asking anybody.
    @Test(arguments: [nil, "default"]) func thePageOfAnOpenChatHasItAtOnce(named: String?) async throws {
        let (p, stores) = try gateway(["default": false])
        let mine = try await open(p, as: "default", Calls())
        stores.hold()
        let (m, window) = try page(p, as: named)
        defer {
            stores.letOut()
            window.rootViewController = nil
            window.isHidden = true
        }
        await p.until { m.visibleChat != nil }
        #expect(m.visibleChat === mine && stores.asked.isEmpty, "asked \(stores.asked); \(p.soFar)")
    }
    #endif
}
