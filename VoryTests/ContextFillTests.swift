import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The context fill a chat's ring, panel and title read: which source wins, how the breakdown is fetched (one call at a
/// time, never awaited by an open, a gateway that doesn't serve it remembered), and the chat's own calls that fetch it.
@MainActor @Suite struct ContextFillTests {
    private static func breakdown(_ percent: Int, maximum: Int = 200_000, estimated: Bool = true) -> ContextBreakdown {
        ContextBreakdown(categories: [], contextMax: maximum, contextPercent: percent, contextUsed: maximum * percent / 100,
                         contextEstimated: estimated)
    }

    /// Lets the refresher's and the chat's own tasks run until `done` holds (or a while has passed).
    private func until(_ done: () -> Bool) async {
        for _ in 0..<1000 where !done() { await Task.yield() }
    }

    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    // MARK: The fill

    @Test func usageWinsOverTheBreakdown() {
        let usage = Usage(contextUsed: 18_400, contextMax: 200_000, contextPercent: 9, contextEstimated: false)
        #expect(ContextFill.resolve(usage: usage, breakdown: Self.breakdown(37))
                == .known(percent: 9, used: 18_400, maximum: 200_000, estimated: false))
    }

    @Test func aBreakdownWithAWindowIsKnown() {
        #expect(ContextFill.resolve(usage: nil, breakdown: Self.breakdown(37))
                == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: true))
    }

    @Test func aBreakdownWithNoWindowIsUnknown() {
        let agentless = ContextBreakdown(categories: [], contextMax: 0, contextPercent: 0, contextUsed: 0, contextEstimated: false)
        #expect(ContextFill.resolve(usage: nil, breakdown: agentless) == .unknown)
        #expect(ContextFill.resolve(usage: nil, breakdown: agentless).percent == nil)
    }

    @Test func neitherIsUnknown() {
        #expect(ContextFill.resolve(usage: nil, breakdown: nil) == .unknown)
        // Usage with no context figures at all, as Hermes sends before the chat's first call.
        #expect(ContextFill.resolve(usage: Usage(model: "m", input: 0, output: 0), breakdown: nil) == .unknown)
    }

    @Test func usageWithNoWindowFallsThroughToTheBreakdown() {
        let usage = Usage(contextUsed: 0, contextMax: 0, contextPercent: 0, contextEstimated: false)
        #expect(ContextFill.resolve(usage: usage, breakdown: Self.breakdown(37))
                == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: true))
    }

    @Test func estimatedIsCarriedFromEachSource() {
        let estimatedUsage = Usage(contextUsed: 18_400, contextMax: 200_000, contextPercent: 9, contextEstimated: true)
        #expect(ContextFill.resolve(usage: estimatedUsage, breakdown: nil)
                == .known(percent: 9, used: 18_400, maximum: 200_000, estimated: true))
        let unmarkedUsage = Usage(contextUsed: 18_400, contextMax: 200_000, contextPercent: 9)
        #expect(ContextFill.resolve(usage: unmarkedUsage, breakdown: nil)
                == .known(percent: 9, used: 18_400, maximum: 200_000, estimated: false))
        #expect(ContextFill.resolve(usage: nil, breakdown: Self.breakdown(37, estimated: false))
                == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: false))
        // A gateway that doesn't say: not estimated.
        let unsaid = ContextBreakdown(categories: [], contextMax: 200_000, contextPercent: 37, contextUsed: 74_000)
        #expect(ContextFill.resolve(usage: nil, breakdown: unsaid)
                == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: false))
    }

    @Test func theBreakdownsEstimatedFlagIsReadFromTheWire() throws {
        let wire: JSONValue = ["categories": [], "context_max": 200_000, "context_percent": 37, "context_used": 74_000,
                               "context_estimated": true, "context_source": "local_estimate"]
        let decoded: ContextBreakdown = try wire.decode()
        #expect(decoded.contextEstimated == true)
        let older: JSONValue = ["categories": [], "context_max": 200_000, "context_percent": 37, "context_used": 74_000]
        let decodedOlder: ContextBreakdown = try older.decode()
        #expect(decodedOlder.contextEstimated == nil)
    }

    // MARK: The refresher

    /// A fetch the test answers when it chooses.
    @MainActor private final class HeldFetch {
        private var waiting: [CheckedContinuation<Result<ContextBreakdown, Error>, Never>] = []
        private(set) var calls = 0
        var waitingCount: Int { waiting.count }

        func fetch() async throws -> ContextBreakdown {
            calls += 1
            let result = await withCheckedContinuation { waiting.append($0) }
            return try result.get()
        }

        func answer(_ result: Result<ContextBreakdown, Error>) {
            guard !waiting.isEmpty else { return }
            waiting.removeFirst().resume(returning: result)
        }
    }

    @MainActor private final class Delivered {
        var all: [ContextBreakdown] = []
    }

    @MainActor private final class Returned {
        var value = false
    }

    private func refresher(_ held: HeldFetch, _ delivered: Delivered) -> ContextBreakdownRefresher {
        ContextBreakdownRefresher(fetch: { try await held.fetch() }, deliver: { delivered.all.append($0) })
    }

    @Test func triggerReturnsBeforeTheFetchCompletes() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        r.trigger()
        #expect(r.isFetching)
        await until { held.waitingCount == 1 }
        #expect(held.calls == 1)
        #expect(delivered.all.isEmpty)
        held.answer(.success(Self.breakdown(37)))
        await until { !r.isFetching }
        #expect(delivered.all == [Self.breakdown(37)])
    }

    @Test func threeTriggersDuringOneCallMakeOneTrailingCall() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        r.trigger()
        await until { held.waitingCount == 1 }
        r.trigger(); r.trigger(); r.trigger()
        held.answer(.success(Self.breakdown(37)))
        await until { held.calls == 2 && held.waitingCount == 1 }
        held.answer(.success(Self.breakdown(41)))
        await until { !r.isFetching }
        await settle()
        #expect(held.calls == 2)
        #expect(r.callsStarted == 2)
        #expect(delivered.all == [Self.breakdown(37), Self.breakdown(41)])
    }

    @Test func anAwaitedRefreshReturnsAfterTheCallThatCoversIt() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        r.trigger()
        await until { held.waitingCount == 1 }
        // Asked while the first call runs: only the trailing call covers it.
        let returned = Returned()
        let waiter = Task { () -> Error? in
            let failure = await r.refresh()
            returned.value = true
            return failure
        }
        await settle()
        held.answer(.success(Self.breakdown(37)))
        await until { held.calls == 2 && held.waitingCount == 1 }
        #expect(delivered.all == [Self.breakdown(37)])
        // The first call's end doesn't end this wait: it is still waiting on the trailing call.
        await settle()
        #expect(!returned.value)
        held.answer(.success(Self.breakdown(41)))
        let failure = await waiter.value
        #expect(failure == nil)
        #expect(delivered.all.last == Self.breakdown(41))
    }

    @Test func anErrorKeepsTheLastAnswerAndReachesTheWaiter() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        let first = Task { await r.refresh() }
        await until { held.waitingCount == 1 }
        held.answer(.success(Self.breakdown(37)))
        #expect(await first.value == nil)
        let second = Task { await r.refresh() }
        await until { held.waitingCount == 1 }
        held.answer(.failure(URLError(.timedOut)))
        let failure = await second.value
        #expect(failure is URLError)
        #expect(delivered.all == [Self.breakdown(37)])
        #expect(!r.isNotServed)
    }

    @Test func aGatewayThatDoesNotServeItGetsNoMoreCalls() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        let first = Task { await r.refresh() }
        await until { held.waitingCount == 1 }
        held.answer(.failure(RPCError(code: RPCError.methodNotFound, message: "unknown method: session.context_breakdown")))
        // Not an error to show: there's nothing to fix.
        #expect(await first.value == nil)
        #expect(r.isNotServed)
        r.trigger()
        #expect(await r.refresh() == nil)
        await settle()
        #expect(held.calls == 1)
        #expect(delivered.all.isEmpty)
    }

    @Test func aRefreshFromACanceledTaskStartsNothing() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        // Canceled before its body runs: the test holds the main actor until it awaits the task.
        let waiter = Task { await r.refresh() }
        waiter.cancel()
        let failure = await waiter.value
        #expect(failure is CancellationError)
        await settle()
        #expect(r.callsStarted == 0)
        #expect(!r.isFetching)
        #expect(held.calls == 0)
        #expect(delivered.all.isEmpty)
    }

    @Test func aCanceledWaitEndsOnlyItsOwnWait() async {
        let held = HeldFetch(), delivered = Delivered()
        let r = refresher(held, delivered)
        r.trigger()
        await until { held.waitingCount == 1 }
        let waiter = Task { await r.refresh() }
        await settle()
        waiter.cancel()
        let failure = await waiter.value
        #expect(failure is CancellationError)
        // The call it waited on goes on, and so does the call it was owed.
        #expect(r.isFetching)
        held.answer(.success(Self.breakdown(37)))
        await until { held.calls == 2 && held.waitingCount == 1 }
        held.answer(.success(Self.breakdown(41)))
        await until { !r.isFetching }
        #expect(delivered.all == [Self.breakdown(37), Self.breakdown(41)])
    }

    // MARK: The chat's own calls

    private func runtime() throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return GatewayRuntime(connection: conn, store: ConnectionStore())
    }

    /// The gateway's side of a chat's calls: each call noted, a breakdown answered at once or held until the test
    /// answers it.
    @MainActor private final class Gateway {
        private(set) var made: [String] = []
        var holdBreakdown = false
        var breakdownAnswer: Result<JSONValue, Error> = .success(Gateway.breakdown(37))
        var configSetFailure: Error?
        private var held: [CheckedContinuation<Result<JSONValue, Error>, Never>] = []
        var waiting: Int { held.count }

        static func breakdown(_ percent: Int) -> JSONValue {
            ["categories": [], "context_max": 200_000, "context_percent": .number(Double(percent)),
             "context_used": .number(Double(2_000 * percent)), "context_estimated": true, "context_source": "local_estimate"]
        }

        func count(_ method: String) -> Int { made.filter { $0 == method }.count }

        func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
            made.append(method)
            switch method {
            case "session.create":
                return ["session_id": "rt1", "stored_session_id": "s1"]
            case "session.resume":
                return ["session_id": "rt1", "running": false, "messages": []]
            case "config.set":
                if let configSetFailure { throw configSetFailure }
                return [:]
            case "session.mutate":
                return ["status": "applied"]
            case "session.context_breakdown":
                if holdBreakdown { return try await withCheckedContinuation { held.append($0) }.get() }
                return try breakdownAnswer.get()
            default:
                return [:]
            }
        }

        func answer(_ result: Result<JSONValue, Error>) {
            guard !held.isEmpty else { return }
            held.removeFirst().resume(returning: result)
        }
    }

    private func chat(_ g: Gateway) throws -> ChatSession {
        let c = ChatSession(runtime: try runtime(), storedID: "s1", title: nil)
        c.gatewayStandIn = { method, params in try await g.call(method, params) }
        return c
    }

    private let breakdownMethod = "session.context_breakdown"

    @Test func createNeverAwaitsTheBreakdown() async throws {
        let g = Gateway()
        g.holdBreakdown = true
        let c = try chat(g)
        try await c.create()
        // create() came back while the breakdown it asked for is still held.
        await until { g.waiting == 1 }
        #expect(g.count(breakdownMethod) == 1)
        #expect(c.contextBreakdownSnapshot == nil)
        #expect(c.contextFill == .unknown)
        g.answer(.success(Gateway.breakdown(37)))
        await until { c.contextBreakdownSnapshot != nil }
        #expect(c.contextFill == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: true))
    }

    @Test func createAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try chat(g)
        try await c.create()
        await until { c.contextBreakdownSnapshot != nil }
        await settle()
        #expect(g.count(breakdownMethod) == 1)
    }

    @Test func resumeAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try chat(g)
        try await c.resume()
        await until { c.contextBreakdownSnapshot != nil }
        await settle()
        #expect(g.count(breakdownMethod) == 1)
    }

    /// A created chat whose own breakdown call is done, so each check below counts one more.
    private func openedChat(_ g: Gateway) async throws -> ChatSession {
        let c = try chat(g)
        try await c.create()
        await until { c.contextBreakdownSnapshot != nil }
        await settle()
        #expect(g.count(breakdownMethod) == 1)
        return c
    }

    @Test func aTurnsEndAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try await openedChat(g)
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
        await until { g.count(breakdownMethod) == 2 }
        await settle()
        #expect(g.count(breakdownMethod) == 2)
    }

    @Test func aModelPickAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try await openedChat(g)
        try await c.setModel(provider: nil, model: "other-model")
        await until { g.count(breakdownMethod) == 2 }
        await settle()
        #expect(g.count(breakdownMethod) == 2)
    }

    @Test func aModelPickByMutationAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try await openedChat(g)
        g.configSetFailure = RPCError(code: 4001, message: "use_session_mutation_model")
        try await c.setModel(provider: nil, model: "other-model")
        #expect(g.count("session.mutate") == 1)
        await until { g.count(breakdownMethod) == 2 }
        await settle()
        #expect(g.count(breakdownMethod) == 2)
    }

    @Test func refreshUsageAndContextAsksForOneBreakdown() async throws {
        let g = Gateway()
        let c = try await openedChat(g)
        let failure = await c.refreshUsageAndContext()
        #expect(failure == nil)
        await settle()
        #expect(g.count(breakdownMethod) == 2)
    }

    @Test func notServedReturnsCleanlyAndIsNeverAskedAgain() async throws {
        let g = Gateway()
        g.breakdownAnswer = .failure(RPCError(code: RPCError.methodNotFound, message: "unknown method: session.context_breakdown"))
        let c = try chat(g)
        try await c.create()
        await until { g.count(breakdownMethod) == 1 }
        await settle()
        let failure = await c.refreshUsageAndContext()
        #expect(failure == nil)
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
        await settle()
        #expect(g.count(breakdownMethod) == 1)
        #expect(c.contextFill == .unknown)
    }

    @Test func aCanceledPanelWaitDoesNotStopTheCallOrItsRerun() async throws {
        let g = Gateway()
        g.holdBreakdown = true
        let c = try chat(g)
        try await c.create()
        await until { g.waiting == 1 }
        let panel = Task { await c.refreshUsageAndContext() }
        await settle()
        panel.cancel()
        let failure = await panel.value
        #expect(failure is CancellationError)
        g.answer(.success(Gateway.breakdown(37)))
        await until { g.count(breakdownMethod) == 2 && g.waiting == 1 }
        #expect(c.contextFill.percent == 37)
        g.answer(.success(Gateway.breakdown(41)))
        await until { c.contextFill.percent == 41 }
        #expect(c.contextFill.percent == 41)
        #expect(g.count(breakdownMethod) == 2)
    }

    @Test func aChatNotYetAttachedAsksForNothing() async throws {
        let g = Gateway()
        let c = try chat(g)
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
        let failure = await c.refreshUsageAndContext()
        #expect(failure == nil)
        await settle()
        #expect(g.count(breakdownMethod) == 0)
    }

    // MARK: The title pill

    @Test func theSubtitleCarriesTheFillsPercent() throws {
        let c = ChatSession(runtime: try runtime(), storedID: "s1", title: nil)
        #expect(!c.subtitle.contains("%"))
        c.contextBreakdownSnapshot = Self.breakdown(37)
        #expect(c.subtitle.contains("37%"))
        // The bare percent, as the ring's visible text: the spoken "about" belongs to the ring alone.
        #expect(!c.subtitle.contains("about"))
        c.contextBreakdownSnapshot = ContextBreakdown(categories: [], contextMax: 0, contextPercent: 0, contextUsed: 0)
        #expect(!c.subtitle.contains("%"))
    }
}
