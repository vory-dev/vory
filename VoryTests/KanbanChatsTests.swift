import Foundation
import Testing
import VoryCore
@testable import Vory

/// #838: every kanban worker's session lands in the Chats list among the person's own chats, so on a busy board the
/// board's work fills the page. The filter menu's Kanban row opts them out, kept like the other filter selections.
/// What decides one is the gateway's `source` alone, never the chat's title or id (a worker and a person's chat can
/// carry the same words), and shown is the default: an update hides nothing by itself.
struct KanbanChatsTests {
    private func row(_ id: String, source: String?, title: String? = nil, preview: String? = nil) -> StoredSession {
        StoredSession(id: id, title: title, preview: preview, source: source)
    }

    @Test func aKanbanChatIsOneTheGatewayMarksKanban() {
        #expect(KanbanChats.isKanban(row("a", source: "kanban")))
        #expect(!KanbanChats.isKanban(row("b", source: "ios")))
        #expect(!KanbanChats.isKanban(row("c", source: nil)))
        #expect(!KanbanChats.isKanban(row("d", source: "cron")), "a scheduled chat is the other filter's, #673")
        #expect(!KanbanChats.isKanban(row("t_deadbeef", source: "cli", title: "Board sweep", preview: "kanban: reap dead slots")),
                "the source decides, never the title or the id")
    }

    @Test func aKanbanChatIsListedOnlyWhileTheFilterShowsKanban() {
        let kanban = row("k", source: "kanban", title: "Fix the flaky gate")
        let own = row("p", source: "ios")
        let scheduled = row("c", source: "cron")
        #expect(KanbanChats.isListed(kanban, showKanban: true), "shown by default: today's behavior, kept after an update")
        #expect(!KanbanChats.isListed(kanban, showKanban: false))
        #expect(KanbanChats.isListed(own, showKanban: true))
        #expect(KanbanChats.isListed(own, showKanban: false), "the person's own chat never goes out with them")
        #expect(KanbanChats.isListed(scheduled, showKanban: false), "hiding kanban leaves the Scheduled section's rows to #673")
    }

    @Test func kanbanChatsAreAskedForUnlessTheFilterHasThemOut() {
        func excluded(_ q: [URLQueryItem]) -> String? { q.first { $0.name == "exclude_sources" }?.value }
        #expect(excluded(ChatListView.listQuery(limit: 100, showArchived: true)) == "cron",
                "shown by default: the request asks for kanban chats, as it does today")
        #expect(excluded(ChatListView.listQuery(limit: 100, showArchived: true, showKanban: false)) == "cron,kanban")
        #expect(excluded(ChatListView.listQuery(limit: 50, showArchived: false, showKanban: false)) == "cron,kanban",
                "the archived and kanban exclusions ride the same parameter, one comma-separated list")
    }
}
