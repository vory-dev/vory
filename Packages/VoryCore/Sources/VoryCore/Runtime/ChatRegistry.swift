import Foundation

/// The two ids a live chat carries: the stable stored id the user navigates by, and the
/// gateway's runtime id that every inbound event and server request is stamped with.
@MainActor
public protocol ChatIdentity: AnyObject {
    var runtimeID: String { get }
    var storedID: String { get }
    /// The bot it belongs to; nil while that isn't known. Two bots can each have a chat under one stored id.
    var knownBot: String? { get }
}

/// Open chats, looked up by whichever id the caller has.
///
/// Nothing here is keyed by runtime id on purpose. `session.resume` after a reconnect can hand
/// a chat a NEW runtime id, and a dictionary keyed once by the old one silently dropped every
/// `message.delta` for the rest of the session — the app submitted prompts fine, the gateway
/// ran them, and nothing ever rendered. A handful of open chats makes the scan free.
@MainActor
public struct ChatRegistry<Chat: ChatIdentity> {
    public private(set) var all: [Chat] = []

    /// Session-less events must not match a chat whose runtime id is still awaiting attach.
    public func byRuntime(_ id: String) -> Chat? { id.isEmpty ? nil : all.first(where: { $0.runtimeID == id }) }
    /// Nor an empty stored id, a chat's until it has one: a server request is looked up by its session id as a runtime
    /// id, then as a stored one (`answer(serverRequest:)`), so a request with none went to that chat by this lookup.
    public func byStored(_ id: String) -> Chat? { id.isEmpty ? nil : all.first(where: { $0.storedID == id }) }

    /// `bot`'s chat under this stored id, or one that doesn't know its bot yet. Without a name the only one there is: of two bots'
    /// chats it can't be said which is meant (#1065).
    public func byStored(_ id: String, of bot: String?) -> Chat? {
        let those = id.isEmpty ? [] : all.filter { $0.storedID == id }
        guard let bot, !bot.isEmpty else { return those.count == 1 ? those[0] : nil }
        return those.first { $0.knownBot == bot } ?? those.first { $0.knownBot == nil }
    }

    /// Registers a chat, replacing any earlier entry for the same stored id. Not another bot's: that is a chat of its own (#1065).
    public mutating func add(_ chat: Chat) {
        all.removeAll { $0.storedID == chat.storedID && ($0.knownBot == chat.knownBot || $0.knownBot == nil || chat.knownBot == nil) }
        all.append(chat)
    }

    /// Of two chats under one live id only the first hears the gateway: that's this one from now on.
    public mutating func putFirst(_ chat: Chat) { remove(chat); all.insert(chat, at: 0) }

    public mutating func remove(_ chat: Chat) { all.removeAll { $0 === chat } }
}
