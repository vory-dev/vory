import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// What became of a chat that was a bot's Bot Chat, and which one took its place (#991).
@MainActor @Suite struct FormerBotChatTests {
    private let path = "/api/sessions/bc/latest-descendant"

    /// "bc" is gizmo's, and then the list names "new" for it. What came after "bc" isn't answered yet.
    private func moved() async throws -> TwoBots {
        let p = try TwoBots()
        try await p.known()
        p.store.holdsLookups = true
        p.store.bots = [("gizmo", "new", "new-2")]
        p.s.noteChange()
        p.s.refresh()
        await p.until { p.store.asked.count == 1 }
        try #require(p.store.asked.map(\.path) == [path] && p.store.asked.map(\.bot) == ["gizmo"] && p.s.bot(of: "new") == "gizmo", "NOT TESTED: \(p.soFar)")
        return p
    }

    /// Put away or deleted: its page can offer the one its bot has now, under the id that one opens with. Not before that's known.
    @Test func aReplacedOneSaysWhichIsTheBotsNow() async throws {
        let p = try await moved()
        #expect(p.s.replacement(of: "bc") == nil && p.s.isBotChat("bc") == true, "it's not known yet")
        p.store.releaseLookups()
        await p.until { p.s.isBotChat("bc") == false }
        let now = try #require(p.s.replacement(of: "bc"), "\(p.soFar)")
        #expect(now.bot == "gizmo" && now.id == "new-2")
        #expect(p.s.replacement(of: "new") == nil && p.s.replacement(of: "c1") == nil && p.s.replacement(of: "ada-bc") == nil)
        // The bot is gone: so is what could be offered.
        p.store.bots = []
        p.s.noteChange()
        _ = await p.refusal("any")
        #expect(p.s.replacement(of: "bc") == nil)
    }

    /// Two bots had one under the same id, and each has another now: each is told of its own.
    @Test func underOneIDEachBotIsToldOfItsOwn() async throws {
        let p = try TwoBots()
        p.store.ada = .object(["id": "bc", "resolved_id": "bc"])
        try await p.known()
        p.store.ada = .object(["id": "ada-new", "resolved_id": "ada-new"])
        p.store.bots = [("gizmo", "new", "new-2")]
        p.s.noteChange()
        p.s.refresh()
        await p.until { p.s.isBotChat("bc") == false }
        #expect(p.s.replacement(of: "bc", for: "ada")?.id == "ada-new" && p.s.replacement(of: "bc", for: "gizmo")?.id == "new-2", "\(p.soFar)")
    }

    /// Two lists come while it's being asked: one question.
    @Test func itIsAskedOnceWhileTheAnswerIsOut() async throws {
        let p = try await moved(), reads = p.store.reads
        for more in 1...2 {
            p.s.noteChange()
            p.s.refresh()
            await p.until { p.store.reads == reads + more }
            for _ in 0..<50 { await Task.yield() }
        }
        #expect(p.store.asked.count == 1, "\(p.soFar)")
        p.store.releaseLookups()
    }

    /// The connection goes while it's being asked: that answer doesn't count, and the next connection's list has it asked again.
    @Test func aConnectionThatGoesInBetweenHasItAskedAgain() async throws {
        let p = try await moved()
        p.s.noteDropped()
        p.store.paths[path] = .json(["session_id": "new"])
        p.s.noteConnected()
        await p.until { p.store.asked.count == 2 }
        // The first answer, "not found", would make it an ordinary chat.
        p.store.releaseLookups()
        #expect(await p.refusal("bc") == .botChat(.delete), "\(p.soFar)")
        #expect(p.s.isBotChat("bc") == true && p.s.replacement(of: "bc") == nil)
    }

    /// A change waits for that answer, and no longer than its tap has.
    @Test func aChangeWaitsForItWithinItsTime() async throws {
        let p = try await moved()
        p.s.limit = 0.4
        let clock = ContinuousClock(), start = clock.now
        #expect(await p.refusal("bc") == .unchecked)
        #expect(clock.now - start < .seconds(5))
        p.s.limit = 10
        async let said = p.refusal("bc")
        for _ in 0..<50 { await Task.yield() }
        p.store.releaseLookups()
        #expect(await said == nil, "\(p.soFar)")
    }

