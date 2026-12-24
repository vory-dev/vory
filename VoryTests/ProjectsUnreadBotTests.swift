import Foundation
import Testing

@testable import Vory
@testable import VoryCore

/// The Chats list while a bot's projects aren't known yet: it stays under projects, with that bot's chats at the end, and
/// a list narrowed to a project isn't said to be in none. The store is `ProjectsPerBotTests`' one: "a" (selected) has p1
/// with c1, "b" has q1 with d1, "c" has none.
@MainActor
@Suite struct ProjectsUnreadBotTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests

    private func chat(_ id: String, _ bot: String) -> StoredSession { StoredSession(id: id, title: id, profile: bot) }

    private func isGrouped(_ s: ProjectsStore, byProject: Bool = true, filter: ProjectChoice = .any, search: String = "") -> Bool {
        ChatProjectGroups.isGrouped(byProject: byProject, filter: filter, search: search, projects: s)
    }

    /// As the list makes them, with every bot listed or the selected one alone.
    private func groups(_ chats: [StoredSession], _ s: ProjectsStore, selected: String?, allBots: Bool = true) -> [ChatProjectGroup] {
        ChatProjectGroups.make(chats, own: s.projects, membership: s.membership, selected: selected,
                               others: allBots ? s.others : [:])
    }

    /// The other bots' projects went each time a bot was selected that hadn't been read.
    @Test func theListStaysUnderProjectsWhenAnUnreadBotIsSelected() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        #expect(!isGrouped(s))                        // nothing known yet
        await s.refresh()
        #expect(isGrouped(s))
        fake.selected = "b"
        #expect(s.open(for: nil) == nil)
        #expect(isGrouped(s))
        #expect(!isGrouped(s, byProject: false))
        #expect(!isGrouped(s, filter: .project(id: "p1", bot: "a")))
        #expect(!isGrouped(s, filter: .none))
        #expect(!isGrouped(s, search: "disk"))
    }

    /// The other bot's project stays where it is, and the top of the list with it.
    @Test func theChatsOfAnUnreadBotStandAtTheEndUntilItIsRead() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        let chats = [chat("d1", "b"), chat("c1", "a"), chat("d2", "b"), chat("c9", "a")]
        await s.refresh()
        fake.selected = "b"
        let before = groups(chats, s, selected: "b")
        #expect(before.map(\.id) == ["a|p1", ChatProjectGroups.noneID])
        #expect(before[0].sessions.map(\.id) == ["c1"])
        #expect(before[1].sessions.map(\.id) == ["d1", "d2", "c9"])
        await s.refresh()
        let after = groups(chats, s, selected: "b")
        #expect(after.map(\.id) == ["b|q1", "a|p1", ChatProjectGroups.noneID])
        #expect(after[2].sessions.map(\.id) == ["d2", "c9"])
    }

    /// One bot's list: its chats alone, and nothing of the bot that was selected before.
    @Test func oneBotsListHoldsItsChatsTogetherUntilItIsRead() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        fake.selected = "b"
        let unread = groups([chat("d1", "b"), chat("d2", "b")], s, selected: "b", allBots: false)
        #expect(unread.map(\.id) == [ChatProjectGroups.noneID])
        #expect(unread[0].sessions.map(\.id) == ["d1", "d2"])
    }

    /// "Chats in no project" stood over a list narrowed to a project that wasn't known. It's named whichever bot is selected:
    /// the list stays on its own.
    @Test func aProjectThatIsNotKnownIsNotNoProject() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        let one = ProjectChoice.project(id: "p1", bot: "a")
        #expect(ChatProjectGroups.filterLine(one, projects: s).words == "Chats in one project")
        #expect(ChatProjectGroups.filterLine(one, projects: s).project == nil)
        await s.refresh()
        #expect(ChatProjectGroups.filterLine(one, projects: s).words == "A one")
        #expect(ChatProjectGroups.filterLine(one, projects: s).project?.id == "p1")
        fake.selected = "b"
        #expect(ChatProjectGroups.filterLine(one, projects: s).words == "A one")
        #expect(ChatProjectGroups.filterLine(.none, projects: s).words == "Chats in no project")
    }

    /// On a gateway that names no bots the chats still say "default", and they're filed all the same.
    @Test func withoutNamesTheChatsAreFiledToo() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        fake.selected = nil
        fake.lists[""] = PerBot.list([("n1", "No name")])
        fake.trees[""] = PerBot.tree(["n1": ["x1"]])
        await s.refresh()
        s.keepOnly([])
        let filed = groups([chat("x1", "default"), chat("x2", "default")], s, selected: nil)
        #expect(filed.map(\.id) == ["|n1", ChatProjectGroups.noneID])
        #expect(filed[1].sessions.map(\.id) == ["x2"])
    }
}
