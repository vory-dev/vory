#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// The card that comes up with a held bot's menu: its newest message is what the bot's row says, and the gateway is asked for messages once at
/// most, and only where the copy kept here doesn't have that message.
@MainActor
@Suite(.serialized) struct BotCardTests {
    // MARK: What's on it

    nonisolated static let read: [(role: String, text: String, words: String?)] = [
        ("assistant", "**Done.** The export is up.", "Done. The export is up."),
        ("user", "How is it going?", "How is it going?"),
        ("user", "Message from 🤖 Ada (@ada): The report is in.", "The report is in."),
        ("user", "[CONTEXT SUMMARY]: They talked about the garden", nil),
        ("assistant", "", nil),
        ("tool", "24 rows", nil),
        ("system", "The model was changed", nil),
    ]
    /// A message counts on the card where a row would show it, and has the row's words.
    @Test(arguments: Self.read) func aMessageReadsAsItsRowDoes(role: String, text: String, words: String?) {
        #expect(TranscriptMessage(role: role, text: text).rowWords == words)
    }

    /// Another bot's message isn't the person's, and says whose it is. The others stay as they are.
    @Test func anotherBotsMessageHasThatBotsName() {
        let theirs = TranscriptMessage(role: "user", text: "Message from 🤖 Ada (@ada): The report is in.").onBotCard
        #expect(theirs.role != "user" && theirs.cardWords == "Ada: The report is in.")
        // The name comes in front of words that are without their Markdown already: a heading's sign behind it would stay.
        #expect(TranscriptMessage(role: "user", text: "Message from 🤖 Ada (@ada): # Summary\n\n**All** is well.").onBotCard.cardWords == "Ada: Summary\n\nAll is well.")
        for same in [TranscriptMessage(role: "user", text: "How is it going?"), TranscriptMessage(role: "assistant", text: "Message from Ada: none yet.")] {
            #expect(same.onBotCard == same)
        }
    }

    nonisolated static let shown: [(role: String, text: String, words: String)] = [
        ("assistant", "**Step 1.** The nightly export now writes to its own disk.\n\nIt takes `40` minutes.", "Step 1. The nightly export now writes to its own disk.\n\nIt takes 40 minutes."),
        ("user", "Is **this** what you mean, or `that`?", "Is **this** what you mean, or `that`?"),
        // Only a table, only code, code whose end is past what's read, only a picture without a description, and only a rule.
        ("assistant", "| Shard | Errors |\n|---|---|\n| 001 | 3 |", "Shard\tErrors\n001\t3"),
        ("assistant", "```bash\ndf -h /backups\n```", "df -h /backups"),
        ("assistant", "```\n" + String(repeating: "x", count: 2000) + "\n```", String(repeating: "x", count: 996)),
        ("assistant", "![](https://example.com/chart.png)", "![](https://example.com/chart.png)"),
        ("assistant", "---", "---"),
    ]
    /// A card shows a bot's words without their Markdown and a person's as they were typed, and never an empty bubble.
    @Test(arguments: Self.shown) func aCardShowsWordsWithoutTheirMarkdown(role: String, text: String, words: String) {
        #expect(TranscriptMessage(role: role, text: text).cardWords == words)
        #expect(!TranscriptMessage(role: role, text: text).cardWords.isEmpty)
    }

    // MARK: Room for the menu

    /// The closed Duo, the open one on its side, a small iPhone, an iPhone on its side, and the highest window with two messages; then those with three.
    nonisolated static let windows: [(height: Double, most: Int)] = [(678, 2), (669, 2), (667, 2), (402, 2), (719.5, 2), (720, 3), (812, 3), (951, 3), (1180, 3)]
    @Test(arguments: Self.windows) func aLowWindowHasTwoMessages(height: Double, most: Int) {
        #expect(BotPreview.most(in: height) == most)
    }

