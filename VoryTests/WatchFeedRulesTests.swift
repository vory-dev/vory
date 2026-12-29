import Foundation
import Observation
import Testing
@testable import VoryCore

/// #387: the Watch chat's rules. Which rows the Watch shows, when it reads a chat (never at rest), which arrivals it
/// announces (nothing on a first read, a wrist-raise read of rows already seen, or a switch of path), how long the iPhone
/// follows a chat for it, which turn calls the iPhone passes on, and the cards on the phone path.
@Suite struct WatchFeedRulesTests {
    private func user(_ id: String, _ t: String = "hi") -> TranscriptItem { TranscriptItem(id: id, kind: .user(text: t, attachments: [])) }
    private func reply(_ id: String, _ t: String = "done", streaming: Bool = false) -> TranscriptItem {
        TranscriptItem(id: id, kind: .assistant(text: t, reasoning: nil, streaming: streaming))
    }
    private func tool(_ id: String, _ name: String, _ status: ToolActivity.Status = .done) -> TranscriptItem {
        TranscriptItem(id: id, kind: .tool(ToolActivity(id: id, name: name, status: status)))
    }

    // MARK: Rows

    @Test func aReplyStillBeingWrittenAndAThinkingOnlyStepAreNotShown() {
        let thinking = TranscriptItem(id: "t", kind: .assistant(text: "", reasoning: "weighing it", streaming: false))
        let rows = [user("u"), thinking, tool("a", "terminal"), reply("r1"), reply("r2", streaming: true)]
        #expect(WatchFeedRules.settled(rows).map(\.id) == ["u", "a", "r1"])
    }

    @Test func thisTurnsStepsAreTheToolsAfterTheLastMessageOfYours() {
        let rows = [user("u1"), tool("a", "read_file"), reply("r1"), user("u2"), tool("b", "terminal"), tool("c", "web_search", .running)]
        #expect(WatchFeedRules.turnTools(rows).map(\.name) == ["terminal", "web_search"])
        #expect(WatchFeedRules.turnTools([tool("x", "terminal")]).map(\.name) == ["terminal"])
    }

    // MARK: When the Watch reads a chat

    @Test func onlyThePhonePathPollsAndOnlyWhileATurnRuns() {
        #expect(WatchFeedRules.pollInterval(route: .throughPhone, working: true) == 2)
        #expect(WatchFeedRules.pollInterval(route: .throughPhone, working: false) == nil)
        #expect(WatchFeedRules.pollInterval(route: .live, working: true) == nil)
        #expect(WatchFeedRules.pollInterval(route: .live, working: false) == nil)
        #expect(WatchFeedRules.pollInterval(route: .offline, working: true) == nil)
    }

    @Test func comingForwardAndThePhoneComingBackReadAChatOnThePhonePath() {
        #expect(WatchFeedRules.refreshes(.sceneActive, route: .throughPhone))
        #expect(WatchFeedRules.refreshes(.phoneReachable, route: .throughPhone))
        #expect(WatchFeedRules.refreshes(.chatChanged, route: .throughPhone))
        #expect(WatchFeedRules.refreshes(.sceneActive, route: .offline))
        #expect(WatchFeedRules.refreshes(.phoneReachable, route: .offline))
    }

    @Test func theLivePathIgnoresWhatOnlyThePhonePathNeeds() {
        #expect(WatchFeedRules.refreshes(.sceneActive, route: .live))
        #expect(WatchFeedRules.refreshes(.liveChanged, route: .live))
        #expect(!WatchFeedRules.refreshes(.chatChanged, route: .live))
        #expect(!WatchFeedRules.refreshes(.poll, route: .live))
        #expect(!WatchFeedRules.refreshes(.phoneReachable, route: .live))
        #expect(!WatchFeedRules.refreshes(.poll, route: .offline))
    }

    // MARK: Arrivals

