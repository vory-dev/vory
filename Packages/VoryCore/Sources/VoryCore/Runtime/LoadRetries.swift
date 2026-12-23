import Foundation

/// Asks again by itself after a load that didn't get its whole answer (a bot's request failed, or all of them did): a
/// few times, further and further apart, and then not until the next trigger (#871).
///
/// Usage: the load says how it ended with `ended(_:whole:)`, and the view task that ran it calls `askAgain(for:)` once it
/// has reported the load done. The wait is that task's own, so whatever cancels the task ends it at once: a newer load,
/// another gateway or bot, the list gone from the screen. `LoadCoalescer.request()` is what it asks with, so a retry keeps
/// to the window like every other trigger.
@MainActor
public final class LoadRetries {
    private let waits: [TimeInterval]
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// What the last load was about, as in `LoadCoalescer.keyed(_:)`, and whether it got its whole answer.
    private var key: String?
    private var whole = true
    /// How many times it has asked since a load last got its whole answer, or was about something else.
    private var asked = 0

    public init(waits: [TimeInterval] = [2, 5, 15],
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.waits = waits
        self.sleep = sleep
    }

    /// A load of `key` has its answer, or has failed. One that was canceled says nothing. A whole answer gives every try
    /// back, and so does another key; a trigger's load that fails again doesn't, or a bot that always fails would be
    /// asked for over and over on a busy gateway.
    public func ended(_ key: String, whole: Bool) {
        if whole || key != self.key { asked = 0 }
        self.key = key
        self.whole = whole
    }

    /// Waits, then asks again, if the last load didn't get its whole answer and a try is left. Asks nothing when the task
    /// is canceled meanwhile or the app is `away` by then, which leaves the try for later, or when a load by hand got the
    /// whole answer.
    ///
    /// `key` is what the load just run was about. One that asked nobody (another gateway, whose bots aren't known yet) never
    /// ended, and what's kept here is the last one's: that's forgotten, and nothing is asked for.
    public func askAgain(for key: String, unless away: () -> Bool, _ ask: () -> Void) async {
        if key != self.key {
            self.key = key
            whole = true
            asked = 0
        }
        guard !whole, asked < waits.count else { return }
        do { try await sleep(waits[asked]) } catch { return }
        guard !Task.isCancelled, !whole, !away() else { return }
        asked += 1
        ask()
    }
}
