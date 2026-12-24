import Foundation
#if os(macOS)
import AppKit
#endif

/// Send's place holds Stop or the mic as soon as the words have left the field, so a quick second tap on Send would stop
/// the reply or start dictating. A tap there in the first moment after a tap on Send does nothing; the next one counts.
/// With VoiceOver on every activation counts. Holding to talk is no tap and is never held back.
enum SecondTapRule {
    /// `sinceSend`: the time since Send was last tapped, nil if it wasn't (a Return sends without a tap). For Stop also the time
    /// since it took Send's place by itself (`stopCame`), whichever is shorter.
    nonisolated static func holdsBack(sinceSend: TimeInterval?, moment: TimeInterval, voiceOver: Bool) -> Bool {
        guard let sinceSend, !voiceOver else { return false }
        return sinceSend < moment
    }

    /// What stands after the words of the reply bar.
    enum Slot: Equatable {
        /// Send, blue or gray. `words`: the field holds words that are still to be sent.
        case send(words: Bool)
        case stop
        case other
    }

    /// Stop has taken Send's place by itself: a turn began on another device while only a file stood in the bar, or a message's
    /// files or an edit, which leave Send gray on their way, are there. A finger on its way to Send, or down on the gray one,
    /// lifts on Stop, so the moment counts from here too. If words were still to be sent, they have just been sent or deleted,
    /// and Stop was to be expected.
    nonisolated static func stopCame(from was: Slot, to now: Slot) -> Bool {
        was == .send(words: false) && now == .stop
    }

    /// Half a second; on the Mac the person's own double-click time.
    @MainActor static var moment: TimeInterval {
        #if DEBUG
        if let given = testMoment { return given }
        #endif
        #if os(macOS)
        return NSEvent.doubleClickInterval
        #else
        return 0.5
        #endif
    }

    #if DEBUG
    /// `-vory-second-tap-moment <seconds>`: a longer moment for a UI test, whose own taps come too far apart. With it, or
    /// with `-vory-held-taps`, the composer says how many taps were held back (`debug.heldTaps`).
    nonisolated static let testMoment: TimeInterval? = readMoment(in: ProcessInfo.processInfo.arguments)
    nonisolated static func readMoment(in args: [String]) -> TimeInterval? {
        guard let i = args.firstIndex(of: "-vory-second-tap-moment"), i + 1 < args.count else { return nil }
        return TimeInterval(args[i + 1])
    }
    nonisolated static let counts: Bool = testMoment != nil || ProcessInfo.processInfo.arguments.contains("-vory-held-taps")
    #endif
}
