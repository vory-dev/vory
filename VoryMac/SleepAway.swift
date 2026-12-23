import AppKit
import VoryCore

/// Sleep is the Mac's "away". The phone sets the runtime's `isAway` from its scene phase, and
/// coming back is what draws a reply that gathered meanwhile and checks the socket is alive;
/// the Mac app had no scene phase and never set it, so a Mac woken from a closed lid waited for
/// the heartbeat to notice a socket that had died in the night. The Mac sets it as the system
/// sleeps and wakes, and only then: a window behind another still redraws.
///
/// The app's lock arms here too, when the Mac sleeps or the screen goes dark, not on every app switch, and the bots hold still
/// while it's dark. Heard for the app and not by its main window, which may be closed while voice mode's is open.
@MainActor
final class MacSleepAway {
    static let shared = MacSleepAway(lock: AppModel.shared.lock, ambient: BotAmbient.shared, away: { away in AppModel.shared.runtime?.isAway = away })

    private let away: @MainActor (Bool) -> Void
    private let lock: AppLock?
    private let ambient: BotAmbient?
    private let now: @MainActor () -> ContinuousClock.Instant
    private var isDark = false
    /// When this trip began. Nil while somebody is here.
    private var left: ContinuousClock.Instant?
    private var observers: [any NSObjectProtocol] = []
    var isObserving: Bool { !observers.isEmpty }

    init(lock: AppLock? = nil, ambient: BotAmbient? = nil, away: @escaping @MainActor (Bool) -> Void,
         now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.lock = lock
        self.ambient = ambient
        self.away = away
        self.now = now
    }

    /// Listens to the workspace (or any centre handed in, as the tests do). The workspace posts
    /// these on the main thread.
    func start(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard observers.isEmpty else { return }
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (MacSleepAway) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        on(NSWorkspace.willSleepNotification) { $0.leave(); $0.away(true) }
        on(NSWorkspace.screensDidSleepNotification) { $0.isDark = true; $0.leave(); $0.ambient?.displayAsleep = true }
        on(NSWorkspace.didWakeNotification) { $0.wake(); $0.away(false) }
        on(NSWorkspace.screensDidWakeNotification) { $0.isDark = false; $0.comeBack(at: $0.now()); $0.ambient?.displayAsleep = false }
    }

    /// The first notice of a trip counts, and the later ones don't start it again.
    private func leave() {
        guard left == nil else { return }
        let moment = now()
        left = moment
        lock?.didEnterBackground(at: moment)
    }
    /// A Mac can wake by itself with its screen dark, and nobody is back then. Past the lock's five seconds the app locks right
    /// away. Within them the trip goes on until the screen is light again or the Mac wakes later.
    private func wake() {
        let moment = now()
        if isDark, let left, moment - left <= AppLock.grace { return }
        comeBack(at: moment)
    }
    /// The lock first: what comes after it draws.
    private func comeBack(at moment: ContinuousClock.Instant) {
        left = nil
        lock?.willEnterForeground(at: moment)
    }

    func stop(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        for o in observers { center.removeObserver(o) }
        observers = []
    }
}
