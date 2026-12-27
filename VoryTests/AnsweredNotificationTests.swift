import Foundation
import Testing
@testable import Vory
@testable import VoryCore

extension DemoNoTraceTests {
    /// A notification answered from the Lock Screen or its banner, without opening the app (#911): the answer goes out, and the
    /// page the person left stays in front. Its chat comes to the front when the answer couldn't be given, and as before when
    /// the notification is tapped or its answer has to be confirmed. On the demo, so nothing connects. Inside DemoNoTraceTests,
    /// whose tests run one at a time: the demo sets the app's own looks and list.
    @MainActor
    @Suite struct AnsweredNotification {
        private let chat = "20261014_093500_sprout"

        private func notification(_ about: [String: String] = [:]) -> [AnyHashable: Any] {
            ["hermes": about.merging(["session_id": chat]) { named, _ in named }]
        }
        private func until(_ seconds: Double = 15, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        /// Home is in front, and nothing asks for a chat.
        private func stayed(_ m: AppModel) -> Bool { m.selectedTab == .dashboard && m.pendingRoute == nil && !m.chatIsComing && !m.chatAsked }
        /// The list is asked for this chat, and is in front.
        private func asks(_ m: AppModel, for id: String) -> Bool { m.selectedTab == .chats && m.pendingRoute?.storedSessionID == id && m.chatAsked }

        /// `body` with a model on the demo that has Home in front, and Confirm approvals set to `confirm`. The setting is put
        /// back, and no message asks the system's notification question.
        private func onHome(confirm: String = "off", _ body: (AppModel, GatewayRuntime) async throws -> Void) async throws {
            try await SharedSessionGate.run {
                let was = UserDefaults.standard.object(forKey: ApprovalConfirm.modeKey)
                UserDefaults.standard.set(confirm, forKey: ApprovalConfirm.modeKey)
                AppModel.demoNotificationsAskForTests = {}
                AppModel.activateStandInForTests = nil
                let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.answered." + UUID().uuidString))
                let m = AppModel(store: ConnectionStore(defaults: defaults, connections: [], keepsNothing: true))
                var failure: Error?
                do {
                    await m.startDemo()
                    let rt = try #require(m.runtime)
                    try #require(m.isInDemo)
                    m.selectedTab = .dashboard
                    m.chatAsked = false
                    try await body(m, rt)
                } catch { failure = error }
                AppModel.activateStandInForTests = { _ in }
                await m.routing?.value
                await m.endDemo()
                AppModel.activateStandInForTests = nil
                AppModel.demoNotificationsAskForTests = nil
                if let was { UserDefaults.standard.set(was, forKey: ApprovalConfirm.modeKey) } else { UserDefaults.standard.removeObject(forKey: ApprovalConfirm.modeKey) }
                if let failure { throw failure }
            }
        }

        /// The demo's chat, attached, with these approvals up. What each is answered comes in `answers`.
        @MainActor private final class Answers { var given: [String: String] = [:] }
        private func opened(_ rt: GatewayRuntime, approvals: [String], _ answers: Answers) async throws -> ChatSession {
            let c = try await rt.openChat(storedID: chat, title: nil, profile: "default", waitForResume: true)
            for id in approvals {
                let asked = ServerRequest(id: "req-\(id)", method: "approval",
                                          params: .object(["session_id": .string(c.runtimeID), "request_id": .string(id),
                                                           "command": "rm -rf /tmp/cache", "description": "Clear the cache"]))
                Task { answers.given[id] = await c.answer(serverRequest: asked)?["choice"]?.stringValue ?? "nothing" }
            }
            try #require(await until { c.cards.count == approvals.count })
            return c
        }
        private func says(_ words: String, in c: ChatSession) -> Bool {
            c.items.contains { if case .user(let text, _) = $0.kind { return text == words }; return false }
        }

        @Test func aReplyGoesOutAndHomeStaysInFront() async throws {
            try await onHome { m, rt in
                let words = "Thanks, two bags then"
                m.route(from: notification(["profile": "default"]), action: LocalNotifier.replyAction, replyText: words)
                #expect(stayed(m), "turned to the chat at once")
                await m.routing?.value
                let c = try #require(rt.chatForStored(chat))
                #expect(says(words, in: c), "the reply didn't go")
                #expect(stayed(m), "turned to the chat once the reply was out")
                #expect(ComposerDrafts.load(for: c) == nil && c.banner == nil, "a reply that went is kept")
            }
        }

        @Test func anApprovalAnsweredWithNoSecondQuestionLeavesHomeInFront() async throws {
            for (action, choice) in [(LocalNotifier.approveOnceAction, "once"), (LocalNotifier.denyAction, "deny")] {
                try await onHome { m, rt in
                    let answers = Answers(), c = try await opened(rt, approvals: ["ap-1", "ap-2"], answers)
                    m.route(from: notification(["profile": "default", "request_id": "ap-2"]), action: action)
                    #expect(stayed(m), "turned to the chat at once, \(choice)")
                    await m.routing?.value
                    #expect(await until { answers.given["ap-2"] != nil }, "not answered, \(choice)")
                    #expect(answers.given == ["ap-2": choice] && c.cards.count == 1)
                    #expect(stayed(m), "turned to the chat once answered, \(choice)")
                }
            }
        }

        /// An Approve or a Deny that names no request: the app can't tell which one was meant, so it asks once more on the chat's
        /// page, whatever Confirm approvals says. The chat comes to the front for it, and nothing is answered yet.
        @Test func anAnswerThatNamesNoRequestIsAskedAboutOnceMore() async throws {
            for (action, choice) in [(LocalNotifier.approveOnceAction, "once"), (LocalNotifier.denyAction, "deny")] {
                try await onHome { m, rt in
                    let answers = Answers(), c = try await opened(rt, approvals: ["ap-1"], answers)
                    m.route(from: notification(["profile": "default"]), action: action)
                    #expect(stayed(m), "turned to the chat before its approval was looked for, \(choice)")
                    await m.routing?.value
                    #expect(c.cards.count == 1 && answers.given.isEmpty, "answered at once, \(choice)")
                    let asked = m.approvalConfirm
                    #expect(asked?.choice == choice && asked?.storedID == c.storedID && asked?.cardID == c.cards.first?.id, "it isn't asked about, \(choice)")
                    #expect(asks(m, for: chat), "the chat stayed behind, \(choice)")
                }
            }
        }

        #if os(iOS)
        /// The Live Activity's buttons go the same way: one that names its request answers that one, and one that names none is
        /// asked about once more.
        @Test func theLiveActivitysAnswerIsAskedAboutWhenItNamesNoRequest() async throws {
            for named in ["ap-1", nil] {
                try await onHome { m, rt in
                    let answers = Answers(), c = try await opened(rt, approvals: ["ap-1"], answers)
                    let activity = HermesTurnAttributes(sessionTitle: "Beans", storedSessionID: chat, connectionID: "", profile: "default")
                    var state = HermesTurnAttributes.ContentState(phase: "waiting", detail: "Clear the cache", outputTokens: 0, contextPercent: nil, needsAttention: true)
                    state.attentionRequest = named
                    m.open(activity.approvalURL(choice: "once", state: state))
                    #expect(await until { m.approvalConfirm != nil || !answers.given.isEmpty }, "neither asked nor answered, \(named ?? "no name")")
                    #expect(answers.given == (named == nil ? [:] : ["ap-1": "once"]), "answered \(answers.given), \(named ?? "no name")")
                    #expect(c.cards.count == (named == nil ? 1 : 0), "\(named ?? "no name")")
                    #expect((m.approvalConfirm?.cardID == "req-ap-1") == (named == nil), "asked \(m.approvalConfirm?.cardID ?? "nothing"), \(named ?? "no name")")
                }
            }
        }
        #endif

        /// Named and gone, or not named with two waiting: nothing is answered, and the chat comes to the front to say so.
        @Test func anApprovalThatIsGoneOrCannotBeToldApartOpensItsChat() async throws {
            for (about, waiting) in [(["request_id": "ap-0"], ["ap-1"]), ([:], ["ap-1", "ap-2"])] as [([String: String], [String])] {
                try await onHome { m, rt in
                    let answers = Answers(), c = try await opened(rt, approvals: waiting, answers)
                    m.route(from: notification(about.merging(["profile": "default"]) { a, _ in a }), action: LocalNotifier.approveOnceAction)
                    #expect(stayed(m), "turned to the chat before it was looked for, \(about)")
                    #expect(await until { m.pendingRoute != nil }, "nothing says that nothing was answered, \(about)")
                    #expect(asks(m, for: chat))
                    #expect(answers.given.isEmpty && c.cards.count == waiting.count)
                    #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat, "the list can't take it, \(about)")
                }
            }
        }

        /// The gateway doesn't have the chat: the words didn't go, and its page says why.
        @Test func aReplyThatCannotBeSentOpensItsChat() async throws {
            let gone = "20261001_000000_nobody"
            try await onHome { m, _ in
                m.route(from: notification(["session_id": gone, "profile": "default"]), action: LocalNotifier.replyAction, replyText: "Anyone there?")
                #expect(stayed(m))
                #expect(await until { m.pendingRoute != nil }, "nothing says that the reply didn't go")
                #expect(asks(m, for: gone))
            }
        }

        /// The demo's chat, attached, on which the gateway refuses `method` from here on.
        private func opened(_ rt: GatewayRuntime, refusing method: String, _ error: any Error) async throws -> ChatSession {
            let c = try await opened(rt, approvals: [], Answers())
            c.gatewayStandIn = { asked, params in
                if asked == method { throw error }
                return try await rt.rpc(asked, params, owner: "default")
            }
            return c
        }

        /// The chat is there, and the gateway doesn't take the words: only a row in the chat says so.
        @Test func aReplyTheGatewayRefusesOpensItsChat() async throws {
            try await onHome { m, rt in
                let c = try await opened(rt, refusing: "prompt.submit", RPCError(code: 5000, message: "not now"))
                m.route(from: notification(["profile": "default"]), action: LocalNotifier.replyAction, replyText: "Two bags then")
                #expect(stayed(m))
                #expect(await until { m.pendingRoute != nil }, "nothing says that the reply didn't go")
                #expect(asks(m, for: chat))
                #expect(c.items.contains { if case .error = $0.kind { return true }; return false }, "refused some other way")
            }
        }

        private let words = "Two bags then"

        /// The chat is here with its messages, and its attach fails: nothing in it has the words, so its reply bar does, before
        /// what's written there. A page that shows the chat is told.
        @Test func aReplyWhoseChatCannotBeAttachedIsKeptForItsReplyBar() async throws {
            for (draft, open) in [(nil, false), ("Three, I think", false), ("Three, I think", true)] as [(String?, Bool)] {
                try await onHome { m, rt in
                    let c = try await opened(rt, refusing: "session.resume", RPCError(code: 5000, message: "not now"))
                    try #require(!c.items.isEmpty)
                    c.resumeError = "not now"
                    if let draft { ComposerDrafts.save(draft, for: c) }
                    if open { c.cameOnScreen() }
                    m.route(from: notification(["profile": "default"]), action: LocalNotifier.replyAction, replyText: words)
                    await m.routing?.value
                    #expect(asks(m, for: chat))
                    #expect(!says(words, in: c) && c.resumeError != nil, "sent after all")
                    #expect(ComposerDrafts.load(for: c) == (draft.map { words + "\n\n" + $0 } ?? words))
                    #expect(c.unsent == (open ? [UnsentWords(words)] : []), "page open: \(open)")
                    let why = try #require(c.banner, "the chat doesn't say why")
                    #expect(why.hasPrefix("Your reply wasn't sent. ") && why.contains("not now"), "\(why)")
                }
            }
        }

        /// No chat at all: its bot isn't named, and the gateway can't be asked for it. Its runtime has stopped, so this takes the
        /// time a reply waits for the socket.
        @Test func aReplyWhoseChatCannotBeOpenedIsKeptForItsReplyBar() async throws {
            let other = "20261001_000000_nobody"
            try await onHome { m, rt in
                await rt.stop()
                await #expect(throws: (any Error).self) { try await rt.ownerProfile(ofStored: other) }
                m.route(from: notification(["session_id": other]), action: LocalNotifier.replyAction, replyText: words)
                await m.routing?.value
                try #require(rt.chatForStored(other) == nil, "there was a chat")
                #expect(asks(m, for: other))
                #expect(ComposerDrafts.load(for: ChatSession(runtime: rt, storedID: other, title: nil)) == words)
            }
        }

        /// The gateway goes while the answer is on its way: the one in use by then isn't asked for the chat.
        @Test func aLateFailureLeavesTheGatewayInUseByThenAlone() async throws {
            for method in ["session.resume", "prompt.submit"] {
                try await onHome { m, rt in
                    let c = try await opened(rt, approvals: [], Answers())
                    AppModel.activateStandInForTests = { _ in }
                    c.gatewayStandIn = { asked, params in
                        guard asked == method else { return try await rt.rpc(asked, params, owner: "default") }
                        await m.endDemo()
                        throw RPCError(code: 5000, message: "not now")
                    }
                    if method == "session.resume" { c.resumeError = "not now" }
                    m.route(from: notification(["profile": "default"]), action: LocalNotifier.replyAction, replyText: words)
                    await m.routing?.value
                    try #require(m.runtime == nil, "the gateway is still in use, \(method)")
                    #expect(stayed(m), "asked the wrong gateway, \(method)")
                    #expect(ComposerDrafts.load(for: c) == nil, "the demo's words are left, \(method)")
                }
            }
        }

        /// Refused, its turn over by then, or sent with no reply: the chat says which.
        @Test func anAnswerTheGatewayRefusesOpensItsChat() async throws {
            let errors: [any Error] = [RPCError(code: 5000, message: "not now"), SocketError.timeout("approval.respond"),
                                       RPCError(code: 4001, message: "stale_generation", data: ["reason": "stale_generation"])]
            for error in errors {
                try await onHome { m, rt in
                    let c = try await opened(rt, refusing: "approval.respond", error)
                    rt.handle(batch: [GatewayEvent(type: "gateway.ready", sessionID: "", payload: ["change_events": true, "session_authority": true])])
                    c.handle(event: GatewayEvent(type: "approval.request", sessionID: c.runtimeID, payload: [
                        "kind": "approval", "prompt_id": "p-1", "execution_generation": 1, "command": "rm -rf /tmp/cache",
                        "description": "Clear the cache", "choices": ["once", "deny"]]))
                    try #require(c.cards.map(\.id) == ["p-1"])
                    m.route(from: notification(["profile": "default", "request_id": "p-1"]), action: LocalNotifier.approveOnceAction)
                    #expect(stayed(m))
                    #expect(await until { m.pendingRoute != nil }, "nothing says that it may not be approved, \(error)")
                    #expect(asks(m, for: chat))
                }
            }
        }

        /// The app opens for these: the chat is asked for at once, and only once.
        @Test func aTapAndAnAnswerToConfirmOpenTheChatAtOnce() async throws {
            for action in [nil, LocalNotifier.approveOnceAction, LocalNotifier.denyAction] {
                try await onHome(confirm: "all") { m, rt in
                    let answers = Answers()
                    _ = try await opened(rt, approvals: ["ap-1", "ap-2"], answers)
                    m.route(from: notification(["profile": "default"]), action: action)
                    #expect(asks(m, for: chat), "\(action ?? "tapped")")
                    #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
                    // Two approvals wait and none is named, so it's over at once; it doesn't ask for the chat again.
                    let again = await until(1.5) { m.pendingRoute != nil }
                    #expect(!again, "asked for twice, \(action ?? "tapped")")
                    #expect(answers.given.isEmpty)
                }
            }
        }
    }
}
