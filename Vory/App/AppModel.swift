import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import UserNotifications
import WidgetKit
import VoryCore

/// A deep-link target (from a push/local notification or a Live Activity tap).
struct PendingRoute: Hashable, Sendable {
    var connectionID: UUID?
    var gateway: String?
    var storedSessionID: String
    var profile: String?
    var kind: String?
    var replyText: String?
    /// The question a notification or the Live Activity is about: for an approval its request's
    /// id (all the Companion's pushes carry), else the card's.
    var requestID: String?
    var action: String?
    /// The card this app posted the notification for (`LocalNotifier`), beside `requestID`.
    var cardID: String?
    /// The chat's title when the opener knows it, so its header does not read "New chat" first.
    var title: String?
    /// The tab to go back to when this chat closes (the way the compose circle's chats do).
    var returnTab: AppModel.AppTab?
    /// From a notification that matches no gateway saved on this device: the one in use is asked for the chat.
    var stray = false
    /// Whether it says which gateway it's from. A Companion that was set up without an address for this device sends the one it
    /// uses itself, which can be its own machine's: that says nothing here.
    var namesItsGateway: Bool {
        if connectionID != nil { return true }
        guard let named = namedAddress else { return false }
        guard let url = try? GatewayURL.normalize(named) else { return true }
        return !CloudGateways.isLoopback(host: url.host)
    }
    /// The address it names, written as the saved ones are; nil when it names none or an empty one.
    var namedAddress: String? {
        guard let named = gateway?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty else { return nil }
        return (try? GatewayURL.normalize(named))?.description ?? named
    }

    /// What Approve or Deny answers (`ChatSession.approvalToAnswer(named:)`): that and nothing
    /// else. With none, the chat's approval when it has just one, asked about once more first.
    var cardKeys: [String] { [cardID, requestID].compactMap { $0 }.filter { !$0.isEmpty } }
}

extension PendingRoute {
    /// The chat a notification is about (its `hermes` part), and the card when it names one;
    /// nil when it names no chat.
    init?(notification userInfo: [AnyHashable: Any]) {
        guard let hermes = userInfo["hermes"] as? [String: Any], let sid = hermes["session_id"] as? String else { return nil }
        self.init(storedSessionID: sid)
        connectionID = (hermes["connection_id"] as? String).flatMap(UUID.init(uuidString:))
        gateway = hermes["gateway"] as? String
        profile = hermes["profile"] as? String
        kind = hermes["kind"] as? String
        requestID = hermes["request_id"] as? String
        cardID = hermes["card_id"] as? String
    }

    /// The Live Activity's Approve / Deny (`vory://approval?session=…&choice=…&request=…`): its
    /// chat, the choice as the notification's action, and the approval the activity showed. For one
    /// without it (an activity an older Companion last updated) the app asks once more about the
    /// chat's approval when it has just one; with several the chat opens on them.
    init?(approvalURL url: URL) {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let sid = items.first(where: { $0.name == "session" })?.value, !sid.isEmpty else { return nil }
        let profile = items.first(where: { $0.name == "profile" })?.value
        self.init(storedSessionID: sid, profile: profile?.isEmpty == false ? profile : nil)
        action = items.first(where: { $0.name == "choice" })?.value == "deny" ? LocalNotifier.denyAction : LocalNotifier.approveOnceAction
        requestID = items.first(where: { $0.name == "request" })?.value
    }
}

@MainActor
@Observable
final class AppModel {
    /// The one model, owned here rather than by the scene, so a notification action that launches
    /// the app in the background (no window yet) still has somewhere to go.
    static let shared: AppModel = {
        // Words that still waited for their chat when the app ended last (#988): before this run holds any.
        ComposerDrafts.takeHeld()
        return AppModel()
    }()
    let store: ConnectionStore
    /// Signing a gateway in again by itself, after Face ID, from a sign-in this device was asked
    /// to remember, when the session runs out for good.
    let rememberedSignIn: RememberedSignInCoordinator
    let lock: AppLock
    let push = PushRegistrar()
    private(set) var runtime: GatewayRuntime? {
        // Another gateway, or none any more: the chat on its way and the one open on Chats are the one before's. They don't
        // stand in for a chat asked for on this one, which can have the same id (a gateway deleted and added again). A page
        // that couldn't open its chat shows nothing of that gateway, and can still try again on this one. Not one that names
        // a bot: it's a bot of the gateway before, and the page would ask for it here. What a button asked for there and
        // nobody took yet opens nothing here either.
        didSet {
            guard oldValue !== runtime else { return }
            if oldValue != nil { comingChat = nil; strayChat = strayAsked; dropButtonRequests(); frontChanges += 1 }
            if let page = lastChatsPage, !page.openFailed || (oldValue != nil && page.route.profile?.isEmpty == false) { lastChatsPage?.gatewayLeft = true }
        }
    }
    /// The bots chosen on More's pages and on Settings' Hermes setup pages, apart from the app's current one.
    private let moreBots = PageBotStore(scope: .more)
    private let hermesSetupBots = PageBotStore(scope: .hermesSetup)
    func botStore(for scope: PageBotScope) -> PageBotStore { scope == .more ? moreBots : hermesSetupBots }
    /// A chat asked for from outside the chat list (a link, a notification, Siri, the reopening at launch), waiting for
    /// the list to take it (`takeRoute`).
    var pendingRoute: PendingRoute? {
        didSet { if pendingRoute != nil { strayChat = strayAsked } }
    }
    /// The chat asked for last, when a notification that matches no saved gateway asked for it: its page has words of its own
    /// if the gateway in use doesn't have the chat (`ChatNotOpened`, #914). Until the chat came up (`chatCameUp`), or another
    /// gateway is in use.
    private(set) var strayChat: String?
    /// The waiting request's chat, when such a notification asked for it.
    private var strayAsked: String? { pendingRoute.flatMap { $0.stray ? $0.storedSessionID : nil } }
    /// A stored chat is attached: the gateway in use has it, so a later failure has nothing to do with the notification.
    func chatCameUp(_ id: String?) { if let id, id == strayChat { strayChat = nil } }
    /// A chat asked for from outside that the list has opened and that isn't on screen yet: a stored one by its id (a link
    /// and the reopening at launch ask for the same chat with different words), or a new one. The list sets it as it opens
    /// one, and clears it as it opens anything else.
    enum ComingChat: Equatable { case stored(String), new }
    @ObservationIgnored var comingChat: ComingChat?
    /// A chat was asked for and isn't on screen yet, waiting for the list or opened by it.
    var chatIsComing: Bool {
        pendingRoute != nil || newChatAsk != nil || comingChat != nil || newChatRequest != nil || newChatSheetRequest != nil || voiceChatRequest != nil
    }

    /// The waiting request, for the chat list to open now; nil when there is none, or its chat is on screen or on its way.
    /// Whoever takes it clears it, so a list made anew (a fold, a turn) finds nothing left. The list asks when it appears
    /// too: the Duo's tab view makes the Chats page when it's first shown, after the request was made. With no gateway up
    /// the request waits: there is nothing to open the chat on yet. So it does while its own gateway takes over (`routeWaits`).
    /// `path`: the Chats page's own, for the Mac, where its window holds it.
    func takeRoute(gatewayUp: Bool, path: NavigationPath? = nil) -> PendingRoute? {
        guard gatewayUp, !routeWaits, let r = pendingRoute else { return nil }
        pendingRoute = nil
        // The Chats page has that chat open, or the same one was asked for twice while it opens: a second copy used to land
        // on top, and a confirmation asked there could go to the covered one. A chat that couldn't be opened is asked for
        // again. One open on another tab's stack (Home's, a bot's) doesn't count: Chats comes to the front.
        if let page = chatsPage(at: path ?? chatPath), !page.gatewayLeft, page.id == r.storedSessionID { return page.failed ? r : nil }
        return comingChat == .stored(r.storedSessionID) ? nil : r
    }

    /// The notification whose gateway is being brought up (`ensureConnection`): from the tap until that gateway is in use, or
    /// the try has ended without it.
    private var bringingUp: PendingRoute?
    /// The waiting request is for another gateway than the one in use, and that one is on its way: taken now, the chat would be
    /// looked for on the wrong gateway (#907). The list watches this too, since a gateway is up before and after.
    var routeWaits: Bool {
        guard let r = pendingRoute, r == bringingUp, let target = gateway(for: r) else { return false }
        return runtime?.connection.id != target.id
    }
    /// The gateway a request is for: the saved one it names, else the one in use. One that was deleted on this device isn't
    /// saved, so its request doesn't wait.
    private func gateway(for r: PendingRoute) -> GatewayConnection? { savedGateway(for: r) ?? store.active }
    /// The saved gateway a request names, by its id here, its address or its backup address; nil when none is.
    private func savedGateway(for r: PendingRoute) -> GatewayConnection? {
        if let c = r.connectionID.flatMap({ store.connection(id: $0) }) { return c }
        guard let named = r.namedAddress else { return nil }
        return store.connections.first { $0.gateway.description == named } ?? store.connections.first { $0.alternate?.description == named }
    }

