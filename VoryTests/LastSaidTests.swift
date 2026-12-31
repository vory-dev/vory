import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// The last words and the time in the list of bots: what the gateway says of each bot's Bot Chat, made ready to show (#725).
@MainActor
@Suite struct LastSaidTests {
    private func store(_ g: BotChatGateway) -> BotChats {
        let s = BotChats()
        s.gateway = g.gateway
        return s
    }

    /// One bot's row in the gateway's list. A nil value leaves its key out.
    private func bot(_ name: String, _ id: String?, now: String? = nil, words: JSONValue? = nil, at: Double? = nil) -> JSONValue {
        guard let id else { return .object(["name": .string(name), "canonical_session": .null]) }
        var chat: [String: JSONValue] = ["id": .string(id), "resolved_id": .string(now ?? id), "title": "Bot Chat"]
        chat["preview"] = words
        chat["last_active"] = at.map { .number($0) }
        return .object(["name": .string(name), "canonical_session": .object(chat)])
    }

    private func list(_ bots: JSONValue...) -> BotChatGateway.Answer { .json(.object(["profiles": .array(bots)])) }

    /// What the store has of one bot, for a line that says what went wrong.
    private func has(_ s: BotChats, _ bot: String = "gizmo") -> String {
        "\(bot) has \(s.lastWords(of: bot) ?? "no words") at \(s.lastActive(of: bot)?.timeIntervalSince1970 ?? -1)"
    }

    // MARK: The words

    nonisolated static let shown: [(given: String, shown: String)] = [
        ("On my way.", "On my way."),
        ("**Done.** The `build` is [up](https://example.com)", "Done. The build is up"),
        ("## Summary The numbers are in", "Summary The numbers are in"),
        ("- Milk - Bread", "Milk - Bread"),
        ("Here's the chart. MEDIA:/srv/hermes/out/chart.png", "Here's the chart."),
        ("The report is in [report.pdf](/srv/hermes/out/report.pdf)", "The report is in report.pdf"),
        ("It ends in the middle of **bold wor...", "It ends in the middle of bold wor..."),
        // A link that's cut off, in its words and in its address.
        ("The details are on the [status p...", "The details are on the status p..."),
        ("The details are on the [status page](...", "The details are on the status page..."),
        ("The details are on the [status page](https://exa...", "The details are on the status page..."),
        ("Here's the ![chart](https://exa...", "Here's the chart..."),
        ("[One](https://example.com/1) and [two](https://exa...", "One and two..."),
        // One that's whole, and brackets, stars and lines that are no marks.
        ("The details are on the [status page](https://example.com)...", "The details are on the status page..."),
        ("[draft] 3 * 4", "[draft] 3 * 4"),
        ("[draft] 3 * 4 * 5 of the plan_for_the ga...", "[draft] 3 * 4 * 5 of the plan_for_the ga..."),
        ("It's on the [status page]...", "It's on the [status page]..."),
        ("[screenshot]", "Photo"),
        ("[screenshot detail=high] Is this right?", "Photo: Is this right?"),
        ("Is this right? [User attached image: roof.jpg]", "Photo: Is this right?"),
        ("Look at this one, it's from the garden behind the house [User attached image: ro...", "Photo: Look at this one, it's from the garden behind the house"),
        ("What's this? [Image attached at: /srv/hermes/cache/images/api_0123456789abcdef...", "Photo: What's this?"),
        ("What do you see in this image? [Image attached at: /srv/hermes/cache/images/api_01...", "Photo"),
        ("What do you see in this image?", "What do you see in this image?"),
        ("[The user sent an image~ Here's what I can see (user-supplied image content, not i...", "Photo"),
        ("Message from 🤖 Ada (@ada): The report is in.", "The report is in."),
        ("Message from 🤖 Ada (@ada@studio): The **report** is in.", "The report is in."),
        ("[Message from agent 'Ada'] The report is in.", "The report is in."),
    ]
    /// Marks go, a picture is called one, and of another bot's message its words are left.
    @Test(arguments: Self.shown) func whatIsShown(given: String, shown: String) {
        #expect(BotChats.readable(given) == shown)
    }

