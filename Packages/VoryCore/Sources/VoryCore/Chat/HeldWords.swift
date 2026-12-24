import Foundation
import os

/// The background time of a message from outside its chat's page: a reply to a notification, a question to Siri, the Watch's
/// (#988). Set where the system says it's up, whatever the main thread is doing: a message that hasn't set out by then doesn't.
public final class SendTime: Sendable {
    /// Whether the words are for the chat's reply bar when they don't go. The Watch says so itself, and the person tries again there.
    public let keepsWords: Bool
    private let up = OSAllocatedUnfairLock(initialState: false)
    public init(keepsWords: Bool = true) { self.keepsWords = keepsWords }
    public var isUp: Bool { up.withLock { $0 } }
    public func ends() { up.withLock { $0 = true } }
}

/// The words of messages that wait for their chat to be attached, on this device until the message sets out, is given back or
/// waits in the queue like any other (#988). What's here when the app starts never went: it's for the chat's draft.
@MainActor
public enum HeldWords {
    /// Each with its `id`, its `chat` and its `words`, the oldest first.
    public private(set) static var all: [[String: String]] {
        get { UserDefaults.standard.array(forKey: "composerHeld") as? [[String: String]] ?? [] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: "composerHeld") }
    }

    static func keep(_ words: String, of message: UUID, in chat: String) {
        guard !words.isEmpty, !chat.isEmpty else { return drop(message.uuidString) }
        let entry = ["id": message.uuidString, "chat": chat, "words": words]
        if let i = all.firstIndex(where: { $0["id"] == entry["id"] }) { all[i] = entry } else { all.append(entry) }
    }

    public static func drop(_ id: String) {
        if all.contains(where: { $0["id"] == id }) { all.removeAll { $0["id"] == id } }
    }
}
