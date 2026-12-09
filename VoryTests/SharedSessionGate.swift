import Testing

/// One holder at a time for the process-wide test state: URLSession.shared's registered watches, Keychain.memoryOnly
/// and its forced statuses, and PushRelay.testURL (PAPER-REDIRECTS r5, 2.7). First come, first served; waiting
/// suspends a task, never a thread. A task that already holds it and asks again fails at once instead of waiting.
actor SharedSessionGate {
    static let shared = SharedSessionGate()
    @TaskLocal static var isHeld = false

    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func take() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func give() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    struct TakenTwice: Error {}

    /// Runs `body` holding the gate, on the caller's own actor.
    static func run<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async throws -> T {
        if isHeld {
            Issue.record("SharedSessionGate asked for twice by one task: a gated suite inside another, or a run inside a run")
            throw TakenTwice()
        }
        await shared.take()
        do {
            let value = try await $isHeld.withValue(true) { try await body() }
            await shared.give()
            return value
        } catch {
            await shared.give()
            throw error
        }
    }
}
