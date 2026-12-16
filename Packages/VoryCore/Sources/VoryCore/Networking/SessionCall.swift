import Foundation

/// One call on a URLSession, with its task made in the same step that takes the session.
///
/// `URLSession.data(for:)` makes the task only once it has left the caller's actor. If the session was invalidated by then,
/// making a task in it raises an exception. `data` and `download` here are plain functions: an actor that takes its session
/// and calls one of them does both without an await, so nothing of its own comes in between. A session invalidated after
/// that ends the call like any other that was cancelled.
final class SessionCall<Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    /// Set once, as the call is made.
    private var task: URLSessionTask?
    private var waiting: CheckedContinuation<Answer, any Error>?
    private var result: Result<Answer, any Error>?

    private init() {}

    /// Starts the call and waits for its answer; asked for once. A caller cancelled meanwhile, or already, ends it.
    func answer() async throws -> Answer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Its session may have ended it before it was started.
                let early = lock.withLock {
                    if result == nil { waiting = continuation }
                    return result
                }
                if let early { continuation.resume(with: early) } else { task?.resume() }
            }
        } onCancel: {
            task?.cancel()
        }
    }

    private func finish(_ answer: Result<Answer, any Error>) {
        let waiter = lock.withLock {
            result = answer
            defer { waiting = nil }
            return waiting
        }
        waiter?.resume(with: answer)
    }
}

extension SessionCall where Answer == (Data, URLResponse) {
    static func data(_ request: URLRequest, on session: URLSession) -> SessionCall {
        let call = SessionCall()
        call.task = session.dataTask(with: request) { data, response, error in
            if error == nil, let response {
                call.finish(.success((data ?? Data(), response)))
            } else {
                call.finish(.failure(error ?? URLError(.unknown)))
            }
        }
        return call
    }
}

extension SessionCall where Answer == (URL, URLResponse) {
    /// The answer's file lies in `folder`, under a name nothing else has, and is the caller's to move or delete. The system
    /// takes its own away as the handler returns.
    static func download(_ request: URLRequest, on session: URLSession, into folder: URL) -> SessionCall {
        let call = SessionCall()
        call.task = session.downloadTask(with: request) { file, response, error in
            call.finish(Result {
                guard error == nil, let file, let response else { throw error ?? URLError(.unknown) }
                let kept = folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file, to: kept)
                return (kept, response)
            })
        }
        return call
    }
}
