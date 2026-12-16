import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Pause in Live voice mode. The model's events are handed in, with no server, no microphone and no chat. The tests never wait,
/// so the session is gone before the player's turn comes: no audio engine starts and no audio session changes.
@MainActor @Suite struct LivePauseTests {
    private let chunk = AudioChunk(sampleRate: 24000, channels: 1, isFloat32: false, data: Data())

    @Test func whatTheModelStillSendsInAPauseIsNotPlayed() {
        let voice = HandsFreeSession()
        voice.pause()
        #expect(voice.state.phase == .paused)
        voice.liveEvent(.audio(chunk))
        #expect(voice.livePlayback == nil, "the model is heard while voice mode is paused")
        #expect(voice.state.phase == .paused)
        voice.liveEvent(.interrupted)
    }

    @Test func whatTheModelSendsOtherwiseIsPlayed() {
        let voice = HandsFreeSession()
        voice.liveEvent(.audio(chunk))
        #expect(voice.livePlayback != nil, "the model isn't heard")
        #expect(voice.state.phase == .speaking)
        voice.liveEvent(.interrupted)
        #expect(voice.livePlayback == nil)
    }
}
