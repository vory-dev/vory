import Foundation
import VoryCore

extension Room {
    /// A group chat's row in the list, the same under projects as among the chats.
    var listRowID: String { "room:" + roomId }
}

/// What the Chats list shows, top to bottom, worked out in one place without a view: the drawing, the Mac's
/// Previous and Next Chat, and the scroll to the top all read this, so none of them can disagree about the order.
struct ChatListOrder {
    /// A row that opens something: a chat, or a group chat when the filter lets them in.
    enum Entry: Identifiable {
        case session(StoredSession), room(Room)
        var id: String { switch self { case .session(let s): return s.listRowID; case .room(let r): return r.listRowID } }
        var pinned: Bool { if case .session(let s) = self { return s.pinned ?? false }; return false }
        var date: Double { switch self { case .session(let s): return s.lastActive ?? 0; case .room(let r): return r.updatedAt } }
    }

    /// One project's part of the list: whether it's folded, and the chats drawn under its header.
    struct Group: Identifiable {
        var project: ChatProjectGroup
        var folded: Bool
        /// None while it's folded; else its first few, or all of them once "Show all" was chosen.
        var visible: [StoredSession]
        var id: String { project.id }
    }

    /// What stands under the Scheduled section.
    enum Content {
        case flat([Entry])
        /// The projects, then the group chats, newest first.
        case grouped([Group], rooms: [Room])
    }

    /// The Scheduled section's chats, whether it's open or not.
    var scheduled: [StoredSession]
    var scheduledOpen: Bool
    var content: Content

    /// `chats` and `scheduled` arrive filtered and sorted, and keep that order. `rooms`: the group chats to show, in any
    /// order. `groups`: the chats by project, or nil for one flat list.
    init(chats: [StoredSession], scheduled: [StoredSession], scheduledOpen: Bool, rooms: [Room], sort: ListSort,
         groups: [ChatProjectGroup]? = nil, collapsed: Set<String> = [], shownInFull: Set<String> = []) {
        self.scheduled = scheduled
        self.scheduledOpen = scheduledOpen
        if let groups {
            content = .grouped(groups.map { g in
                let folded = collapsed.contains(g.id)
                return Group(project: g, folded: folded, visible: folded ? [] : Self.shown(g, inFull: shownInFull.contains(g.id)))
            }, rooms: rooms.sorted { $0.updatedAt > $1.updatedAt })
        } else {
            content = .flat(Self.merge(chats, rooms, sort: sort))
        }
    }

    /// Every row that opens something, top to bottom as drawn: the scheduled chats while their section is open (#673),
    /// then the chats, without those a folded project or "Show all" keeps back.
    var entries: [Entry] {
        let runs = scheduledOpen ? scheduled.map(Entry.session) : []
        switch content {
        case .flat(let rows): return runs + rows
        case .grouped(let groups, let rooms): return runs + groups.flatMap { $0.visible.map(Entry.session) } + rooms.map(Entry.room)
        }
    }

    /// The first few chats of a project, or all of them once "Show all" was chosen. One more than the few is shown
    /// rather than hidden behind a button of the same height.
    static func shown(_ g: ChatProjectGroup, inFull: Bool) -> [StoredSession] {
        inFull || g.sessions.count <= ChatProjectGroups.previewCount + 1 ? g.sessions : Array(g.sessions.prefix(ChatProjectGroups.previewCount))
    }

    /// The chats in the order they came in; group chats join them by recency under the Recent order, by name under
    /// Name, and after them otherwise. (This used to re-sort everything by date, which undid the Name / Bot / Model
    /// orders.)
    static func merge(_ sessions: [StoredSession], _ rooms: [Room], sort: ListSort = .recent) -> [Entry] {
        let chats = sessions.map(Entry.session)
        guard !rooms.isEmpty else { return chats }
        switch sort {
        case .recent:
            return (chats + rooms.map(Entry.room)).sorted { ($0.pinned ? 1 : 0, $0.date) > ($1.pinned ? 1 : 0, $1.date) }
        case .name:
            let byName = rooms.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map(Entry.room)
            var out: [Entry] = [], r = byName.makeIterator(), next = r.next()
            for c in chats {
                if case .session(let s) = c {
                    while let n = next, case .room(let room) = n, !(s.pinned ?? false),
                          room.name.localizedCaseInsensitiveCompare(s.displayTitle) == .orderedAscending { out.append(n); next = r.next() }
                }
                out.append(c)
            }
            while let n = next { out.append(n); next = r.next() }
            return out
        case .bot, .model:
            return chats + rooms.sorted { $0.updatedAt > $1.updatedAt }.map(Entry.room)
        }
    }
}