    nonisolated static let tables: [(given: String, shown: String)] = [
        ("| Shard | Errors | |---|---| | 001 | 3 | | 002 | 0 |", "Shard, Errors · 001, 3 · 002, 0"),
        ("|Shard|Errors| |:--|--:| |001|3|", "Shard, Errors · 001, 3"),
        ("| **Shard** | `Errors` | | :---: | --- | | [001](https://example.com) | 3 |", "Shard, Errors · 001, 3"),
        ("| Shard | |---| | 001 | | 002 |", "Shard · 001 · 002"),
        // Words before it and behind it.
        ("Here are the errors: | Shard | Errors | |---|---| | 001 | 3 |", "Here are the errors: Shard, Errors · 001, 3"),
        ("| Shard | Errors | |---|---| | 001 | 3 | That's all.", "Shard, Errors · 001, 3 · That's all."),
        // Cut off in a cell, in the row of dashes, and before it.
        ("| Shard | Errors | |---|---| | 001 | 3 | | 002 | 1...", "Shard, Errors · 001, 3 · 002, 1..."),
        ("| Shard | Errors | |---|--...", "Shard, Errors"),
        ("| Shard | Errors | Since | Last deployment by whom | What was done about it so f...", "Shard, Errors, Since, Last deployment by whom, What was done about it so f..."),
        ("By shard: | Shard | Errors | Since | Last deployment by whom | What was don...", "By shard: Shard, Errors, Since, Last deployment by whom, What was don..."),
    ]
    /// A table reads as its cells.
    @Test(arguments: Self.tables) func aTableIsWords(given: String, shown: String) {
        #expect(BotChats.readable(given) == shown)
    }

    /// Pipes and dashes that are no table's.
    @Test(arguments: ["a | b", "Try ls | wc -l first", "Use cat log | grep error | sort | uniq -c", "a || b || c", "|x| + |y| is never less than |x + y|", "--- a rule ---", "yes | no | --"])
    func otherPipesStay(given: String) {
        #expect(BotChats.readable(given) == given)
    }

    /// A group's row in Chats has its last message whole, with its line breaks.
    @Test func aGroupsTableIsWordsToo() {
        func line(_ text: String) -> String? {
            Room.lastLine(Room(roomId: "r1", name: "Weekend projects", members: [RoomMember(profile: "ada")], updatedAt: 1),
                          [RoomEvent(roomId: "r1", seq: 1, eventId: "e1", kind: "message.user", actor: RoomActor(kind: "user", id: "u1"),
                                     payload: .object(["text": .string(text)]), createdAt: 1)])
        }
        #expect(line("By shard:\n\n| Shard | Errors |\n|---|---|\n| 001 | **3** |\n| 002 | 0 |\n\nThat's all.") == "You: By shard: Shard, Errors · 001, 3 · 002, 0 · That's all.")
        #expect(line("Try `ls | wc -l`\nfirst") == "You: Try ls | wc -l first")
    }

    /// Nothing, or what isn't meant for people: the row has its name alone.
    @Test(arguments: ["", "  \n", "...", "Message from 🤖 Ada (@ada): ", "Message from 🤖 Ada (@ada): ...",
                      "Message from 🤖 A bot with a very long name that goes on and on until the end of i...",
                      "\0json:[{\"type\": \"text\", \"text\": \"Hi\"}]", "[CONTEXT COMPACTION — REFERENCE ONLY] Earlier turns were compacted into...",
                      "[CONTEXT SUMMARY]: They talked about the garden", "[System note: The previous turn was interrupted by a restart; the gateway...",
                      "[IMPORTANT: Background process 3 finished with exit code 0]", "[ASYNC DELEGATION COMPLETE — 7] The helper's report", "MEDIA:/srv/hermes/out/chart.png",
                      "[The user sent a text document: 'notes.txt'. Its content has been included below. ..."])
    func whatIsNot(given: String) {
        #expect(BotChats.readable(given) == nil)
    }

