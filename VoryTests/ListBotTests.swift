import Foundation
import Testing

@testable import Vory
@testable import VoryCore

/// The Chats list keeps its own bot: a chat opened with another one selects that bot, and the list stays. The gateway is
/// the demo's, whose first bots are "default", "gizmo" and "quill". Every test has defaults of its own, but the last ones.
@MainActor
@Suite(.serialized) struct ListBotTests {
    private let domain = "dev.vory.tests.listbot." + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: domain)! }
    private func prefs(_ arguments: [String: Any] = [:]) -> ChatListPrefs { ChatListPrefs(defaults: defaults, arguments: arguments) }

    /// A runtime that knows its bots, "default" selected.
    private func withGateway(_ body: @MainActor (GatewayRuntime) async throws -> Void) async throws {
        let suite = "dev.vory.tests.listbot.store." + UUID().uuidString
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: suite)), connections: [])
        let rt = GatewayRuntime(connection: .demo, store: store, transport: .demo(DemoGateway(pace: .quick)))
        await rt.start()
        if !rt.profilesLoaded { await rt.loadProfiles() }
        var failure: Error?
        do {
            try #require(["default", "gizmo", "quill"].allSatisfy { bot in rt.profiles.contains { $0.name == bot } })
            rt.selectedProfile = "default"
            try await body(rt)
        } catch { failure = error }
        await rt.stop()
        UserDefaults.standard.removePersistentDomain(forName: domain)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        if let failure { throw failure }
    }

    // MARK: Which bot

    /// The list went to the bot of the chat that was opened, and to the default bot after it.
    @Test func anotherBotsChatOpenedAndClosedLeavesTheListAlone() async throws {
        try await withGateway { rt in
            let p = prefs()
            p.open(rt.connection.id, selected: rt.selectedProfile)
            p.choose(.one("gizmo"))
            rt.selectedProfile = "quill"          // a chat of quill's opens
            #expect(p.listed(rt) == .one("gizmo"))
            #expect(p.listed(rt).asked == ["gizmo"] && p.listed(rt).cache == "gizmo")
            #expect(ChatListView.searchedBots(p.listed(rt), selected: rt.selectedProfile) == ["gizmo"])
            #expect(!p.listed(rt).shows(chatOf: "quill", needsYou: false))
            rt.selectedProfile = "default"        // and closes
            #expect(p.listed(rt) == .one("gizmo"))
        }
    }

    @Test func atLaunchAListOfOneBotGoesToTheDefaultBotOnceAndEveryBotsStays() {
        let p = prefs(), home = UUID()
        p.open(home, selected: "ada")
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .one("bob"))
        p.choose(.one("ada"))
        p.settle(bots: ["ada", "bob", "cy"], selected: "bob", defaultBot: "bob")   // the bots read again
        #expect(p.bot == .one("ada"))
        p.choose(.all)
        p.open(home, selected: "ada")
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .all)
    }

    /// Chosen before the gateway had named its bots, a tap on Home for one: that's not a launch any more.
    @Test func aBotChosenBeforeTheBotsAreKnownStays() {
        let p = prefs()
        p.open(UUID(), selected: "ada")
        p.choose(.one("cy"))
        p.settle(bots: ["ada", "bob", "cy"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .one("cy"))
    }

    /// The projects can be there before the bots have names. One that's picked then stays, with its bot: the list went to the
    /// default bot and took it away. A project kept from before is no such pick.
    @Test func aProjectChosenBeforeTheBotsAreKnownStays() {
        let home = UUID(), own = ProjectChoice.project(id: "p1", bot: "ada")
        let p = prefs()
        p.open(home, selected: "ada")
        p.project = own
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .one("ada") && p.project == own)
        #expect(defaults.string(forKey: ListChoices.Key.project(home)) == own.kept)
        // The next start.
        let next = prefs()
        next.open(home, selected: "ada")
        #expect(next.project == own)
        next.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(next.bot == .one("bob") && next.project == .any)
    }

    /// Demo mode and back, with a default bot set: the list went to it again, and wrote over the bot and the project that were
    /// chosen.
    @Test func theWayBackFromTheDemoKeepsWhatWasChosen() {
        let p = prefs(), home = UUID(), own = ProjectChoice.project(id: "p1", bot: "ada")
        p.open(home, selected: "ada")
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .one("bob"))
        p.choose(.one("ada"))
        p.project = own
        p.inDemo = true
        p.open(UUID(), selected: "default")
        p.settle(bots: ["default", "gizmo"], selected: "default", defaultBot: "gizmo")
        p.inDemo = false
        p.open(home, selected: "ada")
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
        #expect(p.bot == .one("ada") && p.project == own)
        #expect(defaults.string(forKey: ListChoices.Key.bot(home)) == "ada")
        #expect(defaults.string(forKey: ListChoices.Key.project(home)) == own.kept)
    }

    /// The same on another gateway, and on the way back from that one.
    @Test func anotherGatewayAndTheWayBackKeepWhatWasChosen() {
        let p = prefs(), home = UUID(), work = UUID()
        do {
            // Chosen on both before this start of the app.
            let before = prefs()
            for g in [work, home] {
                before.open(g, selected: "ada")
                before.choose(.one("ada"))
                before.project = .project(id: "p1", bot: "ada")
            }
        }
        func answered() { p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob") }
        p.open(home, selected: "ada")
        answered()
        #expect(p.bot == .one("bob") && p.project == .any)          // the start
        p.choose(.one("ada"))
        p.project = .project(id: "p2", bot: "ada")
        p.open(work, selected: "ada")
        answered()
        #expect(p.bot == .one("ada") && p.project == .project(id: "p1", bot: "ada"))
        p.open(home, selected: "ada")
        answered()
        #expect(p.bot == .one("ada") && p.project == .project(id: "p2", bot: "ada"))
    }

    /// The app starts in the demo, or it's opened before the person's gateway has answered: the one time is still to come.
    @Test func theDemoDoesNotUseUpTheStart() {
        for demoFirst in [true, false] {
            let p = prefs(), home = UUID()
            if !demoFirst { p.open(home, selected: "ada") }
            p.inDemo = true
            p.open(UUID(), selected: "default")
            p.settle(bots: ["default", "gizmo"], selected: "default", defaultBot: nil)
            p.choose(.one("gizmo"))
            p.inDemo = false
            p.open(home, selected: "ada")
            p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: "bob")
            #expect(p.bot == .one("bob"))
        }
    }

    @Test func aBotThatIsGoneTakesItsProjectWithIt() {
        let p = prefs()
        p.open(UUID(), selected: "ada")
        p.settle(bots: ["ada", "bob"], selected: "ada", defaultBot: nil)
        p.project = .project(id: "p1", bot: "ada")
        p.settle(bots: ["bob", "cy"], selected: "bob", defaultBot: nil)
        #expect(p.bot == .all && p.project == .any)
        // An answer that names none says nothing about the bot.
        p.choose(.one("bob"))
        p.settle(bots: [], selected: "bob", defaultBot: nil)
        #expect(p.bot == .one("bob"))
    }

    /// A gateway added just now: nothing is selected until it has named its bots.
    @Test func aNewGatewaysListBeginsWithItsSelectedBot() {
        let p = prefs(), home = UUID()
        p.open(home, selected: nil)
        #expect(p.bot == nil && defaults.string(forKey: ListChoices.Key.bot(home)) == nil)
        p.settle(bots: ["ada", "bob"], selected: "bob", defaultBot: nil)
        #expect(p.bot == .one("bob"))
    }

    // MARK: Per gateway

    /// Both gateways have a bot "ada".
    @Test func eachGatewayKeepsItsOwnBotAndProject() {
        let p = prefs(), home = UUID(), work = UUID()
        p.open(home, selected: "ada")
        p.project = .project(id: "p1", bot: "ada")
        p.open(work, selected: "ada")
        #expect(p.bot == .one("ada") && p.project == .any)
        p.choose(.all)
        p.project = .none
        p.open(home, selected: "bob")
        #expect(p.bot == .one("ada") && p.project == .project(id: "p1", bot: "ada"))
        // The app started again.
        let again = prefs()
        again.open(work, selected: "ada")
        #expect(again.bot == .all && again.project == .none)
    }

    @Test func aRenamedBotTakesTheListAlongOnItsOwnGatewayOnly() {
        let p = prefs(), home = UUID(), work = UUID()
        for g in [work, home] {
            p.open(g, selected: "ada")
            p.project = .project(id: "p1", bot: "ada")
        }
        p.renamed("ada", to: "eve", on: home)          // the one that's open
        #expect(p.bot == .one("eve") && p.project == .project(id: "p1", bot: "eve"))
        p.open(work, selected: "ada")
        #expect(p.bot == .one("ada") && p.project == .project(id: "p1", bot: "ada"))
        p.open(home, selected: "eve")
        p.renamed("ada", to: "zoe", on: work)          // one that isn't
        #expect(p.bot == .one("eve"))
        p.open(work, selected: "zoe")
        #expect(p.bot == .one("zoe") && p.project == .project(id: "p1", bot: "zoe"))
    }

    @Test func anotherBotClearsTheProjectAndTheSameOneDoesNot() {
        let p = prefs()
        p.open(UUID(), selected: "ada")
        p.project = .project(id: "p1", bot: "ada")
        p.choose(.one("ada"))
        #expect(p.project == .project(id: "p1", bot: "ada"))
        p.choose(.one("bob"))
        #expect(p.project == .any)
        p.project = .none
        p.choose(.all)
        #expect(p.project == .none)
    }

    // MARK: The choices

    @Test func clearFiltersLeavesTheBotTheViewAndTheOrder() {
        let p = prefs()
        p.open(UUID(), selected: "ada")
        #expect(!p.filtering)
        p.choices.layout = .byProject
        p.choices.sort = .name
        #expect(!p.filtering)
        p.project = .none
        #expect(p.filtering)
        p.project = .any
        p.choices.scheduled = false
        #expect(p.filtering)
        p.choices.show = .pinned
        p.choices.archived = false
        p.choices.kanban = false
        p.choices.groupChats = true
        p.project = .project(id: "p1", bot: "ada")
        p.clearFilters()
        #expect(!p.filtering && p.project == .any)
        #expect(p.choices.layout == .byProject && p.choices.sort == .name && p.bot == .one("ada"))
        #expect(prefs().choices == p.choices)          // kept
    }

    @Test func inTheDemoNothingOfTheListIsKept() {
        let p = prefs(), home = UUID(), demo = UUID()
        p.open(home, selected: "ada")
        p.choices.show = .needsYou
        p.choices.archived = false
        let before = defaults.persistentDomain(forName: domain) as NSDictionary?
        p.inDemo = true
        // The standard ones: with the person's "Needs you" its list came up nearly empty.
        #expect(p.choices == ListChoices() && !p.filtering)
        p.open(demo, selected: "default")
        #expect(p.choices == ListChoices())
        p.choose(.one("gizmo"))
        p.project = .project(id: "x", bot: "gizmo")
        p.choices.show = .pinned
        p.choices.sort = .name
        p.renamed("gizmo", to: "gadget", on: demo)
        #expect(p.bot == .one("gadget"))
        #expect(defaults.persistentDomain(forName: domain) as NSDictionary? == before)
        p.inDemo = false
        p.open(home, selected: "ada")
        #expect(p.bot == .one("ada") && p.project == .any && p.choices.show == .needsYou && !p.choices.archived && p.choices.sort == .recent)
        #expect(defaults.persistentDomain(forName: domain) as NSDictionary? == before)
    }

    /// "All bots" and a project chosen before the list had its own bot were read again each time the demo opened.
    @Test func theDemoStartsOnItsSelectedBotWhateverWasChosenBefore() {
        defaults.set(true, forKey: ListChoices.OldKey.allBots)
        defaults.set("p1", forKey: ListChoices.OldKey.project)
        defaults.set(true, forKey: ListChoices.OldKey.needsYou)
        let p = prefs()
        p.inDemo = true
        p.open(UUID(), selected: "default")
        #expect(p.bot == .one("default") && p.project == .any)
        // A start with the old names among its arguments counts there too.
        let run = prefs([ListChoices.OldKey.allBots: true, ListChoices.OldKey.needsYou: true])
        run.inDemo = true
        run.open(UUID(), selected: "default")
        #expect(run.bot == .all && run.choices.show == .needsYou)
    }

    /// Started with the old names among the arguments, as the UI tests do: they hold for that run, and nothing is kept.
    @Test func theOldNamesAmongTheArgumentsHoldForOneRun() {
        let home = UUID()
        do {
            let p = prefs()
            p.open(home, selected: "ada")
            p.choices.sort = .model
        }
        defaults.set(true, forKey: ListChoices.OldKey.allBots)
        defaults.set("title", forKey: ListChoices.OldKey.sort)
        let run = prefs([ListChoices.OldKey.allBots: true, ListChoices.OldKey.sort: "title"])
        run.open(home, selected: "ada")
        #expect(run.bot == .all && run.choices.sort == .name)
        run.choose(.one("bob"))
        run.choices.sort = .bot
        let next = prefs()
        next.open(home, selected: "ada")
        #expect(next.bot == .one("ada") && next.choices.sort == .model)
    }

    // MARK: The app's own list

    /// The app's one list on this gateway, as in the demo, so that nothing is kept.
    private func withAppList(_ body: @MainActor (AppModel, GatewayRuntime, ChatListPrefs) async throws -> Void) async throws {
        try await SharedSessionGate.run {
            try await withGateway { rt in
                let p = ChatListPrefs.shared, m = AppModel()
                p.inDemo = false
                p.inDemo = true
                defer { p.inDemo = false }
                p.open(rt.connection.id, selected: "default")
                m.useForTests(rt)
                try await body(m, rt, p)
            }
        }
    }

    /// The list on gizmo and quill selected, as with a chat of quill's open beside it.
    @Test func theFaceInTheBarIsTheListsBotOnChatsAndTheSelectedOneElsewhere() async throws {
        try await withAppList { m, rt, p in
            p.choose(.one("gizmo"))
            rt.selectedProfile = "quill"
            m.selectedTab = .chats
            #expect(m.listChipProfile == "gizmo")
            m.selectedTab = .dashboard
            #expect(m.listChipProfile == "quill")
            m.selectedTab = .chats
            p.choose(.all)
            #expect(m.listChipProfile == "quill")
        }
    }

    @Test func aNewChatIsWithTheBotOfThePageInFront() async throws {
        try await withAppList { m, rt, p in
            p.choose(.one("gizmo"))
            rt.selectedProfile = "quill"
            m.selectedTab = .chats
            #expect(m.newChatBot == "gizmo")
            m.selectedTab = .dashboard
            #expect(m.newChatBot == "quill")
            m.composeProfile = "beacon"
            #expect(m.newChatBot == "quill")
            m.selectedTab = .bots
            #expect(m.newChatBot == "beacon")
            // A chat open on Chats, beside the list.
            m.selectedTab = .chats
            let page = UUID(), chat = ChatSession.draft(runtime: rt, profile: "pixel")
            m.chatAppeared(chat, page: page, tab: .chats)
            #expect(m.newChatBot == "pixel")
            #expect(m.listChipProfile == "gizmo")
        }
    }

    /// From Home the tab changes first, and the list there shows another bot.
    @Test func newChatAndVoiceChatFromHomeAreWithTheBotHomeShows() async throws {
        try await withAppList { m, rt, p in
            p.choose(.one("gizmo"))
            rt.selectedProfile = "quill"
            m.selectedTab = .dashboard
            m.nonDuoStartNewChat()
            #expect(m.selectedTab == .chats && m.newChatRequest?.profile == "quill")
            m.selectedTab = .dashboard
            m.nonDuoStartVoiceChat()
            #expect(m.selectedTab == .chats && m.voiceChatRequest?.profile == "quill")
            m.selectedTab = .dashboard
            m.askForNewChatSheet()
            #expect(m.selectedTab == .chats && m.newChatSheetBot == "quill" && m.takeNewChatSheetRequest())
            // From the list itself, its own bot's.
            m.nonDuoStartNewChat()
            #expect(m.newChatRequest?.profile == "gizmo")
            m.askForNewChatSheet()
            #expect(m.newChatSheetBot == "gizmo")
        }
    }

    /// One chat among them whose bot can't be told: nothing is moved, and it says so.
    @Test func aMoveWithAChatOfUnknownBotMovesNone() async throws {
        try await withAppList { _, rt, p in
            p.choose(.all)
            let (own, before, project) = try await chatToMove(on: rt)
            let rows = [StoredSession(id: own.id, title: own.title, profile: own.bot), StoredSession(id: "x", title: "X")]
            #expect(ProjectMover.bots(rows, runtime: rt) == [.bot(own.bot), .unknown])
            #expect(ProjectMover.open(for: [.unknown], runtime: rt) == [])
            #expect(await ProjectMover.move(rows, to: project, runtime: rt) == RowOwner.NotKnown().errorDescription)
            #expect(try await projectNow(of: own, on: rt) == before)
            // The control: alone it does go.
            #expect(await ProjectMover.move([rows[0]], to: project, runtime: rt) == nil)
            #expect(try await projectNow(of: own, on: rt) == project.id)
        }
    }

    /// The gateway hasn't named its bots, so a chat is read without a name. Then the names come, and the list goes to the
    /// default bot: the row was taken for one of that bot's, and its move sent there.
    @Test func aRowReadBeforeTheBotsHadNamesIsNotTheListsBots() async throws {
        try await withAppList { _, rt, p in
            let (own, before, project) = try await chatToMove(on: rt)
            let named = rt.profiles
            defer { rt.profiles = named }
            rt.profiles = []
            let readFor = p.listed(rt)
            try #require(readFor == .nameless)
            let row = StoredSession(id: own.id, title: own.title)
            rt.profiles = named
            p.choose(.one(own.bot))
            try #require(p.listed(rt) == .one(own.bot))
            #expect(ProjectMover.bots([row], runtime: rt, readFor: readFor) == [.unknown])
            #expect(await ProjectMover.move([row], to: project, runtime: rt, readFor: readFor) == RowOwner.NotKnown().errorDescription)
            #expect(try await projectNow(of: own, on: rt) == before)
        }
    }

    /// A launch before the list's own bot has a kept list: it shows any the gateway has, and a row there that says no bot was
    /// taken for the list's.
    @Test func aRowOfAnyKeptListIsNotTheListsBots() async throws {
        try await withAppList { _, rt, p in
            let (own, before, project) = try await chatToMove(on: rt)
            let kept = UUID()
            SessionCache.save([StoredSession(id: own.id, title: own.title)], connection: kept, profile: nil)
            defer { UserDefaults.standard.removeObject(forKey: SessionCache.key(connection: kept, profile: nil)) }
            p.choose(.one(own.bot))
            try #require(SessionCache.load(connection: kept, profile: own.bot).isEmpty)
            let rows = SessionCache.loadAny(connection: kept)
            try #require(rows.map(\.id) == [own.id])
            #expect(ProjectMover.bots(rows, runtime: rt) == [.unknown])
            #expect(await ProjectMover.move(rows, to: project, runtime: rt) == RowOwner.NotKnown().errorDescription)
            #expect(try await projectNow(of: own, on: rt) == before)
        }
    }

    /// A chat of "default" that can be moved, the project it's in ("" for none), and one it isn't in.
    private func chatToMove(on rt: GatewayRuntime) async throws -> (chat: DemoContent.Chat, before: String, to: Project) {
        let own = try #require(DemoContent.chats.first { $0.bot == "default" && $0.id != DemoContent.botChatID })
        // Whether the gateway has projects, and can move chats, comes with the selected bot's read.
        await rt.projects.refresh()
        let before = try await projectNow(of: own, on: rt)
        return (own, before, try #require(rt.projects.open(for: own.bot)?.first { $0.id != before }))
    }
    /// As the gateway has it.
    private func projectNow(of chat: DemoContent.Chat, on rt: GatewayRuntime) async throws -> String {
        await rt.projects.refreshOneOther(chat.bot)
        try #require(rt.projects.isRead(chat.bot))
        return rt.projects.projectID(forSession: chat.id, of: chat.bot) ?? ""
    }
}

