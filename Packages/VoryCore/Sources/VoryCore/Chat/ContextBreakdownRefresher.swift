import Foundation

/// Fetches a chat's context breakdown when asked, with at most one call at a time.
///
/// - `trigger()` starts a fetch and returns at once; `refresh()` starts one and waits for the call that covers it.
/// - A trigger while a call runs is not dropped: any number of them owe one more call, run when the current one ends.
/// - The fetch runs in the refresher's own task. A canceled `refresh()` ends only its own wait: the call still
///   finishes, its answer is still delivered, and any call owed still runs.
/// - An error keeps the last answer and is handed to the waiters. Nothing retries until the next request.
/// - A gateway that doesn't serve the call (method not found) is remembered: no more calls are made, and waiters
///   return with no error, since there is nothing to fix.
/// - No timer and no polling.
@MainActor
public final class ContextBreakdownRefresher {
    public typealias Fetch = @MainActor () async throws -> ContextBreakdown
    public typealias Deliver = @MainActor (ContextBreakdown) -> Void

    private let fetch: Fetch
    private let deliver: Deliver

    /// Whether a call is running now.
    public private(set) var isFetching = false
    /// Set once the gateway answers that it doesn't serve the call.
    public private(set) var isNotServed = false
    /// Calls started so far, the owed ones included.
    public private(set) var callsStarted = 0
    private var rerunOwed = false
    private var callsFinished = 0
    private var lastFailure: Error?

    private struct Waiter {
        /// The number of the call whose end this waiter waits for.
        let call: Int
        let continuation: CheckedContinuation<Error?, Never>
    }
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiterID = 0

    /// `fetch` asks the gateway; `deliver` keeps a successful answer.
    public init(fetch: @escaping Fetch, deliver: @escaping Deliver) {
        self.fetch = fetch
        self.deliver = deliver
    }

    /// Asks for a fresh breakdown without waiting for it.
    public func trigger() {
        _ = request()
    }

    /// Asks for a fresh breakdown and waits until the call that covers this request ends. Returns that call's error,
    /// or nil when it succeeded or the gateway doesn't serve the call. A canceled caller stops waiting and gets
    /// `CancellationError`; the call itself goes on. A caller already canceled starts no call and owes none.
    @discardableResult
    public func refresh() async -> Error? {
        if Task.isCancelled { return CancellationError() }
        guard let call = request() else { return nil }
        let id = nextWaiterID
        nextWaiterID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
                if Task.isCancelled { continuation.resume(returning: CancellationError()); return }
                // The covering call may already have ended: then its outcome is the answer.
                if call <= callsFinished { continuation.resume(returning: isNotServed ? nil : lastFailure); return }
                waiters[id] = Waiter(call: call, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endWait(id) }
        }
    }

    /// Starts a call, or owes one after the call now running. The number of the call that covers this request, or nil
    /// when no call will be made.
    private func request() -> Int? {
        guard !isNotServed else { return nil }
        if isFetching {
            rerunOwed = true
            return callsStarted + 1
        }
        isFetching = true
        Task { [weak self] in await self?.run() }
        return callsStarted + 1
    }

    private func run() async {
        repeat {
            rerunOwed = false
            callsStarted += 1
            let call = callsStarted
            var failure: Error?
            do {
                let breakdown = try await fetch()
                deliver(breakdown)
            } catch let e as RPCError where e.code == RPCError.methodNotFound {
                isNotServed = true
                rerunOwed = false
            } catch {
                failure = error
            }
            callsFinished = call
            lastFailure = failure
            finish(through: call, with: failure)
        } while rerunOwed && !isNotServed
        isFetching = false
        // Once the gateway doesn't serve the call, nothing more will run: no waiter is left behind.
        if isNotServed {
            callsFinished = Int.max
            finish(through: Int.max, with: nil)
        }
    }

    /// Ends the wait of everyone waiting for a call up to `call`.
    private func finish(through call: Int, with failure: Error?) {
        let done = waiters.filter { $0.value.call <= call }
        for (id, waiter) in done {
            waiters[id] = nil
            waiter.continuation.resume(returning: failure)
        }
    }

    private func endWait(_ id: Int) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: CancellationError())
    }
}