    /// A live attach that failed waits 30 s before the live path is tried again, and on the phone path at rest nothing
    /// else wakes the chat (no poll, the socket already open): it stayed there, every read waking the iPhone. The retry
    /// gets its own wake, only in that state.
    @Test func aFailedLiveAttachIsTriedAgainOnlyOnThePhonePathWithTheSocketUp() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let later = now.addingTimeInterval(30)
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: later, now: now) == 30)
        // The socket down: its coming back wakes the chat.
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: false, retryAt: later, now: now) == nil)
        // On the live path, or offline: nothing to retry.
        #expect(WatchFeedRules.liveRetryWake(route: .live, socketUsable: true, retryAt: later, now: now) == nil)
        #expect(WatchFeedRules.liveRetryWake(route: .offline, socketUsable: true, retryAt: later, now: now) == nil)
    }

    /// On the phone path with the socket up and no retry pending, the live path is tried at once. The socket had opened
    /// while the phone path's read was out: its change went by unseen, and the Watch stayed on the phone path with the
    /// socket up for as long as the chat was open (a test that broke the socket and let it come back, 2026-10-20).
    @Test func thePhonePathWithTheSocketUpAndNoRetryPendingTriesTheLivePathAtOnce() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: .distantPast, now: now) == 0)
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: now, now: now) == 0)
        // A retry pending still waits for it.
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: now.addingTimeInterval(12), now: now) == 12)
        // The socket down: no wake, its coming back wakes the chat.
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: false, retryAt: .distantPast, now: now) == nil)
    }

    /// The try at once can't become a loop: one that fails waits its 30 seconds, one that works leaves the phone path.
    @Test func aTryAtOnceThatFailsWaitsItsThirtySecondsAndOneThatWorksNeedsNoWake() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let retryAt = WatchFeedRules.retryAfterFailedAttach(now: now)
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: retryAt, now: now) == 30)
        #expect(WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: true, retryAt: retryAt, now: now.addingTimeInterval(0.5)) == 29.5)
        #expect(WatchFeedRules.liveRetryWake(route: .live, socketUsable: true, retryAt: .distantPast, now: now) == nil)
    }

    /// Over a run of reads a second apart, every try at once failing: one wake at once when the socket comes up, then
    /// the 30-second waits; the socket going down and up again within a wait brings no second one.
    @Test func aSocketComingUpGivesAtMostOneWakeAtOnce() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var retryAt = Date.distantPast, atOnce: [Int] = []
        for (second, up) in [false, false, true, true, true, false, true, true].enumerated() {
            let now = start.addingTimeInterval(TimeInterval(second))
            guard let wait = WatchFeedRules.liveRetryWake(route: .throughPhone, socketUsable: up, retryAt: retryAt, now: now) else { continue }
            if wait == 0 { atOnce.append(second); retryAt = WatchFeedRules.retryAfterFailedAttach(now: now) }
        }
        #expect(atOnce == [2])
    }

    /// The socket coming up while the phone path's read is out wakes the chat, once (`WatchFeedSocketWatch`): watched
    /// only after the read, as it was, that change went by unseen and the chat stayed on the phone path.
    @MainActor @Test func aSocketThatComesUpWhileThePhoneReadIsOutStillWakesTheChatOnce() async {
        let socket = FakeSocket(), wakes = Count()
        await WatchFeedSocketWatch.across({ socket.up }, read: {
            await Task.yield()
            socket.up = true
            await Task.yield()
            socket.up = false
            socket.up = true
        }, changed: { wakes.add() })
        #expect(wakes.value == 1)
        // Nothing changed during the read: no wake.
        let still = Count()
        await WatchFeedSocketWatch.across({ socket.up }, read: { await Task.yield() }, changed: { still.add() })
        #expect(still.value == 0)
    }

    @Test func aFirstReadAnnouncesNothing() {
        var gate = WatchFeedEventGate()
        #expect(gate.arrivals(items: [user("u"), reply("r")], cardIDs: ["c1"]).isEmpty)
    }

    @Test func aNewReplyIsAnnouncedOnceAndAReadOfRowsAlreadySeenIsQuiet() {
        var gate = WatchFeedEventGate()
        _ = gate.arrivals(items: [user("u")], cardIDs: [])
        #expect(gate.arrivals(items: [user("u"), reply("r")], cardIDs: []) == [.replyArrived(itemID: "r")])
        // A wrist raise reads the chat again: the same rows say nothing.
        #expect(gate.arrivals(items: [user("u"), reply("r")], cardIDs: []).isEmpty)
    }

    @Test func aReplyIsAnnouncedWhenItIsDoneNotWhileItIsWritten() {
        var gate = WatchFeedEventGate()
        _ = gate.arrivals(items: WatchFeedRules.settled([user("u")]), cardIDs: [])
        #expect(gate.arrivals(items: WatchFeedRules.settled([user("u"), reply("r", streaming: true)]), cardIDs: []).isEmpty)
        #expect(gate.arrivals(items: WatchFeedRules.settled([user("u"), reply("r")]), cardIDs: []) == [.replyArrived(itemID: "r")])
    }

    @Test func aSwitchOfPathOnlyLearnsWhatIsThere() {
        var gate = WatchFeedEventGate()
        _ = gate.arrivals(items: [user("live-u"), reply("live-r")], cardIDs: [])
        // The phone path's rows carry other ids for the same messages.
        gate.reseed()
        #expect(gate.arrivals(items: [user("hist-u"), reply("hist-r")], cardIDs: ["c1"]).isEmpty)
        #expect(gate.arrivals(items: [user("hist-u"), reply("hist-r"), reply("hist-r2")], cardIDs: ["c1"]) == [.replyArrived(itemID: "hist-r2")])
    }

    /// A live chat shows its cached transcript while it resumes, and the resume's history brought a row the cache didn't
    /// have, announced as an arrival: a buzz on opening, 2 of 6 opens in range B's gates (history row h-5-4, the read
    /// right after the first load). What is there when the load completes is learned, whichever read gets there first.
    @Test func aReadRightAfterTheFirstLoadAnnouncesNothing() {
        var gate = WatchFeedEventGate()
        // The open's read: the cached transcript, the chat still resuming.
        #expect(gate.arrivals(items: [user("u"), reply("h-5-3")], cardIDs: [], loaded: false).isEmpty)
        // A liveChanged read as the resume lands: the history, with a row the cache didn't have and a card waiting.
        #expect(gate.arrivals(items: [user("u"), reply("h-5-3"), reply("h-5-4")], cardIDs: ["c1"], loaded: true).isEmpty)
        // Read again straight after: quiet.
        #expect(gate.arrivals(items: [user("u"), reply("h-5-3"), reply("h-5-4")], cardIDs: ["c1"]).isEmpty)
        // A reply that comes after the load is announced.
        #expect(gate.arrivals(items: [user("u"), reply("h-5-3"), reply("h-5-4"), reply("r")], cardIDs: ["c1"]) == [.replyArrived(itemID: "r")])
    }

    @Test func aCardAndAFailedTurnAreAnnounced() {
        var gate = WatchFeedEventGate()
        _ = gate.arrivals(items: [user("u")], cardIDs: [])
        #expect(gate.arrivals(items: [user("u")], cardIDs: ["c1"]) == [.cardArrived(cardID: "c1")])
        let failed = TranscriptItem(id: "e", kind: .error(text: "Your request was not processed"))
        #expect(gate.arrivals(items: [user("u"), failed], cardIDs: ["c1"]) == [.turnFailed(itemID: "e")])
        let interrupted = reply("i", "Operation interrupted.")
        #expect(gate.arrivals(items: [user("u"), failed, interrupted], cardIDs: ["c1"]) == [.turnFailed(itemID: "i")])
    }

    @Test func oneReadWithSeveralArrivalsAnnouncesTheCardFirstThenAFailureThenTheNewestReply() {
        #expect(WatchFeedEventGate.strongest([.replyArrived(itemID: "a"), .cardArrived(cardID: "c"), .turnFailed(itemID: "e")]) == .cardArrived(cardID: "c"))
        #expect(WatchFeedEventGate.strongest([.replyArrived(itemID: "a"), .turnFailed(itemID: "e")]) == .turnFailed(itemID: "e"))
        #expect(WatchFeedEventGate.strongest([.replyArrived(itemID: "a"), .replyArrived(itemID: "b")]) == .replyArrived(itemID: "b"))
        #expect(WatchFeedEventGate.strongest([]) == nil)
    }

    // MARK: The iPhone's follow

    @Test func theFollowLastsTenMinutesFromTheLastRequestAndEndsWhenTheWatchLeaves() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var follow = WatchFollow()
        #expect(!follow.isActive(now: t0))
        follow.renew(now: t0)
        #expect(follow.isActive(now: t0.addingTimeInterval(599)))
        #expect(!follow.isActive(now: t0.addingTimeInterval(600)))
        // Each request renews it.
        follow.renew(now: t0.addingTimeInterval(500))
        #expect(follow.isActive(now: t0.addingTimeInterval(1_000)))
        follow.end()
        #expect(!follow.isActive(now: t0.addingTimeInterval(501)))
    }

    @Test func theIPhonePassesOnATurnStartingOrEndingAndItsCardsNotEveryUpdate() {
        #expect(WatchFeedRules.tellsWatch(.start))
        #expect(WatchFeedRules.tellsWatch(.end))
        #expect(WatchFeedRules.tellsWatch(.showCards))
        #expect(!WatchFeedRules.tellsWatch(.update))
        #expect(!WatchFeedRules.tellsWatch(.voiceMode))
    }

    // MARK: Problems and cards

    @Test func aFailureReadsAsItsKind() {
        #expect(WatchFeedProblem.from("Your request was not processed.").kind == .notProcessed)
        #expect(WatchFeedProblem.from("Your iPhone is not reachable.", phoneAway: true).kind == .phoneAway)
        #expect(WatchFeedProblem.from("could not open the chat").kind == .sendFailed)
    }

    // MARK: Stop (#684)

    /// A refused Stop's three wordings (ChatSession's banner, #683) read as a refusal to stop, whichever way they come.
    @Test func aRefusedStopsWordsReadAsARefusalToStop() {
        for words in ["The reply couldn't be stopped. Try Stop again.", "The reply couldn't be stopped.",
                      "The reply couldn't be stopped: unknown session"] {
            #expect(WatchFeedProblem.from(words) == WatchFeedProblem(kind: .stopRefused, text: words))
        }
    }

    /// The iPhone's answer to the Watch's Stop: "ok" false is the refusal in its words; "ok" is nothing to say.
    @Test func theIPhonesAnswerToAStopIsTheLine() {
        let refused = WatchFeedRules.stopProblem(answer: ["ok": false, "error": "The reply couldn't be stopped. Try Stop again."])
        #expect(refused == WatchFeedProblem(kind: .stopRefused, text: "The reply couldn't be stopped. Try Stop again."))
        #expect(WatchFeedRules.stopProblem(answer: ["ok": false]) == WatchFeedProblem(kind: .stopRefused, text: "The reply couldn't be stopped."))
        #expect(WatchFeedRules.stopProblem(answer: ["ok": true]) == nil)
    }

    /// The iPhone's demo ended as the Watch stopped (#502's word, "demoEnded"): not a refusal to stop, so no line.
    @Test func anAnswerThatTheDemoEndedIsNoRefusal() {
        #expect(WatchFeedRules.stopProblem(answer: ["ok": false, "error": "The demo ended on your iPhone.", "demoEnded": true]) == nil)
        #expect(WatchFeedRules.stopProblem(answer: ["ok": false, "error": "The reply couldn't be stopped.", "demoEnded": false]) != nil)
    }

    /// One line, never two: on the live path the chat's banner says the refusal too, and it is the same line.
    @Test func aRefusalSaidTwiceIsOneLine() {
        let words = "The reply couldn't be stopped. Try Stop again."
        let fromStop = WatchFeedProblem(kind: .stopRefused, text: words)
        let afterStop = WatchFeedRules.problemAfterStop(nil, refusal: fromStop)
        let fromBanner = WatchFeedProblem.from(words)
        #expect(afterStop == fromBanner)
        #expect(WatchFeedRules.problemAfterStop(fromBanner, refusal: fromStop) == fromStop)
        // A second refusal replaces the first.
        let second = WatchFeedProblem(kind: .stopRefused, text: "The reply couldn't be stopped.")
        #expect(WatchFeedRules.problemAfterStop(fromStop, refusal: second) == second)
    }

    /// A Stop taken clears a refusal to stop, and leaves any other line.
    @Test func aStopTakenClearsOnlyARefusalToStop() {
        let refused = WatchFeedProblem(kind: .stopRefused, text: "The reply couldn't be stopped.")
        let away = WatchFeedProblem(kind: .phoneAway, text: "Your iPhone is not reachable.")
        #expect(WatchFeedRules.problemAfterStop(refused, refusal: nil) == nil)
        #expect(WatchFeedRules.problemAfterStop(away, refusal: nil) == away)
        #expect(WatchFeedRules.problemAfterStop(nil, refusal: nil) == nil)
    }

    /// The turn over, a refusal to stop it goes; any other line stays.
    @Test func theTurnsEndClearsOnlyARefusalToStop() {
        let refused = WatchFeedProblem(kind: .stopRefused, text: "The reply couldn't be stopped.")
        let failed = WatchFeedProblem(kind: .sendFailed, text: "could not open the chat")
        #expect(WatchFeedRules.problemAfterTurn(refused) == nil)
        #expect(WatchFeedRules.problemAfterTurn(failed) == failed)
    }

    /// The iPhone out of reach when the Watch stops: said as the iPhone away, as a send's is.
    @Test func aStopThatCannotReachTheIPhoneSaysSo() {
        #expect(WatchFeedProblem.from("Your iPhone is not reachable.", phoneAway: true).kind == .phoneAway)
    }

    // MARK: An answer to a card (#917)

    private let approval = PendingCard(id: "card-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"])
    private let question = PendingCard(id: "ask-1", method: "clarify", params: ["question": "Which branch?"])

    /// Only an answer the gateway took says nothing. Each other end has words of its own, for an approval and a question.
    @Test func onlyAnAnswerTheGatewayTookSaysNothing() {
        #expect(WatchFeedRules.answerWords(.taken, approval: true) == nil && WatchFeedRules.answerWords(.taken, approval: false) == nil)
        #expect(WatchFeedRules.answerWords(.over, approval: true) == "That approval isn't waiting anymore.")
        #expect(WatchFeedRules.answerWords(.over, approval: false) == "That question isn't waiting anymore.")
        #expect(WatchFeedRules.answerWords(.notTaken, approval: true) == "Your answer didn't go through. The approval is still waiting.")
        #expect(WatchFeedRules.answerWords(.notTaken, approval: false) == "Your answer didn't go through. The question is still waiting.")
        for approval in [true, false] {
            #expect(WatchFeedRules.answerWords(.unknown, approval: approval) == "The gateway hasn't answered. Your answer may not have gone through.")
        }
    }

    /// What the iPhone replies is the line the Watch would show for the same end on its own socket.
    @Test func theIPhonesReplyIsTheLineTheWatchsOwnSocketGives() {
        for card in [approval, question] {
            for end in [ChatSession.AnswerOutcome.taken, .over, .notTaken, .unknown] {
                let reply = WatchFeedRules.answerReply(end, approval: card.method == "approval")
                #expect(reply["ok"] as? Bool == (end == .taken))
                #expect(WatchFeedRules.answerProblem(reply: reply, to: card) == WatchFeedRules.answerProblem(end, to: card), "\(card.method), \(end)")
            }
        }
    }

    /// An iPhone from before this says "ok", or its own words for a card it doesn't have. The demo's end is no failure.
    @Test func anOlderIPhonesReplyIsRead() {
        #expect(WatchFeedRules.answerProblem(reply: ["ok": true], to: approval) == nil)
        #expect(WatchFeedRules.answerProblem(reply: ["ok": false, "error": "no such card"], to: approval)
                == WatchFeedProblem(kind: .answerFailed, text: "The approval was not found. It may have been answered already.", card: "req-1",
                                      earlier: "Your answer to an earlier approval may not have gone through."))
        #expect(WatchFeedRules.answerProblem(reply: ["ok": false, "error": "no such card"], to: question)?.text
                == "The question was not found. It may have been answered already.")
        #expect(WatchFeedRules.answerProblem(reply: ["ok": false], to: approval)?.text == "The iPhone could not answer it.")
        #expect(WatchFeedRules.answerProblem(reply: ["ok": false, "error": "The demo ended on your iPhone.", "demoEnded": true], to: approval) == nil)
        #expect(WatchFeedRules.answerProblem(noReply: "Your iPhone is not reachable.", to: approval).text
                == "Your iPhone is not reachable. Your answer may not have gone through.")
    }

    /// One line at most. An answer clears an earlier answer's failure as it goes out, and leaves any other line.
    @Test func anAnswerGoingOutClearsOnlyAnAnswersFailure() {
        let failed = WatchFeedRules.answerProblem(.notTaken, to: approval)
        let away = WatchFeedProblem(kind: .phoneAway, text: "Your iPhone is not reachable.")
        #expect(WatchFeedRules.problemAtAnswer(failed) == nil)
        #expect(WatchFeedRules.problemAtAnswer(away) == away)
        #expect(WatchFeedRules.problemAfterAnswer(away, failure: failed) == failed)
    }

    /// Two answers out at once: the first is slow, the second is refused, then the first is taken. The second's line stays,
    /// since that card still waits.
    @Test func anAnswerTakenLateLeavesTheOtherCardsLine() {
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        var line = WatchFeedRules.problemAtAnswer(nil)
        line = WatchFeedRules.problemAtAnswer(line)
        line = WatchFeedRules.problemAfterAnswer(line, failure: WatchFeedRules.answerProblem(.notTaken, to: other))
        #expect(line?.card == "req-2")
        let afterTheFirst = WatchFeedRules.problemAfterAnswer(line, failure: WatchFeedRules.answerProblem(.taken, to: approval))
        #expect(afterTheFirst == line, "the refused answer's line went with another card's: \(afterTheFirst?.text ?? "no line")")
    }

    /// An answer that wasn't taken, whose card has gone by the time it's back: the card was answered on another device, so
    /// nothing says that it still waits. Either card of one approval counts as up, and another approval's doesn't.
    @Test func anAnswerNotTakenIsOverOnceItsCardIsGone() {
        let queued = PendingCard(id: "queue-req-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"], viaApprovalRPC: true)
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        for up in [[approval], [queued], [other, queued]] {
            #expect(WatchFeedRules.endNow(.notTaken, of: approval, in: up) == .notTaken, "\(up.map(\.id))")
        }
        #expect(WatchFeedRules.endNow(.notTaken, of: queued, in: [approval]) == .notTaken)
        for up in [[], [other], [question]] {
            #expect(WatchFeedRules.endNow(.notTaken, of: approval, in: up) == .over, "\(up.map(\.id))")
        }
        #expect(WatchFeedRules.endNow(.notTaken, of: question, in: [question]) == .notTaken)
        #expect(WatchFeedRules.endNow(.notTaken, of: question, in: [approval]) == .over)
        // What the others say doesn't depend on the card.
        for end in [ChatSession.AnswerOutcome.taken, .over, .unknown] {
            #expect(WatchFeedRules.endNow(end, of: approval, in: []) == end && WatchFeedRules.endNow(end, of: approval, in: [approval]) == end, "\(end)")
        }
    }

    /// The Watch hears of a card that came back a moment after its answer's end. If the card goes before that, no read has it
    /// go, and "still waiting" stayed for good. So it's put back with the line, and the next read takes both away.
    @Test func aCardThatStillWaitsIsBackWithItsLine() {
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        let queued = PendingCard(id: "queue-req-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"], viaApprovalRPC: true)
        let failed = WatchFeedRules.answerProblem(.notTaken, to: approval)
        let back = WatchFeedRules.cardsAfterAnswer([other], to: approval, failure: failed)
        #expect(back.map(\.id) == ["card-2", "card-1"])
        #expect(WatchFeedRules.problemAfterCards(failed, was: back, now: [other]) == nil, "the line stays though its card is gone")
        // Never twice, by either card of the approval.
        #expect(WatchFeedRules.cardsAfterAnswer([approval], to: approval, failure: failed).map(\.id) == ["card-1"])
        #expect(WatchFeedRules.cardsAfterAnswer([queued], to: approval, failure: failed).map(\.id) == ["queue-req-1"])
        // Taken, it goes. Over, or with no reply, the cards are what the next read says.
        #expect(WatchFeedRules.cardsAfterAnswer([approval, other], to: approval, failure: nil).map(\.id) == ["card-2"])
        for end in [ChatSession.AnswerOutcome.over, .unknown] {
            let line = WatchFeedRules.answerProblem(end, to: approval)
            #expect(WatchFeedRules.cardsAfterAnswer([other], to: approval, failure: line).map(\.id) == ["card-2"], "\(end)")
        }
    }

    /// "Still waiting" goes when its card does, by the approval's own card or the queue's. It stays when the card comes
    /// back after the answer failed, and when another card goes. The other ends' lines stay when their card goes.
    @Test func stillWaitingGoesWithItsCard() {
        let queued = PendingCard(id: "queue-req-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"], viaApprovalRPC: true)
        let failed = WatchFeedRules.answerProblem(.notTaken, to: approval)
        #expect(failed?.card == "req-1" && WatchFeedRules.answerProblem(.notTaken, to: question)?.card == "ask-1")
        #expect(WatchFeedRules.problemAfterCards(failed, was: [], now: [approval]) == failed)
        #expect(WatchFeedRules.problemAfterCards(failed, was: [approval], now: [queued]) == failed)
        #expect(WatchFeedRules.problemAfterCards(failed, was: [approval, question], now: [approval]) == failed)
        #expect(WatchFeedRules.problemAfterCards(failed, was: [queued], now: []) == nil)
        for end in [ChatSession.AnswerOutcome.over, .unknown] {
            let line = WatchFeedRules.answerProblem(end, to: approval)
            #expect(line?.waits == false && WatchFeedRules.problemAfterCards(line, was: [approval], now: []) == line, "\(end)")
        }
    }

    /// The line stands under the card in front only when it's about that card, by the approval's own card or the queue's. Under
    /// another card "The gateway hasn't answered" reads as that one's, and Approve tapped again allows something else.
    @Test func theLineStandsUnderItsOwnCardOnly() throws {
        let queued = PendingCard(id: "queue-req-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"], viaApprovalRPC: true)
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        let lines = [ChatSession.AnswerOutcome.over, .notTaken, .unknown].map { WatchFeedRules.answerProblem($0, to: approval) }
            + [WatchFeedRules.answerProblem(reply: WatchFeedRules.notFoundReply(approval: true), to: approval),
               WatchFeedRules.answerProblem(noReply: "Your iPhone is not reachable.", to: approval)]
        for line in lines {
            let line = try #require(line)
            #expect(WatchFeedRules.stands(line, under: approval) && WatchFeedRules.stands(line, under: queued), "\(line.text)")
            #expect(!WatchFeedRules.stands(line, under: other) && !WatchFeedRules.stands(line, under: question), "\(line.text)")
            #expect(!WatchFeedRules.stands(line, under: nil), "\(line.text)")
        }
        // A line about no card stands above whichever is in front, as before.
        #expect(!WatchFeedRules.stands(WatchFeedProblem(kind: .stopRefused, text: "The reply goes on."), under: approval))
    }

    /// Above another card the line says that it means an earlier one: "The approval is still waiting" would be read as the one
    /// in front, and Approve tapped again allows something else.
    @Test func theLineAboveAnotherCardSaysWhichOneItMeans() throws {
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        for (card, what) in [(approval, "approval"), (question, "question")] {
            let refused = try #require(WatchFeedRules.answerProblem(.notTaken, to: card))
            #expect(WatchFeedRules.words(of: refused, front: other) == "Your answer to an earlier \(what) didn't go through. It's still waiting.")
            let unsure = [WatchFeedRules.answerProblem(.unknown, to: card), WatchFeedRules.answerProblem(noReply: "Your iPhone is not reachable.", to: card)]
            for line in unsure {
                let line = try #require(line)
                #expect(WatchFeedRules.words(of: line, front: other) == "Your answer to an earlier \(what) may not have gone through.")
            }
            // Under its own card, or with none up, it needs no name.
            for line in [refused] + unsure.compactMap(\.self) {
                #expect(WatchFeedRules.words(of: line, front: card) == line.text && WatchFeedRules.words(of: line, front: nil) == line.text)
            }
        }
        // A line about no card is what it was.
        let stop = WatchFeedProblem(kind: .stopRefused, text: "The reply goes on.")
        #expect(WatchFeedRules.words(of: stop, front: other) == stop.text)
    }

    /// The live chat is read again with every change of it. A banner that stood there before an answer failed took the answer's
    /// line away with the next read.
    @Test func aBannerThatWasThereLeavesAnAnswersLine() {
        let failed = WatchFeedRules.answerProblem(.notTaken, to: approval)
        let banner = WatchFeedProblem(kind: .sendFailed, text: "The model changed.")
        #expect(WatchFeedRules.problemAfterBanner(failed, banner: banner, isNew: false) == failed)
        #expect(WatchFeedRules.problemAfterBanner(failed, banner: banner, isNew: true) == banner)
        // Any other line gives way to it, as before.
        for line in [nil, WatchFeedProblem(kind: .phoneAway, text: "Your iPhone is not reachable.")] {
            #expect(WatchFeedRules.problemAfterBanner(line, banner: banner, isNew: false) == banner)
        }
    }

    /// The queue's card can give way to the approval's own while the answer is out. Taken, neither is left.
    @Test func aTakenAnswerTakesEitherCardOfItsApproval() {
        let queued = PendingCard(id: "queue-req-1", method: "approval", params: ["session_id": "s1", "request_id": "req-1", "command": "rm -rf build"], viaApprovalRPC: true)
        let other = PendingCard(id: "card-2", method: "approval", params: ["session_id": "s1", "request_id": "req-2", "command": "git push"])
        #expect(WatchFeedRules.cardsAfterAnswer([approval, other], to: queued, failure: nil).map(\.id) == ["card-2"])
        #expect(WatchFeedRules.cardsAfterAnswer([other, queued], to: approval, failure: nil).map(\.id) == ["card-2"])
        #expect(WatchFeedRules.cardsAfterAnswer([question, approval], to: question, failure: nil).map(\.id) == ["card-1"])
    }

    @Test func anApprovalThatIsNotFoundIsNamedForWhatItIs() {
        let several = "Several approvals are waiting. Open the chat to answer the one you mean."
        let gone = "The approval was not found. It may have been answered already."
        #expect(WatchFeedRules.notFoundWords(named: false, waiting: 2) == several)
        #expect(WatchFeedRules.notFoundWords(named: false, waiting: 1) == "An approval is waiting. Open the chat to answer it.")
        #expect(WatchFeedRules.notFoundWords(named: true, waiting: 1) == gone)
        #expect(WatchFeedRules.notFoundWords(named: true, waiting: 2) == gone)
        #expect(WatchFeedRules.notFoundWords(named: false, waiting: 0) == gone)
        #expect(WatchFeedRules.notFoundWords(named: true, waiting: 0, approval: false) == "The question was not found. It may have been answered already.")
    }

    /// An answer nobody replies to is given up on after the limit, and one that comes in time is what it was.
    @MainActor @Test func anAnswerWithNoReplyIsGivenUpOn() async {
        let slow = await ChatSession.AnswerOutcome.within(.milliseconds(50)) {
            try? await Task.sleep(for: .seconds(5))
            return .taken
        }
        let inTime = await ChatSession.AnswerOutcome.within(.seconds(30)) { .over }
        #expect(slow == .unknown && inTime == .over)
    }

    /// While the connection is down an answer waits for it, in the time it has anyway. One that hasn't gone by then never goes,
    /// also when the connection comes after that.
    @MainActor @Test func anAnswerWaitsForItsConnectionInItsOwnTime() async throws {
        let rt = GatewayRuntime(connection: .demo, store: ConnectionStore(), transport: .demo(DemoGateway(pace: .quick)))
        var went = 0
        let answer: @MainActor () async -> ChatSession.AnswerOutcome = { went += 1; return .taken }
        #expect(!rt.socketState.isOpen)
        let never = await ChatSession.AnswerOutcome.within(.milliseconds(300), on: rt, of: answer)
        #expect(never == .notTaken && went == 0, "\(never), went \(went)")
        rt.socketState = .open
        try await Task.sleep(for: .milliseconds(500))
        #expect(went == 0, "went after it was said not to have gone")
        let atOnce = await ChatSession.AnswerOutcome.within(.seconds(30), on: rt, of: answer)
        #expect(atOnce == .taken && went == 1, "\(atOnce), went \(went)")
        rt.socketState = .connecting
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            #expect(went == 1, "went without a connection")
            rt.socketState = .open
        }
        let later = await ChatSession.AnswerOutcome.within(.seconds(30), on: rt, of: answer)
        #expect(later == .taken && went == 2, "\(later), went \(went)")
        // On its way with no reply in time: that isn't "not taken".
        let slow = await ChatSession.AnswerOutcome.within(.milliseconds(300), on: rt) {
            try? await Task.sleep(for: .seconds(5))
            return .taken
        }
        #expect(slow == .unknown)
    }

    @Test func anApprovalCrossesToTheWatchWhole() throws {
        let params: JSONValue = ["request_id": "req-1", "session_id": "s1", "command": "rm -rf build", "description": "Delete the build folder",
                                 "choices": ["once", "deny"], "pattern_key": "rm -rf", "tool_name": "terminal"]
        let card = PendingCard(id: "card-1", method: "approval", params: params)
        let message = WatchFeedRules.cardMessage(card)
        #expect(message["text"] as? String == "Delete the build folder")
        #expect(message["request"] as? String == "req-1")
        #expect(message["choices"] as? [String] == ["once", "deny"])
        #expect(message["scope"] as? String == "commands matching “rm -rf”")
        let back = try #require(WatchFeedRules.cards(from: [message]).first)
        #expect(back.id == "card-1")
        #expect(back.approval == card.approval)
        #expect(back.isNamed(by: "req-1"))
    }

    @Test func anOlderPhonesCardIsRebuiltFromItsWords() throws {
        let approval = try #require(WatchFeedRules.cards(from: [["id": "c", "method": "approval", "text": "Run tests", "request": "r9", "choices": ["once", "deny"]]]).first)
        #expect(approval.approval?.requestId == "r9")
        #expect(approval.approval?.description == "Run tests")
        #expect(approval.approval?.offeredChoices == ["once", "deny"])
        let question = try #require(WatchFeedRules.cards(from: [["id": "q", "method": "clarify", "text": "Which branch?"]]).first)
        #expect(question.clarify?.question == "Which branch?")
        #expect(WatchFeedRules.cards(from: [["method": "approval"]]).isEmpty)
    }
}

/// The Watch's socket, for `WatchFeedSocketWatch`.
@MainActor @Observable private final class FakeSocket { var up = false }

/// A wake count the watch's `changed` can add to from anywhere.
private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
