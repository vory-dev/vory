import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// What the chat list is asked to open from outside: taken when the list is there, once, and again when asked for again.
@MainActor @Suite struct WaitingRouteTests {
    private let chat = "20261014_093500_sprout", other = "20261012_190000_pixel1"
    private func model(asking id: String) -> AppModel {
        let m = AppModel()
        m.openStoredChat(id: id, profile: nil)
        return m
    }
    /// The list's path, as its page hands it over.
    private func path(of m: AppModel) -> Binding<NavigationPath> { Binding(get: { m.chatPath }, set: { m.chatPath = $0 }) }
    /// What the list does with a chat it takes: opens it over what is there or in its place.
    private func open(_ id: String, in m: AppModel, inPlace: Bool = false) -> Bool {
        guard let r = m.takeRoute(gatewayUp: true) else { return false }
        m.openInChats(ChatRoute(storedID: r.storedSessionID, profile: r.profile), path: path(of: m), beside: inPlace, coming: .stored(r.storedSessionID))
        return r.storedSessionID == id
    }
    /// A chat opened from its row: the row's route has the chat's title and bot.
    private func row(_ id: String) -> ChatRoute { ChatRoute(storedID: id, title: "Soil", profile: "default") }
    private func someChat(_ id: String? = nil) throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        return ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: id, title: nil)
    }

    @Test func aListMadeAfterTheRequestTakesItAndOneMadeAnewFindsNothing() {
        let m = model(asking: chat)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
        #expect(m.pendingRoute == nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
    }

    @Test func aRequestWaitsForAGateway() {
        let m = model(asking: chat)
        #expect(m.takeRoute(gatewayUp: false) == nil)
        #expect(m.pendingRoute?.storedSessionID == chat)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
    }

    @Test func theChatOnScreenIsNotOpenedOverItself() throws {
        let m = model(asking: chat), shown = try someChat(chat)
        m.chatPath.append(row(chat))
        m.chatAppeared(shown, page: UUID(), chatsRoute: row(chat))
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(m.pendingRoute == nil)
        m.openStoredChat(id: other, profile: nil)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == other)
    }

    /// The reopening at launch names the chat's title, bot and gateway; a link has only its id. One chat all the same.
    @Test func theSameChatAskedForInTwoFormsIsOpenedOnce() {
        let m = AppModel()
        m.pendingRoute = PendingRoute(connectionID: UUID(), storedSessionID: chat, profile: "default", title: "Soil")
        #expect(open(chat, in: m))
        m.pendingRoute = PendingRoute(storedSessionID: chat)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(m.pendingRoute == nil)
        m.pendingRoute = PendingRoute(storedSessionID: other)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == other)
    }

    /// #448, and the same after a chat that couldn't be opened: once nothing is open, the same one opens again.
    @Test func theSameChatOpensAgainOnceThePathIsEmpty() {
        let m = model(asking: chat)
        #expect(open(chat, in: m))
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
    }

    /// A group chat's page never says it's on screen, so Back to one from a chat that couldn't be opened has to be enough.
    @Test func theSameChatOpensAgainAfterBackToAGroupChat() {
        let m = model(asking: chat)
        m.chatPath.append("a group chat")
        #expect(open(chat, in: m))
        #expect(m.chatPath.count == 2)
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(m.chatPath.count == 1)
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
    }

    /// Beside the list there is no Back: another row takes the place of the chat that couldn't be opened.
    @Test func theSameChatOpensAgainAfterAnotherTookItsPlace() {
        let m = model(asking: chat)
        #expect(open(chat, in: m, inPlace: true))
        m.chatPath = NavigationPath(["a group chat"])
        #expect(!m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m, inPlace: true))
    }

    /// The chat that takes the place of two is on its way all the same, and a stack that writes the same path back changes nothing.
    @Test func aChatInPlaceOfTwoIsStillComing() {
        let m = model(asking: chat)
        m.chatPath = NavigationPath([other, "a group chat"])
        #expect(open(chat, in: m, inPlace: true))
        #expect(m.chatIsComing)
        m.chatPath = NavigationPath([ChatRoute(storedID: chat)])
        #expect(m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(!open(chat, in: m, inPlace: true))
    }

    /// The reopening at launch steps aside while `chatIsComing`: from Siri's word until the new chat is on screen.
    @Test func aNewChatIsTakenOnceAndComingUntilItIsOnScreen() throws {
        let m = AppModel()
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        #expect(!m.chatIsComing)
        m.requestNewChat(profile: nil)
        #expect(m.selectedTab == .chats)
        #expect(m.chatIsComing)
        #expect(m.takeNewChat(gatewayUp: false) == nil)
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        #expect(m.newChatAsk == nil)
        m.chatPath.append("a new chat")
        m.comingChat = .new
        #expect(m.chatIsComing)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        m.chatAppeared(try someChat(), page: UUID(), chatsRoute: ChatRoute())
        #expect(!m.chatIsComing)
    }

    @Test func aNewChatThatNeverCameEndsWithBack() {
        let m = AppModel()
        m.requestNewChat(profile: nil)
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        m.chatPath.append("a new chat")
        m.comingChat = .new
        #expect(m.chatIsComing)
        m.chatPath.removeLast()
        #expect(!m.chatIsComing)
    }

    @Test func voiceModeIsTakenOnceAndKeptForItsChat() {
        let m = AppModel()
        m.requestVoiceMode()
        #expect(m.takeNewChat(gatewayUp: true) != nil)
        #expect(m.voiceModeWanted)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }

    @Test func aNewChatNobodyTookInTimeNeverStarts() throws {
        let m = AppModel()
        m.requestVoiceMode()
        let ask = try #require(m.newChatAsk)
        #expect(m.takeNewChat(gatewayUp: true, now: ask.at.addingTimeInterval(20)) == nil)
        #expect(!m.chatIsComing && !m.voiceModeRequested)
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }

    @Test func aNewChatIsDroppedWithAnotherPageInFront() {
        let m = AppModel()
        m.requestVoiceMode()
        m.selectedTab = .dashboard
        #expect(m.takeNewChat(gatewayUp: true) == nil)
        #expect(!m.chatIsComing && !m.voiceModeRequested)
        m.selectedTab = .chats
        #expect(m.takeNewChat(gatewayUp: true) == nil)
    }

    /// The page open on a chat it couldn't open: the same link reaches the list again, which has that page try again.
    @Test func aChatThatCouldNotBeOpenedIsTriedAgainByItsPage() {
        for beside in [false, true] {
            let m = model(asking: chat), asked = ChatRoute(storedID: chat)
            #expect(open(chat, in: m, inPlace: beside))
            m.openStoredChat(id: chat, profile: nil)
            #expect(m.takeRoute(gatewayUp: true) == nil, "still opening")
            #expect(!m.openAgain(asked))
            for time in 1...2 {
                m.chatFailed(asked, inChats: true)
                // Another chat shown on Home's stack meanwhile changes nothing here.
                if time == 2, let another = try? someChat(other) { m.chatAppeared(another, page: UUID()) }
                m.openStoredChat(id: chat, profile: nil)
                #expect(open(chat, in: m, inPlace: beside))
                #expect(m.openTries[chat] == time)
                #expect(m.chatPath.count == 1)
                // Trying now: asked for once more meanwhile, it isn't started over.
                m.openStoredChat(id: chat, profile: nil)
                #expect(m.takeRoute(gatewayUp: true) == nil)
                #expect(!m.openAgain(asked))
            }
        }
    }

    /// A chat that couldn't be opened isn't on its way. Two of them, one over the other, and a swipe back called off: the one
    /// below tried again as it came into view, and is the last heard of.
    @Test func aChatThatCouldNotBeOpenedIsNotOnItsWay() {
        let m = AppModel()
        m.chatPath.append(row(other))
        m.chatFailed(row(other), inChats: true)
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
        #expect(m.chatIsComing)
        m.chatFailed(row(other), inChats: true)
        #expect(m.chatIsComing, "the other one failed")
        m.chatFailed(ChatRoute(storedID: chat), inChats: true)
        #expect(!m.chatIsComing)
        m.chatFailed(row(other), inChats: true)
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat)
    }

    /// A window that holds its own path, as on the Mac.
    @MainActor private final class AWindow { var path = NavigationPath() }
    /// Closed and opened again with the same words, from its row, by the list, or in a window of its own (the Mac): that the page
    /// before it failed says nothing about this one, which isn't started over while it opens.
    @Test func aFailedChatOpenedAnewIsNotStartedOver() throws {
        for way in ["row", "list", "window"] {
            for attached in [false, true] {
                let m = AppModel(), shown = try someChat(chat)
                let window = AWindow()
                func opens() {
                    switch way {
                    case "row": m.chatPath.append(row(chat))
                    case "list": m.openInChats(row(chat), path: path(of: m), beside: false)
                    default: m.openInChats(row(chat), path: Binding(get: { window.path }, set: { window.path = $0 }), beside: true)
                    }
                }
                func triedAgain() -> Bool { m.openAgain(row(chat), path: way == "window" ? window.path : m.chatPath) }
                func fails() {
                    if attached {
                        shown.resumeError = "refused"
                        m.chatAppeared(shown, page: UUID(), chatsRoute: row(chat))
                    } else {
                        m.chatFailed(row(chat), inChats: true)
                    }
                }
                opens()
                fails()
                // Back, or the window closed.
                if way == "window" { window.path = NavigationPath() } else { m.chatPath.removeLast() }
                opens()
                #expect(!triedAgain(), "\(way), attached \(attached)")
                fails()
                #expect(triedAgain(), "\(way), attached \(attached)")
            }
        }
    }

    /// The page the path ends with stays known: opened again, and after Back from a chat over it that never came on screen.
    @Test func aChatOpenedAnewOrUnderOneThatNeverCameIsNotOpenedOverItself() throws {
        let m = AppModel(), shown = try someChat(chat)
        m.chatPath.append(row(chat))
        m.chatAppeared(shown, page: UUID(), chatsRoute: row(chat))
        m.chatPath.append(row(other))
        m.chatPath.removeLast()
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        m.chatPath.removeLast()
        m.chatPath.append(row(chat))
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        // A new chat's words are the same each time: the last one isn't the one opening now.
        let fresh = AppModel(), written = try someChat(chat)
        fresh.chatPath.append(ChatRoute())
        fresh.chatAppeared(written, page: UUID(), chatsRoute: ChatRoute())
        fresh.chatPath.removeLast()
        fresh.chatPath.append(ChatRoute())
        fresh.openStoredChat(id: chat, profile: nil)
        #expect(fresh.takeRoute(gatewayUp: true)?.storedSessionID == chat)
    }

    /// While the list's chat opens, one shown on Home's stack or a bot's isn't it: the same link still finds it on its way.
    @Test func aChatShownOnAnotherTabLeavesTheListsOnItsWay() throws {
        let m = model(asking: chat), elsewhere = try someChat(other), shown = try someChat(chat)
        #expect(open(chat, in: m))
        m.chatAppeared(elsewhere, page: UUID())
        #expect(m.chatIsComing)
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        m.chatAppeared(shown, page: UUID(), chatsRoute: ChatRoute(storedID: chat))
        #expect(!m.chatIsComing)
    }

    @Test func aPageThatIsGoneIsNotTriedAgain() {
        let m = model(asking: chat), asked = ChatRoute(storedID: chat)
        #expect(open(chat, in: m))
        m.chatFailed(asked, inChats: true)
        #expect(!m.openAgain(ChatRoute(storedID: other)) && !m.openAgain(nil) && !m.openAgain(ChatRoute()))
        // Another chat over it, on its way: that one isn't the page to try again, nor is the one under it.
        m.chatPath.append(row(other))
        #expect(!m.openAgain(asked) && !m.openAgain(row(other)))
        m.chatPath.removeLast(2)
        #expect(!m.openAgain(asked))
        #expect(m.openTries.isEmpty)
        // Opened from the list, not asked for: its page says so all the same.
        m.chatPath.append(row(chat))
        m.chatFailed(row(chat), inChats: true)
        #expect(m.openAgain(asked))
    }

    /// Trying again with the same words wouldn't help a chat looked for with the wrong bot: named now, it gets a page anew.
    @Test func aFailedChatAskedForWithAnotherBotGetsAPageAnew() {
        let m = AppModel()
        m.chatPath.append(row(chat))
        m.chatFailed(row(chat), inChats: true)
        m.openStoredChat(id: chat, profile: "work")
        #expect(open(chat, in: m))
        #expect(m.openTries.isEmpty)
        #expect(m.chatPath.count == 2)
        #expect(m.comingChat == .stored(chat))
    }

    /// The other way to "Could not open chat": the chat is there, its attach failed and it has no messages to show.
    @Test func aChatOnScreenWhoseAttachFailedIsTriedAgain() throws {
        let m = AppModel(), shown = try someChat(chat)
        m.chatPath.append(row(chat))
        m.chatAppeared(shown, page: UUID(), chatsRoute: row(chat))
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(!m.openAgain(row(chat)))
        shown.resumeError = "refused"
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
        #expect(m.openTries[chat] == 1)
        #expect(m.chatPath.count == 1)
        #expect(!m.chatIsComing)
    }

    /// The chat is open on Home's stack or a bot's: asked for, it opens on Chats, which comes to the front.
    @Test func aChatOpenOnAnotherTabsPageOpensOnChats() throws {
        for behind in [nil, other] {
            let m = AppModel(), shown = try someChat(chat), left = try someChat(other)
            if let behind {
                m.chatPath.append(row(behind))
                // The Chats page stays on show behind the others, but not on the Duo.
                m.chatAppeared(left, page: UUID(), chatsRoute: row(behind))
            }
            m.chatAppeared(shown, page: UUID())
            m.openStoredChat(id: chat, profile: nil)
            let was = m.chatPath.count
            #expect(open(chat, in: m))
            #expect(m.chatPath.count == was + 1)
        }
    }

    /// The same when the page out of sight couldn't open it: it isn't the one to try again.
    @Test func aChatWhoseAttachFailedOnAnotherTabsPageOpensOnChats() throws {
        let m = AppModel(), behind = try someChat(other), shown = try someChat(chat)
        m.chatPath.append(row(other))
        m.chatAppeared(behind, page: UUID(), chatsRoute: row(other))
        m.chatAppeared(shown, page: UUID())
        shown.resumeError = "refused"
        m.openStoredChat(id: chat, profile: nil)
        #expect(open(chat, in: m))
        #expect(m.chatPath.count == 2)
        #expect(m.openTries.isEmpty)
    }

    /// Nor does a page out of sight that couldn't open a chat speak for the one open on Chats.
    @Test func aChatThatFailedOnAnotherTabsPageStaysOpenOnChats() throws {
        let m = AppModel(), shown = try someChat(chat)
        m.chatPath.append(row(chat))
        m.chatAppeared(shown, page: UUID(), chatsRoute: row(chat))
        m.chatFailed(row(chat), inChats: false)
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil)
        #expect(!m.openAgain(row(chat)))
    }

    /// Left open on Chats with another tab in front, where the Duo takes its page down, and where another chat came and went.
    @Test func theChatLeftOpenOnChatsIsNotOpenedOverItself() throws {
        for duo in [true, false] {
            let m = AppModel(), shown = try someChat(chat), elsewhere = try someChat(other), page = UUID(), home = UUID()
            m.chatPath.append(row(chat))
            m.chatAppeared(shown, page: page, chatsRoute: row(chat))
            m.selectedTab = .dashboard
            if duo { m.chatGone(shown, page: page) }
            for leaves in [false, true] {
                m.chatAppeared(elsewhere, page: home)
                if leaves { m.chatGone(elsewhere, page: home) }
                m.openStoredChat(id: chat, profile: nil)
                #expect(m.takeRoute(gatewayUp: true) == nil)
                #expect(!m.chatIsComing)
            }
        }
    }

    /// #946: the page under the open chat comes up after it and goes again, as one column turns to two (the open chat's old
    /// page goes before that, or last but one) and as a swipe back is let go halfway. The open chat is still known to be open,
    /// also with its page taken down for another tab, and a page that couldn't attach is the one to try again.
    @Test(arguments: ["old page first", "old page later", "swipe let go"])
    func aPageUnderneathComingAndGoingLeavesTheOpenChatKnown(order: String) throws {
        let m = AppModel(), under = try someChat(other), open = try someChat(chat)
        let covered = UUID(), old = UUID(), new = order == "swipe let go" ? old : UUID()
        m.chatPath.append(row(other))
        m.chatAppeared(under, page: covered, chatsRoute: row(other))
        m.chatPath.append(row(chat))
        m.chatAppeared(open, page: old, chatsRoute: row(chat))
        m.chatGone(under, page: covered)
        if order == "old page first" { m.chatGone(open, page: old) }
        if new != old { m.chatAppeared(open, page: new, chatsRoute: row(chat)) }
        m.chatAppeared(under, page: covered, chatsRoute: row(other))
        if order == "old page later" { m.chatGone(open, page: old) }
        m.chatGone(under, page: covered)
        for anotherTab in [false, true] {
            if anotherTab { m.chatGone(open, page: new) }
            m.openStoredChat(id: chat, profile: nil)
            #expect(m.takeRoute(gatewayUp: true) == nil, "the open chat would get a second copy on top, another tab in front: \(anotherTab)")
            m.openStoredChat(id: other, profile: nil)
            #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == other, "the covered chat isn't opened")
        }
        open.resumeError = "refused"
        m.openStoredChat(id: chat, profile: nil)
        #expect(self.open(chat, in: m))
        #expect(m.openTries[chat] == 1 && m.chatPath.count == 2, "a second page over the one that couldn't attach")
    }

    /// Back to the chat underneath: that one is the open one, whichever page goes or comes first.
    @Test(arguments: ["swipe", "button, the page comes first", "button, the page goes first"])
    func backLeavesTheChatUnderneathKnown(order: String) throws {
        let m = AppModel(), under = try someChat(other), above = try someChat(chat), below = UUID(), top = UUID()
        m.chatPath.append(row(other))
        m.chatAppeared(under, page: below, chatsRoute: row(other))
        m.chatPath.append(row(chat))
        m.chatAppeared(above, page: top, chatsRoute: row(chat))
        m.chatGone(under, page: below)
        if order != "swipe" { m.chatPath.removeLast() }
        if order == "button, the page goes first" { m.chatGone(above, page: top) }
        m.chatAppeared(under, page: below, chatsRoute: row(other))
        if order == "swipe" { m.chatPath.removeLast() }
        if order != "button, the page goes first" { m.chatGone(above, page: top) }
        m.openStoredChat(id: other, profile: nil)
        #expect(m.takeRoute(gatewayUp: true) == nil, "the chat Back leads to would get a second copy on top")
        m.openStoredChat(id: chat, profile: nil)
        #expect(m.takeRoute(gatewayUp: true)?.storedSessionID == chat, "the chat left by Back isn't opened again")
    }

    /// #949: New Chat's chat is in the page, and the page is made anew beside the list: the one that comes and the one that goes
    /// are there together for a moment, in either order. The chat before still opens, in the same words too.
    @Test(arguments: [true, false]) func newChatsPageMadeAnewStillOpensTheChatBefore(oldPageGoesFirst: Bool) throws {
        let m = AppModel(), fresh = try someChat(other), old = UUID(), new = UUID()
        m.openInChats(row(chat), path: path(of: m), beside: true)
        m.chatAppeared(fresh, page: old, tab: .chats, chatsRoute: row(chat), isNewChats: true)
        if oldPageGoesFirst { m.chatGone(fresh, page: old) }
        m.chatAppeared(fresh, page: new, tab: .chats, chatsRoute: row(chat), isNewChats: true)
        if !oldPageGoesFirst { m.chatGone(fresh, page: old) }
        let was = m.chatPath
        m.openInChats(row(chat), path: path(of: m), beside: true, coming: .stored(chat))
        #expect(m.chatPath != was && m.chatPath.count == 1 && m.comingChat == .stored(chat), "the chat before isn't opened")
    }

    /// Beside the list, the open chat's row or its link changes nothing, so nothing is on its way either: said to be, it would
    /// stay so, and every later link to that chat would be dropped.
    @Test func aChatOpenBesideTheListIsNotComingAgain() throws {
        let m = AppModel(), shown = try someChat(chat), page = UUID()
        m.openInChats(row(chat), path: path(of: m), beside: true, coming: .stored(chat))
        #expect(m.comingChat == .stored(chat))
        m.chatAppeared(shown, page: page, chatsRoute: row(chat))
        #expect(m.comingChat == nil)
        m.openInChats(row(chat), path: path(of: m), beside: true, coming: .stored(chat))
        #expect(m.comingChat == nil)
        #expect(m.chatPath.count == 1)
        #expect(m.openTries.isEmpty)
    }

    /// A row's link and the list's own push may store a route in two forms.
    @Test func theLastChatOnThePathIsFoundInEitherForm() {
        var linked = NavigationPath(), pushed = NavigationPath()
        linked.append(row(chat))
        ChatNavigation.push(row(chat), onto: &pushed)
        for path in [linked, pushed, NavigationPath([row(chat)])] {
            #expect(ChatNavigation.ends(path, with: row(chat)))
            #expect(!ChatNavigation.ends(path, with: row(other)) && !ChatNavigation.ends(path, with: ChatRoute(storedID: chat)))
            var more = path
            more.append("a group chat")
            #expect(!ChatNavigation.ends(more, with: row(chat)))
        }
        #expect(!ChatNavigation.ends(NavigationPath(), with: row(chat)))
    }

    /// Whatever asked for it, and also once the chat has come and gone: the chosen first screen can be decided later.
    @Test func theChosenFirstScreenStaysBehindAChatAskedFor() throws {
        let link = try #require(URL(string: "vory://chat/" + chat))
        let asks: [@MainActor (AppModel) -> Void] = [{ $0.open(link) }, { $0.openStoredChat(id: self.chat, profile: nil) },
                                                     { $0.requestNewChat(profile: nil) }, { $0.requestVoiceMode() }]
        for ask in asks {
            let m = AppModel()
            m.selectedTab = .chats
            ask(m)
            m.openOnLaunchTab(.dashboard)
            #expect(m.selectedTab == .chats)
            _ = m.takeRoute(gatewayUp: true)
            _ = m.takeNewChat(gatewayUp: true)
            m.chatAppeared(try someChat(chat), page: UUID())
            #expect(!m.chatIsComing)
            m.openOnLaunchTab(.kanban)
            #expect(m.selectedTab == .chats)
        }
    }

    /// The chat reopened at launch isn't asked for, nor is a link to a page.
    @Test func theChosenFirstScreenComesWithNoChatAskedFor() throws {
        let asks: [@MainActor (AppModel) -> Void] = [{ _ in }, { $0.openStoredChat(id: self.chat, profile: nil, reopening: true) },
                                                     { $0.open(URL(string: "vory://chats")!) }]
        for ask in asks {
            let m = AppModel()
            m.selectedTab = .chats
            ask(m)
            m.openOnLaunchTab(.kanban)
            #expect(m.selectedTab == .kanban)
        }
    }

    @Test func aReplyFromANotificationDoesNotAskForItsChat() {
        for confirms in [true, false] {
            #expect(AppModel.opensApp(action: nil, confirms: confirms))
            #expect(!AppModel.opensApp(action: LocalNotifier.replyAction, confirms: confirms))
            #expect(AppModel.opensApp(action: LocalNotifier.approveOnceAction, confirms: confirms) == confirms)
            #expect(AppModel.opensApp(action: LocalNotifier.denyAction, confirms: confirms) == confirms)
        }
    }
}
