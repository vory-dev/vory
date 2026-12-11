import Foundation
import Observation

/// Folds many reload requests into one load per window: a settling moment, a rate floor and one
/// trailing run, so the list reloads once for a burst instead of once per trigger.
///
/// The chat list answers seven triggers on its own (the socket coming up, the gateway answering
/// for its bots, a preference, a bot-name change, the person's pull, and the gateway's
/// `sessions.changed`), and every one of them read every bot's chats and projects on its own.
/// A 10-minute capture of one device (#819): 716 session-list GETs in 132 bursts, up to 13 GETs
/// within half a second, a median 1.4 s apart, ~900 requests in all — enough to hold the
/// device's own heartbeat behind the queue it made, and a reconnect fires several triggers at
/// once on top.
///
/// Usage: the view runs its load in `.task(id: coalescer.tick)` and calls `finishRun(generation:)`
/// when the load returns; every background trigger calls `request()`. A change of what the load
/// means (another gateway, another bot) calls `restart()`; an action the person took by hand
/// (a pull, a pin) wraps its own load in `beginManual()` / `finishManual(generation:)`.
///
/// The rules, in order:
/// - A request while idle waits `settle` first, so triggers fired in the same moment (a reconnect
///   fires four) arrive before the load and are answered by it.
/// - A load never starts sooner than `minimumGap` after the last one started — unless by
///   `restart()` (the load itself is now about different data) or `beginManual()` (the person
///   asked for this one).
/// - A request that arrives while a load runs is not dropped: one trailing load runs after it,
///   because the events that set it off may be newer than the rows that load read.
///
/// A request is never lost: it either runs, or is folded into a load that will run afterwards.
@MainActor
@Observable
public final class LoadCoalescer {
    /// Bumped once per load. The view watches it with `.task(id:)`, which also cancels a load
    /// whose screen is gone — what the list's separate `.task(id:)` triggers used to do.
    private(set) public var tick = 0
    /// The least time between the start of two loads that nobody asked for by hand.
    private let minimumGap: TimeInterval
    /// How long a fresh request waits before firing: long enough for the triggers of one moment
    /// (a reconnect, a sign-in) to join the same load.
    private let settle: TimeInterval

    private var pending: Task<Void, Never>?
    /// True from the start of a load (signalled or manual) until the view reports it done.
    private var busy = false
    /// True while a `beginManual()` call owns the window (it only owns it when nothing else ran).
    private var ownsManual = false
    private var again = false
    private var lastFire = Date.distantPast

    public init(minimumGap: TimeInterval = 2, settle: TimeInterval = 0.3) {
        self.minimumGap = minimumGap
        self.settle = settle
    }

    /// When a request made now fires: at once (settling) if the gap has passed, otherwise at its
    /// end. Split out so the window's arithmetic is testable without waiting on a clock.
    nonisolated static func delayUntilFire(now: Date, lastFire: Date, minimumGap: TimeInterval, settle: TimeInterval) -> TimeInterval {
        let since = now.timeIntervalSince(lastFire)
        return since >= minimumGap ? settle : minimumGap - since
    }

    /// Fold this request into the load window. Every background trigger comes through here.
    public func request() {
        if busy { again = true; return }
        // Already scheduled: this request joins the load that is about to run, and that load
        // will read a gateway at least as new as the one that set this request off.
        if pending != nil { return }
        let delay = Self.delayUntilFire(now: .now, lastFire: lastFire, minimumGap: minimumGap, settle: settle)
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.fire()
        }
    }

    /// What the load is about changed — another gateway, another bot: a running load answers a
    /// question nobody is asking any more. Drop what waits and signal a fresh load at once;
    /// `.task(id:)` cancels the running one.
    public func restart() {
        pending?.cancel()
        pending = nil
        again = false
        lastFire = .now
        busy = true
        ownsManual = false
        tick += 1
    }

    /// A load the person asked for: a pull, Refresh Chats, a pin. It counts as the load for the
    /// window, so the coalescer does not read the same gateway twice for one moment. Pass the
    /// returned generation to `finishManual(generation:)` (in a `defer`) when the work is done.
    /// If a signalled load is already running this takes nothing over — the caller's own
    /// optimistic row updates answer the person at once and the running load is followed by the
    /// trailing one.
    @discardableResult
    public func beginManual() -> Int {
        pending?.cancel()
        pending = nil
        lastFire = .now
        if busy { again = true; return tick }
        busy = true
        ownsManual = true
        return tick
    }

    /// The manual load for `generation` has returned. Only the call that took the window over
    /// releases it — a manual run folded into a signalled load must not free that load's claim.
    public func finishManual(generation: Int) {
        guard generation == tick, ownsManual else { return }
        ownsManual = false
        busy = false
        if again {
            again = false
            request()
        }
    }

    /// The load for `generation` (the `tick` the view task started with) has returned. Releases
    /// the window and runs the trailing load if requests arrived meanwhile. A cancelled
    /// superseded task reports a stale generation and is ignored.
    public func finishRun(generation: Int) {
        guard generation == tick else { return }
        busy = false
        if again {
            again = false
            request()
        }
    }

    /// One load's signal. The trailing run is decided in `finishRun`, where the view has said
    /// what it read.
    private func fire() {
        if busy { again = true; return }
        lastFire = .now
        busy = true
        tick += 1
    }
}
