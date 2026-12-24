import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// What the store asks a gateway, answered by the test.
@MainActor final class BotChatGateway {
    enum Answer {
        case json(JSONValue)
        case error(any Error)
        /// Nothing comes back.
        case silence
        static let notFound = Answer.error(HermesAPIError.http(status: 404, detail: "Not Found"))
    }

    /// Each bot's Bot Chat: its id, and the one it goes under now.
    var bots: [(bot: String, id: String, now: String)] = [("gizmo", "bc", "bc")]
    /// What the row of a second bot, "ada", has for its own; nil leaves the key out.
    var ada: JSONValue? = .object(["id": "ada-bc", "resolved_id": "ada-bc", "title": "Bot Chat"])
    /// Instead of those.
    var list: Answer?
    /// By path.
    var paths: [String: Answer] = [:]
    var isOpen = true
    private(set) var reads = 0
    private(set) var asked: [(path: String, bot: String?)] = []
    /// While true, `profiles.list` is answered with what stands now, once `release()` is called; and so is what an id became.
    var holds = false, holdsLookups = false
    private var held: [CheckedContinuation<Void, Never>] = [], heldLookups: [CheckedContinuation<Void, Never>] = []

    func release() { releaseLookups(); holds = false; held.forEach { $0.resume() }; held = [] }
    func releaseLookups() { holdsLookups = false; heldLookups.forEach { $0.resume() }; heldLookups = [] }

    /// What it was asked so far, for a wait that runs out.
    var soFar: String { "profiles.list \(reads) times, \(held.count) held, then \(asked.map(\.path)), \(heldLookups.count) held" }

    var gateway: BotChats.Gateway {
        BotChats.Gateway(list: { _ in
            self.reads += 1
            let answer = self.list ?? .json(self.named)
            if self.holds { await withCheckedContinuation { self.held.append($0) } }
            return try await self.give(answer)
        }, get: { path, bot in
            self.asked.append((path, bot))
            let answer = self.paths[path] ?? .notFound
            if self.holdsLookups { await withCheckedContinuation { self.heldLookups.append($0) } }
            return try await self.give(answer)
        }, isOpen: { self.isOpen })
    }

    private var named: JSONValue {
        var second: [String: JSONValue] = ["name": "ada"]
        second["canonical_session"] = ada
        return .object(["profiles": .array(bots.map { b in
            .object(["name": .string(b.bot), "canonical_session": .object(["id": .string(b.id), "resolved_id": .string(b.now), "title": "Bot Chat"])])
        } + [.object(second)])])
    }

    private func give(_ answer: Answer) async throws -> JSONValue {
        switch answer {
        case .json(let v): return v
        case .error(let e): throw e
        case .silence:
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
    }
}

/// Waits for `done`, 10 s at most. When the time is over, it says what there was by then.
@MainActor private func until(_ seen: @autoclosure () -> String, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(10)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
    if !done() { Issue.record("Waited 10 s. By then: \(seen())", sourceLocation: place) }
}

/// Which chats are a bot's Bot Chat, and that nothing is changed before the gateway said so (#725).
@MainActor
@Suite struct BotChatsTests {
    typealias Refusal = BotChats.Refusal

    private func store(_ g: BotChatGateway, limit: TimeInterval = 10) -> BotChats {
        let s = BotChats()
        s.gateway = g.gateway
        s.limit = limit
        return s
    }

    private func tap(_ s: BotChats, bot: String? = "gizmo") -> ChatTap { ChatTap(epoch: s.epoch, bot: bot, sends: [:]) }

    /// What came of asking for one change; nil when it may be made.
    private func refusal(_ s: BotChats, _ change: BotChats.Change, _ id: String, titles: [String?] = [], bot: String? = "gizmo", tap: ChatTap? = nil) async -> Refusal? {
        do { try await s.allow(change, id, titles: titles, bot: bot, tap: tap ?? self.tap(s)) } catch {
            if let r = error as? Refusal { return r }
            Issue.record("not a refusal: \(error)")
        }
        return nil
    }

    // MARK: What's known

    @Test func nothingIsKnownBeforeTheGatewayAnswered() async {
        let g = BotChatGateway(), s = store(g)
        #expect(s.isBotChat("bc") == nil && s.isBotChat("c1") == nil && s.bot(of: "bc") == nil)
        #expect(await refusal(s, .delete, "c1") == nil)
        #expect(s.isBotChat("bc") == true && s.isBotChat("c1") == false)
        #expect(s.bot(of: "bc") == "gizmo" && s.bot(of: "c1") == nil)
    }

