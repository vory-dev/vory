import Combine
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A Bot Chat goes on for good (#725): `/new` and `/reset` have the gateway make it shorter, `/clear` does nothing. In the demo, whose bot
/// Gizmo has one, with every call of the chat's written down, and some answered by the test.
@MainActor
@Suite(.serialized) struct BotChatShorterTests {
    private let botChat = "20261013_221000_gizmo1"
    /// Another of Gizmo's.
    private let nas = "20261013_203000_gizmo0"
    private let inABotChat = "A Bot Chat goes on for good. The gateway is making it shorter."
    private let inAnyOther = "The gateway is making this chat shorter."

    /// What the chat asked its gateway.
    @MainActor private final class Wire {
        var calls: [(method: String, params: [String: JSONValue], banner: String?)] = []
        /// Answers in place of the demo; nil leaves it to the demo.
        var answer: (@MainActor (String, [String: JSONValue]) async throws -> JSONValue?)?
        /// While true, a shortening isn't answered.
        var holds = false

        private static let changes = ["slash.exec", "command.dispatch", "session.mutate", "session.create", "session.title", "prompt.submit"]
        /// Those that change a chat or start one.
        var sent: [String] { calls.map(\.method).filter { Self.changes.contains($0) } }
        func last(_ method: String) -> (method: String, params: [String: JSONValue], banner: String?)? { calls.last { $0.method == method } }
        /// With the attaches and the questions for the list of commands. What a chat reads for itself after it opened isn't counted.
        var asked: [String] { calls.map(\.method).filter { (Self.changes + ["session.resume", "commands.catalog"]).contains($0) } }
        var soFar: String { "asked so far: \(calls.map(\.method))" }

        func until(_ what: String, _ isSo: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(5)
            while !isSo() {
                guard ContinuousClock.now < end else { Issue.record("waited 5 s for \(what); \(soFar)"); return }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// In a chat of Gizmo's that's attached, on either protocol.
    private func inChat(_ id: String, newer: Bool = false, _ body: @MainActor (ChatSession, Wire) async throws -> Void) async throws {
        let gateway = DemoGateway(pace: .quick), suite = "dev.vory.tests.shorter." + UUID().uuidString
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(gateway))
        await rt.start()
        var failure: Error?
        let wire = Wire()
        do {
            let chat = try await rt.openChat(storedID: id, title: id == botChat ? "Bot Chat" : nil, profile: "gizmo", waitForResume: true)
            try #require(chat.resumeError == nil, "NOT TESTED: the chat didn't open")
            _ = try await rt.botChats.firstAnswer()
            try #require(rt.botChats.isBotChat(id) == (id == botChat), "NOT TESTED: the demo's Bot Chat isn't known")
            hear(chat, wire, rt)
            chat.banner = nil
            rt.sessionAuthority = newer
            try await body(chat, wire)
        } catch { failure = error }
        wire.holds = false
        rt.sessionAuthority = false
        await rt.stop()
        if let failure { throw failure }
    }

    private func hear(_ chat: ChatSession, _ wire: Wire, _ rt: GatewayRuntime) {
        chat.gatewayStandIn = { [weak rt, weak chat] method, params in
            wire.calls.append((method, params, chat?.banner))
            while wire.holds, ["slash.exec", "session.mutate"].contains(method) { try await Task.sleep(for: .milliseconds(5)) }
            if let answer = try await wire.answer?(method, params) { return answer }
            guard let rt else { throw SocketError.notConnected }
            return try await rt.rpc(method, params, owner: "gizmo")
        }
    }

    /// Sends it, and gives how many new chats were asked for by it.
    private func send(_ words: String, in chat: ChatSession) async -> Int {
        var opened = 0
        let hearing = NotificationCenter.default.publisher(for: .hermesNewChatRequested, object: chat).sink { _ in opened += 1 }
        _ = await chat.send(words)
        hearing.cancel()
        return opened
    }

    private func lines(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .system(let t, _) = $0.kind { return t }; return nil }
    }
    private func errors(_ c: ChatSession) -> [String] {
        c.items.compactMap { if case .error(let t) = $0.kind { return t }; return nil }
    }

    /// The gateway's answers to a change of the chat and to a message, with the fields and in the words of Hermes's source. Every other call
    /// goes on to the demo.
    private static func gatewaysAnswer(to method: String, with params: [String: JSONValue]) -> JSONValue? {
        if method == "session.mutate" { return shortening(params) }
        if method == "prompt.submit" { return admission(params) }
        // On a line of its own: behind a `?` and a `:` it would be a JSONValue, JSON's null, and so an answer.
        return nil
    }

    /// 1.0.8: gateway/session_mutation_compress.py and persistence/sqlite/authority/_mutation.py; the words are from
    /// agent/manual_compression_feedback.py, and those of a look ahead, which changes nothing, from hermes_cli/partial_compress.py.
    private static func shortening(_ params: [String: JSONValue]) -> JSONValue {
        let id: JSONValue = params["session_id"] ?? .null
        if params["payload"]?["focus"]?.stringValue == "--preview" {
            return .object([
                "session_id": id, "operation": .string("compress"), "status": .string("preview"),
                "lines": .array([.string("Preview — no changes made."),
                                 .string("Would compress 120 of 120 message(s) (~90,000 tokens currently in context)."),
                                 .string("Run the command again without --preview to apply.")]),
                "head_count": .number(120), "tail_count": .number(0), "message_count": .number(120),
            ])
        }
        let revision: Double = params["expected_revision"]?.doubleValue ?? 0, generation: Double = params["expected_generation"]?.doubleValue ?? 0
        return .object([
            "session_id": id, "operation": .string("compress"), "revision": .number(revision + 1), "execution_generation": .number(generation + 1),
            "target_session_id": id, "previous_target_session_id": id, "message_count": .number(14),
            "summary": .object([
                "noop": .bool(false), "aborted": .bool(false), "blocked_by_data_policy": .bool(false), "refused_would_grow": .bool(false),
                "fallback_used": .bool(false), "headline": .string("Compressed: 120 → 14 messages"),
                "token_line": .string("Approx request size: ~90,000 → ~8,000 tokens"), "note": .null,
            ]),
        ])
    }

    /// While the chat is made shorter. The older protocol (0.23.6, tui_gateway/session_auto_continue.py) says no more than that it waits.
    /// 1.0.8's names the message (gateway/session_contract.py, AdmissionReceipt), as the app names it there.
    private static func admission(_ params: [String: JSONValue]) -> JSONValue {
        guard params["input_id"] != nil else { return .object(["status": .string("queued")]) }
        return .object([
            "admission_id": .string("adm-1"), "ref": .object(["profile_id": .string("gizmo"), "session_id": params["session_id"] ?? .null]),
            "sequence": .number(1), "status": .string("queued"), "outcome": .null, "authority_epoch": .number(1), "execution_generation": .null,
        ])
    }

    // MARK: The older protocol

    /// With the command that the gateway's list has under `/compact`. No new chat opens, and none of the three goes out. What comes after
    /// a name, whatever parts them, isn't passed on: it isn't what the summary is to be about.
    @Test(arguments: ["/new", "/reset", "/NEW", "/new old notes", "/reset\tplease", "/new\nplease"])
    func startingOverMakesItShorter(typed: String) async throws {
        try await inChat(botChat) { chat, wire in
            let opened = await send(typed, in: chat)
            #expect(opened == 0, "a new chat opened")
            #expect(wire.sent == ["slash.exec"])
            #expect(wire.last("slash.exec")?.params["command"] == .string("compress"))
            #expect(wire.last("slash.exec")?.banner == inABotChat, "nothing says what's going on")
            #expect(chat.banner == nil, "it still says so once it's over")
            #expect(lines(chat).last == "/compress ran on the demo gateway.")
        }
    }

    /// Nothing goes out, not even the question for the list.
    @Test(arguments: ["/clear", "/clear\tall", "/Clear"], [false, true]) func clearingDoesNothing(typed: String, newer: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            let opened = await send(typed, in: chat)
            #expect(opened == 0, "a new chat opened")
            #expect(wire.asked == [], "\(wire.soFar)")
            #expect(chat.banner == "A Bot Chat isn't cleared. /compact makes it shorter.")
        }
    }

    enum List: String, CaseIterable, Sendable {
        case doesNotCome, connectionGoes, namesNoWay, hasNoNames, keepsItToTheTerminal
        /// Without an answer nobody knows what the gateway offers.
        var words: String {
            switch self {
            case .doesNotCome, .connectionGoes: "Vory couldn't ask the gateway how to shorten this chat. Try again."
            default: "This gateway doesn't offer a way to shorten a Bot Chat from here."
            }
        }
    }
    /// The gateway's own list counts: without one, without a way in it, or with one that isn't for apps, nothing goes out.
    @Test(arguments: List.allCases, ["/new", "/reset"]) func withoutAWayNothingGoesOut(list: List, typed: String) async throws {
        try await inChat(botChat) { chat, wire in
            wire.answer = { method, _ in
                guard method == "commands.catalog" else { return nil }
                switch list {
                case .doesNotCome: throw RPCError(code: 5000, message: "not now")
                case .connectionGoes: throw SocketError.notConnected
                case .namesNoWay: return .object(["pairs": .array([]), "canon": .object(["/new": .string("/new"), "/reset": .string("/new")])])
                case .hasNoNames: return .object(["pairs": .array([])])
                case .keepsItToTheTerminal:
                    return .object(["pairs": .array([]), "canon": .object(["/compact": .string("/compress"), "/compress": .string("/compress")]),
                                    "commands": .object(["/compress": .object(["desktop": .string("terminal")])])])
                }
            }
            let before = lines(chat)
            let opened = await send(typed, in: chat)
            #expect(opened == 0, "a new chat opened")
            #expect(wire.sent == [], "\(wire.soFar)")
            #expect(chat.banner == list.words)
            #expect(lines(chat) == before)
        }
    }

    /// The gateway let the chat go (#988): it's attached first, and the shortening goes to its new live id. `/clear` needs no chat.
    @Test(arguments: [("/clear", "/new"), ("/clear\tall", "/reset\tplease")]) func aChatTheGatewayLetGoIsAttachedFirst(clear: String, new: String) async throws {
        try await inChat(botChat) { chat, wire in
            letGo(chat)
            _ = await send(clear, in: chat)
            #expect(wire.asked == [], "\(wire.soFar)")
            _ = await send(new, in: chat)
            let order = wire.calls.map(\.method).filter { ["session.resume", "slash.exec"].contains($0) }
            #expect(order == ["session.resume", "slash.exec"], "\(wire.soFar)")
            #expect(wire.last("slash.exec")?.params["session_id"] == .string(chat.runtimeID))
        }
    }

    /// The other commands that the app does itself: a tab or a line break ends their names, too. None needs the chat attached, and none
    /// goes to the gateway as a command.
    @Test(arguments: ["/approve\tit", "/deny\nit", "/stop\tnow", "/help\tme", "/commands\nplease"]) func theAppsOwnStayItsOwn(typed: String) async throws {
        try await inChat(botChat) { chat, wire in
            letGo(chat)
            _ = await send(typed, in: chat)
            #expect(wire.asked.filter { $0 != "commands.catalog" } == [], "\(wire.soFar)")
        }
    }

    private func letGo(_ chat: ChatSession) {
        chat.handle(event: GatewayEvent(type: "session.reclaimed", sessionID: chat.runtimeID, payload: .object(["reason": .string("idle")])))
    }

    // MARK: The newer one

    /// Hermes's session authority refuses the command. There it's a change of the chat, with its fences, in any chat.
    @Test(arguments: [("/new", nil), ("/reset now", nil), ("/compact", nil), ("/compress keep the recipe", "keep the recipe"),
                      ("/compact\nkeep the recipe", "keep the recipe")] as [(String, String?)])
    func itsAChangeOfTheChat(typed: String, focus: String?) async throws {
        try await inChat(botChat, newer: true) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            let opened = await send(typed, in: chat)
            #expect(opened == 0, "a new chat opened")
            #expect(wire.sent == ["session.mutate"], "\(wire.soFar)")
            let asked = wire.last("session.mutate"), payload = JSONValue.object(focus.map { ["focus": .string($0)] } ?? [:])
            #expect(asked?.params["operation"] == .string("compress"))
            #expect(asked?.params["payload"] == payload)
            #expect(asked?.params["expected_generation"] != nil, "the gateway refuses it without")
            #expect(asked?.banner == inABotChat)
            #expect(chat.banner == nil)
            #expect(lines(chat).last == "Compressed: 120 → 14 messages\nApprox request size: ~90,000 → ~8,000 tokens")
            #expect(errors(chat) == [])
            let after = wire.calls.map(\.method).drop { $0 != "session.mutate" }
            #expect(after.contains("session.stats"), "the figures weren't asked for again: \(wire.soFar)")
        }
    }

    /// A typed `/compress` in any other chat, too: once, by the way that gateway takes, with other words in the banner.
    @Test(arguments: ["/compress", "/compact"], [false, true]) func anyOtherChatCanBeMadeShorter(typed: String, newer: Bool) async throws {
        try await inChat(nas, newer: newer) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            _ = await send(typed, in: chat)
            #expect(wire.sent == [newer ? "session.mutate" : "slash.exec"], "\(wire.soFar)")
            #expect(wire.calls.last { ["session.mutate", "slash.exec"].contains($0.method) }?.banner == inAnyOther)
            #expect(chat.banner == nil)
            #expect(lines(chat).last?.hasPrefix(newer ? "Compressed: 120 → 14 messages" : typed + " ran on the demo gateway.") == true, "\(lines(chat))")
            #expect(errors(chat) == [])
        }
    }

    /// A look ahead (`--preview`) answers in lines.
    @Test func aLookAheadIsShown() async throws {
        try await inChat(nas, newer: true) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            _ = await send("/compress --preview", in: chat)
            #expect(wire.last("session.mutate")?.params["payload"] == .object(["focus": .string("--preview")]))
            #expect(lines(chat).last == "Preview — no changes made.\nWould compress 120 of 120 message(s) (~90,000 tokens currently in context).\n"
                    + "Run the command again without --preview to apply.")
        }
    }

    /// The gateway's codes in plain words; one Vory has no words for stays as it came.
    @Test(arguments: [("session_busy", "A turn is running in this chat. Try again once it has finished."),
                      ("unknown_execution", "Hermes can\u{2019}t change this chat right now: its last turn was lost when the gateway restarted."),
                      ("compression_checkpoint_required", "compression_checkpoint_required")])
    func aRefusalIsSaid(code: String, words: String) async throws {
        try await inChat(botChat, newer: true) { chat, wire in
            wire.answer = { method, _ in
                if method == "session.mutate" { throw RPCError(code: 4001, message: code, data: ["reason": .string(code)]) }
                return nil
            }
            _ = await send("/new", in: chat)
            #expect(errors(chat).last == "/compress: " + words)
            #expect(chat.banner == nil, "it still says that it's being done")
            _ = await send("/new", in: chat)
            #expect(wire.sent.count == 2, "the next one wasn't sent")
        }
    }

    // MARK: While it goes on

    /// The connection goes meanwhile. The gateway carries it through, so it isn't said to have failed, and not in a line of the chat: the
    /// next attach draws those anew. The next one goes out.
    @Test(arguments: [false, true]) func aLostConnectionEndsIt(newer: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            wire.answer = { method, _ in
                if ["slash.exec", "session.mutate"].contains(method) { throw SocketError.notConnected }
                return nil
            }
            _ = await send("/new", in: chat)
            #expect(chat.banner == Self.lost)
            #expect(errors(chat) == [], "said twice, or only where it goes away")
            _ = await send("/new", in: chat)
            #expect(wire.sent.count == 2, "\(wire.soFar)")
        }
    }

    private static let lost = "Not connected to the gateway. The gateway may still be making this chat shorter."

    /// After its time is up nobody knows how far it is, and what the call is called isn't said.
    @Test(arguments: [false, true]) func aLateAnswerIsSaidInPlainWords(newer: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            wire.answer = { method, _ in
                if ["slash.exec", "session.mutate"].contains(method) { throw SocketError.timeout(method) }
                return nil
            }
            _ = await send("/new", in: chat)
            #expect(chat.banner == "The gateway hasn't answered yet. It may still be making this chat shorter.")
            #expect(errors(chat) == [])
        }
    }

    /// Without a connection it never went out, so nothing is being made shorter.
    @Test(arguments: [false, true], [false, true]) func oneThatNeverWentOutIsNotSaidToGoOn(newer: Bool, inTime: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            chat.readyStandIn = { throw inTime ? SocketError.notConnected : SocketError.timeout("gateway.ready") }
            _ = await send("/new", in: chat)
            #expect(wire.sent == [], "\(wire.soFar)")
            #expect(chat.banner == "Not connected to the gateway.")
            #expect(errors(chat) == [])
        }
    }

    enum Other: String, CaseIterable, Sendable { case aMessageCameBack, aNoticeWaits, aNoticeIsUp }
    /// The connection goes while there are other words. What came of something else that was done here stays, and the connection's words wait
    /// behind it. The gateway's own notice is what waits, also when the banner was closed by hand and it had come up.
    @Test(arguments: Other.allCases) func aLostConnectionWritesOverNobodysWords(other: Other) async throws {
        let cameBack = ChatSession.notSentLine("Not now."), notice = "Low on credits."
        try await inChat(botChat) { chat, wire in
            wire.answer = { method, _ in
                if method == "slash.exec" { throw SocketError.notConnected }
                return nil
            }
            wire.holds = true
            let it = Task { _ = await chat.send("/new") }
            try await wire.until("the call") { wire.sent.count == 1 }
            if other == .aMessageCameBack {
                chat.banner = cameBack
            } else {
                chat.handle(event: GatewayEvent(type: "notification.show", sessionID: chat.runtimeID, payload: .object(["text": .string(notice)])))
                #expect(chat.banner == inABotChat)
                if other == .aNoticeIsUp { chat.banner = nil }
            }
            wire.holds = false
            await it.value
            let first = chat.banner
            chat.banner = nil
            let second = chat.banner
            #expect(first == (other == .aMessageCameBack ? cameBack : Self.lost))
            #expect(second == (other == .aMessageCameBack ? Self.lost : notice), "after \(first ?? "nothing")")
            chat.banner = nil
            #expect(chat.banner == nil)
        }
    }

    /// It isn't sent twice at once: on the newer protocol the summary would be written again. The banner, closed by hand, is back.
    @Test(arguments: [false, true]) func aSecondOneMeanwhileIsNotSent(newer: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            wire.holds = true
            let first = Task { _ = await chat.send("/new") }
            try await wire.until("the first one") { wire.sent.count == 1 }
            chat.banner = nil
            let back = ReclaimingGateway.Flag()
            let second = Task { _ = await chat.send("/compact"); back.up = true }
            try await wire.until("the second one's end, or its call") { back.up || wire.sent.count > 1 }
            #expect(wire.sent.count == 1, "\(wire.soFar)")
            #expect(chat.banner == inABotChat)
            wire.holds = false
            await second.value
            await first.value
            #expect(chat.banner == nil, "it still says that it's being done")
            _ = await send("/new", in: chat)
            #expect(wire.sent.count == 2, "\(wire.soFar)")
        }
    }

    /// Words that came into the banner meanwhile aren't the shortening's to take away.
    @Test func otherWordsMeanwhileStay() async throws {
        try await inChat(botChat) { chat, wire in
            wire.holds = true
            let it = Task { _ = await chat.send("/new") }
            try await wire.until("the call") { wire.sent.count == 1 }
            #expect(chat.banner == inABotChat)
            chat.banner = ChatSession.notSentLine("Not now.")
            wire.holds = false
            await it.value
            #expect(chat.banner == ChatSession.notSentLine("Not now."))
        }
    }

    /// The gateway's own notice waits behind it, and comes up at its end, or when the person closes the banner. The end then leaves it alone.
    @Test(arguments: [false, true]) func aNoticeMeanwhileComesUp(closedByHand: Bool) async throws {
        try await inChat(botChat) { chat, wire in
            wire.holds = true
            let it = Task { _ = await chat.send("/new") }
            try await wire.until("the call") { wire.sent.count == 1 }
            chat.handle(event: GatewayEvent(type: "notification.show", sessionID: chat.runtimeID, payload: .object(["text": .string("Low on credits.")])))
            #expect(chat.banner == inABotChat)
            if closedByHand {
                chat.banner = nil
                #expect(chat.banner == "Low on credits.")
            }
            wire.holds = false
            await it.value
            #expect(chat.banner == "Low on credits.")
        }
    }

    /// A message sent meanwhile goes to the gateway at once: that keeps it until the chat is shorter. It isn't kept back here, and the
    /// banner stays.
    @Test(arguments: [false, true]) func aMessageMeanwhileGoesOut(newer: Bool) async throws {
        try await inChat(botChat, newer: newer) { chat, wire in
            wire.answer = { Self.gatewaysAnswer(to: $0, with: $1) }
            wire.holds = true
            let it = Task { _ = await chat.send("/new") }
            try await wire.until("the shortening") { wire.sent.count == 1 }
            _ = await chat.send("Is the backup done?")
            #expect(wire.sent == [newer ? "session.mutate" : "slash.exec", "prompt.submit"], "\(wire.soFar)")
            #expect(chat.queue.isEmpty)
            #expect(chat.banner == inABotChat)
            if !newer { #expect(chat.statusLine == "Queued on the gateway") }
            wire.holds = false
            await it.value
            #expect(chat.banner == nil)
        }
    }

    // MARK: Any other chat

    /// Any chat that isn't a bot's Bot Chat starts over as before: a new one opens, and nothing goes out. A tab or a line break ends the
    /// command's name there, too.
    @Test(arguments: ["/new", "/reset", "/clear", "/new\tplease"], [false, true]) func anyOtherChatStartsOver(typed: String, newer: Bool) async throws {
        try await inChat(nas, newer: newer) { chat, wire in
            let opened = await send(typed, in: chat)
            #expect(opened == 1)
            #expect(wire.asked == [], "\(wire.soFar)")
            #expect(chat.banner == nil)
        }
    }

    /// Two bots can each have a chat under one id. The other one's isn't a Bot Chat.
    @Test func anotherBotsChatUnderTheSameIDStartsOver() async throws {
        try await inChat(botChat) { chat, wire in
            let its = ChatSession(runtime: chat.runtime, storedID: botChat, title: nil, profile: "pixel")
            hear(its, wire, chat.runtime)
            let opened = await send("/new", in: its)
            #expect(opened == 1)
            #expect(wire.asked == [], "\(wire.soFar)")
        }
    }
}
