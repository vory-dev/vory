#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A tap on a bot in the Bots tab's list: which page it opens, and that it opens one or none (#725).
@MainActor
@Suite struct BotsTapTests {
    /// The tab with its list, and what was opened over it.
    @MainActor private final class Tab {
        let tap = BotsTap(), p: TwoBots, attaches = Attaches(), model = AppModel()
        /// Off once a page is over the list.
        var isUncovered = true
        var opening: String? { tap.opening(model.frontChanges) }
        private(set) var opened: [String] = []
        private(set) var failed: [String] = []
        init(_ p: TwoBots) {
            self.p = p
            model.selectedTab = .bots
            model.useForTests(p.rt)
        }

        func tap(_ bot: String) {
            tap.open(ProfileInfo(name: bot), on: p.rt, frontChanges: { self.model.frontChanges }, stillInFront: {
                // Before a chat's opening has its first turn, or its attach would go to the real address.
                for c in self.p.rt.chats where c.gatewayStandIn == nil {
                    c.gatewayStandIn = { [weak c, attaches = self.attaches] method, _ in
                        guard let c else { throw CancellationError() }
                        return try await attaches.answer(method, for: c)
                    }
                }
                return self.isUncovered && self.model.selectedTab == .bots && self.model.runtime === self.p.rt
            }, show: { page in
                self.isUncovered = false
                switch page {
                case .bot(let bot): self.opened.append("page of \(bot.name)")
                case .chat(let route, let bot): self.opened.append("\(route.storedID ?? "new") of \(route.profile ?? "nobody"), \(bot.name)")
                case .group(let room): self.opened.append("group \(room.roomId)")
                }
            }, failed: { self.failed.append($0.localizedDescription) })
        }
        /// Until the tap waits no more, and a moment longer for a second page.
        func settled() async throws {
            await p.until { self.opening == nil }
            try await Task.sleep(for: .milliseconds(100))
        }
        /// The gateway holds the list the tap waits for.
        func waits(_ reads: Int = 1) async throws {
            await p.until { self.p.store.reads == reads }
            try #require(opening != nil && opened.isEmpty, "NOT TESTED: no tap waits; opened \(opened), \(p.soFar)")
        }
    }

    @Test func twoQuickTapsOpenOnePage() async throws {
        let p = try TwoBots(), tab = Tab(p)
        p.store.holds = true
        tab.tap("gizmo")
        tab.tap("gizmo")
        try await tab.waits()
        tab.tap("ada")
        p.store.release()
        try await tab.settled()
        #expect(tab.opened == ["bc of gizmo, gizmo"] && tab.failed.isEmpty)
        // Its page is over the list now.
        tab.tap("gizmo")
        try await tab.settled()
        #expect(tab.opened.count == 1)
    }

    /// The same with a chat that's known, which nobody waits for.
    @Test func twoQuickTapsOnAKnownOneOpenOnePage() async throws {
        let p = try TwoBots(), tab = Tab(p)
        try await p.known()
        tab.tap("gizmo")
        tab.tap("gizmo")
        try await tab.settled()
        #expect(tab.opened == ["bc of gizmo, gizmo"])
    }

    /// The person left while the tap waited, and is away as the answer comes, or back by then, from another tab or another gateway. A bot
    /// without a Bot Chat stands for the ways back, where it would open its page.
    enum Left: CaseIterable { case away, backFromATab, backFromAGateway }
    @Test(arguments: Left.allCases) func anAnswerAfterLeavingOpensNothing(left: Left) async throws {
        let p = try TwoBots(), tab = Tab(p), isBack = left != .away, bot = isBack ? "ada" : "gizmo"
        if isBack { p.store.ada = nil }
        p.store.holds = true
        tab.tap(bot)
        try await tab.waits()
        if left == .backFromAGateway {
            tab.model.useForTests(try TwoBots().rt)
            tab.model.useForTests(p.rt)
        } else { tab.model.selectedTab = .chats }
        if left == .backFromATab { tab.model.selectedTab = .bots }
        p.store.release()
        await p.until { p.s.isKnown }
        try await tab.settled()
        #expect(tab.opened.isEmpty && tab.failed.isEmpty, "opened \(tab.opened), failed \(tab.failed)")
        // The next tap opens as ever.
        tab.model.selectedTab = .bots
        tab.isUncovered = true
        tab.tap(bot)
        try await tab.settled()
        #expect(tab.opened == [isBack ? "page of ada" : "bc of gizmo, gizmo"])
    }

