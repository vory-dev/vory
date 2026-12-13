import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The Approvals page's values: whose they are, when they are given out, and which bot a save goes to. The gateway's
/// answers are made in process, by this suite's own protocol.
@MainActor
@Suite(.serialized) struct ApprovalRulesTests {
    /// GET and PUT /api/config for each bot: its mode and its rules.
    final class Gateway: URLProtocol {
        struct State {
            var rules: [String: [String]] = [:]
            var modes: [String: String] = [:]
            /// Bots whose next save is refused.
            var refusing: Set<String> = []
            var unreadable: Set<String> = []
            /// A bot whose answers wait for `release`.
            var held: String?
            var writes: [String] = []
            var waiting: [Gateway] = []
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var state = State()
        static func with<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }
        static func release() {
            let waiting = with { s -> [Gateway] in s.held = nil; defer { s.waiting = [] }; return s.waiting }
            for w in waiting { w.answer() }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        private var bot: String {
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value ?? "-"
        }
        override func startLoading() {
            let waits = Self.with { s -> Bool in if s.held == bot { s.waiting.append(self); return true }; return false }
            if !waits { answer() }
        }
        private func answer() {
            let (status, body) = Self.with { s in reply(&s) }
            let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        private func reply(_ s: inout State) -> (Int, String) {
            guard request.url?.path == "/api/config" else { return (200, "{}") }
            if request.httpMethod == "PUT" {
                if s.refusing.remove(bot) != nil { return (400, #"{"detail":"the config is locked"}"#) }
                let sent = (try? JSONDecoder().decode(JSONValue.self, from: sentBody()))?["config"]
                if let rules = sent?["command_allowlist"]?.arrayValue?.compactMap(\.stringValue) {
                    s.rules[bot] = rules
                    s.writes.append("\(bot) rules \(rules.joined(separator: ", "))")
                }
                if let mode = sent?["approvals"]?["mode"]?.stringValue { s.modes[bot] = mode; s.writes.append("\(bot) mode \(mode)") }
                if let timeout = sent?["approvals"]?["timeout"]?.intValue { s.writes.append("\(bot) timeout \(timeout)") }
                return (200, #"{"ok":true}"#)
            }
            if s.unreadable.contains(bot) { return (500, #"{"detail":"the config can't be read"}"#) }
            let rules = (s.rules[bot] ?? []).map { "\"\($0)\"" }.joined(separator: ",")
            return (200, #"{"config":{"approvals":{"mode":"\#(s.modes[bot] ?? "smart")","timeout":300},"command_allowlist":[\#(rules)]}}"#)
        }
        private func sentBody() -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            return data
        }
        override func stopLoading() {}
    }

    private let domain = "dev.vory.tests.approvalrules." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }

    private func runtime() -> GatewayRuntime {
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        return rt
    }
    /// "writer" is on Manual with two rules, "coder" on Off with one.
    private func start(_ change: (inout Gateway.State) -> Void = { _ in }) {
        Gateway.with { s in
            s = Gateway.State(rules: ["writer": ["git status", "docker ps"], "coder": ["make test"]], modes: ["writer": "manual", "coder": "off"])
            change(&s)
        }
    }
    private var writes: [String] { Gateway.with { $0.writes } }

    @Test func readingAPageSavesNothing() async {
        defer { clear() }
        start()
        let writer = PageBot(runtime: runtime(), name: "writer"), page = ApprovalRules()
        #expect(page.values(for: writer) == nil)
        await page.load(writer)
        #expect(page.values(for: writer) == .init(mode: "manual", timeout: 300, allowlist: ["git status", "docker ps"]))
        await page.load(writer)
        #expect(writes == [])
    }

    @Test func aBotWhoseConfigCantBeReadShowsNothingAndSavesNothing() async {
        defer { clear() }
        start { $0.unreadable = ["coder"] }
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        await page.load(writer)
        // From the moment the page is on another bot, before its config is asked for.
        #expect(page.values(for: coder) == nil)
        await page.load(coder)
        #expect(page.values(for: coder) == nil)
        #expect(page.loadError(for: coder)?.isEmpty == false)
        #expect(page.save(.removeRule("git status"), drawn: coder, page: coder) == nil)
        #expect(page.save(.removeRule("git status"), drawn: writer, page: coder) == nil)
        #expect(writes == [])
        // Read at last, it says so no more.
        Gateway.with { $0.unreadable = [] }
        await page.load(coder)
        #expect(page.loadError(for: coder) == nil)
        #expect(page.values(for: coder)?.allowlist == ["make test"])
    }

    @Test func aRemovalGoesToTheBotWhoseRulesWereRead() async {
        defer { clear() }
        start()
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        await page.load(coder)
        await page.load(writer)
        await page.save(.removeRule("git status"), drawn: writer, page: writer)?.value
        #expect(writes == ["writer rules docker ps"])
        #expect(page.values(for: writer)?.allowlist == ["docker ps"])
    }

    @Test func aPickDrawnForAnotherBotIsNotSent() async {
        defer { clear() }
        start()
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        await page.load(writer)
        #expect(page.save(.mode("off"), drawn: writer, page: coder) == nil)
        await page.load(coder)
        #expect(page.save(.mode("smart"), drawn: writer, page: coder) == nil)
        #expect(writes == [])
        await page.save(.mode("smart"), drawn: coder, page: coder)?.value
        #expect(writes == ["coder mode smart"])
    }

    /// The gateway takes the rules as one list, so a list read earlier can't be sent as it was.
    @Test func aRemovalKeepsARuleAddedSinceThePageWasRead() async {
        defer { clear() }
        start()
        let writer = PageBot(runtime: runtime(), name: "writer"), page = ApprovalRules()
        await page.load(writer)
        Gateway.with { $0.rules["writer"]?.append("npm test") }
        // Two at once: the second doesn't put the first back.
        let first = page.save(.removeRule("git status"), drawn: writer, page: writer)
        let second = page.save(.removeRule("docker ps"), drawn: writer, page: writer)
        await first?.value
        await second?.value
        #expect(writes == ["writer rules docker ps, npm test", "writer rules npm test"])
        #expect(page.values(for: writer)?.allowlist == ["npm test"])
    }

    @Test func aRefusedSaveNamesItsBotAfterThePageMovesOn() async {
        defer { clear() }
        start { $0.refusing = ["writer"] }
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        await page.load(writer)
        await page.save(.mode("off"), drawn: writer, page: writer)?.value
        #expect(page.values(for: writer)?.mode == "manual")
        #expect(page.saveError?.hasPrefix("Could not save for writer: ") == true)
        await page.load(coder)
        #expect(page.saveError?.hasPrefix("Could not save for writer: ") == true)
        await page.load(coder)
        #expect(page.saveError == nil)
    }

    @Test func aRefusalStaysWhenTheNextSaveGoesThrough() async {
        defer { clear() }
        start { $0.refusing = ["writer"] }
        let writer = PageBot(runtime: runtime(), name: "writer"), page = ApprovalRules()
        await page.load(writer)
        let refused = page.save(.mode("off"), drawn: writer, page: writer)
        let saved = page.save(.removeRule("docker ps"), drawn: writer, page: writer)
        await refused?.value
        await saved?.value
        #expect(writes == ["writer rules git status"])
        #expect(page.values(for: writer) == .init(mode: "manual", timeout: 300, allowlist: ["git status"]))
        #expect(page.saveError?.hasPrefix("Could not save for writer: ") == true)
    }

    /// The gateway's own rule (YAML reads an unquoted off as false).
    @Test func theModeIsTheOneTheGatewayGoesBy() {
        #expect(ApprovalRules.mode(nil) == "manual")
        #expect(ApprovalRules.mode(false) == "off")
        #expect(ApprovalRules.mode(true) == "manual")
        #expect(ApprovalRules.mode("auto") == "manual")
        #expect(ApprovalRules.mode(.null) == "manual")
        #expect(ApprovalRules.mode("") == "manual")
        for mode in ["smart", "manual", "off"] { #expect(ApprovalRules.mode(.string(mode)) == mode) }
        #expect(ApprovalRules.mode(" Off ") == "off")
    }

    @Test func aRowWaitsUntilItsSaveIsAnswered() async {
        defer { clear(); Gateway.release() }
        start()
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        await page.load(writer)
        Gateway.with { $0.held = "writer" }
        let save = page.save(.mode("off"), drawn: writer, page: writer)
        #expect(page.isSaving(.mode, for: writer))
        #expect(!page.isSaving(.timeout, for: writer))
        #expect(!page.isSaving(.mode, for: coder))
        #expect(page.values(for: writer)?.mode == "manual")
        await arrived()
        Gateway.release()
        await save?.value
        #expect(!page.isSaving(.mode, for: writer))
        #expect(page.values(for: writer)?.mode == "off")
    }

    @Test func aSavedPickShowsEvenIfItCantBeReadBack() async {
        defer { clear() }
        start()
        let writer = PageBot(runtime: runtime(), name: "writer"), page = ApprovalRules()
        await page.load(writer)
        Gateway.with { $0.unreadable = ["writer"] }
        await page.save(.mode("off"), drawn: writer, page: writer)?.value
        #expect(writes == ["writer mode off"])
        #expect(page.values(for: writer)?.mode == "off")
        #expect(page.loadError(for: writer)?.isEmpty == false)
    }

    /// Until a held request has reached the gateway, for five seconds at most.
    private func arrived() async {
        let end = ContinuousClock.now + .seconds(5)
        while Gateway.with({ $0.waiting.isEmpty }), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(!Gateway.with { $0.waiting.isEmpty }, "no held request arrived")
    }

    @Test func anAnswerForTheLastBotIsDropped() async {
        defer { clear(); Gateway.release() }
        start { $0.held = "writer" }
        let rt = runtime(), page = ApprovalRules()
        let writer = PageBot(runtime: rt, name: "writer"), coder = PageBot(runtime: rt, name: "coder")
        let late = Task { await page.load(writer) }
        await arrived()
        await page.load(coder)
        Gateway.release()
        await late.value
        #expect(page.values(for: writer) == nil)
        #expect(page.values(for: coder)?.allowlist == ["make test"])
    }

    @Test func aBotOfThatNameOnAnotherGatewayIsAnotherBot() async {
        defer { clear() }
        start()
        let page = ApprovalRules()
        let here = PageBot(runtime: runtime(), name: "writer"), there = PageBot(runtime: runtime(), name: "writer")
        #expect(here != there)
        await page.load(here)
        #expect(page.values(for: there) == nil)
        #expect(page.save(.mode("off"), drawn: here, page: there) == nil)
        #expect(writes == [])
    }
}
