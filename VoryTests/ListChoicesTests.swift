import Foundation
import Testing
import VoryCore

@testable import Vory

/// The Chats list's own choices: which bot it shows, whom it asks, whose chat a row is, and how the choices from before
/// are taken over.
@Suite struct ListChoicesTests {
    private func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "dev.vory.tests.list." + UUID().uuidString)) }
    private let home = UUID(), work = UUID()

    // MARK: Which bot

    @Test func theBotIsKeptAsItWasChosen() {
        for bot in [ListBot.all, .one("ada")] { #expect(ListBot(kept: bot.kept) == bot) }
        #expect(ListBot(kept: nil) == nil)
        #expect(ListBot(kept: "") == nil)
    }

    @Test func aListOfOneBotGoesToTheDefaultBotAtLaunch() {
        #expect(ListBot.one("ada").atLaunch(defaultBot: "bob") == .one("bob"))
        #expect(ListBot.one("ada").atLaunch(defaultBot: nil) == .one("ada"))
        #expect(ListBot.all.atLaunch(defaultBot: "bob") == .all)
    }

    @Test func aBotThatIsGoneGivesWay() {
        #expect(ListBot.one("ada").among(["ada", "bob"], defaultBot: "bob") == .one("ada"))
        #expect(ListBot.one("ada").among(["bob", "cy"], defaultBot: "bob") == .one("bob"))
        #expect(ListBot.one("ada").among(["bob", "cy"], defaultBot: nil) == .all)
        #expect(ListBot.one("ada").among(["bob", "cy"], defaultBot: "gone too") == .all)
        #expect(ListBot.one("ada").among([], defaultBot: "bob") == .one("ada"))
        #expect(ListBot.all.among(["bob"], defaultBot: "bob") == .all)
    }

    @Test func aRenamedBotTakesTheListAndItsProjectAlong() {
        #expect(ListBot.one("ada").renamed("ada", to: "eve") == .one("eve"))
        #expect(ListBot.one("bob").renamed("ada", to: "eve") == .one("bob"))
        #expect(ListBot.all.renamed("ada", to: "eve") == .all)
        #expect(ProjectChoice.project(id: "p1", bot: "ada").renamed("ada", to: "eve") == .project(id: "p1", bot: "eve"))
        #expect(ProjectChoice.project(id: "p1", bot: "bob").renamed("ada", to: "eve") == .project(id: "p1", bot: "bob"))
    }

    // MARK: Whom it asks

    @Test func severalBotsAreAskedByNameAndOneGetsTheLongerPage() {
        let every = ListedBots(.all, bots: ["ada", "bob"]), one = ListedBots(.one("bob"), bots: ["ada", "bob"])
        #expect(every == .every(["ada", "bob"]) && every.asked == ["ada", "bob"] && every.page == 50 && every.several)
        #expect(one == .one("bob") && one.asked == ["bob"] && one.page == 100 && !one.several)
        #expect(every.cache == "*" && one.cache == "bob")
    }

    /// Every bot's chats of a gateway without bots was an empty list.
    @Test func aGatewayWithoutBotsIsAskedOnceWithoutAName() {
        for choice in [ListBot.all, .one("ada")] {
            let listed = ListedBots(choice, bots: [])
            #expect(listed == .nameless && listed.asked == [""] && listed.page == 100 && !listed.several)
        }
    }

    @Test func aGatewayWithOneBotShowsThatOneWhateverWasChosen() {
        for choice in [ListBot.all, .one("ada"), .one("gone")] { #expect(ListedBots(choice, bots: ["ada"]) == .one("ada")) }
    }

    @Test func noAnswerYetIsNotTheSameAsNoBots() {
        #expect(ListedBots(.all, bots: nil) == .waiting)
        #expect(ListedBots(.all, bots: nil).asked.isEmpty)
        #expect(ListedBots(.one("ada"), bots: nil).asked == ["ada"])
    }

    @Test func anOpenChatHasItsRowUnderItsOwnBotAndWhereverItNeedsYou() {
        let ada = ListedBots.one("ada")
        #expect(ada.shows(chatOf: "ada", needsYou: false))
        #expect(!ada.shows(chatOf: "bob", needsYou: false))
        #expect(ada.shows(chatOf: "bob", needsYou: true))
        #expect(ListedBots.every(["ada", "bob"]).shows(chatOf: "bob", needsYou: false))
        #expect(ListedBots.nameless.shows(chatOf: "default", needsYou: false))
    }

    /// Another bot's chat that needs you had no face in a list of one bot, and looked like one of its own.
    @Test func aRowSaysItsBotAmongSeveralAndWhereItIsAnotherBots() {
        let ada = ListedBots.one("ada")
        #expect(!ada.namesBot(ofRow: "ada"))
        #expect(ada.namesBot(ofRow: "bob"))
        #expect(ListedBots.every(["ada", "bob"]).namesBot(ofRow: "ada"))
        #expect(ListedBots.waiting.namesBot(ofRow: "ada"))
        // An open chat says "default" there, which is nobody's name.
        #expect(!ListedBots.nameless.namesBot(ofRow: "default"))
    }

    /// The last bot's rows stay until the answer is in. Judged by the bot the list goes to, each got a face, moved over, and went.
    @Test func noRowGetsAFaceWhileTheListGoesToAnotherBot() {
        let ada = RowOwner.bot("ada"), bob = RowOwner.bot("bob"), both = ListedBots.every(["ada", "bob"])
        #expect(!ada.showsFace(always: false, readFor: .one("ada"), now: .one("bob")))
        // Another bot's chat that needs you keeps its face until then, and has none once the list is that bot's.
        #expect(bob.showsFace(always: false, readFor: .one("ada"), now: .one("bob")))
        #expect(!bob.showsFace(always: false, readFor: .one("bob"), now: .one("bob")))
        // From every bot to one, and back.
        #expect(ada.showsFace(always: false, readFor: both, now: .one("ada")))
        #expect(!ada.showsFace(always: false, readFor: .one("ada"), now: both))
        // Rows kept on disk that can be any list's: by whether several are listed.
        #expect(!ada.showsFace(always: false, readFor: nil, now: .one("bob")))
        #expect(ada.showsFace(always: false, readFor: nil, now: .waiting))
    }

    /// The Mac shows a face on every row, on a gateway without named bots too. Only a row whose bot can't be told has none.
    @Test func whereEveryRowShowsAFaceOnlyAnUnknownBotsHasNone() {
        #expect(RowOwner.bot("ada").showsFace(always: true, readFor: .one("ada"), now: .one("ada")))
        #expect(RowOwner.nameless.showsFace(always: true, readFor: .nameless, now: .nameless))
        #expect(!RowOwner.nameless.showsFace(always: false, readFor: .nameless, now: .nameless))
        for always in [true, false] {
            #expect(!RowOwner.unknown.showsFace(always: always, readFor: .every(["ada", "bob"]), now: .every(["ada", "bob"])))
        }
    }

    // MARK: Whose chat a row is

    @Test func aRowWithoutABotIsNeverTheSelectedBots() {
        let lists: [ListedBots] = [.every(["ada", "bob"]), .one("ada"), .waiting, .nameless]
        for now in lists {
            for readFor in lists.map(Optional.some) + [nil] {
                #expect(RowOwner("bob", readFor: readFor, now: now) == .bot("bob"))
                // Read without a name, and the gateway names no bots. Any other way nothing says whose it is.
                let named = readFor != .nameless || now != .nameless
                #expect(RowOwner(nil, readFor: readFor, now: now) == (named ? .unknown : .nameless))
                #expect(RowOwner("", readFor: readFor, now: now) == (named ? .unknown : .nameless))
            }
        }
        // Its face, and the bot it's opened with.
        #expect(RowOwner.bot("ada").bot == "ada")
        #expect(RowOwner.nameless.bot == nil && RowOwner.unknown.bot == nil)
        #expect((try? RowOwner.nameless.name()) == "")
        #expect(throws: RowOwner.NotKnown()) { try RowOwner.unknown.name() }
    }

    /// One bot's list as it was kept: a row without a bot is that bot's, and says so before the list can show another one.
    @Test func aKeptListsRowsGetTheListsBot() {
        let rows = [StoredSession(id: "x"), StoredSession(id: "y", profile: ""), StoredSession(id: "z", profile: "bob")]
        #expect(ListedBots.one("ada").marked(rows).map(\.profile) == ["ada", "ada", "bob"])
        for list in [ListedBots.every(["ada", "bob"]), .waiting, .nameless] {
            #expect(list.marked(rows) == rows)
        }
    }

    /// Whose chats a question is about stays as it was when it opened, whatever is read for the list before it's answered.
    @Test func aQuestionKeepsWhoseChatsItIsAbout() {
        func chosen(_ rows: [StoredSession], _ readFor: ListedBots?) -> ChosenChats {
            ChosenChats(Set(rows.map(\.id)), in: rows, readFor: readFor) { _ in false }
        }
        let every = ListedBots.every(["ada", "bob"])
        let asked = chosen([StoredSession(id: "x"), StoredSession(id: "y", title: "Old", profile: "bob"), StoredSession(id: "z", profile: "bob")], nil)
        // "z" has left the list and "w" came into it. "y" is another bot's now.
        let now = chosen([StoredSession(id: "w"), StoredSession(id: "y", title: "New", profile: "ada"), StoredSession(id: "x")], .nameless)
        let left = asked.still(in: now)
        #expect(left.id == ["y", "x"] && left.chats.first?.title == "New")
        #expect(left.owned(now: every).map { $0.owner } == [.bot("bob"), .unknown])
        #expect(left.owned(now: .nameless).map { $0.owner } == [.bot("bob"), .unknown])
        // Read without a name: sent without one, until the gateway names its bots.
        let nameless = chosen([StoredSession(id: "x")], .nameless)
        #expect(nameless.owned(now: .nameless).map { $0.owner } == [.nameless])
        #expect(nameless.owned(now: every).map { $0.owner } == [.unknown])
    }

    @Test func aNewChatIsWithTheBotInFrontThenTheListsThenTheSelectedOne() {
        #expect(NewChatBot.bot(inFront: "bob", list: .one("ada"), selected: "cy") == "bob")
        #expect(NewChatBot.bot(inFront: nil, list: .one("ada"), selected: "cy") == "ada")
        #expect(NewChatBot.bot(inFront: nil, list: .all, selected: "cy") == "cy")
        // Another tab, Home for one: the list isn't on show and has no say.
        #expect(NewChatBot.bot(inFront: nil, list: nil, selected: "cy") == "cy")
    }

    // MARK: The project

    @Test func theProjectIsKeptWithItsBot() {
        for choice in [ProjectChoice.any, .none, .project(id: "p1", bot: "ada"), .project(id: "p1", bot: "")] {
            #expect(ProjectChoice(kept: choice.kept) == choice)
        }
        // A project with no bot told isn't one to narrow by.
        #expect(ProjectChoice(kept: "p1") == .any)
    }

    @Test func eachChatIsAskedOfItsOwnBotsGrouping() {
        let grouping = ["ada": ["c1": "p1"], "bob": ["d1": "p1", "shared": "q1"]]
        func shown(_ choice: ProjectChoice) -> [String] {
            [("c1", "ada"), ("c2", "ada"), ("shared", "ada"), ("d1", "bob"), ("shared", "bob")]
                .filter { choice.lets($0.0, of: $0.1) { grouping[$1]?[$0] } }.map { "\($0.1) \($0.0)" }
        }
        #expect(shown(.any).count == 5)
        #expect(shown(.project(id: "p1", bot: "ada")) == ["ada c1"])
        #expect(shown(.project(id: "p1", bot: "bob")) == ["bob d1"])
        // No chat that's in another bot's project: only the selected bot's grouping was looked at.
        #expect(shown(.none) == ["ada c2", "ada shared"])
    }

    @Test func anotherBotClearsAProjectAndNotNoProject() {
        #expect(ProjectChoice.project(id: "p1", bot: "ada").afterChoosingAnotherBot() == .any)
        #expect(ProjectChoice.none.afterChoosingAnotherBot() == .none)
    }

    // MARK: Taken over

    @Test func theStandardChoicesAreTheOnesFromBefore() throws {
        let c = ListChoices(try defaults())
        #expect(c == ListChoices())
        #expect(c.show == .all)
        #expect(c.layout == .chats)
        #expect(c.sort == .recent)
        #expect(c.archived)
        #expect(c.kanban)
        #expect(c.scheduled)
        #expect(!c.groupChats)
    }

    /// All eight mixes: the one choice holds every chat that the switches let through together.
    @Test func theThreeSwitchesBecomeOneAndNoChatIsLost() {
        for mix in 0 ..< 8 {
            let pinned = mix & 1 != 0, needsYou = mix & 2 != 0, working = mix & 4 != 0
            let show = ListShow.takenOver(pinned: pinned, needsYou: needsYou, working: working)
            #expect((show == .all) == (mix == 0))
            for chat in 0 ..< 8 {
                let isPinned = chat & 1 != 0, needs = chat & 2 != 0, works = chat & 4 != 0
                let was = (!pinned || isPinned) && (!needsYou || needs) && (!working || works)
                let now = switch show { case .all: true; case .needsYou: needs; case .working: works; case .pinned: isPinned }
                #expect(!was || now, "mix \(mix), chat \(chat)")
            }
        }
    }

    @Test func everyOldOrderStays() {
        #expect(ListSort.takenOver("recent") == .recent)
        #expect(ListSort.takenOver("title") == .name)
        #expect(ListSort.takenOver("bot") == .bot)
        #expect(ListSort.takenOver("model") == .model)
        #expect(ListSort.takenOver("") == .recent)
        #expect(ListSort.takenOver("something else") == .recent)
    }

    @Test func whatWasChosenIsReadOnceAndTheOldNamesAreNeverWritten() throws {
        let d = try defaults()
        let old: [String: Any] = [ListChoices.OldKey.needsYou: true, ListChoices.OldKey.archived: false, ListChoices.OldKey.kanban: false,
                                  ListChoices.OldKey.groupChats: true, ListChoices.OldKey.sort: "title", ListChoices.OldKey.byProject: true,
                                  ListChoices.OldKey.allBots: true]
        for (k, v) in old { d.set(v, forKey: k) }
        var c = ListChoices(d)
        #expect(c.show == .needsYou && c.layout == .byProject && c.sort == .name)
        #expect(!c.archived && !c.kanban && c.scheduled && c.groupChats)
        c.show = .all; c.archived = true; c.layout = .chats; c.sort = .recent; c.groupChats = false
        c.keep(in: d)
        #expect(ListChoices(d) == c)                  // not the old ones again
        for (k, v) in old { #expect(d.object(forKey: k) as? NSObject == v as? NSObject, "\(k) was written") }
        for k in ListChoices.OldKey.all where old[k] == nil { #expect(d.object(forKey: k) == nil, "\(k) was written") }
    }

    /// The second gateway is opened later, after the first one's choice was changed.
    @Test func eachGatewayTakesTheOldBotOverWhenItIsFirstOpened() throws {
        let d = try defaults()
        d.set(false, forKey: ListChoices.OldKey.allBots)
        #expect(ListChoices.ofGateway(home, selected: "ada", in: d)?.bot == .one("ada"))
        d.set(ListBot.all.kept, forKey: ListChoices.Key.bot(home))
        // A bot of the same name there, and a choice of its own.
        #expect(ListChoices.ofGateway(work, selected: "ada", in: d)?.bot == .one("ada"))
        #expect(ListChoices.ofGateway(home, selected: "bob", in: d)?.bot == .all)
        // Kept from then on, whichever bot is selected.
        #expect(ListChoices.ofGateway(work, selected: "bob", in: d)?.bot == .one("ada"))
    }

    @Test func allBotsStaysAllBots() throws {
        let d = try defaults()
        d.set(true, forKey: ListChoices.OldKey.allBots)
        #expect(ListChoices.ofGateway(home, selected: "ada", in: d)?.bot == .all)
        #expect(ListChoices.ofGateway(work, selected: nil, in: d)?.bot == .all)
    }

    @Test func nothingIsKeptBeforeABotIsSelected() throws {
        let d = try defaults()
        #expect(ListChoices.ofGateway(home, selected: nil, in: d) == nil)
        #expect(d.string(forKey: ListChoices.Key.bot(home)) == nil)
        #expect(ListChoices.ofGateway(home, selected: "ada", in: d)?.bot == .one("ada"))
    }

    @Test func aProjectIsTakenOverOnlyWhereItsBotIsCertain() throws {
        let d = try defaults()
        d.set("p1", forKey: ListChoices.OldKey.project)
        #expect(ListChoices.ofGateway(home, selected: "ada", in: d)?.project == .project(id: "p1", bot: "ada"))
        // It was one gateway's project: the second one opened doesn't take it for its own.
        #expect(ListChoices.ofGateway(work, selected: "ada", in: d)?.project == .any)
        #expect(ProjectChoice.takenOver("p1", list: .all, selected: "ada", firstGateway: true) == .any)
        #expect(ProjectChoice.takenOver("p1", list: .one("bob"), selected: "ada", firstGateway: true) == .any)
        #expect(ProjectChoice.takenOver("__none__", list: .all, selected: "ada", firstGateway: false) == .none)
    }
}