    /// The second of two quick taps on a bot isn't taken: a failure is told once.
    @Test func twoQuickTapsThatFailSaySoOnce() async throws {
        let p = try TwoBots(), tab = Tab(p)
        p.store.list = .notFound
        p.store.holds = true
        tab.tap("gizmo")
        tab.tap("gizmo")
        try await tab.waits()
        p.store.release()
        try await tab.settled()
        #expect(tab.opened.isEmpty && tab.failed == ["The gateway didn't answer. Try again."], "opened \(tab.opened), failed \(tab.failed)")
    }

    /// Back after another tab, the person taps again while the tap from before still waits, the same bot or the other one: the row waits no
    /// more, the new tap counts, and one page opens.
    @Test(arguments: ["gizmo", "ada"]) func aTapAfterComingBackIsTheOneThatCounts(bot: String) async throws {
        let p = try TwoBots(), tab = Tab(p)
        p.store.ada = nil
        p.store.holds = true
        tab.tap("gizmo")
        try await tab.waits()
        tab.model.selectedTab = .chats
        tab.model.selectedTab = .bots
        #expect(tab.opening == nil, "the row still waits")
        tab.tap(bot)
        #expect(tab.opening == bot)
        p.store.release()
        try await tab.settled()
        #expect(tab.opened == [bot == "ada" ? "page of ada" : "bc of gizmo, gizmo"] && tab.failed.isEmpty, "opened \(tab.opened), failed \(tab.failed)")
    }

    @Test func aBotWithoutABotChatOpensItsPage() async throws {
        let p = try TwoBots(), tab = Tab(p)
        p.store.ada = nil
        tab.tap("ada")
        try await tab.settled()
        #expect(tab.opened == ["page of ada"] && tab.failed.isEmpty)
    }

    /// No answer and nothing kept: it says so once, and the list stays.
    @Test func aFailedTapSaysSo() async throws {
        let p = try TwoBots(), tab = Tab(p)
        p.store.list = .notFound
        tab.tap("gizmo")
        try await tab.settled()
        #expect(tab.opened.isEmpty && tab.isUncovered)
        #expect(tab.failed == ["The gateway didn't answer. Try again."])
    }

    /// Without a connection the chat that the run before knew opens at once, if its messages are kept here. Nothing is asked, and it doesn't
    /// count as the bot's Bot Chat.
    @Test(arguments: [true, false]) func withoutAConnectionTheRememberedOneOpens(isKept: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            TranscriptCache.flush()
            try? FileManager.default.removeItem(at: dir)
        }
        try await TranscriptCache.$testRoot.withValue(dir) {
            let p = try TwoBots(keeps: true), tab = Tab(p)
            p.store.list = .notFound
            p.s.recall(["gizmo": .init(chat: "bc", words: "Old words", at: nil)])
            if isKept {
                TranscriptCache.save([TranscriptItem(id: "m1", kind: .user(text: "Hello", attachments: []))], connection: p.rt.connection.id, storedID: "bc")
                TranscriptCache.flush()
            }
            tab.tap("gizmo")
            if isKept { #expect(tab.opened == ["bc of gizmo, gizmo"] && p.store.reads == 0) }
            try await tab.settled()
            #expect(tab.opened.count == (isKept ? 1 : 0) && tab.failed.count == (isKept ? 0 : 1))
            #expect(p.s.isBotChat("bc") == nil)
        }
    }

    // MARK: VoiceOver

    /// One stop: the name, "group chat", what the bot does, the words, and the time in full.
    @Test func whatVoiceOverSays() throws {
        let p = try TwoBots(), date = Date(timeIntervalSince1970: 1_796_000_000), full = date.formatted(date: .long, time: .shortened)
        let bot = BotsEntry.bot(ProfileInfo(name: "gizmo")), group = BotsEntry.group(Room(roomId: "r", name: "Weekend", members: [], updatedAt: 0))
        func says(_ entry: BotsEntry, _ state: BotsKept.Doing, opening: Bool = false, _ words: String?, _ date: Date?) -> String {
            BotsRow(entry: entry, runtime: p.rt, state: state, opening: opening).spoken(words, date)
        }
        #expect(says(bot, .rest, "All done.", date) == "\(bot.name), All done., \(full)")
        #expect(says(bot, .needsYou, "All done.", nil) == "\(bot.name), needs you, All done.")
        #expect(says(bot, .working, "Working…", nil) == "\(bot.name), working")
        #expect(says(bot, .working, opening: true, nil, nil) == "\(bot.name), opening")
        #expect(says(group, .rest, "You: Hi", date) == "Weekend, group chat, You: Hi, \(full)")
    }
}
#endif
