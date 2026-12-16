#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// Of a page's loads, an answer asked for earlier isn't shown over a later one.
@MainActor
@Suite struct LatestLoadTests {
    @Test func onlyTheNewestLoadCounts() {
        let loads = LatestLoad()
        let first = loads.next()
        #expect(first.counts)
        let second = loads.next()
        #expect(!first.counts)
        #expect(second.counts)
    }

    /// One that isn't overtaking leaves those before it their turn, until it has landed. Whichever lands, the ones before are over.
    @Test func aLoadThatDoesNotOvertakeLeavesTheOnesBeforeItTheirTurn() {
        let loads = LatestLoad()
        let first = loads.next(), slow = loads.next(overtaking: false)
        #expect(first.counts && slow.counts)
        #expect(!first.isNewest && slow.isNewest)
        first.landed()
        #expect(first.counts && slow.counts)
        slow.landed()
        #expect(!first.counts && slow.counts)
        // One that came before can't take the turn back.
        first.landed()
        #expect(!first.counts && slow.counts)
        let next = loads.next()
        #expect(!slow.counts && next.counts)
    }

    @Test func aLoadThatWasCalledOffReportsNoFailure() async {
        let loads = LatestLoad()
        let turn = loads.next()
        #expect(turn.reportsFailure)
        let off = Task { () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            return turn.reportsFailure
        }
        off.cancel()
        #expect(await !off.value)
        #expect(turn.counts)
    }

    @Test func eachPageCountsItsOwn() {
        let here = LatestLoad(), there = LatestLoad()
        let mine = here.next()
        _ = there.next()
        _ = there.next()
        #expect(mine.counts)
    }

    /// The first load is answered last: what it brings isn't shown, and neither is its failure.
    @Test func anEarlierLoadAnsweredLaterIsNotShown() async {
        @MainActor final class Page {
            let loads = LatestLoad()
            var asked: [String] = [], shown: [String] = []
            func load(_ answer: String, after wait: Task<Void, Never>?) async {
                let turn = loads.next()
                asked.append(answer)
                await wait?.value
                if turn.counts { shown.append(answer) }
            }
        }
        let page = Page()
        let (held, release) = AsyncStream<Void>.makeStream()
        let wait = Task { for await _ in held { break } }
        let early = Task { await page.load("early", after: wait) }
        while page.asked.isEmpty { await Task.yield() }
        await page.load("late", after: nil)
        release.yield()
        await early.value
        #expect(page.asked == ["early", "late"])
        #expect(page.shown == ["late"])
    }
}