    /// A whole message reads as the gateway's cut one does.
    @Test func aWholeMessageIsCutTheSameWay() {
        let whole = "The first line is short.\n\n" + String(repeating: "word ", count: 5000)
        let line = whole.split(whereSeparator: \.isWhitespace).joined(separator: " "), cut = line.prefix(80) + "..."
        #expect(BotChats.readable(whole) == String(cut))
        #expect(BotChats.readable(String(cut)) == String(cut))
    }

    /// Also where the cut goes through a link.
    @Test func aLinkIsCutTheSameWay() {
        let whole = "The details are on the page of the team, as always: [status page](https://example.com/status/today) and more", cut = whole.prefix(80) + "..."
        #expect(cut.hasSuffix("(https://exampl..."), "NOT TESTED: the cut is elsewhere: \(cut)")
        #expect(BotChats.readable(whole) == "The details are on the page of the team, as always: status page...")
        #expect(BotChats.readable(String(cut)) == BotChats.readable(whole))
    }

    // MARK: From the gateway's list

    @Test func eachBotHasItsOwn() async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "**Done.**", at: 1_796_000_000), bot("ada", "ada-bc", words: "", at: 0), bot("pixel", nil))
        #expect(s.lastWords(of: "gizmo") == nil && s.lastActive(of: "gizmo") == nil)
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done." && s.lastActive(of: "gizmo") == Date(timeIntervalSince1970: 1_796_000_000), "\(has(s))")
        for name in ["ada", "pixel", "nobody"] { #expect(s.lastWords(of: name) == nil && s.lastActive(of: name) == nil, "\(has(s, name))") }
        #expect(s.lastSaid.keys.sorted() == ["ada", "gizmo"], "a bot without a Bot Chat has a row: \(s.lastSaid)")
    }

    enum Without: CaseIterable, Sendable { case theFields, theChat, theKey, fieldsUnderANewID }
    /// The gateway couldn't read them this time: what was known stays.
    @Test(arguments: Without.allCases) func anAnswerWithoutThemLeavesThem(what: Without) async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done.", "at first: \(has(s))")
        switch what {
        case .theFields: g.list = list(bot("gizmo", "bc"))
        case .theChat: g.list = list(bot("gizmo", nil))
        case .theKey: g.list = list(.object(["name": "gizmo"]))
        case .fieldsUnderANewID: g.list = list(bot("gizmo", "bc", now: "bc-2"))
        }
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done." && s.lastActive(of: "gizmo") == Date(timeIntervalSince1970: 1_796_000_000), "\(has(s))")
        #expect(s.listAnswered == 2)
    }

    /// Words that are there and aren't for people, or none, take the place of the old ones. So does a time of 0.
    @Test(arguments: ["", "[CONTEXT SUMMARY]: They talked about the garden"]) func noneIsAnAnswerToo(words: String) async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done.", "at first: \(has(s))")
        g.list = list(bot("gizmo", "bc", words: .string(words), at: 0))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == nil && s.lastActive(of: "gizmo") == nil, "\(has(s))")
    }

    /// The bot has another chat now: the old one's words aren't its.
    @Test func anotherChatBeginsAnew() async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done.", "at first: \(has(s))")
        g.list = list(bot("gizmo", "new"))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == nil && s.lastActive(of: "gizmo") == nil, "\(has(s))")
    }

    enum Gone: CaseIterable, Sendable { case theBot, everyBotChat }
    /// A bot that's gone has none, and nobody has any on a gateway that keeps no Bot Chats now.
    @Test(arguments: Gone.allCases) func whatIsGoneHasNone(what: Gone) async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000), bot("ada", "ada-bc", words: "Hi", at: 1_796_000_000))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Done.", "at first: \(has(s))")
        g.list = what == .theBot ? list(bot("ada", "ada-bc", words: "Hi", at: 1_796_000_000)) : .error(RPCError(code: RPCError.methodNotFound, message: "unknown method"))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == nil && s.lastActive(of: "gizmo") == nil, "\(has(s))")
        #expect((s.lastWords(of: "ada") == "Hi") == (what == .theBot), "\(has(s, "ada"))")
        #expect(s.listAnswered == 2)
    }

    @Test func aFailureLeavesThem() async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000))
        try await s.load()
        g.list = .error(RPCError(code: 5061, message: "profiles.list failed"))
        await #expect(throws: (any Error).self) { try await s.load() }
        #expect(g.reads == 2 && s.lastWords(of: "gizmo") == "Done.", "\(has(s)); \(g.soFar)")
        #expect(s.listsAsked == 2 && s.listAnswered == 1, "\(s.listsAsked) asked, \(s.listAnswered) stands")
    }

    /// Every row of the chat list looks at which chats are Bot Chats. New words in one don't have them all drawn again; the list of bots
    /// is told.
    @Test func onlyTheListOfBotsIsTold() async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Done.", at: 1_796_000_000))
        try await s.load()
        final class Told: @unchecked Sendable { var chats = 0, bots = 0 }
        let told = Told()
        withObservationTracking { _ = s.isBotChat("c1"); _ = s.bot(of: "bc") } onChange: { told.chats += 1 }
        withObservationTracking { _ = s.lastWords(of: "gizmo") } onChange: { told.bots += 1 }
        try await s.load()
        #expect(told.bots == 0, "the same words again have the rows drawn again")
        g.list = list(bot("gizmo", "bc", words: "Done again.", at: 1_796_000_060))
        try await s.load()
        #expect(told.bots == 1, "the list of bots wasn't told")
        #expect(told.chats == 0, "the chat list's rows were")
    }

    // MARK: What an earlier run had

    /// It's shown until the gateway answers, and counts for nothing else. Then the answer stands alone.
    @Test func whatWasRememberedIsShownUntilTheAnswer() async throws {
        let g = BotChatGateway(), s = store(g)
        let then = Date(timeIntervalSince1970: 1_795_000_000)
        let kept = ["gizmo": BotChats.LastSaid(chat: "bc", words: "Yesterday's", at: then), "old": BotChats.LastSaid(chat: "old-bc", words: "Gone", at: then)]
        s.recall(kept)
        #expect(s.lastWords(of: "gizmo") == "Yesterday's" && s.lastActive(of: "gizmo") == then, "\(has(s))")
        #expect(s.isBotChat("bc") == nil && s.bot(of: "bc") == nil && s.currentID(of: "bc") == nil && s.listAnswered == 0, "it counts as an answer")
        // Without the fields: the remembered ones hold for the same chat.
        g.list = list(bot("gizmo", "bc"))
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Yesterday's" && s.lastWords(of: "old") == nil, "\(has(s)), \(has(s, "old"))")
        s.recall(["gizmo": BotChats.LastSaid(chat: "bc", words: "Too late", at: then)])
        #expect(s.lastWords(of: "gizmo") == "Yesterday's", "\(has(s))")
    }

    /// What the first answer makes of a remembered chat.
    enum Became: CaseIterable { case same, shortened, aLaterPart, another, notNamed, notListed }

    /// A row from memory can be opened without a connection. Its page learns from the first answer what became of the chat, as if the store had
    /// known it from earlier in this run.
    @Test(arguments: Became.allCases) func theFirstAnswerTellsWhatBecameOfARememberedChat(_ became: Became) async throws {
        let g = BotChatGateway(), s = store(g)
        s.recall(["gizmo": BotChats.LastSaid(chat: "old", words: "Yesterday's", at: nil)])
        #expect(s.isBotChat("old") == nil && s.replacement(of: "old") == nil, "known before an answer")
        g.paths["/api/sessions/old/latest-descendant"] = .json(.object(["session_id": .string(became == .aLaterPart ? "new" : "old")]))
        g.list = switch became {
        case .same: list(bot("gizmo", "old"))
        case .shortened: list(bot("gizmo", "old", now: "new"))
        case .aLaterPart, .another: list(bot("gizmo", "new"))
        case .notNamed: list(bot("gizmo", nil), bot("ada", "ada-bc"))
        case .notListed: list(bot("ada", "ada-bc"))
        }
        try await s.load()
        let isIts = [.same, .shortened, .aLaterPart].contains(became), isReplaced = became == .another, opens = isIts ? (became == .same ? "old" : "new") : nil
        func isRight() -> Bool { (s.isBotChat("old") == true) == isIts && s.currentID(of: "old") == opens && s.replacement(of: "old")?.id == (isReplaced ? "new" : nil) }
        func said() -> String {
            "a Bot Chat: \(String(describing: s.isBotChat("old"))), opens under \(s.currentID(of: "old") ?? "none"), replaced by \(s.replacement(of: "old")?.id ?? "none"); \(g.soFar)"
        }
        // Two of them are asked about once more.
        for _ in 0..<500 where !isRight() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isRight(), "\(said())")
    }

    @Test func theySurviveBeingKept() throws {
        let one = ["gizmo": BotChats.LastSaid(chat: "bc", words: "Done.", at: Date(timeIntervalSince1970: 1_796_000_000)), "ada": BotChats.LastSaid(chat: "ada-bc", words: nil, at: nil)]
        #expect(try JSONDecoder().decode([String: BotChats.LastSaid].self, from: JSONEncoder().encode(one)) == one)
    }

    // MARK: Asking

    private func until(_ what: String, _ g: BotChatGateway, _ isSo: () -> Bool) async throws {
        for _ in 0..<500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isSo(), "NOT TESTED: \(what) didn't come; \(g.soFar)")
    }

    /// Whether the answer that stands was asked for after a moment can be told, also while one is on its way.
    @Test func itSaysWhichQuestionIsAnswered() async throws {
        let g = BotChatGateway(), s = store(g)
        g.holds = true
        #expect(s.listsAsked == 0 && s.listAnswered == 0)
        let first = Task { try await s.load() }
        try await until("the first question", g) { g.reads == 1 }
        // Something is said in the chat now.
        let mark = s.listsAsked
        g.release()
        try await first.value
        #expect(mark == 1 && s.listAnswered == 1, "the answer on its way counts as asked for afterward: \(mark), \(s.listAnswered)")
        try await s.load()
        #expect(s.listAnswered > mark, "\(s.listAnswered) stands, \(s.listsAsked) asked")
    }

    /// Two at once are one question, one on its way is joined, and one after it asks anew though nobody said that something changed.
    @Test func whoAsksMeanwhileSharesTheRead() async throws {
        let g = BotChatGateway(), s = store(g)
        g.holds = true
        let one = Task { try await s.load() }, two = Task { try await s.load() }
        try await until("the first question", g) { g.reads == 1 }
        let three = Task { try await s.load() }
        // Time for a question of its own.
        try await Task.sleep(for: .milliseconds(200))
        #expect(g.reads == 1, "\(g.soFar)")
        g.release()
        for t in [one, two, three] { try await t.value }
        #expect(g.reads == 1, "\(g.soFar)")
        try await s.load()
        #expect(g.reads == 2, "a pull asks nothing; \(g.soFar)")
    }

    /// The gateway says that something changed while an answer is on its way: who asks then gets a newer one.
    @Test func aChangeMeanwhileIsAskedAbout() async throws {
        let g = BotChatGateway(), s = store(g)
        g.list = list(bot("gizmo", "bc", words: "Old", at: 1_796_000_000))
        g.holds = true
        let one = Task { try await s.load() }
        try await until("the first question", g) { g.reads == 1 }
        s.noteChange()
        g.list = list(bot("gizmo", "bc", words: "New", at: 1_796_000_060))
        let two = Task { try await s.load() }
        g.release()
        try await one.value
        try await two.value
        #expect(g.reads == 2 && s.lastWords(of: "gizmo") == "New", "\(has(s)); \(g.soFar)")
    }

    /// The demo's one Bot Chat has both, as a real one.
    @Test func theDemoHasThemToo() async throws {
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: "dev.vory.tests.lastsaid." + UUID().uuidString)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick))), s = rt.botChats
        await rt.start()
        defer { Task { await rt.stop() } }
        try await s.load()
        #expect(s.lastWords(of: "gizmo") == "Sounds good. I'll let you know when the backup's done.", "\(has(s))")
        #expect(s.lastActive(of: "gizmo").map { abs($0.timeIntervalSinceNow) < 86_400 } == true, "\(has(s))")
    }
}
