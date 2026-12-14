import Foundation
import Testing
import VoryCore
@testable import Vory

/// All bots' rows read at once (`ChatListView.askEachBot`): one bot whose request failed threw away what every other bot
/// had sent, so the whole list stood still under the system's "The request timed out." (#871).
@MainActor
@Suite struct ChatListRefreshTests {
    private struct Refused: Error, Equatable { var bot: String }

    /// The bots that have answered, so a test can make one wait for another.
    private actor Arrivals {
        private var names: Set<String> = []
        func note(_ name: String) { names.insert(name) }
        func wait(for name: String) async throws {
            while !names.contains(name) { try await Task.sleep(for: .milliseconds(5)) }
            // The one waited for has said so; this lets its answer reach the list first.
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func row(_ id: String, _ bot: String?, title: String? = nil, pinned: Bool? = nil) -> StoredSession {
        StoredSession(id: id, title: title, pinned: pinned, profile: bot)
    }

    @Test func aBotWhoseRequestFailedIsLeftOutAndTheOthersAnswer() async throws {
        let answers = try await ChatListView.askEachBot(["ada", "bob", "claire"]) { bot in
            if bot == "bob" { throw HermesAPIError.transport("The request timed out.") }
            return [StoredSession(id: "\(bot)-1")]
        }
        #expect(Set(answers.keys) == ["ada", "claire"])
        #expect(ChatListView.oneList(answers, bots: ["ada", "bob", "claire"]).map(\.id) == ["ada-1", "claire-1"])
    }

    @Test func everyRowIsMarkedWithTheBotItWasAskedOf() async throws {
        let answers = try await ChatListView.askEachBot(["ada"]) { _ in
            [StoredSession(id: "1"), StoredSession(id: "2", profile: ""), StoredSession(id: "3", profile: "bob")]
        }
        #expect(answers["ada"]?.map(\.profile) == ["ada", "ada", "bob"])
    }

    @Test func everyBotFailingThrowsTheFirstOnesErrorInTheBotsOrder() async {
        let arrivals = Arrivals()
        await #expect(throws: Refused(bot: "ada")) {
            _ = try await ChatListView.askEachBot(["ada", "bob"]) { bot in
                if bot == "ada" { try await arrivals.wait(for: "bob") }
                await arrivals.note(bot)
                throw Refused(bot: bot)
            }
        }
    }

    /// The bots' own order decides, not whichever answered first: a chat two bots list flipped its bot and its face.
    @Test(arguments: [("ada", "bob"), ("bob", "ada")])
    func aChatTwoBotsListKeepsItsBotWhicheverAnswersFirst(first: String, last: String) async throws {
        let arrivals = Arrivals()
        let answers = try await ChatListView.askEachBot(["ada", "bob"]) { bot in
            if bot == last { try await arrivals.wait(for: first) }
            await arrivals.note(bot)
            return [StoredSession(id: "shared", title: "from \(bot)"), StoredSession(id: "\(bot)-1")]
        }
        let rows = ChatListView.oneList(answers, bots: ["ada", "bob"])
        #expect(rows.map(\.id) == ["shared", "ada-1", "bob-1"])
        #expect(rows.first?.profile == "ada")
        #expect(rows.first?.title == "from ada")
    }

    /// A canceled request comes back as a failed one from every bot: that isn't the bots failing.
    @Test func aCanceledLoadIsNotTheBotsFailing() async {
        let ask = Task { @MainActor in
            try await ChatListView.askEachBot(["ada", "bob"]) { bot in
                if bot == "bob" { return [StoredSession(id: "bob-1")] }
                do { try await Task.sleep(for: .seconds(60)) } catch { throw HermesAPIError.transport("cancelled") }
                return []
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        ask.cancel()
        await #expect(throws: CancellationError.self) { _ = try await ask.value }
    }

    /// What the list shows, as a load sees it, and how long that load was made to wait.
    @MainActor private final class Page {
        private(set) var key = "one"
        private(set) var waits: [TimeInterval] = []
        func wait(_ seconds: TimeInterval, thenShow key: String) { waits.append(seconds); self.key = key }
    }

    /// A row's move was still playing when another gateway was picked: the rows of the one before landed under it.
    @Test func aLoadAsksAgainWhatTheListShowsOnceARowsMoveIsOver() async {
        let page = Page()
        let late = await ChatListView.settled(after: 0.4, sleep: { await page.wait($0, thenShow: "two") }, wanted: { page.key == "one" })
        #expect(page.waits == [0.4])
        #expect(!late, "the list shows something else by now")
        let same = await ChatListView.settled(after: 0.4, sleep: { await page.wait($0, thenShow: "two") }, wanted: { page.key == "two" })
        #expect(same, "nothing changed while it waited")
    }

    /// The wait ends at once when the load is canceled, and that isn't the move being over.
    @Test func aLoadCanceledDuringARowsMoveIsNotWanted() async {
        let load = Task { @MainActor in
            await ChatListView.settled(after: 0.4, sleep: { _ in try await Task.sleep(for: .seconds(60)) }, wanted: { true })
        }
        try? await Task.sleep(for: .milliseconds(50))
        load.cancel()
        let wanted = await load.value
        #expect(!wanted)
    }

    @Test func aLoadWithNoRowMovingDoesNotWait() async {
        let page = Page()
        let wanted = await ChatListView.settled(after: -3, sleep: { await page.wait($0, thenShow: "two") }, wanted: { page.key == "one" })
        #expect(wanted)
        #expect(page.waits.isEmpty)
    }

    /// Another gateway with All bots on: its list waits for its bots, and an empty page said "No chats yet" meanwhile.
    @Test func anEmptyListSaysThereAreNoChatsOnlyOnceTheGatewayWasAsked() {
        #expect(ChatListView.emptyList(canList: false, line: nil, needsSignIn: false) == .waiting)
        #expect(ChatListView.emptyList(canList: true, line: nil, needsSignIn: false) == .known)
        #expect(ChatListView.emptyList(canList: true, line: "Couldn't refresh the chat list.", needsSignIn: false) == .failed)
        #expect(ChatListView.emptyList(canList: false, line: nil, needsSignIn: true) == .known, "the page asks for the sign-in")
    }

    @Test func aFailedBotKeepsItsRowsAndTheChatAnotherBotListsToo() {
        let old = [row("ada-old", "ada"), row("bob-1", "bob", pinned: true), row("shared", "bob", title: "old words"), row("none", nil)]
        let new = [row("ada-1", "ada"), row("shared", "ada", title: "new words")]
        let kept = ChatListView.kept(old, of: ["bob"], besides: new)
        #expect(kept.map(\.id) == ["bob-1"], "the bot that answered keeps nothing, and the shared chat comes once")
        #expect(kept.first?.pinned == true)
        let rows = ChatListView.staying(new, with: ["bob"], in: old)
        #expect(rows.map(\.id) == ["ada-1", "shared"])
        #expect(rows.map(\.profile) == ["ada", "bob"], "the shared chat is still the failed bot's")
        #expect(rows.last?.title == "new words", "and the rest of it is the new answer's")
    }

    @Test func aChatOfABotThatAnsweredGoesByTheNewAnswer() {
        let old = [row("shared", "ada"), row("bob-1", "bob")]
        let new = [row("shared", "claire"), row("claire-1", "claire")]
        #expect(ChatListView.staying(new, with: ["bob"], in: old).map(\.profile) == ["claire", "claire"])
    }

    @Test func nothingIsKeptWhenEveryBotAnswered() {
        let old = [row("ada-old", "ada"), row("shared", "ada"), row("none", nil)]
        #expect(ChatListView.kept(old, of: [], besides: []).isEmpty)
        #expect(ChatListView.staying([row("shared", "bob")], with: [], in: old).map(\.profile) == ["bob"])
    }

    @Test func theLineNamesOneMissingBotAndCountsSeveral() {
        #expect(ChatListView.missingLine([]) == nil)
        #expect(ChatListView.missingLine(["Ada"]) == "Couldn't load Ada's chats.")
        #expect(ChatListView.missingLine(["Ada", "Bob"]) == "Couldn't load the chats of 2 bots.")
    }

    @Test func noAnswerIsSaidInVorysWordsAndAnAnswerAsItCame() {
        #expect(ChatListView.problemLine(HermesAPIError.transport("The request timed out.")) == "Couldn't refresh the chat list.")
        for answer in [HermesAPIError.sessionExpired, .http(status: 503, detail: "gateway_not_ready"), .unauthorized("")] {
            #expect(ChatListView.problemLine(answer) == answer.localizedDescription)
        }
    }
}