    /// The page in the Chats path that last showed a chat or said it couldn't open one. It outlives the page's time on show:
    /// the Duo takes the page down while another tab is in front, and the path keeps its chat.
    @ObservationIgnored private var lastChatsPage: ChatsPage?
    @MainActor private struct ChatsPage {
        let route: ChatRoute
        /// The chat's id as its page came up, for when the chat itself is gone.
        let shownID: String
        weak var chat: ChatSession?
        var openFailed = false
        /// Its chat is of a gateway that isn't in use any more (`runtime`).
        var gatewayLeft = false
        /// New Chat put its chat into the page, in place of the one `route` names (#949). Only the page can tell: a chat's own
        /// id can change too.
        var hasNewChat = false
        /// The saved gateway the page came up on, and the bot it shows, for when the chat itself is gone.
        var connectionID: UUID?
        var bot: String?
        var id: String { chat?.storedID ?? shownID }
        /// It shows "Could not open chat": there is no chat, or its attach failed and this device has none of its messages.
        var failed: Bool { openFailed || (chat?.resumeError != nil && chat?.items.isEmpty == true) }
    }
    /// The page `path` ends with, once it has shown its chat or failed to; nil when the path ends with something else.
    private func chatsPage(at path: NavigationPath) -> ChatsPage? {
        guard let page = lastChatsPage, ChatNavigation.ends(path, with: page.route) else { return nil }
        return page
    }
    /// Whether the page `path` ends with shows a chat of this bot on this gateway, in use or left meanwhile. With New Chat's in
    /// it, the bot its route names is the one of the chat before: if New Chat's isn't known, it's no bot's. A bot it noted is one
    /// of the gateway it came up on.
    func showsChat(of bot: String, connectionID: UUID, path: NavigationPath) -> Bool {
        guard let page = chatsPage(at: path) else { return false }
        let gateway = page.chat?.runtime.connection.id ?? (page.gatewayLeft || page.bot != nil ? page.connectionID : runtime?.connection.id)
        return gateway == connectionID && (page.chat?.profileName ?? page.bot ?? (page.hasNewChat ? nil : page.route.profile)) == bot
    }
    /// Something was opened on `path`. With the same words as the page before it (closed, and opened again), it's a page anew:
    /// what that one showed, or that it failed, says nothing about this one, whose chat is on its way.
    private func openedOnChats(_ path: NavigationPath) {
        guard let route = chatsPage(at: path)?.route else { return }
        lastChatsPage = ChatsPage(route: route, shownID: route.storedID ?? "", chat: nil, connectionID: runtime?.connection.id)
    }

    /// How often each stored chat was asked for again where it couldn't be opened: its page tries again at each change.
    var openTries: [String: Int] = [:]
    /// A chat page that couldn't open its chat. Only one in the Chats path (`inChats`) can be asked to try again. With New
    /// Chat's in it (`isNewChats`) it isn't the chat `route` names that failed: that one gets a page anew. `bot` is New Chat's
    /// then, if it's known.
    func chatFailed(_ route: ChatRoute, inChats: Bool, isNewChats: Bool = false, bot: String? = nil) {
        guard inChats, let id = route.storedID else { return }
        lastChatsPage = ChatsPage(route: route, shownID: isNewChats ? "" : id, chat: nil, openFailed: true, hasNewChat: isNewChats,
                                  connectionID: runtime?.connection.id, bot: bot)
        // It isn't on its way any more.
        if comingChat == .stored(id) { comingChat = nil }
    }
    /// The page the Chats path ends with couldn't open this chat, and tries again; false when it's no such page, or when the
    /// chat is asked for with another bot than the page has.
    func openAgain(_ route: ChatRoute?, path: NavigationPath? = nil) -> Bool {
        guard let route, let id = route.storedID, let page = chatsPage(at: path ?? chatPath), page.failed, !page.gatewayLeft,
              page.id == id, page.route.storedID == id, page.route.readOnly == route.readOnly,
              route.profile == nil || route.profile == page.route.profile else { return false }
        lastChatsPage?.openFailed = false
        openTries[id, default: 0] += 1
        return true
    }
    /// Opens a chat or a group chat on the Chats page's `path`: pushed over the list, or `beside` it in place of what is there.
    /// A chat whose page is open already and couldn't open it isn't opened over that page: the page tries again. Beside the
    /// list that is when the path stays the same; asked for in other words (its bot named, say) it gets a page anew. A chat
    /// that's there beside the list stays as it is, in whatever words it's asked for: New Chat's has the words of the one before.
    /// Not with another bot than it's with, nor read-only where it isn't or the other way round.
    func openInChats(_ route: some Hashable, path: Binding<NavigationPath>, beside: Bool, coming: ComingChat? = nil) {
        let was = path.wrappedValue
        if var asked = route as? ChatRoute, asked.token == nil, let id = asked.storedID, let page = chatsPage(at: was) {
            if beside, let chat = page.chat, chat.storedID == id, !page.failed, !page.gatewayLeft,
               page.route.readOnly == asked.readOnly, asked.profile == nil || asked.profile == chat.profile { return }
            // The page there has this chat from the gateway before, or New Chat put another into the page it had (#949): a page
            // anew. In the same words it would stay the same page beside the list, so these are told apart.
            if page.id == id ? page.gatewayLeft : page.hasNewChat && page.route.storedID == id {
                asked.token = UUID()
                openInChats(asked, path: path, beside: beside, coming: coming)
                return
            }
        }
        var next = was
        if beside { ChatNavigation.select(route, in: &next) } else { ChatNavigation.push(route, onto: &next) }
        if !beside || next == was, openAgain(route as? ChatRoute, path: was) { return }
        // The path as it was: the page is there already, and nothing more is on its way.
        guard next != was else { return }
        path.wrappedValue = next
        openedOnChats(next)
        // After the path: changing it ends what was coming before (`chatPath`).
        comingChat = coming
    }

    /// A chat was asked for since the launch (on the Mac, since the window before this one closed), from outside or with a
    /// button, a new one or voice mode included: the chosen first screen stays behind it, also once the chat is on screen. The
    /// reopening at launch doesn't count, nor an answer given on a notification without opening the app.
    @ObservationIgnored var chatAsked = false
    /// The chosen first screen (Open Vory on) comes to the front, unless a chat was asked for.
    func openOnLaunchTab(_ tab: AppTab) {
        if !chatAsked, selectedTab != tab { selectedTab = tab }
    }
    /// The chat on screen right now (stored id), on any tab's stack. A chat asked for goes by the Chats path instead
    /// (`takeRoute`). The chat's own id, not one noted as its page came up: the gateway can give a chat another (one it
    /// compacted), and by the old one Back left the chat on screen for the app (#986).
    var visibleChatID: String? { visibleChat?.storedID }
    /// The chat on screen itself (a fresh one has no stored id yet): the one that came up last, on whichever tab.
    private(set) var visibleChat: ChatSession?
    /// The page that shows it only shows it: another bot's, opened from a notice.
    var visibleChatIsReadOnly: Bool {
        guard let visibleChat else { return false }
        return shownPages.last { $0.chat === visibleChat }?.chatsRoute?.readOnly == true
    }
    /// Each chat page on show, by the page's own id, in the order they appeared (`chatAppeared`, `chatGone`), with the tab it's
    /// on: everywhere but on the Duo a page stays on show while another tab is in front.
    private var shownPages: [ShownPage] = []
    private struct ShownPage { let page: UUID; let tab: AppTab; weak var chat: ChatSession?; let chatsRoute: ChatRoute?; let isNewChats: Bool }
    /// The chat in front: the one of the last page still up on the tab in front. None when that tab shows no chat, whatever is
    /// left open on another one.
    var chatInFront: ChatSession? { pageInFront?.chat }
    /// That page only shows its chat: another bot's, opened from a notice.
    var chatInFrontIsReadOnly: Bool { pageInFront?.chatsRoute?.readOnly == true }
    private var pageInFront: ShownPage? { shownPages.last { $0.tab == selectedTab && $0.chat != nil } }
    /// The page in the Chats path that shows its chat, from now on.
    private func shownOnChats(_ page: ShownPage) {
        guard let route = page.chatsRoute, let chat = page.chat else { return }
        lastChatsPage = ChatsPage(route: route, shownID: chat.storedID, chat: chat, hasNewChat: page.isNewChats,
                                  connectionID: chat.runtime.connection.id, bot: chat.profileName)
        // Back in view after a switch, still with the chat of the gateway before.
        if let runtime, chat.runtime !== runtime { lastChatsPage?.gatewayLeft = true }
    }
    /// A chat page appearing: its chat is the one on screen. `tab`: the page's own, not the one in front: a chat that takes a
    /// while to open can appear behind another tab. `chatsRoute`: the page's route, when it stands in the Chats path.
    /// Only there does it end what is coming: a chat shown on Home's stack or a bot's isn't the one the list opened.
    /// `isNewChats`: New Chat put it into the page (`ChatStart.isNewChats`).
    func chatAppeared(_ chat: ChatSession, page: UUID, tab: AppTab, chatsRoute: ChatRoute? = nil, isNewChats: Bool = false) {
        shownPages.removeAll { $0.page == page || $0.chat == nil }
        let shown = ShownPage(page: page, tab: tab, chat: chat, chatsRoute: chatsRoute, isNewChats: isNewChats)
        shownPages.append(shown)
        visibleChat = chat
        guard chatsRoute != nil else { return }
        comingChat = nil
        shownOnChats(shown)
    }
    /// A chat page going. Across a fold the page going and the page coming can show the same chat, in either order: while
    /// another page still shows it, it stays the chat on screen and this returns true. Cleared by the page going, the side
    /// strip's catchers went with it and More did nothing until another chat was opened (#615).
    /// With another chat's page still up on the same tab, that chat is the one on screen: as one column turns to two, the page
    /// under the open one comes up after it and goes again, and the open chat was no longer known to be there (#945). A chat
    /// left open on another tab isn't on screen.
    @discardableResult
    func chatGone(_ chat: ChatSession, page: UUID) -> Bool {
        let gone = shownPages.first { $0.page == page }, tab = gone?.tab
        shownPages.removeAll { $0.page == page || $0.chat == nil }
        // The same for the page noted as the Chats path's last: with the covered one noted, the open chat got a second copy
        // on top when it was asked for (#946). With no page left there the one going stays noted: the path keeps its chat.
        if let route = gone?.chatsRoute, lastChatsPage?.route == route, lastChatsPage?.chat === chat,
           let up = shownPages.last(where: { $0.chatsRoute != nil }) { shownOnChats(up) }
        if shownPages.contains(where: { $0.chat === chat }) { return true }
        if visibleChat === chat { visibleChat = shownPages.last { $0.tab == tab }?.chat }
        return false
    }
    /// ⌘F on the Mac: put the cursor in the chat list's search field.
    var focusSearchRequest: UUID?
    /// An Approve/Deny that came from the Live Activity or a notification while "Confirm
    /// approvals" is on: the chat shows it as a question and answers only on a yes.
    var approvalConfirm: ApprovalConfirm?
    var activationError: String?
    /// Goes up as another tab comes to the front, as the gateway in use is left, and as a page opens over the Bots tab's list. What waits for an
    /// answer keeps the number it began with: another one now, and the person has left since, also if they're back.
    var frontChanges = 0
    var selectedTab: AppTab = .chats {
        // What a button or Siri asked for on the tab before and nobody took yet isn't wanted any more: coming back opens
        // nothing. Siri's own change to Chats comes before its ask.
        didSet { if oldValue != selectedTab { dropButtonRequests(); dropNewChatAsk(); frontChanges += 1 } }
    }

