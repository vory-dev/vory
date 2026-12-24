import Foundation
import Testing
import VoryCore
@testable import Vory

/// A search of every bot the list shows (#874): the first bots' matches wait a moment for the others', so the rows come
/// in once, and a bot that takes longer, or fails, holds up nobody else's.
@MainActor
@Suite struct ChatListSearchTests {
    private struct Refused: Error {}

    /// Opens by name: a bot answers, or the hold ends, when the test says so.
    private actor Gate {
        private var opened: Set<String> = []
        func open(_ name: String) { opened.insert(name) }
        func wait(_ name: String) async throws { while !opened.contains(name) { try await Task.sleep(for: .milliseconds(2)) } }
    }

    /// What the list was given before the whole answer: the bots that had answered and the ones that had failed, each time.
    @MainActor private final class Shown { var bots: [[String]] = [], failed: [[String]] = [] }

    private func waitUntil(_ holds: () -> Bool) async {
        for _ in 0..<1000 where !holds() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// Asks `bots`, each answering with one row when its gate opens, and "bad" failing then.
    private func ask(_ bots: [String], _ gate: Gate, _ shown: Shown) -> Task<[String: [StoredSession]], any Error> {
        Task { @MainActor in
            try await ChatListView.askEachBot(bots, hold: .seconds(1), sleep: { _ in try await gate.wait("hold") }, for: { bot in
                try await gate.wait(bot)
                if bot == "bad" { throw Refused() }
                return [StoredSession(id: "\(bot)-1")]
            }, soFar: { shown.bots.append($0.keys.sorted()); shown.failed.append($1.sorted()) })
        }
    }

    /// The search field says whose chats it looks through: several bots by how many, one by the name the list shows.
    @Test func theFieldSaysWhoseChatsItSearches() {
        #expect(ChatListView.searchPrompt(bots: ["Writer", "Ops", "Research"]) == "Search 3 bots' chats")
        #expect(ChatListView.searchPrompt(bots: ["Writer", "Ops"]) == "Search 2 bots' chats")
        #expect(ChatListView.searchPrompt(bots: ["Writer"]) == "Search Writer's chats")
        #expect(ChatListView.searchPrompt(bots: [""]) == "Search chats", "no bot chosen")
        #expect(ChatListView.searchPrompt(bots: []) == "Search chats", "a gateway with no bots")
    }

    @Test func nothingIsShownWhileTheOthersMayStillAnswer() async throws {
        let gate = Gate(), shown = Shown()
        let search = ask(["ada", "bob", "claire"], gate, shown)
        await gate.open("bob")
        try await Task.sleep(for: .milliseconds(60))
        #expect(shown.bots.isEmpty, "the hold isn't over")
        await gate.open("hold")
        await waitUntil { shown.bots.count == 1 }
        #expect(shown.bots == [["bob"]])
        await gate.open("claire")
        await waitUntil { shown.bots.count == 2 }
        #expect(shown.bots == [["bob"], ["bob", "claire"]], "a late one is added as it comes")
        await gate.open("ada")
        let answers = try await search.value
        #expect(shown.bots.count == 2, "the last one comes with the whole answer")
        #expect(ChatListView.oneList(answers, bots: ["ada", "bob", "claire"]).map(\.id) == ["ada-1", "bob-1", "claire-1"])
    }

    @Test func everyBotAnsweringEndsTheHold() async throws {
        let gate = Gate(), shown = Shown()
        await gate.open("ada"); await gate.open("bob")
        // The hold is never opened: the answer doesn't wait for it.
        let answers = try await ask(["ada", "bob"], gate, shown).value
        #expect(Set(answers.keys) == ["ada", "bob"])
        #expect(shown.bots.isEmpty)
    }

    @Test func aHoldWithNoAnswerInHandShowsNothingYet() async throws {
        let gate = Gate(), shown = Shown()
        let search = ask(["ada", "bob"], gate, shown)
        await gate.open("hold")
        try await Task.sleep(for: .milliseconds(60))
        #expect(shown.bots.isEmpty)
        await gate.open("ada")
        await waitUntil { shown.bots.count == 1 }
        #expect(shown.bots == [["ada"]])
        await gate.open("bob")
        _ = try await search.value
    }

    /// The red line for it came once the slowest bot had answered: until then the rows stood there as if none were missing.
    @Test func aBotThatFailedDuringTheHoldIsSaidWithTheFirstRows() async throws {
        let gate = Gate(), shown = Shown()
        let search = ask(["ada", "bad", "bob"], gate, shown)
        await gate.open("bad")
        try await Task.sleep(for: .milliseconds(60))
        await gate.open("ada"); await gate.open("hold")
        await waitUntil { shown.bots.count == 1 }
        #expect(shown.bots == [["ada"]])
        #expect(shown.failed == [["bad"]])
        await gate.open("bob")
        _ = try await search.value
        #expect(shown.bots.count == 1)
    }

    @Test func aBotThatFailsAfterTheHoldIsSaidAtOnceAndLeftOut() async throws {
        let gate = Gate(), shown = Shown()
        let search = ask(["ada", "bad", "bob"], gate, shown)
        await gate.open("ada"); await gate.open("hold")
        await waitUntil { shown.bots.count == 1 }
        await gate.open("bad")
        await waitUntil { shown.bots.count == 2 }
        #expect(shown.bots == [["ada"], ["ada"]], "the rows stay as they were")
        #expect(shown.failed == [[], ["bad"]])
        await gate.open("bob")
        let answers = try await search.value
        #expect(Set(answers.keys) == ["ada", "bob"])
    }

    @Test func aCanceledSearchGivesNoAnswer() async throws {
        let gate = Gate(), shown = Shown()
        await gate.open("ada")
        let search = ask(["ada", "bob"], gate, shown)
        try await Task.sleep(for: .milliseconds(60))
        search.cancel()
        await #expect(throws: CancellationError.self) { _ = try await search.value }
        #expect(shown.bots.isEmpty)
    }

    /// One bot's search with no bot selected: the gateway answers for the one it has in use.
    @Test func rowsAskedOfNoNamedBotStayUnmarked() async throws {
        let answers = try await ChatListView.askEachBot([""]) { _ in [StoredSession(id: "1"), StoredSession(id: "2", profile: "ada")] }
        #expect(answers[""]?.map(\.profile) == [nil, "ada"])
    }

    /// Before the gateway has answered for its bots, All bots searches the selected one: nothing was asked otherwise, and
    /// a gateway that couldn't be reached never said so.
    @Test func everyBotIsSearchedOnlyOnceTheBotsAreKnown() {
        func searched(_ list: ListBot?, _ bots: [String]?, selected: String?) -> [String] {
            ChatListView.searchedBots(ListedBots(list, bots: bots), selected: selected)
        }
        #expect(searched(.all, nil, selected: "ada") == ["ada"])
        #expect(searched(.all, ["ada", "bob"], selected: "ada") == ["ada", "bob"])
        // A gateway without bots is asked once, without a name. Nobody was, and a search there found nothing.
        #expect(searched(.all, [], selected: "ada") == [""])
        // The list's bot, not the selected one.
        #expect(searched(.one("bob"), ["ada", "bob"], selected: "ada") == ["bob"])
        #expect(searched(nil, nil, selected: nil) == [""])
    }

    @Test func noBotsIsAnEmptyAnswerAtOnce() async throws {
        let answers = try await ChatListView.askEachBot([], hold: .seconds(60)) { _ in throw Refused() }
        #expect(answers.isEmpty)
    }

    @Test func aSearchThatGotNoAnswerSaysSo() {
        #expect(ChatListView.problemLine(HermesAPIError.transport("The request timed out."), searching: true) == "Couldn't search your chats.")
        #expect(ChatListView.problemLine(HermesAPIError.sessionExpired, searching: true) == HermesAPIError.sessionExpired.localizedDescription)
    }

    /// The last search's red line stood over the next one until that had its answer, and no wheel showed under it.
    @Test func aNewSearchStartsWithoutTheLastOnesLineUnlessResultsAreListed() {
        let line = "Couldn't search your chats."
        #expect(ChatListView.lineKept(line, over: []) == nil)
        #expect(ChatListView.lineKept(line, over: [StoredSession(id: "1")]) == line, "the rows under it stay where they are")
        #expect(ChatListView.lineKept(nil, over: [StoredSession(id: "1")]) == nil)
    }
}
