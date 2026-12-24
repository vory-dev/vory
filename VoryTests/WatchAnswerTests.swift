#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

extension DemoNoTraceTests {
    /// An approval or a question answered on the Watch through this iPhone (#917): the Watch hears "ok" only for an answer the
    /// gateway took. On the app's own model in the demo, the way a request of the Watch's comes in, with the gateway's side of
    /// the answer played here. Inside DemoNoTraceTests, whose tests run one at a time.
    @MainActor
    @Suite struct WatchAnswers {
        private let chat = "20261014_093500_sprout"

        /// The answers that went to the gateway.
        @MainActor private final class Sent { var answers: [[String: JSONValue]] = [] }

        /// An approval from the gateway's queue, whose answer gets a reply.
        private var approval: PendingCard {
            PendingCard(id: "queue-req-1", method: "approval",
                        params: ["session_id": .string(chat), "request_id": "req-1", "command": "rm -rf build", "description": "Delete the build folder"],
                        viaApprovalRPC: true)
        }
        /// A question whose answer gets one.
        private var question: PendingCard {
            var card = PendingCard(id: "ask-1", method: "clarify", params: ["session_id": .string(chat), "question": "Which branch?", "choices": ["main", "next"]])
            card.promptID = "ask-1"
            card.generation = 1
            return card
        }

        /// The gateway's list of approvals that wait.
        private func list(_ cards: [PendingCard]) -> JSONValue { ["approvals": .array(cards.filter { $0.method == "approval" }.map(\.params))] }

        /// What the Watch hears for `request` about `card`, which is up in the chat (or gone, `up` false), when the gateway
        /// gives `reply` for the answer. `pending` is its list of approvals, `card` alone when nothing else is said. `before` sees the
        /// chat as the Watch asks, `after` once it has heard.
        private func heard(_ request: [String: Any], card: PendingCard, up: Bool = true, pending: (@MainActor () async throws -> JSONValue)? = nil,
                           before: @MainActor (ChatSession) -> Void = { _ in }, _ reply: @escaping @MainActor () throws -> JSONValue,
                           after: @MainActor (ChatSession, Sent) async -> Void = { _, _ in }) async throws -> [String: Any] {
            var heard: [String: Any] = [:]
            try await SharedSessionGate.run {
                AppModel.demoNotificationsAskForTests = {}
                AppModel.activateStandInForTests = nil
                let model = AppModel.shared, sent = Sent()
                var failure: Error?
                do {
                    await model.startDemo()
                    let rt = try #require(model.runtime)
                    try #require(model.isInDemo)
                    let c = try await rt.openChat(storedID: chat, title: nil, profile: "default", waitForResume: true)
                    try #require(c.resumeError == nil)
                    c.gatewayStandIn = { method, params in
                        switch method {
                        case "approval.respond", "clarify.respond":
                            sent.answers.append(params)
                            return try reply()
                        case "approval.pending":
                            if let pending { return try await pending() }
                            return list(up ? [card] : [])
                        default:
                            return try await rt.rpc(method, params, owner: "default")
                        }
                    }
                    c.cards = up ? [card] : []
                    before(c)
                    let about: [String: Any] = ["session": chat, "profile": "default", "card": card.id]
                    heard = await WatchSync.handle(about.merging(request) { $1 })
                    await after(c, sent)
                    c.cards = []
                    c.gatewayStandIn = nil
                } catch { failure = error }
                WatchSync.shared.follow(chat, on: false)
                AppModel.activateStandInForTests = { _ in }
                await model.endDemo()
                AppModel.activateStandInForTests = nil
                AppModel.demoNotificationsAskForTests = nil
                if let failure { throw failure }
            }
            return heard
        }

        private let deny: [String: Any] = ["op": "approval", "choice": "deny"]
        private let main: [String: Any] = ["op": "answer", "text": "main"]
        private let notFound = "The approval was not found. It may have been answered already."