    /// Resolves the initial tab before the first `TabView` mounts so `UITabBarController` lands
    /// directly on the user's chosen launch tab with zero post-first-layout selection flip.
    nonisolated static func initialLaunchTab(
        defaults: UserDefaults = .standard,
        hiddenTabs: Set<AppTab> = [.kanban],
        isDuo: Bool? = nil
    ) -> AppTab {
        let duo: Bool
        #if os(iOS)
        duo = isDuo ?? defaults.bool(forKey: DuoDeviceMemory.detectedKey)
        #else
        duo = false
        #endif
        let layout: TabLayout
        // The old four stand only where the Home-first step can still run, which is off the Duo with Apple's bars off.
        // With Apple's bars on, the bar shows the resolved layout, so the launch tab is read against it.
        if !duo, !StockBars.enabled, !defaults.bool(forKey: TabLayout.homeFirstAppliedKey) {
            layout = .default
        } else {
            layout = TabLayout.load(from: defaults, isDuo: duo)
        }
        let raw = defaults.string(forKey: "launchTab") ?? AppTab.chats.rawValue
        if let tab = AppTab(rawValue: raw),
           layout.visible().contains(tab),
           !hiddenTabs.contains(tab) {
            return tab
        }
        return .chats
    }

    /// The tab `vory://home` opens: Home when it is on this device's bar, else Chats.
    nonisolated static func homeURLTarget(defaults: UserDefaults = .standard, isDuo: Bool) -> AppTab {
        TabLayout.load(from: defaults, isDuo: isDuo).visible().contains(.dashboard) ? .dashboard : .chats
    }
    /// The Chats tab's detail path: the chat (or group chat) open beside the list on a wide
    /// window, pushed over the list on a narrow one. Held here, not in a view, so folding the
    /// Duo or resizing an iPad window (the split view collapsing or expanding) keeps the open
    /// chat; the routes are Codable for the same reason.
    var chatPath = NavigationPath() {
        // Something else is open, or nothing: a chat that never came on screen (it couldn't be opened) isn't on its way any
        // more, so the same one asked for again opens again. Back to a group chat counts too: its page never says it's on
        // screen. Here, not in a view: a page made anew as the path changes would miss it.
        didSet {
            guard chatPath != oldValue else { return }
            ChatStarts.shared.path(of: self, is: chatPath)
            comingChat = nil
            // A row's link and the compose sheet put their chat here themselves. Shorter is Back, to a page that is still there.
            if chatPath.count >= oldValue.count { openedOnChats(chatPath) }
        }
    }
    /// The chat list's highlighted row (the open chat's selection id): in the model, not the
    /// list's own state, so a layout switch that rebuilds the list (the open Duo turned upright
    /// and back) keeps the highlight.
    var chatSelectionID: String?
    /// The window is regular width (iPad, the open Duo): the chat list stands beside the open
    /// chat, and the tab bar stays while a chat is open. Set by the root from the size class.
    var wideLayout = false
    /// The Chats page is a split view: a wide window, or the open Duo upright. Set by the root.
    var chatsSplit = false
    /// The split view's list stands over the chat, not beside it: the open Duo upright.
    var chatsListOverlays: Bool { chatsSplit && !wideLayout }
    /// That list is there now, over the chat or over the empty page. Set by the Chats page as it comes and goes.
    var chatsListShows = false
    /// The tab bar stays under an open chat (`StockBars.staysInChat`).
    var barStaysInChat: Bool { StockBars.staysInChat(isDuo: isDuo, split: chatsSplit, wide: wideLayout) }
    /// An open chat with that list away has the window to itself: the Chats page takes the tab bar away then
    /// (`ChatsSplitPage`), unless the bar stays.
    var chatHasChatsAlone: Bool { chatsListOverlays && !barStaysInChat && !chatsListShows && !chatPath.isEmpty }
    /// Counts the chats opened in the split view: a list that stands over the chat closes at each.
    var chatsRowChosen = 0
    /// The tab bar stands as a vertical strip on a side edge (the closed iPhone Duo, the open
    /// Duo in landscape): nothing is reserved along the bottom then. Set by the root.
    var tabBarVertical = false
    /// The gateway's companion plugin is older than the one this build ships: Settings › Notifications ›
    /// Background Notifications carry a badge until it is updated.
    var companionUpdateAvailable = false
    /// Companion version found on the gateway by the last check (About shows it).
    var companionInstalledVersion: String?
    /// Whether its last word was that it's connected. One that lies there without running, or was turned away, tells nobody anything.
    var companionConnected = false

    /// Re-reads the companion's manifest on the gateway (cheap: two small file reads) and sets
    /// `companionUpdateAvailable`. Called when the app comes to the foreground.
    func refreshCompanionUpdateFlag() async {
        guard let rt = runtime, push.registeredAt != nil else { companionUpdateAvailable = false; return }
        let probe = PushSetupModel()
        await probe.checkCompanion(runtime: rt)
        guard runtime === rt else { return }   // another gateway was picked meanwhile
        (companionUpdateAvailable, companionInstalledVersion) = Self.companionKnown((companionUpdateAvailable, companionInstalledVersion), after: probe)
        if probe.companionRead { companionConnected = probe.heartbeat?.connected == true }
    }
    /// What is known of the gateway's companion after a check: what it found, or what was known before if it couldn't read the
    /// gateway. Taken for "not installed", one failed check ended the badges and had this app notify beside the Companion (#901).
    static func companionKnown(_ known: (update: Bool, version: String?), after check: PushSetupModel) -> (update: Bool, version: String?) {
        check.companionRead ? (check.updateAvailable, check.installedVersion) : known
    }

    enum AppTab: String, Hashable, CaseIterable, Sendable, Identifiable {
        var id: String { rawValue }
        case chats, dashboard, bots, files, sessions, cron, kanban, approvals, system, projects, status, settings

        var title: String {
            switch self {
            case .chats: return "Chats"
            case .dashboard: return "Home"
            case .bots: return "Bots"
            case .files: return "Files"
            case .sessions: return "Sessions"
            case .cron: return "Tasks"
            case .kanban: return "Board"
            case .approvals: return "Approvals"
            case .system: return "System"
            case .projects: return "Projects"
            case .status: return "Status"
            case .settings: return "Settings"
            }
        }

        var symbol: String {
            switch self {
            case .chats: return "bubble.left.and.bubble.right"
            case .dashboard: return "house.fill"
            case .bots: return "person.2.wave.2"
            case .files: return "folder"
            case .sessions: return "list.bullet.rectangle"
            case .cron: return "calendar.badge.clock"
            case .kanban: return "rectangle.split.3x1"
            case .approvals: return "checkmark.shield"
            case .system: return "server.rack"
            case .projects: return "folder.fill"
            case .status: return "waveform.path.ecg"
            case .settings: return "gear"
            }
        }

        /// The tab's name on this device: the Settings tab is More on the iPhone Duo and with stock bars on.
        func title(isDuo: Bool, stockBars: Bool = StockBars.enabled) -> String {
            StockBars.usesMore(isDuo: isDuo, enabled: stockBars) && self == .settings ? "More" : title
        }

        /// The tab's icon on this device: the Settings tab uses ellipsis.circle on the iPhone Duo and with stock bars on.
        func symbol(isDuo: Bool, stockBars: Bool = StockBars.enabled) -> String {
            StockBars.usesMore(isDuo: isDuo, enabled: stockBars) && self == .settings ? "ellipsis.circle" : symbol
        }

        /// Pages that exist only when the gateway has the plugin behind them.
        var needsPlugin: String? { self == .kanban ? "Kanban" : nil }
    }

    /// Pages the gateway cannot show right now: the Board without the kanban plugin (or with no
    /// gateway). They stay in the saved layout and come back when the plugin does.
    var hiddenTabs: Set<AppTab> { runtime?.kanban.isPresent == true ? [] : [.kanban] }

    /// Raised when the compose circle is tapped, and by `/new`: a fresh chat with that bot (nil: the one the list shows).
    /// The screen in front takes it (`takeNewChatRequest`). The bot counts for this one chat (#937).
    struct NewChatRequest { var profile: String? = nil; let id = UUID() }
    var newChatRequest: NewChatRequest? { didSet { if newChatRequest != nil { buttonAsked(for: .newChat) } } }
    /// "Start voice mode" (Siri, a Shortcut, the Action Button): the next new chat starts hands-free.
    var voiceModeRequested = false
    private var voiceModeRequestedAt: Date?
    /// The request stands for a moment only: asked with no chat list to answer it (the Mac's
    /// window closed), it must not start voice mode on whatever chat opens an hour later.
    var voiceModeWanted: Bool { voiceModeRequested && Date().timeIntervalSince(voiceModeRequestedAt ?? .distantPast) < 20 }
    /// The request goes to the new chat whose page opens, and no other chat gets it: until when it counts, or nil for none.
    func takeVoiceMode() -> Date? {
        guard voiceModeRequested else { return nil }
        defer { voiceModeRequested = false }
        return voiceModeWanted ? voiceModeRequestedAt?.addingTimeInterval(20) : nil
    }
    func requestVoiceMode(profile: String? = nil) {
        #if os(macOS)
        if lock.isLocked { voiceAskedAtLock = (profile, .now); return }
        #endif
        voiceModeRequested = true
        voiceModeRequestedAt = Date()
        askForNewChat(profile: profile)
    }
    #if os(macOS)
    /// Voice mode asked for while the app was locked (Siri, a Shortcut): no chat is made and no microphone opened behind the lock.
    @ObservationIgnored private var voiceAskedAtLock: (profile: String?, at: ContinuousClock.Instant)?
    /// The lock has opened: what was asked for at it starts now. Only for a minute, so the microphone doesn't open by itself
    /// long after.
    func lockOpened(at now: ContinuousClock.Instant = .now) {
        coverGone(at: now)
        guard let ask = voiceAskedAtLock else { return }
        voiceAskedAtLock = nil
        if now - ask.at < .seconds(60) { requestVoiceMode(profile: ask.profile) }
    }
    #endif
    /// A new chat from Siri or a Shortcut, with the bot named or the default one (#310).
    func requestNewChat(profile: String?) { askForNewChat(profile: profile) }

