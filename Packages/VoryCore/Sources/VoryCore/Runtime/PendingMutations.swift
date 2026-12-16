import Foundation

/// One edit made on this device whose truth the gateway has not served back yet (#963).
/// The chat list and the project tree paint from these, so an answer taken before the change
/// (a poll that was already on its way when the edit was made, or the one cached answer the
/// gateway's list cache serves such a poll) cannot put a deleted chat back, flip a pin back,
/// or show a chat's old folder.
public struct PendingEdit: Equatable, Sendable {
    /// Where a project move takes the chat: into a project by id, or out of every project.
    public enum Placement: Equatable, Sendable {
        case project(String)
        case unfiled
    }
    /// The chat was deleted here: no answer brings the row back until one leaves it out,
    /// which is the proof the delete went through.
    public var deleted = false
    /// The pin, or the archived flag, the chat must show until an answer agrees. Nil: not pending.
    public var pinned: Bool?
    public var archived: Bool?
    /// The project the chat must be filed under until a tree read agrees. Nil: no move pending.
    public var placement: Placement?
    /// The row's swipe action or menu is still closing (#372): an answer that lands now shows
    /// the chat as it was, so its move plays out after the close, in one animated step.
    public var closing = false
    public var wasPinned: Bool?
    public var wasArchived: Bool?
    /// Nothing left to fence.
    public var isEmpty: Bool { !deleted && pinned == nil && archived == nil && placement == nil && !closing }
}

/// The edits made on this device the gateway has not been heard agreeing to, by chat id (#963).
/// Lives on the connection: a reconnect starts clean, because the list a fresh connection is
/// served is the truth this register defers to anyway. The register only ever holds what is
/// unproven: an answer that agrees clears the entry, so what the person sees is never older
/// than the newest of (the gateway's last answer, their own last tap).
@MainActor
public final class PendingMutations {
    public private(set) var edits: [String: PendingEdit] = [:]

    public init() {}

    /// A delete asked for here: the row stays gone however often a stale answer lists it.
    public func fenceDeletion(_ id: String) { edits[id] = PendingEdit(deleted: true) }

    /// The gateway no longer has the id at all (a patch's 404): the row was stale, fence it
    /// like a delete so it cannot be re-baked either.
    public func fenceLoss(_ id: String) { edits[id] = PendingEdit(deleted: true) }

    /// The gateway refused, or the edit never went: the server's answer wins and the fence goes.
    public func undo(_ id: String) { edits[id] = nil }

    /// The row's swipe action or menu is closing: an answer that lands in the wait shows the
    /// chat as it was, exactly as `heldRows` did before this register replaced it (#372).
    public func beginClose(_ id: String, pinned: Bool?, archived: Bool?) {
        var e = edits[id] ?? PendingEdit()
        e.closing = true
        e.wasPinned = pinned
        e.wasArchived = archived
        edits[id] = e
    }

    /// The optimistic edit is applied now: an answer must show it until one agrees. With no
    /// field to hold (an edit that only renames) nothing is armed.
    public func commit(_ id: String, pinned: Bool?, archived: Bool?) {
        guard pinned != nil || archived != nil else { return }
        var e = edits[id] ?? PendingEdit()
        e.closing = false
        if let pinned { e.pinned = pinned }
        if let archived { e.archived = archived }
        edits[id] = e
    }

    /// The chat's project moved here: the tree must show it until a tree read agrees.
    /// Nil means out of every project.
    public func fenceProject(_ id: String, to projectID: String?) {
        var e = edits[id] ?? PendingEdit()
        e.placement = projectID.map { PendingEdit.Placement.project($0) } ?? .unfiled
        edits[id] = e
    }

    /// The gateway said the move went another way (the chat stayed in its project after a
    /// move out): the server's answer wins for this field.
    public func undoProject(_ id: String) {
        guard var e = edits[id] else { return }
        e.placement = nil
        edits[id] = e.isEmpty ? nil : e
    }

    /// A list answer cleared its pending fields; keep what is still unproven.
    public func listProved(by rows: [StoredSession]) { edits = Self.confirm(edits, by: rows) }

    /// A tree read cleared its pending moves; keep what is still unproven.
    public func treeProved(by membership: [String: String]) { edits = Self.confirm(edits, byMembership: membership) }

    /// The list bake: deleted chats drop, a row whose swipe or menu is still closing shows the
    /// chat as it was, and an applied edit shows as it was made. Pure, so it can be checked
    /// without a gateway or a clock (#963).
    nonisolated public static func overlay(_ edits: [String: PendingEdit], on rows: [StoredSession]) -> [StoredSession] {
        guard !edits.isEmpty else { return rows }
        return rows.compactMap { row in
            guard let e = edits[row.id] else { return row }
            if e.deleted { return nil }
            if e.closing {
                var s = row
                s.pinned = e.wasPinned
                s.archived = e.wasArchived
                return s
            }
            guard e.pinned != nil || e.archived != nil else { return row }
            var s = row
            if let p = e.pinned { s.pinned = p }
            if let a = e.archived { s.archived = a }
            return s
        }
    }

    /// The list bake as proof: a delete an answer left out is proven gone, and a field an answer
    /// agrees to is no longer pending. A row that is closing is not proof yet (its edit is
    /// applied after the close), and an answer that leaves a not-deleted chat out proves
    /// nothing: a Hermes lists archived chats only when asked (#474), so those flags stay
    /// pending until an answer that includes the row agrees.
    nonisolated public static func confirm(_ edits: [String: PendingEdit], by rows: [StoredSession]) -> [String: PendingEdit] {
        guard !edits.isEmpty else { return edits }
        let served = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: PendingEdit] = [:]
        for (id, edit) in edits {
            let row = served[id]
            if edit.deleted {
                if row != nil { out[id] = edit }   // still listed: a stale answer, keep the fence
                continue                           // left out: proven gone, nothing left to hold
            }
            var e = edit
            if !e.closing {
                if e.pinned != nil, row?.pinned == e.pinned { e.pinned = nil }
                if e.archived != nil, row?.archived == e.archived { e.archived = nil }
            }
            if !e.isEmpty { out[id] = e }
        }
        return out
    }

    /// The tree bake: applied moves show, and a deleted chat leaves the tree (#963).
    nonisolated public static func overlay(_ edits: [String: PendingEdit], on membership: [String: String]) -> [String: String] {
        guard !edits.isEmpty else { return membership }
        var m = membership
        for (id, e) in edits {
            if e.deleted { m.removeValue(forKey: id) }
            switch e.placement {
            case .project(let pid): m[id] = pid
            case .unfiled: m.removeValue(forKey: id)
            case nil: break
            }
        }
        return m
    }

    /// A tree read that agrees to a move clears it; one that disagrees keeps the fence. A chat
    /// missing from the tree proves nothing either way about a delete: chats in the gateway's
    /// auto groups and Home bucket are absent there whether moved or not, so deletes are proven
    /// by list answers only.
    nonisolated public static func confirm(_ edits: [String: PendingEdit], byMembership membership: [String: String]) -> [String: PendingEdit] {
        guard !edits.isEmpty else { return edits }
        var out: [String: PendingEdit] = [:]
        for (id, edit) in edits {
            var e = edit
            switch e.placement {
            case .project(let pid) where membership[id] == pid: e.placement = nil
            case .unfiled where membership[id] == nil: e.placement = nil
            default: break
            }
            if !e.isEmpty { out[id] = e }
        }
        return out
    }
}
