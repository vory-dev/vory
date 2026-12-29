import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// A message the gateway lost track of holds up everything after it until somebody discards it (#1038). The dock says so, with Discard. The lost
/// message is never sent again, and its words aren't lost with it.
@MainActor @Suite struct LostMessageTests {
    typealias Gateway = ReclaimingGateway

    /// Hermes's session authority as it answers a Discard, before `gateway`.
    @MainActor private final class Authority {
        enum Answer { case discarded, refused, refusedAsItWasGone, noAnswer, connectionLost }
        var answer = Answer.discarded
        /// What its list has once the message is gone.
        var after: [JSONValue] = []
        private(set) var asked: [[String: JSONValue]] = []
        /// The answer to a Discard waits while this is up.
        var holdsDiscard = false
        /// The next look reads the chat now, and its answer waits until `letsLookGo`.
        var holdsNextLook = false
        private(set) var lookIsOut = false
        /// Ahead of the next attach another one brings the chat back, then this happens, and the first one fails.
        var afterAnotherAttach: (@MainActor () -> Void)?
        private var look: CheckedContinuation<Void, Never>?
        func letsLookGo() { look?.resume(); look = nil }

        init(_ c: ChatSession, _ gateway: Gateway) {
            c.gatewayStandIn = { [self, weak c] method, params in
                guard method == "prompt.resolve_unknown" else {
                    if method == "session.resume", let happens = afterAnotherAttach {
                        afterAnotherAttach = nil
                        try await c?.resume()
                        happens()
                        throw SocketError.notConnected
                    }
                    let answer = try await gateway.answer(method, params)
                    if method == "session.resume", holdsNextLook {
                        (holdsNextLook, lookIsOut) = (false, true)
                        await withCheckedContinuation { look = $0 }
                    }
                    return answer
                }
                asked.append(params)
                while holdsDiscard { try await Task.sleep(for: .milliseconds(5)) }
                if answer == .discarded || answer == .refusedAsItWasGone { gateway.alsoSays["pending"] = .array(after) }
                switch answer {
                case .discarded: return ["admission_id": params["admission_id"] ?? .null, "status": "terminal", "outcome": "interrupted"]
                case .refused, .refusedAsItWasGone: throw RPCError(code: 4009, message: "admission_conflict")
                case .noAnswer: throw URLError(.timedOut)
                case .connectionLost: c?.socketWent(); throw SocketError.notConnected
                }
            }
        }
    }

    /// A row of the gateway's list.
    private func row(_ id: String, _ words: String = "Clean up the cache", status: String = "unknown", run: Int? = 3, at sequence: Int = 1,
                     also: [String: JSONValue] = [:]) -> JSONValue {
        var row: [String: JSONValue] = ["admission_id": .string(id), "status": .string(status), "text": .string(words), "sequence": .number(Double(sequence))]
        if let run { row["execution_generation"] = .number(Double(run)) }
        return .object(row.merging(also) { $1 })
    }
    private func waiting(_ id: String, at sequence: Int = 2, also: [String: JSONValue] = [:]) -> JSONValue {
        row(id, "and the logs", status: "queued", run: nil, at: sequence, also: also)
    }

    /// A chat that's opened with this in the gateway's list.
    private func opened(_ list: [JSONValue], held: Bool = false) async throws -> (ChatSession, Gateway, Authority) {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        let authority = Authority(c, gateway)
        c.runtime.sessionAuthority = true
        gateway.alsoSays = ["pending": .array(list), "queue_held": .bool(held)]
        try await c.resume()
        gateway.forgetCalls()
        return (c, gateway, authority)
    }
    /// `list` nil: the word says nothing of the messages.
    private func info(_ c: ChatSession, running: Bool = false, _ list: [JSONValue]?) {
        var says: [String: JSONValue] = ["running": .bool(running)]
        says["pending"] = list.map { .array($0) }
        c.handle(event: GatewayEvent(type: "session.info", sessionID: c.runtimeID, payload: .object(says)))
    }

    private static let lost = "The gateway lost track of this message."
    /// What a row has while the gateway still checks whether its reply runs.
    private static let checked: [String: JSONValue] = ["detached_hold": ["first_detected_at": 1]]