    /// A new chat asked for before the chat list may be there to start it, when, and the bot named for it.
    struct NewChatAsk: Equatable { let at: Date; let profile: String? }
    private(set) var newChatAsk: NewChatAsk?
    private func askForNewChat(profile: String?) {
        selectedTab = .chats
        chatAsked = true
        dropButtonRequests()
        newChatAsk = NewChatAsk(at: Date(), profile: profile)
    }
    /// The new chat asked for, for the chat list to start now; nil when there is none. Whoever takes it clears it. It waits
    /// for the list to be made and for a gateway, 20 seconds at most, and is dropped when another page is in front by
    /// then, with the voice mode asked for beside it: no blank chat and no voice mode starts by itself later.
    func takeNewChat(gatewayUp: Bool, now: Date = Date()) -> NewChatAsk? {
        guard let ask = newChatAsk else { return nil }
        guard selectedTab == .chats, now.timeIntervalSince(ask.at) < 20 else {
            dropNewChatAsk()
            return nil
        }
        guard gatewayUp else { return nil }
        newChatAsk = nil
        return ask
    }
    private func dropNewChatAsk() {
        guard newChatAsk != nil else { return }
        newChatAsk = nil
        voiceModeRequested = false
    }

    /// Words a Shortcut carries into the fresh chat it opens ("Ask in a New Chat", #875): sent
    /// as its first message when sendImmediately, else left in the composer.
    struct NewChatHandoff { var text: String; var sendImmediately: Bool }
    private var newChatHandoff: NewChatHandoff?
    private var newChatHandoffAt: Date?
    /// The carried words, taken once and only for the request that set them: asked with no chat
    /// list to answer it (the Mac's window closed), they must not fill whatever chat opens an
    /// hour later — the same moment rule `voiceModeWanted` keeps.
    func takeNewChatHandoff() -> NewChatHandoff? {
        defer { newChatHandoff = nil; newChatHandoffAt = nil }
        guard let handoff = newChatHandoff, Date().timeIntervalSince(newChatHandoffAt ?? .distantPast) < 20 else { return nil }
        return handoff
    }
    /// A new chat from the "Ask in a New Chat" Shortcut (#875): the lane Siri's New Chat takes (`askForNewChat`), with
    /// the trimmed text waiting in the composer or going out at once.
    /// Under the lock's cover no chat is made and no word goes into one: the words wait until the cover has gone
    /// (`coverGone`).
    func requestNewChat(profile: String?, message: String, sendImmediately: Bool) {
        if lock.isCovered { newChatAskedUnderCover = (profile, message, sendImmediately, .now); return }
        newChatHandoff = NewChatHandoff(text: message, sendImmediately: sendImmediately)
        newChatHandoffAt = Date()
        askForNewChat(profile: profile)
    }
    /// A new chat with a Shortcut's words, asked for while the lock's cover was up.
    @ObservationIgnored private var newChatAskedUnderCover: (profile: String?, message: String, sendImmediately: Bool, at: ContinuousClock.Instant)?
    /// The lock's cover has gone: the new chat asked for under it opens now with its words, if it was asked for less than a
    /// minute ago. Later, nothing opens by itself.
    func coverGone(at now: ContinuousClock.Instant = .now) {
        guard !lock.isCovered, let ask = newChatAskedUnderCover else { return }
        newChatAskedUnderCover = nil
        if now - ask.at < .seconds(60) { requestNewChat(profile: ask.profile, message: ask.message, sendImmediately: ask.sendImmediately) }
    }

    /// One of the recent chats, from Siri, a Shortcut or Spotlight (#310), or from Home's Pick up
    /// (#378), which comes back to Home when the chat closes. `reopening`: the chat left open, opened again at launch.
    func openStoredChat(id: String, profile: String?, title: String? = nil, returningTo back: AppTab? = nil, reopening: Bool = false) {
        selectedTab = .chats
        if !reopening { chatAsked = true }
        pendingRoute = PendingRoute(connectionID: runtime?.connection.id, storedSessionID: id, profile: profile?.isEmpty == false ? profile : nil,
                                    title: title, returnTab: back)
    }

    /// Next (+1) or previous (−1) chat in the list, from the Mac's Chat menu.
    struct ChatStepRequest { let direction: Int; let id = UUID() }
    var chatStepRequest: ChatStepRequest?
    /// The compose circle held down: the full New Message sheet instead of a fresh chat.
    var newChatSheetRequest: UUID? { didSet { if newChatSheetRequest != nil { buttonAsked(for: .newMessage) } } }
    /// The mic circle beside it (or a bot picked under it): a fresh chat with that bot (nil:
    /// the selected one), straight into voice mode (#237).
    struct VoiceChatRequest { let profile: String?; let id = UUID() }
    var voiceChatRequest: VoiceChatRequest? { didSet { if voiceChatRequest != nil { buttonAsked(for: .voiceChat) } } }

    /// These three, which a button asks for on the tab in front: whoever asks for another tab goes there first.
    private enum ButtonRequest { case newChat, newMessage, voiceChat }
    @ObservationIgnored private var buttonAskedAt = Date.distantPast
    /// The newest counts: the other two are dropped, and a new chat Siri asked for that still waits.
    private func buttonAsked(for request: ButtonRequest) {
        buttonAskedAt = Date()
        chatAsked = true
        dropButtonRequests(but: request)
        dropNewChatAsk()
    }
    /// What a button asked for, for the page that answers on `tab` to do now; nil when another tab is in front. The page may
    /// be made only after the tap, so the chat list also looks as it appears. Whoever takes a request clears it, another tab
    /// drops it, and so do 20 seconds (the Mac's window closed, then opened again): one tap opens one chat, and none opens by
    /// itself later.
    private func take<Request>(_ request: Request?, on tab: AppTab, now: Date) -> Request? {
        guard let request, selectedTab == tab else { return nil }
        dropButtonRequests()
        return now.timeIntervalSince(buttonAskedAt) < 20 ? request : nil
    }
    /// Only what is set is written: every write runs whoever reads it again, also nil over nil.
    private func dropButtonRequests(but kept: ButtonRequest? = nil) {
        if kept != .newChat, newChatRequest != nil { newChatRequest = nil }
        if kept != .newMessage, newChatSheetRequest != nil { newChatSheetRequest = nil }
        if kept != .voiceChat, voiceChatRequest != nil { voiceChatRequest = nil }
    }
    func takeNewChatRequest(on tab: AppTab, now: Date = Date()) -> NewChatRequest? { take(newChatRequest, on: tab, now: now) }
    func takeNewChatSheetRequest(now: Date = Date()) -> Bool { take(newChatSheetRequest, on: .chats, now: now) != nil }
    func takeVoiceChatRequest(now: Date = Date()) -> VoiceChatRequest? { take(voiceChatRequest, on: .chats, now: now) }
    /// The tab the compose circle was tapped on when that was not Chats: the chat opens on
    /// Chats, and that tab comes back once the chat (or the sheet) is closed. Cleared by any
    /// other way of opening a chat and by a tap on the bar.
    var composeReturnTab: AppTab?
    /// The bot whose page is open on Bots, if any; that page sets and clears it. It can stay open behind another tab, so ask
    /// `botInFront` (#937).
    var composeProfile: String?
    /// The bots' pages that are up, in the order they appeared: across a fold the new one comes before the old one goes (#1098).
    @ObservationIgnored var botPages: [(page: UUID, bot: String)] = [] { didSet { composeProfile = botPages.last?.bot } }
    /// The bot whose page is in front, if any, so compose there starts a chat with that bot.
    var botInFront: String? { selectedTab == .bots ? composeProfile : nil }
    /// The custom tab bar hides while a chat is open on the Chats tab (path-driven, instant)…
    var chatsPathOpen = false
    /// How far an interactive back swipe has pulled the chat away (0 to 1): while the bar is
    /// hidden for that chat, it slides in by this much, so it tracks the finger like the
    /// system's bars and goes back out when the swipe is cancelled (2026-10-11).
    var popProgress: CGFloat = 0
    /// The morph prototype's bar (drawn outside the stacks) asks the open chat for one of its
    /// actions, or the Chats list for one of its own; each carries an id so repeats are seen.
    struct ChatRequest: Equatable { enum Kind { case back, profile, rename, context, newChat, close }; let id = UUID(); let kind: Kind; init(_ kind: Kind) { self.kind = kind } }
    var chatRequest: ChatRequest?
    /// "All Models…" in a model menu (#401): the menu closes as it is picked, so the list is opened by whatever shows
    /// that chat (its page, or the bot card over it), which clears this as it does.
    var modelChooser: ModelChooserRequest?
    struct ChatListRequest: Equatable { enum Kind { case newBot, manageProjects, selectChats, selectDone, selectMove, selectArchive, selectDelete }; let id = UUID(); let kind: Kind; init(_ kind: Kind) { self.kind = kind } }
    var chatListRequest: ChatListRequest?
    /// Select mode on the Chats list, while the morph bar is over it: the bar draws Done, the count
    /// and the selection's actions in its own capsules and asks the list for them
    /// (`chatListRequest`). The list's own toolbar items sat under the bar's, Done under the bot
    /// circle and the actions under + and the filters, and could not be reached (#408).
    struct ChatsSelect: Equatable { var title: String; var canAct: Bool; var canMove: Bool }
    var chatsSelect: ChatsSelect?
    /// The other root pages' bar actions, asked for by the morph prototype's bar; each page
    /// answers its own.
    struct PageRequest: Equatable {
        enum Kind { case botsNewBot, filesHome, filesToggleHidden, filesUpload, projectsNew, boardNew, boardNudge, boardRefresh, sessionsAdvanced, cronNew }
        let id = UUID(); let kind: Kind; init(_ kind: Kind) { self.kind = kind }
    }
    var pageRequest: PageRequest?
    /// Files' hidden-files switch, mirrored for the bar's icon.
    var filesShowHidden = false
    #if os(iOS)
    /// Each root page's pull-to-refresh state, for the bar's title capsule to host the wheel.
    var pullStates: [AppTab: PullRefreshState] = [:]
    #endif
    /// The bot a new chat starts with (`NewChatBot`). It goes by the tab in front, so whoever leaves that tab for the new chat
    /// asks first.
    var newChatBot: String? {
        let list = selectedTab == .chats ? runtime.flatMap { ChatListPrefs.shared.listed($0).bot }.map(ListBot.one) : nil
        return NewChatBot.bot(inFront: chatInFront?.profileName ?? botInFront, list: list, selected: runtime?.selectedProfile)
    }
    /// New Chat With, on the Chats tab from whichever tab is in front.
    func askForNewChatSheet() {
        newChatSheetBot = newChatBot
        if selectedTab != .chats { selectedTab = .chats }
        newChatSheetRequest = UUID()
    }
    /// The bot by the same rule as the sheet was asked for: it offers that bot's projects until one is picked in it.
    private(set) var newChatSheetBot: String?

