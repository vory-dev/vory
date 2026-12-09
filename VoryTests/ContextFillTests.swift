import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The context fill a chat's ring, panel and title read: which source wins, how the breakdown is fetched (one call at a
/// time, never awaited by an open, a gateway that doesn't serve it remembered), the chat's own calls that fetch it, the
/// fill this device remembers for a chat, and the readers that show it where "about" can't be said.
///
/// Every test runs inside `inOwnRoot`, its runtime and chat included: a fill or transcript a test's chat saves lands in
/// the test's own folder, never in the test host's cache.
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

    /// Runs `body` with the transcript cache rooted in a new temporary folder for this task alone, required to be the
    /// root before anything runs. The saves already asked for land before the folder is removed.
    private func inOwnRoot(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            TranscriptCache.flush()
            try? FileManager.default.removeItem(at: dir)
        }
        try await TranscriptCache.$testRoot.withValue(dir) {
            try #require(TranscriptCache.root() == dir)
            try await body(dir)
        }
    }

    // MARK: The fill

    @Test func usageWinsOverTheBreakdown() async throws {
        try await inOwnRoot { _ in
            let usage = Usage(contextUsed: 18_400, contextMax: 200_000, contextPercent: 9, contextEstimated: false)
            #expect(ContextFill.resolve(usage: usage, breakdown: Self.breakdown(37))
                    == .known(percent: 9, used: 18_400, maximum: 200_000, estimated: false))
        }
    }

    @Test func aBreakdownWithAWindowIsKnown() async throws {
        try await inOwnRoot { _ in
            #expect(ContextFill.resolve(usage: nil, breakdown: Self.breakdown(37))
                    == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: true))
        }
    }

    @Test func aBreakdownWithNoWindowIsUnknown() async throws {
        try await inOwnRoot { _ in
            let agentless = ContextBreakdown(categories: [], contextMax: 0, contextPercent: 0, contextUsed: 0, contextEstimated: false)
            #expect(ContextFill.resolve(usage: nil, breakdown: agentless) == .unknown)
            #expect(ContextFill.resolve(usage: nil, breakdown: agentless).percent == nil)
        }
    }

    @Test func neitherIsUnknown() async throws {
        try await inOwnRoot { _ in
            #expect(ContextFill.resolve(usage: nil, breakdown: nil) == .unknown)
            // Usage with no context figures at all, as Hermes sends before the chat's first call.
            #expect(ContextFill.resolve(usage: Usage(model: "m", input: 0, output: 0), breakdown: nil) == .unknown)
        }
    }

    @Test func usageWithNoWindowFallsThroughToTheBreakdown() async throws {
        try await inOwnRoot { _ in
            let usage = Usage(contextUsed: 0, contextMax: 0, contextPercent: 0, contextEstimated: false)
            #expect(ContextFill.resolve(usage: usage, breakdown: Self.breakdown(37))
                    == .known(percent: 37, used: 74_000, maximum: 200_000, estimated: true))
        }
    }

    @Test func estimatedIsCarriedFromEachSource() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func theBreakdownsEstimatedFlagIsReadFromTheWire() async throws {
        try await inOwnRoot { _ in
            let wire: JSONValue = ["categories": [], "context_max": 200_000, "context_percent": 37, "context_used": 74_000,
                                   "context_estimated": true, "context_source": "local_estimate"]
            let decoded: ContextBreakdown = try wire.decode()
            #expect(decoded.contextEstimated == true)
            let older: JSONValue = ["categories": [], "context_max": 200_000, "context_percent": 37, "context_used": 74_000]
            let decodedOlder: ContextBreakdown = try older.decode()
            #expect(decodedOlder.contextEstimated == nil)
        }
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

    @Test func triggerReturnsBeforeTheFetchCompletes() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func threeTriggersDuringOneCallMakeOneTrailingCall() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func anAwaitedRefreshReturnsAfterTheCallThatCoversIt() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func anErrorKeepsTheLastAnswerAndReachesTheWaiter() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func aGatewayThatDoesNotServeItGetsNoMoreCalls() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func aRefreshFromACanceledTaskStartsNothing() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func aCanceledWaitEndsOnlyItsOwnWait() async throws {
        try await inOwnRoot { _ in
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
    }

    // MARK: The chat's own calls

    private func runtime() throws -> GatewayRuntime {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return GatewayRuntime(connection: conn, store: ConnectionStore())
    }

    /// The gateway's side of a chat's calls: each call noted, a breakdown or a usage answered at once or held until the
    /// test answers it.
    @MainActor private final class Gateway {
        private(set) var made: [String] = []
        var holdBreakdown = false
        var breakdownAnswer: Result<JSONValue, Error> = .success(Gateway.breakdown(37))
        var holdUsage = false
        var usageAnswer: JSONValue = [:]
        var configSetFailure: Error?
        private var held: [CheckedContinuation<Result<JSONValue, Error>, Never>] = []
        private var heldUsage: [CheckedContinuation<JSONValue, Never>] = []
        var waiting: Int { held.count }
        var waitingUsage: Int { heldUsage.count }

        static func breakdown(_ percent: Int) -> JSONValue {
            ["categories": [], "context_max": 200_000, "context_percent": .number(Double(percent)),
             "context_used": .number(Double(2_000 * percent)), "context_estimated": true, "context_source": "local_estimate"]
        }

        /// A breakdown with no window: a chat no agent holds.
        static let agentless: JSONValue = ["categories": [], "context_max": 0, "context_percent": 0, "context_used": 0]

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
            case "session.usage":
                if holdUsage { return await withCheckedContinuation { heldUsage.append($0) } }
                return usageAnswer
            default:
                return [:]
            }
        }

        func answer(_ result: Result<JSONValue, Error>) {
            guard !held.isEmpty else { return }
            held.removeFirst().resume(returning: result)
        }

        func answerUsage(_ value: JSONValue) {
            guard !heldUsage.isEmpty else { return }
            heldUsage.removeFirst().resume(returning: value)
        }
    }

    private func chat(_ g: Gateway, runtime rt: GatewayRuntime? = nil, profile: String? = nil) throws -> ChatSession {
        let c = ChatSession(runtime: try rt ?? runtime(), storedID: "s1", title: nil, profile: profile)
        c.gatewayStandIn = { method, params in try await g.call(method, params) }
        return c
    }

    private let breakdownMethod = "session.context_breakdown"

    @Test func createNeverAwaitsTheBreakdown() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func createAsksForOneBreakdown() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try chat(g)
            try await c.create()
            await until { c.contextBreakdownSnapshot != nil }
            await settle()
            #expect(g.count(breakdownMethod) == 1)
        }
    }

    @Test func resumeAsksForOneBreakdown() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try chat(g)
            try await c.resume()
            await until { c.contextBreakdownSnapshot != nil }
            await settle()
            #expect(g.count(breakdownMethod) == 1)
        }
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
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try await openedChat(g)
            c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
            await until { g.count(breakdownMethod) == 2 }
            await settle()
            #expect(g.count(breakdownMethod) == 2)
        }
    }

    @Test func aModelPickAsksForOneBreakdown() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try await openedChat(g)
            try await c.setModel(provider: nil, model: "other-model")
            await until { g.count(breakdownMethod) == 2 }
            await settle()
            #expect(g.count(breakdownMethod) == 2)
        }
    }

    @Test func aModelPickByMutationAsksForOneBreakdown() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try await openedChat(g)
            g.configSetFailure = RPCError(code: 4001, message: "use_session_mutation_model")
            try await c.setModel(provider: nil, model: "other-model")
            #expect(g.count("session.mutate") == 1)
            await until { g.count(breakdownMethod) == 2 }
            await settle()
            #expect(g.count(breakdownMethod) == 2)
        }
    }

    @Test func refreshUsageAndContextAsksForOneBreakdown() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try await openedChat(g)
            let failure = await c.refreshUsageAndContext()
            #expect(failure == nil)
            await settle()
            #expect(g.count(breakdownMethod) == 2)
        }
    }

    @Test func notServedReturnsCleanlyAndIsNeverAskedAgain() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func aCanceledPanelWaitDoesNotStopTheCallOrItsRerun() async throws {
        try await inOwnRoot { _ in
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
    }

    @Test func aChatNotYetAttachedAsksForNothing() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            let c = try chat(g)
            c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
            let failure = await c.refreshUsageAndContext()
            #expect(failure == nil)
            await settle()
            #expect(g.count(breakdownMethod) == 0)
        }
    }

    // MARK: The title pill

    @Test func theSubtitleCarriesTheFillsPercent() async throws {
        try await inOwnRoot { _ in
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

    // MARK: The readers: Bot info's row, the widget's and the Watch's figure, the Live Activity's

    @Test func contextRowValueForAMeasuredFill() async throws {
        try await inOwnRoot { _ in
            let fill = ContextFill.known(percent: 37, used: 74_000, maximum: 200_000, estimated: false)
            #expect(ProfileInfoSheet.contextRowValue(for: fill) == "37% of \(200_000.formatted())")
        }
    }

    @Test func contextRowValueSaysAboutForAnEstimate() async throws {
        try await inOwnRoot { _ in
            let fill = ContextFill.known(percent: 37, used: 74_000, maximum: 200_000, estimated: true)
            #expect(ProfileInfoSheet.contextRowValue(for: fill) == "About 37% of \(200_000.formatted())")
        }
    }

    @Test func contextRowValueIsNoneWhenUnknown() async throws {
        try await inOwnRoot { _ in
            #expect(ProfileInfoSheet.contextRowValue(for: .unknown) == nil)
        }
    }

    private static let measured9 = ContextFill.known(percent: 9, used: 18_000, maximum: 200_000, estimated: false)
    private static let measured41 = ContextFill.known(percent: 41, used: 82_000, maximum: 200_000, estimated: false)
    private static let estimated37 = ContextFill.known(percent: 37, used: 74_000, maximum: 200_000, estimated: true)
    private static let estimated23 = ContextFill.known(percent: 23, used: 46_000, maximum: 200_000, estimated: true)

    @Test func snapshotAnEstimatedRunningFillWithNoLastGivesNone() async throws {
        try await inOwnRoot { _ in
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.estimated37, last: nil) == nil)
        }
    }

    @Test func snapshotAnEstimatedRunningFillFallsToAKnownLast() async throws {
        try await inOwnRoot { _ in
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.estimated37, last: Self.measured41) == 41)
        }
    }

    @Test func snapshotAKnownRunningFillGivesItsOwn() async throws {
        try await inOwnRoot { _ in
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.measured9, last: Self.measured41) == 9)
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.measured9, last: Self.estimated37) == 9)
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.measured9, last: nil) == 9)
        }
    }

    @Test func snapshotBothEstimatedGiveNone() async throws {
        try await inOwnRoot { _ in
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: Self.estimated37, last: Self.estimated23) == nil)
        }
    }

    @Test func snapshotBothNilGiveNone() async throws {
        try await inOwnRoot { _ in
            #expect(GatewayRuntime.snapshotContextPercent(runningFirst: nil, last: nil) == nil)
        }
    }

    @Test func measuredContextIsNilForAnEstimate() async throws {
        try await inOwnRoot { _ in
            let usage = Usage(contextUsed: 74_000, contextMax: 200_000, contextPercent: 37, contextEstimated: true)
            let measured = usage.measuredContext
            #expect(measured.percent == nil)
            #expect(measured.used == nil)
            #expect(measured.maximum == nil)
        }
    }

    @Test func measuredContextPassesAMeasuredFigure() async throws {
        try await inOwnRoot { _ in
            for flag in [false, nil] as [Bool?] {
                let usage = Usage(contextUsed: 82_000, contextMax: 200_000, contextPercent: 41, contextEstimated: flag)
                let measured = usage.measuredContext
                #expect(measured.percent == 41)
                #expect(measured.used == 82_000)
                #expect(measured.maximum == 200_000)
            }
        }
    }

    // MARK: The remembered fill

    private static let remembered = RememberedFill(percent: 23, used: 46_000, maximum: 200_000, model: "demo/model", compressions: 0)

    /// Keeps `fill` for the chat "s1" on `rt`'s gateway, as an earlier open would have, and waits for the write.
    private func keep(_ fill: RememberedFill, on rt: GatewayRuntime, bot: String? = nil) {
        TranscriptCache.saveFill(fill, connection: rt.connection.id, storedID: "s1", bot: bot)
        TranscriptCache.flush()
    }

    /// A stored chat opened on `rt`, its attach done: what the gateway gave by then is drawn.
    private func reopened(_ g: Gateway, on rt: GatewayRuntime, profile: String? = nil) async throws -> ChatSession {
        let c = try chat(g, runtime: rt, profile: profile)
        c.beginResume()
        await c.awaitResume()
        await settle()
        return c
    }

    private func fillFileExists(_ rt: GatewayRuntime) throws -> Bool {
        let u = try #require(TranscriptCache.fillURL(connection: rt.connection.id, storedID: "s1"))
        return FileManager.default.fileExists(atPath: u.path(percentEncoded: false))
    }

    private func usageEvent(_ c: ChatSession, _ usage: JSONValue) -> GatewayEvent {
        GatewayEvent(type: "session.usage", sessionID: c.runtimeID, payload: .object(["usage": usage]))
    }

    @Test func aRememberedFillSeedsANewChatAsAnEstimate() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try chat(g, runtime: rt)
            #expect(c.contextFill == .unknown)
            c.beginResume()
            // Drawn before any call has gone out or come back.
            #expect(g.made.isEmpty)
            #expect(c.contextFill == Self.estimated23)
            #expect(ContextRingStyle.accessibilityLabel(for: c.contextFill) == "Context about 23 percent used")
            await c.awaitResume()
        }
    }

    @Test func liveUsageReplacesTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try await reopened(g, on: rt)
            #expect(c.contextFill == Self.estimated23)
            c.handle(event: usageEvent(c, ["context_used": 82_000, "context_max": 200_000, "context_percent": 41]))
            #expect(c.contextFill == Self.measured41)
            // Kept for the next open, in this test's own folder.
            TranscriptCache.flush()
            #expect(try fillFileExists(rt))
            let kept = TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil)
            #expect(kept?.percent == 41)
            #expect(kept?.maximum == 200_000)
        }
    }

    @Test func aBreakdownWithAWindowReplacesTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            let c = try await reopened(g, on: rt)
            await until { c.contextBreakdownSnapshot != nil }
            #expect(c.contextFill == Self.estimated37)
            TranscriptCache.flush()
            #expect(try fillFileExists(rt))
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil)?.percent == 37)
        }
    }

    @Test func infoUsageWithAWindowReplacesTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try await reopened(g, on: rt)
            #expect(c.contextFill == Self.estimated23)
            c.handle(event: GatewayEvent(type: "session.info", sessionID: c.runtimeID, payload: .object([
                "usage": ["context_used": 82_000, "context_max": 200_000, "context_percent": 41],
            ])))
            #expect(c.contextFill == Self.measured41)
            TranscriptCache.flush()
            #expect(try fillFileExists(rt))
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil)?.percent == 41)
        }
    }

    @Test func aBreakdownWithNoWindowKeepsTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try await reopened(g, on: rt)
            await until { c.contextBreakdownSnapshot != nil }
            // The breakdown landed, with no window: the remembered figure still draws.
            #expect(c.contextBreakdownSnapshot?.contextMax == 0)
            #expect(c.contextFill == Self.estimated23)
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil) == Self.remembered)
        }
    }

    @Test func aGatewayThatDoesNotServeTheBreakdownKeepsTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .failure(RPCError(code: RPCError.methodNotFound, message: "unknown method: session.context_breakdown"))
            let c = try await reopened(g, on: rt)
            await until { g.count(breakdownMethod) == 1 }
            await settle()
            #expect(g.count(breakdownMethod) == 1)
            #expect(c.contextFill == Self.estimated23)
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil) == Self.remembered)
        }
    }

    @Test func seedingWritesNothing() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try chat(g, runtime: rt)
            c.beginResume()
            #expect(c.contextFill == Self.estimated23)
            // The file goes once the seed has read it: a write from the seed or the attach would bring it back.
            let u = try #require(TranscriptCache.fillURL(connection: rt.connection.id, storedID: "s1"))
            try FileManager.default.removeItem(at: u)
            await c.awaitResume()
            await settle()
            TranscriptCache.flush()
            #expect(!(try fillFileExists(rt)))
            #expect(c.contextFill == Self.estimated23)
        }
    }

    @Test func notKeptForADraftOrAChatWithNoStoredID() async throws {
        try await inOwnRoot { dir in
            let rt = try runtime()
            let live = Usage(contextUsed: 82_000, contextMax: 200_000, contextPercent: 41)
            let draft = ChatSession.draft(runtime: rt, profile: nil)
            draft.usage = live
            let unsaved = ChatSession(runtime: rt, storedID: nil, title: nil)
            unsaved.usage = live
            #expect(draft.contextFill == Self.measured41)
            #expect(unsaved.contextFill == Self.measured41)
            TranscriptCache.flush()
            // Nothing was written anywhere under this test's root.
            let written = (try? FileManager.default.subpathsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
            #expect(written.isEmpty)
        }
    }

    @Test func anotherGatewaysOrAnotherBotsChatDoesNotGetIt() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            // The same stored id on another gateway.
            let elsewhere = try chat(g, runtime: try runtime())
            elsewhere.beginResume()
            #expect(elsewhere.contextFill == .unknown)
            // The same stored id for another bot on this gateway.
            let otherBot = try chat(g, runtime: rt, profile: "coder")
            otherBot.beginResume()
            #expect(otherBot.contextFill == .unknown)
            // The control: this gateway's default bot gets it.
            let same = try chat(g, runtime: rt)
            same.beginResume()
            #expect(same.contextFill == Self.estimated23)
            await elsewhere.awaitResume(); await otherBot.awaitResume(); await same.awaitResume()
        }
    }

    @Test func aNilProfileAndDefaultReadTheSameEntry() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt, bot: nil)
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: "default") == Self.remembered)
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: "") == Self.remembered)
            let other = RememberedFill(percent: 61, used: 122_000, maximum: 200_000)
            keep(other, on: rt, bot: "default")
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1", bot: nil) == other)
            #expect(TranscriptCache.loadFill(connection: rt.connection.id, storedID: "s1")?.count == 1)
            // A chat opened with no profile reads the default bot's entry.
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try chat(g, runtime: rt)
            c.beginResume()
            #expect(c.contextFill == .known(percent: 61, used: 122_000, maximum: 200_000, estimated: true))
            await c.awaitResume()
        }
    }

    @Test func aHigherCompressionCountClearsTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try await reopened(g, on: rt)
            #expect(c.contextFill == Self.estimated23)
            // Hermes compressed the chat: its agent is gone, so the read carries no window.
            c.handle(event: usageEvent(c, ["compressions": 1, "input": 0]))
            #expect(c.contextFill == .unknown)
            TranscriptCache.flush()
            #expect(!(try fillFileExists(rt)))
        }
    }

    @Test func aModelChangeClearsTheRememberedFill() async throws {
        try await inOwnRoot { _ in
            let rt = try runtime()
            keep(Self.remembered, on: rt)
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try await reopened(g, on: rt)
            #expect(c.contextFill == Self.estimated23)
            c.handle(event: GatewayEvent(type: "session.info", sessionID: c.runtimeID, payload: .object(["model": "other/model"])))
            #expect(c.contextFill == .unknown)
            TranscriptCache.flush()
            #expect(!(try fillFileExists(rt)))
        }
    }

    @Test func aLateUsageAnswerDoesNotReplaceANewerLiveUsage() async throws {
        try await inOwnRoot { _ in
            let g = Gateway()
            g.breakdownAnswer = .success(Gateway.agentless)
            let c = try chat(g)
            // Asked, then a live tick lands before the answer: the answer, with or without a window, is older.
            g.holdUsage = true
            let asked = Task { await c.loadUsage() }
            await until { g.waitingUsage == 1 }
            c.handle(event: usageEvent(c, ["context_used": 82_000, "context_max": 200_000, "context_percent": 41]))
            g.answerUsage([:])
            await asked.value
            #expect(c.contextFill == Self.measured41)
            let askedAgain = Task { await c.loadUsage() }
            await until { g.waitingUsage == 1 }
            c.handle(event: usageEvent(c, ["context_used": 82_000, "context_max": 200_000, "context_percent": 41]))
            g.answerUsage(["context_used": 18_000, "context_max": 200_000, "context_percent": 9])
            await askedAgain.value
            #expect(c.contextFill == Self.measured41)
            // An answer with no window never replaces one with a window, even with nothing newer between.
            g.holdUsage = false
            g.usageAnswer = [:]
            await c.loadUsage()
            #expect(c.contextFill == Self.measured41)
            // The control: an answer with nothing newer between is taken.
            g.usageAnswer = ["context_used": 18_000, "context_max": 200_000, "context_percent": 9]
            await c.loadUsage()
            #expect(c.contextFill == Self.measured9)
        }
    }

    @Test func theRememberedAndTheUnknownLabels() async throws {
        try await inOwnRoot { _ in
            let fill = ContextFill.resolve(usage: nil, breakdown: nil, remembered: Self.remembered)
            #expect(fill == Self.estimated23)
            #expect(ContextRingStyle.accessibilityLabel(for: fill) == "Context about 23 percent used")
            #expect(ContextRingStyle.accessibilityLabel(for: ContextFill.resolve(usage: nil, breakdown: nil, remembered: nil))
                    == "Context not known yet")
            // A remembered fill with no window isn't one.
            let windowless = RememberedFill(percent: 0, used: 0, maximum: 0)
            #expect(ContextFill.resolve(usage: nil, breakdown: nil, remembered: windowless) == .unknown)
        }
    }
}
