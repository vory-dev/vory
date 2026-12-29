import CoreGraphics
import Observation

/// Whether a chat's title pill shows while the thread scrolls: a finger's scroll toward older messages hides it, one toward
/// newer messages shows it. By direction, not by place, and only once the scroll has gone a little way in one direction. The
/// thread's own moves don't count: a reply that grows, older messages that load above, the keyboard, a turn or a fold.
/// It always shows at the newest message, in a thread too short to scroll, and while it is `held`.
struct PillReveal: Equatable {
    /// The thread at one moment, all of it from one reading of the scroll geometry.
    struct Reading: Equatable {
        /// The scroll view's own: it grows toward newer messages, and is `-topInset` at the top.
        var offset: CGFloat
        /// From the end, the bottom inset included. Below zero past the end.
        var distance: CGFloat
        var container: CGFloat
        var topInset: CGFloat
        var bottomInset: CGFloat

        /// How far the whole thread can scroll.
        fileprivate var range: CGFloat { offset + topInset + distance }
        /// The offset at the newest message.
        fileprivate var end: CGFloat { offset + distance }
        /// Pulled past the top or the end it is the top or the end.
        fileprivate var place: CGFloat { min(max(offset, -topInset), end) }
        fileprivate var fromEnd: CGFloat { max(distance, 0) }

        /// Insets that come from a layout can differ in the last digits.
        fileprivate func hasRoom(of other: Reading) -> Bool {
            same(container, other.container) && same(topInset, other.topInset) && same(bottomInset, other.bottomInset)
        }
        fileprivate func hasOffset(of other: Reading) -> Bool { same(offset, other.offset) }
        private func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }
    }

    /// How far a scroll goes in one direction before the pill follows it.
    static let run: CGFloat = 12
    /// This near the end the thread is at its newest message.
    static let endRoom: CGFloat = 8

    private(set) var shown = true
    private(set) var held = false
    /// How far the scroll has gone since it last turned: above zero toward newer messages, below zero toward older ones.
    private var gone: CGFloat = 0
    private var last: Reading?
    /// Pulled past the end, the thread bounces back to where the end was, however far a reply has grown since. The offset it
    /// goes back to, until it is there or goes another way.
    private var bounce: CGFloat?

    /// A card waits for an answer, or somebody uses the app by VoiceOver or Switch Control, who could look for a pill that
    /// isn't there.
    static func holds(card: Bool, voiceOver: Bool, switchControl: Bool) -> Bool { card || voiceOver || switchControl }

    /// Asked whenever a reason to hold it comes or goes, so a hidden pill is back without a scroll. Let go, it stays in sight
    /// until the next scroll toward older messages.
    mutating func hold(_ on: Bool) {
        held = on
        if on { show() }
    }

    /// Another chat, or this one opened again.
    mutating func opened() {
        last = nil
        bounce = nil
        show()
    }

    /// A tap where the hidden pill stood. It stays until the next scroll toward older messages.
    mutating func back() { show() }

    /// Asked at each reading of the thread. `finger`: a finger moves it, or it glides on after one.
    mutating func read(_ now: Reading, finger: Bool) {
        let before = last
        last = now
        // On its way back only the part of a step past the old end counts.
        let back = now.distance < 0 ? now.end : bounce
        // It stands still in a reading where only the reply grew.
        let bouncing = now.distance < 0 || before.map { now.offset < $0.offset || now.hasOffset(of: $0) } ?? false
        bounce = nil
        if finger, bouncing, let back, now.offset > back { bounce = back }
        if held || now.distance <= Self.endRoom || now.range <= Self.endRoom { return show() }
        guard let before else { return }
        guard now.hasRoom(of: before) else {
            gone = 0
            bounce = nil
            return
        }
        // A finger that rests or lifts keeps its count. A scroll of the app's own ends it.
        guard finger else {
            if !now.hasOffset(of: before) { gone = 0 }
            return
        }
        // A scroll changes the place and the distance from the end alike. Messages loading above change the first alone, a
        // reply that grows the second alone, and rows measured again under a scroll one more than the other: the smaller counts.
        let limit = back ?? .infinity
        let moved = min(now.place, limit) - min(before.place, limit), nearer = before.fromEnd - now.fromEnd
        guard moved * nearer > 0 else { return }
        let step = abs(moved) < abs(nearer) ? moved : nearer
        gone = gone * step < 0 ? step : gone + step
        if gone <= -Self.run { shown = false } else if gone >= Self.run { shown = true }
    }

    private mutating func show() {
        shown = true
        gone = 0
    }
}

/// `PillReveal` for one chat's page. The thread writes to it at each reading and never reads it, and the pill reads `shown`
/// alone, so a scroll draws nothing again until the pill comes or goes, and then only the pill.
@MainActor @Observable final class PillShow {
    private(set) var shown = true
    @ObservationIgnored private var rule = PillReveal()

    func opened() { ask { $0.opened() } }
    func hold(_ on: Bool) { ask { $0.hold(on) } }
    func read(_ now: PillReveal.Reading, finger: Bool) { ask { $0.read(now, finger: finger) } }
    func back() { ask { $0.back() } }

    private func ask(_ change: (inout PillReveal) -> Void) {
        change(&rule)
        if shown != rule.shown { shown = rule.shown }
    }
}