    /// The bot the bar's face shows. On the Chats tab the one its list shows, whatever chat is open. With every bot listed,
    /// and on the other tabs, the selected one, as follows. Opening a chat selects that chat's bot, and the
    /// list goes back to the default bot once the chat is gone: while the chat covers the list
    /// the chip shows the bot it will come back to, not the drifted one (the chip read one
    /// colour through the swipe back and switched after it, 2026-10-12). With the chat
    /// beside the list (two columns, the Mac) the list in view is the chat's bot's, so the chip
    /// is too: it showed the default bot over another bot's chats there.
    var listChipProfile: String? {
        guard let rt = runtime else { return nil }
        if selectedTab == .chats, let bot = ChatListPrefs.shared.listed(rt).bot { return bot }
        if chatCoversList, let chat = visibleChat, rt.selectedProfile == chat.profileName, let d = rt.defaultProfile { return d }
        return rt.selectedProfile
    }
    /// A chat stands over the list (one column: the phone, the closed Duo, a narrow window)
    /// rather than in a column of its own.
    private var chatCoversList: Bool {
        #if os(macOS)
        false
        #else
        !wideLayout && !chatsSplit
        #endif
    }
    /// …and while any view marked `hidesTabBar()` is on screen on that tab. Counted per tab: a
    /// tap on the bar as it slides away switches tabs, and the new tab must show it again while
    /// the old one keeps its chat open.
    var tabBarHiders: [AppTab: Int] = [:]
    /// Whether each tab shows its root page (reported by the root views). Tapping the selected
    /// tab while deeper in it bumps `popToRoot`, which re-creates that tab at its root.
    var tabAtRoot: [AppTab: Bool] = [:]
    var popToRoot: [AppTab: Int] = [:]
    /// Bumped by the bar's Back on a pushed page: the tab's stack pops one page.
    var popOne: [AppTab: Int] = [:]
    /// Bumped on every tap of the already-selected tab (root or not): lists scroll to the top.
    var tabReselected: [AppTab: Int] = [:]
    /// A keyboard is up somewhere: the bar hides rather than floating over it.
    var keyboardUp = false
    var tabBarHidden: Bool { (selectedTab == .chats && chatsPathOpen && !wideLayout) || (tabBarHiders[selectedTab] ?? 0) > 0 || keyboardUp }
    /// Chats and rooms pushed on the Chats tab's one-column stack, counted while on screen.
    /// A pop empties the path the moment the swipe is let go (or Back is tapped), half a
    /// second before the chat has slid away; the bar's reserved size snapping back right then
    /// re-laid out the chat under the finger (the thread bounced, 2026-10-11). The bar's
    /// slide still starts with the path; the room it takes waits for the chat to be gone.
    var chatsOnScreen = 0
    /// Of those, group chats: they keep their own header, and the morph bar steps aside.
    var roomsOnScreen = 0
    /// Whether the pages make room for the custom floating bar along their edge right now.
    var tabBarReserved: Bool { !StockBars.usesMore(isDuo: isDuo) && !tabBarHidden && !(selectedTab == .chats && !wideLayout && chatsOnScreen > 0) }
    /// `tabBarReserved` with no keyboard up: the room the custom bar takes at rest. A chat's message bar rests above it and rides
    /// the keyboard from there (#777), so its rest place doesn't switch as the keyboard comes and goes.
    var tabBarReservedAtRest: Bool {
        let hidden = (selectedTab == .chats && chatsPathOpen && !wideLayout) || (tabBarHiders[selectedTab] ?? 0) > 0
        return !StockBars.usesMore(isDuo: isDuo) && !hidden && !(selectedTab == .chats && !wideLayout && chatsOnScreen > 0)
    }

