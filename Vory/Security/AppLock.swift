import Foundation
import LocalAuthentication
import Observation
import VoryCore

/// Optional Face ID / passcode lock, evaluated on launch and when returning from the background.
@MainActor
@Observable
final class AppLock {
    static let enabledKey = "appLockEnabled"
    /// Back within this, the app is open as it was left.
    static let grace: Duration = .seconds(5)

    /// What came of the question.
    enum Answer: Equatable {
        case yes
        case no(String)
        /// It can't be asked: no passcode on this device.
        case unavailable(String)
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let ask: @MainActor () async -> Answer

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey); if !newValue { isLocked = false } }
    }
    private(set) var isLocked = false
    private(set) var lastError: String?
    /// When this trip began, on the device's own clock, which goes on in sleep. Nil while the app is here.
    private var backgroundedAt: ContinuousClock.Instant?
    /// Goes up with every trip that locks, also when it was locked already.
    @ObservationIgnored private var timesLocked = 0

    /// Whether the pages are out of sight behind the lock's cover: while it's locked, and with the lock on from the moment
    /// the app is in the background, so the app switcher shows none of them. Back within `grace` the cover goes by itself.
    /// `isLocked` stays the question for whether the app may act.
    var isCovered: Bool { isLocked || (isEnabled && backgroundedAt != nil) }

    /// A test has settings, answers and times of its own.
    init(defaults: UserDefaults = .standard, ask: @escaping @MainActor () async -> Answer = { await AppLock.askSystem() }) {
        self.defaults = defaults
        self.ask = ask
        isLocked = isEnabled
    }

    var biometryName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    /// The first notice of a trip counts: a Mac's screen goes dark, and later the Mac sleeps.
    func didEnterBackground(at now: ContinuousClock.Instant = .now) { if backgroundedAt == nil { backgroundedAt = now } }

    /// Every return ends the trip, with the lock off too.
    func willEnterForeground(at now: ContinuousClock.Instant = .now) {
        if isEnabled, let left = backgroundedAt, now - left > Self.grace { isLocked = true; timesLocked += 1 }
        backgroundedAt = nil
    }

    /// The system's question can stay up while the app locks again, and an answer counts only for the lock it was asked at. An
    /// older yes puts the question once more, so whoever gave it isn't left at a lock that does nothing, and an older no is
    /// dropped. Out of sight nothing is asked: the lock's button does that after the return.
    func unlock() async {
        let asked = timesLocked, answer = await ask()
        // Another question opened it meanwhile.
        guard isLocked else { return }
        guard asked == timesLocked else {
            if case .no = answer { return }
            if backgroundedAt == nil { await unlock() }
            return
        }
        switch answer {
        case .yes: isLocked = false; lastError = nil
        case .no(let why): lastError = why
        case .unavailable(let why): lastError = why; isLocked = false
        }
    }

    /// Face ID, Touch ID or the passcode, whichever the system puts.
    static func askSystem() async -> Answer {
        #if DEBUG
        if LockTest.isOn { return LockTest.shared.answer() }
        #if os(macOS)
        // A unit-test host has nobody to answer.
        if TestHostGuard.proceeded { return .no("Not asked in a test host") }
        #endif
        #endif
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable(error?.localizedDescription ?? "Authentication unavailable")
        }
        do {
            return try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Vory") ? .yes : .no("Not unlocked")
        } catch {
            return .no(error.localizedDescription)
        }
    }
}

#if DEBUG
/// DEBUG, `-vory-lock-test`: the lock without the system's question, which a UI test can't answer. The question the lock puts
/// by itself is answered with no, the next one, its button's, with yes, and so on in turn.
@MainActor @Observable final class LockTest {
    nonisolated static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-lock-test")
    static let shared = LockTest()
    /// How many questions were put.
    private(set) var asked = 0

    func answer() -> AppLock.Answer {
        asked += 1
        return asked.isMultiple(of: 2) ? .yes : .no("Asked by a test")
    }
}
#endif
