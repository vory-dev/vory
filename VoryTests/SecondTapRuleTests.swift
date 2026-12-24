import Foundation
import Testing
@testable import Vory
#if os(macOS)
import AppKit
#endif

/// The quick second tap on Send (`SecondTapRule`): it lands on Stop or the mic, which stand in Send's place by then.
@Suite struct SecondTapRuleTests {
    private func held(_ sinceSend: TimeInterval?, moment: TimeInterval = 0.5, voiceOver: Bool = false) -> Bool {
        SecondTapRule.holdsBack(sinceSend: sinceSend, moment: moment, voiceOver: voiceOver)
    }

    @Test func aTapInTheMomentAfterSendIsHeldBack() {
        #expect(held(0))
        #expect(held(0.1))
        #expect(held(0.49))
    }

    @Test func aTapFromTheEndOfTheMomentOnCounts() {
        #expect(!held(0.5))
        #expect(!held(3))
    }

    @Test func withVoiceOverEveryTapCounts() {
        #expect(!held(0, voiceOver: true))
        #expect(!held(0.1, voiceOver: true))
    }

    /// Sent with Return, or by dictation: nobody tapped Send.
    @Test func withoutATapOnSendEveryTapCounts() {
        #expect(!held(nil))
    }

    // MARK: Stop where Send stood, with no tap

    /// A file in the bar, a gray Send whose files go up, an edit on its way: Send has no words left to send.
    @Test func stopInSendsPlaceByItselfCounts() {
        #expect(SecondTapRule.stopCame(from: .send(words: false), to: .stop))
    }

    /// Sent with Return while a reply runs, or the last letter deleted.
    @Test func stopThatComesAsTheWordsGoDoesNotCount() {
        #expect(!SecondTapRule.stopCame(from: .send(words: true), to: .stop))
    }

    @Test func nothingElseCounts() {
        #expect(!SecondTapRule.stopCame(from: .other, to: .stop))
        #expect(!SecondTapRule.stopCame(from: .stop, to: .stop))
        #expect(!SecondTapRule.stopCame(from: .stop, to: .send(words: false)))
        #expect(!SecondTapRule.stopCame(from: .send(words: true), to: .send(words: false)))
        #expect(!SecondTapRule.stopCame(from: .send(words: false), to: .other))
    }

    @Test @MainActor func theMomentIsHalfASecondOrTheMacsDoubleClick() {
        #if os(macOS)
        #expect(SecondTapRule.moment == NSEvent.doubleClickInterval)
        #else
        #expect(SecondTapRule.moment == 0.5)
        #endif
    }

    #if DEBUG
    @Test func theUITestsLongerMomentIsReadFromTheArguments() {
        #expect(SecondTapRule.readMoment(in: ["Vory", "-vory-second-tap-moment", "12"]) == 12)
        #expect(SecondTapRule.readMoment(in: ["Vory", "-vory-second-tap-moment"]) == nil)
        #expect(SecondTapRule.readMoment(in: ["Vory"]) == nil)
    }
    #endif
}
