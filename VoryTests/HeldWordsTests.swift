import Foundation
import Testing
@testable import Vory
@testable import VoryCore
#if os(iOS)
import os
import WatchConnectivity
#endif

/// A message that waits for its chat to be attached (#988). Its words are on disk for as long as it waits, and in the chat's
/// draft if the app ends meanwhile. One from outside the chat's page doesn't set out once its background time is up.
@MainActor @Suite struct HeldWordsTests {
    typealias Gateway = ReclaimingGateway

    /// Time for a call to go out, if one does.
    private func aMoment() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private func kept(_ c: ChatSession) -> [String] { HeldWords.all.filter { $0["chat"] == c.storedID }.compactMap { $0["words"] } }

    /// What there is to see of the message, for a test that fails.
    private func says(_ c: ChatSession, _ gateway: Gateway) -> String {
        "went: \(gateway.submits.map(\.said)); in the queue: \(c.queue.map(\.text)); on disk: \(kept(c)); "
            + "the draft: \(ComposerDrafts.load(for: c) ?? "none"); the banner: \(c.banner ?? "none")"
    }
    private func until(_ what: String, _ c: ChatSession, _ gateway: Gateway, _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), "never came: \(what); \(says(c, gateway))")
    }

    /// A chat that was let go, or one that's still opening. Either way its attach is out, unanswered, and these wait for it.
    private func waiting(_ words: [String], opening: Bool = false, demo: Bool = false, within time: SendTime? = nil) async throws
        -> (ChatSession, Gateway, [Task<ChatSession.SendLeft?, Never>]) {
        let gateway = Gateway()
        let network = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = demo ? GatewayRuntime(connection: .demo, store: ConnectionStore(), transport: .demo(DemoGateway()))
            : GatewayRuntime(connection: network, store: ConnectionStore())
        let c = ChatSession(runtime: rt, storedID: "held-" + UUID().uuidString, title: nil)
        c.gatewayStandIn = { try await gateway.answer($0, $1) }
        gateway.holdsAttach = opening
        c.beginResume()
        if !opening {
            await c.awaitResume()
            try #require(c.runtimeID == "rt1", "never attached")
            gateway.forgetCalls()
            gateway.letsGo(c)
            gateway.holdsAttach = true
        }
        var sent: [Task<ChatSession.SendLeft?, Never>] = []
        for (i, text) in words.enumerated() {
            sent.append(Task { await c.send(text, within: time) })
            if !opening { try await until("“\(text)” in the queue", c, gateway) { c.queue.count == i + 1 } }
            try await until("the attach", c, gateway) { gateway.attaches == 1 }
            try await aMoment()
        }
        try #require(gateway.submits.isEmpty && c.runtimeID != "rt2", "NOT TESTED: nothing waited; \(says(c, gateway))")
        return (c, gateway, sent)
    }

    // MARK: On disk

    /// The next start finds them, for a chat that was let go and for one that was still opening. Nothing is sent by itself.
    @Test(arguments: [false, true]) func theWordsAreInTheDraftOnceWhenTheAppEndedMeanwhile(opening: Bool) async throws {
        let (c, gateway, sent) = try await waiting(["one", "two"], opening: opening)
        defer { ComposerDrafts.save("", for: c) }
        ComposerDrafts.save("typed since", for: c)
        ComposerDrafts.takeHeld(for: c.storedID)
        #expect(ComposerDrafts.load(for: c) == "one\n\ntwo\n\ntyped since", "\(says(c, gateway))")
        ComposerDrafts.takeHeld(for: c.storedID)
        #expect(ComposerDrafts.load(for: c) == "one\n\ntwo\n\ntyped since", "the second start")
        #expect(gateway.submits.isEmpty)
        gateway.refusesAttach = true
        gateway.holdsAttach = false
        for one in sent { _ = await one.value }
    }

    /// What was on disk in the step in which the message went.
    @MainActor private final class AsItWent { var kept: [String]? }

    /// Off the disk in the step in which it goes, so the next start never offers a message that went.
    @Test(arguments: [false, true]) func theyAreOnDiskUntilTheMessageGoes(opening: Bool) async throws {
        let (c, gateway, sent) = try await waiting(["hello"], opening: opening)
        #expect(kept(c) == ["hello"], "\(says(c, gateway))")
        let asItWent = AsItWent()
        c.gatewayStandIn = {
            if $0 == "prompt.submit" { asItWent.kept = self.kept(c) }
            return try await gateway.answer($0, $1)
        }
        gateway.holdsAttach = false
        #expect(await sent[0].value == nil)
        #expect(gateway.submits.map(\.said) == ["hello"], "\(says(c, gateway))")
        #expect(asItWent.kept == [], "still on disk as it went")
        #expect(kept(c).isEmpty && ComposerDrafts.load(for: c) == nil)
    }

    @Test func oneThatIsGivenBackLeavesNothingOnDisk() async throws {
        let (c, gateway, sent) = try await waiting(["hello"])
        #expect(kept(c) == ["hello"], "\(says(c, gateway))")
        gateway.refusesAttach = true
        gateway.holdsAttach = false
        guard case .notSent? = await sent[0].value else { Issue.record("not given back: \(says(c, gateway))"); return }
        #expect(kept(c).isEmpty && c.queue.isEmpty)
    }

    /// A reply runs once the chat is attached: the message is a queued one like any other, and those are in memory only.
    @Test func oneThatWaitsForAReplyLeavesNothingOnDisk() async throws {
        let (c, gateway, sent) = try await waiting(["hello"])
        #expect(kept(c) == ["hello"], "\(says(c, gateway))")
        gateway.alsoSays = ["running": .bool(true)]
        gateway.holdsAttach = false
        #expect(await sent[0].value == nil)
        #expect(c.queue.map(\.text) == ["hello"] && kept(c).isEmpty, "\(says(c, gateway))")
    }

    @Test func oneEditedInTheQueueIsOnDiskAsItSaysNow() async throws {
        let (c, gateway, sent) = try await waiting(["hello"])
        let id = try #require(c.queue.first?.id)
        c.updateQueued(id, text: "hello there")
        #expect(kept(c) == ["hello there"], "\(says(c, gateway))")
        c.removeQueued(id)
        #expect(kept(c).isEmpty)
        gateway.holdsAttach = false
        _ = await sent[0].value
        #expect(gateway.submits.isEmpty)
    }

    /// The Watch says itself that its message didn't go, and the person tries again there.
    @Test func theWatchsMessageIsNotOnDisk() async throws {
        let (c, gateway, sent) = try await waiting(["hello"], within: SendTime(keepsWords: false))
        #expect(c.queue.map(\.text) == ["hello"] && kept(c).isEmpty, "\(says(c, gateway))")
        gateway.holdsAttach = false
        #expect(await sent[0].value == nil)
        #expect(gateway.submits.map(\.said) == ["hello"])
    }

    @Test(arguments: [false, true]) func theDemosDiskStaysEmpty(opening: Bool) async throws {
        let (c, gateway, sent) = try await waiting(["hello"], opening: opening, demo: true)
        try #require(c.runtime.isEphemeral)
        #expect(kept(c).isEmpty, "\(says(c, gateway))")
        ComposerDrafts.takeHeld(for: c.storedID)
        #expect(UserDefaults.standard.string(forKey: "composerDraft." + c.storedID) == nil)
        gateway.holdsAttach = false
        _ = await sent[0].value
        #expect(gateway.submits.map(\.said) == ["hello"])
    }

    // MARK: The time is up

    /// First the time, then the attach's answer: nothing goes. Whoever asked hears why.
    @Test(arguments: [false, true]) func nothingSetsOutOnceItsTimeIsUp(opening: Bool) async throws {
        let time = SendTime()
        let (c, gateway, sent) = try await waiting(["hello"], opening: opening, within: time)
        time.ends()
        gateway.holdsAttach = false
        let left = await sent[0].value
        try await aMoment()
        #expect(gateway.submits.isEmpty, "\(says(c, gateway))")
        #expect(left == .notSent("Vory ran out of time in the background."))
        #expect(c.queue.isEmpty && kept(c).isEmpty && !c.isRunning)
    }

    /// Nor does it stay behind for that reply's end.
    @Test(arguments: [false, true]) func norDoesItWaitForAReply(opening: Bool) async throws {
        let time = SendTime()
        let (c, gateway, sent) = try await waiting(["hello"], opening: opening, within: time)
        time.ends()
        gateway.alsoSays = ["running": .bool(true)]
        gateway.holdsAttach = false
        _ = await sent[0].value
        #expect(c.queue.isEmpty, "\(says(c, gateway))")
        Gateway.endReply(c)
        try await aMoment()
        #expect(gateway.submits.isEmpty, "\(says(c, gateway))")
    }

    @Test func whatWaitsBehindItGoes() async throws {
        let time = SendTime()
        let (c, gateway, sent) = try await waiting(["late"], within: time)
        let newer = Task { await c.send("newer") }
        try await until("the newer one in the queue", c, gateway) { c.queue.count == 2 }
        time.ends()
        gateway.holdsAttach = false
        _ = await sent[0].value
        #expect(await newer.value == nil)
        #expect(gateway.submits.map(\.said) == ["newer"], "\(says(c, gateway))")
    }

    /// It's on its way already: it goes on, and once.
    @Test func timeUpAfterItSetOutChangesNothing() async throws {
        let time = SendTime()
        let (c, gateway, sent) = try await waiting(["hello"], within: time)
        gateway.holdsSubmits = true
        gateway.holdsAttach = false
        try await until("the message", c, gateway) { gateway.submits.count == 1 }
        time.ends()
        gateway.holdsSubmits = false
        #expect(await sent[0].value == nil)
        try await aMoment()
        #expect(gateway.submits.map(\.said) == ["hello"], "\(says(c, gateway))")
        #expect(c.isRunning && kept(c).isEmpty && ComposerDrafts.load(for: c) == nil)
    }

    /// Edited in the queue, it's the words of the person at this screen.
    @Test func oneEditedMeanwhileGoesAsEdited() async throws {
        let time = SendTime()
        let (c, gateway, sent) = try await waiting(["hello"], within: time)
        c.updateQueued(try #require(c.queue.first?.id), text: "hello there")
        time.ends()
        gateway.holdsAttach = false
        _ = await sent[0].value
        #expect(gateway.submits.map(\.said) == ["hello there"], "\(says(c, gateway))")
    }

    #if os(iOS)
    // MARK: Where it came from

    /// Background time that a test's own stand-in gives, for the first holder with this name. The test asks first, and another
    /// suite's holder that asks meanwhile gets the system's.
    private func withTime(of name: String, _ start: @escaping BackgroundTime.Start, _ body: () async throws -> Void) async throws {
        try await SharedSessionGate.run {
            let system = BackgroundTime.system, taken = OSAllocatedUnfairLock(initialState: false)
            BackgroundTime.system = { who, block in
                let first = who == name && taken.withLock { was in defer { was = true }; return !was }
                if first { start(who, block) } else { system(who, block) }
            }
            defer { BackgroundTime.system = system }
            try await body()
        }
    }

    /// A start the system refuses: the first it says is that the time is up, once the test lets it.
    private final class RefusedStart: Sendable {
        typealias Block = @Sendable (_ expired: Bool) -> Void
        private let said = BackgroundTimeTests.Box<Block>()
        var start: BackgroundTime.Start { { [said] _, block in said.append(block) } }
        func comes() {
            let heard = DispatchSemaphore(value: 0), block = said.all.first
            DispatchQueue.global().async { block?(true); heard.signal() }
            #expect(block != nil && heard.wait(timeout: .now() + 5) == .success, "NOT TESTED: nobody asked for time")
        }
    }

    /// The time runs out while the main thread is busy, and the attach's answer is the next thing it gets to. An end counts only
    /// once the time has begun, and the stand-in says both from threads of its own. Once the time is given back it had begun for
    /// sure, so the end is said again then.
    private func runsOut(_ fake: BackgroundTimeTests.FakeActivity, before gateway: Gateway) {
        gateway.holdsAttach = false
        fake.expire()
        #expect(fake.returned.wait(timeout: .now() + 5) == .success, "NOT TESTED: the time never ran out")
        fake.expire()
        for _ in 0..<2 { #expect(fake.ended.wait(timeout: .now() + 5) == .success, "NOT TESTED: nobody answered the time's end") }
    }

    /// A chat that was let go, with its attach held.
    private func letGoChat() async throws -> (ChatSession, Gateway) {
        let (c, gateway) = try await Gateway.reclaimedChat()
        gateway.holdsAttach = true
        c.runtime.registry.add(c)
        c.runtime.socketState = .open
        return (c, gateway)
    }

    /// Only withdrawn: the Watch was told that it wasn't sent.
    @Test func theWatchsMessageIsWithdrawn() async throws {
        let (c, gateway) = try await letGoChat(), fake = BackgroundTimeTests.FakeActivity()
        try await withTime(of: "watch-request", fake.start) {
            let before = AppModel.shared.runtime
            AppModel.shared.useForTests(c.runtime)
            defer { AppModel.shared.useForTests(before) }
            let answers = BackgroundTimeTests.Box<[String: Any]>()
            WatchSync.shared.session(WCSession.default, didReceiveMessage: ["op": "prompt", "session": c.storedID, "text": "hello"],
                                     replyHandler: { answers.append($0) })
            try await until("the message in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
            runsOut(fake, before: gateway)
            #expect(answers.all.count == 1 && answers.all.first.map(RelayWire.isUnavailable) == true, "the Watch wasn't told")
            try await until("the attach's end", c, gateway) { c.queue.isEmpty }
            try await aMoment()
            #expect(gateway.submits.isEmpty, "it went though the Watch said it didn't; \(says(c, gateway))")
            #expect(ComposerDrafts.load(for: c) == nil && c.unsent.isEmpty && kept(c).isEmpty, "\(says(c, gateway))")
            #expect(answers.all.count == 1)
        }
    }

    @Test func aReplyToANotificationIsInTheDraftWithTheReason() async throws {
        let (c, gateway) = try await letGoChat(), fake = BackgroundTimeTests.FakeActivity()
        defer { ComposerDrafts.save("", for: c) }
        try await withTime(of: "vory.notification.route", fake.start) {
            let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.held." + UUID().uuidString))
            let m = AppModel(store: ConnectionStore(defaults: defaults, connections: [c.runtime.connection], keepsNothing: true))
            m.useForTests(c.runtime)
            defer { m.useForTests(nil) }
            m.route(from: ["hermes": ["session_id": c.storedID]], action: LocalNotifier.replyAction, replyText: "hello")
            try await until("the reply in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
            runsOut(fake, before: gateway)
            await m.routing?.value
            #expect(gateway.submits.isEmpty, "\(says(c, gateway))")
            #expect(ComposerDrafts.load(for: c) == "hello" && kept(c).isEmpty, "\(says(c, gateway))")
            #expect(c.banner == "Your reply wasn't sent. Vory ran out of time in the background.")
            #expect(m.pendingRoute?.storedSessionID == c.storedID, "its chat isn't asked for")
        }
    }

    /// Siri's time is over with it, so nobody hears why.
    @Test func aQuestionToSiriIsInTheDraftWithTheReason() async throws {
        let (c, gateway) = try await letGoChat()
        defer { ComposerDrafts.save("", for: c) }
        let fake = BackgroundTimeTests.FakeActivity(), sending = SendTime()
        let time = BackgroundTime("unit", start: fake.start, sending: sending)
        let said = Task { await SiriAsk.put("hello", in: c, within: sending) }
        try await until("the question in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
        runsOut(fake, before: gateway)
        #expect(await said.value == "Vory ran out of time in the background.")
        #expect(gateway.submits.isEmpty, "\(says(c, gateway))")
        #expect(ComposerDrafts.load(for: c) == "hello" && kept(c).isEmpty, "\(says(c, gateway))")
        #expect(c.banner == "Your message wasn't sent. Vory ran out of time in the background.")
        withExtendedLifetime(time) {}
    }

    /// In time, Siri says why itself, and there's no draft.
    @Test func inTimeSiriSaysWhyItself() async throws {
        let (c, gateway) = try await letGoChat()
        gateway.refusesAttach = true
        gateway.holdsAttach = false
        let said = await SiriAsk.put("hello", in: c, within: SendTime())
        #expect(said?.contains("not now") == true, "\(said ?? "nothing")")
        #expect(ComposerDrafts.load(for: c) == nil && kept(c).isEmpty, "\(says(c, gateway))")
    }

    /// Or the Watch could be told no while the message still goes.
    @Test func theMessageKnowsBeforeTheWatchIsTold() {
        let fake = BackgroundTimeTests.FakeActivity(), sending = SendTime(keepsWords: false)
        let known = BackgroundTimeTests.Box<Bool>()
        let time = BackgroundTime("unit", start: fake.start, sending: sending) { known.append(sending.isUp) }
        #expect(!sending.isUp)
        fake.expire()
        #expect(fake.returned.wait(timeout: .now() + 5) == .success)
        #expect(known.all == [true])
        withExtendedLifetime(time) {}
    }

    // MARK: No time at all

    /// The system gives no time, and the app runs on: the reply goes, as if nobody had asked for any.
    @Test func aReplyGoesWhenTheSystemGivesNoTime() async throws {
        let (c, gateway) = try await letGoChat(), refused = RefusedStart()
        defer { ComposerDrafts.save("", for: c) }
        try await withTime(of: "vory.notification.route", refused.start) {
            let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.held." + UUID().uuidString))
            let m = AppModel(store: ConnectionStore(defaults: defaults, connections: [c.runtime.connection], keepsNothing: true))
            m.useForTests(c.runtime)
            defer { m.useForTests(nil) }
            m.route(from: ["hermes": ["session_id": c.storedID]], action: LocalNotifier.replyAction, replyText: "hello")
            try await until("the reply in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
            refused.comes()
            gateway.holdsAttach = false
            await m.routing?.value
            #expect(gateway.submits.map(\.said) == ["hello"], "\(says(c, gateway))")
            #expect(ComposerDrafts.load(for: c) == nil && kept(c).isEmpty, "\(says(c, gateway))")
        }
    }

    @Test func aQuestionToSiriGoesWhenTheSystemGivesNoTime() async throws {
        let (c, gateway) = try await letGoChat(), refused = RefusedStart(), sending = SendTime()
        defer { ComposerDrafts.save("", for: c) }
        let time = BackgroundTime("unit", start: refused.start, sending: sending)
        let said = Task { await SiriAsk.put("hello", in: c, within: sending) }
        try await until("the question in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
        refused.comes()
        gateway.holdsAttach = false
        #expect(await said.value == nil)
        #expect(gateway.submits.map(\.said) == ["hello"], "\(says(c, gateway))")
        #expect(ComposerDrafts.load(for: c) == nil && kept(c).isEmpty, "\(says(c, gateway))")
        withExtendedLifetime(time) {}
    }

    /// The Watch hears no at once: its message doesn't go after that.
    @Test func theWatchsMessageDoesNotGoWhenTheSystemGivesNoTime() async throws {
        let (c, gateway) = try await letGoChat(), refused = RefusedStart()
        try await withTime(of: "watch-request", refused.start) {
            let before = AppModel.shared.runtime
            AppModel.shared.useForTests(c.runtime)
            defer { AppModel.shared.useForTests(before) }
            let answers = BackgroundTimeTests.Box<[String: Any]>()
            WatchSync.shared.session(WCSession.default, didReceiveMessage: ["op": "prompt", "session": c.storedID, "text": "hello"],
                                     replyHandler: { answers.append($0) })
            try await until("the message in the queue", c, gateway) { c.queue.map(\.text) == ["hello"] && gateway.attaches == 1 }
            refused.comes()
            #expect(answers.all.count == 1 && answers.all.first.map(RelayWire.isUnavailable) == true, "the Watch wasn't told")
            gateway.holdsAttach = false
            try await until("the attach's end", c, gateway) { c.queue.isEmpty }
            try await aMoment()
            #expect(gateway.submits.isEmpty, "it went though the Watch said it didn't; \(says(c, gateway))")
            #expect(answers.all.count == 1)
        }
    }
    #endif
}