/// The store, for a list whose bot isn't the selected one. It's `ProjectsPerBotTests`' one: "a" (selected) has p1 with c1,
/// "b" has q1 with d1.
@MainActor
@Suite struct ProjectsOfTheListsBotTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway
    typealias PerBot = ProjectsPerBotTests

    @Test func aBotIsReadByItsNameWhicheverIsSelected() async {
        let clock = TestClock(), s = PerBot.store(Fake(), clock)
        await s.refresh()
        #expect(s.scope(of: "b") == nil)
        #expect(s.scope(of: nil)?.projects.map(\.id) == ["p1"])
        await s.refresh(of: "b")
        #expect(s.scope(of: "b")?.projects.map(\.id) == ["q1"] && s.scope(of: "b")?.membership == ["d1": "q1"])
        #expect(s.projects.map(\.id) == ["p1"])
    }

    /// The gateway doesn't say whose projects changed. Only the selected bot's were read again.
    @Test func changedProjectsAreReadAgainForTheListsBotToo() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        await s.refreshOthers(["b"])
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
        fake.trees["b"] = PerBot.tree(["q1": []])
        await clock.advance(20)
        s.requestOthersAgain()
        await clock.settle()
        #expect(s.projectID(forSession: "d1", of: "b") == nil)
        // The list went back to the selected bot: nobody else is asked any more.
        await s.refreshOthers(["a"])
        await clock.advance(20)
        let calls = fake.calls.count
        s.requestOthersAgain()
        await clock.settle()
        #expect(fake.calls.count == calls)
    }

    /// The list's bot was the selected one when the list loaded; then a chat of another bot's was opened.
    @Test func theListsBotIsReadAgainAlsoOnceAnotherIsSelected() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        let calls = fake.calls.count
        await s.refreshOthers(["a"])
        #expect(fake.calls.count == calls)          // read as the selected one already
        await clock.advance(20)
        fake.selected = "b"
        await s.refresh()
        fake.trees["a"] = PerBot.tree(["p1": []])
        s.requestOthersAgain()
        await clock.settle()
        #expect(s.projectID(forSession: "c1", of: "a") == nil)
        #expect(s.projectID(forSession: "d1", of: "b") == "q1")
    }

    /// Projects two bots share an id for: the filter's line, its project and its chats are its own bot's. A bot that isn't
    /// read yet has no project to its name, and "No project" lets its chats through until it is.
    @Test func theFilterGoesByItsOwnBotsProjects() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        fake.lists["b"] = PerBot.list([("p1", "B's p1")])
        fake.trees["b"] = PerBot.tree(["p1": ["d1"]])
        await s.refresh()
        let bs = ProjectChoice.project(id: "p1", bot: "b")
        #expect(ChatProjectGroups.filterLine(bs, projects: s).words == "Chats in one project")
        func lets(_ choice: ProjectChoice, _ id: String, _ bot: String) -> Bool { choice.lets(id, of: bot) { s.projectID(forSession: $0, of: $1) } }
        #expect(lets(.none, "d1", "b") && !lets(.none, "c1", "a"))
        await s.refresh(of: "b")
        #expect(ChatProjectGroups.filterLine(bs, projects: s).words == "B's p1")
        #expect(lets(bs, "d1", "b") && !lets(bs, "c1", "a"))
        #expect(!lets(.none, "d1", "b"))
    }

    /// The Projects page over the list shows the list's bot: why its read failed, and Try Again asks for that bot.
    @Test func whyAReadFailedIsAskedByBot() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        await s.refresh()
        fake.failLists = true
        await s.refresh(of: "b")
        #expect(s.lastError(of: "b") == "down" && !s.isRead("b"))
        #expect(s.lastError == nil && s.lastError(of: "a") == nil)
        fake.failLists = false
        s.requestRefresh(of: "b")
        await clock.advance(3)
        #expect(s.lastError(of: "b") == nil)
        #expect(s.open(for: "b")?.map(\.id) == ["q1"])
    }

    /// A move is fenced by the open chat's revision: not by that of another bot's chat with the same id.
    @Test func anOpenChatIsLookedUpWithItsBot() async throws {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        let theirs = ChatSession(runtime: rt, storedID: "before", title: "Theirs", profile: "b")
        rt.registry.add(theirs)
        // Another bot's alone.
        #expect(rt.chatForStored("before", of: "b") === theirs)
        #expect(rt.chatForStored("before", of: "a") == nil)
        #expect(rt.chatForStored("before", of: nil) === theirs)
        #expect(rt.chatForStored("other", of: "b") == nil)
        // Both open under one id, the other bot's first: its attach brought that id only now.
        let own = ChatSession(runtime: rt, storedID: "shared", title: "Own", profile: "a")
        rt.registry.add(own)
        await theirs.apply(snapshot: ["stored_session_id": "shared"])
        try #require(rt.chats.map(\.storedID) == ["shared", "shared"] && rt.chats.first === theirs)
        #expect(rt.chatForStored("shared", of: "a") === own)
        #expect(rt.chatForStored("shared", of: "b") === theirs)
        #expect(rt.chatForStored("", of: nil) == nil)
    }

    /// The project filled in for a new chat: the one the list is narrowed to only for its own bot, else that bot's active one.
    @Test func newChatWithBeginsInAProjectOfItsOwnBot() async {
        let clock = TestClock(), fake = Fake(), s = PerBot.store(fake, clock)
        // b's active one is the first of its list.
        fake.lists["b"] = PerBot.list([("q2", "B two"), ("q1", "B one")])
        await s.refresh()
        await s.refresh(of: "b")
        #expect(s.scope(of: "a")?.activeID == "p1" && s.scope(of: "b")?.activeID == "q2")
        let narrowed = ProjectChoice.project(id: "q1", bot: "b")
        #expect(ChatListView.sheetProject(for: "b", filter: narrowed, projects: s) == "q1")
        #expect(ChatListView.sheetProject(for: "a", filter: narrowed, projects: s) == "p1")
        #expect(ChatListView.sheetProject(for: "b", filter: .none, projects: s) == "q2")
        #expect(ChatListView.sheetProject(for: "c", filter: narrowed, projects: s) == nil)
    }
}
