#if os(macOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The menu bar's panel and voice mode while the app is locked. The conversations are the demo's, with scripted ears and voice:
/// no microphone and no sound. The gateway, the lock with its person and the sessions are the test's own.
@MainActor @Suite(.serialized) struct MacLockedVoiceTests {
    private func shut(_ lock: AppLock) throws {
        lock.didEnterBackground(at: .now - .seconds(60))
        lock.willEnterForeground()
        try #require(lock.isLocked)
    }
    private func runtime() -> GatewayRuntime {
        GatewayRuntime(connection: .demo, store: .demoOnly(), transport: .demo(DemoGateway(pace: .quick)))
    }
    /// Up to five seconds for something that comes a turn later.
    private func comes(_ what: () -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    // MARK: Voice mode

    @Test func aConversationPausesAtTheLockAndOnlyThePersonGoesOn() async throws {
        let rt = runtime()
        await rt.start()
        defer { Task { await rt.stop() } }
        let chat = try await rt.newChat(profile: "default")
        let lock = try await LocksPerson.openLock().lock, voice = HandsFreeSession(), atTheLock = VoiceAtTheLock(lock: lock, session: voice) {}
        voice.start(chat: chat)
        defer { voice.end() }
        try #require(voice.isDemo && voice.state.phase == .listening)

        try shut(lock)
        let paused = try await comes { voice.state.phase == .paused }
        #expect(paused, "the conversation goes on behind the lock")
        voice.togglePause()
        #expect(voice.state.phase == .paused, "Resume works behind the lock")

        lock.isEnabled = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(voice.state.phase == .paused, "the microphone opens by itself as the lock opens")
        voice.togglePause()
        #expect(voice.state.phase != .paused)
        #expect(voice.audioReached.isEmpty, "the demo reached \(voice.audioReached)")
        withExtendedLifetime(atTheLock) {}
    }

    @Test func behindTheLockNoConversationStartsAndEndWorks() async throws {
        let rt = runtime()
        await rt.start()
        defer { Task { await rt.stop() } }
        let chat = try await rt.newChat(profile: "default")
        let lock = try await LocksPerson.openLock().lock, voice = HandsFreeSession(), atTheLock = VoiceAtTheLock(lock: lock, session: voice) {}
        voice.start(chat: chat)
        try #require(voice.isActive)
        try shut(lock)
        voice.end()
        #expect(!voice.isActive, "End doesn't work behind the lock")
        voice.start(chat: chat)
        #expect(!voice.isActive, "voice mode starts behind the lock")
        voice.end()
        withExtendedLifetime(atTheLock) {}
    }

    /// A reply being read stops as the lock comes, and one that finishes behind it isn't read.
    @Test func nothingIsReadAloudBehindTheLock() async throws {
        var stops = 0
        let lock = try await LocksPerson.openLock().lock, voice = HandsFreeSession(), atTheLock = VoiceAtTheLock(lock: lock, session: voice) { stops += 1 }
        #expect(stops == 0, "reading stops with the app open")
        #expect(VoiceCoordinator.readsAloud("a", visible: "a", voice: voice, locked: lock.isLocked))
        try shut(lock)
        let stopped = try await comes { stops == 1 }
        #expect(stopped, "a reply is read on behind the lock")
        #expect(!VoiceCoordinator.readsAloud("a", visible: "a", voice: voice, locked: lock.isLocked), "a reply is read behind the lock")
        withExtendedLifetime(atTheLock) {}
    }

    /// Siri or a Shortcut, with the app locked.
    @Test func voiceModeAskedForAtTheLockWaitsForIt() async throws {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        model.selectedTab = .settings
        try shut(model.lock)
        model.requestVoiceMode(profile: "writer")
        #expect(!model.voiceModeWanted && model.newChatAsk == nil, "a chat is made behind the lock, for voice mode")
        #expect(model.selectedTab == .settings)
        model.lock.isEnabled = false
        model.lockOpened()
        #expect(model.voiceModeWanted && model.newChatAsk?.profile == "writer", "what was asked for at the lock is gone")
        #expect(model.selectedTab == .chats)
    }

    @Test func voiceModeAskedForLongAgoDoesNotStart() async throws {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        try shut(model.lock)
        model.requestVoiceMode()
        model.lock.isEnabled = false
        model.lockOpened(at: .now + .seconds(61))
        #expect(!model.voiceModeWanted && model.newChatAsk == nil, "voice mode starts by itself long after it was asked for")
        model.lockOpened()
        #expect(!model.voiceModeWanted && model.newChatAsk == nil)
    }

    @Test func theWindowHidesTheChatAndKeepsEnd() {
        var s = HandsFreeState()
        _ = s.handle(.start); _ = s.handle(.speechStarted); _ = s.handle(.speechEnded); _ = s.handle(.transcript("go")); _ = s.handle(.sent)
        let goal = "Measuring /var/log"
        let open = VoiceHUDPresentation.make(state: s, spoken: "", liveText: "", goal: goal, error: nil)
        #expect(open.line == goal && open.behindTheLock.line == VoiceHUDPresentation.lockedHint, "the window says what the bot works on")
        _ = s.handle(.cardArrived(summary: "run rm on /var/log"))
        let card = VoiceHUDPresentation.make(state: s, spoken: "", liveText: "", goal: goal, error: nil)
        #expect(card.showsApproval && !card.behindTheLock.showsApproval, "Show Chat is offered behind the lock")
        _ = s.handle(.pause)
        let paused = VoiceHUDPresentation.make(state: s, spoken: "", liveText: "", goal: goal, error: nil)
        #expect(paused.pauseEnabled && !paused.behindTheLock.pauseEnabled, "Resume is offered behind the lock")
        #expect(paused.behindTheLock.title == "Paused")
    }

    // MARK: The menu bar's panel

    @Test func thePanelSaysHowManyAndNotWhat() {
        #expect(TurnMenu.counts(running: 0, attention: 0) == "Nothing running")
        #expect(TurnMenu.counts(running: 2, attention: 0) == "2 working")
        #expect(TurnMenu.counts(running: 0, attention: 1) == "1 needs you")
        #expect(TurnMenu.counts(running: 1, attention: 2) == "2 need you · 1 working")
    }

    /// The row was drawn with its buttons, then the app locked.
    @Test(arguments: ["once", "deny"]) func thePanelAnswersNothingBehindTheLock(choice: String) async throws {
        final class Gateway { var asked: [String] = [] }
        let gateway = Gateway(), chat = ChatSession(runtime: runtime(), storedID: "open", title: nil)
        chat.gatewayStandIn = { method, params in
            gateway.asked.append([method, params["request_id"]?.stringValue ?? "-", params["choice"]?.stringValue ?? "-"].joined(separator: " "))
            return .object([:])
        }
        let card = PendingCard(id: "a1", method: "approval", params: ["request_id": "a1", "session_id": "s1", "command": "ls"], viaApprovalRPC: true)
        chat.cards = [card]
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        try shut(model.lock)
        await TurnMenu.answer(card, of: chat, choice, in: model)
        #expect(gateway.asked == [], "an approval was answered from the menu bar behind the lock")
        #expect(chat.cards.count == 1)
        model.lock.isEnabled = false
        gateway.asked = []
        chat.cards = [card]
        await TurnMenu.answer(card, of: chat, choice, in: model)
        #expect(gateway.asked == ["approval.respond a1 \(choice)"], "the answer didn't go out with the app open")
    }
}
#endif
