import VoryCore

/// Chats the kanban workers wrote (#838): the board runs an agent for every task it dispatches, and each worker's
/// session lands in the list among the person's own chats, so a busy board fills the page with its work. The filter
/// menu's Kanban row opts them out, kept like the other filter selections; the default is shown, so an update never
/// hides chats on its own. What makes a chat one of these is the gateway's own `source`: Hermes writes `kanban` on
/// every worker's row, so nothing here is guessed from a chat's title or id.
enum KanbanChats {
    /// The gateway's `source` for a chat a kanban worker wrote.
    static let source = "kanban"

    /// A chat a kanban worker wrote. Its source alone says so; its id and title aren't read.
    static func isKanban(_ s: StoredSession) -> Bool { s.source == source }

    /// Whether the chat is listed: a kanban chat while the filter shows kanban chats, never while it hides them;
    /// every other chat is listed under either setting.
    static func isListed(_ s: StoredSession, showKanban: Bool) -> Bool { showKanban || !isKanban(s) }
}
