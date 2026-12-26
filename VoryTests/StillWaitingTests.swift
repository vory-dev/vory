import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Whether a bot still waits for somebody, asked again while the list of bots is out of view, so that a badge goes once somebody answered elsewhere (#725).
@MainActor
@Suite struct StillWaitingTests {
    typealias Live = WhoWorksTests.Live

    private func list(_ names: [String]) -> JSONValue {
        .object(["profiles": .array(names.map { name in
            .object(["name": .string(name), "canonical_session": .object(["id": .string(name + "-bc"), "resolved_id": .string(name + "-bc"),
                                                                          "title": "Bot Chat", "last_active": .number(1_796_000_000)])])
        })])
    }
    /// These bots' statuses, as the gateway would say them now.
    private func set(_ live: Live, _ statuses: [String: String]) {
        live.chats = Dictionary(uniqueKeysWithValues: statuses.map { ($0.key, [(id: $0.key + "-bc", status: Optional($0.value))]) })
    }
    private func connect(_ s: BotChats, _ g: BotChatGateway, _ live: Live, _ names: [String]) async throws {
        g.list = .json(list(names))
        s.gateway = g.gateway
        s.gateway?.active = { bot, _ in try await live.answer(bot) }
        try await s.load()
        try #require(s.rows.count == names.count, "NOT TESTED: the store knows \(s.rows.map(\.bot))")
    }
    /// A store of its own, without a runtime and so without a clock.
    private func store(_ live: Live, _ names: [String] = ["gizmo", "ada"]) async throws -> BotChats {
        let s = BotChats()
        try await connect(s, BotChatGateway(), live, names)
        return s
    }
    /// A runtime whose clock looks every 10 ms: a minute is 40 ms then, and five are 200 ms. The clock goes with it, so a test holds it to its end.
    private func page(_ live: Live, newer: Bool = true) async throws -> TwoBots {
        let p = try TwoBots()
        p.rt.sessionAuthority = newer
        p.s.tick = .milliseconds(10)
        try await connect(p.s, p.store, live, ["gizmo", "ada"])
        return p
    }
    private func soFar(_ s: BotChats, _ live: Live) -> String {
        "\(live.soFar); waiting \(s.rows.map(\.bot).filter(s.needsYou)), clock \(s.clock == nil ? "off" : "on")"
    }
    private func until(_ s: BotChats, _ live: Live, within seconds: Int = 10, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(Double(seconds))
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        if !done() { Issue.record("Waited \(seconds) s. By then: \(soFar(s, live))", sourceLocation: place) }
    }

    // MARK: When

    @Test func fiveMinutesOrOneOnceTheChatsChanged() async throws {
        let live = Live(), s = try await store(live)
        #expect(s.asksAgain == nil)
        set(live, ["gizmo": "working"])
        await s.askWhoWorks(each: true) { _ in false }
        #expect(s.isWorking("gizmo") && s.asksAgain == nil, "one at work isn't asked about without the list")
        set(live, ["gizmo": "waiting"])
        let before = ContinuousClock.now
        await s.askWhoWorks(each: true) { _ in false }
        let after = ContinuousClock.now
        let late = try #require(s.asksAgain, "nobody is asked about again: \(soFar(s, live))")
        #expect(late >= before + .seconds(300) && late <= after + .seconds(300))
        // The gateway says it any number of times: it's a minute after the round, not after the word.
        s.noteChange()
        s.noteChange()
        #expect(s.asksAgain == late - .seconds(240))
        await s.askWhoWorks(each: true) { _ in false }
        let next = try #require(s.asksAgain, "nobody is asked about again: \(soFar(s, live))")
        #expect(next >= after + .seconds(300), "a round after the word is enough for it")
        set(live, [:])
        await s.askWhoWorks(each: true) { _ in false }
        #expect(s.asksAgain == nil)
    }

    /// The answer may have been made before it.
    @Test func aChangeDuringTheRoundCounts() async throws {
        let live = Live(), s = try await store(live)
        set(live, ["gizmo": "waiting"])
        live.holds = true
        let before = ContinuousClock.now
        let round = Task { await s.askWhoWorks(each: false) { _ in false } }
        await until(s, live) { !live.asked.isEmpty }
        let out = ContinuousClock.now
        s.noteChange()
        live.release()
        await round.value
        let at = try #require(s.asksAgain, "nobody is asked about again: \(soFar(s, live))")
        #expect(at >= before + .seconds(60) && at <= out + .seconds(60))
    }

    /// It changes nothing, and the next try comes after the same time.
    @Test(arguments: [false, true]) func aCallThatFailsIsTriedAgainAsLate(each: Bool) async throws {
        let live = Live(), s = try await store(live)
        set(live, ["gizmo": "waiting"])
        await s.askWhoWorks(each: each) { _ in false }
        live.fails = ["", "gizmo"]
        let before = ContinuousClock.now
        await s.askWhoWorks(each: each, onlyWaiting: true) { _ in false }
        #expect(s.needsYou("gizmo") && live.asked.count == (each ? 3 : 2), "\(soFar(s, live))")
        let at = try #require(s.asksAgain, "nobody is asked about again: \(soFar(s, live))")
        #expect(at >= before + .seconds(300))
    }

    // MARK: About whom

    /// A call for one bot goes out for whoever waits alone. One for all bots can't leave anybody out, so what it says of the others counts.
    @Test(arguments: [false, true]) func onlyWhoeverWaits(each: Bool) async throws {
        let live = Live(), s = try await store(live, ["ada", "gizmo", "pixel"])
        set(live, ["ada": "working", "gizmo": "waiting"])
        await s.askWhoWorks(each: each) { _ in false }
        try #require(s.needsYou("gizmo") && s.isWorking("ada"), "NOT TESTED: \(soFar(s, live))")
        let before = live.asked.count
        set(live, ["ada": "waiting", "gizmo": "waiting"])
        await s.askWhoWorks(each: each, onlyWaiting: true) { _ in false }
        #expect(live.asked.dropFirst(before) == (each ? ["gizmo"] : [nil]), "\(live.soFar)")
        #expect(s.needsYou("gizmo") && s.needsYou("ada") == !each)
    }

    /// Five a round here too, and whoever was left out goes first in the next one.
    @Test func ofMoreThanFiveTheOthersComeNext() async throws {
        let names = ["a", "b", "c", "d", "e", "f", "g"], live = Live(), s = try await store(live, names)
        set(live, Dictionary(uniqueKeysWithValues: names.map { ($0, "waiting") }))
        await s.askWhoWorks(each: false) { _ in false }
        try #require(names.filter(s.needsYou) == names, "NOT TESTED: \(soFar(s, live))")
        await s.askWhoWorks(each: true, onlyWaiting: true) { _ in false }
        await s.askWhoWorks(each: true, onlyWaiting: true) { _ in false }
        let asked = live.asked.dropFirst().compactMap { $0 }
        #expect(asked.count == 10 && Set(asked.prefix(7)) == Set(names), "\(live.soFar)")
    }

    // MARK: The clock

    /// Nobody looks at the list. It's asked at the right time, and once nobody waits the clock ends. It begins again with the next one.
    @Test(arguments: [false, true], [false, true]) func itGoesOnceSomebodyAnsweredElsewhere(newer: Bool, changed: Bool) async throws {
        let live = Live(), p = try await page(live, newer: newer), s = p.s
        defer { withExtendedLifetime(p) {} }
        set(live, ["gizmo": "waiting"])
        await p.rt.askWhoWorks()
        try #require(s.needsYou("gizmo"), "NOT TESTED: \(soFar(s, live))")
        let first = s.askedAt, before = live.asked.count
        set(live, [:])
        if changed { s.noteChange() }
        await until(s, live) { !s.needsYou("gizmo") }
        #expect(s.askedAt - first >= .milliseconds(changed ? 40 : 200), "after \(s.askedAt - first)")
        #expect(live.asked.dropFirst(before) == (newer ? ["gizmo"] : [nil]), "\(live.soFar)")
        await until(s, live) { s.clock == nil }
        set(live, ["ada": "waiting"])
        await p.rt.askWhoWorks()
        #expect(s.needsYou("ada") && s.clock != nil, "\(soFar(s, live))")
        set(live, [:])
        await until(s, live) { !s.needsYou("ada") && s.clock == nil }
    }

    enum Kept: CaseIterable { case away, disconnected }
    /// Out of sight, or without a connection, nothing goes out. It's asked soon after.
    @Test(arguments: Kept.allCases) func notWhileTheAppIsAwayOrTheConnectionDown(kept: Kept) async throws {
        let live = Live(), p = try await page(live), s = p.s
        defer { withExtendedLifetime(p) {} }
        set(live, ["gizmo": "waiting"])
        await p.rt.askWhoWorks()
        try #require(s.needsYou("gizmo"), "NOT TESTED: \(soFar(s, live))")
        let before = live.asked.count
        set(live, [:])
        if kept == .away { p.rt.isAway = true } else { p.store.isOpen = false }
        // Five times as long as the longest wait.
        try await Task.sleep(for: .seconds(1))
        #expect(live.asked.count == before && s.needsYou("gizmo") && s.clock != nil, "\(soFar(s, live))")
        if kept == .away { p.rt.isAway = false } else { p.store.isOpen = true }
        await until(s, live) { !s.needsYou("gizmo") }
    }

    /// The list's own rounds don't start another one.
    @Test func thereIsOneClock() async throws {
        let live = Live(), p = try await page(live), s = p.s
        defer { withExtendedLifetime(p) {} }
        s.tick = .seconds(15)
        set(live, ["gizmo": "waiting"])
        await p.rt.askWhoWorks()
        let first = s.clock
        #expect(first != nil)
        await p.rt.askWhoWorks()
        #expect(s.clock == first && live.asked.count >= 2, "\(soFar(s, live))")
    }

    @Test func itEndsWithTheConnectionItIsFor() async throws {
        let live = Live(), p = try await page(live), s = p.s
        defer { withExtendedLifetime(p) {} }
        set(live, ["gizmo": "waiting"])
        await p.rt.askWhoWorks()
        #expect(s.clock != nil, "\(soFar(s, live))")
        await p.rt.stop()
        await until(s, live) { s.clock == nil }
        #expect(s.needsYou("gizmo"), "it ended for another reason: \(soFar(s, live))")
    }

    /// It keeps nothing alive. Without a connection a runtime is held for 20 s all the same: by its question what the gateway can do, which waits that
    /// long. So both are made first, and those 20 s pass once.
    @Test func itDoesNotHoldTheRuntime() async throws {
        @MainActor final class Seen { weak var rt: GatewayRuntime? }
        func made(asks: Bool) async throws -> (Seen, Live, BotChats) {
            let live = Live(), p = try await page(live), seen = Seen()
            set(live, ["gizmo": "waiting"])
            if asks { await p.rt.askWhoWorks() }
            seen.rt = p.rt
            return (seen, live, p.s)
        }
        let plain = try await made(asks: false), one = try await made(asks: true)
        #expect(one.2.needsYou("gizmo"), "\(soFar(one.2, one.1))")
        await until(plain.2, plain.1, within: 30) { plain.0.rt == nil }
        try #require(plain.0.rt == nil, "NOT TESTED: a runtime without a clock stays too")
        await until(one.2, one.1) { one.0.rt == nil }
    }
}
