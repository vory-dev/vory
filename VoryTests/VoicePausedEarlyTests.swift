import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Pause and Mute in voice mode, pressed while the microphone's question is still up, and Mute in a pause. The question, its
/// answer and what opens after it are the test's own: no question comes up, no microphone opens and nothing sounds. The gateway
/// is made up and refuses every connection.
@MainActor @Suite struct VoicePausedEarlyTests {
    @MainActor private final class Seen { var opened = 0, answered = false }

    /// Starts voice mode, does `meanwhile` with the question up, and answers it with yes.
    private func start(_ voice: HandsFreeSession, meanwhile: @escaping @MainActor () -> Void = {}) async throws -> Seen {
        let own = GatewayConnection(name: "own", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let chat = ChatSession(runtime: GatewayRuntime(connection: own, store: .demoOnly()), storedID: "open", title: nil)
        let seen = Seen()
        voice.testMicrophone = .init(ask: { meanwhile(); seen.answered = true; return true }, open: { seen.opened += 1 })
        voice.start(chat: chat)
        for _ in 0..<200 where !seen.answered { try await Task.sleep(for: .milliseconds(10)) }
        try #require(seen.answered, "the question wasn't put")
        // What follows the answer comes a turn later.
        try await Task.sleep(for: .milliseconds(100))
        return seen
    }

    @Test func pausedWithTheQuestionUpItDoesNotBegin() async throws {
        let voice = HandsFreeSession()
        defer { voice.end() }
        let seen = try await start(voice) { voice.pause() }
        #expect(seen.opened == 0, "a paused conversation opens the microphone")
        #expect(!voice.isActive)
    }

    @Test func otherwiseItBegins() async throws {
        let voice = HandsFreeSession()
        defer { voice.end() }
        let seen = try await start(voice)
        #expect(seen.opened == 1 && voice.isActive && voice.state.phase == .listening)
    }

    /// Paused before Live had the microphone, then paused again.
    @Test func pausedLiveSendsNothing() throws {
        let voice = HandsFreeSession()
        voice.pause()
        try #require(voice.state.phase == .paused && !voice.liveMicIsMuted)
        voice.livePause(true)
        #expect(voice.liveMicIsMuted, "the microphone sends while voice mode is paused")
        voice.livePause(false)
        #expect(!voice.liveMicIsMuted && voice.state.phase == .listening)
    }

    /// Muted with the question up, Live begins muted, and Unmute opens its microphone.
    @Test func mutedWithTheQuestionUpLiveBeginsMuted() async throws {
        let voice = HandsFreeSession()
        defer { voice.end() }
        let seen = try await start(voice) { voice.mute() }
        try #require(seen.opened == 1 && voice.state.isMuted)
        voice.openLiveMic()
        #expect(voice.liveMicIsMuted, "the microphone sends while it says Muted")
        voice.liveMute(false)
        #expect(!voice.liveMicIsMuted && !voice.state.isMuted)
    }

    /// Standard begins muted too, and only Unmute opens the microphone.
    @Test func mutedBeforeItBeginsStandardStaysMuted() {
        var state = HandsFreeState()
        _ = state.handle(.mute)
        #expect(state.handle(.start) == [] && state.isMuted && state.phase == .listening)
        #expect(state.handle(.unmute) == [.openMic])
    }

    /// Muted during the pause, Live goes on muted.
    @Test func mutedInAPauseLiveGoesOnMuted() throws {
        let voice = HandsFreeSession()
        voice.livePause(true)
        voice.mute()
        try #require(voice.state.phase == .paused && voice.state.isMuted)
        voice.livePause(false)
        #expect(voice.liveMicIsMuted, "the microphone sends while it says Muted")
        #expect(voice.state.phase == .listening)
    }

    // MARK: Where it may not go on

    @Test func notAllowedWithTheQuestionUpItDoesNotBegin() async throws {
        let voice = HandsFreeSession()
        defer { voice.end() }
        let seen = try await start(voice) { voice.mayGoOn = { false } }
        #expect(seen.opened == 0 && !voice.isActive)
    }

    /// Live ended and Standard takes over. Muted before it starts, it opens no microphone, here as in the app.
    @Test(arguments: [true, false]) func standardTakesOverOnlyWhereItMayGoOn(allowed: Bool) {
        let voice = HandsFreeSession()
        voice.mute()
        voice.mayGoOn = { allowed }
        voice.goOnInStandard()
        #expect(voice.state.phase == (allowed ? .listening : .paused), "it goes on where it may not")
        #expect(voice.state.isMuted && !voice.listener.isOpen, "the microphone opens while it says Muted")
    }
}
