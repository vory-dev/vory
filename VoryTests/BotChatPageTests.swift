import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// What a Bot Chat's bar says and leads to. In the demo, whose bot Gizmo has one.
@MainActor
@Suite(.serialized) struct BotChatPageTests {
    private let botChat = "20261013_221000_gizmo1", ordinary = "20261013_203000_gizmo0"

    private func inTheDemo(_ body: @MainActor (GatewayRuntime) async throws -> Void) async throws {
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: "dev.vory.tests.botpage." + UUID().uuidString)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick)))
        await rt.start()
        var failure: Error?
        do { try await body(rt) } catch { failure = error }
        await rt.stop()
        if let failure { throw failure }
    }

    /// Ten seconds at most.
    private func until(_ what: String, saw: () -> String, _ holds: () -> Bool) async throws {
        for _ in 0..<1000 where !holds() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(holds(), "\(what) didn't come in 10 s: \(saw())")
    }

    /// The bot, "Bot Chat", then what it's doing; the bar itself shows the bot's name alone.
    @Test func voiceOverHearsTheBotThenItsBotChatThenTheStatus() async throws {
        try await inTheDemo { rt in
            let chat = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            #expect(chat.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat")
            chat.isRunning = true
            chat.statusLine = nil
            #expect(chat.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat, Thinking…")
            chat.statusLine = "Reading backup.log"
            #expect(chat.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat, Reading backup.log")
            // A question comes before the step.
            chat.cards = [PendingCard(id: "a1", method: "approval", params: .object([:]))]
            #expect(chat.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat, Waiting for you")
            chat.cards = []
            chat.isRunning = false
            #expect(chat.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat")
        }
    }

    #if os(iOS)
    /// A tap that waits for the gateway says so under the newest message of a Bot Chat, whose bar has no second line; in any
    /// other chat the bar says it.
    @Test func aWaitingTapSaysSoInTheThreadOfABotChatOnly() async throws {
        try await inTheDemo { rt in
            try await until("the Bot Chat", saw: { "rows \(rt.botChats.rows)" }) { rt.isKnownBotChat(botChat) }
            let its = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            let other = try await rt.openChat(storedID: ordinary, title: "Why is the NAS slow tonight?", profile: "gizmo", waitForResume: true)
            #expect(its.footLine(writing: false) == nil && other.footLine(writing: false) == nil)
            its.changesAsked += 1
            other.changesAsked += 1
            defer { its.changesAsked -= 1; other.changesAsked -= 1 }
            try await until("the line", saw: { "'\(its.checkingLine ?? "none")', '\(other.checkingLine ?? "none")'" }) { its.checkingLine != nil && other.checkingLine != nil }
            #expect(its.footLine(writing: false) == "Checking this chat…")
            #expect(its.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat, Checking this chat…")
            #expect(other.footLine(writing: false) == nil)
            // The step gives way to it, and stays where it was in any other chat.
            for chat in [its, other] { chat.isRunning = true; chat.statusLine = "Reading backup.log" }
            #expect(its.footLine(writing: false) == "Checking this chat…")
            #expect(other.footLine(writing: false) == "Reading backup.log" && other.footLine(writing: true) == nil)
            for chat in [its, other] { chat.isRunning = false; chat.statusLine = nil }
        }
    }

    /// A Bot Chat opened while its bot is at work: the gateway says that it runs, and no step. The bar has the bot's name alone,
    /// so the thread says it.
    @Test func aBotChatOpenedAtWorkSaysSoInTheThread() async throws {
        try await withBoth { its, _ in
            await its.apply(snapshot: ["session_id": "live", "stored_session_id": .string(botChat), "running": true, "messages": []])
            try #require(its.isRunning && its.statusLine == nil && its.isKnownBotChat, "running \(its.isRunning), step '\(its.statusLine ?? "none")'")
            #expect(its.footLine(writing: false) == "Thinking…")
            #expect(its.footLine(writing: true) == nil)
            its.isRunning = false
            #expect(its.footLine(writing: false) == nil)
        }
    }

    /// A status without words takes the step away while the bot goes on.
    @Test func aStatusWithoutWordsLeavesALineInTheThread() async throws {
        try await withBoth { its, _ in
            its.isRunning = true
            its.handle(event: status("Reading backup.log"))
            #expect(its.footLine(writing: false) == "Reading backup.log")
            its.handle(event: status(""))
            try #require(its.statusLine == nil)
            #expect(its.footLine(writing: false) == "Thinking…")
        }
    }

    /// What the on-device model has written stands in front of the thread's line, so it needs that line without a step too.
    @Test func aGoalHasALineToStandInWithoutAStep() async throws {
        try await withBoth { its, _ in
            let goals = ChatGoals.shared, kept = (goals.on, goals.now, goals.writer)
            var time = Date(timeIntervalSince1970: 5_000)
            goals.on = { true }
            goals.now = { time }
            goals.writer = { _ in "Checking the backup" }
            defer {
                goals.tick([]) { _ in nil }
                (goals.on, goals.now, goals.writer) = kept
            }
            let work = ChatGoals.Working(id: botChat, turn: "u1", steps: 0, input: .init(prompt: "How is the backup going", steps: [], said: nil, earlier: nil))
            goals.tick([work]) { _ in "u1" }
            time += 3
            goals.tick([work]) { _ in "u1" }
            try await until("the goal", saw: { "'\(goals.goal(for: botChat) ?? "none")'" }) { goals.goal(for: botChat) != nil }
            its.isRunning = true
            its.statusLine = nil
            #expect(its.botChatInfo(bot: "Gizmo") == "Chat info: Gizmo, Bot Chat, Checking the backup")
            #expect(its.footLine(writing: false) == "Thinking…")
        }
    }

    /// A card that waits for the person: no "Thinking…" beside it. A step the bot has said stays.
    @Test func aWaitingCardHasNoThinkingBesideIt() async throws {
        try await withBoth { its, _ in
            its.isRunning = true
            its.statusLine = nil
            its.cards = [PendingCard(id: "a1", method: "approval", params: .object([:]))]
            #expect(its.footLine(writing: false) == nil)
            its.statusLine = "Reading backup.log"
            #expect(its.footLine(writing: false) == "Reading backup.log")
            its.statusLine = nil
            its.cards = []
            #expect(its.footLine(writing: false) == "Thinking…")
        }
    }

    /// Any other chat says it in its bar, and its thread stays without a line.
    @Test func anOrdinaryChatAtWorkWithoutAStepHasNoLineInTheThread() async throws {
        try await withBoth { _, other in
            await other.apply(snapshot: ["session_id": "live", "stored_session_id": .string(ordinary), "running": true, "messages": []])
            try #require(other.isRunning && other.statusLine == nil, "running \(other.isRunning), step '\(other.statusLine ?? "none")'")
            #expect(other.footLine(writing: false) == nil)
            other.handle(event: status("Reading backup.log"))
            #expect(other.footLine(writing: false) == "Reading backup.log")
            other.handle(event: status(""))
            #expect(other.footLine(writing: false) == nil)
        }
    }

    private func status(_ text: String) -> GatewayEvent {
        GatewayEvent(type: "status.update", sessionID: "live", payload: ["kind": "status", "text": .string(text)])
    }

    /// The page's title follows a name given while it's open. Outside the demo, whose names aren't kept.
    @Test func thePagesTitleFollowsANewName() async throws {
        try #require(!DemoLooks.isOn, "the demo's names are in memory only")
        let d = UserDefaults.standard, before = d.string(forKey: BotNames.storageKey), wasDuo = DuoState.shared.isDuo
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), m = AppModel(), bot = ProfileInfo(name: "titletest")
        DuoState.shared.isDuo = false
        d.removeObject(forKey: BotNames.storageKey)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
            if let before { d.set(before, forKey: BotNames.storageKey) } else { d.removeObject(forKey: BotNames.storageKey) }
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: NavigationStack { BotDetailView(profile: bot, runtime: m.runtime) }.environment(m))
        window.rootViewController = host
        window.isHidden = false
        @MainActor func stack(in controller: UIViewController) -> UINavigationController? {
            (controller as? UINavigationController) ?? controller.children.lazy.compactMap { stack(in: $0) }.first
        }
        @MainActor func title() -> String? { stack(in: host)?.topViewController?.navigationItem.title }
        try await until("the page", saw: { "title '\(title() ?? "none")'" }) { title() == "titletest" }
        try #require(title() == "titletest")
        BotNames.set(displayName: "Scribe", title: nil, for: bot.name)
        try #require(bot.label == "Scribe", "the name wasn't kept: '\(bot.label)'")
        try await until("the new name", saw: { "title '\(title() ?? "none")'" }) { title() == "Scribe" }
        // Cleared, the bot goes by its own name again.
        BotNames.set(displayName: nil, title: nil, for: bot.name)
        try await until("the bot's own name", saw: { "title '\(title() ?? "none")'" }) { title() == "titletest" }
    }

    /// The demo's Bot Chat, known as one, and another chat of the same bot. Neither works any more afterwards.
    private func withBoth(_ body: @MainActor (_ its: ChatSession, _ other: ChatSession) async throws -> Void) async throws {
        try await inTheDemo { rt in
            try await until("the Bot Chat", saw: { "rows \(rt.botChats.rows)" }) { rt.isKnownBotChat(botChat) }
            let its = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            let other = try await rt.openChat(storedID: ordinary, title: "Why is the NAS slow tonight?", profile: "gizmo", waitForResume: true)
            defer { for chat in [its, other] { chat.cards = []; chat.isRunning = false; chat.statusLine = nil } }
            try await body(its, other)
        }
    }
    #endif

    /// The info button leads to the chat's own bot, whichever is picked, and only a Bot Chat has one.
    @Test func onlyABotChatLeadsToItsBotsPage() async throws {
        try await inTheDemo { rt in
            try await until("the Bot Chat", saw: { "rows \(rt.botChats.rows), bots \(rt.profiles.map(\.name))" }) { rt.isKnownBotChat(botChat) }
            let its = try await rt.openChat(storedID: botChat, title: "Bot Chat", profile: "gizmo", waitForResume: true)
            #expect(its.botPage?.bot.name == "gizmo")
            #expect(its.botPage?.gateway.runtime === rt)
            let other = try await rt.openChat(storedID: ordinary, title: "Why is the NAS slow tonight?", profile: "gizmo", waitForResume: true)
            #expect(other.botPage == nil)
        }
    }

    /// The version comes over the gateway's own status call.
    @Test func theRuntimeAsksTheGatewayForItsVersion() async throws {
        try await inTheDemo { rt in
            try await until("the version", saw: { "'\(rt.botChats.hermes ?? "none")'" }) { rt.botChats.hermes != nil }
            #expect(rt.botChats.hermes == "0.23.4")
            #expect(rt.botChats.opensAtATap)
            #expect(rt.botChats.hasBotChat("gizmo"))
            #expect(!rt.botChats.hasBotChat("quill"))
        }
    }
}