    // MARK: What it says

    enum Comes: CaseIterable, Sendable { case asTheChatIsOpened, later }

    /// It names the message and how much starts after it. What's typed goes to the gateway and is counted there.
    @Test(arguments: Comes.allCases) func theDockSaysWhatIsLost(comes: Comes) async throws {
        let list = [row("ad-1"), waiting("ad-2")]
        let (c, gateway, _) = try await opened(comes == .later ? [] : list)
        if comes == .later {
            #expect(c.lostMessageLine == nil)
            info(c, list)
        }
        #expect(c.lostMessageLine == .init(id: "ad-1", quote: "“Clean up the cache”", says: Self.lost + " 1 message waits until you discard it.", startsMore: true))
        #expect(c.lostMessage?.isChecked == false)
        #expect(await c.send("typed since") == nil && gateway.submits.map(\.said) == ["typed since"], "\(gateway.soFar)")
        info(c, list + [waiting("ad-3", at: 3)])
        #expect(c.lostMessageLine?.says == Self.lost + " 2 messages wait until you discard it." && !c.isRunning)
    }

    /// With nothing that waits, new messages would.
    @Test(arguments: [0, 1, 2]) func itCountsWhatStartsAfterIt(there: Int) async throws {
        let (c, _, _) = try await opened([row("ad-1")] + (0..<there).map { waiting("w-\($0)", at: $0 + 2) })
        let says = [" New messages wait until you discard it.", " 1 message waits until you discard it.", " 2 messages wait until you discard it."]
        #expect(c.lostMessageLine?.says == Self.lost + says[there] && c.lostMessageLine?.startsMore == (there > 0))
    }

    enum Unsure: CaseIterable, Sendable { case aStopHoldsThem, notAPersons, notShown, anotherIsLost }

    /// No number where nobody knows what will start.
    @Test(arguments: Unsure.allCases) func withoutBeingSureItGivesNoNumber(why: Unsure) async throws {
        let list = switch why {
        case .aStopHoldsThem: [row("ad-1"), waiting("ad-2")]
        case .notAPersons: [row("ad-1"), waiting("ad-2", also: ["automation": true])]
        case .notShown: [row("ad-1"), waiting("ad-2", also: ["display_kind": "hidden"])]
        case .anotherIsLost: [row("ad-1"), row("ad-2", "and the logs", run: 4, at: 2), waiting("ad-3", at: 3)]
        }
        let (c, _, _) = try await opened(list, held: why == .aStopHoldsThem)
        #expect(c.lostMessageLine == .init(id: "ad-1", quote: "“Clean up the cache”", says: Self.lost, startsMore: false))
    }

    enum Words: CaseIterable, Sendable { case none, hidden, notAPersons, onlyTheSeconds, long }

    /// Words that nobody may show, that no person wrote, or that aren't there, aren't shown. Long ones are cut, and stand on one line.
    @Test(arguments: Words.allCases) func itShowsTheWordsThereAre(words: Words) async throws {
        let hidden: [String: JSONValue] = ["display_kind": "hidden"]
        let list = switch words {
        case .none: [row("ad-1", "")]
        case .hidden: [row("ad-1", also: hidden)]
        case .notAPersons: [row("ad-1", also: ["automation": true])]
        case .onlyTheSeconds: [row("ad-1", also: hidden), row("ad-2", "and the logs", at: 2)]
        case .long: [row("ad-1", "Clean up\n\n" + String(repeating: "the cache ", count: 20))]
        }
        let (c, _, _) = try await opened(list)
        let line = try #require(c.lostMessageLine)
        switch words {
        case .none, .hidden, .notAPersons: #expect(line.quote == nil && line.says == "The gateway lost track of a message. New messages wait until you discard it.", "\(line)")
        case .onlyTheSeconds: #expect(line.quote == "“and the logs”" && line.says.hasPrefix("The gateway lost track of this message and 1 more."))
        case .long: #expect(line.quote?.hasPrefix("“Clean up the cache the cache") == true && line.quote?.hasSuffix("…”") == true && (line.quote?.count ?? 0) <= 83, "\(line)")
        }
    }

