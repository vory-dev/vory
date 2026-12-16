import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The Model page's loads and picks in the orders they can come in. The gateway's answers are made in process, by this suite's
/// own protocol, and each can be held until the test lets it go.
@MainActor
@Suite(.serialized) struct BotModelsTests {
    final class Gateway: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var current = "old"
        nonisolated(unsafe) private static var held: Set<String> = []
        nonisolated(unsafe) private static var waiting: [String: Gateway] = [:]
        static func start() { lock.withLock { current = "old"; held = []; waiting = [:] } }
        /// The next request of this name waits for its `release`: "options", "refresh", "auxiliary", or "set" and the model.
        static func hold(_ name: String) { lock.withLock { _ = held.insert(name) } }
        static func isHolding(_ name: String) -> Bool { lock.withLock { waiting[name] != nil } }
        static func release(_ name: String, model: String? = nil, refusing words: String? = nil) {
            let one = lock.withLock { () -> Gateway? in
                if let model { current = model }
                return waiting.removeValue(forKey: name)
            }
            one?.answer(name, refusing: words)
        }
        /// Nothing waits any more, whatever the test came to: a request left held kept its task for the run.
        static func releaseAll() {
            let all = lock.withLock { () -> [String: Gateway] in
                defer { held = []; waiting = [:] }
                return waiting
            }
            for (name, one) in all { one.answer(name, refusing: nil) }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let name = Self.name(of: request)
            let waits = Self.lock.withLock { () -> Bool in
                guard Self.held.remove(name) != nil else { return false }
                Self.waiting[name] = self
                return true
            }
            if !waits { answer(name, refusing: name == "set refused" ? "That model is not allowed" : nil) }
        }
        /// Called off: nobody is left to answer.
        override func stopLoading() { Self.lock.withLock { Self.waiting = Self.waiting.filter { $0.value !== self } } }

        private static func name(of request: URLRequest) -> String {
            switch request.url!.path {
            case "/api/model/options": request.url!.query()?.contains("refresh=true") == true ? "refresh" : "options"
            case "/api/model/auxiliary": "auxiliary"
            case "/api/model/set": "set " + (body(of: request)?["model"]?.stringValue ?? "-")
            default: "other"
            }
        }
        private static func body(of request: URLRequest) -> JSONValue? {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
            }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        }
        private func answer(_ name: String, refusing words: String?) {
            let body: String
            if let words {
                body = #"{"detail":"\#(words)"}"#
            } else {
                body = Self.lock.withLock {
                    if name.hasPrefix("set ") { Self.current = String(name.dropFirst(4)); return #"{"ok":true}"# }
                    switch name {
                    case "options", "refresh": return #"{"providers":[],"provider":"p","model":"\#(Self.current)"}"#
                    case "auxiliary": return #"{"tasks":[]}"#
                    default: return "{}"
                    }
                }
            }
            let r = HTTPURLResponse(url: request.url!, statusCode: words == nil ? 200 : 400, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// Each test's own defaults, taken away at its end, with every request it still holds let go.
    private let domain = "dev.vory.tests.botmodels." + UUID().uuidString
    private func clear() {
        Gateway.releaseAll()
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }

    private func writer() -> PageBot {
        Gateway.start()
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        return PageBot(runtime: rt, name: "writer")
    }
    private func pick(_ model: String, task: String? = nil) -> BotModels.Pick {
        BotModels.Pick(row: .init(scope: task == nil ? "main" : "auxiliary", task: task), provider: "p", model: model)
    }
    private func untilHeld(_ name: String) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !Gateway.isHolding(name), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(Gateway.isHolding(name), "nobody asked for \(name)")
    }
    private static let refused = "That model is not allowed (HTTP 400)"

    /// The providers take 15 s or more to answer. The model just picked doesn't wait for them.
    @Test func aPicksLoadIsShownWhileARefreshIsOnItsWay() async throws {
        defer { clear() }
        let bot = writer(), models = BotModels()
        await models.load(bot)
        #expect(models.options?.model == "old")
        Gateway.hold("options"); Gateway.hold("refresh")
        let save = Task { await models.save(pick("new"), for: bot) }
        try await untilHeld("options")
        let refresh = Task { await models.load(bot, refresh: true) }
        try await untilHeld("refresh")
        #expect(models.refreshing)
        Gateway.release("options")
        await save.value
        #expect(models.options?.model == "new")
        // The pick's load is over, the refresh isn't.
        #expect(models.refreshing)
        Gateway.release("refresh", model: "newer")
        await refresh.value
        #expect(models.options?.model == "newer")
        #expect(!models.refreshing)
    }

    /// The other way round: what the refresh brings was asked for before the pick.
    @Test func aRefreshFromBeforeAPickIsNotShown() async throws {
        defer { clear() }
        let bot = writer(), models = BotModels()
        Gateway.hold("refresh")
        let refresh = Task { await models.load(bot, refresh: true) }
        try await untilHeld("refresh")
        await models.save(pick("new"), for: bot)
        #expect(models.options?.model == "new")
        #expect(!models.refreshing)
        Gateway.release("refresh", model: "old")
        await refresh.value
        #expect(models.options?.model == "new")
    }

    @Test func aRefusedPickStaysThroughALoadAndGoesWithTheNextPick() async throws {
        defer { clear() }
        let bot = writer(), models = BotModels()
        await models.save(pick("refused"), for: bot)
        #expect(models.refusal == Self.refused)
        await models.load(bot)
        await models.load(bot, refresh: true)
        #expect(models.options?.model == "old")
        #expect(models.loadError == nil)
        #expect(models.refusal == Self.refused)
        Gateway.hold("set new")
        let save = Task { await models.save(pick("new"), for: bot) }
        try await untilHeld("set new")
        #expect(models.refusal == nil)
        Gateway.release("set new")
        await save.value
        #expect(models.options?.model == "new" && models.refusal == nil)
    }

    @Test func anOlderPicksLateRefusalIsSaidOnlyForAnotherRow() async throws {
        defer { clear() }
        let bot = writer(), models = BotModels()
        for task in [nil, "compression"] {
            Gateway.hold("set slow")
            let slow = Task { await models.save(pick("slow", task: task), for: bot) }
            try await untilHeld("set slow")
            await models.save(pick("new"), for: bot)
            Gateway.release("set slow", refusing: "That model is not allowed")
            await slow.value
            #expect(models.options?.model == "new")
            #expect(models.refusal == (task == nil ? nil : Self.refused), "the older pick was for \(task ?? "the same row")")
        }
    }

    /// Leaving a page ends its load. What the page said before stays as it was, also when that was nothing.
    @Test func aLoadThatWasCalledOffLeavesTheErrorAsItWas() async throws {
        defer { clear() }
        let bot = writer(), models = BotModels()
        func callOff() async throws {
            Gateway.hold("options")
            let load = Task { await models.load(bot) }
            try await untilHeld("options")
            load.cancel()
            await load.value
        }
        try await callOff()
        #expect(models.loadError == nil)
        Gateway.hold("options")
        let load = Task { await models.load(bot) }
        try await untilHeld("options")
        Gateway.release("options", refusing: "No models today")
        await load.value
        #expect(models.loadError == "No models today (HTTP 400)")
        try await callOff()
        #expect(models.loadError == "No models today (HTTP 400)")
    }
}