    /// Shortened twice, and its bot renamed: it's a Bot Chat under each id it had.
    @Test func everyIDItHadIsKnown() async {
        let g = BotChatGateway(), s = store(g)
        for (bot, now) in [("gizmo", "bc"), ("gizmo", "bc-2"), ("gadget", "bc-3")] {
            g.bots = [(bot, "bc", now)]
            s.noteChange()
            _ = await refusal(s, .delete, "c1")
        }
        for id in ["bc", "bc-2", "bc-3"] { #expect(s.isBotChat(id) == true && s.bot(of: id) == "gadget") }
        // The gateway keeps another one for the bot now: the old ones are ordinary chats.
        g.bots = [("gadget", "new", "new")]
        s.noteChange()
        #expect(await refusal(s, .delete, "bc-2") == nil)
        #expect(s.isBotChat("bc") == false && s.isBotChat("new") == true)
    }

    /// Every row of the chat list looks here, and is drawn again when something is written.
    @Test func onlyWhatChangedIsWritten() async {
        let g = BotChatGateway(), s = store(g)
        _ = await refusal(s, .delete, "c1")
        final class Told: @unchecked Sendable { var times = 0 }
        let told = Told()
        func look() { withObservationTracking { _ = s.isBotChat("c1"); _ = s.bot(of: "bc") } onChange: { told.times += 1 } }
        look()
        for _ in 0..<3 {
            s.noteChange()
            _ = await refusal(s, .delete, "c1")
        }
        #expect(g.reads == 4)
        #expect(told.times == 0, "the same answer again has every row drawn again")
        g.bots = [("gizmo", "bc", "bc-2")]
        s.noteChange()
        _ = await refusal(s, .delete, "c1")
        #expect(told.times == 1, "a change wasn't told")
    }

    /// An answer without a list of bots is an older gateway's, which keeps no Bot Chats. An error still says nothing.
    @Test func anAnswerWithoutAListOfBotsNamesNone() async {
        let g = BotChatGateway(), s = store(g)
        g.list = .json(.object([:]))
        #expect(await refusal(s, .delete, "c1") == nil)
        // Known now: not even what a "Bot Chat" became is asked.
        #expect(await refusal(s, .delete, "c1", titles: ["Bot Chat"]) == nil)
        #expect(s.isBotChat("c1") == false && g.asked.isEmpty)
        g.list = .error(RPCError(code: 5061, message: "profiles.list failed"))
        s.noteChange()
        #expect(await refusal(s, .delete, "c1") == .unchecked)
    }

    // MARK: How new an answer has to be

    @Test(arguments: [BotChats.Change.rename, .archive, .delete, .move]) func anAnswerFromBeforeAChangeIsReadAgain(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.bots = []
        #expect(await refusal(s, change, "bc") == nil)
        #expect(await refusal(s, change, "bc") == nil)
        #expect(g.reads == 1, "an answer that's new enough was read again")
        g.bots = [("gizmo", "bc", "bc")]
        s.noteChange()
        #expect(await refusal(s, change, "bc") == .botChat(change))
        #expect(g.reads == 2)
    }

    /// One tap for twenty chats, and with each delete the gateway says that its chats changed.
    @Test func oneTapReadsOnce() async {
        let g = BotChatGateway(), s = store(g), tap = tap(s)
        for i in 0..<20 {
            let expected: Refusal? = i == 7 ? .botChat(.delete) : nil
            #expect(await refusal(s, .delete, i == 7 ? "bc" : "c\(i)", tap: tap) == expected)
            s.noteChange()
        }
        #expect(g.reads == 1)
    }

    /// And one that can't be answered waits once.
    @Test func oneTapFailsOnce() async {
        let g = BotChatGateway(), s = store(g, limit: 0.3), tap = tap(s)
        g.list = .silence
        let clock = ContinuousClock(), start = clock.now
        for i in 0..<20 { #expect(await refusal(s, .delete, "c\(i)", tap: tap) == .unchecked) }
        #expect(g.reads == 1)
        #expect(clock.now - start < .seconds(3), "each chat waited anew")
        // The next tap asks again.
        try? await Task.sleep(for: .milliseconds(200))
        g.list = nil
        #expect(await refusal(s, .delete, "c1") == nil)
        #expect(g.reads == 2)
    }

    /// Several chats called "Bot Chat", and what their ids became isn't answered: they wait once together, not each anew.
    @Test func oneTapWaitsOnceForAll() async {
        let g = BotChatGateway(), s = store(g, limit: 0.5), tap = tap(s)
        for i in 0..<8 { g.paths["/api/sessions/old\(i)/latest-descendant"] = .silence }
        let clock = ContinuousClock(), start = clock.now
        for i in 0..<8 { #expect(await refusal(s, .delete, "old\(i)", titles: ["Bot Chat"], tap: tap) == .unchecked) }
        #expect(clock.now - start < .seconds(2), "each chat waited anew: \(clock.now - start)")
        #expect(g.asked.count == 1)
    }

    /// The tap's time is over while a read from before it is still out: no other follows that one.
    @Test func aTapThatIsOverAsksNothingMore() async {
        let g = BotChatGateway(), s = store(g)
        g.holds = true
        s.refresh()
        await until(g.soFar) { g.reads == 1 }
        s.noteChange()
        s.limit = 0.3
        #expect(await refusal(s, .delete, "c1") == .unchecked)
        g.release()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(g.reads == 1)
    }

    /// A read that set out before the tap doesn't know of what came after it.
    @Test func aReadThatIsOutAlreadyIsFollowedByAnother() async {
        let g = BotChatGateway(), s = store(g)
        g.bots = []
        g.holds = true
        s.refresh()
        await until(g.soFar) { g.reads == 1 }
        g.bots = [("gizmo", "bc", "bc")]
        s.noteChange()
        async let said = refusal(s, .delete, "bc")
        for _ in 0..<50 { await Task.yield() }
        g.release()
        #expect(await said == .botChat(.delete))
        #expect(g.reads == 2)
    }

    /// A gateway from before Bot Chats: nothing is held back, and it's asked once for each connection.
    @Test func aGatewayWithoutTheCallKeepsNone() async {
        let g = BotChatGateway(), s = store(g)
        g.list = .error(RPCError(code: RPCError.methodNotFound, message: "unknown method: profiles.list"))
        #expect(await refusal(s, .delete, "bc") == nil)
        for _ in 0..<2 {
            #expect(await refusal(s, .delete, "bc", titles: ["Bot Chat"]) == nil)
            s.noteChange()
        }
        #expect(g.reads == 1 && g.asked.isEmpty)
        #expect(s.isBotChat("bc") == false)
        g.list = nil
        s.noteConnected()
        #expect(await refusal(s, .delete, "bc") == .botChat(.delete))
    }

    // MARK: What an id became

    private let tip = "/api/sessions/old/latest-descendant", itself = "/api/sessions/old"

    /// Called "Bot Chat", under an id the store doesn't know.
    @Test(arguments: [BotChats.Change.delete, .archive]) func anOldIDIsLookedUp(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.paths[tip] = .json(["session_id": "bc"])
        #expect(await refusal(s, change, "old", titles: ["Bot Chat"], bot: "gizmo") == .botChat(change))
        #expect(g.asked.map(\.path) == [tip] && g.asked.map(\.bot) == ["gizmo"])
        // Another chat's, or its own.
        for now in ["c9", "old"] {
            g.paths[tip] = .json(["session_id": .string(now)])
            #expect(await refusal(s, change, "old", titles: ["Bot Chat"]) == nil)
        }
        // It can't be answered.
        g.paths[tip] = .error(HermesAPIError.http(status: 500, detail: "no"))
        #expect(await refusal(s, change, "old", titles: ["Bot Chat"]) == .unchecked)
        s.limit = 0.3
        g.paths[tip] = .silence
        #expect(await refusal(s, change, "old", titles: ["Bot Chat"]) == .unchecked)
    }

    /// Two kinds of 404: the gateway doesn't know the call, or it doesn't have the chat. The same bot is asked for both.
    @Test func aGatewayWithoutTheLookup() async {
        for answer: BotChatGateway.Answer in [.notFound, .error(HermesAPIError.http(status: 405, detail: "")), .error(HermesAPIError.htmlResponse(status: 200)), .json([:])] {
            let g = BotChatGateway(), s = store(g)
            g.paths[tip] = answer
            g.paths[itself] = .json(["id": "old"])
            #expect(await refusal(s, .delete, "old", titles: ["Bot Chat"], bot: "gadget") == nil)
            #expect(g.asked.allSatisfy { $0.bot == "gadget" })
            // It isn't asked for that again on this connection.
            let asked = g.asked.count
            #expect(await refusal(s, .delete, "older", titles: ["Bot Chat"]) == nil)
            #expect(g.asked.count == asked)
        }
        let g = BotChatGateway(), s = store(g)
        #expect(await refusal(s, .delete, "old", titles: ["Bot Chat"]) == nil)
        #expect(g.asked.map(\.path) == [tip, itself])
        // Only that chat is gone: for the next one it's asked.
        #expect(await refusal(s, .delete, "older", titles: ["Bot Chat"]) == nil)
        #expect(g.asked.count == 4)
        // The chat itself can't be asked for.
        g.paths[itself] = .error(HermesAPIError.http(status: 500, detail: "no"))
        #expect(await refusal(s, .delete, "old", titles: ["Bot Chat"]) == .unchecked)
    }

    /// The title is what the chat is called where it was tapped, or on its page.
    @Test func onlyThatTitleIsLookedUp() async {
        let g = BotChatGateway(), s = store(g)
        g.paths[tip] = .json(["session_id": "bc"])
        g.ada = .null
        for titles: [String?] in [["Bot Chat", nil], [nil, "Bot Chat"], ["Logs", "Bot Chat"]] {
            #expect(await refusal(s, .delete, "old", titles: titles) == .botChat(.delete))
        }
        let asked = g.asked.count
        for titles: [String?] in [[], [nil, nil], ["Logs", nil], ["bot chat"], ["Bot Chat 2"]] {
            #expect(await refusal(s, .delete, "old", titles: titles) == nil)
        }
        // Nor for what loses nothing.
        for change in [BotChats.Change.rename, .move] { #expect(await refusal(s, change, "old", titles: ["Bot Chat"]) == nil) }
        // Nor where no bot has a Bot Chat, once that's known.
        g.bots = []
        s.noteChange()
        _ = await refusal(s, .delete, "c1")
        #expect(await refusal(s, .delete, "old", titles: ["Bot Chat"]) == nil)
        #expect(g.asked.count == asked)
    }

    // MARK: A connection that comes up while it's asked

    /// The last connection's gateway didn't know the call. This one's does.
    @Test func whatTheLastConnectionDidNotKnowDoesNotCount() async {
        let g = BotChatGateway(), s = store(g)
        g.list = .error(RPCError(code: RPCError.methodNotFound, message: "unknown method: profiles.list"))
        g.holds = true
        async let said = refusal(s, .delete, "bc")
        await until(g.soFar) { g.reads == 1 }
        g.list = nil
        s.noteConnected()
        g.release()
        #expect(await said == .botChat(.delete))
        #expect(!s.unsupported && s.isBotChat("bc") == true)
    }

    /// The same for what an id became.
    @Test func whatTheLastConnectionDidNotLookUpDoesNotCount() async {
        let g = BotChatGateway(), s = store(g)
        g.paths[tip] = .error(HermesAPIError.http(status: 405, detail: ""))
        g.holdsLookups = true
        async let said = refusal(s, .delete, "old", titles: ["Bot Chat"])
        await until(g.soFar) { g.asked.count == 1 }
        g.paths[tip] = .json(["session_id": "bc"])
        s.noteConnected()
        g.release()
        #expect(await said == .botChat(.delete))
        #expect(g.asked.map(\.path) == [tip, tip])
    }

    /// The read that was out went down with the connection. Its answer never comes, and nobody waits for it.
    @Test func aReadOfTheLastConnectionIsNotWaitedFor() async {
        let g = BotChatGateway(), s = store(g)
        g.holds = true
        async let said = refusal(s, .delete, "bc")
        await until(g.soFar) { g.reads == 1 }
        // Only the first one is held.
        g.holds = false
        let clock = ContinuousClock(), start = clock.now
        s.noteConnected()
        #expect(await said == .botChat(.delete))
        #expect(clock.now - start < .seconds(5), "it waited for the read that was out: \(clock.now - start)")
        #expect(g.reads == 2)
        g.release()
    }

    /// What came of a change that's asked about in a task of its own, and whether that's over.
    @MainActor private final class Asking {
        private(set) var said: Refusal??
        private(set) var work: Task<Void, Never>?
        init(_ ask: @escaping @MainActor () async -> Refusal?) { work = Task { said = .some(await ask()) } }
        /// Whether it's still out after a third of a second, in which nothing it could go by came.
        func stillWaits() async -> Bool {
            for _ in 0..<60 where said == nil { try? await Task.sleep(for: .milliseconds(5)) }
            return said == nil
        }
        func over() async -> Refusal? { await work?.value; return said ?? nil }
    }

    /// The connection is a new one while a chat is asked about. The last one's list, an ordinary one, didn't have the chat: that
    /// says nothing here, so this one's is waited for.
    @Test func aTapThatGoesOnOverAReconnectTakesTheNewList() async {
        let g = BotChatGateway(), s = store(g), path = "/api/sessions/bc/latest-descendant"
        g.bots = []
        g.paths[path] = .json(["session_id": "bc"])
        g.holdsLookups = true
        let delete = Asking { await self.refusal(s, .delete, "bc", titles: ["Bot Chat"]) }
        await until(g.soFar) { s.isKnown && g.asked.count == 1 }
        #expect(s.isBotChat("bc") == false && delete.said == nil)
        g.bots = [("gizmo", "bc", "bc")]
        g.holds = true
        s.noteConnected()
        await until(g.soFar) { g.reads == 2 }
        g.releaseLookups()
        #expect(await delete.stillWaits(), "it went by the last connection's list: \(g.soFar)")
        g.release()
        #expect(await delete.over() == .botChat(.delete))
        #expect(g.reads == 2)
    }

    /// The same for the second of two chats, when the first one was through on the last connection.
    @Test func theNextChatOfATapTakesTheNewListToo() async {
        let g = BotChatGateway(), s = store(g), tap = tap(s)
        g.bots = []
        #expect(await refusal(s, .delete, "c1", tap: tap) == nil)
        g.bots = [("gizmo", "bc", "bc")]
        g.holds = true
        s.noteConnected()
        let delete = Asking { await self.refusal(s, .delete, "bc", tap: tap) }
        #expect(await delete.stillWaits(), "it went by the last connection's list: \(g.soFar)")
        g.release()
        #expect(await delete.over() == .botChat(.delete))
        #expect(g.reads == 2)
    }

    // MARK: A bot the gateway names no Bot Chat for

    private nonisolated static let all: [BotChats.Change] = [.rename, .archive, .delete, .move, .close]

    /// Its row has no `canonical_session`, and another bot's does: a chat of its called "Bot Chat" can be the one.
    @Test(arguments: all) func aBotWithoutTheFieldHoldsThatTitleBack(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = nil
        #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .notSaid)
        #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: nil, tap: tap(s, bot: nil)) == .notSaid, "whose it is isn't known")
        #expect(await refusal(s, change, "c1", titles: ["Logs"], bot: "ada") == nil)
        // Another bot's: that one's is known. And a bot that isn't in the list.
        for bot in ["gizmo", "gadget"] { #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: bot) == nil) }
        // What was known of it still holds.
        g.ada = .object(["id": "ada-bc", "resolved_id": "ada-bc"])
        s.noteChange()
        #expect(await refusal(s, change, "ada-bc", bot: "ada") == .botChat(change))
        g.ada = nil
        s.noteChange()
        #expect(await refusal(s, change, "ada-bc", bot: "ada") == .botChat(change))
    }

    /// No row has the key: an older gateway's, which keeps no Bot Chats, as long as this one never gave it. Once it did, a list
    /// without any isn't that, on the next connection neither.
    @Test func aListWithoutTheFieldIsOldOnlyIfItNeverCame() async {
        let g = BotChatGateway(), s = store(g)
        g.bots = []
        g.ada = nil
        for titles in [[], ["Bot Chat"]] { #expect(await refusal(s, .delete, "c1", titles: titles, bot: "ada") == nil) }
        #expect(g.asked.isEmpty)
        g.ada = .object(["id": "ada-bc", "resolved_id": "ada-bc"])
        s.noteChange()
        #expect(await refusal(s, .delete, "ada-bc", bot: "ada") == .botChat(.delete))
        g.ada = nil
        for connects in [false, true] {
            if connects { s.noteConnected() } else { s.noteChange() }
            #expect(await refusal(s, .delete, "c1", titles: ["Bot Chat"], bot: "ada") == .notSaid)
            #expect(await refusal(s, .delete, "ada-bc", bot: "ada") == .botChat(.delete))
        }
    }

    /// Null: it has none, or the gateway can't say. One called "Bot Chat" stays, and the next tap asks again.
    @Test(arguments: all) func aBotWithNullHoldsThatTitleBack(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        for reads in 1...2 {
            #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .unchecked)
            #expect(g.reads == reads)
        }
        // Not even one made from here gets by.
        s.noteStarted("c1")
        #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .unchecked)
        // It's named by then.
        g.ada = .object(["id": "c1", "resolved_id": "c1"])
        #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .botChat(change))
    }

    /// The gateway's own row of a chat: archived by a person, unless `other` says something else.
    private func archived(_ id: String, _ other: [String: JSONValue] = [:]) -> BotChatGateway.Answer {
        var row: [String: JSONValue] = ["id": .string(id), "archived": 1, "auto_archived": 0, "end_reason": .null]
        for (key, value) in other { row[key] = value }
        return .json(.object(row))
    }

    /// A person archived it: a bot's old one, which goes. By its own row, as it is now, and by nothing else. An end that Hermes
    /// doesn't find again leaves it that way.
    @Test(arguments: all) func anArchivedOneGoes(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        for other: [String: JSONValue] in [[:], ["archived": true, "auto_archived": false], ["end_reason": ""], ["end_reason": "session_reset"]] {
            g.paths["/api/sessions/c1"] = archived("c1", other)
            #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == nil, "\(other)")
        }
        let asked = g.asked.filter { $0.path == "/api/sessions/c1" }
        #expect(asked.count >= 4 && asked.allSatisfy { $0.bot == "ada" })
    }

    /// The idle cleanup put it away: Hermes takes it out again when it's used.
    @Test(arguments: all) func oneTheIdleCleanupArchivedStays(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        for yes: JSONValue in [1, true] {
            g.paths["/api/sessions/c1"] = archived("c1", ["auto_archived": yes])
            #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .unchecked)
        }
        #expect(g.asked.contains { $0.path == "/api/sessions/c1" })
    }

    /// It ended in a crash or the like: Hermes finds it again as the bot's own. After a shortening there's a later part.
    @Test(arguments: all) func oneThatEndedInACrashStays(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        for end: JSONValue in ["agent_close", "ws_orphan_reap", "superseded_by_resume", "startup_orphan_reap", "compression"] {
            g.paths["/api/sessions/c1"] = archived("c1", ["end_reason": end])
            #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .unchecked, "\(end)")
        }
        #expect(g.asked.contains { $0.path == "/api/sessions/c1" })
    }

    /// Not archived, or the row doesn't say who did it, or there's no row in time.
    @Test(arguments: all) func oneWhereItIsNotSaidStays(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        s.limit = 0.3
        let rows: [(what: String, answer: BotChatGateway.Answer)] = [
            ("not archived", archived("c1", ["archived": 0])), ("who is null", archived("c1", ["auto_archived": .null])),
            ("no archived", .json(["id": "c1", "auto_archived": 0, "end_reason": .null])),
            ("no who", .json(["id": "c1", "archived": 1, "end_reason": .null])),
            ("no end", .json(["id": "c1", "archived": 1, "auto_archived": 0])),
            ("no such chat", .notFound), ("an error", .error(HermesAPIError.http(status: 500, detail: "no"))), ("nothing", .silence)
        ]
        for (what, answer) in rows {
            g.paths["/api/sessions/c1"] = answer
            #expect(await refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") == .unchecked, "\(what)")
        }
    }

    /// While its row is read, another tap's list comes in and names this very chat. Archived or not, it stays then.
    @Test(arguments: all) func oneNamedWhileItsRowIsReadStays(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g), row = "/api/sessions/c1"
        g.ada = .null
        g.paths[row] = archived("c1")
        g.holdsLookups = true
        let asking = Asking { await self.refusal(s, change, "c1", titles: ["Bot Chat"], bot: "ada") }
        await until(g.soFar) { g.asked.contains { $0.path == row } }
        g.ada = .object(["id": "c1", "resolved_id": "c1"])
        s.noteChange()
        #expect(await refusal(s, .rename, "c2") == nil)
        #expect(s.isBotChat("c1") == true && asking.said == nil)
        g.releaseLookups()
        #expect(await asking.over() == .botChat(change))
    }

    /// Any other title goes at once: nothing more is asked.
    @Test(arguments: all) func anotherTitleGoesWithNull(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        g.ada = .null
        for titles: [String?] in [["Logs"], [nil], ["bot chat"], ["Bot Chat 2"]] { #expect(await refusal(s, change, "c1", titles: titles, bot: "ada") == nil) }
        #expect(g.reads == 1 && g.asked.isEmpty)
    }

    /// One that was known and comes back as null still is, whatever it's called; and it goes once it's archived.
    @Test(arguments: all) func aKnownOneStaysKnownWithNull(change: BotChats.Change) async {
        let g = BotChatGateway(), s = store(g)
        #expect(await refusal(s, change, "ada-bc", bot: "ada") == .botChat(change))
        g.ada = .null
        s.noteChange()
        g.paths["/api/sessions/ada-bc"] = archived("ada-bc", ["archived": 0])
        for titles: [String?] in [[], ["Bot Chat"], ["Logs"]] { #expect(await refusal(s, change, "ada-bc", titles: titles, bot: "ada") == .botChat(change)) }
        #expect(s.isBotChat("ada-bc") == true && s.bot(of: "ada-bc") == "ada")
        g.paths["/api/sessions/ada-bc"] = archived("ada-bc")
        #expect(await refusal(s, change, "ada-bc", bot: "ada") == nil)
        // Its bot has a new one: that one stays, archived or not.
        g.ada = .object(["id": "c1", "resolved_id": "c1"])
        g.paths["/api/sessions/c1"] = archived("c1")
        s.noteChange()
        #expect(await refusal(s, change, "c1", bot: "ada") == .botChat(change))
    }

    /// A Close asks then, also with a new answer, and says why the chat stays.
    @Test func aCloseAsksForThatTitleThen() async {
        let g = BotChatGateway(), s = store(g)
        _ = await refusal(s, .delete, "c1")
        #expect(s.closing("ada-bc", title: "Bot Chat", bot: "ada") == .stays && s.closing("c1", title: "Bot Chat", bot: "ada") == .goes)
        let silences: [(row: JSONValue?, why: Refusal)] = [(nil, .notSaid), (.null, .unchecked)]
        for (row, why) in silences {
            g.ada = row
            s.noteChange()
            _ = await refusal(s, .delete, "c2", bot: "ada")
            #expect(s.closing("c1", title: "Bot Chat", bot: "ada") == .asks && s.closing("ada-bc", title: "Bot Chat", bot: "ada") == .asks)
            #expect(s.closing("c1", title: "Logs", bot: "ada") == .goes && s.closing("c1", title: "New chat", bot: "ada") == .goes)
            #expect(s.closing("c1", title: "Bot Chat", bot: "gizmo") == .goes)
            #expect(await s.whyNotClose("c1", title: "Bot Chat", bot: "ada", tap: tap(s)) == why)
            #expect(await s.whyNotClose("ada-bc", title: "Bot Chat", bot: "ada", tap: tap(s)) == .botChat(.close))
        }
        g.isOpen = false
        #expect(await s.whyNotClose("ada-bc", title: "Bot Chat", bot: "ada", tap: tap(s)) == .botChat(.close))
    }

    // MARK: Rename

    /// A chat made from here (Siri's) gets its name without a read, unless the gateway named it a Bot Chat.
    @Test func aChatMadeHereIsNamedAtOnce() async {
        let g = BotChatGateway(), s = store(g)
        s.noteStarted("mine"); s.noteStarted("bc")
        #expect(await refusal(s, .rename, "mine") == nil)
        #expect(g.reads == 0)
        #expect(await refusal(s, .rename, "c1") == nil)
        #expect(g.reads == 1)
        #expect(await refusal(s, .rename, "bc") == .botChat(.rename))
    }

    // MARK: Close

    @Test func aCloseAsksOnlyWhereItHasTo() async {
        let g = BotChatGateway(), s = store(g)
        s.noteStarted("mine")
        func closings() -> [BotChats.Closing] {
            [s.closing("bc", title: "Bot Chat"), s.closing("c1", title: "Bot Chat"), s.closing("c1", title: ""), s.closing("c1", title: "New chat"),
             s.closing("c1", title: "Logs"), s.closing("mine", title: "New chat"), s.closing("", title: "")]
        }
        // Nothing is known.
        #expect(closings() == [.asks, .asks, .asks, .asks, .goes, .goes, .goes])
        #expect(g.reads == 0, "looking asked the gateway")
        // The answer is new enough.
        _ = await refusal(s, .delete, "c1")
        #expect(closings() == [.stays, .goes, .goes, .goes, .goes, .goes, .goes])
        // It's old: what was one still is.
        s.noteChange()
        #expect(closings() == [.stays, .asks, .asks, .asks, .goes, .goes, .goes])
    }

    @Test func whatHasToBeAskedStaysOnlyWithAReason() async {
        let g = BotChatGateway(), s = store(g, limit: 0.3)
        #expect(await s.whyNotClose("bc", title: "Bot Chat", tap: tap(s)) == .botChat(.close))
        #expect(await s.whyNotClose("c1", title: "Bot Chat", tap: tap(s)) == nil)
        for list: BotChatGateway.Answer in [.silence, .error(SocketError.notConnected)] {
            g.list = list
            s.noteChange()
            #expect(await s.whyNotClose("c1", title: "Bot Chat", tap: tap(s)) == .unchecked)
            #expect(await s.whyNotClose("c1", title: "New chat", tap: tap(s)) == nil)
        }
        // With no connection there's no wait.
        g.isOpen = false
        s.limit = 10
        g.list = .silence
        let reads = g.reads
        #expect(await s.whyNotClose("c1", title: "Bot Chat", tap: tap(s)) == .unchecked)
        #expect(await s.whyNotClose("c1", title: "", tap: tap(s)) == nil)
        #expect(g.reads == reads)
    }

    // MARK: The words

    @Test func theWords() {
        #expect(Refusal.unchecked.localizedDescription == "Vory couldn't check whether this is a Bot Chat, so nothing was changed. Try again.")
        #expect(Refusal.notSaid.localizedDescription == "Vory couldn't check whether this is a Bot Chat, so nothing was changed.")
        #expect(Refusal.writtenIn.localizedDescription == "This chat wasn't deleted, because something new was sent in it.")
        #expect(PinSupport.reason(Refusal.botChat(.archive)) == "A Bot Chat can't be archived here.")
        #expect(PinSupport.reason(Refusal.botChat(.delete)) == "A Bot Chat can't be deleted here.")
        #expect(ProjectMover.words(stayed: [], of: 3) == nil)
        #expect(ProjectMover.words(stayed: ["Bot Chat"], of: 1) == "A Bot Chat can't be moved to a project.")
        #expect(ProjectMover.words(stayed: ["Bot Chat"], of: 3) == "\u{201C}Bot Chat\u{201D} stayed where it is. A Bot Chat can't be moved to a project.")
        #expect(ProjectMover.words(stayed: ["Bot Chat", "Bot Chat"], of: 3) == "2 chats stayed where they are. A Bot Chat can't be moved to a project.")
        for how in [Refusal.unchecked, .notSaid] {
            #expect(ProjectMover.why(how, of: 1, went: false) == how.errorDescription)
            #expect(ProjectMover.why(how, of: 2, went: false) == "Vory couldn't check whether one of these is a Bot Chat, so they weren't moved.")
            #expect(ProjectMover.why(how, of: 2, went: true) == "Vory couldn't check whether one of these is a Bot Chat, so not all of them were moved.")
        }
        #expect(ProjectMover.why(ProjectsStore.MoveError.busy("Logs"), of: 2, went: true) == "Logs is running. Move it when the reply ends.")
    }

    // MARK: The Watch

    @Test func theWatchReadsChatsAndChangesNone() {
        func changes(_ method: String, _ path: String) -> Bool {
            RelayWire.changesAChat(RelayedRequest(method: method, path: path, query: [], body: nil, contentType: nil, authenticated: true))
        }
        for path in ["/api/sessions", "/api/sessions/c1", "/api/sessions/search", "/api/sessions/c1/messages"] {
            #expect(!changes("GET", path) && !changes("head", path))
        }
        #expect(!changes("POST", "/api/files/upload") && !changes("DELETE", "/api/files"))
        for path in ["/api/sessions/c1", "/api//sessions/c1", "/api/./sessions/c1", "/API/Sessions/c1", "/api/%73essions/c1", "/api%2Fsessions%2Fc1",
                     "/api/files/%2e%2e/sessions/c1", "/api/sessions", "/api/%zz"] {
            #expect(changes("DELETE", path) && changes("PATCH", path) && changes("post", path), "\(path) is passed on")
        }
    }
}

// MARK: - The changes themselves

/// The HTTP side of a gateway inside the test: by host, so that tests don't see each other's.
final class ChatHTTP: URLProtocol {
    final class Log: @unchecked Sendable {
        struct Asked: Equatable { var method: String, path: String, bot: String?, body: JSONValue? }
        private let lock = NSLock()
        private var all: [Asked] = []
        private var refusing = false
        func note(_ a: Asked) -> Int { lock.withLock { all.append(a); return refusing ? 409 : 200 } }
        func refuse() { lock.withLock { refusing = true } }
        /// The bots that were asked for this, in order.
        func reads(_ path: String) -> [String] { lock.withLock { all.filter { $0.method == "GET" && $0.path == path }.map { $0.bot ?? "nobody" } } }
        /// What was asked to be changed.
        var changes: [Asked] { lock.withLock { all.filter { $0.method != "GET" } } }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var logs: [String: Log] = [:]
    static func log(_ host: String) -> Log { lock.withLock { let l = Log(); logs[host] = l; return l } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let host = url.host(), let log = Self.lock.withLock({ Self.logs[host] }) else { return }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        let method = request.httpMethod ?? "GET", body = data.isEmpty ? nil : try? JSONDecoder().decode(JSONValue.self, from: data)
        let asked = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value
        let took = log.note(.init(method: method, path: url.path, bot: asked ?? body?["profile"]?.stringValue, body: body))
        // Hermes from before the fence: no snapshot to ask for.
        let status = method == "GET" ? 404 : took
        guard let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((status == 200 ? #"{"ok": true}"# : #"{"detail": "session_busy"}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Set in the task that a test runs its own move in: what other tests say at the same time isn't its.
private enum OwnMove { @TaskLocal static var isUnderWay = false }

/// Each change through the runtime (#725): asked about first, and only then closed, sent and forgotten.
@MainActor
@Suite struct BotChatChangesTests {
    private struct Page {
        let rt: GatewayRuntime, store: BotChatGateway, http: ChatHTTP.Log
        var changes: [String] { http.changes.map { "\($0.method) \($0.path) \($0.bot ?? "-")" } }
        /// What there was so far, for a wait that runs out.
        @MainActor var soFar: String {
            "\(store.soFar); changes \(changes); open \(rt.chats.map { "\($0.storedID) \($0.title), sent \($0.sendsBegun), \($0.banner ?? "no banner")" })"
        }
    }

    private func page(pipe: @escaping @Sendable (URLRequest, URLSession?) -> any GatewayFramePipe = GatewayTransport.network.makeFramePipe) throws -> Page {
        let host = "h-\(UUID().uuidString.lowercased()).example.test", suite = "dev.vory.tests.botchats." + UUID().uuidString
        let http = ChatHTTP.log(host)
        let transport = GatewayTransport(makeHTTPSession: {
            let c = URLSessionConfiguration.ephemeral
            c.protocolClasses = [ChatHTTP.self]
            return URLSession(configuration: c)
        }, makeFramePipe: pipe, isInProcess: true)
        // Not started: nothing goes to a network. `pipe` is for a test that has the socket come up.
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://\(host)"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: []), transport: transport)
        rt.selectedProfile = "ada"
        // What starting it would do, so that a move finds its way.
        rt.projects.attach(rt)
        let store = BotChatGateway()
        rt.botChats.gateway = store.gateway
        return Page(rt: rt, store: store, http: http)
    }

    /// A page with a socket that's up, answered in process, and the store's first answer in: `list`, or the usual one.
    private func connected(_ list: BotChatGateway.Answer? = nil) async throws -> Page {
        let p = try page(pipe: GatewayTransport.demo(DemoGateway(pace: .quick)).makeFramePipe)
        p.store.list = list
        await p.rt.socket.connect()
        await until("open \(p.rt.socketState.isOpen); \(p.soFar)") { p.rt.socketState.isOpen && p.rt.botChats.isKnown }
        try #require(p.rt.socketState.isOpen && p.rt.botChats.isKnown && p.store.reads == 1, "NOT TESTED: never connected, or read more than once: \(p.soFar)")
        return p
    }

    /// Its connection is gone, and no other comes up. By then `c1` is ada's Bot Chat.
    private func drop(_ p: Page) async throws {
        p.store.list = nil
        p.store.ada = .object(["id": "c1", "resolved_id": "c1", "title": "Bot Chat"])
        p.store.isOpen = false
        await p.rt.socket.disconnect()
        await until("open \(p.rt.socketState.isOpen); \(p.soFar)") { !p.rt.socketState.isOpen }
        try #require(!p.rt.socketState.isOpen, "NOT TESTED: the connection stayed")
    }

    /// Open here, as if it had been opened from the list.
    private func open(_ id: String, _ title: String, of bot: String = "ada", in p: Page) -> ChatSession {
        let c = ChatSession(runtime: p.rt, storedID: id, title: title, profile: bot)
        c.gatewayStandIn = { _, _ in .object([:]) }
        p.rt.registry.add(c)
        return c
    }

    private func refusal(_ change: () async throws -> Void) async -> BotChats.Refusal? {
        do { try await change() } catch { return error as? BotChats.Refusal }
        return nil
    }

    @MainActor private final class Count { var n = 0 }
    /// A wait that ends when the test says so, canceled or not.
    @MainActor private final class Second {
        private(set) var waiting: [CheckedContinuation<Void, Never>] = []
        func over() async { await withCheckedContinuation { waiting.append($0) } }
        func end() { let all = waiting; waiting = []; for w in all { w.resume() } }
    }

    // MARK: Delete

    @Test func aChatIsClosedAndDeletedAfterTheYes() async throws {
        let p = try page(), c = open("c1", "Logs", in: p)
        p.store.holds = true
        let tap = p.rt.chatTap()
        let delete = Task { try await p.rt.deleteChat("c1", title: "Logs", profile: nil, tap: tap) }
        await until(p.soFar) { p.store.reads == 1 }
        #expect(p.rt.chatForStored("c1") === c && p.changes.isEmpty, "something was done before the gateway answered")
        p.store.release()
        try await delete.value
        #expect(p.rt.chatForStored("c1") == nil)
        #expect(p.changes == ["DELETE /api/sessions/c1 ada"])
    }

    @Test func aBotChatIsNotDeleted() async throws {
        let p = try page(), c = open("bc", "Bot Chat", in: p)
        func delete() async -> BotChats.Refusal? {
            await refusal { try await p.rt.deleteChat("bc", title: "Bot Chat", profile: "gizmo", tap: p.rt.chatTap()) }
        }
        // Unread, then read.
        for _ in 0..<2 { #expect(await delete() == .botChat(.delete)) }
        p.rt.botChats.limit = 0.3
        for list: BotChatGateway.Answer in [.silence, .error(SocketError.notConnected)] {
            p.store.list = list
            p.rt.botChats.noteChange()
            #expect(await delete() == .unchecked)
        }
        #expect(p.changes.isEmpty)
        #expect(p.rt.chatForStored("bc") === c, "it was closed")
        // A gateway without the call keeps no Bot Chats.
        p.store.list = .error(RPCError(code: RPCError.methodNotFound, message: "unknown method: profiles.list"))
        p.rt.botChats.noteChange()
        #expect(await delete() == nil)
        #expect(p.changes == ["DELETE /api/sessions/bc gizmo"])
    }

    /// The title on the open chat's page counts, too.
    @Test func theOpenChatsTitleIsLookedAt() async throws {
        let p = try page()
        _ = open("old", "Bot Chat", of: "gizmo", in: p)
        p.store.paths["/api/sessions/old/latest-descendant"] = .json(["session_id": "bc"])
        #expect(await refusal { try await p.rt.deleteChat("old", title: nil, profile: "gizmo", tap: p.rt.chatTap()) } == .botChat(.delete))
        #expect(p.changes.isEmpty)
    }

    /// Another bot is picked while the gateway is asked: every question and the delete stay with the one picked at the tap.
    @Test func theBotIsTheOneOfTheTap() async throws {
        let p = try page()
        p.store.paths["/api/sessions/old"] = .json(["id": "old"])
        p.store.holds = true
        let tap = p.rt.chatTap()
        let delete = Task { try await p.rt.deleteChat("old", title: "Bot Chat", profile: nil, tap: tap) }
        p.rt.selectedProfile = "gizmo"
        await until(p.soFar) { p.store.reads == 1 }
        p.store.release()
        try await delete.value
        #expect(p.store.asked.map(\.path) == ["/api/sessions/old/latest-descendant", "/api/sessions/old"])
        #expect(p.store.asked.allSatisfy { $0.bot == "ada" })
        #expect(p.changes == ["DELETE /api/sessions/old ada"])
    }

    /// The chat is open beside the list, and something is sent in it while its delete waits.
    @Test func aChatWrittenInMeanwhileIsNotDeleted() async throws {
        let p = try page(), c = open("c1", "Logs", in: p)
        // What was sent before the tap doesn't count.
        _ = await c.send("/title")
        p.store.holds = true
        p.rt.botChats.noteChange()
        let tap = p.rt.chatTap(), reads = p.store.reads
        let delete = Task { await refusal { try await p.rt.deleteChat("c1", title: "Logs", profile: nil, tap: tap) } }
        await until(p.soFar) { p.store.reads == reads + 1 }
        Task { _ = await c.send("One more thing") }
        await until(p.soFar) { c.sendsBegun == 2 }
        p.store.release()
        #expect(await delete.value == .writtenIn)
        #expect(p.changes.isEmpty && p.rt.chatForStored("c1") === c)
        // The next tap deletes it.
        try await p.rt.deleteChat("c1", title: "Logs", profile: nil, tap: p.rt.chatTap())
        #expect(p.changes == ["DELETE /api/sessions/c1 ada"])
    }

    /// With no connection nothing is deleted, and that's true of the list too: the row is back with the refusal, not with the
    /// next read, which doesn't come (#1004). Also among a search's results.
    @Test func aDeleteWithoutAConnectionLeavesTheRow() async throws {
        let p = try page(), here = p.rt.connection.id
        p.store.list = .error(SocketError.notConnected)
        p.store.isOpen = false
        let rows = [StoredSession(id: "c1", title: "Logs", profile: "ada"), StoredSession(id: "c2", title: "Disk", profile: "ada")]
        var list = rows, found = rows, dropped = DroppedChats()
        let taken = TakenRows(["c1"], from: &list, &found, &dropped, on: here, search: "s")
        #expect(list.map(\.id) == ["c2"] && found.map(\.id) == ["c2"])
        #expect(await refusal { try await p.rt.deleteChat("c1", title: "Logs", profile: "ada", tap: p.rt.chatTap()) } == .unchecked)
        taken.putBack("c1", to: &list, &found, &dropped, listOf: here, bots: .one("ada"), needsYou: false, resultsOf: here, search: "s")
        #expect(list.map(\.id).sorted() == ["c1", "c2"] && found.map(\.id).sorted() == ["c1", "c2"])
        // Nothing filters it out of the next read.
        #expect(dropped.filter(rows, on: here) == rows && p.changes.isEmpty)
    }

    /// A row of any kept list says no bot, and its Delete question opens. Meanwhile the first list is read, without a name as
    /// the gateway hasn't named its bots yet. The chat counted as read that way too, and its delete went to the bot in use.
    @Test func aChatOfUnknownBotIsNotDeletedWhenTheFirstListComesDuringItsQuestion() async throws {
        let p = try page()
        var rows = [StoredSession(id: "c1", title: "Logs")], readFor: ListedBots?
        let one = ChosenChats(rows[0], readFor: readFor), several = ChosenChats(["c1"], in: rows, readFor: readFor) { _ in false }
        // The first list has a chat of that id as well.
        rows = [StoredSession(id: "c1", title: "Logs"), StoredSession(id: "c2", title: "Disk")]
        readFor = .nameless
        let now = ChosenChats(["c1"], in: rows, readFor: readFor) { _ in false }
        #expect(now.owned(now: .nameless).map { $0.owner } == [.nameless])
        let answered = several.still(in: now)
        #expect(answered.id == ["c1"])
        func delete(_ chats: ChosenChats) async -> [any Error] {
            var failed: [any Error] = []
            for (s, owner) in chats.owned(now: .nameless) {
                do { try await p.rt.deleteChat(s.id, title: s.title, profile: owner.name(), tap: p.rt.chatTap()) } catch { failed.append(error) }
            }
            return failed
        }
        for asked in [one, several, answered] {
            let failed = await delete(asked)
            #expect(failed.count == 1 && failed.allSatisfy { $0 is RowOwner.NotKnown })
        }
        #expect(p.changes.isEmpty)
        // The control: a chat that says its bot is deleted there.
        #expect(await delete(ChosenChats(StoredSession(id: "c1", title: "Logs", profile: "ada"), readFor: nil)).isEmpty)
        #expect(p.changes == ["DELETE /api/sessions/c1 ada"])
    }

    // MARK: A chat that isn't yet what it becomes

    /// Its attach comes in: another id, another title.
    private func attach(_ c: ChatSession, as id: String, _ title: String) async {
        await c.apply(snapshot: .object(["session_id": "live", "stored_session_id": .string(id), "running": false,
                                         "info": .object(["title": .string(title)]), "messages": .array([])]))
    }

    enum Way: CaseIterable, Sendable { case delete, archive, rename, move, close }

    /// It's still opening at the tap, under an id that says nothing. While the gateway is asked it turns out to be the Bot Chat.
    @Test(arguments: Way.allCases) func aChatThatBecomesTheBotChatMeanwhileStaysAsItIs(way: Way) async throws {
        let p = try page(), c = open("old", way == .close ? "New chat" : "Logs", in: p), closed = Count(), tap = p.rt.chatTap()
        p.store.holds = true
        let change = Task { () -> String? in
            switch way {
            case .delete: return await refusal { try await p.rt.deleteChat("old", title: "Logs", profile: nil, tap: tap) }?.errorDescription
            case .archive: return await refusal { try await p.rt.archiveChat("old", title: "Logs", profile: nil, unpin: true, tap: tap) }?.errorDescription
            case .rename: return await c.rename("Mine") ? "renamed" : c.banner
            case .move: return try? await p.rt.projects.move(["old"], to: nil, tap: tap).stayed.joined()
            case .close:
                p.rt.closeChat(c) { closed.n += 1 }
                await until(p.soFar) { !c.isAskedToClose }
                return c.banner
            }
        }
        await until(p.soFar) { p.store.reads == 1 }
        await attach(c, as: "bc", "Bot Chat")
        p.store.release()
        let said = await change.value
        switch way {
        case .delete: #expect(said == "A Bot Chat can't be deleted here.")
        case .archive: #expect(said == "A Bot Chat can't be archived here.")
        case .rename: #expect(said == "A Bot Chat keeps its name.")
        case .move: #expect(said == "old", "it didn't stay")
        case .close: #expect(said == "A Bot Chat can't be closed here.")
        }
        #expect(p.changes.isEmpty && closed.n == 0 && p.rt.chatForStored("bc") === c && c.title == "Bot Chat")
    }

    /// Only its title comes, under an id the store doesn't know: before a delete or an archive that one is looked up as well.
    @Test func aChatThatGetsTheTitleMeanwhileIsLookedUp() async throws {
        let p = try page(), c = open("old", "Logs", of: "gizmo", in: p), tap = p.rt.chatTap()
        p.store.paths["/api/sessions/older/latest-descendant"] = .json(["session_id": "bc"])
        p.store.holds = true
        let delete = Task { await refusal { try await p.rt.deleteChat("old", title: "Logs", profile: "gizmo", tap: tap) } }
        await until(p.soFar) { p.store.reads == 1 }
        await attach(c, as: "older", "Bot Chat")
        p.store.release()
        #expect(await delete.value == .botChat(.delete))
        #expect(p.changes.isEmpty && p.store.asked.map(\.path) == ["/api/sessions/older/latest-descendant"])
    }

    /// An ordinary one with a new id by then: the change is made under that one, not under the one it had.
    @Test func aChangeGoesToTheIDTheChatHasByThen() async throws {
        let p = try page()
        for (n, archive) in [true, false].enumerated() {
            let c = open("old", "Logs", in: p)
            p.store.holds = true
            p.rt.botChats.noteChange()
            let tap = p.rt.chatTap(), reads = p.store.reads
            let change = Task {
                if archive { try await p.rt.archiveChat("old", title: "Logs", profile: nil, unpin: false, tap: tap) }
                else { try await p.rt.deleteChat("old", title: "Logs", profile: nil, tap: tap) }
            }
            await until(p.soFar) { p.store.reads == reads + 1 }
            await attach(c, as: "new\(n)", "Logs")
            p.store.release()
            try await change.value
            #expect(p.rt.chats.contains(where: { $0 === c }) == archive)
            if archive { p.rt.closeChat(c) }
        }
        #expect(p.changes == ["PATCH /api/sessions/new0 ada", "DELETE /api/sessions/new1 ada"])
    }

    // MARK: Two bots with a chat under one id

    /// The other bot's chat stands open under the same id, and first: its attach brought that id only now. This one's can stand
    /// open too, or only in the list.
    private func openTwice(own isOpen: Bool, in p: Page) async throws -> (theirs: ChatSession, own: ChatSession?) {
        let theirs = open("before", "Theirs", of: "gizmo", in: p), own = isOpen ? open("shared", "Logs", in: p) : nil
        await attach(theirs, as: "shared", "Theirs")
        try #require(p.rt.chats.map(\.profileName) == (isOpen ? ["gizmo", "ada"] : ["gizmo"]) && p.rt.chats.allSatisfy { $0.storedID == "shared" })
        return (theirs, own)
    }

    @Test(arguments: [true, false]) func aDeleteLeavesTheOtherBotsChatOpen(ownIsOpen: Bool) async throws {
        let p = try page(), (theirs, _) = try await openTwice(own: ownIsOpen, in: p)
        try await p.rt.deleteChat("shared", title: "Logs", profile: "ada", tap: p.rt.chatTap())
        #expect(p.rt.chats.map(\.profileName) == ["gizmo"] && p.rt.chats.first === theirs, "\(p.soFar)")
        #expect(p.changes == ["DELETE /api/sessions/shared ada"])
    }

    /// Something was sent in the other bot's chat since the tap: that says nothing about this one.
    @Test func whatIsSentInTheOtherBotsChatHoldsNoDeleteUp() async throws {
        let p = try page(), (theirs, own) = try await openTwice(own: true, in: p), tap = p.rt.chatTap()
        _ = await theirs.send("hello")
        try #require(theirs.sendsBegun == 1 && own?.sendsBegun == 0)
        #expect(await refusal { try await p.rt.deleteChat("shared", title: "Logs", profile: "ada", tap: tap) } == nil, "\(p.soFar)")
        #expect(p.rt.chats.map(\.profileName) == ["gizmo"] && p.changes == ["DELETE /api/sessions/shared ada"], "\(p.soFar)")
    }

    /// The other bot's chat gets a new id while the gateway is asked. This one's is still the one it had.
    @Test(arguments: [false, true]) func theOtherBotsNewIDIsNotThisChats(archive: Bool) async throws {
        let p = try page(), (theirs, _) = try await openTwice(own: false, in: p), tap = p.rt.chatTap()
        p.store.holds = true
        let change = Task {
            if archive { try await p.rt.archiveChat("shared", title: "Logs", profile: "ada", unpin: false, tap: tap) }
            else { try await p.rt.deleteChat("shared", title: "Logs", profile: "ada", tap: tap) }
        }
        await until(p.soFar) { p.store.reads == 1 }
        await attach(theirs, as: "later", "Theirs")
        p.store.release()
        try await change.value
        #expect(p.changes == ["\(archive ? "PATCH" : "DELETE") /api/sessions/shared ada"], "\(p.soFar)")
        #expect(p.rt.chats.first === theirs, "\(p.soFar)")
    }

    /// Nor is its title.
    @Test func theOtherBotsTitleIsNotThisChats() async throws {
        let p = try page(), (theirs, _) = try await openTwice(own: false, in: p)
        await attach(theirs, as: "shared", "Bot Chat")
        p.store.ada = .null
        #expect(await refusal { try await p.rt.deleteChat("shared", title: "Logs", profile: "ada", tap: p.rt.chatTap()) } == nil, "\(p.soFar)")
        #expect(p.changes == ["DELETE /api/sessions/shared ada"])
    }

    /// A gateway without named bots sends "" for the bot. Then the id alone says which chats close: also one that's open under the
    /// id this one got meanwhile.
    @Test func withoutABotsNameTheIDSaysWhichChatsClose() async throws {
        let p = try page(), c = open("old", "Logs", in: p)
        _ = open("new", "Logs", in: p)
        p.store.holds = true
        let tap = p.rt.chatTap(), delete = Task { try await p.rt.deleteChat("old", title: "Logs", profile: "", tap: tap) }
        await until(p.soFar) { p.store.reads == 1 }
        await attach(c, as: "new", "Logs")
        try #require(p.rt.chats.map(\.storedID) == ["new", "new"], "NOT TESTED: \(p.soFar)")
        p.store.release()
        try await delete.value
        #expect(p.rt.chats.isEmpty, "\(p.soFar)")
        #expect(p.http.changes.map { "\($0.method) \($0.path)" } == ["DELETE /api/sessions/new"])
    }

    // MARK: Archive, and what isn't asked about

    @Test func anArchiveTakesThePinWithIt() async throws {
        let p = try page()
        #expect(await refusal { try await p.rt.archiveChat("bc", title: "Bot Chat", profile: "gizmo", unpin: true, tap: p.rt.chatTap()) } == .botChat(.archive))
        #expect(p.changes.isEmpty, "the Bot Chat was unpinned")
        try await p.rt.archiveChat("c1", title: "Logs", profile: nil, unpin: true, tap: p.rt.chatTap())
        try await p.rt.archiveChat("c2", title: "Logs", profile: nil, unpin: false, tap: p.rt.chatTap())
        #expect(p.http.changes.map(\.body) == [["archived": true, "pinned": false, "profile": "ada"], ["archived": true, "profile": "ada"]])
    }

    /// A Bot Chat takes a pin, and comes back from the archive.
    @Test func aPinAndAnUnarchiveAskNothing() async throws {
        let p = try page()
        try await p.rt.setPinned(true, chat: "bc", profile: "gizmo")
        try await p.rt.unarchiveChat("bc", profile: "gizmo")
        #expect(p.http.changes.map(\.body) == [["pinned": true, "profile": "gizmo"], ["archived": false, "profile": "gizmo"]])
        #expect(p.store.reads == 0 && p.store.asked.isEmpty)
    }

    /// The gateway's own refusal of a change comes through as it is.
    @Test func theGatewaysRefusalIsItsOwn() async throws {
        let p = try page()
        p.http.refuse()
        await #expect(throws: HermesAPIError.self) { try await p.rt.archiveChat("c1", title: "Logs", profile: nil, unpin: false, tap: p.rt.chatTap()) }
    }

    // MARK: Close

    @Test func aCloseThatNeedsNoAnswerIsDoneAtOnce() async throws {
        let p = try page(), c = open("c1", "Logs", in: p)
        let closed = Count()
        p.rt.closeChat(c) { closed.n += 1 }
        #expect(closed.n == 1 && p.rt.chatForStored("c1") == nil && p.store.reads == 0)
    }

    /// The page stays until the answer is there and says what it waits for, a second tap asks nothing new, and a no is said.
    @Test func aCloseThatHasToAskWaits() async throws {
        let p = try page(), c = open("bc", "Bot Chat", in: p)
        let closed = Count()
        p.store.holds = true
        p.rt.closeChat(c) { closed.n += 1 }
        p.rt.closeChat(c) { closed.n += 1 }
        await until(p.soFar) { p.store.reads == 1 }
        #expect(c.checkingLine == nil)
        await until(p.soFar) { c.checkingLine != nil }
        #expect(c.checkingLine == "Checking this chat…")
        #expect(closed.n == 0 && p.rt.chatForStored("bc") === c)
        p.store.release()
        await until(p.soFar) { c.banner != nil }
        #expect(c.banner == "A Bot Chat can't be closed here.")
        #expect(c.checkingLine == nil && closed.n == 0 && p.rt.chatForStored("bc") === c && p.store.reads == 1)

        // An ordinary one of that name closes, once.
        let other = open("c1", "Bot Chat", in: p)
        p.rt.botChats.noteChange()
        p.rt.closeChat(other) { closed.n += 1 }
        p.rt.closeChat(other) { closed.n += 1 }
        #expect(p.rt.chatForStored("c1") === other)
        await until(p.soFar) { closed.n > 0 }
        #expect(closed.n == 1 && p.rt.chatForStored("c1") == nil && other.banner == nil)
    }

    /// The answer comes in the moment the second is over: the line doesn't come after it, to stand there for good.
    @Test func theWaitingLineDoesNotComeAfterTheAnswer() async throws {
        let p = try page(), c = open("bc", "Bot Chat", in: p), second = Second()
        c.reattachClock = ReattachClock(now: { Date() }, sleep: { _ in await second.over() })
        c.changesAsked = 1
        await until(p.soFar) { second.waiting.count == 1 }
        c.changesAsked = 0
        second.end()
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.checkingLine == nil)

        // With the answer still out it comes, and goes with it.
        c.changesAsked = 1
        await until(p.soFar) { second.waiting.count == 1 }
        second.end()
        await until(p.soFar) { c.checkingLine != nil }
        #expect(c.checkingLine != nil)
        c.changesAsked = 0
        #expect(c.checkingLine == nil)
    }

    /// Something is sent in the chat while its Close waits: it stays open, and nothing is said.
    @Test func aChatWrittenInMeanwhileIsNotClosed() async throws {
        let p = try page(), c = open("c1", "Bot Chat", in: p), closed = Count()
        p.store.holds = true
        p.rt.closeChat(c) { closed.n += 1 }
        await until(p.soFar) { p.store.reads == 1 }
        Task { _ = await c.send("One more thing") }
        await until(p.soFar) { c.sendsBegun == 1 }
        p.store.release()
        await until(p.soFar) { !c.isAskedToClose }
        #expect(!c.isAskedToClose && closed.n == 0 && p.rt.chatForStored("c1") === c)
        #expect(c.banner?.contains("Bot Chat") != true)
        // The next tap closes it.
        p.rt.closeChat(c) { closed.n += 1 }
        #expect(closed.n == 1 && p.rt.chatForStored("c1") == nil)
    }

    /// Left and opened again while its Close waits, it stays open: the person is in it. And one that closed some other way
    /// meanwhile isn't closed a second time, nor is the one opened since under its id.
    @Test func aCloseIsOffOnceTheChatIsOpenedAgainOrGone() async throws {
        let p = try page(), c = open("c1", "Bot Chat", in: p), closed = Count()
        c.cameOnScreen()
        p.store.holds = true
        p.rt.closeChat(c) { closed.n += 1 }
        await until(p.soFar) { p.store.reads == 1 }
        c.wentOffScreen()
        c.cameOnScreen()
        p.store.release()
        await until(p.soFar) { !c.isAskedToClose }
        #expect(closed.n == 0 && p.rt.chatForStored("c1") === c && c.banner == nil)

        p.store.holds = true
        p.rt.botChats.noteChange()
        p.rt.closeChat(c) { closed.n += 1 }
        await until(p.soFar) { p.store.reads == 2 }
        p.rt.closeChat(c)
        let again = open("c1", "Bot Chat", in: p)
        p.store.release()
        await until(p.soFar) { !c.isAskedToClose }
        #expect(closed.n == 0 && p.rt.chatForStored("c1") === again)
    }

    /// Opened without a title, and called "Bot Chat" by the time the gateway can't say: it stays.
    @Test func aCloseGoesByTheTitleTheChatHasByThen() async throws {
        let p = try page(), c = open("c1", "New chat", in: p), closed = Count()
        p.store.list = .error(SocketError.notConnected)
        p.store.holds = true
        p.rt.closeChat(c) { closed.n += 1 }
        await until(p.soFar) { p.store.reads == 1 }
        await attach(c, as: "c1", "Bot Chat")
        p.store.release()
        await until(p.soFar) { !c.isAskedToClose }
        #expect(c.banner == BotChats.Refusal.unchecked.errorDescription)
        #expect(closed.n == 0 && p.rt.chatForStored("c1") === c)
    }

    /// An attach that works takes its own words away, and no others: why the chat stays is still there.
    @Test func theReasonIsStillThereOnceTheChatIsAttached() async throws {
        let p = try page(), c = open("bc", "Bot Chat", in: p)
        _ = await refusal { try await p.rt.botChats.allow(.delete, "c1", bot: nil, tap: p.rt.chatTap()) }
        func attach(works: Bool) async {
            c.gatewayStandIn = { method, _ in
                guard method == "session.resume" else { return .object([:]) }
                guard works else { throw RPCError(code: 4007, message: "session not found") }
                return .object(["session_id": "live", "stored_session_id": "bc", "running": false, "messages": .array([])])
            }
            c.beginResume()
            await c.awaitResume()
        }
        await attach(works: false)
        #expect(c.banner == ChatSession.goneBanner)
        await attach(works: true)
        #expect(c.banner == nil, "the attach's own words stayed")
        await attach(works: false)
        p.rt.closeChat(c) {}
        #expect(c.banner == "A Bot Chat can't be closed here.")
        await attach(works: true)
        #expect(c.resumeError == nil && c.banner == "A Bot Chat can't be closed here.")
    }

    @Test func aDeletedBotsChatsGoWithIt() async throws {
        let p = try page()
        _ = open("bc", "Bot Chat", in: p)
        p.rt.closeChats(ofDeletedBot: "gizmo")
        #expect(p.rt.chats.count == 1)
        p.rt.closeChats(ofDeletedBot: "ada")
        #expect(p.rt.chats.isEmpty && p.store.reads == 0)
    }

    // MARK: Move

    /// While it can't be checked nothing is sent, and a chat that can't be moved ends the move, as before.
    @Test func aMoveThatIsNotCheckedMovesNothing() async throws {
        let suite = "dev.vory.tests.botchats." + UUID().uuidString, gateway = DemoGateway(pace: .quick)
        let rt = GatewayRuntime(connection: .demo, store: ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: []), transport: .demo(gateway))
        await rt.start()
        await rt.projects.refresh()
        let letter = try #require(rt.projects.projects.first { $0.id == "p_letter" }), folder = try #require(letter.startPath)
        let chats = ["20261013_203000_gizmo0", "nowhere", "20261014_091500_gizmo"]
        /// The folder each chat works in, by the demo itself. The store shows only what it has read, and the picked bot's at that.
        func folders() async throws -> [String] {
            let a = await gateway.rest(method: "GET", url: URL(string: "http://\(DemoGateway.host)/api/sessions?archived=include")!, body: Data(), contentType: "")
            let list = try #require((try JSONSerialization.jsonObject(with: a.body) as? [String: Any])?["sessions"] as? [[String: Any]])
            return chats.map { id in list.first { $0["id"] as? String == id }?["cwd"] as? String ?? "none" }
        }
        let first = try await folders()
        try #require(first[1] == "none" && !first.contains(folder), "NOT TESTED: \(first)")
        let store = BotChatGateway(), own = rt.botChats.gateway
        store.list = .error(SocketError.notConnected)
        rt.botChats.gateway = store.gateway
        rt.botChats.noteChange()
        #expect(await refusal { try await rt.projects.move(chats, to: letter, profile: "gizmo") } == .unchecked)
        let unchecked = try await folders()
        #expect(unchecked == first)
        rt.botChats.gateway = own
        await #expect(throws: (any Error).self) { try await rt.projects.move(chats, to: letter, profile: "gizmo") }
        let ended = try await folders()
        #expect(ended == [folder, "none", first[2]])
        await rt.stop()
    }

    /// One bot's move fails. What stayed for being a Bot Chat is said with it, also when it's that very bot's, whose move ended
    /// before it could say so. And the list is read again: another bot's chats may have moved by then.
    @Test func aMoveThatFailsForOneBotStillSaysWhatStayed() async throws {
        let suite = "dev.vory.tests.botchats." + UUID().uuidString
        let rt = GatewayRuntime(connection: .demo, store: ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: []),
                                transport: .demo(DemoGateway(pace: .quick)))
        await rt.start()
        await rt.projects.refresh()
        await until("bots known: \(rt.botChats.isKnown)") { rt.botChats.isKnown }
        let letter = try #require(rt.projects.projects.first { $0.id == "p_letter" })
        let botChat = StoredSession(id: DemoContent.botChatID, title: "Bot Chat", profile: "gizmo")
        let one = [botChat, StoredSession(id: "nowhere", title: "Nowhere", profile: "gizmo")]
        let two = [StoredSession(id: "nowhere", title: "Nowhere", profile: "ada"), botChat, StoredSession(id: "20261013_203000_gizmo0", title: "NAS", profile: "gizmo")]
        let stayed = "\u{201C}Bot Chat\u{201D} stayed where it is. A Bot Chat can't be moved to a project."
        for chats in [one, two] {
            let read = Count()
            // Heard in the task that says it.
            let hears = NotificationCenter.default.addObserver(forName: .hermesSessionsChanged, object: nil, queue: nil) { _ in
                if OwnMove.isUnderWay { MainActor.assumeIsolated { read.n += 1 } }
            }
            let said = await OwnMove.$isUnderWay.withValue(true) { await ProjectMover.move(chats, to: letter, runtime: rt) } ?? ""
            NotificationCenter.default.removeObserver(hears)
            #expect(said.hasSuffix(" " + stayed), "\(chats.count) chats: \(said)")
            #expect(read.n == 1, "\(chats.count) chats: the list was read again \(read.n) times")
        }
        await rt.stop()
    }

    /// The chats that went to a project, by the ids in the calls.
    @MainActor private final class Sent { var ids: [String] = [] }

    /// Takes the calls of the page's moves. `folder` is waited for before the bot's own folder is given.
    private func takeMoves(_ p: Page, _ sent: Sent, folder: Second? = nil) {
        p.rt.projects.gateway?.call = { method, params, _ in
            if method == "config.get" { await folder?.over() }
            if method == "session.workspace.move" { sent.ids.append(params["session_key"]?.stringValue ?? "-") }
            return ["cwd": "/srv"]
        }
    }

    /// The first yes is old by the time the chat goes, since the bot's folder is asked for in between. The open chat gets another id
    /// meanwhile, or turns out to be the Bot Chat. One read of the store's is enough for the whole tap.
    @Test(arguments: [("new", "Logs"), ("bc", "Bot Chat")]) func aMoveIsOfTheChatAsItIsWhenItGoes(id: String, title: String) async throws {
        let p = try page(), c = open("old", "Logs", in: p), folder = Second(), sent = Sent()
        takeMoves(p, sent, folder: folder)
        let move = Task { try await p.rt.projects.move(["old"], to: nil) }
        await until("\(p.soFar); \(folder.waiting.count) waiting for the folder, moved \(sent.ids)") { folder.waiting.count == 1 }
        await attach(c, as: id, title)
        folder.end()
        let done = try await move.value
        #expect(sent.ids == (id == "bc" ? [] : ["new"]))
        #expect(done.moved == (id == "bc" ? [] : ["old"]) && done.stayed == (id == "bc" ? ["old"] : []))
        #expect(p.store.reads == 1)
    }

    /// With Hermes's session authority a move is refused first, where the chat's revision isn't known here, and sent once more. It
    /// became the Bot Chat in between, or it didn't.
    @Test(arguments: [true, false]) func aRefusedMoveAsksBeforeItsSentAgain(becomes: Bool) async throws {
        let p = try page(), c = open("old", "Logs", in: p), sent = Sent()
        p.rt.sessionAuthority = true
        p.rt.projects.gateway?.call = { method, params, _ in
            guard method == "session.mutate" else { return ["cwd": "/srv"] }
            sent.ids.append(params["session_id"]?.stringValue ?? "-")
            guard sent.ids.count == 1 else { return .object([:]) }
            if becomes { await self.attach(c, as: "bc", "Bot Chat") }
            throw RPCError(code: 4001, message: "revision_conflict", data: ["revision": 3, "execution_generation": 1])
        }
        let done = try await p.rt.projects.move(["old"], to: nil)
        #expect(sent.ids == (becomes ? ["old"] : ["old", "old"]))
        #expect(done.moved == (becomes ? [] : ["old"]) && done.stayed == (becomes ? ["old"] : []))
    }

    /// Between the refusal and the second send another connection came up, without the session authority. It doesn't know the call,
    /// which said that this gateway can't move chats at all.
    @Test func aRefusedMoveIsNotSentAgainWithoutTheAuthority() async throws {
        let p = try page(), sent = Sent()
        p.rt.sessionAuthority = true
        p.rt.projects.gateway?.call = { method, params, _ in
            guard method == "session.mutate" else { return ["cwd": "/srv"] }
            sent.ids.append(params["session_id"]?.stringValue ?? "-")
            guard sent.ids.count == 1 else { throw RPCError(code: RPCError.methodNotFound, message: "unknown method: session.mutate") }
            p.rt.sessionAuthority = false
            throw RPCError(code: 4001, message: "revision_conflict", data: ["revision": 3, "execution_generation": 1])
        }
        var said: (any Error)?
        do { _ = try await p.rt.projects.move(["c2"], to: nil, profile: "gizmo") } catch { said = error }
        #expect(sent.ids == ["c2"], "sent again over a connection that doesn't know the call")
        #expect(said as? BotChats.Refusal == .unchecked, "\(said.map { "\($0)" } ?? "nothing")")
        #expect(p.rt.projects.canMove, "Move to Project is gone")
    }

    /// The first of two went, and for the second the gateway has no such call. What went is read again all the same.
    @Test func whatWentIsReadAgainWhenTheNextCannotBeMoved() async throws {
        let p = try page(), sent = Sent()
        p.rt.projects.gateway?.call = { method, params, _ in
            if method.hasPrefix("projects.") { sent.ids.append(method) }
            guard method == "session.workspace.move" else { return ["cwd": "/srv"] }
            sent.ids.append(params["session_key"]?.stringValue ?? "-")
            guard sent.ids.count == 1 else { throw RPCError(code: RPCError.methodNotFound, message: "unknown method: session.workspace.move") }
            return .object([:])
        }
        var said: (any Error)?
        // Not the picked bot's, whose projects would have to be known here first.
        do { _ = try await p.rt.projects.move(["c2", "c3"], to: nil, profile: "gizmo") } catch { said = error }
        #expect(sent.ids == ["c2", "c3", "projects.list"], "\(sent.ids)")
        #expect((said as? ProjectsStore.MoveError)?.errorDescription == ProjectsStore.MoveError.unsupported.errorDescription, "\(said.map { "\($0)" } ?? "nothing")")
    }

    /// The gateway has the session authority by the time the second yes is there, since that one waits for the chat's own row: the
    /// chat goes the way that holds then.
    @Test func aMoveGoesTheWayTheGatewayTakesByThen() async throws {
        let p = try page(), row = StoredSession(id: "c1", title: "Bot Chat", profile: "ada"), folder = Second(), sent = Sent()
        p.store.ada = .null
        // A person archived it, so it may go.
        p.store.paths["/api/sessions/c1"] = .json(["id": "c1", "archived": 1, "auto_archived": 0, "end_reason": .null])
        p.rt.projects.gateway?.call = { method, _, _ in
            if method == "config.get" { await folder.over() }
            if ["session.mutate", "session.workspace.move"].contains(method) { sent.ids.append(method); return .object([:]) }
            return ["cwd": "/srv"]
        }
        let tap = p.rt.chatTap(about: [row]), move = Task { try await p.rt.projects.move(["c1"], to: nil, profile: "ada", tap: tap) }
        await until("\(p.soFar); \(folder.waiting.count) waiting for the folder, moved by \(sent.ids)") { folder.waiting.count == 1 }
        let asked = p.store.asked.count
        p.store.holdsLookups = true
        folder.end()
        await until("\(p.soFar); moved by \(sent.ids)") { p.store.asked.count > asked }
        p.rt.sessionAuthority = true
        p.store.releaseLookups()
        #expect(try await move.value.moved == ["c1"])
        #expect(sent.ids == ["session.mutate"])
    }

    /// Two bots' chats stand open under one id, the other bot's first: its last attach brought that id. The move is fenced by the
    /// revision of its own bot's.
    @Test func aMoveIsFencedByItsOwnBotsChat() async throws {
        let p = try page(), sent = Sent()
        p.rt.sessionAuthority = true
        let theirs = ChatSession(runtime: p.rt, storedID: "before", title: "Theirs", profile: "gizmo")
        theirs.gatewayStandIn = { _, _ in .object([:]) }
        p.rt.registry.add(theirs)
        let own = open("shared", "Own", in: p)
        for (chat, revision) in [(theirs, 9), (own, 4)] {
            await chat.apply(snapshot: .object(["session_id": .string("live-\(revision)"), "stored_session_id": "shared", "running": false,
                                                "revision": .number(Double(revision)), "execution_generation": 1, "messages": .array([])]))
        }
        try #require(p.rt.chats.map(\.storedID) == ["shared", "shared"] && p.rt.chats.first === theirs)
        try #require(theirs.revision == 9 && own.revision == 4)
        p.rt.projects.gateway?.call = { method, params, bot in
            guard method == "session.mutate" else { return ["cwd": "/srv"] }
            sent.ids.append("\(bot ?? "-") \(params["session_id"]?.stringValue ?? "-") \(params["expected_revision"]?.intValue ?? -1)")
            return .object([:])
        }
        #expect(try await p.rt.projects.move(["shared"], to: nil, profile: "ada").moved == ["shared"])
        #expect(sent.ids == ["ada shared 4"])
    }

    /// "This" would name none of several.
    @Test func aMoveOfSeveralSaysThatOneIsNotChecked() async throws {
        let p = try page(), sent = Sent(), chats = ["c1", "c2"].map { StoredSession(id: $0, title: "Logs", profile: "ada") }
        takeMoves(p, sent)
        p.store.list = .error(SocketError.notConnected)
        #expect(await ProjectMover.move(chats, to: nil, runtime: p.rt) == "Vory couldn't check whether one of these is a Bot Chat, so they weren't moved.")
        #expect(await ProjectMover.move([chats[0]], to: nil, runtime: p.rt) == BotChats.Refusal.unchecked.errorDescription)
        #expect(sent.ids.isEmpty)
    }

    /// Two bots' chats, and one bot's can't be checked. Whether the other bot's have gone by then depends on whose turn came
    /// first; either way that's what is said.
    @Test func aMoveForTwoBotsSaysWhetherSomeWent() async throws {
        let p = try page(), sent = Sent()
        takeMoves(p, sent)
        p.store.ada = .null
        let chats = [StoredSession(id: "c1", title: "Bot Chat", profile: "ada"), StoredSession(id: "c2", title: "NAS", profile: "gizmo")]
        let said = await ProjectMover.move(chats, to: nil, runtime: p.rt)
        #expect(sent.ids.isEmpty || sent.ids == ["c2"])
        #expect(said == "Vory couldn't check whether one of these is a Bot Chat, so \(sent.ids.isEmpty ? "they weren't" : "not all of them were") moved.")
    }

    // MARK: A bot the gateway names no Bot Chat for

    /// Each change of a chat called "Bot Chat", by the title each one has: the row's for a delete, an archive and a move, the
    /// page's for a new name and a Close.
    @Test(arguments: Way.allCases) func aChatOfThatTitleStaysWhereItCannotBeChecked(way: Way) async throws {
        let p = try page(), closed = Count(), row = StoredSession(id: "c1", title: "Bot Chat", profile: "ada")
        p.store.ada = .null
        // It's known by then, so that the answer is new enough for a Close.
        _ = await refusal { try await p.rt.botChats.allow(.delete, "c2", bot: "ada", tap: p.rt.chatTap()) }
        let said: String?
        switch way {
        case .delete: said = await refusal { try await p.rt.deleteChat("c1", title: row.title, profile: "ada", tap: p.rt.chatTap()) }?.errorDescription
        case .archive: said = await refusal { try await p.rt.archiveChat("c1", title: row.title, profile: "ada", unpin: true, tap: p.rt.chatTap()) }?.errorDescription
        case .move: said = await ProjectMover.move([StoredSession(id: "c2", title: "Logs", profile: "ada"), row], to: nil, runtime: p.rt)
        case .rename:
            let c = open("c1", "Bot Chat", in: p)
            #expect(await c.rename("Mine") == false)
            said = c.banner
        case .close:
            let c = open("c1", "Bot Chat", in: p)
            p.rt.closeChat(c) { closed.n += 1 }
            await until(p.soFar) { !c.isAskedToClose }
            said = c.banner
        }
        #expect(said == (way == .move ? "Vory couldn't check whether one of these is a Bot Chat, so they weren't moved." : BotChats.Refusal.unchecked.errorDescription))
        #expect(p.changes.isEmpty && closed.n == 0 && p.rt.chats.count == (way == .rename || way == .close ? 1 : 0))
        // A person archived it, it goes.
        guard way != .rename, way != .move else { return }
        p.store.paths["/api/sessions/c1"] = .json(["id": "c1", "archived": 1, "auto_archived": 0, "end_reason": .null])
        switch way {
        case .delete:
            try await p.rt.deleteChat("c1", title: row.title, profile: "ada", tap: p.rt.chatTap())
            #expect(p.changes == ["DELETE /api/sessions/c1 ada"])
        case .archive:
            try await p.rt.archiveChat("c1", title: row.title, profile: "ada", unpin: false, tap: p.rt.chatTap())
            #expect(p.changes == ["PATCH /api/sessions/c1 ada"])
        default:
            let c = try #require(p.rt.chatForStored("c1"))
            p.rt.closeChat(c) { closed.n += 1 }
            await until(p.soFar) { !c.isAskedToClose }
            #expect(closed.n == 1 && p.rt.chatForStored("c1") == nil)
        }
    }

    // MARK: What makes an answer old

    @Test func theGatewaysWordMakesAnAnswerOld() async throws {
        let p = try page(), s = p.rt.botChats
        _ = await refusal { try await s.allow(.delete, "c1", bot: nil, tap: p.rt.chatTap()) }
        #expect(p.store.reads == 1)
        p.rt.handle(batch: [GatewayEvent(type: "sessions.changed", sessionID: "", payload: .object([:]))])
        _ = await refusal { try await s.allow(.delete, "c1", bot: nil, tap: p.rt.chatTap()) }
        #expect(p.store.reads == 2)
    }

    /// Read with each connection, so that a menu knows it before it's opened: once as the app connects, and again on the next.
    @Test func itIsReadWithEachConnection() async throws {
        let suite = "dev.vory.tests.botchats." + UUID().uuidString
        let rt = GatewayRuntime(connection: .demo, store: ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: []),
                                transport: .demo(DemoGateway(pace: .quick)))
        let own = try #require(rt.botChats.gateway), reads = Count()
        rt.botChats.gateway = BotChats.Gateway(list: { reads.n += 1; return try await own.list($0) }, get: own.get, isOpen: own.isOpen)
        await rt.start()
        await until("\(reads.n) reads, open \(rt.socketState.isOpen)") { rt.botChats.isBotChat(DemoContent.botChatID) == true }
        #expect(rt.botChats.isBotChat(DemoContent.botChatID) == true)
        #expect(rt.botChats.bot(of: DemoContent.botChatID) == "gizmo")
        let before = reads.n
        await rt.reconnectNow()
        await until("\(reads.n) reads, \(before) of them before, open \(rt.socketState.isOpen)") { rt.socketState.isOpen && reads.n > before }
        #expect(reads.n > before, "it wasn't read on the new connection")
        await rt.stop()
    }

    // MARK: The connection drops

    /// Between the first yes and the send. What the last connection said doesn't let it go, also not that its gateway has no such
    /// call: a move waits for the next connection and goes out on that one.
    @Test(arguments: [true, false]) func aMoveIsAskedAboutAgainOnceTheConnectionIsGone(hasTheCall: Bool) async throws {
        let p = try await connected(hasTheCall ? nil : .error(RPCError(code: RPCError.methodNotFound, message: "unknown method: profiles.list")))
        let folder = Second(), sent = Sent()
        takeMoves(p, sent, folder: folder)
        let move = Task { try await p.rt.projects.move(["c1"], to: nil) }
        await until("\(p.soFar); \(folder.waiting.count) waiting for the folder, moved \(sent.ids)") { folder.waiting.count == 1 }
        try await drop(p)
        folder.end()
        let done = try await move.value
        #expect(sent.ids == [], "it went by the last connection's answer: \(p.soFar)")
        #expect(done.moved.isEmpty && done.stayed == ["c1"])
    }

    /// The same for the second of two chats of one tap, when the first one was through before.
    @Test func theNextChatOfATapIsAskedAboutAgainOnceTheConnectionIsGone() async throws {
        let p = try await connected(), tap = p.rt.chatTap()
        try await p.rt.archiveChat("c2", title: "Disk", profile: "ada", unpin: false, tap: tap)
        try #require(p.changes == ["PATCH /api/sessions/c2 ada"], "NOT TESTED: the first one didn't go: \(p.soFar)")
        try await drop(p)
        #expect(await refusal { try await p.rt.archiveChat("c1", title: "Logs", profile: "ada", unpin: false, tap: tap) } == .botChat(.archive))
        #expect(p.changes == ["PATCH /api/sessions/c2 ada"], "it went by the last connection's answer")
    }

    /// The list was on its way as the connection went, and it's from before that.
    @Test func aListThatComesInOnceTheConnectionIsGoneDoesNotCount() async throws {
        let p = try await connected()
        p.rt.botChats.noteChange()
        p.store.holds = true
        let archive = Task { await refusal { try await p.rt.archiveChat("c1", title: "Logs", profile: "ada", unpin: false, tap: p.rt.chatTap()) } }
        await until(p.soFar) { p.store.reads == 2 }
        try await drop(p)
        p.store.release()
        #expect(await archive.value == .botChat(.archive))
        #expect(p.changes == [], "it went by the last connection's answer")
    }

    /// A menu shows what's known, however old it is, and nothing is asked for it.
    @Test func whatIsKnownStillShowsOnceTheConnectionIsGone() async throws {
        let p = try await connected()
        try await drop(p)
        #expect(p.rt.botChats.isBotChat("ada-bc") == true && p.rt.botChats.bot(of: "ada-bc") == "ada" && p.rt.botChats.isBotChat("c1") == false)
        #expect(p.store.reads == 1)
    }

    // MARK: The alert

    /// It can come up on another page, so it names the chat; each bot's Bot Chat is called that, so that one's bot too.
    @Test func theAlertNamesTheChat() async throws {
        let p = try page()
        p.rt.profiles = [ProfileInfo(name: "gizmo")]
        let label = try #require(p.rt.profiles.first?.label)
        #expect(ChatListView.named(StoredSession(id: "c1", title: "Logs", profile: "gizmo"), on: p.rt) == "\u{201C}Logs\u{201D}")
        #expect(ChatListView.notArchived(StoredSession(id: "c1", title: "Logs", profile: "gizmo"), on: p.rt) == "Could not archive \u{201C}Logs\u{201D}")
        #expect(ChatListView.notArchived(StoredSession(id: "c1", title: " ", preview: "Clear the logs"), on: p.rt) == "Could not archive the chat")
        #expect(ChatListView.named(StoredSession(id: "bc", title: "Bot Chat", profile: "gizmo"), on: p.rt) == "\(label)\u{2019}s \u{201C}Bot Chat\u{201D}")
        #expect(ChatListView.named(StoredSession(id: "bc", title: "Bot Chat"), on: p.rt) == "\u{201C}Bot Chat\u{201D}")
        _ = await refusal { try await p.rt.botChats.allow(.delete, "c1", bot: nil, tap: p.rt.chatTap()) }
        #expect(ChatListView.named(StoredSession(id: "bc", title: "Bot Chat"), on: p.rt) == "\(label)\u{2019}s \u{201C}Bot Chat\u{201D}")
    }
}

// MARK: - The list's rows meanwhile

/// What the chat list shows of a chat while its change is on its way, and after one that didn't go (#725, #1004).
@MainActor
@Suite struct ChangedRowsTests {
    private let here = UUID()

    private func row(_ id: String, pinned: Bool = false, archived: Bool = false, bot: String? = "ada") -> StoredSession {
        StoredSession(id: id, title: id, archived: archived, pinned: pinned, profile: bot)
    }

    /// The flags the list shows for "c1", when a read has it as it was before any tap.
    private func shown(_ held: HeldRows, on connection: UUID? = nil) -> [Bool?] {
        held.applied(to: [row("c1")], on: connection ?? here).flatMap { [$0.pinned, $0.archived] }
    }

    /// A row moves 250 ms after the tap, once its swipe has closed. A second tap in that time has the row: the first one's
    /// flags don't go over its own.
    @Test func theSecondTapHasTheRow() {
        var held = HeldRows()
        let pin = UUID(), archive = UUID()
        held.begin("c1", pinned: false, archived: false, by: pin, on: here)
        #expect(shown(held) == [false, false])
        held.begin("c1", pinned: false, archived: false, by: archive, on: here)
        let first = held.move("c1", pinned: true, archived: false, by: pin), second = held.move("c1", pinned: false, archived: true, by: archive)
        #expect(!first && second)
        #expect(shown(held) == [false, true])
        // The first one's answer lets go of nothing.
        held.end("c1", by: pin)
        #expect(shown(held) == [false, true])
        held.end("c1", by: archive)
        #expect(shown(held) == [false, false], "the read's own again")
    }

    /// The first tap fails while the second is on its way, and then that one: neither puts back what it saw before it, since
    /// the other touched the row. The list is read again instead.
    @Test func aTapThatFailsBesideAnotherPutsNothingBack() {
        var held = HeldRows()
        let pin = UUID(), archive = UUID(), alone = UUID()
        held.begin("c1", pinned: false, archived: false, by: pin, on: here)
        let first = held.move("c1", pinned: true, archived: false, by: pin)
        held.begin("c1", pinned: true, archived: false, by: archive, on: here)
        let putsBack = held.end("c1", by: pin), second = held.move("c1", pinned: false, archived: true, by: archive)
        #expect(first && second && !putsBack)
        #expect(shown(held) == [false, true])
        let putsBackToo = held.end("c1", by: archive)
        #expect(!putsBackToo)
        // A later one has the row to itself, and another chat's doesn't count.
        held.begin("c2", pinned: false, archived: false, by: pin, on: here)
        held.begin("c1", pinned: false, archived: false, by: alone, on: here)
        let third = held.move("c1", pinned: true, archived: false, by: alone), alonePutsBack = held.end("c1", by: alone)
        #expect(third && alonePutsBack)
    }

    /// The list shows another gateway: what was held goes, and a tap from before writes nothing there.
    @Test func whatIsHeldGoesWithItsGateway() {
        var held = HeldRows()
        let pin = UUID(), there = UUID()
        held.begin("c1", pinned: false, archived: false, by: pin, on: here)
        let moved = held.move("c1", pinned: true, archived: false, by: pin)
        #expect(moved)
        #expect(shown(held) == [true, false] && shown(held, on: there) == [false, false])
        held.follow(there)
        #expect(shown(held) == [false, false] && shown(held, on: there) == [false, false])
        let again = held.move("c1", pinned: true, archived: false, by: pin), putsBack = held.end("c1", by: pin)
        #expect(!again && !putsBack)
    }

    private func ids(_ rows: [StoredSession]) -> [String] { rows.map(\.id).sorted() }

    /// Back where it was taken from, the list and the search's results, and only once each: a read can have brought it back.
    @Test func aRowGoesBackOnce() {
        var list = [row("c1"), row("c2"), row("c3")], found = [row("c2"), row("c3")], dropped = DroppedChats()
        let taken = TakenRows(["c1", "c2"], from: &list, &found, &dropped, on: here, search: "logs")
        #expect(ids(list) == ["c3"] && ids(found) == ["c3"] && dropped.ids == ["c1", "c2"])
        for _ in 0..<2 {
            taken.putBack("c2", to: &list, &found, &dropped, listOf: here, bots: .one("ada"), needsYou: false, resultsOf: here, search: "logs")
            #expect(ids(list) == ["c2", "c3"] && ids(found) == ["c2", "c3"] && dropped.ids == ["c1"])
        }
        // This one wasn't among the results, and a read has it in the list already.
        list.append(row("c1"))
        taken.putBack("c1", to: &list, &found, &dropped, listOf: here, bots: .one("ada"), needsYou: false, resultsOf: here, search: "logs")
        #expect(ids(list) == ["c1", "c2", "c3"] && ids(found) == ["c2", "c3"] && dropped.ids.isEmpty)
    }

    /// Not into another gateway's list, another bot's, or another search's results.
    @Test func aRowGoesBackOnlyWhereItWasTaken() {
        let there = UUID()
        for (listOf, bot, resultsOf, search, wanted) in [(there, "ada", there, "logs", [0, 0]), (here, "gizmo", here, "logs", [0, 1]), (here, "ada", here, "disk", [1, 0])] {
            var list = [row("c1")], found = [row("c1")], dropped = DroppedChats()
            let taken = TakenRows(["c1"], from: &list, &found, &dropped, on: here, search: "logs")
            taken.putBack("c1", to: &list, &found, &dropped, listOf: listOf, bots: .one(bot), needsYou: false, resultsOf: resultsOf, search: search)
            #expect([list.count, found.count] == wanted)
        }
        // All bots are shown.
        var list = [row("c1", bot: nil)], found: [StoredSession] = [], dropped = DroppedChats()
        let taken = TakenRows(["c1"], from: &list, &found, &dropped, on: here, search: "")
        taken.putBack("c1", to: &list, &found, &dropped, listOf: here, bots: .every(["ada", "gizmo"]), needsYou: false, resultsOf: nil, search: "")
        #expect(list.count == 1 && found.isEmpty)
    }

    /// Deleted while the gateway named no bots, and refused once it had, with ada's list on show: the row went into it as one
    /// of ada's, and the next tap on it was sent to ada.
    @Test func aRowWithoutABotDoesNotGoBackIntoABotsList() {
        let cases: [(now: ListedBots, needsYou: Bool, back: Bool)] = [(.nameless, false, true), (.one("ada"), false, false), (.one("ada"), true, false)]
        // An empty name is no name either.
        for bot in [nil, ""] as [String?] {
            for (now, needsYou, back) in cases {
                var list = [row("c1", bot: bot)], found: [StoredSession] = [], dropped = DroppedChats()
                let taken = TakenRows(["c1"], from: &list, &found, &dropped, on: here, search: "")
                taken.putBack("c1", to: &list, &found, &dropped, listOf: here, bots: now, needsYou: needsYou, resultsOf: nil, search: "")
                #expect(list.map(\.profile) == (back ? [bot] : []) && dropped.ids.isEmpty)
            }
        }
    }

    /// A list of one bot has another bot's chat in it while that one needs you, so it's there again after a refused delete too.
    /// Not once it has been answered meanwhile.
    @Test func anotherBotsChatThatNeedsYouGoesBackIntoAListOfOneBot() {
        for needsYou in [true, false] {
            var list = [row("c1"), row("c2", bot: "gizmo")], found: [StoredSession] = [], dropped = DroppedChats()
            let taken = TakenRows(["c2"], from: &list, &found, &dropped, on: here, search: "")
            taken.putBack("c2", to: &list, &found, &dropped, listOf: here, bots: .one("ada"), needsYou: needsYou, resultsOf: nil, search: "")
            #expect(ids(list) == (needsYou ? ["c1", "c2"] : ["c1"]) && dropped.ids.isEmpty)
        }
    }
}