    /// An older gateway has no such list, whatever it's called there.
    @Test func anOlderGatewayLosesNothing() async throws {
        let (c, gateway) = try await Gateway.attachedChat(Gateway.history)
        gateway.alsoSays = ["pending": .array([row("ad-1")])]
        try await c.resume()
        info(c, [row("ad-1")])
        #expect(c.lostMessage == nil && c.lostMessageLine == nil)
    }

    // MARK: When it comes and goes

    /// Another device discards it, or its reply was found after all. A word that has no list says nothing about it.
    @Test(arguments: [false, true]) func itGoesByTheGatewaysList(hasOne: Bool) async throws {
        let (c, _, authority) = try await opened([row("ad-1")])
        #expect(c.lostMessageLine != nil)
        info(c, hasOne ? [] : nil)
        #expect((c.lostMessageLine == nil) == hasOne && authority.asked.isEmpty)
    }

    /// The dock says then that the chat isn't connected, and Discard could do nothing. A blip changes nothing. After it the line is back.
    @Test func withoutAConnectionItIsntThere() async throws {
        let (c, gateway, _) = try await opened([row("ad-1")])
        let clock = ReattachTests.ManualClock()
        c.reattachClock = clock.reattach
        c.socketWent()
        #expect(c.lostMessageLine != nil, "\(gateway.soFar)")
        try await clock.hasSleeper(dueAt: ReattachSchedule.lineAfter)
        await clock.advance(ReattachSchedule.lineAfter)
        for _ in 0..<500 where c.reattachShow == .none { try await Task.sleep(for: .milliseconds(10)) }
        try #require(c.reattachShow != .none, "NOT TESTED: the dock says nothing of the connection; \(gateway.soFar)")
        #expect(c.lostMessageLine == nil, "\(gateway.soFar)")
        await c.reattachAfterReconnect()
        #expect(c.lostMessageLine != nil, "\(gateway.soFar)")
    }

    /// While an attach's rows are made, what comes meanwhile is held. It's newer than the attach's list all the same.
    @Test(arguments: [false, true]) func theLastWordCountsWhileRowsAreMade(isLost: Bool) async throws {
        let (c, gateway, _) = try await opened([])
        gateway.alsoSays["pending"] = .array(isLost ? [] : [row("ad-1")])
        let gate = SnapshotBuildGate()
        c.beforeSnapshotRows = gate.step
        let asked = Task { _ = try? await c.resume() }
        await gate.begun(1)
        c.beforeSnapshotRows = nil
        info(c, isLost ? [row("ad-1")] : [])
        await gate.release(0)
        await asked.value
        #expect((c.lostMessage != nil) == isLost, "\(gateway.soFar)")
    }

    enum Return: CaseIterable, Sendable { case asItWasLeft, theAppWasClosed }

    /// Somebody goes back to the list and opens the chat again. The line is the chat's and not its page's, so it's there at once. After the app was
    /// closed the gateway's list brings it, with the chat's first answer. Either way Discard is still for that message and its run.
    @Test(arguments: Return.allCases) func itIsThereWhenTheChatIsOpenedAgain(how: Return) async throws {
        let list = [row("ad-1", run: 7), waiting("ad-2")], says = Self.lost + " 1 message waits until you discard it."
        let line = LostMessage.Line(id: "ad-1", quote: "“Clean up the cache”", says: says, startsMore: true)
        let gateway = Gateway(), before = try TwoBots(), after = how == .theAppWasClosed ? try TwoBots() : before
        (before.rt.sessionAuthority, after.rt.sessionAuthority) = (true, true)
        gateway.messages = Gateway.history
        gateway.alsoSays = ["pending": .array([])]
        let left = try await before.rt.openChat(storedID: "backups", title: "Backups", profile: "ada")
        var authority = Authority(left, gateway)
        left.cameOnScreen()
        await left.awaitResume()
        info(left, list)
        try #require(left.runtimeID == "rt1" && left.lostMessageLine == line, "NOT TESTED: nothing was lost in it; \(gateway.soFar)")
        left.wentOffScreen()
        gateway.alsoSays["pending"] = .array(list)
        gateway.forgetCalls()

        let c = try await after.rt.openChat(storedID: "backups", title: "Backups", profile: "ada")
        try #require((c === left) == (how == .asItWasLeft), "NOT TESTED: it isn't the chat that's meant")
        if c !== left { authority = Authority(c, gateway) }
        c.cameOnScreen()
        #expect(c.lostMessageLine == (how == .asItWasLeft ? line : nil), "at once")
        await c.awaitResume()
        #expect(c.lostMessageLine == line && gateway.attaches == (how == .asItWasLeft ? 0 : 1), "open: \(gateway.soFar)")
        #expect(await c.discardLost() && c.lostMessageLine == nil, "\(gateway.soFar)")
        #expect(authority.asked == [["session_id": "rt1", "admission_id": "ad-1", "execution_generation": 7]])
    }