/// A page for the bot picked on it, in a window of its own: made anew with every pick, also back to a bot it had before, with
/// nothing on it until that bot's own answer has come. The gateway's answers are made in process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct BotPageTests {
    /// GET /api/profiles, and GET /api/config for each bot: its name and how often it has been asked for, "writer 2".
    final class Gateway: URLProtocol {
        struct State {
            var asked: [String: Int] = [:]
            /// A bot whose first answer waits for `release`.
            var held: String?
            var waiting: Gateway?
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var state = State()
        static func start(holding bot: String? = nil) { lock.withLock { state = State(held: bot) } }
        static func asked(_ bot: String) -> Int { lock.withLock { state.asked[bot] ?? 0 } }
        static var isHolding: Bool { lock.withLock { state.waiting != nil } }
        static func release() {
            let waiting = lock.withLock { () -> Gateway? in defer { state.waiting = nil }; return state.waiting }
            waiting?.send("writer 1")
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard request.url?.path == "/api/config" else { return send(nil) }
            let bot = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value ?? "-"
            let mark: String? = Self.lock.withLock {
                let n = (Self.state.asked[bot] ?? 0) + 1
                Self.state.asked[bot] = n
                if Self.state.held == bot, n == 1 { Self.state.waiting = self; return nil }
                return "\(bot) \(n)"
            }
            if let mark { send(mark) }
        }
        private func send(_ mark: String?) {
            let body = mark.map { #"{"config":{"mark":"\#($0)"}}"# }
                ?? #"{"profiles":[{"name":"default","is_default":true},{"name":"writer"},{"name":"coder"}]}"#
            let r = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        /// The page that asked has gone, and its load with it: nobody is left to answer.
        override func stopLoading() { Self.lock.withLock { if Self.state.waiting === self { Self.state.waiting = nil } } }
    }

    /// What the page has drawn, in order: its bot and the value on it.
    final class Drawn {
        private(set) var all: [String] = []
        func draw(_ bot: String?, _ value: String?) {
            let line = "\(bot ?? "-"): \(value ?? "nothing")"
            if all.last != line { all.append(line) }
        }
    }
    /// A page as the settings pages are: a value of its bot's, read when it comes.
    private struct Probe: View {
        let bot: PageBot?
        let drawn: Drawn
        @State private var value: String?
        @State private var loads = LatestLoad()
        var body: some View {
            let _ = drawn.draw(bot?.name, value)
            Text(value ?? "nothing").task { await load() }
        }
        private func load() async {
            guard let bot else { return }
            let turn = loads.next()
            guard let answer: JSONValue = try? await bot.runtime.api.get("/api/config", profile: bot.name), turn.counts else { return }
            value = answer["config"]?["mark"]?.stringValue
        }
    }
    private struct Host: View {
        let runtime: GatewayRuntime
        let store: PageBotStore
        let drawn: Drawn
        var body: some View { PageOfBot(bot: PageBot(runtime: runtime, name: store.bot(for: runtime))) { Probe(bot: $0, drawn: drawn) } }
    }

    private let domain = "dev.vory.tests.botpage." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    /// A runtime whose current bot is "writer", with its bots listed and no socket to open.
    private func runtime() async -> GatewayRuntime {
        var connection = GatewayConnection.demo
        connection.lastProfile = "writer"
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: connection, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        await rt.loadProfiles()
        return rt
    }

    /// Shows `view` in a window while `body` runs.
    private func inWindow(_ view: some View, _ body: () async throws -> Void) async throws {
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The page goes in a plain view. As the window's own content view it sizes the window anew with every pick, and AppKit
        // gave that up with an exception.
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = content.bounds
        content.addSubview(host)
        window.contentView = content
        window.orderFront(nil)
        defer { window.close() }
        #else
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        defer { window.isHidden = true }
        #endif
        try await body()
        #if os(macOS)
        #expect(window.frame.size == NSSize(width: 300, height: 200), "the page changed its window's size")
        #endif
    }
    private func until(_ what: String, _ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done(), "it never came to this: \(what)")
    }

    @Test func aPickShowsThatBotsValuesAndSoDoesThePickBack() async throws {
        defer { clear() }
        Gateway.start()
        let rt = await runtime(), store = PageBotStore(scope: .more, center: NotificationCenter()), drawn = Drawn()
        try await inWindow(Host(runtime: rt, store: store, drawn: drawn)) {
            try await until("the first bot's values") { drawn.all.last == "writer: writer 1" }
            store.select("coder", connectionID: rt.connection.id)
            try await until("the second bot's values") { drawn.all.last == "coder: coder 1" }
            store.select("writer", connectionID: rt.connection.id)
            try await until("the first bot's values again") { drawn.all.last == "writer: writer 2" }
        }
        #expect(drawn.all == ["writer: nothing", "writer: writer 1", "coder: nothing", "coder: coder 1", "writer: nothing", "writer: writer 2"])
        // The app's current bot is left as it was.
        #expect(rt.selectedProfile == "writer")
    }

    /// The first bot's answer is still on its way at the pick. It shows on no page: not the second bot's, and not the first
    /// bot's new one, which has asked for itself.
    @Test func anAnswerOnItsWayAtAPickShowsNowhere() async throws {
        defer { clear(); Gateway.release() }
        Gateway.start(holding: "writer")
        let rt = await runtime(), store = PageBotStore(scope: .more, center: NotificationCenter()), drawn = Drawn()
        try await inWindow(Host(runtime: rt, store: store, drawn: drawn)) {
            try await until("the first bot was asked for") { Gateway.isHolding }
            store.select("coder", connectionID: rt.connection.id)
            try await until("the second bot's values") { drawn.all.last == "coder: coder 1" }
            Gateway.release()
            try await Task.sleep(for: .milliseconds(300))
            #expect(drawn.all.last == "coder: coder 1")
            store.select("writer", connectionID: rt.connection.id)
            try await until("the first bot's own new answer") { drawn.all.last == "writer: writer 2" }
        }
        #expect(drawn.all == ["writer: nothing", "coder: nothing", "coder: coder 1", "writer: nothing", "writer: writer 2"])
        #expect(Gateway.asked("writer") == 2)
    }

    /// Two gateways can each have a bot of that name.
    @Test func aBotOfThatNameOnAnotherGatewayIsAnotherPage() async {
        defer { clear() }
        Gateway.start()
        let here = await runtime(), there = await runtime()
        #expect(PageBot(runtime: here, name: "writer") != PageBot(runtime: there, name: "writer"))
        #expect(PageBot(runtime: here, name: "writer") == PageBot(runtime: here, name: "writer"))
    }
}

/// Every page for one bot: opened for the group whose picker it shows, and its answers taken in their order. A page's picker and
/// what opens it stand in different files, so the check reads the sources.
@Suite struct BotPagesSourceTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let groups = ["ModelSettingsView": "hermesSetup", "ConfigFormView": "hermesSetup", "EnvView": "hermesSetup",
                                 "PluginsView": "more", "ToolsView": "more", "SkillsView": "more", "MCPView": "more",
                                 "SessionsView": "more", "ChannelsView": "more"]

    private static func sources() throws -> [String] {
        try ["Vory", "VoryMac"].flatMap { folder -> [String] in
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }, "the app's sources are not readable here")
            return try files.map { try String(contentsOf: $0, encoding: .utf8) }
        }
    }
    /// A view's own text, up to the next declaration at the line's start.
    private static func text(of view: String, in sources: [String]) throws -> String {
        let source = try #require(sources.first { $0.contains("\nstruct \(view): View {") }, "no \(view) in the app's sources")
        let start = try #require(source.range(of: "\nstruct \(view): View {"))
        let end = source.range(of: "\n}\n", range: start.upperBound..<source.endIndex)?.lowerBound ?? source.endIndex
        return String(source[start.lowerBound..<end])
    }

    @Test func eachPageIsOpenedForTheGroupItsPickerIsOf() throws {
        let sources = try Self.sources()
        for (view, group) in Self.groups {
            #expect(try Self.text(of: view, in: sources).contains("PageBotPickerSection(scope: .\(group))"), "\(view) has no picker of its group")
            let opens = sources.flatMap { $0.components(separatedBy: "\n") }.filter { $0.contains("\(view)(bot:") }
            #expect(!opens.isEmpty, "nothing opens \(view)")
            for line in opens { #expect(line.contains("BotPage(.\(group)) { \(view)(bot:"), "\(view) is opened for another group: \(line)") }
        }
        // Approvals keeps its own bot, as a refused save stays on it: the same group in both of its places.
        let approvals = try Self.text(of: "ApprovalsView", in: sources)
        #expect(approvals.contains("PageBotPickerSection(scope: .hermesSetup)"))
        #expect(approvals.contains("model.pageBot(on: .hermesSetup)"))
    }

    @Test func eachPageShowsItsNewestLoadOnly() throws {
        let sources = try Self.sources()
        for view in Array(Self.groups.keys) + ["CronView"] where view != "ModelSettingsView" {
            let text = try Self.text(of: view, in: sources)
            #expect(text.contains("= loads.next()"), "\(view) doesn't number its loads")
            #expect(text.contains("turn.counts"), "\(view) doesn't ask whether its load still counts")
            #expect(text.contains("turn.reportsFailure"), "\(view) shows the failure of a load that was called off")
        }
        // Model's loads are `BotModels`', with tests of their own.
        #expect(try Self.text(of: "ModelSettingsView", in: sources).contains("models = BotModels()"))
    }
}
