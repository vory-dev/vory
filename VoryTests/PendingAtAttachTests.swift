import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// On Hermes's session authority a message is in `pending` from the moment it's taken until its turn is over, and among the stored rows only once
/// the bot has written it down. An attach's answer that comes in between has it in `pending` alone, and the answer's rows take the place of those
/// shown here. The message stays all the same, and it stands once when it's among the rows too (#1081).
@MainActor @Suite struct PendingAtAttachTests {
    /// What the gateway answers at the next attach, and what was sent to it.
    final class Wire {
        var messages: [JSONValue] = []
        /// Nil: a gateway that doesn't have the field.
        var pending: [JSONValue]? = []
        var attaches = 0
        var sent: [[String: JSONValue]] = []
        var answer: JSONValue {
            var r: [String: JSONValue] = ["session_id": "rt-a", "stored_session_id": "st-a", "running": true, "execution_generation": 4, "revision": 5,
                                          "subscription_id": .string("sub-\(attaches + 1)"), "messages": .array(messages)]
            if let pending { r["pending"] = .array(pending) }
            return .object(r)
        }
    }

    /// A chat attached as `rt-a`. The next attaches are answered with what `Wire` has.
    private func chat(authority: Bool = true) async throws -> (ChatSession, Wire) {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        var ready: [String: JSONValue] = ["change_events": true, "heartbeat": true]
        if authority { ready["session_authority"] = true }
        rt.handle(batch: [GatewayEvent(type: "gateway.ready", sessionID: "", payload: .object(ready))])
        let wire = Wire(), c = ChatSession(runtime: rt, storedID: nil, title: nil)
        c.gatewayStandIn = { method, params in
            switch method {
            case "session.create":
                return ["session_id": "rt-a", "stored_session_id": "st-a", "execution_generation": 3, "revision": 4,
                        "subscription_id": "sub-1", "messages": [], "running": false, "info": ["title": "Logs"]]
            case "session.resume":
                wire.attaches += 1
                return wire.answer
            case "prompt.submit":
                wire.sent.append(params)
                return ["status": "queued"]
            case "image.attach_bytes": return ["path": "/srv/staged/logs.png", "mime": "image/png"]
            case "file.attach": return ["ref_text": "@file:logs.txt"]
            default: return .object([:])
            }
        }
        try await c.create()
        return (c, wire)
    }

    /// An entry of `pending`, with the fields of Hermes's `PendingAdmission`.
    private func entry(_ admission: String, input: String, words: String, status: String = "started", steering: Bool = false,
                       more: [String: JSONValue] = ["automation": false, "display_kind": .null]) -> JSONValue {
        .object((["admission_id": .string(admission), "ref": ["session_id": "st-a"], "sequence": 1, "status": .string(status), "outcome": .null,
                  "authority_epoch": 1, "execution_generation": 4, "input_id": .string(input), "text": .string(words), "controls": [],
                  "steering": .bool(steering), "client": .null] as [String: JSONValue]).merging(more) { $1 })
    }

    /// A stored row, as an attach answers with it: `ids` are its own fields for whose message it is.
    private func stored(_ words: String, row: Int, role: String = "user", ids: [String: JSONValue] = [:], numbered: Bool = true) -> JSONValue {
        var m: [String: JSONValue] = ["role": .string(role), "content": .string(words), "timestamp": .number(1_790_000_000 + Double(row))]
        if numbered { m["row_id"] = .number(Double(row)) }
        return .object(m.merging(ids) { $1 })
    }

    /// A stored row's ids as Hermes writes them for a message from a client: the one it was taken under, and the one it was sent under.
    private func ids(_ taken: String, _ sent: String) -> [String: JSONValue] {
        ["message_id": .string(taken), "display_metadata": ["submission_id": .string(sent)]]
    }

    private func list(_ c: ChatSession, _ pending: [JSONValue]) {
        c.handle(event: GatewayEvent(type: "session.info", sessionID: "rt-a", payload: [
            "stored_session_id": "st-a", "pending": .array(pending), "running": true, "authority_epoch": 1,
            "desktop_protocol": "hermes-gateway-v1", "execution_generation": 4, "revision": 5]))
    }

    struct Said: Equatable { var id: String, words: String, files: [String], at: Date }

    /// The person's messages in the thread.
    private func said(_ c: ChatSession) -> [Said] {
        c.items.compactMap { item -> Said? in
            guard case .user(let t, let files) = item.kind else { return nil }
            return Said(id: item.id, words: t, files: files.map(\.name), at: item.timestamp)
        }
    }