    /// `store`: the saved gateways, `lock`: the app's own lock (tests give their own).
    init(store: ConnectionStore = ConnectionStore(), lock: AppLock = AppLock()) {
        self.store = store
        self.lock = lock
        rememberedSignIn = RememberedSignInCoordinator(vault: store.remembered)
        rememberedSignIn.canPromptNow = { [weak self] in self?.canAskForSignInNow ?? false }
        // Settings, looks and gateways through the person's iCloud (it reads nothing until the
        // next turn of the run loop, when this model exists).
        #if DEBUG
        DemoMode.addGateway(to: store)
        // `-vory-demo`: start on the built-in demo gateway (#392), before the welcome screen has its button.
        if ProcessInfo.processInfo.arguments.contains("-vory-demo") { store.activeConnectionID = GatewayConnection.demoID }
        #endif
        // What an older build kept of the demo, gone before anything reads it (#493); not while a demo runs.
        DemoTraces.sweepAtLaunch(store: store)
        // What a demo ended with the app showed outside it, its cards and notifications (#632); with a demo in use too,
        // since none of them can be this process's.
        DemoLeftovers.sweepAtLaunch()
        #if os(iOS)
        selectedTab = Self.initialLaunchTab(defaults: .standard, hiddenTabs: [.kanban])
        if DuoDeviceMemory.shared.isRemembered {
            let launchGeo = DuoDeviceMemory.shared.launchGeometry()
            if launchGeo.seeded, StatusStrip.side(of: launchGeo.safeArea) != nil {
                tabBarVertical = true
            }
        }
        // A context this phone last sent may still name the demo, which went with the app (#502): sent afresh once the
        // Watch link is up.
        WatchSync.shared.launched(store: store)
        #endif
        // The bots' own names (#315) before anything reads a label.
        BotNames.install()
        CloudSync.shared.start(store: store)
        NotificationCenter.default.addObserver(forName: .hermesPushRegistrationNeedsSync, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, let rt = self.runtime, !rt.isEphemeral else { return }
                await self.push.syncRegistration(runtime: rt)
            }
        }
        // The demo asks for notifications on its first message (#501, a product call): its replies and approvals are local
        // notifications, and nothing else in it asks. The system's question only, while it has not been answered; nothing
        // is registered anywhere (`PushRegistrar` refuses the demo).
        NotificationCenter.default.addObserver(forName: .hermesMessageSent, object: nil, queue: .main) { [weak self] n in
            let chat = n.object as? ChatSession
            Task { @MainActor in await self?.messageSent(on: chat) }
        }
        // A deleted bot's chat goes back to the list, and only its own. Here, not in a view: Bots can be the tab in front.
        // The Mac's window has its path itself.
        NotificationCenter.default.addObserver(forName: .hermesBotDeleted, object: nil, queue: .main) { [weak self] n in
            guard let bot = n.userInfo?["name"] as? String, let connectionID = n.userInfo?["connectionID"] as? UUID else { return }
            let sender = n.object as? GatewayRuntime
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.showsChat(of: bot, connectionID: connectionID, path: self.chatPath) { self.chatPath = NavigationPath() }
                if let again = BotDelete.needsList(self.runtime, after: sender, on: connectionID) {
                    // Once everyone has heard of it: a chat that doesn't know its bot goes by the current one.
                    Task { BotDelete.takeOff(bot, from: again); await again.loadProfiles() }
                }
            }
        }
        #if os(iOS)
        // Started while the phone was locked (a watch message, a notification, the backup task),
        // the app could not read which gateways have a remembered sign-in, nor delete one an
        // iCloud change forgot: it can once the phone is unlocked. Coming to the front reads
        // them too (VoryApp).
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.store.remembered.reload()
                await self.gatewaysReadable()
                await self.signInAgainIfExpired()
            }
        }
        // A runtime started away (a launch in the background) is in front once the app is.
        AwayAtLaunch.clearOnActive { [weak self] in self?.runtime }
        // Whether this is a test build, for Troubleshooting's test-build rows (the tour's replay, Screen layout): asked at
        // launch, and again each time the app comes to the front while the answer is still no (#532: a launch in the
        // background could find the App Store unable to answer, and the rows stayed away).
        Task { [weak self] in await self?.testBuildFlag.refresh() }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.testBuildFlag.refresh()
                // A saved list a launch couldn't read for another reason than the lock, tried again in front.
                await self?.gatewaysReadable()
            }
        }
        #elseif os(macOS)
        // The Mac's Keychain is open with the session, so a list it couldn't read is tried again each time the app comes
        // forward, not left on the waiting screen until a relaunch.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.gatewaysReadable() }
        }
        #endif
    }

    /// The saved gateways read again, once the Keychain can be read after a launch that couldn't (a phone still locked
    /// after a restart): then iCloud's pass runs and the gateway in use connects, as at a launch.
    func gatewaysReadable() async {
        let installIDWasUnreadable = push.isInstallIDUnreadable
        let installIDReady = push.reloadInstallIDIfUnreadable()
        let reloaded = store.reloadIfUnreadable()
        #if os(iOS)
        if !store.isUnreadable { WatchSync.shared.flushIfNeeded() }
        #endif
        if installIDWasUnreadable, installIDReady, let rt = runtime, !rt.isEphemeral {
            await push.syncRegistration(runtime: rt)
        }
        guard reloaded else { return }
        CloudSync.shared.syncNow()
        await activateSavedConnection()
    }

    var hasConnections: Bool { !store.connections.isEmpty || store.demo != nil }
    /// A gateway of the person's own (the demo is not one): what the Companion prompt and the notifications card are
    /// for (#494: the demo used both up, and a gateway added after it was never offered them).
    var hasOwnGateway: Bool { !store.connections.isEmpty }

    // MARK: Demo mode (#392)

    // MARK: The welcome tour again (#487)

    /// A test build (`TestBuild.checkHere`): TestFlight's or Xcode's, never the App Store's. The one flag every
    /// test-build row in Settings › Troubleshooting reads (Replay the welcome tour, Screen layout). False until the App
    /// Store (or the receipt) has said; asked again while it's no (`TestBuildFlag`).
    var testBuild: Bool { testBuildFlag.value }
    let testBuildFlag = TestBuildFlag()
    /// The tour is being replayed over the app (`TourReplayView`).
    var replayingTour = false

    /// Whether "Try a demo" can start it here: always, unless the demo is already running. Onboarding (#388) and the first
    /// screen's button ask this and call `startDemo()`, and nothing else of the demo.
    var demoAvailable: Bool { !isInDemo }
    /// The demo is the gateway in use.
    var isInDemo: Bool { store.demo != nil }

    /// Switches to the demo: the built-in gateway with its bots and chats, no server and no network. The saved gateway in
    /// use, if any, stops and stays saved; `endDemo()` brings it back.
    func startDemo() async {
        guard demoAvailable else { return }
        await activate(.demo)
    }

    /// Leaves the demo: its runtime stops (its files for the moment go with it), its looks go, and the saved gateway that
    /// was in use comes back, or the first screen when there is none. With `next`, that gateway comes in its place: another
    /// one picked while the demo runs leaves it this way too (`activate`, #632).
    func endDemo(then next: GatewayConnection? = nil) async {
        guard isInDemo else { return }
        // A voice session in one of its chats ends first (#392): left up, its script ran on over the stopped runtime, the
        // Mac's voice window stayed, and a change of its state could raise a card after the ones taken away below.
        if HandsFreeSession.shared.chat?.runtime.isEphemeral == true { HandsFreeSession.shared.end() }
        // What it showed outside the app goes too: its turns' Live Activities and its notifications; and its drafts.
        DemoLeftovers.takeAway()
        ComposerDrafts.forgetDemo(runtime)
        ChatViewMemory.forgetWords()
        await deactivate()
        DemoTraces.sweep()
        DemoTraces.sweepKeychain(store: store)
        store.leaveDemo()
        #if os(iOS)
        // The Watch is told at once that the demo is over (#502), with a gateway in use or none: with none, nothing
        // else would send it a context, and the one it has would still name the demo.
        WatchSync.shared.push(store: store)
        #endif
        if let c = next ?? store.active { await activate(c) }
        // The extensions' and the Watch's copy of the looks, if a change of the person's own was held back meanwhile (#494).
        BotLooksMirror.mirrorIfOwed()
    }

    #if DEBUG
    /// `-vory-show-signin`: the gateway in use is treated as needing a sign-in, so the banner
    /// and the sheet can be looked at without signing anything out.
    static let forceSignIn = ProcessInfo.processInfo.arguments.contains("-vory-show-signin")
    #endif

    /// Saved gateways waiting for a sign-in on this device, asked for one at a time by the
    /// sheet at the root: set after a restore, and by the Sign In banner.
    var signInPrompt: [GatewayConnection] = []

    /// The gateway in use, when this device cannot use it until it signs in: it came back
    /// from iCloud without its sign-in, or the gateway turned the session down.
    var needsSignIn: GatewayConnection? {
        #if DEBUG
        if Self.forceSignIn, let c = runtime?.connection ?? store.active { return c }
        #endif
        if let rt = runtime {
            if rt.connection.lacksCredentials(rt.secrets) { return rt.connection }
            if case .authRejected = rt.socketState { return rt.connection }
            return nil
        }
        guard let c = store.active, c.lacksCredentials(store.secrets(for: c.id)) else { return nil }
        return c
    }

    /// A message sent (#501): the demo's notification question goes with a message on the app's own demo runtime only. A
    /// tour replayed while the demo is on runs its chat on an ephemeral runtime of its own, and its Send asked the system's
    /// question in the middle of the tour.
    func messageSent(on chat: ChatSession?) async {
        guard isInDemo, let rt = runtime, let chat, chat.runtime === rt else { return }
        await askForDemoNotifications()
    }

    /// The system's notification question, while it has not been answered (#501): asked on the demo's first message. One
    /// at a time: the settings' read can take seconds (after a boot, more than ten), and a second message sent meanwhile
    /// found them undetermined too and asked again.
    func askForDemoNotifications() async {
        guard !askingDemoNotifications else { return }
        askingDemoNotifications = true
        defer { askingDemoNotifications = false }
        #if DEBUG
        if let ask = Self.demoNotificationsAskForTests { await ask(); return }
        #endif
        await push.refreshAuthorization()
        if push.authorization == .notDetermined { _ = await push.requestAuthorization() }
    }
    @ObservationIgnored private var askingDemoNotifications = false
    #if DEBUG
    /// The units' gateway in use, on a wire of their own (#936). DEBUG only, checked absent from Release at each cut.
    func takeForTests(_ rt: GatewayRuntime?) { runtime = rt }
    /// The tests' stand-in for the system's question (#501), which in the unit-test host would put an alert up that
    /// nothing answers; it can take its time, as the system's can. DEBUG only, checked absent from Release at each cut.
    nonisolated(unsafe) static var demoNotificationsAskForTests: (() async -> Void)?
    /// The units' stand-in for `activate`'s runtime (#632): set, a gateway past the demo's guard is handed to it and no
    /// runtime starts, so nothing connects and nothing is written. DEBUG only, checked absent from Release at each cut.
    static var activateStandInForTests: ((GatewayConnection) -> Void)?
    /// The units' gateway in use, one that was never started: nothing connects on its own. DEBUG only.
    func useForTests(_ rt: GatewayRuntime?) { runtime = rt }
    /// #708: activateSavedConnection returned at the unit-test host's guard. DEBUG only.
    @ObservationIgnored private(set) var savedConnectionSkipped = false
    #endif

    func activateSavedConnection() async {
        guard !Self.isUnitTestHost else {
            #if DEBUG
            savedConnectionSkipped = true
            #endif
            return
        }
        if let c = store.active { await activate(c) }
    }

    /// The app as the host the unit tests run inside: it connects no saved gateway (#494). A used simulator's saved gateway
    /// came back with the host, and its runtime wrote the person's stores (the widgets' snapshot, the chat list's settings
    /// as it switched the demo's off) while the tests read them: the demo's no-trace checks failed on a used simulator and
    /// passed on a fresh one. The UI tests launch the app as itself, which this leaves alone. A test hook, so DEBUG only:
    /// a Release build never reads the test runner's variable (checked at each cut).
    #if DEBUG
    nonisolated static let isUnitTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #else
    nonisolated static let isUnitTestHost = false
    #endif

    /// Whether Face ID may be asked for now, for a remembered sign-in: the app in front and its
    /// own lock not up (the lock asks for Face ID itself, and two prompts would collide).
    var canAskForSignInNow: Bool {
        guard !lock.isLocked else { return false }
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #else
        return NSApplication.shared.isActive
        #endif
    }

    /// Back in front, or unlocked, with the gateway in use refusing its session because it
    /// turned the refresh token down: the remembered sign-in gets its go now, if it could not
    /// while the app was away or locked. A socket refused for another reason is left to the
    /// person (see `RememberedSignInCoordinator.signInAgainOnReturn`).
    ///
    /// One run at a time: an unlock into the app sends both the protected-data notification and the scene's return,
    /// and two runs would race two remembered sign-ins (two Face ID prompts). A call while one runs waits for it.
    func signInAgainIfExpired() async {
        if let running = signInAgainRun { await running.value; return }
        let run = Task { @MainActor [weak self] in
            await self?.signInAgainOnce()
            self?.signInAgainRun = nil
        }
        signInAgainRun = run
        await run.value
    }

    /// The run `signInAgainIfExpired` holds while it goes.
    @ObservationIgnored private var signInAgainRun: Task<Void, Never>?

    private func signInAgainOnce() async {
        guard let rt = runtime else { return }
        if rt.connection.hasAccessHeaders, !rt.secrets.access.isConfigured {
            guard let saved = store.secretsIfReadable(for: rt.connection.id) else { return }
            var merged = rt.secrets
            merged.access = saved.access
            await rt.replaceSecrets(merged)
        }
        guard runtime === rt, let renewed = await rememberedSignIn.signInAgainOnReturn(rt), runtime === rt else { return }
        await rt.replaceSecrets(renewed)
    }

    /// Whether the Sign In sheet can offer Face ID for this gateway.
    func canSignInWithRemembered(_ c: GatewayConnection) -> Bool {
        rememberedSignIn.decision(for: c, asked: true) == .useRemembered
    }

    /// The Sign In sheet's Face ID button: the remembered sign-in, asked for by the person.
    func signInWithRemembered(_ c: GatewayConnection) async throws {
        guard let existing = store.secretsIfReadable(for: c.id) else { throw ConnectionStoreError.secretsUnreadable }
        let renewed = try await rememberedSignIn.signInWithRemembered(c, access: existing.access)
        if let rt = runtime, rt.connection.id == c.id {
            await rt.replaceSecrets(renewed)
        } else {
            store.saveSecrets(renewed, for: c.id)
            if store.activeConnectionID == c.id { await activate(c) }
        }
        NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
    }

    func activate(_ connection: GatewayConnection) async {
        // Another gateway while the demo runs (Settings › Gateways and Status, the chat list's Switch gateway, a handoff, a gateway
        // saved or signed in to): the demo is left as Leave demo leaves it, its cards, notifications, drafts and traces
        // going with it (#632), then that gateway comes. Setting the gateway in use alone dropped the demo with all of
        // those left. `endDemo` activates once the demo is gone, so this never comes back here.
        if isInDemo, !connection.isDemo { await endDemo(then: connection); return }
        #if DEBUG
        // The units' stand-in for what follows (#632's): a runtime started here would connect and write the widgets' snapshot.
        if let standIn = Self.activateStandInForTests { standIn(connection); return }
        #endif
        if let rt = runtime {
            if rt.connection.id == connection.id { return }
            await rt.stop()
        }
        store.activeConnectionID = connection.id
        // What was known of the last gateway's Companion isn't this one's: a check that fails here would keep it.
        companionUpdateAvailable = false; companionInstalledVersion = nil
        // The demo's bots wear its looks while it runs, in memory only.
        DemoLooks.set(on: connection.isDemo)
        // Bots' looks are this gateway's own from here, else the ones from before (#573).
        BotLookGateway.current = connection.id
        ChatListPrefs.shared.inDemo = connection.isDemo
        // The demo (#392) runs on its own gateway inside the app, and registers nowhere for push.
        let rt = GatewayRuntime(connection: connection, store: store, transport: connection.isDemo ? .demo(DemoGateway()) : .network)
        // The chat list's bot and project are this gateway's own from here.
        ChatListPrefs.shared.open(connection.id, selected: rt.selectedProfile)
        if !rt.isEphemeral { rt.pushRegistrar = push }
        rt.cardNotifier = LocalCardNotifier()
        #if os(iOS)
        // The Live Activity, passed on to a Watch that has the chat open (#387): a turn starting or ending and its cards
        // changing tell the Watch, which then reads instead of asking every few seconds.
        rt.activityReporterFactory = { WatchTurnRelay(inner: LiveActivityController()) }
        #else
        rt.activityReporterFactory = { MenuBarTurnReporter() }   // the menu-bar item is the Mac's Live Activity
        #endif
        rt.onSnapshotPublished = { _ in WidgetCenter.shared.reloadAllTimelines() }
        #if os(iOS)
        // Started in the background (no scene to say so): away until the app is active.
        rt.isAway = AwayAtLaunch.startsAway(UIApplication.shared.applicationState)
        // Back from away, the chats catch up just after the return's first frame (#371).
        rt.scheduleCatchUp = { AfterFirstFrame.run($0) }
        #endif
        // A session that runs out for good signs in again by itself, after Face ID, when this
        // device remembers the gateway's sign-in; otherwise the person is asked, as before.
        rt.signInAgain = { [weak self] c, s in await self?.rememberedSignIn.signInAgain(c, access: s.access) }
        rt.wordsCameBack = ComposerDrafts.comeBack
        runtime = rt
        ChatGoals.shared.attach(rt)
        activationError = nil
        await rt.start()
        // The demo registers nowhere (#501, and `PushRegistrar` refuses it too).
        if !connection.isDemo { await push.registerForRemoteNotificationsIfAuthorized() }
        #if os(iOS)
        WatchSync.shared.push(store: store)
        #endif
    }

    /// `vory://chat/<stored id>[?profile=<bot>]` from a widget, the Live Activity or a
    /// complication; `vory://chats` just lands on the list.
    func open(_ url: URL) {
        guard url.scheme == "vory" else { return }
        if url.host == "home" {
            // From the Overview widget: Home when it is on the bar, else Chats.
            selectedTab = Self.homeURLTarget(defaults: .standard, isDuo: isDuo)
            return
        }
        if url.host == "voice" {
            // From the Live Activity's End: voice mode ends, the app stays where it is.
            #if os(iOS)
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "action" })?.value == "end" {
                HandsFreeSession.shared.end()
            }
            #endif
            return
        }
        selectedTab = .chats
        if url.host == "chat", let id = url.pathComponents.dropFirst().first {
            let profile = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profile" }?.value
            // A link without its bot stays without one: the chat's owner is then asked of the
            // gateway when it opens, rather than taken from whichever bot is selected.
            pendingRoute = PendingRoute(connectionID: runtime?.connection.id, storedSessionID: id, profile: profile?.isEmpty == false ? profile : nil)
            chatAsked = true
        }
        // From the Live Activity's Approve / Deny: open the chat on its card and apply the choice.
        if url.host == "approval", var r = PendingRoute(approvalURL: url) {
            r.connectionID = runtime?.connection.id
            pendingRoute = r
            chatAsked = true
            Task { await ensureConnection(for: r) }
        }
    }

    /// A "Messaged X" notice was tapped: X's own chat (its Bot Chat session) opens read-only.
    /// X is a routing alias; it matches a profile by name or display name. The session is the
    /// one titled Bot Chat among X's recent chats, the newest if there are several.
    func openBotChat(_ handle: String) async -> String? {
        guard let rt = runtime else { return "Not connected." }
        let key = BotDelivery.key(handle)
        guard let profile = rt.profiles.first(where: { BotDelivery.key($0.name) == key || BotDelivery.key($0.label) == key }) else {
            return "No bot called \(handle) on this gateway."
        }
        do {
            // The gateway names each profile's Bot Chat itself (profiles.list → canonical_session,
            // the live tip of the lineage), which is how the companion finds it too. The recent
            // list is the fallback for a gateway without that field, then a title search.
            var storedID: String?
            if let r = try? await rt.rpc("profiles.list"), let rows = r["profiles"]?.arrayValue {
                for row in rows where row["name"]?.stringValue == profile.name {
                    if let cs = row["canonical_session"], !cs.isNull {
                        storedID = cs["resolved_id"]?.stringValue ?? cs["id"]?.stringValue
                    }
                }
            }
            if storedID == nil {
                let r: SessionListResponse = try await rt.api.get("/api/sessions", query: [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: "100")], profile: profile.name)
                let own = r.sessions.filter { ($0.profile ?? profile.name) == profile.name }
                storedID = (own.first { $0.title == "Bot Chat" } ?? own.first { ($0.title ?? "").localizedCaseInsensitiveContains("bot chat") })?.id
            }
            if storedID == nil, let r: SessionListResponse = try? await rt.api.get("/api/sessions/search", query: [URLQueryItem(name: "q", value: "Bot Chat")], profile: profile.name) {
                storedID = r.sessions.first { $0.title == "Bot Chat" }?.id
            }
            guard let sid = storedID else { return "\(profile.label) has no Bot Chat yet. Its first bot-to-bot message creates one." }
            var route = PendingRoute(connectionID: rt.connection.id, storedSessionID: sid, profile: profile.name)
            route.kind = "readonly"
            selectedTab = .chats
            pendingRoute = route
            return nil
        } catch { return "Could not list \(profile.label)'s chats: \(error.localizedDescription)" }
    }

    func deactivate() async {
        await runtime?.stop()
        runtime = nil
        // What was known of its Companion goes with it.
        companionUpdateAvailable = false; companionInstalledVersion = nil
        DemoLooks.set(on: false)
        BotLookGateway.current = nil
        ChatListPrefs.shared.inDemo = false
        ChatGoals.shared.attach(nil)
    }

    /// Back to the first screen on this device, as if Vory had just been installed: every saved
    /// gateway and sign-in, every setting, every bot look. The gateway is told to stop sending
    /// here first. Chats and bots live on the gateway and are not touched. What is in iCloud
    /// stays (Restore brings it back) unless `eraseCloud` asks for that too.
    func resetApp(eraseCloud: Bool) async {
        let sync = CloudSync.shared
        sync.suspended = true
        await push.removeEverywhere(runtime: runtime)
        await deactivate()
        for c in store.connections { store.delete(id: c.id) }
        if eraseCloud { sync.eraseCloud() } else { sync.removeOwnDeviceEntry() }
        // What the extensions and widgets read, and the last notification's breadcrumb.
        Keychain.delete(account: BotLooks.account)
        Keychain.delete(account: WidgetSnapshot.account)
        Keychain.delete(account: "push.nse.last")
        BotAvatarStore.removeAllPhotos()
        TranscriptCache.clearAll()
        ChatViewMemory.forgetWords()
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
        lock.isEnabled = false
        selectedTab = .chats
        pendingRoute = nil
        bringingUp = nil
        comingChat = nil
        newChatAsk = nil
        openTries = [:]
        lastChatsPage = nil
        chatAsked = false
        shownPages.removeAll()
        visibleChat = nil
        stillNotifies = nil
        companionUpdateAvailable = false
        companionInstalledVersion = nil
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        WidgetCenter.shared.reloadAllTimelines()
        #if os(iOS)
        WatchSync.shared.push(store: store)
        #endif
        // The screens being torn down save a thing or two on their way out (a last-visit
        // time): once they are gone, wipe once more so the start really is clean.
        try? await Task.sleep(for: .milliseconds(500))
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
        TranscriptCache.clearAll()
        sync.resumeAfterReset()
    }

    /// The name of the gateway removed last, when it couldn't be told to stop notifying this device.
    var stillNotifies: String?

    func deleteConnection(_ id: UUID) async {
        stillNotifies = nil
        // Its own folder, where it has said that over its connection: over HTTP it can't always name it.
        let own = runtime?.connection.id == id ? runtime?.ownHome : nil
        if runtime?.connection.id == id {
            await deactivate()
            // Behind that, since a registration that was on its way can end meanwhile.
            push.registeredAt = nil
        }
        // It's told once it's gone from here, with the sign-in read now. So one that doesn't answer goes at once, too, and one whose
        // connection only counts as open doesn't keep its registration without a word.
        let closed = store.connections.first { $0.id == id }.map { GatewayRuntime(connection: $0, store: store) }
        store.delete(id: id)
        if let closed {
            Task {
                #if os(iOS)
                let time = BackgroundTime("vory.gateway.removed")
                defer { time.end() }
                #endif
                let name = push.notificationsEnabled && push.deviceToken != nil ? closed.connection.name : nil
                // The line comes after eight seconds, and the try goes on. A late "yes" takes the line away again. A late "no" says
                // nothing new, and another removal may have taken it away since. One without a name has no line, and leaves another's.
                let limit = Task {
                    try await Task.sleep(for: .seconds(8))
                    try Task.checkCancellation()
                    stillNotifies = name ?? stillNotifies
                }
                let told = await push.removeRegistration(closed: closed, orElse: own)
                limit.cancel()
                if told, stillNotifies == name { stillNotifies = nil }
                if !told, case .failure = await limit.result { stillNotifies = name ?? stillNotifies }
                await closed.stop()
                // The one in use can be the same gateway at another address, or this one added again. Its file went, too.
                if let rt = runtime { await push.syncRegistration(runtime: rt) }
            }
        }
        // Home's last numbers and chats go with their gateway (`HomeCache`, #720).
        HomeCache.forget(connection: id)
        // And the chats this device kept from it.
        TranscriptCache.clear(connection: id)
        ChatViewMemory.forgetGroups(of: id)
        if let next = store.active { await activate(next) }
        #if os(iOS)
        WatchSync.shared.push(store: store)
        #endif
    }

    // MARK: Notification routing

    func route(from userInfo: [AnyHashable: Any], action: String?, replyText: String? = nil) {
        guard var r = PendingRoute(notification: userInfo) else { return }
        r.action = action
        r.replyText = replyText
        // Naming none, with just one saved here, it's from that one as far as anyone can tell.
        r.stray = savedGateway(for: r) == nil && (r.namesItsGateway || store.connections.count > 1)
        // Answered without opening the app: the page the person left stays in front (#911).
        let opens = Self.opensApp(action: action, confirms: ApprovalConfirm.isOn)
        if opens { bringingUp = r; showOnChats(r) }
        routing = Task { await ensureConnection(for: r, shown: opens) }
    }
    /// What the last notification set off, its gateway's start included. The tests wait for its end.
    @ObservationIgnored private(set) var routing: Task<Void, Never>?

    /// Asks the Chats list for a notification's chat, and turns to it.
    private func showOnChats(_ r: PendingRoute) { pendingRoute = r; selectedTab = .chats; chatAsked = true }

    /// Whether a notification answered this way opens the app: tapped, it does. A reply goes out without it, and so does
    /// an Approve or a Deny unless it's confirmed in the chat (`LocalNotifier.registerCategories`).
    nonisolated static func opensApp(action: String?, confirms: Bool) -> Bool {
        action == nil || (confirms && action != LocalNotifier.replyAction)
    }

    /// `shown`: its chat is asked for already. If not, it is once the answer couldn't be given, so the person finds out.
    private func ensureConnection(for r: PendingRoute, shown: Bool = true) async {
        // Launched in the background for a notification action: keep the process alive long enough
        // to connect and send, and bring the saved gateway up first.
        let sending = SendTime()
        #if os(iOS)
        let time = BackgroundTime("vory.notification.route", sending: sending)
        defer { time.end() }
        #endif
        if runtime == nil { await activateSavedConnection() }
        let target = gateway(for: r)
        if let target, runtime?.connection.id != target.id { await activate(target) }
        // Up, or not coming: the request doesn't wait any longer. A later one has its own.
        if bringingUp == r { bringingUp = nil }
        guard let target else { return }
        // Another one was picked meanwhile: the chat isn't looked for there, and nothing is sent or answered there.
        if let rt = runtime, rt.connection.id != target.id {
            if pendingRoute == r { pendingRoute = nil }
            return
        }
        if let p = r.profile, !p.isEmpty, runtime?.selectedProfile != p { runtime?.selectedProfile = p }
        if let action = r.action, let rt = runtime {
            // Quick actions from the notification: reply or answer the approval without opening the chat.
            if action == LocalNotifier.replyAction {
                guard let text = r.replyText, !text.isEmpty else { return }
                await Self.waitForSocket(of: rt)
                if let chat = try? await rt.openChat(storedID: r.storedSessionID, title: nil, profile: r.profile) {
                    LiveActivityController.note("reply from notification → sending to \(r.storedSessionID.prefix(12))")
                    let before = Self.errorRows(of: chat)
                    let left = await chat.send(text, within: sending)
                    switch left {
                    case nil: break
                    case .prefill(let words)?: chat.putBack(UnsentWords(words))
                    case .notSent(let why)?:
                        // Never attached: nothing in the chat has the words.
                        chat.putBack(UnsentWords(text))
                        chat.banner = "Your reply wasn't sent. " + why
                    }
                    // One the gateway didn't take once the chat was attached has only its error row in the chat.
                    if left != nil || !Self.errorRows(of: chat).isSubset(of: before) { notAnswered(r, shown: shown, on: rt) }
                } else {
                    LiveActivityController.note("reply from notification: could not open the chat")
                    ComposerDrafts.putBack(UnsentWords(text), for: r.storedSessionID, on: rt)
                    notAnswered(r, shown: shown, on: rt)
                }
                return
            }
            // An answer doesn't go without a connection either (`ChatSession.respond`).
            await Self.waitForSocket(of: rt)
            if let chat = try? await rt.openChat(storedID: r.storedSessionID, title: nil, profile: r.profile) {
                let choice = action == LocalNotifier.approveOnceAction ? "once" : "deny"
                guard let card = await Self.approvalCard(for: r, in: chat) else {
                    // Gone (answered elsewhere, withdrawn, its turn over), or none named and not
                    // just one waiting: the chat opens on its cards (`pendingRoute`), and nothing
                    // is answered.
                    notAnswered(r, shown: shown, on: rt)
                    LiveActivityController.note("\(choice) from outside the chat: \(r.cardKeys.isEmpty ? "no single approval waits" : "the approval it names is not waiting"), nothing sent")
                    return
                }
                if r.cardKeys.isEmpty || ApprovalConfirm.shouldAsk(for: card.approval) {
                    // Settings › Security › Confirm approvals, or the app can't tell which request was meant: the chat is open
                    // on its card; the conversation asks once more and only then answers.
                    approvalConfirm = ApprovalConfirm(storedID: chat.storedID, cardID: card.id, choice: choice)
                    LiveActivityController.note("\(choice) from the Lock Screen: waiting for the confirmation")
                    notAnswered(r, shown: shown, on: rt)
                } else if sending.isUp {
                    // The time in the background ended meanwhile, and the app may run on hours later: an old answer doesn't
                    // go then (#997).
                    notAnswered(r, shown: shown, on: rt)
                } else {
                    // Over, refused, or nobody knows whether it went: the chat says which.
                    let end = await chat.respond(card: card, result: ["choice": .string(choice)])
                    if end != .taken { notAnswered(r, shown: shown, on: rt) }
                }
            } else { notAnswered(r, shown: shown, on: rt) }
        }
    }

    /// The socket may still be connecting right after a background launch: up to 12 s for it to open.
    private static func waitForSocket(of rt: GatewayRuntime) async {
        let deadline = Date().addingTimeInterval(12)
        while rt.socketState != .open, Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
    }

    /// An answer couldn't be given on `rt`: its chat comes to the front, unless it was asked for already. Not once another
    /// gateway is in use: that one would be asked for it.
    private func notAnswered(_ r: PendingRoute, shown: Bool, on rt: GatewayRuntime) {
        guard !shown, runtime?.connection.id == rt.connection.id else { return }
        showOnChats(r)
    }

    /// The rows of a chat that say what went wrong, by id.
    private static func errorRows(of chat: ChatSession) -> Set<String> {
        Set(chat.items.filter { if case .error = $0.kind { return true }; return false }.map(\.id))
    }

    /// The approval an Approve or Deny from outside the chat is for: the card the notification
    /// or the Live Activity names (`PendingRoute.cardKeys`), or with none named the chat's only
    /// approval (`ChatSession.approvalToAnswer`), looked for while the chat opens (`wait`); that
    /// one is asked about first. Nil when the request named is gone, or none is named and the chat
    /// has no approval or several.
    static func approvalCard(for r: PendingRoute, in chat: ChatSession, wait: TimeInterval = 8) async -> PendingCard? {
        await chat.approvalToAnswer(named: r.cardKeys, waitingUpTo: wait)
    }
}

