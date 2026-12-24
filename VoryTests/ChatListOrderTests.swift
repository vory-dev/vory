import Foundation
import Testing
@testable import VoryCore
@testable import Vory

/// The Chats list's one order: what's drawn, what the Mac's Previous and Next Chat step through, and where the scroll to
/// the top goes.
@Suite struct ChatListOrderTests {
    private func chat(_ id: String, at time: Double = 0, pinned: Bool? = nil, source: String? = nil) -> StoredSession {
        StoredSession(id: id, title: id, source: source, lastActive: time, pinned: pinned)
    }
    private func room(_ id: String, at time: Double = 0) -> Room { Room(roomId: id, name: id, members: [], updatedAt: time) }
    private func group(_ id: String, _ chats: [StoredSession]) -> ChatProjectGroup {
        ChatProjectGroup(id: id, project: Project(id: id, name: id), profile: "default", sessions: chats)
    }
    private func order(_ chats: [StoredSession], scheduled: [StoredSession] = [], open: Bool = false, rooms: [Room] = [], sort: ListSort = .recent,
                       groups: [ChatProjectGroup]? = nil, collapsed: Set<String> = [], inFull: Set<String> = []) -> ChatListOrder {
        ChatListOrder(chats: chats, scheduled: scheduled, scheduledOpen: open, rooms: rooms, sort: sort,
                      groups: groups, collapsed: collapsed, shownInFull: inFull)
    }
    private func ids(_ o: ChatListOrder) -> [String] { o.entries.map(\.id) }

    /// The rows as the list draws them: `list` and `groupedRows` go through `content` in this order.
    private func drawn(_ o: ChatListOrder) -> [String] {
        let runs = o.scheduledOpen ? o.scheduled.map(\.listRowID) : []
        switch o.content {
        case .flat(let rows): return runs + rows.map(\.id)
        case .grouped(let groups, let rooms):
            return runs + groups.flatMap { g in g.folded ? [] : g.visible.map(\.listRowID) } + rooms.map(\.listRowID)
        }
    }

    // MARK: Under projects

    /// The Mac's keys took the group chats in the gateway's order, and the list drew them newest first.
    @Test func groupChatsUnderProjectsAreSteppedThroughNewestFirst() {
        let o = order([], rooms: [room("old", at: 1), room("new", at: 9), room("mid", at: 5)], groups: [group("p", [chat("a")])])
        #expect(ids(o) == ["a", "room:new", "room:mid", "room:old"])
        #expect(ids(o) == drawn(o))
    }

    @Test func aFoldedProjectKeepsItsChatsBack() {
        let groups = [group("p", [chat("a"), chat("b")]), group("q", [chat("c")])]
        #expect(ids(order([], groups: groups)) == ["a", "b", "c"])
        let folded = order([], groups: groups, collapsed: ["p"])
        #expect(ids(folded) == ["c"])
        #expect(ids(folded) == drawn(folded))
    }

    @Test func aLongProjectShowsItsFirstFewUntilShowAll() {
        let few = ChatProjectGroups.previewCount
        let many = (0..<(few + 2)).map { chat("c\($0)") }
        #expect(ids(order([], groups: [group("p", many)])) == many.prefix(few).map(\.id))
        #expect(ids(order([], groups: [group("p", many)], inFull: ["p"])) == many.map(\.id))
        // One more than the few is shown, not hidden behind a button.
        let oneMore = Array(many.dropLast())
        #expect(ids(order([], groups: [group("p", oneMore)])) == oneMore.map(\.id))
    }

    // MARK: The Scheduled section

    @Test func theScheduledChatsComeFirstAndOnlyWhileTheirSectionIsOpen() {
        let runs = [chat("r1", source: "cron"), chat("r2", source: "cron")]
        #expect(ids(order([chat("a")], scheduled: runs, open: true)) == ["r1", "r2", "a"])
        #expect(ids(order([chat("a")], scheduled: runs, open: false)) == ["a"])
        let grouped = order([], scheduled: runs, open: true, rooms: [room("g")], groups: [group("p", [chat("a")])])
        #expect(ids(grouped) == ["r1", "r2", "a", "room:g"])
        #expect(ids(grouped) == drawn(grouped))
    }

    // MARK: One flat list

    @Test func byRecencyTheGroupChatsStandAmongTheChatsUnderThePinnedOnes() {
        let o = order([chat("pin", at: 1, pinned: true), chat("a", at: 9), chat("b", at: 3)], rooms: [room("g", at: 5)])
        #expect(ids(o) == ["pinned:pin", "a", "room:g", "b"])
        #expect(ids(o) == drawn(o))
    }

    @Test func byNameTheGroupChatsStandWhereTheirNamesDo() {
        let o = order([chat("zed", pinned: true), chat("Alpha"), chat("mike")], rooms: [room("nora"), room("Bravo")], sort: .name)
        #expect(ids(o) == ["pinned:zed", "Alpha", "room:Bravo", "mike", "room:nora"])
    }

    @Test func underTheOtherSortsTheChatsKeepTheirOrderAndTheGroupChatsFollow() {
        for sort in [ListSort.bot, .model] {
            let o = order([chat("b", at: 1), chat("a", at: 9)], rooms: [room("old", at: 2), room("new", at: 8)], sort: sort)
            #expect(ids(o) == ["b", "a", "room:new", "room:old"])
        }
    }

    @Test func withNothingToShowThereIsNoRow() {
        #expect(order([]).entries.isEmpty)
        #expect(order([], groups: [group("p", [])]).entries.isEmpty)
    }
}