    /// The card at its tallest, whose newest message has more than its four lines: 16 over it, 16 under it, the longest menu of 440 as it was measured on the
    /// closed Duo, and 8 under that. In the lowest upright window that has two messages, and in the lowest that has three. `alike`: another bot has said the
    /// same several times, and only the last one has its lines.
    @Test(arguments: [667.0, 720], [false, true]) func theLongestMenuHasRoomUnderTheCard(height: Double, alike: Bool) async throws {
        try #require(UIApplication.shared.preferredContentSizeCategory == .large, "NOT TESTED: another text size")
        let p = try TwoBots(), kept = p.rt.botsKept, connection = p.rt.connection.id, time = 1_796_000_000.0
        defer { TranscriptCache.clear(connection: connection) }
        let long = (alike ? "Message from 🤖 Ada (@ada): " : "") + String(repeating: "The nightly export writes to its own disk and is checked before the next one starts. ", count: 5)
        let chat: JSONValue = .object(["id": "bc", "resolved_id": "bc", "title": "Bot Chat", "last_active": .number(time), "preview": .string(long)])
        p.store.list = .json(.object(["profiles": .array([.object(["name": "gizmo", "canonical_session": chat])])]))
        kept.attach(p.rt)
        try await p.s.load()
        let all = alike ? Array(repeating: ("user", long), count: 4)
            : [("user", "How is it going?"), ("assistant", "All done."), ("user", "How does the export work now?"), ("assistant", long)]
        TranscriptCache.save(TranscriptItem.fromHistory(all.enumerated().map { TranscriptMessage(role: $1.0, text: $1.1, timestamp: time - Double(3 - $0) * 5) }),
                             connection: connection, storedID: "bc")
        TranscriptCache.flush()
        try #require(TranscriptCache.load(connection: connection, storedID: "bc")?.count == all.count, "NOT TESTED: no copy is kept")

        let most = BotPreview.most(in: height), scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene")
        let host = UIHostingController(rootView: BotPreview(bot: ProfileInfo(name: "gizmo"), runtime: p.rt, most: most).withAppModel()), window = UIWindow(windowScene: scene)
        // Or the card is measured with the status bar's room over it.
        host.safeAreaRegions = []
        window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        // Without its messages the card is about 140 high.
        func card() -> Double { host.sizeThatFits(in: CGSize(width: 340, height: 2000)).height }
        await p.until { card() > 160 }
        try await Task.sleep(for: .milliseconds(300))
        let its = card()
        #expect(abs(its - (most == 2 ? 180 : 214)) < 5, "the card is \(its) high with \(most) messages\(alike ? " that are alike" : "")")
        #expect(16 + its + 16 + 440 + 8 <= height, "the card is \(its) high with \(most) messages")
        // A card that grows once its messages are there can get a fraction of a point less than it asks for. That mustn't cost the newest one a line.
        let tight = host.sizeThatFits(in: CGSize(width: 340, height: its - 0.5)).height
        #expect(tight > its - 1, "with half a point too little the card's words need \(tight), not \(its): a line is gone")
    }

    // MARK: Whom it asks

    enum Case: CaseIterable, Sendable {
        /// The copy kept here ends with the row's words; with others; the same, but the chat is open here; there's no copy.
        case sameWords, olderCopy, olderCopyOfAnOpenChat, noCopy
        /// The chat is open here, and its copy ends with the row's words, by the time the reply began at, a minute and a half before it ended.
        case longReplyInAnOpenChat
        /// It ends with yesterday's report, which begins as the row's does; with the row's own, by a clock that's half a minute behind.
        case yesterdaysReport, slowClock
        /// The row has no words: they aren't for people, or the bot has no Bot Chat.
        case noWords, noChat
        var asks: Int { [.olderCopy, .olderCopyOfAnOpenChat, .noCopy, .yesterdaysReport].contains(self) ? 1 : 0 }
        var isOpen: Bool { self == .olderCopyOfAnOpenChat || self == .longReplyInAnOpenChat }
        /// What the row's message is on the gateway, and the last one of the copy.
        var there: String {
            switch self {
            case .noWords: "[CONTEXT SUMMARY]: They talked about the garden"
            case .yesterdaysReport, .slowClock: report + "Two updates wait."
            default: "All **done**."
            }
        }
        var here: String {
            switch self {
            case .olderCopy, .olderCopyOfAnOpenChat: "On it."
            case .yesterdaysReport: report + "Nothing waits."
            default: there
            }
        }
        /// By how many seconds the copy's last message is older than the row.
        var age: Double { self == .yesterdaysReport ? 86_400 : self == .longReplyInAnOpenChat ? 90 : self == .slowClock ? 30 : 0 }
        private var report: String { "Good morning! Here's the report on the servers: all services are up, last night's backup is whole. " }
    }