#if os(iOS)
/// UIKit delegate for APNs registration and notification taps. The Mac's is `MacAppDelegate`.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var model: AppModel? { AppModel.shared }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Push-to-start tokens and activities the gateway starts by push: observed from the
        // first moment, since the system may have launched the app in the background for one.
        LiveActivityController.observePushStarts()
        UNUserNotificationCenter.current().delegate = self
        LocalNotifier.registerCategories()
        HealthReportsListener.shared.start()   // MetricKit's closes and freezes, kept on the device (#668)
        CloudBackupTask.register()
        BotLooksMirror.mirror()   // so the notification extensions show the right bot from the start
        #if DEBUG
        // Simulator testing: `simctl push` only works once the app has asked for notification permission.
        // The async form, as PushRegistrar asks: a completion handler written here is the main actor's, and the
        // system calls it on its own queue, which traps under Swift 6's checks.
        if ProcessInfo.processInfo.arguments.contains("-vory-request-notifications") {
            Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
        }
        #endif
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in Self.model?.push.didRegister(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in Self.model?.push.didFailToRegister(error) }
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        .noData
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let nonce = (info["hermes"] as? [String: Any])?["nonce"] as? String
        await MainActor.run {
            // The setup's test watches for these: any push counts as arrived, a nonce as decrypted too.
            PushSetupModel.lastPresentedAt = Date()
            if let nonce { PushSetupModel.presentedNonces.insert(nonce) }
        }
        // The app is in front: the chat itself shows what arrived, so no banner or sound. The
        // setup wizard's test push is the exception, since seeing it is the point.
        let kind = (info["hermes"] as? [String: Any])?["kind"] as? String
        return kind == "test" ? [.banner, .sound, .list] : []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier == UNNotificationDefaultActionIdentifier ? nil : response.actionIdentifier
        let reply = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run { Self.model?.route(from: info, action: action, replyText: reply) }
    }
}
#endif

/// A second step for approvals that arrive from outside the chat (Settings › Security).
struct ApprovalConfirm: Equatable {
    /// "risky" (writes, deletes, spends and what the guardian flagged; the default), "all", "off".
    static let modeKey = "approvals.confirmMode"
    /// The first cut's on/off switch, honoured if it was ever set.
    static let key = "approvals.confirmFromOutside"
    static var mode: String {
        if let m = UserDefaults.standard.string(forKey: modeKey) { return m }
        if let old = UserDefaults.standard.object(forKey: key) as? Bool { return old ? "all" : "off" }
        return "risky"
    }
    /// Whether the Lock Screen / notification answers open the app instead of applying at once.
    static var isOn: Bool { mode != "off" }
    /// Whether THIS approval gets the second question. A second yes on everything becomes one
    /// two-tap gesture within a week; it keeps its meaning by staying rare.
    static func shouldAsk(for approval: ApprovalRequest?) -> Bool {
        switch mode {
        case "off": return false
        case "all": return true
        default: return approval.map(ApprovalRisk.isRisky) ?? true
        }
    }
    /// Each press is its own: the same answer pressed again is asked again.
    let id = UUID()
    var storedID: String
    var cardID: String
    /// "once" or "deny".
    var choice: String
}
