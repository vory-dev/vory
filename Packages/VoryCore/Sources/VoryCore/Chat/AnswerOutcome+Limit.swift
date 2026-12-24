import Foundation

extension ChatSession.AnswerOutcome {
    /// What came of an answer to a card, or `unknown` once it has taken longer than `limit`, for whoever can't wait as long
    /// as a call may take (Siri, the Watch). The answer goes on by itself then, and the chat shows what came of it.
    @MainActor
    public static func within(_ limit: Duration, of answer: @escaping @MainActor () async -> ChatSession.AnswerOutcome) async -> ChatSession.AnswerOutcome {
        let (ends, end) = AsyncStream.makeStream(of: ChatSession.AnswerOutcome.self)
        Task { end.yield(await answer()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.yield(.unknown)
        }
        defer { timer.cancel() }
        // The first of the two.
        for await outcome in ends { return outcome }
        return .unknown
    }

    /// The same for an answer that goes over `runtime`'s connection. Without one, an answer to the bot's own request is refused at
    /// once, and any other can still go long after `limit` (`ChatSession.respond`). So while it's down the answer waits here, inside
    /// the same `limit`. One that hasn't set out by then doesn't later: `notTaken`.
    @MainActor
    public static func within(_ limit: Duration, on runtime: GatewayRuntime,
                              of answer: @escaping @MainActor () async -> ChatSession.AnswerOutcome) async -> ChatSession.AnswerOutcome {
        let way = Way()
        let end = await within(limit) {
            while !runtime.socketState.isOpen, !way.over { try? await Task.sleep(for: .milliseconds(100)) }
            guard !way.over else { return .notTaken }
            way.taken = true
            return await answer()
        }
        way.over = true
        return way.taken ? end : .notTaken
    }
    /// Whether the answer is on its way, and whether its time is over.
    @MainActor private final class Way { var taken = false, over = false }
}