    // MARK: Discard

    /// The call names the message and its run, and nothing else. Two taps are one. The thread is read once more then.
    @Test func discardNamesTheMessageAndItsRunOnce() async throws {
        let (c, gateway, authority) = try await opened([row("ad-1", run: 7)])
        authority.holdsDiscard = true
        let first = Task { await c.discardLost() }
        try await gateway.until("the call") { !authority.asked.isEmpty }
        #expect(c.discarding)
        let tapped = Gateway.Flag()
        let second = Task { tapped.up = true; return await c.discardLost() }
        try await gateway.until("the second tap") { tapped.up }
        authority.holdsDiscard = false
        #expect(await !second.value, "a second one, while the first was out")
        #expect(await first.value && !c.discarding && c.lostMessage == nil)
        #expect(authority.asked == [["session_id": "rt1", "admission_id": "ad-1", "execution_generation": 7]])
        #expect(gateway.wire == ["session.resume"], "\(gateway.soFar)")
    }

    /// The line changed under the finger. The one that stands there now wasn't meant, and nobody has read it.
    @Test func aTapGivesUpOnlyTheMessageThatWasSeen() async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        let seen = try #require(c.lostMessageLine).id
        info(c, [row("ad-2", "and the logs", run: 5, at: 2)])
        #expect(await !c.discardLost(seen) && authority.asked.isEmpty && !c.discarding, "\(gateway.soFar)")
        #expect(c.lostMessageLine?.quote == "“and the logs”" && !c.discardRefused, "\(gateway.soFar)")
    }

    /// Several can run as one, and go as one.
    @Test func thoseThatRanAsOneGoAsOne() async throws {
        let (c, _, authority) = try await opened([row("ad-1"), row("ad-2", "and the logs", at: 2), waiting("ad-3", at: 3)])
        #expect(c.lostMessageLine?.says == "The gateway lost track of this message and 1 more. 1 message waits until you discard them.")
        #expect(await c.discardLost() && c.lostMessage == nil)
        #expect(authority.asked.map { $0["admission_id"] } == ["ad-1"])
    }

    /// Of two runs the older one stands there first, wherever it is in the list. Once it's gone, the look shows the other.
    @Test func ofTwoTheOlderStandsThereFirst() async throws {
        let later = row("ad-2", "and the logs", run: 5, at: 9)
        let (c, _, authority) = try await opened([later, row("ad-1", at: 2)])
        #expect(c.lostMessageLine == .init(id: "ad-1", quote: "“Clean up the cache”", says: Self.lost, startsMore: false))
        authority.after = [later]
        #expect(await c.discardLost())
        #expect(c.lostMessageLine == .init(id: "ad-2", quote: "“and the logs”", says: Self.lost + " New messages wait until you discard it.", startsMore: false))
        authority.after = []
        #expect(await c.discardLost() && c.lostMessage == nil)
        #expect(authority.asked.map { $0["execution_generation"] } == [3, 5])
    }

    /// The gateway still looks for its reply in a process of its own, and would refuse. Once it's done, the message can be discarded.
    @Test func whileTheGatewayChecksThereIsNothingToDiscard() async throws {
        let (c, _, authority) = try await opened([row("ad-1", also: Self.checked), waiting("ad-2")])
        #expect(c.lostMessageLine == .init(id: "ad-1", quote: "“Clean up the cache”", says: "The gateway is checking whether the reply to this message still runs.", startsMore: false))
        #expect(await !c.discardLost() && authority.asked.isEmpty)
        info(c, [row("ad-1"), waiting("ad-2")])
        #expect(c.lostMessage?.isChecked == false && c.lostMessageLine?.startsMore == true)
        #expect(await c.discardLost() && authority.asked.count == 1)
    }

    enum LetGo: CaseIterable, Sendable { case stillLost, moreWait, goneWithIt, notAttached, anotherRun, moreRanWithIt, isCheckedNow, connectionLost, closed }

    /// Its live id is over then, so it's attached first. Discard is for the message as it was tapped: if it's another run by then, if one more ran with
    /// it, or if the chat can't send any more, nothing goes out and nothing is kept. How many wait behind it changes nothing.
    @Test(arguments: LetGo.allCases) func aChatThatWasLetGoIsAttachedFirst(then: LetGo) async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        gateway.letsGo(c)
        let list: [JSONValue] = switch then {
        case .stillLost, .notAttached, .connectionLost, .closed: [row("ad-1")]
        case .moreWait: [row("ad-1"), waiting("ad-2")]
        case .goneWithIt: []
        case .anotherRun: [row("ad-1", run: 4)]
        case .moreRanWithIt: [row("ad-1"), row("ad-2", "and the logs", at: 2)]
        case .isCheckedNow: [row("ad-1", also: Self.checked)]
        }
        gateway.alsoSays["pending"] = .array(list)
        gateway.refusesAttach = then == .notAttached
        if then == .connectionLost { authority.afterAnotherAttach = { c.socketWent() } }
        if then == .closed { authority.afterAnotherAttach = { c.leave() } }
        let goesOut = then == .stillLost || then == .moreWait
        #expect(await c.discardLost() == (goesOut || then == .goneWithIt) && !c.discarding, "\(gateway.soFar)")
        #expect(authority.asked.map { $0["session_id"] } == (goesOut ? ["rt2"] : []), "\(gateway.soFar)")
        #expect((c.lostMessage == nil) == (goesOut || then == .goneWithIt))
        if !goesOut { #expect(c.composerHistory.isEmpty, "kept, though nothing was discarded") }
        if then == .notAttached { #expect(c.lostMessageLine?.says.hasPrefix("Hermes couldn't discard the message. Try again.") == true) }
        if then == .connectionLost || then == .closed { #expect(authority.afterAnotherAttach == nil && c.runtimeID == "rt2", "NOT TESTED: no other attach brought it back") }
    }

    // MARK: When it doesn't work

    /// Somebody was faster: that's as good, and nothing is said.
    @Test func aRefusalForAMessageThatIsGoneIsNone() async throws {
        let (c, _, authority) = try await opened([row("ad-1")])
        authority.answer = .refusedAsItWasGone
        #expect(await c.discardLost())
        #expect(c.lostMessageLine == nil && !c.discardRefused && c.banner == nil)
    }

    /// A refusal is said in the line itself, where the button is, until the next tap or something new.
    @Test(arguments: [false, true]) func aRefusalIsSaidWhereTheButtonIs(byATap: Bool) async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        authority.answer = .refused
        #expect(await !c.discardLost() && !c.discarding)
        let count = " New messages wait until you discard it."
        #expect(c.lostMessageLine == .init(id: "ad-1", quote: "“Clean up the cache”", says: "Hermes couldn't discard the message. Try again." + count, startsMore: false))
        #expect(c.banner == nil && gateway.attaches == 1, "\(gateway.soFar)")
        if byATap {
            authority.answer = .discarded
            authority.holdsDiscard = true
            let again = Task { await c.discardLost() }
            try await gateway.until("the next tap") { authority.asked.count == 2 }
            #expect(c.lostMessageLine?.says == Self.lost + count)
            authority.holdsDiscard = false
            #expect(await again.value && c.lostMessage == nil)
        } else {
            info(c, [row("ad-1"), waiting("ad-2")])
            #expect(c.lostMessageLine?.says == Self.lost + " 1 message waits until you discard it.")
        }
    }

    enum Silence: CaseIterable, Sendable { case stillThere, gone, connectionLost }

    /// Without an answer nobody refused it. One look tells, or the next attach.
    @Test(arguments: Silence.allCases) func withoutAnAnswerALookTells(silence: Silence) async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        authority.answer = silence == .connectionLost ? .connectionLost : .noAnswer
        if silence != .stillThere { gateway.alsoSays["pending"] = .array([]) }
        #expect(await c.discardLost() == (silence == .gone) && !c.discarding && !c.discardRefused)
        if silence == .connectionLost {
            #expect(c.lostMessage != nil && gateway.attaches == 0, "nobody knows yet: \(gateway.soFar)")
            await c.reattachAfterReconnect()
        }
        #expect((c.lostMessage == nil) == (silence != .stillThere) && gateway.attaches == 1, "\(gateway.soFar)")
        #expect(authority.asked.count == 1)
    }

    /// The gateway has given it up, whatever became of the look. The line goes, and the chat is tried as after any attach that failed.
    @Test func ifTheLookFailsTheTriesGoOn() async throws {
        let (c, gateway, _) = try await opened([row("ad-1")])
        gateway.refusesAttach = true
        #expect(await c.discardLost() && c.lostMessage == nil && !c.discarding, "\(gateway.soFar)")
        #expect(c.needsReattach, "nobody tries it: \(gateway.soFar)")
        gateway.refusesAttach = false
        await c.reattachAfterReconnect()
        #expect(!c.needsReattach && c.lostMessage == nil, "\(gateway.soFar)")
    }

    /// The gateway takes no Discard ahead of the chat's new attach, so none goes out. Nobody says then that it was refused.
    @Test func withoutAConnectionNothingGoesOut() async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        let heard = Gateway.Flag()
        withObservationTracking { _ = c.discardWaits } onChange: { MainActor.assumeIsolated { heard.up = true } }
        c.socketWent()
        #expect(c.lostMessageLine != nil && c.discardWaits && heard.up, "the button isn't gray, or the page doesn't hear of it: \(heard.up)")
        #expect(await !c.discardLost() && authority.asked.isEmpty && !c.discardRefused, "\(gateway.soFar)")
        await c.reattachAfterReconnect()
        #expect(!c.discardWaits)
        #expect(await c.discardLost() && authority.asked.count == 1, "\(gateway.soFar)")
    }

    /// The chat was being read as the message was discarded. That answer still has it, and doesn't bring it back.
    @Test func anOlderLookDoesNotBringItBack() async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        authority.holdsNextLook = true
        let asked = Task { _ = try? await c.resume() }
        try await gateway.until("the look") { authority.lookIsOut }
        #expect(await c.discardLost() && c.lostMessage == nil)
        authority.letsLookGo()
        await asked.value
        #expect(c.lostMessage == nil, "\(gateway.soFar)")
    }

    /// The answer to a Discard passes what the gateway sent before it. That list still has the message, and doesn't bring it back.
    @Test func anOlderListDoesNotBringItBack() async throws {
        let (c, gateway, _) = try await opened([row("ad-1")])
        #expect(await c.discardLost() && c.lostMessage == nil)
        info(c, [row("ad-1")])
        #expect(c.lostMessage == nil && c.lostMessageLine == nil, "\(gateway.soFar)")
        info(c, [row("ad-2", "and the logs", run: 5, at: 2)])
        #expect(c.lostMessage?.id == "ad-2", "\(gateway.soFar)")
    }

    // MARK: Its words afterwards

    enum Whose: CaseIterable, Sendable { case fromHere, fromElsewhere, severalAsOne, notShown, notAPersons, theAnswerWasLost, refused }

    /// The gateway can have gone before it wrote them down, and then its thread doesn't have them. So they're in Message History, once and whole.
    @Test(arguments: Whose.allCases) func itsWordsStayInMessageHistory(whose: Whose) async throws {
        let words = "Clean up\nthe cache " + String(repeating: "and the logs ", count: 20) + "today"
        let list = switch whose {
        case .severalAsOne: [row("ad-1", words), row("ad-2", "and the logs", at: 2)]
        case .notShown: [row("ad-1", words, also: ["display_kind": "hidden"])]
        case .notAPersons: [row("ad-1", words, also: ["automation": true])]
        default: [row("ad-1", words)]
        }
        let (c, gateway, authority) = try await opened([])
        if whose == .fromHere { #expect(await c.send(words) == nil && c.composerHistory == [words], "\(gateway.soFar)") }
        gateway.alsoSays["pending"] = .array(list)
        info(c, list)
        #expect(c.composerHistory == (whose == .fromHere ? [words] : []), "before anybody tapped")
        if whose == .theAnswerWasLost { authority.answer = .connectionLost } else if whose == .refused { authority.answer = .refused }
        #expect(await c.discardLost() == (whose != .theAnswerWasLost && whose != .refused), "\(gateway.soFar)")
        let kept: [String] = switch whose {
        case .severalAsOne: [words, "and the logs"]
        case .notShown, .notAPersons, .refused: []
        default: [words]
        }
        #expect(c.composerHistory == kept)
    }

    /// No answer, and the message is still there. The next tap is taken.
    @Test func afterASecondTapItsWordsStandThereOnce() async throws {
        let (c, gateway, authority) = try await opened([row("ad-1")])
        authority.answer = .noAnswer
        #expect(await !c.discardLost() && c.lostMessageLine != nil, "\(gateway.soFar)")
        authority.answer = .discarded
        #expect(await c.discardLost() && authority.asked.count == 2, "\(gateway.soFar)")
        #expect(c.composerHistory == ["Clean up the cache"])
    }

    // MARK: Behind it

    /// The gateway takes it, says that nothing runs, and keeps it. So the chat rests, whether that word comes ahead of the answer or behind it. Once
    /// the lost one is discarded, somewhere, the message runs as this chat's own.
    @Test(arguments: [true, false]) func aMessageBehindALostOneLeavesTheChatAtRest(wordFirst: Bool) async throws {
        @MainActor final class Sent { var input: String? }
        let (c, _, _) = try await opened([row("ad-1")]), sent = Sent()
        let answer = try #require(c.gatewayStandIn), list = [row("ad-1"), waiting("ad-2")]
        c.gatewayStandIn = { method, params in
            guard method == "prompt.submit" else { return try await answer(method, params) }
            sent.input = params["input_id"]?.stringValue
            if wordFirst { info(c, list) }
            return .object(["status": "queued"])
        }
        #expect(await c.send("and the logs") == nil)
        if !wordFirst { info(c, list) }
        #expect(!c.isRunning && c.lostMessageLine?.startsMore == true, "running \(c.isRunning), \(c.statusLine ?? "no line")")
        let input = try #require(sent.input, "NOT TESTED: it went without a name")
        info(c, running: true, [row("ad-2", "and the logs", status: "started", run: 4, at: 2, also: ["input_id": .string(input)])])
        #expect(c.isRunning && c.lostMessage == nil)
        let mine = c.items.filter { if case .user(let words, _) = $0.kind { return words == "and the logs" }; return false }
        #expect(mine.count == 1, "it stands there \(mine.count) times")
    }

    /// Nothing would end it: the chat was at rest before the answer came.
    @Test(arguments: [true, false]) func aMessageBehindALostOneStartsNoLiveActivity(isLost: Bool) async throws {
        let p = try TwoBots(), attaches = Attaches(), surface = AwayQuietTests.Surface()
        p.rt.activityReporterFactory = { surface }
        p.rt.sessionAuthority = true
        let c = try await p.open("bc", "Bot Chat", of: "gizmo", attaches)
        await p.until { !c.isResuming }
        try #require(!c.runtimeID.isEmpty && c.resumeError == nil, "NOT TESTED: \(p.soFar)")
        if isLost { info(c, [row("ad-1")]) }
        c.gatewayStandIn = { _, _ in .object(["status": "queued"]) }
        let before = surface.started
        #expect(await c.send("and the logs") == nil)
        #expect(surface.started - before == (isLost ? 0 : 1))
    }
}

private extension ChatSession {
    /// A tap on Discard for the message that stands there now.
    func discardLost() async -> Bool { await discardLost(lostMessage?.id ?? "") }
}