    /// Attaches again, and says how the thread stands then.
    private func attachedAgain(_ c: ChatSession, _ wire: Wire) async throws -> [Said] {
        let before = wire.attaches
        try await c.resume()
        try #require(wire.attaches == before + 1, "NOT TESTED: \(wire.attaches - before) attaches")
        return said(c)
    }

    /// Another device's message, shown here as its turn began: it keeps its row, with its id and its time, and stands once when it's listed again.
    @Test func anothersMessageStays() async throws {
        let (c, wire) = try await chat(), theirs = entry("adm-1", input: "other-1", words: "Clear the old logs")
        list(c, [theirs])
        let before = said(c)
        try #require(before.map(\.words) == ["Clear the old logs"], "NOT TESTED: before the attach the thread has \(before)")
        wire.pending = [theirs]
        let after = try await attachedAgain(c, wire)
        #expect(after == before)
        list(c, [theirs])
        #expect(said(c).map(\.words) == ["Clear the old logs"])
    }

    /// A chat that's opened between the two: the message is shown from the answer, and once.
    @Test func aChatOpenedMeanwhileShowsIt() async throws {
        let (c, wire) = try await chat(), theirs = entry("adm-1", input: "other-1", words: "Clear the old logs")
        wire.messages = [stored("How full is the disk?", row: 1, ids: ids("adm-0", "other-0")), stored("81 percent.", row: 2, role: "assistant")]
        wire.pending = [theirs]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == ["How full is the disk?", "Clear the old logs"])
        list(c, [theirs])
        #expect(said(c).map(\.words) == ["How full is the disk?", "Clear the old logs"])
    }

    enum Own: CaseIterable, Sendable { case words, picture, file }

    /// One's own message stays as it was, with its picture or its file, and stands once when the bot has written it down.
    @Test(arguments: Own.allCases) func onesOwnMessageStays(with own: Own) async throws {
        let (c, wire) = try await chat()
        let file = FileManager.default.temporaryDirectory.appending(path: "pending-\(UUID().uuidString).\(own == .picture ? "png" : "txt")")
        defer { try? FileManager.default.removeItem(at: file) }
        if own != .words {
            try Data("some bytes".utf8).write(to: file)
            c.staged = [AttachmentPreview(id: "logs", name: "logs", kind: own == .picture ? .image : .file, localURL: file)]
        }
        _ = await c.send("Look at this", takingFiles: own != .words)
        let sent = try #require(wire.sent.last, "NOT TESTED: nothing was sent")
        let input = try #require(sent["input_id"]?.stringValue, "NOT TESTED: sent without an id"), words = sent["text"]?.stringValue ?? ""
        let before = said(c)
        try #require(before.count == 1 && before[0].files == (own == .words ? [] : ["logs"]), "NOT TESTED: before the attach the thread has \(before)")
        // At the gateway a file is a part of the words, so they aren't those shown here.
        try #require((words == "Look at this") == (own != .file), "NOT TESTED: sent as \"\(words)\"")
        wire.pending = [entry("adm-1", input: input, words: words)]
        let after = try await attachedAgain(c, wire)
        #expect(after == before)
        wire.messages = [stored(words, row: 1, ids: ids("adm-1", input))]
        let written = try await attachedAgain(c, wire)
        #expect(written.map(\.words) == [words])
    }

    enum Under: CaseIterable, Sendable { case taken, platform, sent, oneOfSeveral }

    /// Written down and still listed, in other words than its sender's: it's the same message by any of the ids that its row can carry.
    @Test(arguments: Under.allCases) func aMessageThatsWrittenDownStandsOnce(under: Under) async throws {
        let (c, wire) = try await chat(), theirs = entry("adm-1", input: "other-1", words: "/clear logs")
        let ids: [String: JSONValue] = switch under {
        case .taken: ["message_id": "adm-1"]
        case .platform: ["message_id": "other-1"]
        case .sent: ["display_metadata": ["submission_id": "other-1"]]
        case .oneOfSeveral: ["message_id": "adm-0", "display_metadata": ["submission_id": "other-0", "submission_ids": ["other-0", "other-1"]]]
        }
        wire.messages = [stored("Clear the logs as the skill says.", row: 1, ids: ids)]
        wire.pending = [theirs]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == ["Clear the logs as the skill says."])
        list(c, [theirs])
        #expect(said(c).map(\.words) == ["Clear the logs as the skill says."])
    }

    /// The same words twice in a row are two messages.
    @Test func theSameWordsAgainAreAnotherMessage() async throws {
        let (c, wire) = try await chat()
        wire.messages = [stored("Go on", row: 1, ids: ids("adm-0", "other-0")), stored("Done.", row: 2, role: "assistant")]
        wire.pending = [entry("adm-1", input: "other-1", words: "Go on")]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == ["Go on", "Go on"])
        let last = try #require(c.items.last)
        #expect(last.id == after.last?.id, "the second one isn't the thread's last row")
    }

    enum Thread: CaseIterable, Sendable { case asStored, olderRowsGone, turnMissed, nothingElse }

    /// The same, with the second one shown here before the attach. The answer's rows are paired with those shown by their words, so a stored
    /// message can be taken for it: it mustn't cost the second one its place, however the thread stood.
    @Test(arguments: Thread.allCases) func theSameWordsShownBeforeStay(thread: Thread) async throws {
        let (c, wire) = try await chat(), waits = entry("adm-2", input: "other-2", words: "Go on")
        let older = [stored("How full is the disk?", row: 1, ids: ids("adm-9", "other-9")), stored("81 percent.", row: 2, role: "assistant")]
        let first = [stored("Go on", row: 3, ids: ids("adm-0", "other-0")), stored("Done.", row: 4, role: "assistant")]
        let missed = [stored("Go on", row: 5, ids: ids("adm-1", "other-1")), stored("Done with that, too.", row: 6, role: "assistant")]
        if thread != .nothingElse {
            wire.messages = thread == .olderRowsGone ? older + first : first
            _ = try await attachedAgain(c, wire)
        }
        list(c, [waits])
        let before = said(c), shown = thread == .nothingElse ? 1 : thread == .olderRowsGone ? 3 : 2
        try #require(before.count == shown && before.last?.words == "Go on", "NOT TESTED: before the attach the thread has \(before)")
        wire.messages = thread == .turnMissed ? first + missed : first
        wire.pending = [waits]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == Array(repeating: "Go on", count: thread == .turnMissed ? 3 : 2))
        #expect(after.last == before.last, "the one that waits isn't the last one as it was")
        #expect(Set(c.items.map(\.id)).count == c.items.count, "two rows have one id")
    }

    enum Since: CaseIterable, Sendable { case oneGone, oneMore }

    /// The stored rows can move between two attaches, with the same words in several: an earlier one goes, or one that wasn't there comes. Each row
    /// has an id of its own then, too, and the message that waits keeps its row.
    @Test(arguments: Since.allCases) func rowsThatMoveHaveIDsOfTheirOwn(since: Since) async throws {
        let (c, wire) = try await chat(), waits = entry("adm-2", input: "other-2", words: "Go on")
        let older = [stored("How full is the disk?", row: 1, ids: ids("adm-9", "other-9")), stored("81 percent.", row: 2, role: "assistant")]
        let first = stored("Go on", row: 3, ids: ids("adm-0", "other-0")), second = stored("Go on", row: 4, ids: ids("adm-1", "other-1"))
        list(c, [waits])
        let before = said(c)
        try #require(before.map(\.words) == ["Go on"], "NOT TESTED: before the attach the thread has \(before)")
        wire.pending = [waits]
        wire.messages = older + [since == .oneGone ? first : second]
        let between = try await attachedAgain(c, wire)
        #expect(between.map(\.words) == ["How full is the disk?", "Go on", "Go on"])
        wire.messages = (since == .oneGone ? [older[1]] : older) + [first, second]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == (since == .oneGone ? [] : ["How full is the disk?"]) + ["Go on", "Go on", "Go on"])
        #expect(after.last == before.last, "the one that waits isn't the last one as it was")
        #expect(Set(c.items.map(\.id)).count == c.items.count, "two rows have one id")
    }

    /// Several at once keep their order. Hermes can put them into one turn, and they're one stored row then.
    @Test func severalAtOnceKeepTheirOrder() async throws {
        let (c, wire) = try await chat()
        let both = [entry("adm-1", input: "other-1", words: "Clear the old logs"), entry("adm-2", input: "other-2", words: "And the tmp folder too")]
        list(c, both)
        let before = said(c)
        try #require(before.count == 2, "NOT TESTED: before the attach the thread has \(before)")
        wire.pending = both
        let after = try await attachedAgain(c, wire)
        #expect(after == before)
        wire.messages = [stored("Clear the old logs\n\nAnd the tmp folder too", row: 1,
                                ids: ["message_id": "adm-1", "display_metadata": ["submission_id": "other-1", "submission_ids": ["other-1", "other-2"]]])]
        let written = try await attachedAgain(c, wire)
        #expect(written.map(\.words) == ["Clear the old logs\n\nAnd the tmp folder too"])
        list(c, both)
        #expect(said(c).map(\.words) == ["Clear the old logs\n\nAnd the tmp folder too"])
    }

    /// One's own message waits at the gateway, and is taken back on another device: it stays until then, and goes with that.
    @Test func oneThatsTakenBackGoes() async throws {
        let (c, wire) = try await chat()
        _ = await c.send("Clear the old logs")
        let input = try #require(wire.sent.last?["input_id"]?.stringValue, "NOT TESTED: nothing was sent"), before = said(c)
        wire.pending = [entry("adm-1", input: input, words: "Clear the old logs", status: "queued")]
        let waiting = try await attachedAgain(c, wire)
        #expect(waiting == before)
        wire.pending = []
        let after = try await attachedAgain(c, wire)
        #expect(after == [])
    }

    enum NotYet: CaseIterable, Sendable { case queued, steering, lost }

    /// What isn't a message of this thread at that time isn't put into it: another device's that waits for its turn or goes into the running one,
    /// and one the gateway lost track of.
    @Test(arguments: NotYet.allCases) func whatIsntATurnsMessageIsntShown(what: NotYet) async throws {
        let (c, wire) = try await chat()
        var input = "other-1"
        if what == .lost {
            _ = await c.send("Clear the old logs")
            input = try #require(wire.sent.last?["input_id"]?.stringValue, "NOT TESTED: nothing was sent")
        }
        wire.pending = [entry("adm-1", input: input, words: "Clear the old logs",
                              status: what == .queued ? "queued" : what == .lost ? "unknown" : "started", steering: what == .steering)]
        let after = try await attachedAgain(c, wire)
        #expect(after == [])
    }

    enum By: CaseIterable, Sendable { case automation, hidden, notSaid, unknownKind }

    /// What the gateway says no person wrote isn't shown as a person's words, neither from its list nor from an attach's answer. Where it doesn't say
    /// so, or says something this app doesn't know, the message is shown.
    @Test(arguments: By.allCases) func whatNoPersonWroteIsntShown(by: By) async throws {
        let (c, wire) = try await chat()
        let more: [String: JSONValue] = switch by {
        case .automation: ["automation": true, "display_kind": .null]
        case .hidden: ["automation": false, "display_kind": "hidden"]
        case .notSaid: [:]
        case .unknownKind: ["automation": ["by": "something new"], "display_kind": "something new"]
        }
        let words = by == .automation || by == .hidden ? [] : ["The backup is through"]
        let theirs = entry("adm-1", input: "other-1", words: "The backup is through", more: more)
        list(c, [theirs])
        #expect(said(c).map(\.words) == words)
        wire.pending = [theirs]
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == words)
    }

    enum Other: CaseIterable, Sendable { case olderProtocol, noField, noIDs, noIDsShownBefore, noNumbersShownBefore }

    /// Nothing changes on the older protocol, or with a gateway that doesn't list what's pending. Where its own stored row names no id, it goes by the
    /// words, as before.
    @Test(arguments: Other.allCases) func otherGatewaysAreAsBefore(which: Other) async throws {
        let (c, wire) = try await chat(authority: which != .olderProtocol)
        let isShown = which == .noIDsShownBefore || which == .noNumbersShownBefore, numbered = which != .noNumbersShownBefore
        wire.messages = [stored("How full is the disk?", row: 1, ids: ids("adm-0", "other-0"), numbered: numbered),
                         stored("81 percent.", row: 2, role: "assistant", numbered: numbered),
                         stored("Clear the old logs", row: 3, numbered: numbered)]
        let byWords = which == .noIDs || isShown
        wire.pending = which == .noField ? nil : [entry("adm-1", input: "other-1", words: byWords ? "Clear the old logs" : "And the tmp folder too")]
        if isShown {
            list(c, wire.pending ?? [])
            try #require(said(c).count == 1, "NOT TESTED: the message isn't shown before the attach")
        }
        let after = try await attachedAgain(c, wire)
        #expect(after.map(\.words) == ["How full is the disk?", "Clear the old logs"])
    }
}