    /// The list names the earlier one again: it's the bot's, with every id it had, and the other one is what's in doubt.
    @Test func oneThatIsNamedAgainIsTheBotsAgain() async throws {
        let p = try await moved()
        p.store.releaseLookups()
        await p.until { p.s.isBotChat("bc") == false }
        p.store.bots = [("gizmo", "bc", "bc")]
        p.store.paths["/api/sessions/new-2/latest-descendant"] = .json(["session_id": "new-2"])
        p.s.noteChange()
        #expect(await p.refusal("bc") == .botChat(.delete))
        #expect(await p.refusal("new") == nil, "\(p.soFar)")
        #expect(p.s.replacement(of: "new")?.id == "bc" && p.s.replacement(of: "bc") == nil)
    }

    /// Every row of the chat list looks here. A question that stays open draws none of them again.
    @Test func anAnswerThatSaysNothingIsNotWritten() async throws {
        let p = try TwoBots()
        try await p.known()
        p.store.paths[path] = .error(HermesAPIError.http(status: 500, detail: "no"))
        p.store.bots = [("gizmo", "new", "new")]
        p.s.noteChange()
        #expect(await p.refusal("bc") == .unchecked)
        final class Told: @unchecked Sendable { var times = 0 }
        let told = Told(), asked = p.store.asked.count
        withObservationTracking { _ = p.s.isBotChat("c1"); _ = p.s.bot(of: "bc") } onChange: { told.times += 1 }
        for _ in 0..<2 { #expect(await p.refusal("bc") == .unchecked) }
        #expect(p.store.asked.count == asked + 2, "NOT TESTED: it wasn't asked again: \(p.soFar)")
        #expect(told.times == 0, "the same answer again has every row drawn again")
    }

    /// The gateway doesn't have the Bot Chat any more (ruling 23): the list is read once more, and says which one it is now.
    @Test func oneTheGatewayDoesNotHaveHasTheListReadAgain() async throws {
        let p = try TwoBots(), attaches = Attaches()
        try await p.known()
        attaches.isGone = true
        p.store.bots = [("gizmo", "new", "new")]
        let c = try await p.open("bc", "Bot Chat", of: "gizmo", attaches), reads = p.store.reads
        await c.awaitResume()
        #expect(c.banner == ChatSession.goneBanner)
        await p.until { p.s.isBotChat("bc") == false }
        #expect(p.store.reads == reads + 1 && p.s.replacement(of: "bc")?.id == "new", "\(p.soFar)")
        // Any other chat that's gone says nothing about the Bot Chats.
        let other = try await p.open("c1", "Logs", of: "ada", attaches)
        await other.awaitResume()
        for _ in 0..<50 { await Task.yield() }
        #expect(other.banner == ChatSession.goneBanner && p.store.reads == reads + 1, "\(p.soFar)")
    }

    /// Two attaches, each with another id than it asked for: all of them are one chat's, also when only the last is in the list.
    @Test func idsAreOneChatsAcrossSeveralAttaches() async throws {
        let p = try TwoBots()
        p.s.noteSame("a", "b", of: "gizmo")
        p.s.noteSame("c", "d", of: "gizmo")
        p.s.noteSame("b", "c", of: "gizmo")
        p.s.noteSame("", "a", of: "gizmo")
        // Another bot's, and one's that nobody knows.
        p.s.noteSame("d", "theirs", of: "ada")
        for nobody in [nil, ""] { p.s.noteSame("d", "nobodys", of: nobody) }
        p.store.bots = [("gizmo", "d", "d")]
        _ = await p.refusal("any")
        for id in ["a", "b", "c", "d"] { #expect(p.s.bot(of: id) == "gizmo", "\(id)") }
        for id in ["", "theirs", "nobodys"] { #expect(p.s.isBotChat(id) == false, "\(id)") }
        #expect(p.s.replacement(of: "a") == nil)
    }
}