        @Test func aDenyTheGatewayTookIsOK() async throws {
            let r = try await heard(deny, card: approval, { ["resolved": 1] }) { c, sent in
                #expect(sent.answers.map { $0["choice"] } == ["deny"] && c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == true && r["error"] == nil)
        }

        /// The card is back on the iPhone, and nothing was denied.
        @Test func aDenyTheGatewayRefusesIsNotOK() async throws {
            let r = try await heard(deny, card: approval, { throw RPCError(code: 4001, message: "session not found") }) { c, sent in
                #expect(sent.answers.count == 1 && c.cards.map(\.id) == ["queue-req-1"])
            }
            #expect(r["ok"] as? Bool == false, "the Watch hears that a refused Deny was taken")
            #expect(r["error"] as? String == "Your answer didn't go through. The approval is still waiting.")
        }

        @Test func aDenyForAnApprovalAnsweredElsewhereSaysSo() async throws {
            let r = try await heard(deny, card: approval, { ["resolved": 0] }) { c, sent in
                #expect(sent.answers.count == 1 && c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == false, "the Watch hears that a Deny nothing waited for was taken")
            #expect(r["error"] as? String == "That approval isn't waiting anymore.")
        }

        /// The connection went while the answer was out: it may have been taken.
        @Test func aDenyWithNoReplySaysThatItMayNotHaveGone() async throws {
            let r = try await heard(deny, card: approval, { throw SocketError.notConnected }) { _, sent in
                #expect(sent.answers.count == 1)
            }
            #expect(r["ok"] as? Bool == false, "the Watch hears that a Deny with no reply was taken")
            #expect(r["error"] as? String == "The gateway hasn't answered. Your answer may not have gone through.")
        }

        /// The approval went from this iPhone before the Watch's answer came, and the gateway doesn't list it. That it was
        /// answered is for the gateway to say.
        @Test func aDenyForAnApprovalThatIsGoneSaysSo() async throws {
            let r = try await heard(deny, card: approval, up: false, { ["resolved": 1] }) { _, sent in
                #expect(sent.answers.isEmpty)
            }
            #expect(r["ok"] as? Bool == false)
            #expect(r["error"] as? String == notFound)
        }

        /// A chat this iPhone has just opened asks for its approvals by itself, and the Watch's answer can come before that
        /// list. The Watch has the approval by its own card, the list by its request.
        @Test func aDenyGoesThroughWhenTheListComesLate() async throws {
            let request = deny.merging(["card": "card-1", "request": "req-1"]) { $1 }
            let r = try await heard(request, card: approval, up: false, pending: {
                try await Task.sleep(for: .seconds(1))
                return list([approval])
            }, { ["resolved": 1] }) { c, sent in
                #expect(sent.answers.map { $0["choice"] } == ["deny"], "the Deny didn't go to the gateway")
                #expect(c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == true, "the Watch hears \(r["error"] ?? "nothing")")
        }

        /// The list doesn't come in time. Nobody can say then that the approval is gone, and it isn't answered behind the person's
        /// back when the list does come.
        @Test func aDenyIsNotSentWhenTheListComesTooLate() async throws {
            let r = try await heard(deny, card: approval, up: false, pending: {
                try await Task.sleep(for: .seconds(13))
                return list([approval])
            }, { ["resolved": 1] }) { c, sent in
                let end = Date().addingTimeInterval(5)
                while c.cards.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
                // What it saw by then, if the list never came.
                #expect(c.cards.map(\.id) == ["queue-req-1"], "the list never came: cards \(c.cards.map(\.id)), sent \(sent.answers.count)")
                #expect(sent.answers.isEmpty, "answered after its time was over: \(sent.answers)")
            }
            #expect(r["ok"] as? Bool == false)
            #expect(r["error"] as? String == "The gateway hasn't answered. Your answer may not have gone through.")
        }

        /// The gateway gives no list at all, so nobody knows whether the approval is gone.
        @Test func aDenyIsNotCalledNotFoundWhenThereIsNoList() async throws {
            let r = try await heard(deny, card: approval, up: false, pending: { throw RPCError(code: 5000, message: "not now") },
                                    { ["resolved": 1] }) { _, sent in
                #expect(sent.answers.isEmpty)
            }
            #expect(r["ok"] as? Bool == false)
            #expect(r["error"] as? String == "The gateway hasn't answered. Your answer may not have gone through.")
        }

        @Test func aQuestionsAnswerTheGatewayTookIsOK() async throws {
            let r = try await heard(main, card: question, { ["status": "ok"] }) { c, sent in
                #expect(sent.answers.map { $0["answer"] } == ["main"] && c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == true && r["error"] == nil)
        }

        @Test func aQuestionsAnswerTheGatewayRefusesIsNotOK() async throws {
            let r = try await heard(main, card: question, { throw RPCError(code: 5000, message: "not now") }) { c, sent in
                #expect(sent.answers.count == 1 && c.cards.map(\.id) == ["ask-1"])
            }
            #expect(r["ok"] as? Bool == false, "the Watch hears that a refused answer was taken")
            #expect(r["error"] as? String == "Your answer didn't go through. The question is still waiting.")
        }

        @Test func aQuestionAnsweredElsewhereSaysSo() async throws {
            let r = try await heard(main, card: question, { ["status": "already_resolved"] }) { c, sent in
                #expect(sent.answers.count == 1 && c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == false, "the Watch hears that an answer nothing waited for was taken")
            #expect(r["error"] as? String == "That question isn't waiting anymore.")
        }

        /// How many answers set out while the connection was down.
        @MainActor private final class Down { var early = 0 }

        /// What the Watch hears when the connection is down as its answer comes, and up again after `seconds`. `meanwhile` sees
        /// the chat while it's down.
        private func heardOverAGap(_ request: [String: Any], card: PendingCard, up: Bool = true, seconds: Double, _ reply: JSONValue,
                                   meanwhile: @escaping @MainActor (ChatSession) -> Void = { _ in },
                                   after: @MainActor (ChatSession, Sent) async -> Void) async throws -> [String: Any] {
            let down = Down()
            let r = try await heard(request, card: card, up: up, before: { c in
                c.runtime.socketState = .connecting
                // An answer that sets out without a connection is counted, and refused.
                c.readyStandIn = { if !c.runtime.socketState.isOpen { down.early += 1; throw SocketError.notConnected } }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(seconds / 2))
                    meanwhile(c)
                    try? await Task.sleep(for: .seconds(seconds / 2))
                    c.runtime.socketState = .open
                }
            }, { reply }, after: { c, sent in
                await after(c, sent)
                c.readyStandIn = nil
            })
            #expect(down.early == 0, "an answer set out without a connection")
            return r
        }

        /// A request of the Watch's can wake the iPhone, whose connection is only just coming then.
        @Test func aDenyWaitsForTheConnection() async throws {
            let r = try await heardOverAGap(deny, card: approval, seconds: 1, ["resolved": 1]) { c, sent in
                #expect(sent.answers.map { $0["choice"] } == ["deny"], "sent \(sent.answers)")
                #expect(c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == true, "the Watch hears \(r["error"] ?? "nothing")")
        }

        /// The connection comes after the time an answer has: the Watch has said by then that it didn't go, so it doesn't go.
        @Test func aDenyDoesNotGoOnceItsTimeIsOver() async throws {
            let r = try await heardOverAGap(deny, card: approval, seconds: 13, ["resolved": 1]) { c, sent in
                let end = Date().addingTimeInterval(15)
                while !c.runtime.socketState.isOpen, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
                #expect(c.runtime.socketState.isOpen, "the connection never came: \(c.runtime.socketState)")
                try? await Task.sleep(for: .milliseconds(500))
                #expect(sent.answers.isEmpty, "sent after it was said not to have gone: \(sent.answers)")
                #expect(c.cards.map(\.id) == ["queue-req-1"])
            }
            #expect(r["ok"] as? Bool == false && r["waiting"] as? Bool == true)
            #expect(r["error"] as? String == "Your answer didn't go through. The approval is still waiting.")
        }

        /// The question comes up while the answer waits. The answer has the words a question takes, by the card it goes to.
        @Test func aQuestionThatComesUpMeanwhileGetsItsAnswer() async throws {
            let question = question
            let r = try await heardOverAGap(main, card: question, up: false, seconds: 1, ["status": "ok"], meanwhile: { $0.cards = [question] }) { c, sent in
                #expect(sent.answers.map { $0["answer"] } == ["main"], "sent \(sent.answers)")
                #expect(c.cards.isEmpty)
            }
            #expect(r["ok"] as? Bool == true, "the Watch hears \(r["error"] ?? "nothing")")
        }
    }
}
#endif
