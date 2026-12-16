import Observation

/// Voice mode while the app is locked: a conversation that runs is paused, with the microphone closed, and none starts or goes
/// on. It stays paused as the lock opens, and Resume is the person's. End works all along. What is being read aloud stops.
@MainActor
final class VoiceAtTheLock {
    private let lock: AppLock
    private let session: HandsFreeSession
    private let stopReading: () -> Void

    init(lock: AppLock, session: HandsFreeSession, stopReading: @escaping () -> Void) {
        self.lock = lock
        self.session = session
        self.stopReading = stopReading
        session.mayGoOn = { [weak lock] in lock?.isLocked != true }
        watch()
    }

    private func watch() {
        let locked = withObservationTracking { lock.isLocked } onChange: { [weak self] in
            // After the change: this is called right before it.
            Task { @MainActor [weak self] in self?.watch() }
        }
        guard locked else { return }
        if session.isActive { session.pause() }
        stopReading()
    }
}
