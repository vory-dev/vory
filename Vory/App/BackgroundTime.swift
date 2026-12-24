#if os(iOS)
import Foundation
import os
import VoryCore

/// Background time for a stretch of async work started while the app is out of sight (a
/// notification action, a push-started Live Activity, Siri, a watch request). Ended when the
/// work ends or when the system says the time is up, whichever comes first.
///
/// The time is held by a block on a queue of its own and given back from there when the
/// system says the time is up, as `AwayWatch` holds it for a running turn. With
/// `beginBackgroundTask` that call came on the main thread, and a main thread busy with a long
/// turn's events could not answer it in the seconds allowed: the system ended the app for the
/// time left held (#371, "crashed in the background" on 1.4 (10)). The work here waited on
/// the gateway, which could wait for good on a socket that had died quietly (see
/// `GatewaySocket`), so the time did run out. Ending twice is harmless.
final class BackgroundTime: Sendable {
    /// How the time is asked for: the system's expiring activity, or a stand-in in the tests.
    typealias Start = @Sendable (String, @escaping @Sendable (_ expired: Bool) -> Void) -> Void
    private static let asked = OSAllocatedUnfairLock<Start>(initialState: { ProcessInfo.processInfo.performExpiringActivity(withReason: $0, using: $1) })
    /// The one a holder asks when it's given no other. A test puts a stand-in in its place, under a lock, as another suite's holder
    /// may ask at that moment.
    static var system: Start {
        get { asked.withLock { $0 } }
        set { asked.withLock { $0 = newValue } }
    }

    private let release = DispatchSemaphore(value: 0)

    /// `expired` runs when the system says the time is up, on the activity's queue (never the
    /// main thread) and before the time is given back. `sending`, for a message sent in this time, knows it first (#988).
    init(_ name: String, start: Start = BackgroundTime.system, sending: SendTime? = nil, expired: (@Sendable () -> Void)? = nil) {
        let release = release, began = OSAllocatedUnfairLock(initialState: false)
        start(name) { isExpired in
            if isExpired {
                // Said first of all, it's no end: the system gave no time, and the app may run on. A reply or a question still goes
                // then. The Watch hears no at once, so its message doesn't.
                if began.withLock({ $0 }) || sending?.keepsWords == false { sending?.ends() }
                expired?()
                release.signal()
            } else {
                began.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 600)
            }
        }
    }

    deinit { release.signal() }

    func end() { release.signal() }
}
#endif