    /// Two reports that begin alike have the same words in a row, which is why the time has to count.
    @Test func twoReportsReadTheSameInARow() {
        #expect(Case.yesterdaysReport.here != Case.yesterdaysReport.there)
        #expect(BotChats.readable(Case.yesterdaysReport.here) == BotChats.readable(Case.yesterdaysReport.there))
    }

    private final class Seen { var isShown = false }

    @Test(arguments: Case.allCases) func theGatewayIsAskedOnceAtMost(which: Case) async throws {
        let p = try TwoBots(), shelf = p.pages(), kept = p.rt.botsKept, connection = p.rt.connection.id
        defer { TranscriptCache.clear(connection: connection) }
        let time = 1_796_000_000.0, words = which == .noChat ? nil : BotChats.readable(which.there)
        let chat: JSONValue = which == .noChat ? .null : .object(["id": "bc", "resolved_id": "bc", "title": "Bot Chat", "last_active": .number(time), "preview": .string(which.there)])
        p.store.list = .json(.object(["profiles": .array([.object(["name": "gizmo", "canonical_session": chat])])]))
        kept.attach(p.rt)
        try await p.s.load()
        if which.isOpen {
            // First, because a chat writes its copy as it's opened.
            let open = try await p.open("bc", "Bot Chat", of: "gizmo", Attaches())
            await open.awaitResume()
            try #require(kept.heardChat(of: "gizmo") === open, "NOT TESTED: the chat isn't heard here; \(p.soFar)")
        }
        try #require(kept.lastWords(of: "gizmo") == words && (words == nil) == (which == .noWords || which == .noChat), "NOT TESTED: the row says \(kept.lastWords(of: "gizmo") ?? "nothing")")
        if which != .noCopy {
            let at = time - which.age
            TranscriptCache.save(TranscriptItem.fromHistory([TranscriptMessage(role: "user", text: "How is it going?", timestamp: at - 5),
                                                             TranscriptMessage(role: "assistant", text: which.here, timestamp: at)]), connection: connection, storedID: "bc")
            TranscriptCache.flush()
            let last = TranscriptCache.load(connection: connection, storedID: "bc")?.last
            try #require(last?.text == which.here && last?.timestamp == at, "NOT TESTED: no copy is kept, or another: \(String(describing: last))")
        }
        let before = shelf.asked.count, seen = Seen()

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "NOT TESTED: no scene to show it in")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
        window.rootViewController = UIHostingController(rootView: BotPreview(bot: ProfileInfo(name: "gizmo"), runtime: p.rt).withAppModel().task { seen.isShown = true })
        window.isHidden = false
        defer { window.isHidden = true }
        await p.until { seen.isShown && shelf.asked.count >= before + which.asks }
        try #require(seen.isShown, "NOT TESTED: the card wasn't shown")
        // Its answer comes, and nothing else is asked after it.
        shelf.letOut("gizmo")
        try await Task.sleep(for: .milliseconds(500))
        #expect(Array(shelf.asked.dropFirst(before)) == Array(repeating: "gizmo", count: which.asks))
    }
}
#endif
