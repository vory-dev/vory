import Foundation
import VoryCore

// What a list does with a group chat.

extension Room {
    /// "You: …" or "Hermes: …" from the last message in a room's log.
    static func lastLine(_ room: Room, _ log: [RoomEvent]) -> String? {
        guard let ev = log.last(where: { $0.kind.hasPrefix("message.") }) else { return nil }
        // Plain words for a one-line preview: no markdown marks, no line breaks.
        let text = (ev.payload["text"]?.stringValue ?? ev.payload["content"]?.stringValue ?? "")
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty else { return nil }
        if ev.kind == "message.user" { return "You: \(text)" }
        let who = ev.payload["member_id"]?.stringValue ?? ev.actor.id
        let name = room.members.first { $0.memberId == who || $0.handle == who }?.displayName ?? who
        return "\(name): \(text)"
    }
}

extension ChatListPrefs {
    var archivedRooms: Set<String> { Set(archivedRoomsRaw.split(separator: ",").map(String.init)) }

    func setArchived(_ room: Room, _ on: Bool) {
        var set = archivedRooms
        if on { set.insert(room.roomId) } else { set.remove(room.roomId) }
        archivedRoomsRaw = set.sorted().joined(separator: ",")
    }
}

extension GatewayRuntime {
    func disband(_ room: Room) async throws {
        // Gateways name it differently; try the common ones before giving up.
        var lastError: Error?
        for method in ["groups.disband", "groups.delete", "groups.close"] {
            do { _ = try await rpc(method, ["room_id": .string(room.roomId)]); lastError = nil; break }
            catch { lastError = error }
        }
        if let lastError { throw lastError }
    }
}
