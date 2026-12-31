import SwiftUI
import VoryCore

// What a list does with a group chat.

extension Room {
    /// "You: …" or "Hermes: …" from the last message in a room's log.
    static func lastLine(_ room: Room, _ log: [RoomEvent]) -> String? {
        guard let ev = log.last(where: { $0.kind.hasPrefix("message.") }) else { return nil }
        // Plain words for a one-line preview: no markdown marks, no line breaks, no table.
        let text = MarkdownTable.inOneLine((ev.payload["text"]?.stringValue ?? ev.payload["content"]?.stringValue ?? "")
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "\n", with: " "))
        guard !text.isEmpty else { return nil }
        return "\(room.speaker(of: ev)): \(text)"
    }
}

extension Room {
    /// "You", or the member who wrote it.
    func speaker(of ev: RoomEvent) -> String {
        if ev.kind == "message.user" { return "You" }
        let who = ev.payload["member_id"]?.stringValue ?? ev.actor.id
        return members.first { $0.memberId == who || $0.handle == who }?.displayName ?? who
    }

    var memberNames: String { members.compactMap { $0.displayName ?? $0.handle ?? $0.profile }.joined(separator: ", ") }

    /// Where a read of the newest `limit` events begins: a log is given from its oldest event on.
    func since(last limit: Int) -> Int { max(0, (latestSeq ?? 0) - limit) }

    /// The last message among the newest events, by three reads of the log at most. A page can end before the newest event; then the next one
    /// follows, once. Nil: none was found, and what's known stays. It throws where the reading is cut short, so that nobody takes it for read.
    func lastMessage(log: (_ since: Int, _ limit: Int) async throws -> GroupsLogResult) async throws -> RoomEvent? {
        func last(_ page: GroupsLogResult) -> RoomEvent? { page.events.last { $0.kind == "message.user" || $0.kind == "message.member" } }
        var page = try await log(since(last: 40), 40)
        let newest = latestSeq ?? page.latestSeq
        if latestSeq == nil, page.hasMore == true { page = try await log(max(0, newest - 40), 40) }
        if page.hasMore == true, let end = page.cursor ?? page.events.last?.seq {
            let next = try await log(end, 40)
            guard next.hasMore != true else { throw LogCutShort() }
            return last(next) ?? last(page)
        }
        return last(page)
    }
}

/// More came than the pages that are asked for hold.
struct LogCutShort: Error {}

extension ChatListPrefs {
    var archivedRooms: Set<String> { Set(archivedRoomsRaw.split(separator: ",").map(String.init)) }

    func setArchived(_ room: Room, _ on: Bool) {
        var set = archivedRooms
        if on { set.insert(room.roomId) } else { set.remove(room.roomId) }
        archivedRoomsRaw = set.sorted().joined(separator: ",")
    }
}

extension GatewayRuntime {
    func log(of room: Room, since: Int, limit: Int) async throws -> GroupsLogResult {
        try await rpc("groups.log", ["room_id": .string(room.roomId), "since_seq": .number(Double(since)), "limit": .number(Double(limit))], timeout: 10).decode()
    }

    func disband(_ room: Room) async throws {
        // Gateways name it differently; try the common ones before giving up.
        var lastError: Error?
        for method in ["groups.disband", "groups.delete", "groups.close"] {
            do { _ = try await rpc(method, ["room_id": .string(room.roomId)]); lastError = nil; break }
            catch { lastError = error }
        }
        if let lastError { throw lastError }
        BotPins.shared.remove(BotsEntry.group(room).pin, connection.id)
        // Its page can be open beside the Bots list, wherever it was deleted from.
        if DuoState.shared.pathBox(for: .bots).marked(on: connection.id) == BotsEntry.group(room).id { DuoState.shared.pathBox(for: .bots).path = .init() }
    }
}

extension BotsKept {
    /// Reads the last message of a group for its row in the list of bots, unless its newest number is the one the words came with.
    /// One that failed or was cut short leaves everything as it was: it's tried again when the row is next in view.
    func readLast(of room: Room, log: (_ since: Int, _ limit: Int) async throws -> GroupsLogResult) async {
        let was = groupSaid[room.roomId]
        guard was == nil || room.latestSeq == nil || was?.upTo != room.latestSeq else { return }
        do {
            let ev = try await room.lastMessage(log: log)
            // Something was said since, or the row is out of view: it's asked again when the row is next in view.
            guard !Task.isCancelled, groups?.first(where: { $0.roomId == room.roomId })?.latestSeq == room.latestSeq else { return }
            var said = was ?? GroupSaid()
            if let ev {
                let words = BotChats.readable(ev.payload["text"]?.stringValue ?? ev.payload["content"]?.stringValue ?? "")
                said = GroupSaid(words: words.map { "\(room.speaker(of: ev)): \($0)" }, at: Date(timeIntervalSince1970: ev.createdAt), seq: ev.seq, kind: ev.kind)
            }
            said.upTo = room.latestSeq
            take(said, of: room)
        } catch {}
    }
}
