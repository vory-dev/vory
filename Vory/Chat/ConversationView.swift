import SwiftUI
import VoryCore

/// What a chat's page says in place of a chat it couldn't open.
struct ChatNotOpened: Equatable {
    var title = "Could not open chat"
    var detail: String
    /// The words say the chat may be on another gateway.
    private(set) var maybeElsewhere = false

    /// `why`: the error's own words. `gateway`: the name of the gateway that was asked. `stray`: the chat was asked for by a
    /// notification that matches no saved gateway. `state`: that gateway's socket now, while it's the one in use. With no name
    /// to give, the words stay the plain ones.
    init(why: String, failure: ChatSession.OpenFailure?, gateway: String, stray: Bool, state: SocketState? = nil) {
        detail = why
        guard !gateway.isEmpty else { return }
        if failure == .noSuchChat, stray {
            title = "This chat isn't on \(gateway)"
            detail = "The notification may be from a gateway that isn't saved on this device, or that has a different address here."
            maybeElsewhere = true
        } else if failure == .noAnswer, state?.failsThoughAnswered != true {
            title = "Couldn't reach \(gateway)"
            detail = "Check that the gateway is running and that this device can connect to it."
        }
    }

    /// Whether the dock's banner shows beside these words: not the one that the gateway no longer has the chat, which would say
    /// something else about the same thing.
    func allows(banner: String) -> Bool { !maybeElsewhere || banner != ChatSession.goneBanner }

    @MainActor var page: some View {
        ContentUnavailableView(title, systemImage: "exclamationmark.triangle", description: Text(detail))
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    var route: ChatRoute
    /// This page stands in the Chats path, where a chat asked for from outside opens; not on Home's stack or a bot's.
    var inChats = false
    /// This page stands in the Chats split view's detail column (`ChatDetailStack`).
    var inDetailColumn = false
    /// It lies over another page there: Back stands beside the button for the list.
    var overAPage = false

    @State private var chat: ChatSession?
    @State private var loadError: String?
    @State private var loadFailure: ChatSession.OpenFailure?
    /// The gateway that was asked when there's no chat. Another one may be in use by the time the page is read.
    @State private var loadAsked: GatewayConnection?
    @State private var showContext = false
    #if os(iOS)
    @State private var showBarContextPopover = false
    /// Flips true only after the vertical strip's push or pop-back transition completes (`transitionCoordinator` gone).
    @State private var duoStripSettled = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Whether the Duo's title pill shows as the thread scrolls. Not read here: only the pill draws again.
    @State private var pillShow = PillShow()
    #endif
    @State private var showProfile = false
    /// The whole model list, searchable (#401): "All Models…" in a model menu.
    @State private var choosingModel = false
    /// Rename chat, from the header's menu or a long press on the title pill (#286).
    @State private var renaming = false
    /// A bot whose "@name" was tapped in the thread: its card opens (#302).
    @State private var mentionedBot: String?
    @State private var composerText = ""
    /// A bubble chosen with Reply: quoted above the next message, like a reply in Messages.
    @State private var composerQuote = ""
    /// A bubble's words waiting for "Replace your draft?" (Edit & resend or Copy to message over words already typed),
    /// with the message's id for an edit (#556).
    @State private var replacingDraft: DraftReplacement?
    struct DraftReplacement { var text: String; var id: String? }
    @State private var dockHeight: CGFloat = 60
    #if os(iOS)
    /// The tab bar's height under the chat, when it is there at rest and runs along the bottom. At rest, not as it is now:
    /// the bar steps aside for the keyboard, and a reserve that went with it moved the dock ahead of the keyboard (#777).
    /// The dock rides the keyboard's inset up from this rest place instead (`ReplyBarRules.dockDistance`).
    /// On the Duo and with stock bars enabled, Apple's stock TabView handles its own bottom inset, so custom reserve is 0,
    /// except where Apple's bar stays under the chat (`barStays`): the dock ignores the page's bottom inset, so it takes the
    /// bar's height from here.
    private var barReserve: CGFloat {
        if barStays { return stockBarInset }
        return !model.isDuo && !StockBars.enabled && !model.tabBarVertical && model.tabBarReservedAtRest ? VoryTabBar.reservedHeight(in: windowGeometry) : 0
    }
    @Environment(\.chatsSplit) private var chatsSplit
    /// Apple's tab bar stays under this chat: the open Duo upright.
    private var barStays: Bool { StockBars.staysInChat(isDuo: model.isDuo, split: chatsSplit, wide: wide) }
    /// What that bar adds to the page's bottom inset, 0 without it. The dock and the thread's margin both go by this value.
    private var stockBarInset: CGFloat { barStays ? max(0, pageBottomInset - windowGeometry.safeArea.bottom) : 0 }
    /// The page's bottom inset with that bar and without the keyboard. A new page starts with the last one's, and the first
    /// with the bar's own height, so its dock is in its place from the first frame.
    @State private var pageBottomInset = Self.lastPageBottomInset
    private static var lastPageBottomInset: CGFloat = 83
    /// Open Duo held upright (`669×951`): Apple's stock horizontal navigation bar carries Back, the title pill
    /// (`ChatTitlePill`), the context ring and More; the tab bar stays below (`barStays`).
    private var duoUpright: Bool { model.isDuo && !model.tabBarVertical }
    /// The title in Apple's bar until the chat is there.
    private var openingTitle: some View { Text(route.title ?? "Chat").font(.subheadline.weight(.semibold)).lineLimit(1) }
    /// The Duo with its bars in the side strip (closed, open on its side or as a book, or a split-screen pane of it): the
    /// chat's name stands in a glass pill at the thread's leading edge, in a bar of its own (`DuoOpenPillTopBar`).
    private var duoOpenPillBar: Bool { model.isDuo && model.tabBarVertical }
    /// Apple's bar on an iPhone and in an iPad's narrow window, as the open Duo upright has it, with Apple's bars on there
    /// (`StockBars`). An iPad's has the title in the middle (`DuoChatPrincipalHeader`).
    private var nonDuoStockChatBar: Bool { StockBars.chatHasBar(isDuo: model.isDuo, wide: wide) }
    /// The title is the pill (`ChatTitlePill`): on the Duo in every pose, and in an iPhone's bar.
    private var titleIsPill: Bool {
        StockBars.titleIsPill(isDuo: model.isDuo, isPhone: UIDevice.current.userInterfaceIdiom == .phone, wide: wide)
    }
    private var phonePill: Bool { titleIsPill && !model.isDuo }
    /// Apple's bar stands along the top of this chat.
    private var stockHorizontalChatBar: Bool { duoUpright || nonDuoStockChatBar }
    /// The chat's controls are in Apple's bar, along the top or at the Duo's side.
    private var usesStockNavBar: Bool { model.isDuo || nonDuoStockChatBar }
    /// The fold of a partly open Duo across the window (a laptop pose): the dock moves up above
    /// it, with Apple's margin, when the keyboard has pushed it onto the fold, and while an open
    /// list (+, "/", "@") would reach across it from under the fold (Duo stage 2;
    /// `ReservedRegions.dockLift`).
    @Environment(\.reservedRegions) private var regions
    /// The chat's own width class, read here at the presenter for the context panel's stock bar (ContextBreakdownSheet
    /// `presenterRegularWidth`): inside the presented sheet the iPad can report compact.
    @Environment(\.horizontalSizeClass) private var contextPresenterSizeClass
    /// The bottom of the dock's slot (window space), for the DEBUG readout. The lift is worked out from where the dock
    /// stands unlifted (`foldLift(keyboard:)`), never from where the lift has put it: measured lifted, the dock was off the
    /// fold, the lift went to 0 and it dropped back.
    @State private var dockSlotBottom: CGFloat = 0
    /// How far the composer's open list reaches above its bottom edge (`ComposerListReach`).
    @State private var listReach: CGFloat = 0
    /// The dock went up for an open list: it stays up until the list closes.
    @State private var liftHeldForList = false
    /// The header's bottom in the window: the stock horizontal bar on open Duo upright, the morph bar's chat row on
    /// a non-Duo narrow iPhone, or this view's own header elsewhere; 0 until measured.
    private var chatHeaderBottom: CGFloat {
        if stockHorizontalChatBar {
            return windowGeometry.safeArea.top
        }
        if MorphTopBar.active(model) {
            let row = MorphState.shared.chatRowBottom
            return row > 0 ? windowGeometry.safeArea.top + TopBarRoom.barPadding(paneSafeTop: windowGeometry.paneSafeTop) + row : 0
        }
        return headerBottom
    }
    /// The lift off the fold for the dock where it stands unlifted with the keyboard `keyboard` points above the window's
    /// bottom edge (`dockPlace`).
    private func foldLift(keyboard: CGFloat) -> CGFloat {
        let window = windowGeometry.bounds.height
        guard window > 0, dockHeight > 0 else { return 0 }
        let bottom = window - ReplyBarRules.dockDistance(keyboard: keyboard, rest: restDistance)
        let dock = CGRect(x: 0, y: bottom - dockHeight, width: 1, height: dockHeight)
        let listTop = listReach > 0 ? bottom - BottomDock.bottomPadding - listReach : nil
        return regions.dockLift(dock: dock, listTop: listTop, held: liftHeldForList, restingBottom: restingDockBottom)
    }
    /// Where the dock's bottom edge stands with no keyboard, in the same space as `foldLift(keyboard:)`'s `bottom` (window
    /// space): the window's safe bottom less the bar's reserve, less the 59 shift; the window's height less the rest
    /// distance. Nil until the window is measured.
    private var restingDockBottom: CGFloat? {
        ReplyBarRules.restingDockBottom(windowHeight: windowGeometry.bounds.height, safeBottom: windowGeometry.safeArea.bottom,
                                        barReserve: barReserve, noBarBelowWide: noBarBelowWide)
    }
    /// #731: a wide window (the chat beside the list, or opened from Home) with no tab bar under the chat. The bar rests
    /// lower there (`ReplyBarRules.wideDrop`): nothing at the bottom to rest level with.
    private var noBarBelowWide: Bool { wide && barReserve == 0 }
    /// The dock's bottom edge above the window's bottom edge at rest (`ReplyBarRules.restDistance`): the safe area's
    /// bottom, the bar's reserve at rest, and 59's shift below 57's place (negative on a phone with a home indicator).
    private var restDistance: CGFloat {
        ReplyBarRules.restDistance(safeBottom: windowGeometry.safeArea.bottom, barReserve: barReserve, noBarBelowWide: noBarBelowWide)
    }
    #if DEBUG
    /// #731's measure: the dock's rest terms on a 1 pt element (`debug.dockrest`), with `-vory-dock-rest` only. #777: with
    /// the keyboard's height above the window's edge as the dock reads it (`kb`) and the dock's distance from it (`distance`).
    static let dockRestOn = ProcessInfo.processInfo.arguments.contains("-vory-dock-rest")
    private func dockRestReadout(keyboard: CGFloat, lift: CGFloat) -> String {
        let g = windowGeometry
        func n(_ v: CGFloat) -> String { String(format: "%.1f", v) }
        let shift = ReplyBarRules.dockShift(safeBottom: g.safeArea.bottom, keyboardUp: false, barBelow: barReserve > 0, noBarBelowWide: noBarBelowWide)
        return "safeBottom \(n(g.safeArea.bottom));overhang \(n(ReplyBarRules.overhang));gap \(n(ReplyBarRules.gap))"
            + ";barReserve \(n(barReserve));vertical \(model.tabBarVertical ? 1 : 0);wide \(wide ? 1 : 0);foldLift \(n(lift))"
            + ";noBarBelowWide \(noBarBelowWide ? 1 : 0);dockShift \(n(shift))"
            + ";restingGap \(n(ReplyBarRules.restingGap(safeBottom: g.safeArea.bottom, noBarBelowWide: noBarBelowWide)))"
            + ";slotBottom \(n(dockSlotBottom));window \(n(g.bounds.height));keyboard \(n(g.keyboardOverlap))"
            + ";kb \(n(keyboard));rest \(n(restDistance));distance \(n(ReplyBarRules.dockDistance(keyboard: keyboard, rest: restDistance)))"
            + ";pageInset \(n(pageBottomInset));barInset \(n(stockBarInset))"
    }
    #endif
    #endif
    /// The More sheet's context panel: whether this chat sits in a regular-width window (iOS); always false on the Mac.
    private var contextPresenterRegular: Bool {
        #if os(iOS)
        contextPresenterSizeClass == .regular
        #else
        false
        #endif
    }
    /// The floating header's height on iOS; the Mac's header is the window toolbar, outside the thread.
    #if os(macOS)
    @State private var headerHeight: CGFloat = 0
    #else
    @State private var headerHeight: CGFloat = 96
    #endif
    @State private var dockTop: CGFloat = 0
    /// The header's bottom edge in window space (0 until measured): the thread's top margin ends
    /// there, whatever safe area or camera strip the header stands in, and it moves with them.
    @State private var headerBottom: CGFloat = 0
    /// This page's own id, for the chat on screen (`AppModel.chatAppeared`, `chatGone`): across a fold two pages can
    /// show the same chat, and each speaks only for itself.
    @State private var pageID = UUID()
    @Environment(\.pageTab) private var pageTab
    /// The tab this page is on. The Duo gives its pages none. There the tab in front is the page's own: a page reports itself
    /// only as it comes up or while it's on screen (`ConversationChatSwap`), and the Duo takes it down with its tab.
    private var ownTab: AppModel.AppTab {
        if pageTab == nil, !model.isDuo { Perf.note("chat page: no pageTab, and this isn't a Duo") }
        return pageTab ?? model.selectedTab
    }
    /// Non-observed reference holding screen presence between `onAppear` and `onDisappear` so
    /// lifecycle callbacks never mutate `@State` or invalidate the view and toolbar mid-push.
    @State private var pageLifecycle = ConversationPageLifecycle()
    /// The window as it is now, for the keyboard the dock moves up by (see `WindowGeometry`).
    @Environment(\.windowGeometry) private var windowGeometry
    /// The Mac keeps the Chats page mounted behind the others (`macPageShown`, MainSplitView).
    @Environment(\.macPageShown) private var pageShown
    @Environment(\.wideLayout) private var wide
    /// The keyboard's height above the home-indicator area. Tracked by hand for the dock as the
    /// transcript does for itself: SwiftUI's own avoidance hands the inset to any scroll view in
    /// the dock (the command list) instead of lifting the dock, which left the composer under
    /// the keyboard.
    @State private var confirming: ApprovalConfirm?
    /// The "Ask in a New Chat" words (#875) are seeded once: after the person edits or clears
    /// the composer it is theirs, even when `open()` runs again as the page comes back (#450).
    @State private var seededPrefill = false
    /// This route's chat, and what it begins with: a new one's, made once for all its pages, or the one New Chat put in here.
    @State private var start: ChatStart?
    /// New Chat put its chat into this page, or into the one before it when the page was made anew (#949).
    private var hasNewChat: Bool { (start ?? ChatStarts.shared.kept(for: route))?.isNewChats == true }
    private var confirmTitle: String { confirming?.choice == "deny" ? "Deny this action?" : "Allow this action?" }
    /// Read where the bot's name shows, so a name saved on its card (#315) redraws the pill.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""
    private func botLabel(_ chat: ChatSession) -> String { _ = namesRaw; return chat.runtime.profiles.first { $0.name == chat.profileName }?.label ?? chat.profileName }
    @Namespace private var glassNamespace
    @Environment(\.dismiss) private var dismiss

    /// Resolves an already-open chat synchronously on frame 0 so returning to or opening a warm chat
    /// never flashes a loading state or mutates toolbar items mid-push.
    private var resolvedChat: ChatSession? {
        if let chat { return chat }
        if let kept = start ?? ChatStarts.shared.kept(for: route) { return kept.chat(on: model.runtime) }
        return route.storedID.flatMap { model.runtime?.chatMeant(by: $0, for: route.profile) }
    }

    /// Whether `/new` typed in `posted` is for this page to pass on: the page shows that chat, and is on screen on the tab
    /// `front`. The same chat can be open on another tab too, and the chat that came up last isn't always the one in front,
    /// since hidden tabs stay mounted (#938).
    static func passesOnNew(from posted: Any?, chat: ChatSession, onScreen: Bool, on tab: AppModel.AppTab?, front: AppModel.AppTab) -> Bool {
        onScreen && (posted as? ChatSession) === chat && (tab ?? front) == front
    }

    #if os(iOS)
    /// Whether the context ring item is in the trailing set. On the vertical strip (the Duo closed, or open on its
    /// side), a ring item that is in the trailing set on the push's first frame drops both the ring and More from the
    /// strip, so there the ring joins only once the push settles. `duoStripSettled` is tracked only while
    /// `model.tabBarVertical` (`trackSettlement` in `duoTabBarHider`), so in the open upright pose it never turns true:
    /// gating on it alone would hide the ring for good there. Off the vertical strip the ring stays from frame 0.
    /// Opening upright delivers false (`updateSettlementHandlers`), so folding back to the strip with this chat open
    /// also brings the ring in one turn after the strip forms. Reset it only through the hider: a reset here alone
    /// would leave the hider's last delivered value true, and the ring would not come back on the strip.
    private var ringItemDeclared: Bool { !model.tabBarVertical || duoStripSettled }

    private var duoTabBarHider: DuoTabBarHider {
        let base = DuoTabBarHider(
            active: (model.isDuo && !wide && !inDetailColumn && !barStays) || nonDuoStockChatBar,
            trackSettlement: model.isDuo && model.tabBarVertical,
            onStripSettledChanged: { settled in
                if duoStripSettled != settled {
                    duoStripSettled = settled
                }
            }
        )
        #if DEBUG
        return base.debugOnAppearanceStart {
            DuoUsageMidPushHook.schedulePushLanding(
                pushName: model.selectedTab.title,
                resolveChat: { resolvedChat }
            )
        }
        #else
        return base
        #endif
    }
    #endif

    var body: some View {
        let _ = Perf.tick("conversation-body")
        Group {
            if let chat = resolvedChat {
                framed(chat)
                    .handsOff(chat)
                    #if !os(iOS)
                    .navigationTitle(pageShown ? chat.title : model.selectedTab.title)
                    .toolbar(.hidden, for: .navigationBar)
                    #endif
                    .sheet(isPresented: $showContext) { ContextBreakdownSheet(chat: chat, asPopover: false, presenterRegularWidth: contextPresenterRegular).sheetFrame().withAppModel().modelConfirmationCover() }
                    // "All Models…" from a model menu for this chat (#401); the bot card opens it itself while it is up.
                    .onChange(of: model.modelChooser?.id) { _, _ in
                        guard let r = model.modelChooser, r.chat === chat, !showProfile else { return }
                        model.modelChooser = nil
                        choosingModel = true
                    }
                    .sheet(isPresented: $choosingModel) { ModelChooserSheet(chat: chat).sheetFrame().withAppModel() }
                    // Approve/Deny from the Live Activity or a notification, with "Confirm
                    // approvals" on: asked once more here, on the card it concerns.
                    .alert(confirmTitle, isPresented: confirmShown, presenting: confirming) { confirmButtons($0, chat: chat) } message: { confirmMessage($0, chat: chat) }
                    // By the page in the Chats path, where the chat opens for it: the same chat may be open on Home's stack
                    // or a bot's too, and would ask a second time.
                    // One question at a time: while the one asked about has its card, another request isn't taken, and its own card waits in the chat.
                    .onChange(of: model.approvalConfirm, initial: true) { _, c in if inChats, let c, c.storedID == chat.storedID, chat.approvalCard(named: [c.cardID]) != nil, confirming.flatMap({ chat.approvalCard(named: [$0.cardID]) }) == nil { confirming = c } }
                    .onAppear {
                        pageLifecycle.isOnScreen = true
                        // On screen while one of its views is up: its re-attach gets the schedule and the line (#641).
                        pageLifecycle.show(chat)
                        model.chatAppeared(chat, page: pageID, tab: ownTab, chatsRoute: inChats ? route : nil, isNewChats: hasNewChat)
                        LocalNotifier.clearDelivered(for: chat.storedID)
                        Perf.stamp("notifications: cleared for \(chat.storedID) (chat shown)")
                    }
                    // What arrived for this chat while it was away is read now: its notifications
                    // leave Notification Center (a tester: "notifications won't stop even after
                    // attending to chat"). In a view of its own: read here, the items made the whole
                    // page run again on every streamed token.
                    .background {
                        ClearsDelivered(chat: chat)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .hermesNewChatRequested)) { n in
                        guard Self.passesOnNew(from: n.object, chat: chat, onScreen: pageLifecycle.isOnScreen && pageShown,
                                               on: pageTab, front: model.selectedTab) else { return }
                        model.newChatRequest = .init(profile: (n.userInfo?["profile"] as? String) ?? chat.profileName)
                    }
                    .onDisappear {
                        pageLifecycle.isOnScreen = false
                        Perf.stamp("pop: conversation disappeared")
                        #if os(iOS)
                        showBarContextPopover = false
                        #endif
                        // The page can have got another chat since it was drawn (#725).
                        let chat = pageLifecycle.hide() ?? chat
                        // Another page still shows this chat (across a fold): it stays on screen, with its edit and its bot.
                        guard !model.chatGone(chat, page: pageID) else { return }
                        // Leaving the chat ends an edit: its words stay as the chat's draft, to send as a new message.
                        chat.cancelEdit()
                        takeUnsent(chat)
                        // Leaving a chat: back to the default bot, when one is chosen.
                        model.runtime?.returnToDefaultProfile()
                    }
                    .sheet(isPresented: $showProfile) { ProfileInfoSheet(chat: chat, profileName: chat.profileName).sheetFrame().withAppModel() }
                    .onChange(of: showProfile) { _, _ in Smooth.animate("botCard") }
                    .onChange(of: chat.isRunning, initial: true) { _, running in if running { Smooth.begin("turn") } else { Smooth.end("turn") } }
                    .sheet(isPresented: $renaming) { RenameChatSheet(chat: chat).sheetFrame(.compact).withAppModel().modelConfirmationCover() }
                    .alert("Replace your draft?", isPresented: Binding(get: { replacingDraft != nil }, set: { if !$0 { replacingDraft = nil } }),
                           presenting: replacingDraft) { r in
                        Button("Replace", role: .destructive) { takeIntoComposer(r.text, r.id) }
                        Button("Cancel", role: .cancel) {}
                    } message: { _ in
                        Text("The words you've typed will be replaced with the message.")
                    }
                    // A model pick the gateway asks the person to confirm, from the composer's chip or "/model", the
                    // More menu, or this chat's first pick: asked here while no sheet is over the chat
                    // (`ModelConfirmationHosts`); a sheet that picks asks over itself.
                    .modelConfirmationHost(chat, in: .page)
                    // A tapped "@bot" opens that bot's card; every other link goes its usual way.
                    .environment(\.openURL, OpenURLAction { url in
                        if let b = Mentions.bot(from: url) { mentionedBot = b; return .handled }
                        return .systemAction
                    })
                    .sheet(isPresented: Binding(get: { mentionedBot != nil }, set: { if !$0 { mentionedBot = nil } })) {
                        if let b = mentionedBot { ProfileInfoSheet(chat: nil, profileName: b).sheetFrame().withAppModel() }
                    }
                    // The morph prototype's Back, drawn outside the stack (MorphTopBar).
                    // The morph prototype's bar, drawn outside the stack, asks for the chat's actions
                    // here; only the chat the bar shows answers.
                    .onChange(of: model.chatRequest) { _, r in
                        guard let r, MorphState.shared.chat === chat else { return }
                        model.chatRequest = nil
                        switch r.kind {
                        case .back: dismiss()
                        case .profile: showProfile = true
                        case .rename: renaming = true
                        case .context: showContext = true
                        case .newChat: Task { await newChat() }
                        case .close: chat.runtime.closeChat(chat) { dismiss() }
                        }
                    }
                    // Whatever was typed survives leaving the chat: saved per session as it changes,
                    // restored when the chat opens, cleared by a send (the composer empties the text).
                    .onChange(of: composerText) { _, t in
                        if !t.isEmpty { pageLifecycle.barIsCurrent = true }
                        ComposerDrafts.save(t, for: chat)
                    }
            } else if let loadError {
                notOpened(loadError, loadFailure, on: loadAsked).page
            } else {
                ProgressView("Opening…")
            }
        }
        #if os(iOS)
        // Applied on the outer destination container so safe-area edges never flip mid-push while `open()` resolves.
        // Under the pill's bar the window's own top inset is kept; with none, what a hidden bar would add is ignored too.
        .ignoresSafeArea(.container, edges: model.tabBarVertical && !(duoOpenPillBar && windowGeometry.safeArea.top > 0) ? .top : [])
        // On the iPhone Duo in every pose (`model.isDuo`), declare the navigation bar and stock toolbar items
        // on the outer destination view (outside `if let chat`) with matching `DuoStripItemID` identifiers and
        // `.duoAxisVerticalPreferred(model.tabBarVertical)`.
        // Tab bar visibility on single-column Duo poses (`!wide`) is driven by UIKit's stock `hidesBottomBarWhenPushed`
        // (`DuoTabBarHider`) instead of SwiftUI's `.toolbar(.hidden, for: .tabBar)` so the tab bar hides with the push
        // and returns interactively alongside the pop (including swipe back) with no post-pop delay or strip re-layout.
        // Where a chat is pushed (the closed Duo, and the open Duo in any pose outside the Chats page), UIKit's own back
        // button (`BackButton`) is the only Back: a `.topBarLeading` item of the chat's own stands beside it, not in its
        // place. UIKit owns the edge swipe, content swipe (iOS 26+), and Back/More morph both ways natively.
        // On a wide Chats page (`inChats`, always the split) there is no Back: the split view's own Show Sidebar brings the
        // list.
        // Everywhere else (standard iPhones, iPad) the navigation bar stays hidden as before, unless Apple's bars are on
        // there (`nonDuoStockChatBar`): then it is the open Duo upright's bar, on an iPhone with the same pill (`titleIsPill`).
        .navigationTitle(usesStockNavBar ? "" : (pageShown ? (resolvedChat?.title ?? route.title ?? "") : model.selectedTab.title))
        .toolbar(usesStockNavBar ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if usesStockNavBar {
                if stockHorizontalChatBar, titleIsPill {
                    // After the bar's first button. The pill has its own glass, so Apple's isn't drawn behind it.
                    ToolbarItem(placement: .topBarLeading) {
                        BesideTheButtons(window: windowGeometry.bounds.size, onPhone: phonePill, less: (overAPage ? PillPlace.listButton : 0) + (phonePill ? PillPlace.less(for: windowGeometry.margin) : 0)) {
                            if let activeChat = resolvedChat {
                                ChatTitlePill(chat: activeChat, show: pillShow, onPhone: phonePill, inBar: true, largeText: typeSize.isAccessibilitySize,
                                              onProfile: { showProfile = true }, onRename: { renaming = true })
                            } else {
                                openingTitle.frame(minHeight: ChatTitlePill.height(onPhone: phonePill))
                            }
                        }
                        // Apple's bar doesn't grow with the text.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    .duoAxisHorizontalOnly(true)
                } else if nonDuoStockChatBar {
                    ToolbarItem(placement: .principal) {
                        if let activeChat = resolvedChat {
                            DuoChatPrincipalHeader(chat: activeChat, onProfile: { showProfile = true }, onRename: { renaming = true })
                        } else {
                            openingTitle
                        }
                    }
                    if let page = resolvedChat?.botPage {
                        ToolbarItem(id: "chat.botPage", placement: .topBarTrailing) { BotPageLink(page: page) }
                    }
                }
                // Upright, the ring is declared from frame 0 beside More, so that trailing set never changes
                // mid-transition. On the vertical strip it joins only once the push settles (`ringItemDeclared`), and
                // More stands alone until then. A pop keeps it, since nothing marks the strip unsettled while the page
                // leaves the stack. Before the chat resolves the ring is unknown and disabled. An iPad has its ring in the
                // message bar, in a narrow window too.
                if ringItemDeclared, model.isDuo || ContextRingPlacement.current == .topBar {
                    ToolbarItem(id: DuoStripItemID.context, placement: .topBarTrailing) {
                        DuoContextToolbarButton(
                            chat: resolvedChat,
                            isPresented: $showBarContextPopover
                        )
                    }
                    .duoAxisVerticalPreferred(model.tabBarVertical)
                }
                ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                    DuoMoreToolbarButton(disabled: false) {
                        if let activeChat = resolvedChat {
                            ChatMenuItems(chat: activeChat, onProfile: { showProfile = true }, onRename: { renaming = true },
                                          onContext: { showContext = true }, onNewChat: { Task { await newChat() } },
                                          onClose: { activeChat.runtime.closeChat(activeChat) { dismiss() } },
                                          botPage: nonDuoStockChatBar && !titleIsPill ? nil : activeChat.botPage)
                        } else {
                            Text("Opening chat…")
                        }
                    }
                }
                .duoAxisVerticalPreferred(model.tabBarVertical)
            }
        }
        .background(duoTabBarHider)
        // The open chat's row: a new chat's once it has an id, and the one opened while the Duo was closed.
        .onChange(of: resolvedChat?.storedID, initial: true) { _, id in
            guard inChats, inDetailColumn, model.isDuo else { return }
            let row = ChatNavigation.selection(shown: id, was: model.chatSelectionID)
            if model.chatSelectionID != row { model.chatSelectionID = row }
        }
        #if DEBUG
        .background {
            if DuoMotionProbe.isOn {
                DuoMotionProbe.DestinationObserver()
            }
        }
        #endif
        #endif
        // Like Messages: inside a conversation the composer owns the bottom edge.
        .hidesTabBar()
        // The navigation bar is hidden, which switches off UIKit's edge-swipe back; put it back.
        .background(InteractivePopEnabler())
        #if os(iOS)
        .background {
            if barStays {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: {
                        // Only with a tab bar in it: a page still opening, or one in a turn, may give less, and the next chat starts with this.
                        let hasBar = $0 >= windowGeometry.safeArea.bottom + 40
                        #if DEBUG
                        ChatPathProbe.shared.moved(hasBar ? "page" : "refused", pageBottomInset, $0)
                        #endif
                        guard hasBar else { return }
                        pageBottomInset = $0
                        Self.lastPageBottomInset = $0
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .accessibilityHidden(true)
            }
        }
        #endif
        .task(id: openTry) { await open() }
    }

    /// The thread with its dock and header. On the phone both float over the thread (the text
    /// scrolls under their glass) and the keyboard is tracked by hand. On the Mac the dock is a
    /// bottom inset, so the scroll bar ends above it, and the window's title and subtitle are
    /// the header, with the menu as a chevron.
    private func framed(_ chat: ChatSession) -> some View {
        #if os(macOS)
        thread(chat)
            // With no toolbar strip the thread runs up under the bot's pill and the window's edge
            // at full strength, as on the phone (2026-10-10: "remove the fades on the Mac
            // too"); the 68 pt top fade mask that used to soften it is gone.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                dock(chat).frame(maxWidth: ChatStyle.readingColumn).frame(maxWidth: .infinity)
            }
            .navigationSubtitle(pageShown ? macSubtitle(chat) : "")
            // No toolbar strip over the thread: the bot and the menu float on the window, as in
            // Messages. A short thread sits at the bottom with nothing above it, and the
            // toolbar's own background spread down over that gap as a lighter band.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                // Only while the Chats page is on show (the Mac keeps it mounted behind the
                // other pages, see MainSplitView): its items must not stand in their toolbar.
                if pageShown {
                // The bot, in the middle over its thread; a click opens its profile.
                ToolbarItem(placement: .principal) {
                    // The face's small turn plays on the click, as on the iPhone's pill.
                    Button { BotAmbient.shared.tap(profile: chat.profileName, session: chat.storedID); showProfile = true } label: {
                        HStack(spacing: 7) {
                            // The pose the header shows on the phone, in the pill (the Mac's toolbar hosts it).
                            BotAvatar(profile: chat.profileName, size: 22, active: chat.isRunning, mood: BotFaceView.Mood(session: chat.storedID, state: chat.botState))
                                // Part of the button's label: while the bot worked, the live face's own tap
                                // took the click and the profile did not open; the button plays the turn now.
                                .allowsHitTesting(false)
                            Text(botLabel(chat))
                                .font(.headline).lineLimit(1)
                        }
                        .padding(.horizontal, 4)
                    }
                    .help(macSubtitle(chat))
                    .accessibilityIdentifier("chat.bot")
                }
                // The whole conversation by voice, in its own small window.
                ToolbarItem(placement: .primaryAction) {
                    let on = HandsFreeSession.shared.isActive(for: chat)
                    Button { if on { HandsFreeSession.shared.end() } else { HandsFreeSession.shared.start(chat: chat) } } label: {
                        Label(on ? "End Voice Mode" : "Voice Mode", systemImage: on ? "waveform.badge.mic" : "mic")
                    }
                    .tint(on ? .accentColor : nil)
                    .help(on ? "End Voice Mode (⇧⌘V)" : "Voice Mode (⇧⌘V)")
                    .accessibilityIdentifier("chat.voice")
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ChatMenuItems(chat: chat, onProfile: { showProfile = true }, onRename: { renaming = true }, onContext: { showContext = true },
                                      onNewChat: { Task { await newChat() } }, onClose: { chat.runtime.closeChat(chat) { dismiss() } })
                    } label: { Label("Chat options", systemImage: "ellipsis") }
                    .menuIndicator(.hidden)
                    .help("Chat options")
                    .accessibilityIdentifier("chat.more")
                }
                }
            }
        #else
        // The thread runs under the status bar (it ignores the top safe area) while the
        // header sits inside it, so the thread's top margin is the header plus that inset;
        // without it the first message starts under the pill.
        // Like Messages: header and dock float over the thread and the text scrolls under their glass.
        // No band under the dock, nor under the header on a phone or an iPad (on the phone,
        // 2026-10-10: "I dont like the fade at the top or the bottom, you should see the messages
        // from all the way behind the message bar and behind the name"): the thread runs under both
        // and shows through their glass; only its rest margins keep the ends clear. On the Duo the
        // header has Messages' band (2026-10-28, #542: the thread's text ran through the
        // name, which has no glass there): `ChatBand`, here and in the morph bar.
        ZStack(alignment: .bottom) {
            // The thread keeps the window's full height whatever the keyboard does; its bottom
            // margin is measured from the dock (`dockTop`), with the keyboard's final height
            // as the fallback (`keyboardOverlap`, the window's number, unanimated).
            thread(chat)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                // Under the pill's bar and an iPhone's the text fades out: the system's own choice there is a hard edge with a line.
                .scrollEdgeEffectStyle(duoOpenPillBar || phonePill ? .soft : nil, for: .top)
            // The dock is a sibling, not an overlay of the thread: it sits in the keyboard's own
            // safe area and rides the keyboard's animation (2026-10-11: the bar "lags
            // behind the keyboard opening and closing", "the keyboard collapses completely
            // before the chat moves"): a hand-made spring took half a second against the
            // keyboard's quarter. On a wide layout it keeps to the reading column, as on the Mac.
            // Above the tab bar when the bar stands under the chat (a wide layout with the bar
            // along the bottom: the open Duo upright, the iPad): the pages do not pick up the
            // bar's inset on this iOS (see MainTabView), and the dock sat under the bar.
            dockPlace(chat)
        }
            .modifier(DuoOpenPillTopBar(active: duoOpenPillBar) { duoStripTitleBar(chat) })
            .modifier(PillHolds(chat: chat, show: pillShow))
            // On a non-Duo one-column layout MorphTopBar draws the chat's controls; on open Duo upright the stock horizontal
            // navigation bar carries them; with the Duo's bars in the side strip (closed, on its side or as a book) the pill's
            // bar above. Elsewhere (iPad) this header draws over the thread. With `nonDuoStockChatBar` it is as upright.
            .overlay(alignment: .top) { if !MorphTopBar.active(model) && !stockHorizontalChatBar && !duoOpenPillBar { header(chat) } }
            // Voice mode runs out of sight under its pill, and in front on its own screen.
            .overlay(alignment: .top) {
                if HandsFreeSession.shared.isActive(for: chat), HandsFreeSession.shared.minimized {
                    HandsFreePill(chat: chat).padding(.top, nonDuoStockChatBar ? 8 : headerHeight + 6).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .fullScreenCover(isPresented: Binding(get: { HandsFreeSession.shared.isActive(for: chat) && !HandsFreeSession.shared.minimized },
                                                   set: { if !$0, HandsFreeSession.shared.isActive(for: chat) { HandsFreeSession.shared.minimized = true } })) {
                HandsFreeView(chat: chat).withAppModel().modelConfirmationCover()
            }
        #endif
    }

    #if os(iOS)
    /// The pill's bar on the Duo with its bars in the side strip: its height and bottom edge are the header's here (the
    /// attach panel's cap, the Voice Mode pill).
    private func duoStripTitleBar(_ chat: ChatSession) -> some View {
        DuoStripTitlePill(onSplitPage: inDetailColumn) {
            ChatTitlePill(chat: chat, show: pillShow, onProfile: { showProfile = true }, onRename: { renaming = true })
        }
            // Kept as the dock's height is: a fixed cap would be passed at the largest text sizes.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                if Self.keepsDockHeight($0, window: windowGeometry.bounds.height) { headerHeight = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerBottom = $0 }
            // One group, after the thread and the dock, as `header` has it: the thread runs up under the pill too, and the
            // accessibility hit test tries the last group first.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.header")
            .accessibilitySortPriority(-1)
    }
    #endif

    /// The header's Back: leaves the chat page.
    private func backFromHeader(_ chat: ChatSession) {
        dismiss()
    }

    /// Moves on when the chat is asked for again and this page couldn't open it (`AppModel.openAgain`).
    private var openTry: Int {
        guard inChats || model.isDuo, let id = route.storedID else { return 0 }
        return model.openTries[id] ?? 0
    }

    private func open() async {
        if loadError != nil { loadError = nil }
        guard let runtime = model.runtime else { couldNotOpen("No gateway connected."); return }
        do {
            // A read-only look at another bot's chat carries its bot on its own calls and leaves
            // the selected bot alone; a chat of ours selects its bot first.
            if !route.readOnly, let p = route.profile, !p.isEmpty, runtime.selectedProfile != p { runtime.selectedProfile = p }
            // Both by a name of their own here: the page may be gone before this is through, and what it began still goes on.
            let kept = self.start ?? ChatStarts.shared.kept(for: route)
            let start = kept ?? (route.storedID == nil ? ChatStarts.shared.start(for: route, on: runtime) : nil)
            if self.start == nil { self.start = start }
            // "Start voice mode" (the intent, or the Mac's ⇧⌘V with no chat open) belongs to the new chat from its first page
            // on: a page made anew has it too, Back ends it with the route, and no other chat finds it waiting (#936).
            if kept == nil, let start { start.voiceAskedUntil = model.takeVoiceMode() }
            var chat = self.chat
            // Stored chats return at once with the cached transcript and sync behind the header.
            // The chat keeps the bot it belongs to for as long as it is open, whatever is selected later.
            if let sid = route.storedID, start == nil {
                chat = try await runtime.openChat(storedID: sid, title: route.title, profile: route.profile)
                // Two pages can be up at once, each with one of the two. A page that shows its chat keeps it.
                if let mine = self.chat, mine.resumeError == nil, runtime.chats.contains(where: { $0 === mine }) { chat = mine }
            }
            // A new chat once, when its page first opens. This runs again each time the page comes back into view (Back
            // or a swipe from a Bot Chat opened over it): another new chat then took the place of the one written in,
            // blank, which stayed only in the list (#450). It runs on a page made anew too, which takes the same chat (#936).
            else if chat == nil, let start {
                let made = try await start.chat(for: route, on: runtime)
                // Signed in again while it was being made, or another gateway in use by now: a page that's still there asks
                // again on the connection in use, and one that's gone leaves the chat to the next (#936).
                guard made.runtime === model.runtime else {
                    if !Task.isCancelled { await open() }
                    return
                }
                chat = made
            }
            if self.chat !== chat {
                // The page is up, and another open chat has taken the place of the one it came up with (#725).
                if let chat, let was = pageLifecycle.counted, was !== chat {
                    pageLifecycle.show(chat)
                    model.chatAppeared(chat, page: pageID, tab: ownTab, chatsRoute: inChats ? route : nil, isNewChats: hasNewChat)
                }
                self.chat = chat
            }
            // The "Ask in a New Chat" words (#875): they sit in the composer, unsent, ahead of
            // any draft (the route's words are the fresher ones), and they seed once.
            if chat != nil, !seededPrefill, let prefill = route.prefillText, !prefill.isEmpty {
                seededPrefill = true
                composerText = prefill
            }
            // The draft is what this page last had, or that with words in front that came back while it was out of view (#924).
            // One that doesn't end in this bar's words is another window's.
            let mine = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let chat, composerText.isEmpty || chat.editingID == nil, let draft = ComposerDrafts.load(for: chat), draft != composerText,
               draft.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(mine) {
                composerText = draft
                // Words that still wait for the bar are in the draft too.
                if !route.readOnly { chat.unsent = [] }
            }
            if let chat, composerQuote.isEmpty { composerQuote = ChatViewMemory.quote(for: chat) }
            if !Task.isCancelled { pageLifecycle.barIsCurrent = true }
            // The compose sheet's model, when the gateway asks before it applies: the chat shows with the question, and
            // its voice mode and first message wait for the answer, so they run on the model the person chose (#27).
            // After Cancel, or a question dropped, they go on the chat's model, and the thread says so. Left before an
            // answer (this task is cancelled), nothing goes, and the next open asks again.
            if let chat, route.initialModel != nil, start?.hasBegun == false, let asked = chat.pendingModelConfirmation {
                let used = await chat.modelConfirmationAnswer(asked)
                if Task.isCancelled { return }
                // Here too: signed in again before the answer, the page goes on with the chat as it's opened there.
                guard chat.runtime === model.runtime else {
                    self.chat = nil
                    await open()
                    return
                }
                if !used { chat.noteModelKept() }
            }
            #if DEBUG
            // For a UI test: `-vory-test-stage <name>.pdf` stages a small PDF of that name in
            // the chat as it opens, where the system file picker cannot be driven.
            if let chat, chat.staged.isEmpty, let name = UserDefaults.standard.string(forKey: "vory-test-stage"), !name.isEmpty {
                let pdf = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[]/Count 0>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n"
                chat.stageAttachment(data: Data(pdf.utf8), name: name, kind: .pdf)
            }
            #endif
            // Opened for "Start voice mode": hands-free begins as soon as the chat exists, and only while its page is there.
            if let chat, !Task.isCancelled, start?.takeVoiceAsked() == true { HandsFreeSession.shared.start(chat: chat) }
            // The first message from the compose sheet goes out as soon as the chat exists, whatever becomes of this page. Only
            // over the connection in use: on another one it would be lost, so it stays for the page that opens the chat here.
            // What comes back may be here before the page counts as on screen, and then nothing tells the page (#924).
            if let chat, let start, chat.runtime === model.runtime, await !start.begin(route, in: chat), composerText.isEmpty, !Task.isCancelled {
                composerText = chat.takeUnsent(into: "", quote: "", comingUp: true).words
            }
            // Opened for voice mode (the Chats page's mic, the sheet's Voice mode): hands-free
            // begins once the first message, if any, is on its way, so the reply is spoken. Left meanwhile, it doesn't.
            if let chat, route.startVoice, !Task.isCancelled, start?.takeVoice() == true {
                // Not twice: a "Start voice mode" request may have started it a moment ago.
                if !HandsFreeSession.shared.isActive(for: chat) { HandsFreeSession.shared.start(chat: chat) }
            }
        } catch {
            // Cancelled: the page went, or it tries again. The next run says how it ends.
            if !Task.isCancelled { couldNotOpen(error.localizedDescription, ChatSession.OpenFailure(error), on: runtime.connection) }
        }
    }

    /// What the page says in place of a chat that couldn't be opened on this gateway.
    private func notOpened(_ why: String, _ failure: ChatSession.OpenFailure?, on gateway: GatewayConnection?) -> ChatNotOpened {
        let inUse = model.runtime.flatMap { $0.connection.id == gateway?.id ? $0 : nil }
        return ChatNotOpened(why: why, failure: failure, gateway: gateway?.name ?? "",
                             stray: inChats && route.storedID != nil && model.strayChat == route.storedID, state: inUse?.socketState)
    }
    /// The same for a chat whose attach failed; nil while there's something of the chat to show.
    private func notOpened(_ chat: ChatSession) -> ChatNotOpened? {
        guard let why = chat.resumeError, chat.items.isEmpty else { return nil }
        return notOpened(why, chat.openFailure, on: chat.runtime.connection)
    }

    private func couldNotOpen(_ why: String, _ failure: ChatSession.OpenFailure? = nil, on gateway: GatewayConnection? = nil) {
        loadError = why
        loadFailure = failure
        loadAsked = gateway
        let newChats = hasNewChat ? start ?? ChatStarts.shared.kept(for: route) : nil
        model.chatFailed(route, inChats: inChats, isNewChats: newChats != nil, bot: newChats?.bot(on: model.runtime?.connection.id))
    }

    // The thread, the dock, the header and the keyboard watcher live apart from the body: inside
    // it they tipped the type checker over its limit.
    private func thread(_ chat: ChatSession) -> some View {
        #if os(macOS)
        // The dock is a bottom inset on the Mac: the thread needs no margins of its own.
        let (dockTopArg, fallback, top, fade, hdrBottom): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0, 0)
        let stockTopBar = false
        let barBelow: CGFloat = 0
        let titlePill: PillShow? = nil
        #else
        let barBelow = stockBarInset
        // On the Duo a bar insets the thread natively: open upright the stock horizontal navigation bar; with its bars in
        // the side strip (closed, on its side or as a book) the pill's. With `nonDuoStockChatBar` it is as upright.
        // Everywhere else, reserve space for the floating header until measured.
        let stockTopBar = stockHorizontalChatBar || duoOpenPillBar
        let titlePill = titleIsPill ? pillShow : nil
        let (dockTopArg, fallback, top, fade, hdrBottom) = (
            dockTop,
            dockHeight + windowGeometry.keyboardOverlap,
            stockTopBar ? 0 : headerHeight + windowGeometry.safeArea.top,
            stockTopBar ? 0 : ChatStyle.bandFade,
            stockTopBar ? 0 : headerBottom
        )
        #endif
        // A notice in a Bot Chat opens no further one (#347). One opened read-only came from such a notice.
        return TranscriptView(chat: chat, onEditMessage: editMessage, onOpenBot: { openBot($0, from: chat) },
                       noticesOpen: !route.readOnly && !chat.isKnownBotChat, onReply: reply,
                       dockTop: dockTopArg, fallbackInset: fallback, barBelow: barBelow, topInset: top, keepsTopSafeArea: stockTopBar, headerBottom: hdrBottom, bandFade: fade,
                       pillShow: titlePill)
            #if os(iOS)
            // The thread's margins (header above, dock and keyboard below) add up to a minimum
            // height. On a small phone with the keyboard up, or any phone with a tall card in
            // the dock, that is more than the space above the keyboard; the screen was then
            // measured as too tall and centred, which slid the header up under the status bar
            // by half the excess. The thread takes whatever it is offered instead.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            #endif
            .overlay {
                if let words = notOpened(chat) {
                    words.page
                        // Centred in what is left above the composer and the keyboard.
                        .padding(.bottom, dockHeight + windowGeometry.keyboardOverlap)
                }
            }
            #if os(iOS)
            .overlay { BotChatOpening(chat: chat).padding(.bottom, dockHeight + windowGeometry.keyboardOverlap) }
            #endif
            .onChange(of: !chat.isResuming && chat.resumeError == nil, initial: true) { _, up in
                if up, inChats { model.chatCameUp(route.storedID) }
            }
    }

    /// Whether the dock's measured height is kept: over 0, since a zero-height report (the dock not yet laid out) must not
    /// empty the thread's fallback margin, and under the window's height, so a measure of the whole window isn't taken.
    /// `window` is the window's height, 0 where it isn't measured (the Mac's views get none): any height over 0 there.
    /// The bound was 400 pt, which the dock passes at the accessibility sizes; the half-open Duo's lift then read a stale
    /// height (#669).
    static func keepsDockHeight(_ height: CGFloat, window: CGFloat) -> Bool { height > 0 && (window <= 0 || height < window) }

    /// A name or a status on one line, its line breaks and runs of spaces each one space; nil when it's blank, so a blank one
    /// draws no empty line in the title pill and leaves no comma in what it says.
    nonisolated static func pillLine(_ words: String?) -> String? {
        let parts = (words ?? "").split(whereSeparator: \.isWhitespace)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    #if os(iOS)
    /// #777: the dock in a frame that keeps the keyboard's region and not the home indicator's, so it ends at the keyboard's
    /// top with a keyboard and at the window's bottom edge without one. The keyboard's height above that edge is read from
    /// the frame in the layout pass that has the keyboard's inset, and the dock stands `ReplyBarRules.dockDistance` above
    /// the edge: its rest place, or the keyboard's top, whichever is higher. Nothing switches when the keyboard is
    /// announced, so the dock moves only as the keyboard's inset does: with its animation, and frame by frame in a swipe
    /// down. (59's shift and the bar's reserve switched ahead of that animation: the bar jumped before the keyboard moved,
    /// and after a swipe down it held where the keyboard had left it, then dropped.)
    private func dockPlace(_ chat: ChatSession) -> some View {
        GeometryReader { g in
            let keyboard = max(0, windowGeometry.bounds.height - g.frame(in: .global).maxY)
            let lift = foldLift(keyboard: keyboard)
            ZStack(alignment: .bottom) {
                #if DEBUG
                if Self.dockRestOn {
                    Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
                        .accessibilityElement().accessibilityIdentifier("debug.dockrest")
                        .accessibilityLabel(dockRestReadout(keyboard: keyboard, lift: lift))
                }
                #endif
                dock(chat).frame(maxWidth: wide ? ChatStyle.readingColumn : .infinity, alignment: .bottom)
                    .padding(.bottom, max(0, restDistance - keyboard) + lift)
                    .environment(\.chatHeaderBottom, chatHeaderBottom)
                    .environment(\.dockLift, lift)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { dockSlotBottom = $0 }
                    .onPreferenceChange(ComposerListReach.self) { listReach = $0 }
                    .onChange(of: listReach > 0) { _, open in if !open { liftHeldForList = false } }
                    .onChange(of: listReach > 0 && lift > 0) { _, lifted in if lifted { liftHeldForList = true } }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }
    #endif

    private func takeUnsent(_ chat: ChatSession) {
        guard !route.readOnly, !chat.unsent.isEmpty, chat.editingID == nil, !chat.resending else { return }
        let bar = chat.takeUnsent(into: composerText, quote: composerQuote, comingUp: !pageLifecycle.barIsCurrent)
        composerText = bar.words
        composerQuote = bar.quote
    }

    private func dock(_ chat: ChatSession) -> some View {
        BottomDock(chat: chat, text: $composerText, quote: $composerQuote, namespace: glassNamespace, readOnly: route.readOnly, notOpened: notOpened(chat))
            // Demo mode's chats put the keyboard away after a send (#490: swiping it away was hard); the app's own
            // chats keep it up for the next message.
            .environment(\.composerFocusesAfterSend, !chat.runtime.connection.isDemo)
            .disabled(chat.resumeError != nil && chat.items.isEmpty)
            // The message picked to answer, for a page made anew: the words are in `ComposerDrafts`.
            .onChange(of: composerQuote) { _, q in ChatViewMemory.setQuote(q, for: chat) }
            // Words that didn't go, from here or from a notification, and what a command gave back (#924). An edit in the bar
            // ends first.
            .onChange(of: chat.unsent, initial: true) { takeUnsent(chat) }
            .onChange(of: chat.editingID != nil || chat.resending) { takeUnsent(chat) }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                if Self.keepsDockHeight($0, window: windowGeometry.bounds.height) { dockHeight = $0 }
            }
            // The dock's top edge on screen, keyboard included: the thread measures its
            // own bottom edge the same way and keeps its last line above this. It follows
            // every frame of an interactive keyboard dismiss too: the thread's rows no longer
            // rebuild for it (TranscriptRow takes its open states as values), so the thread
            // rides with the keyboard instead of holding and jumping (2026-10-11).
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                dockTop = $0
                #if DEBUG
                // 59's frame read: the dock's top on every change, beside the thread's GEO lines (`-vory-geometry-log`).
                if ThreadGeometryWatch.log { Perf.stamp("DOCK top \(Int($0.rounded()))") }
                #endif
            }
            #if DEBUG
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { ChatPathProbe.shared.moved("dock", $0, $1) }
            #endif
    }
    private func header(_ chat: ChatSession) -> some View {
        // The fold of a partly open Duo, where it crosses the thread: the pill keeps off it.
        FoldReader { fold in
            // Back stays on a wide window too (2026-10-10): it clears the column.
            ChatHeader(chat: chat, fold: fold, showBack: true,
                       onBack: { backFromHeader(chat) }, onProfile: { showProfile = true }, onRename: { renaming = true }, onContext: { showContext = true },
                       onNewChat: { Task { await newChat() } }, onClose: { chat.runtime.closeChat(chat) { dismiss() } })
                // The header's own size and bottom edge (the reader around it is thread-sized):
                // its height, and its bottom in window space for the thread's top margin.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if $0 < 200 { headerHeight = $0 } }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerBottom = $0 }
                // The header's frame for the UI tests (a container of its own, as the dock).
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chat.header")
                .frame(maxHeight: .infinity, alignment: .top)
        }
            // One group for VoiceOver, placed after the thread and the dock in the accessibility
            // order. The accessibility hit test (XCUITest's isHittable, touch to explore) tries
            // the screen's elements from the last one back, as if the last were on top, and goes
            // into the first whose frame holds the point. The thread runs up under the header, so
            // with the header first (where its place on the screen put it) the thread was tried
            // first, and the last reply's group (each message is one) answered at Back's point.
            // Last, the header is tried first; drawn on top, it is also what a finger finds.
            // A swipe through the screen now reaches it after the composer: VoiceOver starts on
            // Back when the chat opens, and the pill is a heading for the rotor (`ChatHeader`).
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(-1)
    }
    // The confirmation alert's pieces live apart from the body: inside it they tipped the type
    // checker over its limit.
    private var confirmShown: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil; model.approvalConfirm = nil } })
    }
    @ViewBuilder private func confirmButtons(_ asked: ApprovalConfirm, chat: ChatSession) -> some View {
        let deny = asked.choice == "deny"
        Button(deny ? "Deny" : "Allow once", role: deny ? .destructive : nil) {
            if let card = chat.approvalCard(named: [asked.cardID]) {
                Task { await chat.respond(card: card, result: ["choice": .string(asked.choice)]) }
            }
            confirming = nil; model.approvalConfirm = nil
        }
        Button("Cancel", role: .cancel) { confirming = nil; model.approvalConfirm = nil }
    }
    @ViewBuilder private func confirmMessage(_ asked: ApprovalConfirm, chat: ChatSession) -> some View {
        if let card = chat.approvalCard(named: [asked.cardID]), let a = card.approval {
            Text([a.description, a.command].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        } else {
            Text("The request is no longer waiting.")
        }
    }

    /// A bubble's Edit & resend (`id`: the chat's last message of the person's own, edited in its place) or Copy to message
    /// (nil: its words for a new message) puts its words in the composer, asking first when they'd replace a draft (#556).
    private func editMessage(_ text: String, _ id: String?) {
        let draft = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isEmpty || draft == text.trimmingCharacters(in: .whitespacesAndNewlines) { takeIntoComposer(text, id) }
        else { replacingDraft = DraftReplacement(text: text, id: id) }
    }
    private func takeIntoComposer(_ text: String, _ id: String?) {
        guard let chat = resolvedChat else { return }
        if let id {
            // Not while a reply runs: the gateway can't take a turn back then, so the banner says to stop it first.
            guard chat.beginEdit(id) else {
                chat.banner = chat.isRunning ? "A reply is running. Stop it, then edit your message." : "Only your last message can be edited and sent again."
                return
            }
            // The edited message goes in its own place, not as a reply to another.
            composerQuote = ""
        } else {
            chat.cancelEdit()
        }
        composerText = text
    }
    private func reply(_ text: String) { withAnimation(.snappy) { composerQuote = text } }
    /// A "Messaged X" notice: X's chat opens read-only, or the banner says why it cannot.
    private func openBot(_ handle: String, from chat: ChatSession) {
        Task { if let why = await model.openBotChat(handle) { chat.banner = why } }
    }

    private func newChat() async {
        guard let runtime = model.runtime else { return }
        do {
            let fresh = try await runtime.newChat()
            let current = resolvedChat
            let swap = ConversationChatSwap.decide(
                pageOnScreen: pageLifecycle.isOnScreen,
                currentAfterAwait: current.map(ObjectIdentifier.init),
                fresh: ObjectIdentifier(fresh)
            )
            guard swap.onScreen != nil else { return }
            showContext = false
            #if os(iOS)
            showBarContextPopover = false
            #endif
            if swap.offScreen != nil, let previous = current {
                pageLifecycle.hide()
                _ = model.chatGone(previous, page: pageID)
            }
            chat = fresh
            // The route's chat from here on: a page made anew brought the one before back (#936).
            let kept = start ?? ChatStarts.shared.start(for: route, on: runtime)
            kept.put(fresh)
            start = kept
            pageLifecycle.show(fresh)
            model.chatAppeared(fresh, page: pageID, tab: ownTab, chatsRoute: inChats ? route : nil, isNewChats: true)
        } catch { loadError = error.localizedDescription }
    }

    #if os(macOS)
    /// "ops · <model> · Thinking…": the bot, its model, and the status while it works.
    private func macSubtitle(_ chat: ChatSession) -> String {
        let bot = chat.runtime.profiles.first { $0.name == chat.profileName }?.label ?? chat.profileName
        let model = chat.modelName.split(separator: "/").last.map(String.init) ?? chat.modelName
        var parts = [bot]
        if !model.isEmpty { parts.append(model) }
        // What it is working on, when the on-device model has written it; else the step it is on.
        if let line = chat.checkingLine { parts.append(line) } else if chat.isRunning { parts.append(ChatGoals.shared.goal(for: chat.storedID) ?? chat.statusLine ?? "Thinking…") } else if chat.showsSyncing { parts.append("Syncing…") }
        return parts.joined(separator: " · ")
    }
    #endif
}

/// Non-observed reference box tracking screen presence for a `ConversationView` instance without
/// triggering SwiftUI view invalidations.
@MainActor
final class ConversationPageLifecycle {
    /// Off screen, the page has its reply bar's draft to take again as it comes up.
    var isOnScreen = false { didSet { if !isOnScreen { barIsCurrent = false } } }
    /// The reply bar is what the person left or wrote: the page has taken the chat's draft since it came up, or something was
    /// written (#924).
    var barIsCurrent = false
    /// The chat this page counts for while it's up. It can come up before it has the one it keeps (#725).
    private(set) var counted: ChatSession?
    /// The new one first: with neither on screen, the new one could be the spare one of two, and go.
    func show(_ chat: ChatSession) { chat.cameOnScreen(); counted?.wentOffScreen(); counted = chat }
    /// The chat it counted for until now: what's left to do as the page goes is that one's.
    @discardableResult func hide() -> ChatSession? { defer { counted = nil }; counted?.wentOffScreen(); return counted }
}

/// The iPhone Duo vertical strip's transition settlement: the strip declares the context ring only
/// once a push or pop-back has settled (`ringItemDeclared`), so its `.topBarTrailing` item set never
/// changes mid-transition.
enum DuoStripTrailingGate {
    /// Pure UIKit navigation-transition settlement tracker driven by `DuoTabBarHider.Controller`.
    /// Ensures `settled` flips to `true` only after an appearance transition completes
    /// (`transitionCoordinator` gone, `viewDidAppear` fired, top of stack, in a window), never
    /// mid-push and never on a canceled interactive swipe, and resets when another controller
    /// finishes pushing on top of this chat so a later pop back follows the exact same rule.
    struct TransitionState: Equatable, Sendable {
        var settled = false
        var appeared = false
        var pendingAppearanceCoordinator = false

        nonisolated init() {}

        nonisolated mutating func willAppear(hasScheduledCoordinator: Bool) {
            appeared = false
            pendingAppearanceCoordinator = hasScheduledCoordinator
        }

        nonisolated mutating func appearanceCoordinatorCompleted(cancelled: Bool) {
            pendingAppearanceCoordinator = false
            if cancelled {
                appeared = false
            }
        }

        nonisolated mutating func didAppear() {
            appeared = true
        }

        nonisolated mutating func settleIfReady(
            hasActiveCoordinator: Bool,
            isTopInStack: Bool,
            hasWindow: Bool
        ) -> Bool {
            guard !settled,
                  appeared,
                  !pendingAppearanceCoordinator,
                  !hasActiveCoordinator,
                  isTopInStack,
                  hasWindow else {
                return false
            }
            settled = true
            return true
        }

        nonisolated mutating func didDisappear(
            stillInStack: Bool,
            isTopInStack: Bool,
            hasActiveCoordinator: Bool
        ) -> Bool {
            if !stillInStack {
                appeared = false
                pendingAppearanceCoordinator = false
                return false
            }
            guard !isTopInStack, !hasActiveCoordinator else {
                return false
            }
            appeared = false
            pendingAppearanceCoordinator = false
            let wasSettled = settled
            settled = false
            return wasSettled
        }
    }
}

/// Pure lifecycle decision for replacing a conversation page's chat after `runtime.newChat()`
/// completes: reads the active chat after the await, leaves teardown to `onDisappear` when the
/// page has already left, and ensures overlapping New Chat calls take the intermediate chat off
/// screen instead of leaking it.
struct ConversationChatSwap<ID: Equatable & Sendable>: Equatable, Sendable {
    var offScreen: ID?
    var onScreen: ID?

    nonisolated static func decide(
        pageOnScreen: Bool,
        currentAfterAwait: ID?,
        fresh: ID
    ) -> ConversationChatSwap {
        guard pageOnScreen else {
            return ConversationChatSwap(offScreen: nil, onScreen: nil)
        }
        let outgoing = (currentAfterAwait != fresh) ? currentAfterAwait : nil
        return ConversationChatSwap(offScreen: outgoing, onScreen: fresh)
    }
}

/// Clears the chat's delivered notifications as its items arrive while it is in front. Its own
/// view so only it depends on the items: a reply writes them on every streamed token, and read in
/// ConversationView's body they ran the whole page again each time (14 times a second on a long
/// reply, with its sheets, alerts and the dock re-evaluated).
private struct ClearsDelivered: View {
    @Environment(AppModel.self) private var model
    let chat: ChatSession
    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: chat.items.count) { old, new in
                guard model.visibleChatID == chat.storedID else { return }
                LocalNotifier.clearDelivered(for: chat.storedID)
                Perf.stamp("notifications: cleared for \(chat.storedID) (items \(old) → \(new) while shown)")
            }
    }
}

/// Composer + queue + cards, in one glass container so the composer morphs into an approval card.
struct BottomDock: View {
    @Bindable var chat: ChatSession
    @Binding var text: String
    @Binding var quote: String
    var namespace: Namespace.ID
    /// Another bot's chat: a Read-only pill where the composer would be.
    var readOnly = false
    /// What the page says in place of the chat, if it couldn't be opened.
    var notOpened: ChatNotOpened?
    /// Under the composer, to the dock's bottom edge.
    static let bottomPadding: CGFloat = 8
    /// How far above the composer's bottom edge its open list (+, "/") reaches, 0 with none open.
    @State private var listReach: CGFloat = 0
    /// What VoiceOver has said of the lost message (`lostKey`).
    @State private var lostSaid: [String]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The container is what lets the composer morph into a card; menus presented from
        // inside it (the + button) did not take taps on the phone, so the container only wraps
        // what morphs, and the composer draws its own glass.
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                // A chat that lost its live attach (#641): a quiet line while it's tried again, a banner with Try again
                // from a minute. Above the banner, so it's in the same place on the iPhone, the Duo, the iPad and the Mac.
                if chat.reattachShow != .none {
                    ReattachRow(chat: chat)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let banner = chat.banner, notOpened?.allows(banner: banner) ?? true {
                    HStack {
                        // All the width beside the button, and no Spacer: words that scroll want the width too, and would share it.
                        BannerWords(words: banner, identifier: "chat.banner")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // A 44 pt square to hit, the glyph its usual size: the audit's smallest target, as Cancel editing's.
                        Button { chat.banner = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    // The words keep their padding; the button's square sets the banner's height where it's taller, its
                    // glyph where it was.
                    .padding(.leading, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                // Over the strip, as nothing in it starts before this is discarded. Not in another bot's chat, which is only to read.
                if !readOnly, let line = chat.lostMessageLine {
                    LostMessageRow(chat: chat, line: line)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if !chat.queue.isEmpty { QueueStrip(chat: chat) }
                if readOnly {
                    // Another bot's chat, opened from a notice: look, don't type, and leave its
                    // cards to its owner.
                    Label("Read-only", systemImage: "lock")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("dock", in: namespace)
                        .accessibilityLabel("Read-only: this is another bot's chat")
                } else if let card = chat.firstCard {
                    // No long-press menu on any card: an approval is answered on its own buttons,
                    // which offer exactly the gateway's choices, "Always" asking first. The menu an
                    // approval card had (all four choices, Always without a question) never opened
                    // inside this glass container anyway (26).
                    PendingCardView(chat: chat, card: card)
                        .glassEffectID("dock", in: namespace)
                } else {
                    ComposerView(chat: chat, text: $text, quote: $quote, namespace: namespace)
                }
            }
            // The dock's frame for the UI tests and the accessibility hit test (its own container: an identifier on a
            // plain view goes to every child, and the composer lost its name). Without the shape the container's frame
            // was its top glass element's alone, wherever the modifier sat: the banner, else the queued strip, else the
            // composer from 10 pt above where it's drawn. With a banner up the composer's controls lay outside the
            // dock, where the hit test missed Send and the box (#564). The accessibility kind of content shape gives it
            // the stack's whole rect.
            .accessibilityElement(children: .contain)
            // Up to the top of an open list too: it's drawn above the stack (#982).
            .contentShape(.accessibility, DockRoom(listReach: listReach))
            .onPreferenceChange(ComposerListReach.self) { listReach = $0 }
            .accessibilityIdentifier("chat.dock")
            .padding(.horizontal, 12)
            .padding(.bottom, Self.bottomPadding)
        }
        .animation(.snappy, value: chat.firstCard?.id)
        // With Reduce Motion the row only fades: no spring, nothing that moves (#641).
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: chat.banner)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: chat.reattachShow)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: lostKey)
        // VoiceOver hears the banner once when it comes, and once that the chat is back if it had come; the quiet line
        // is read in order, never announced, so a flaky network doesn't chatter (#641).
        .onChange(of: chat.reattachShow) { was, now in
            if now == .failed, was != .failed { Self.announce(ChatSession.reattachFailedLine) }
            if now == .none, was == .failed { Self.announce(ChatSession.reattachBackLine) }
        }
        // Once as it comes, and once more when the gateway's check is over and it can be discarded. Not again after a reconnect.
        .onChange(of: lostKey) { _, now in
            if let now, now != lostSaid, let line = chat.lostMessageLine { Self.announce([line.quote, line.says].compactMap(\.self).joined(separator: "\n")) }
            if now != nil || chat.lostMessage == nil { lostSaid = now }
        }
    }

    /// Which lost message stands in the dock, and whether it can be discarded.
    private var lostKey: [String]? {
        guard !readOnly, chat.lostMessageLine != nil, let lost = chat.lostMessage else { return nil }
        return [lost.id, lost.isChecked ? "checked" : ""]
    }

    static func announce(_ words: String) {
        var spoken = AttributedString(words)
        spoken.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(spoken).post()
    }
}

/// The dock's rect for the accessibility hit test, and the room of the composer's open list above it: a point on the "/"
/// list lay outside the dock and found the thread behind it (#982).
struct DockRoom: Shape {
    /// From the dock's bottom edge up, 0 with no list open.
    var listReach: CGFloat

    func path(in rect: CGRect) -> Path {
        let top = min(rect.minY, rect.maxY - listReach)
        return Path(CGRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY - top))
    }
}

/// #641: a chat whose live attach was lost, tried again on its own. A quiet line while it's tried; from a minute, a
/// banner with Try again. No close button: it's a true state, and it goes when a try works.
struct ReattachRow: View {
    @Bindable var chat: ChatSession
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            if chat.reattachShow == .failed {
                banner.transition(.opacity)
            } else {
                // Static: no spinner, no moving dots. On a small glass capsule, as everything else in the dock is: the
                // thread scrolls under the dock, and bare words would sit on its text.
                Text("Reconnecting…").font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        // The quiet line becomes the banner by a cross-fade, never a move.
        .animation(.easeInOut(duration: 0.2), value: chat.reattachShow)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.reattach")
    }

    /// The words and Try again side by side; at the accessibility sizes the button goes under the words.
    private var banner: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                                  : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            BannerWords(words: ChatSession.reattachFailedLine, identifier: "chat.reattach.words")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { chat.tryAgain() } label: {
                Text("Try again").font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tries to connect this chat now")
            .accessibilityIdentifier("chat.reattach.tryAgain")
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// A message the gateway lost track of (#1038): which one, what waits for it, and Discard. In the shape of the banner with Try again.
/// No close button: it's a true state, and it goes once it's over.
struct LostMessageRow: View {
    var chat: ChatSession
    var line: LostMessage.Line
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the accessibility sizes the button goes under the words, out of the part that scrolls, and what's wrong comes first: only the
        // first lines are in sight there.
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            BannerWords(words: (isLarge ? [line.says, line.quote] : [line.quote, line.says]).compactMap(\.self).joined(separator: "\n"),
                        identifier: "chat.lost.words")
                .frame(maxWidth: .infinity, alignment: .leading)
            if chat.lostMessage?.isChecked == false {
                Button {
                    // Said either way: the row goes, or its words change while the focus stays on the button.
                    Task {
                        if await chat.discardLost(line.id) { BottomDock.announce("Discarded") }
                        else if chat.discardRefused, let line = chat.lostMessageLine { BottomDock.announce(line.says) }
                    }
                } label: {
                    Text("Discard").font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
                        .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(chat.discardWaits)
                .accessibilityValue(chat.discardWaits ? "Waiting for the gateway" : "")
                .accessibilityHint((line.startsMore ? "What waits behind it goes on. " : "") + "The message isn't sent again. Its words stay in Message History.")
                .accessibilityIdentifier("chat.lost.discard")
            }
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.lost")
    }
}

struct QueueStrip: View {
    @Bindable var chat: ChatSession
    @State private var editing: QueuedMessage?
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // In the primary color: the secondary one on the strip's glass fell short of contrast. Its size and weight set
            // it apart from the words (#811).
            Text("Queued (\(chat.queue.count))").font(.caption.weight(.semibold)).foregroundStyle(.primary)
            ForEach(chat.queue) { q in
                HStack(spacing: 0) {
                    // A Steer the running reply didn't take says so under the words (#811), read with them as one. A row
                    // with no note reads as it always has. The note is in the primary color and semibold, as the heading
                    // is: the secondary color, and then the regular weight in dark, fell short of contrast on the strip's
                    // glass.
                    VStack(alignment: .leading, spacing: 2) {
                        // Its files stand with it, not in the reply bar (#981): a paperclip and how many. In a message of only
                        // files that is its text.
                        if q.text.isEmpty, !q.files.isEmpty {
                            HStack(spacing: 4) { Self.paperclip; Text(Self.filesLine(q.files.count)) }.font(.subheadline)
                        } else {
                            Text(q.text).font(.subheadline).lineLimit(2)
                            if !q.files.isEmpty {
                                HStack(spacing: 4) { Self.paperclip; Text("\(q.files.count)").accessibilityLabel(Self.filesLine(q.files.count)) }
                                    .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                            }
                        }
                        if let note = q.note { Text(note).font(.caption.weight(.semibold)).foregroundStyle(.primary) }
                    }
                    .accessibilityElement(children: q.note == nil && q.files.isEmpty ? .contain : .combine)
                    Spacer()
                    // Into the running turn now (#546), as the composer's Steer now: only while a turn runs. In the system's
                    // bordered style, as a capsule (#811): the word on a tinted capsule of the page's own background fell
                    // short of contrast in dark. Its tint is the primary color: the bordered style draws its word and fill in
                    // the tint, over any color the label sets, and the accent's blue on its own fill fell short of contrast.
                    // In the large control size, the capsule itself is the tap target,
                    // at least 44 points each way: a frame outside the button would size its layout, not where it takes a tap.
                    // None on a message with files (#981): a steer takes words only.
                    if chat.isRunning, q.files.isEmpty {
                        Button {
                            // The focused Steer goes with its row while the Steer is out: VoiceOver is told what happened,
                            // a refusal or a failure, once the strip is back, if it still holds then (#811).
                            Task {
                                guard let words = await chat.steerQueued(q.id) else { return }
                                Self.announce(words) { [chat = self.chat, id = q.id] in chat.steerWordsStillShown(words, for: id) }
                            }
                        } label: {
                            // One line at every size: squeezed at the largest it broke into "Stee" and "r".
                            Text("Steer").font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .tint(.primary)
                        .accessibilityHint("Sends it into the reply now")
                        .accessibilityIdentifier("queue.steer")
                    }
                    Button { editing = q; draft = q.text } label: {
                        Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Edit").accessibilityIdentifier("queue.edit")
                    Button(role: .destructive) { chat.removeQueued(q.id) } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Delete").accessibilityIdentifier("queue.delete")
                    .accessibilityHint(q.files.isEmpty ? "" : "Puts its files back in the message bar")
                }
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .alert("Edit queued message", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Message", text: $draft)
            Button("Save") { if let e = editing { Self.save(draft, for: e, in: chat) }; editing = nil }
            Button("Cancel", role: .cancel) { editing = nil }
        }
    }

    /// Save in "Edit queued message". With no words and no files there'd be nothing left to send: the message then stays as
    /// it was, as with Cancel (#981). Not a Save that's turned off: the system draws that one just as blue.
    static func save(_ words: String, for q: QueuedMessage, in chat: ChatSession) {
        guard !q.files.isEmpty || !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        chat.updateQueued(q.id, text: words)
    }

    private static var paperclip: some View { Image(systemName: "paperclip").accessibilityHidden(true) }
    private static func filesLine(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// Said to VoiceOver as the dock says its own lines (`BottomDock.announce`), but at high priority, and a moment after
    /// the strip has come back, so the layout's own change doesn't cut it off. Only if `stillShown` holds then: a reply's
    /// end in that moment may have cleared the note and sent the message.
    private static func announce(_ words: String, if stillShown: @escaping @MainActor () -> Bool) {
        let spoken: AttributedString = {
            var s = AttributedString(words)
            s.accessibilitySpeechAnnouncementPriority = .high
            return s
        }()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard stillShown() else { return }
            AccessibilityNotification.Announcement(spoken).post()
        }
    }
}

/// The floating chat header, built like the Messages one: a glass back circle, a centred pill with
/// the bot's avatar above the name (status while the agent works), and a glass … circle.
struct ChatHeader: View {
    @Bindable var chat: ChatSession
    /// The fold's frame in this header's coordinates when a partly open Duo has one here; the
    /// pill moves to the side of it with more room (nothing interactive sits on the fold).
    var fold: CGRect? = nil
    var showBack = true
    /// False: the chat shown, not worked with (onboarding's tour, #388): no … menu and no long press on the pill.
    var showsActions = true
    var onBack: () -> Void
    var onProfile: () -> Void
    var onRename: () -> Void
    var onContext: () -> Void
    var onNewChat: () -> Void
    var onClose: () -> Void
    @Environment(\.colorScheme) private var scheme
    /// The bot pops into the header the way a contact does in Messages.
    @State private var popped = false
    /// VoiceOver starts on Back when the chat opens, as it did while the header came first in
    /// the screen's order: it comes last now (see `ConversationView.header`), and the first
    /// element would otherwise be the oldest message laid out.
    @AccessibilityFocusState private var backFocused: Bool
    /// On the Duo's side with the list beside the chat there is no Back: VoiceOver starts on Chat info instead.
    @AccessibilityFocusState private var infoFocused: Bool
    @AppStorage(ChatStyle.headerShowsTitle) private var headerShowsTitle = false
    /// The pill's frame and the header's width, for keeping the pill off the fold.
    @State private var pillFrame: CGRect = .zero
    @State private var headerWidth: CGFloat = 0
    /// Read here so a name saved on the bot's card (#315) redraws the header.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""
    private var botLabel: String { _ = namesRaw; return chat.runtime.profiles.first { $0.name == chat.profileName }?.label ?? chat.profileName }
    /// Read here so a shape changed on the bot's card re-seats the face on its pill.
    @AppStorage(BotAvatarStore.storageKey) private var avatarsRaw = ""
    /// A Bot Chat has the bot's name alone, at rest and at work, whichever name the setting puts first.
    private var nameAlone: Bool { chat.isKnownBotChat }
    private var headline: String { headerShowsTitle && !nameAlone ? chat.title : botLabel }
    private var idleLine: String { headerShowsTitle ? chat.subtitle : (chat.title.count > 30 ? String(chat.title.prefix(29)) + "…" : chat.title) }
    /// The pill's second line: while it works, the goal the on-device model wrote, else the step it is on.
    private var statusLine: String {
        let goal = chat.isRunning ? ChatGoals.shared.goal(for: chat.storedID) : nil
        return chat.checkingLine ?? (chat.isRunning ? (goal ?? chat.statusLine ?? "Thinking…") : (chat.showsSyncing ? "Syncing…" : idleLine))
    }

    #if os(iOS)
    @Environment(AppModel.self) private var model
    @Environment(\.wideLayout) private var wide
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The header's frame in the window, on the Duo's side: the band is placed in window points from it.
    @State private var sideFrame: CGRect = .zero
    /// The chat list stands beside the chat (2026-10-28, #542: no Back then): the pane starts past the window's
    /// leading safe edge, the split's list column at its side. With that column hidden the pane runs from the edge.
    private var listBeside: Bool { wide && sideFrame.minX > windowGeometry.safeArea.leading + 1 }
    /// The Duo with its bars in the side strip: UIKit's vertical side strip carries stock Back and More, while
    /// `messagesSide` draws only the bot face, name/status and `ChatBand` at top-left. The chat itself shows
    /// `DuoStripTitlePill` there (`ConversationView.duoOpenPillBar`), so only the tour's chat card reaches this.
    private var duoSide: Bool { model.tabBarVertical && StatusStrip.side(of: windowGeometry.safeArea) != nil }
    @State private var showContextPopover = false
    private var showsHeaderContextRing: Bool { ContextRingPlacement.current == .topBar }
    #else
    private var duoSide: Bool { false }
    #endif

    var body: some View {
        #if os(iOS)
        if duoSide { messagesSide } else { pillHeader }
        #else
        pillHeader
        #endif
    }

    #if os(iOS)
    /// The Duo on its side, like Messages there (2026-10-28, #542): the face (no glass behind it) and the name at the
    /// chat pane's top left, centred on the status's middle (y 48), as one Chat info button; Messages' band behind the
    /// row (`ChatBand`). Back (when the list is hidden) and More are real stock bar items in UIKit's vertical side strip
    /// (`ConversationView`), leaving status, Live Activities, keyboard placement and VoiceOver order to the system.
    private var messagesSide: some View {
        HStack(spacing: 0) {
            sideChatInfo
            Spacer(minLength: 0)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, 16)
        .padding(.top, TopBarRoom.bandRowTop)
        // The band's reach under the row is the header's too, so the thread starts under the band, as in Messages.
        .padding(.bottom, ChatBand.reach)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sideFrame = $0 }
        .background(alignment: .topLeading) {
            // From the window's top, out to its trailing edge and a quarter of the face under the row (the header's own
            // bottom, less the band's soft foot); not down the strip, where the stock bar items stand on their own glass.
            if sideFrame.width > 0 {
                ChatBand(width: sideFrame.width, bottom: sideFrame.maxY - ChatBand.foot)
                    .offset(y: -sideFrame.minY)
            }
        }
        // One surface, as the pill's header is: a tap on its empty part stays on it and never reaches the thread under the
        // band. Behind the controls and out of VoiceOver's tree.
        .background { Color.clear.contentShape(.rect).onTapGesture {}.accessibilityHidden(true) }
        // Beside the list (no Back), start VoiceOver on Chat info.
        // Not in the tour (no Back there at all): it keeps VoiceOver on its own card.
        .task(id: sideFrame.width > 0) {
            guard sideFrame.width > 0 else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if showBack && listBeside {
                infoFocused = true
            }
        }
    }

    /// The face and the name beside it, one Chat info button, as the pill is: a tap opens Bot info and
    /// the face reacts; a long press offers Rename chat and Bot info (the Large Content Viewer instead at the accessibility
    /// sizes), and VoiceOver has both as actions. In the tour (no actions) only the tap.
    private var sideChatInfo: some View {
        let open = {
            BotAmbient.shared.tap(profile: chat.profileName, session: chat.storedID)
            BotAmbient.shared.markArrival(profile: chat.profileName)
            onProfile()
        }
        return Button(action: open) {
            // No glass behind the face: the bot alone, as a contact's photo in Messages (2026-10-28).
            HStack(spacing: ChatNameLines.faceGap) {
                BotAvatar(profile: chat.profileName, size: 44, active: chat.isRunning,
                          mood: BotFaceView.Mood(session: chat.storedID, state: chat.botState))
                    .allowsHitTesting(false)
                    #if DEBUG
                    .modifier(MorphFramesProbe.RecordFace(shown: true))
                    #endif
                ChatNameLines(name: headline, line: statusLine)
                    #if DEBUG
                    .modifier(MorphFramesProbe.Mark(key: "name"))
                    #endif
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The long press: Rename chat and Bot info; at the accessibility sizes the Large Content Viewer, which takes the
        // long press there. One view either way: a branch around it gave VoiceOver an element the whole header's size once
        // its focus came to Chat info (the gate's frames, #542).
        .modifier(PillMenu(on: showsActions && !typeSize.isAccessibilitySize, renames: !chat.isKnownBotChat, onRename: onRename, onProfile: onProfile))
        .accessibilityShowsLargeContentViewer { Label(chat.title, systemImage: "person.text.rectangle") }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chat info: \(chat.title), \(chat.subtitle)")
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityAction { open() }
        .modifier(ChatInfoActions(on: showsActions, renames: !chat.isKnownBotChat, onRename: onRename, onProfile: onProfile))
        .accessibilitySortPriority(2)
        .accessibilityIdentifier("chat.titlePill")
        .accessibilityFocused($infoFocused)
    }
    #endif

    /// Everywhere else: the pill with the bot seated on it, between Back and More.
    private var pillHeader: some View {
        // No glass container here: a container draws its glass on a layer above the rest, and
        // the pill covered the bot sitting on it.
        HStack(alignment: .top, spacing: 12) {
            if showBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain).accessibilityLabel("Back").accessibilityIdentifier("chat.back")
                .accessibilityFocused($backFocused)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            Spacer(minLength: 0)
            Button {
                // The bot on the pill reacts to the tap as it does elsewhere, and the plate opens.
                BotAmbient.shared.tap(profile: chat.profileName, session: chat.storedID)
                #if os(iOS)
                // Bot info covers the face at once: its own face plays the reaction as it lands.
                BotAmbient.shared.markArrival(profile: chat.profileName)
                #endif
                onProfile()
            } label: {
                // Seated on the pill by its base; while it asks (the "!"), it lifts clear so the
                // dot does not cover the name. In a Bot Chat it stays seated: the header has one height, and the
                // thread under it stands still.
                VStack(spacing: chat.botState == .awaitingApproval && !nameAlone ? 2 : -(9 + 52 * BotFace.seatDrop(BotAvatarStore.choice(for: chat.profileName, overrides: BotLookMaps.map(avatarsRaw)).spec(hex: "").shape))) {
                    // The bot sits on the pill, its base a few points over the top edge (measured from
                    // the shape, not the frame), like a contact photo in Messages; it springs in from
                    // small on the first appearance.
                    BotAvatar(profile: chat.profileName, size: 52, active: chat.isRunning,
                              mood: BotFaceView.Mood(session: chat.storedID, state: chat.botState))
                        .opacity(popped ? 1 : 0)
                        .zIndex(1)
                        // The face's own tap gesture would swallow the tap before the button saw
                        // it; the whole plate, bot included, is one target.
                        .allowsHitTesting(false)
                    VStack(spacing: 1) {
                        let name = HStack(spacing: 3) {
                            // Hug the text like Messages does; long titles are shortened in code rather
                            // than letting a max-width frame stretch the pill across the screen.
                            Text(headline.count > 26 ? String(headline.prefix(25)) + "…" : headline).font(.caption.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                        if nameAlone {
                            // As tall as with a second line, the name in the middle.
                            ZStack {
                                VStack(spacing: 1) { Text(" ").font(.caption.weight(.semibold)); Text(" ").font(.caption2) }.hidden()
                                name
                            }
                        } else {
                            name
                            // Shortened in code like the title: a compaction notice runs to a full
                            // sentence, and the pill would stretch to the edges for it.
                            // While it works: the goal the on-device model wrote, else the step it is on.
                            let goal = chat.isRunning ? ChatGoals.shared.goal(for: chat.storedID) : nil
                            let status = chat.checkingLine ?? (chat.isRunning ? (goal ?? chat.statusLine ?? "Thinking…") : (chat.showsSyncing ? "Syncing…" : idleLine))
                            Text(status.count > 42 ? String(status.prefix(41)).trimmingCharacters(in: .whitespaces) + "…" : status)
                                .font(.caption2).lineLimit(1)
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                                .animation(.snappy, value: chat.statusLine)
                                .animation(.snappy, value: goal)
                                .animation(.snappy, value: chat.botState == .awaitingApproval)
                        }
                    }
                    .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 6)
                    // Its full height, but never wider than the room between the circles: with
                    // larger text the lines end in "…" (a pill that kept its width pushed the back
                    // circle off the screen).
                    .fixedSize(horizontal: false, vertical: true)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Off the fold of a partly open Duo: to whichever side has more room.
            .offset(x: FoldAvoidance.offset(for: pillFrame, fold: fold, in: headerWidth))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chatHeader")) } action: { pillFrame = $0 }
            // The pill is offered that room before the spacers beside it share what is left, so
            // it is cut short only when its text does not fit.
            .layoutPriority(1)
            .onAppear { withAnimation(.easeOut(duration: 0.25).delay(0.05)) { popped = true } }
            // A long press on the pill offers the rename; a tap opens the card as before.
            .modifier(PillMenu(on: showsActions, renames: !chat.isKnownBotChat, onRename: onRename, onProfile: onProfile))
            .accessibilityLabel(nameAlone ? chat.botChatInfo(bot: botLabel) : "Chat info: \(chat.title), \(chat.subtitle)")
            // The chat's title, as a navigation bar's is: the rotor's Headings reach the header
            // from anywhere in the thread.
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("chat.titlePill")
            Spacer(minLength: 0)
            if showsActions {
                headerTrailingActions
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 16)
        .coordinateSpace(.named("chatHeader"))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
        .padding(.top, 4)
        // The bar is one surface, like the Messages header: a tap anywhere on it stays on it and
        // never reaches the thread scrolling underneath (a tool card would otherwise expand).
        .contentShape(.rect)
        .onTapGesture {}
        // Once the push has settled: VoiceOver moves to the new screen's first element when the
        // transition ends, and would take over a request made before it.
        .task {
            try? await Task.sleep(for: .milliseconds(600))
            backFocused = true
        }
    }

    @ViewBuilder private var headerTrailingActions: some View {
        #if os(iOS)
        if showsHeaderContextRing {
            HStack(spacing: 0) {
                BarContextRingButton(chat: chat, fill: chat.contextFill, isPresented: $showContextPopover)
                Menu {
                    ChatMenuItems(chat: chat, onProfile: onProfile, onRename: onRename, onContext: onContext, onNewChat: onNewChat, onClose: onClose, botPage: chat.botPage)
                } label: {
                    Image(systemName: "ellipsis").font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain)
                .accessibilityLabel("Chat options")
                .accessibilityShowsLargeContentViewer { Label("Chat options", systemImage: "ellipsis") }
                .accessibilityIdentifier("chat.more")
            }
            .frame(height: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            headerMoreCircle
        }
        #else
        headerMoreCircle
        #endif
    }

    private var headerMoreCircle: some View {
        Menu {
            ChatMenuItems(chat: chat, onProfile: onProfile, onRename: onRename, onContext: onContext, onNewChat: onNewChat, onClose: onClose, botPage: chat.botPage)
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.semibold))
                .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
        }
        .menuStyle(.button).buttonStyle(.plain)
        .accessibilityLabel("Chat options")
        .accessibilityIdentifier("chat.more")
    }
}

/// The header pill's long-press menu, where the header has its actions (`ChatHeader.showsActions`).
private struct PillMenu: ViewModifier {
    var on: Bool
    /// Not in a Bot Chat, which keeps its name.
    var renames: Bool
    var onRename: () -> Void
    var onProfile: () -> Void

    func body(content: Content) -> some View {
        if on {
            content.contextMenu {
                if renames { Button(action: onRename) { Label("Rename chat", systemImage: "pencil") } }
                Button(action: onProfile) { Label("Bot info", systemImage: "person.text.rectangle") }
            }
        } else {
            content
        }
    }
}

/// The name beside a chat's face on the Duo, like a contact's in Messages' bar (#542): the bot's name with a small
/// chevron, and under it the chat's title (or its step while it works), plain text, left-aligned, no glass. At XXXL and
/// up the name alone, so the row keeps inside its band. The line takes the longest cut that fits whole: a line cut by its
/// frame is clipped text to VoiceOver's audit. In the morph bar and in the header on the Duo's side.
struct ChatNameLines: View {
    /// Between the face and the name: a quarter of the face's 44 pt, as in Messages' bar (2026-10-28).
    static let faceGap: CGFloat = 11
    var name: String
    var line: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let cut = { (n: Int) in line.count > n ? String(line.prefix(n - 1)) + "…" : line }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Text(name.count > 26 ? String(name.prefix(25)) + "…" : name).font(.headline).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            }
            if typeSize < .xxxLarge {
                ViewThatFits(in: .horizontal) {
                    Text(cut(42)).fixedSize(); Text(cut(34)).fixedSize(); Text(cut(28)).fixedSize()
                    Text(cut(22)).fixedSize(); Text(cut(16))
                }
                .font(.footnote).lineLimit(1).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
    }
}

#if os(iOS)
/// A chat's band on the Duo, like Messages' (2026-10-28, #542): the system bars' own material behind the chat's
/// controls, from the window's top down to `bottom` and from where it's drawn out to `width`, so the thread never runs
/// through the name or the controls: opaque to its bottom, then a short soft foot. Never down the status column: Back
/// and More stand there on their own glass, as UIKit's own items do (#549: a part down the column hung below More as a
/// block). In points from its own top-left, laid at the window's top; no taps, and VoiceOver doesn't read it.
struct ChatBand: View {
    /// How far the band reaches under the face's row: a quarter of the face's 44 pt, as Messages' does (2026-10-28).
    static let below: CGFloat = 11
    /// Its soft edge past that: short, so the band reads as reaching there, not as fading out from the row.
    static let foot: CGFloat = 4
    /// All the band takes under the row: the thread starts past it.
    static var reach: CGFloat { below + foot }
    var width: CGFloat
    /// Its opaque part's bottom, from the window's top; the foot fades past it.
    var bottom: CGFloat

    var body: some View {
        Rectangle().fill(.bar)
            .frame(width: max(0, width), height: bottom + Self.foot)
            .mask(Self.fade(to: bottom))
            #if DEBUG
            // Its opaque part, for the readout ("band" in debug.morphframes).
            .background(alignment: .topLeading) {
                Color.clear.frame(width: max(0, width), height: bottom).modifier(MorphFramesProbe.Mark(key: "band"))
            }
            #endif
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Opaque down to `bottom`, then gone over the foot.
    private static func fade(to bottom: CGFloat) -> LinearGradient {
        let h = bottom + foot
        return LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, bottom / max(1, h))),
                                      .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
    }
}

/// The bar the pill stands in, on the Duo with its bars in the side strip only (closed, on its side or as a book):
/// elsewhere the page stays as it is.
private struct DuoOpenPillTopBar<Bar: View>: ViewModifier {
    var active: Bool
    @ViewBuilder var bar: () -> Bar

    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content.safeAreaBar(edge: .top, spacing: 0) { bar() }
        } else {
            content
        }
    }
}

/// The title pill's bar on the Duo with its bars in the side strip (closed, on its side or as a book): the pill
/// (`ChatTitlePill`, a group's `GroupTitlePill`) at the thread's leading edge, off the fold of a Duo held as a book (`PillPlace`).
struct DuoStripTitlePill<Pill: View>: View {
    /// On the Chats split page the pill stands level with the list's header, 48 pt down to their middles. With the list hidden
    /// too, so the title keeps its place as the list comes and goes.
    var onSplitPage: Bool
    @ViewBuilder var pill: () -> Pill

    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.reservedRegions) private var regions
    @Environment(\.layoutDirection) private var direction
    /// The bar in the window, as wide as it's offered (`OfferedWidth`): read on the pill and its margins, which are worked out
    /// from it, it would hold a width it no longer has, as after a fold.
    @State private var barFrame: CGRect = .zero
    /// What the system keeps for itself in the bar's leading corner: the button that brings a hidden list back.
    @State private var corner: CGFloat = 0
    @AccessibilityFocusState private var infoFocused: Bool

    /// The list stands beside the chat: the pane starts past the window's leading safe edge.
    private var listBeside: Bool { barFrame.minX > windowGeometry.safeArea.leading + 1 }

    private var span: PillPlace.Span {
        PillPlace.span(in: barFrame.width, fold: regions.verticalFold?.offsetBy(dx: -barFrame.minX, dy: 0),
                       rightToLeft: direction == .rightToLeft, from: PillPlace.start(after: corner, listHidden: onSplitPage && !listBeside))
    }

    var body: some View {
        OfferedWidth {
            pill()
                .accessibilitySortPriority(2)
                .accessibilityFocused($infoFocused)
                .frame(maxWidth: span.room, alignment: .leading)
                .padding(.leading, span.start)
                .padding(.top, onSplitPage ? 24 : 8).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { barFrame = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.topLeading.width } action: { corner = $0 }
        // Not before the bar is measured: it could stand over the fold.
        .opacity(barFrame.width > 0 ? 1 : 0)
        // Beside the list VoiceOver starts on Chat info.
        .task(id: barFrame.width > 0) {
            guard barFrame.width > 0 else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled, listBeside { infoFocused = true }
        }
    }
}

/// Offers its view `most` in width, and is as wide as the view then is, whatever it is offered itself. Apple's bar gives an
/// item the least width it answers with, room or not: the names would be gone. A frame with a maximum width takes all of it,
/// and a view alone would answer without knowing the limit.
struct WidthLimit: Layout {
    var most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: most, height: proposal.height)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        // A bar can give less than the view asked for, and it rounds what it gives down to whole points. Without that point back,
        // a name that fits could lose a step.
        view.place(at: bounds.origin, proposal: ProposedViewSize(width: min(bounds.width + 1, most), height: proposal.height))
    }
}

/// `WidthLimit` for a title that has the ring and More beside it in Apple's bar: at the larger text sizes they need more of it.
private struct BesideTheButtons<Title: View>: View {
    var window: CGSize
    var onPhone: Bool
    /// `PillPlace.listButton` where that button stands before Back, and what an iPhone's wider margin takes.
    var less: CGFloat
    @ViewBuilder var title: () -> Title
    @ScaledMetric(relativeTo: .body) private var pictures = PillPlace.phonePictures

    var body: some View { WidthLimit(most: PillPlace.barRoom(in: window, onPhone: onPhone, pictures: pictures) - less) { title() } }
}

/// In whole points and at least half a point wider than its view, where there is room: offered its own width again, the names
/// keep the cut they were measured with.
private struct WholeWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero, whole = (size.width + 0.5).rounded(.up)
        return CGSize(width: max(size.width, min(whole, proposal.width ?? whole)), height: size.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
    }
}

/// Tells `PillShow` which chat the page has and when the pill has to stay: while a card waits for an answer, and under
/// VoiceOver or Switch Control. On the page and not on the pill, which is made anew when the Duo is turned upright.
private struct PillHolds: ViewModifier {
    var chat: ChatSession
    var show: PillShow
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    private var held: Bool { PillReveal.holds(card: !chat.cards.isEmpty, voiceOver: voiceOver, switchControl: switchControl) }

    func body(content: Content) -> some View {
        content
            // Each time the page comes: back from one opened over it, or from another tab, the chat says which one it is.
            .onAppear { show.opened() }
            .onChange(of: ObjectIdentifier(chat)) { show.opened() }
            .onChange(of: held, initial: true) { _, on in show.hold(on) }
    }
}

/// The title pill's way out and in (`PillShow`): it fades, blurs and moves up, and with Reduce Motion it only fades. It keeps
/// its place in the layout, so the thread doesn't move and the face goes on where it was. Hidden, it takes no taps and
/// accessibility leaves it out: Bot info and Rename chat are in More as well.
struct PillComesAndGoes: ViewModifier {
    var show: PillShow
    /// Apple's bar: a tap in it that hits nothing sends the thread to its start.
    var inBar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown = show.shown, moved = !shown && !reduceMotion
        content
            // These three alone: a new status in the same update isn't animated with them.
            .animation(.easeOut(duration: 0.12)) {
                $0.opacity(shown ? 1 : 0)
                    .blur(radius: moved ? 8 : 0)
                    .offset(y: moved ? -PillPlace.away : 0)
            }
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            // Where it stood a tap brings it back, and the thread stays.
            .overlay { if inBar, !shown { Color.clear.contentShape(.rect).onTapGesture { show.back() }.accessibilityHidden(true) } }
    }
}

/// The chat's name in a glass pill with the bot's face in it, one Chat info button like the other headers' names: on the Duo
/// in a bar of its own beside the side strip (`DuoStripTitlePill`), and in Apple's bar open upright and on iPhones. The bot's
/// name and the chat's under it, or the other way around (Settings, Appearance); a Bot Chat has the bot's name alone. A tap
/// opens Bot info and the face reacts; a long press offers Rename chat and Bot info (the Large Content Viewer at the
/// accessibility sizes), and VoiceOver has both as actions. The names set its width, never a status.
private struct ChatTitlePill: View {
    /// The least, and what it is at the default text size: as tall as the buttons beside it.
    static func height(onPhone: Bool) -> CGFloat { onPhone ? 44 : 48 }
    /// At the accessibility sizes two tall lines would reach past a capsule's round ends.
    static func shape(_ size: DynamicTypeSize) -> AnyShape { size.isAccessibilitySize ? AnyShape(.rect(cornerRadius: 24)) : AnyShape(.capsule) }

    @Bindable var chat: ChatSession
    var show: PillShow
    /// In an iPhone's bar.
    var onPhone = false
    /// In Apple's bar, an iPhone's or the open Duo's upright.
    var inBar = false
    /// The text is at an accessibility size around a bar that keeps the pill's own smaller: a long press is the Large Content
    /// Viewer's alone there too.
    var largeText = false
    var onProfile: () -> Void
    var onRename: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(ChatStyle.headerShowsTitle) private var headerShowsTitle = false
    /// Read here so a bot's new name shows at once.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    private var bot: String {
        _ = namesRaw
        let label = chat.runtime.profiles.first { $0.name == chat.profileName }?.label
        return ConversationView.pillLine(label) ?? chat.profileName
    }
    /// The bot's name and the chat's, the one that leads first: in a Bot Chat always the bot's.
    private var names: [String] {
        guard let title = ConversationView.pillLine(chat.title) else { return [bot] }
        return headerShowsTitle && !nameAlone ? [title, bot] : [bot, title]
    }
    /// A card waiting for an answer, as the face's "!" has it (`ChatSession.botState`). While the bot works, the goal the
    /// on-device model wrote, else the step it is on.
    private var status: String? {
        if let line = chat.checkingLine { return line }
        if !chat.cards.isEmpty { return "Waiting for you" }
        if chat.isRunning {
            return ConversationView.pillLine(ChatGoals.shared.goal(for: chat.storedID)) ?? ConversationView.pillLine(chat.statusLine) ?? "Thinking…"
        }
        return chat.showsSyncing ? "Syncing…" : nil
    }
    /// The bot's name alone: its Bot Chat is named the same for every bot, and its face has the "!" and shows it at work.
    private var nameAlone: Bool { chat.isKnownBotChat }
    private var headline: String { names.first ?? bot }
    /// The name that doesn't lead: the second line at rest.
    private var restingLine: String? { names.dropFirst().first }
    /// Both names whole, then the status: the pill cuts them short, has the status in a name's place, and leaves the second
    /// line out in a Bot Chat and at the largest text sizes.
    private var spoken: String { "Chat info: " + (names + [status].compactMap { $0 }).joined(separator: ", ") }

    /// Not while it is hidden: Voice Control can press what no finger reaches.
    private func open() {
        guard show.shown else { return }
        BotAmbient.shared.tap(profile: chat.profileName, session: chat.storedID)
        BotAmbient.shared.markArrival(profile: chat.profileName)
        onProfile()
    }

    var body: some View {
        Button(action: open) { label }
            .buttonStyle(.plain)
            // A long press lifts the pill in its own shape.
            .contentShape(.contextMenuPreview, Self.shape(typeSize))
            .modifier(PillMenu(on: !largeText && !typeSize.isAccessibilitySize, renames: !chat.isKnownBotChat, onRename: onRename, onProfile: onProfile))
            .accessibilityShowsLargeContentViewer { Label(names.joined(separator: ", "), systemImage: "person.text.rectangle") }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits([.isButton, .isHeader])
            .accessibilityAction { open() }
            .modifier(ChatInfoActions(on: true, renames: !chat.isKnownBotChat, onRename: { if show.shown { onRename() } }, onProfile: { if show.shown { onProfile() } }))
            .accessibilityIdentifier("chat.titlePill")
            .modifier(PillComesAndGoes(show: show, inBar: inBar))
    }

    private var label: some View {
        TitlePillLabel(headline: headline, restingLine: restingLine, status: status, nameAlone: nameAlone, onPhone: onPhone) {
            BotAvatar(profile: chat.profileName, size: PillPlace.face, active: chat.isRunning,
                      mood: BotFaceView.Mood(session: chat.storedID, state: chat.botState))
        }
    }
}

/// What stands in the title pill, a single chat's or a group's: the face, the name that leads, and the second line.
struct TitlePillLabel<Face: View>: View {
    var headline: String
    /// The second line at rest.
    var restingLine: String?
    /// In the second line's place while there is one.
    var status: String?
    /// No second line, and no room kept for one.
    var nameAlone: Bool
    var onPhone = false
    /// `PillPlace.face` wide and tall.
    @ViewBuilder var face: () -> Face

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var leastWords = PillPlace.leastWords

    var body: some View {
        HStack(spacing: 8) {
            if typeSize.isAccessibilitySize {
                // No face at the accessibility sizes: the name needs the room.
                Text(headline).font(.subheadline.weight(.semibold)).lineLimit(2)
            } else {
                face()
                    // No target of its own: the button is face and pill together.
                    .allowsHitTesting(false)
                WholeWidth { lines }
            }
        }
        .padding(.leading, typeSize.isAccessibilitySize ? 14 : 6)
        .padding(.trailing, 14)
        .padding(.vertical, onPhone ? 4 : 5)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: 44, minHeight: ChatTitlePill.height(onPhone: onPhone), alignment: .leading)
        .glassEffect(.regular.interactive(), in: ChatTitlePill.shape(typeSize))
        .contentShape(.rect)
    }

    /// The name that leads, and under it the other one or the status. The names set the width: the status is laid over the
    /// second line and cut to the room there, so the pill is as wide while the bot works as at rest.
    private var lines: some View {
        let second = !nameAlone && typeSize < .xxxLarge
        let status = second ? self.status : nil
        let room = PillPlace.wordsRoom(scaled: leastWords)
        return ZStack(alignment: .leading) {
            // Room for a short status, as far as the bar has it.
            if second { Color.clear.frame(idealWidth: room, maxWidth: room, maxHeight: 0) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    fitted(headline)
                    Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).imageScale(.medium)   // Apple's bar has them large.
                }
                .font(.subheadline.weight(.semibold))
                // Primary, as the name is: the thread scrolls under the glass, and secondary is too faint over it.
                if second, restingLine != nil || status != nil {
                    fitted(restingLine ?? " ").font(.caption).opacity(status == nil ? 1 : 0)
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let status { fitted(status).font(.caption) }
        }
    }

    /// One line at the longest cut that fits whole: a line cut by its frame is clipped text to VoiceOver's audit. An iPhone's bar
    /// has room for some 10 to 28 letters, so the steps are finer there.
    @ViewBuilder private func fitted(_ words: String) -> some View {
        let cut = { (n: Int) in words.count > n ? words.prefix(n - 1).trimmingCharacters(in: .whitespaces) + "…" : words }
        if onPhone {
            ViewThatFits(in: .horizontal) {
                Text(cut(42)).fixedSize(); Text(cut(34)).fixedSize(); Text(cut(28)).fixedSize(); Text(cut(25)).fixedSize()
                Text(cut(22)).fixedSize(); Text(cut(19)).fixedSize(); Text(cut(16)).fixedSize(); Text(cut(13)).fixedSize()
                Text(cut(10)).fixedSize(); Text(cut(7))
            }
            .lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(cut(42)).fixedSize(); Text(cut(34)).fixedSize(); Text(cut(28)).fixedSize()
                Text(cut(22)).fixedSize(); Text(cut(16))
            }
            .lineLimit(1)
        }
    }
}

/// Rename chat and Bot info as VoiceOver actions, where the header has its actions (`ChatHeader.showsActions`).
private struct ChatInfoActions: ViewModifier {
    var on: Bool
    /// Not in a Bot Chat, which keeps its name.
    var renames: Bool
    var onRename: () -> Void
    var onProfile: () -> Void

    func body(content: Content) -> some View {
        if on {
            // One view whether it renames or not: that can become known while VoiceOver is on it.
            content.accessibilityActions {
                if renames { Button("Rename chat", action: onRename) }
                Button("Bot info", action: onProfile)
            }
        } else {
            content
        }
    }
}
#endif

/// The … menu's items, shared by the iOS header's glass circle and the Mac toolbar's button.
struct ChatMenuItems: View {
    @Bindable var chat: ChatSession
    var onProfile: () -> Void
    var onRename: () -> Void
    var onContext: () -> Void
    var onNewChat: () -> Void
    var onClose: () -> Void
    /// The page of a Bot Chat's bot, where the bar has no button for it. A menu outside the chat's stack leaves it out: the
    /// link would go nowhere.
    var botPage: BotsView.BotRoute? = nil

    var body: some View {
        let _ = Perf.tick("chat-menu-items")
        // A Bot Chat keeps its name, isn't filed or closed, and New Chat would put another chat in its place unsaid. Its bot's card
        // opens from the name in the bar.
        let botChat = chat.isKnownBotChat
        #if os(iOS)
        if let botPage { NavigationLink(value: botPage) { MenuLabel("Bot page", systemImage: "info.circle") } }
        #endif
        Menu {
            ModelMenuContent(chat: chat)
        } label: { MenuLabel("Model: \(chat.modelName.isEmpty ? "none" : (chat.modelName.split(separator: "/").last.map(String.init) ?? chat.modelName))", systemImage: "cpu") }
        ReasoningEffortMenu(chat: chat)
        Button(action: onContext) { MenuLabel("Context usage\(chat.contextFill.percent.map { " · \($0)%" } ?? "")", systemImage: "gauge.with.dots.needle.33percent") }
        if !botChat {
            Button(action: onProfile) { MenuLabel("Bot info", systemImage: "person.text.rectangle") }
            Button(action: onRename) { MenuLabel("Rename chat", systemImage: "pencil") }
        }
        Button { HandsFreeSession.shared.start(chat: chat) } label: { MenuLabel("Voice mode", systemImage: "waveform.badge.mic") }
        #if os(iOS)
        // The newest finished reply read aloud, as the Mac's Chat menu has it; again stops it.
        if let last = VoiceCoordinator.lastReply(in: chat.items) {
            Button { VoiceCoordinator.shared.toggleSpeaking(last) } label: {
                Label(VoiceCoordinator.shared.isSpeaking(last) ? "Stop Speaking" : "Speak Last Reply", systemImage: VoiceCoordinator.shared.isSpeaking(last) ? "stop.circle" : "speaker.wave.2")
            }
            .disabled(HandsFreeSession.shared.isActive)
        }
        #endif
        if !botChat { ChatProjectMenu(chat: chat) }
        Divider()
        if !botChat { Button(action: onNewChat) { MenuLabel("New Chat", systemImage: "square.and.pencil") } }
        Button { Task { await chat.refreshUsageAndContext() } } label: { MenuLabel("Refresh usage", systemImage: "arrow.clockwise") }
        if !botChat {
            Divider()
            Button(role: .destructive, action: onClose) { MenuLabel("Close session", systemImage: "xmark.circle") }
        }
    }
}

#if os(macOS)
/// The Mac has no pop gesture to put back; the chat sits in the split view's detail column.
struct InteractivePopEnabler: View {
    var body: some View { Color.clear }
}
#else
/// Re-enables the navigation controller's interactive pop gesture while its bar is hidden, and
/// lets it start anywhere on the screen (not only at the left edge) for one-handed use: a pan
/// recognizer on the navigation view drives the same targets as the edge gesture. Put one under
/// each tab's root page (and under a page that hides the bar); a stack gets exactly one pan,
/// owned by a delegate that lives as long as the stack does. (Earlier each pushed chat added its
/// own pan and left it behind with a dead delegate, so after a few chats a stack carried several
/// pans that began on ANY drag: threads that slid both ways, and no time reveal.)
struct InteractivePopEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) { c.enable() }

    private static var duoStockBackKey: UInt8 = 0

    static func apply(to nav: UINavigationController) {
        // On the Duo (stock TabView + stock visible navigation bar), UIKit owns its own system back button,
        // interactivePopGestureRecognizer (edge swipe), and interactiveContentPopGestureRecognizer (iOS 26+
        // content swipe) natively. Leaving edge.delegate and nav.view untouched preserves stock interactive
        // pop and bar morphing. Ensure each stack item carries a stock back button label so VoiceOver and
        // XCUITest announce "Chats" / "Back" instead of "" on the icon-only strip button.
        // On other iPhones under Apple's tab bar Back already speaks its page's name, and an item of ours makes the
        // bar empty Back and draw it again after each push. The iPad keeps our item, and the words beside the arrow.
        // Non-Duo iPhones and iPad keep FullScreenPop unchanged.
        if DuoState.shared.isDuo || nav.tabBarController != nil {
            if DuoState.shared.isDuo || UIDevice.current.userInterfaceIdiom == .pad { ensureStockBackLabel(on: nav) }
            return
        }
        FullScreenPop.install(on: nav)
    }

    /// Gives UIKit's stock Back button on Duo navigation stacks a non-empty spoken label without custom
    /// drawing or replacing the system back button.
    ///
    /// On the closed Duo's vertical side strip, root pages use `.pageHeading` (`.toolbar(removing: .title)`)
    /// and UIKit renders the stock back button as a 38x38 chevron-only circle whose own `accessibilityLabel`
    /// is empty (`""`) in both `VoiceOverOracle` and XCUITest's `XCUIElementSnapshot`. Configuring each stack
    /// controller's stock `navigationItem.backBarButtonItem` (with `title`, `accessibilityLabel`, and UIKit's
    /// stock `"BackButton"` identifier) plus `backButtonTitle` and `.minimal` display mode keeps the stock
    /// chevron-only rendering, bar morphing, and interactive swipe-back intact while exposing the spoken label.
    static func ensureStockBackLabel(on nav: UINavigationController) {
        let inTransition = nav.transitionCoordinator != nil
        for vc in nav.viewControllers {
            let item = vc.navigationItem
            if let existing = item.backBarButtonItem,
               objc_getAssociatedObject(existing, &duoStockBackKey) == nil {
                continue
            }
            // Avoid mutating an already-configured stock back item or the incoming top controller's
            // navigation item while a push/pop transition is in flight, which can force UIKit to
            // rebuild navigation bar strip items mid-handover.
            if inTransition, item.backBarButtonItem != nil || vc === nav.topViewController {
                continue
            }
            let rawTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rawTitle.isEmpty ? "Back" : rawTitle
            if item.backButtonTitle != label {
                item.backButtonTitle = label
            }
            if item.backButtonDisplayMode != .minimal {
                item.backButtonDisplayMode = .minimal
            }
            if let existing = item.backBarButtonItem {
                if existing.title != label { existing.title = label }
                if existing.accessibilityLabel != label { existing.accessibilityLabel = label }
                if existing.accessibilityIdentifier != "BackButton" { existing.accessibilityIdentifier = "BackButton" }
            } else {
                let back = UIBarButtonItem(title: label, style: .plain, target: nil, action: nil)
                back.accessibilityLabel = label
                back.accessibilityIdentifier = "BackButton"
                objc_setAssociatedObject(back, &duoStockBackKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                item.backBarButtonItem = back
            }
        }
    }

    final class Controller: UIViewController {
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); enable() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); enable() }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); enable() }
        func enable() {
            let nav = navigationController ?? parent?.navigationController
            #if DEBUG
            if parent != nil || nav != nil { PopProbe.recordEnablerNav(nav) }
            #endif
            guard let nav else { return }
            InteractivePopEnabler.apply(to: nav)
        }
    }
}

/// Marks a pushed page whose own Cancel is the only way back (`.cancelIsTheWayBack()`): neither
/// the edge swipe nor the full-screen pan pops it. A hidden child of the page's controller, read
/// by FullScreenPop. `-vory-form-swipe-on` lets the
/// swipe pop these pages again, in DEBUG only: Release never reads it.
struct NoSwipeBackMarker: UIViewControllerRepresentable {
    #if DEBUG
    static let off = ProcessInfo.processInfo.arguments.contains("-vory-form-swipe-on")
    #else
    static let off = false
    #endif
    final class Controller: UIViewController {
        override func loadView() { let v = UIView(); v.isUserInteractionEnabled = false; v.isHidden = true; view = v }
    }
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {}
    /// This page, or a controller inside it, carries the marker.
    static func marks(_ vc: UIViewController) -> Bool {
        var queue = [vc], seen = 0
        while let c = queue.popLast(), seen < 64 {
            seen += 1
            if c is Controller { return true }
            queue += c.children
        }
        return false
    }
}

extension View {
    /// A pushed page whose own Cancel is the way back: no system back arrow beside it, and no
    /// back swipe, which would drop what it holds unasked.
    func cancelIsTheWayBack() -> some View {
        navigationBarBackButtonHidden(true).background(NoSwipeBackMarker().frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// The one full-screen back pan of a navigation stack and the delegate for both it and the
/// system's edge gesture; kept alive on the navigation controller itself.
final class FullScreenPop: NSObject, UIGestureRecognizerDelegate {
    private static var key = 0
    private weak var nav: UINavigationController?
    private weak var pan: UIPanGestureRecognizer?
    /// The back swipe's progress for whoever draws along with it (RootView's tab bar): the
    /// fraction, and whether this is the end (then the fraction is 0 for a cancelled swipe or
    /// 1 for a completed one, to be animated over `duration`).
    nonisolated(unsafe) static var onProgress: ((_ fraction: CGFloat, _ ended: Bool, _ duration: Double) -> Void)?
    private var tracking = false
    /// The stack's depth when the swipe began: a pop that has already finished by the time
    /// the finger lifts (a quick flick) shows as one controller fewer.
    private var depthAtBegin = 0

    @objc private func track(_ g: UIPanGestureRecognizer) {
        guard let nav, let view = g.view else { return }
        switch g.state {
        case .began, .changed:
            guard nav.transitionCoordinator?.isInteractive == true || g.state == .began else { return }
            if !tracking { Perf.stamp("pop: swipe began"); depthAtBegin = nav.viewControllers.count }
            tracking = true
            let fraction = max(0, min(1, g.translation(in: view).x / max(1, view.bounds.width)))
            Self.onProgress?(fraction, false, 0)
        case .ended, .cancelled, .failed:
            guard tracking else { return }
            tracking = false
            Perf.stamp("pop: swipe released")
            if let c = nav.transitionCoordinator {
                let duration = c.transitionDuration
                let remaining = { (ctx: UIViewControllerTransitionCoordinatorContext) in max(0.15, duration * (1 - Double(ctx.percentComplete))) }
                if c.isInteractive {
                    c.notifyWhenInteractionChanges { ctx in
                        Perf.stamp("pop: interaction ended cancelled=\(ctx.isCancelled) at \(ctx.percentComplete)")
                        Self.onProgress?(ctx.isCancelled ? 0 : 1, true, remaining(ctx))
                    }
                } else {
                    // The system's own handler ran first and has already decided the end.
                    Perf.stamp("pop: swipe end decided cancelled=\(c.isCancelled) at \(c.percentComplete)")
                    Self.onProgress?(c.isCancelled ? 0 : 1, true, remaining(c))
                }
                c.animate(alongsideTransition: nil) { ctx in Perf.stamp("pop: transition completed cancelled=\(ctx.isCancelled)") }
            } else {
                // No transition left: a flick that has already popped, or a pan that never did.
                let popped = nav.viewControllers.count < depthAtBegin
                Perf.stamp("pop: swipe ended with no transition, popped=\(popped)")
                Self.onProgress?(popped ? 1 : 0, true, 0.2)
            }
        default: break
        }
    }

    static func install(on nav: UINavigationController) {
        guard let edge = nav.interactivePopGestureRecognizer else { return }
        edge.isEnabled = true
        if let existing = objc_getAssociatedObject(nav, &key) as? FullScreenPop {
            edge.removeTarget(existing, action: #selector(track(_:))); edge.addTarget(existing, action: #selector(track(_:)))
            edge.delegate = existing
            if existing.pan == nil || existing.pan?.view == nil { existing.addPan(edge: edge) }
            return
        }
        let d = FullScreenPop()
        d.nav = nav
        objc_setAssociatedObject(nav, &key, d, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        edge.delegate = d
        edge.addTarget(d, action: #selector(track(_:)))
        d.addPan(edge: edge)
    }

    private func addPan(edge: UIGestureRecognizer) {
        guard let nav, let targets = edge.value(forKey: "targets") as? NSArray, targets.count > 0 else { return }
        // Never two on one view (a stack re-created around the same controller, say).
        nav.view.gestureRecognizers?.filter { $0.name == "vory.fullScreenPop" }.forEach { nav.view.removeGestureRecognizer($0) }
        let pan = UIPanGestureRecognizer()
        pan.name = "vory.fullScreenPop"
        pan.setValue(targets, forKey: "targets")
        pan.addTarget(self, action: #selector(track(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        nav.view.addGestureRecognizer(pan)
        self.pan = pan
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let nav, nav.viewControllers.count > 1 else { return false }
        // A page whose own Cancel is the way back (a gateway form) is not swiped away, by the
        // edge or anywhere: the swipe dropped its edits unasked.
        if !NoSwipeBackMarker.off, let top = nav.topViewController, NoSwipeBackMarker.marks(top) { return false }
        guard let pan = g as? UIPanGestureRecognizer, g === self.pan else { return true }
        // A row of a list keeps its own swipe (the Board's Done and Unblock are a leading swipe,
        // which this pan ate on a Board pushed from Settings); the edge gesture still goes back there.
        if let hit = pan.view?.hitTest(pan.location(in: pan.view), with: nil), Self.isInListRow(hit) { return false }
        // Only a clear rightward, mostly horizontal drag; vertical scrolling and the leftward
        // time-reveal drag in the thread are left alone.
        let v = pan.velocity(in: pan.view)
        return v.x > 250 && abs(v.x) > abs(v.y) * 1.8
    }

    private static func isInListRow(_ view: UIView) -> Bool {
        var v: UIView? = view
        while let x = v {
            if x is UICollectionViewListCell || x is UITableViewCell { return true }
            v = x.superview
        }
        return false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
}
#endif

/// Unsent composer text, per session, so leaving a chat and coming back does not lose it.
/// What a chat's views had when they went away and get back when they return: the composer's
/// keyboard focus and the thread's distance from its end. A layout switch (the open Duo turned
/// upright or back: one column to two) rebuilds the chat's views; the open chat is in
/// `AppModel.chatPath`, the draft in `ComposerDrafts`, and these are the rest of what the
/// person had under their hands, with the message picked to answer and the words typed to a group, which has no draft of
/// its own. In memory only, for the app's run.
@MainActor enum ChatViewMemory {
    static func key(for chat: ChatSession) -> String { chat.storedID ?? chat.runtimeID }
    private(set) static var focused: Set<String> = []
    private(set) static var distanceFromEnd: [String: CGFloat] = [:]
    static func setFocused(_ on: Bool, for chat: ChatSession) { if on { focused.insert(key(for: chat)) } else { focused.remove(key(for: chat)) } }
    static func setDistanceFromEnd(_ d: CGFloat?, for chat: ChatSession) { distanceFromEnd[key(for: chat)] = d }

    private static var quotes: [String: String] = [:]
    static func quote(for chat: ChatSession) -> String { quotes[key(for: chat)] ?? "" }
    static func setQuote(_ q: String, for chat: ChatSession) { quotes[key(for: chat)] = q.isEmpty ? nil : q }

    private static var groupWords: [String: String] = [:]
    /// A group's id is its gateway's own.
    private static func key(for room: Room, on runtime: GatewayRuntime?) -> String { "\(runtime?.connection.id.uuidString ?? "")/\(room.roomId)" }
    static func words(for room: Room, on runtime: GatewayRuntime?) -> String { groupWords[key(for: room, on: runtime)] ?? "" }
    static func setWords(_ t: String, for room: Room, on runtime: GatewayRuntime?) { groupWords[key(for: room, on: runtime)] = t.isEmpty ? nil : t }

    /// Where somebody read further up in a group: the message in the middle, and the group's last one then. None at its end.
    struct GroupPlace: Equatable { let message: String, last: String }
    private static var groupPlaces: [String: GroupPlace] = [:]
    static func place(in room: Room, on runtime: GatewayRuntime?) -> GroupPlace? { groupPlaces[key(for: room, on: runtime)] }
    static func setPlace(_ p: GroupPlace?, in room: Room, on runtime: GatewayRuntime?) { groupPlaces[key(for: room, on: runtime)] = p }

    /// A group's first message that didn't go, and why, until a page of the group takes it.
    struct CameBack { let words: String, why: String }
    private static var groupsCameBack: [String: CameBack] = [:]
    static func setCameBack(_ b: CameBack, for room: Room, on runtime: GatewayRuntime?) {
        let k = key(for: room, on: runtime)
        groupsCameBack[k] = groupsCameBack[k].map { CameBack(words: $0.words + "\n" + b.words, why: b.why) } ?? b
    }
    /// Once, with its words in front of what's `typed` by now, and kept as the group's words at once: a page that goes right
    /// after it says nothing of its field any more.
    static func takeCameBack(for room: Room, on runtime: GatewayRuntime?, typed: String) -> CameBack? {
        guard let back = groupsCameBack.removeValue(forKey: key(for: room, on: runtime)) else { return nil }
        let words = typed.isEmpty ? back.words : back.words + "\n" + typed
        setWords(words, for: room, on: runtime)
        return CameBack(words: words, why: back.why)
    }

    /// What was written goes with the demo, and with a reset.
    static func forgetWords() { quotes = [:]; groupWords = [:]; groupsCameBack = [:]; groupPlaces = [:] }
    /// A gateway that's removed takes along what was typed in its groups, and the places in them.
    static func forgetGroups(of connection: UUID) {
        for k in Set(groupWords.keys).union(groupsCameBack.keys).union(groupPlaces.keys) where k.hasPrefix(connection.uuidString) { (groupWords[k], groupsCameBack[k], groupPlaces[k]) = (nil, nil, nil) }
    }
}

@MainActor
enum ComposerDrafts {
    private static func key(for chat: ChatSession) -> String { "composerDraft." + (chat.storedID ?? chat.runtimeID) }
    /// The demo's drafts (#392), in memory for its run only.
    private static var demo: [String: String] = [:]
    /// The demo that ended last: words that come back to one of its chats after that aren't kept (#924).
    private static weak var over: GatewayRuntime?
    static func forgetDemo(_ runtime: GatewayRuntime?) { demo = [:]; over = runtime }

    static func load(for chat: ChatSession) -> String? {
        if chat.runtime.isEphemeral { return demo[key(for: chat)] }
        let t = UserDefaults.standard.string(forKey: key(for: chat)) ?? ""
        return t.isEmpty ? nil : t
    }

    /// Words that didn't go, for a chat that may not be open: in front of the draft that's there (#924). A Bot Chat's own draft, also
    /// when it's under an id it had before.
    static func putBack(_ words: UnsentWords, for storedID: String, on runtime: GatewayRuntime) {
        guard runtime !== over else { return }
        let k = "composerDraft." + runtime.pageID(of: storedID)
        let draft = runtime.isEphemeral ? demo[k] : UserDefaults.standard.string(forKey: k)
        let text = words.back(into: draft ?? "", quote: "").message
        guard !text.isEmpty else { return }
        if runtime.isEphemeral { demo[k] = text } else { UserDefaults.standard.set(text, forKey: k) }
    }

    /// Words that still waited for their chat when the app ended last (#988): in front of its draft, once. Asked for every chat
    /// before this run holds any itself.
    static func takeHeld(for chat: String? = nil) {
        for held in HeldWords.all.reversed() where chat == nil || held["chat"] == chat {
            guard let id = held["id"], let chat = held["chat"], let words = held["words"] else { continue }
            let k = "composerDraft." + chat
            UserDefaults.standard.set(UnsentWords(words).back(into: UserDefaults.standard.string(forKey: k) ?? "", quote: "").words, forKey: k)
            HeldWords.drop(id)
        }
    }

    static func save(_ text: String, for chat: ChatSession) {
        guard chat.runtime !== over else { return }
        if chat.runtime.isEphemeral { demo[key(for: chat)] = text.isEmpty ? nil : text; return }
        // Only a write that changes something: every defaults write re-runs the views that read
        // defaults (the chat list's filters), and an empty draft was written on every Back.
        let k = key(for: chat)
        let stored = UserDefaults.standard.string(forKey: k)
        if text.isEmpty { if stored != nil { UserDefaults.standard.removeObject(forKey: k) } }
        else if stored != text { UserDefaults.standard.set(text, forKey: k) }
    }

    private static var lastNumber = 0
    /// For words that are sent now (`UnsentWords.sent`).
    static func nextNumber() -> Int { lastNumber += 1; return lastNumber }
    /// What came back to a chat's draft, what was written there, and how the draft read then. Good as long as it still reads so.
    private static var cameBack: [String: (all: [UnsentWords], written: String, draft: String)] = [:]

    /// One of several that may come back: they stand in the order they were sent, whoever hears first that it didn't go (#988).
    static func putBack(_ words: UnsentWords, inOrderFor chat: ChatSession) {
        let k = key(for: chat), draft = load(for: chat) ?? ""
        let last = cameBack[k].flatMap { $0.draft == draft ? $0 : nil }
        var all = last?.all ?? []
        let written = last?.written ?? draft
        all.insert(words, at: all.firstIndex { $0.sent > words.sent } ?? all.endIndex)
        save(written, for: chat)
        for one in all.reversed() { putBack(one, for: chat.storedID, on: chat.runtime) }
        let now = load(for: chat) ?? ""
        // Unchanged: they went to another page's draft, and aren't put there twice.
        cameBack[k] = now == written ? nil : (all, written, now)
    }

    /// Words that another chat of the same bot sent before it was left (`GatewayRuntime.wordsCameBack`): they go into the reply bar here, or the draft
    /// if no page is up, and the banner says why.
    static func comeBack(_ message: String, in chat: ChatSession, _ line: String) {
        chat.putBack(UnsentWords(message))
        chat.banner = line
    }
}

extension ChatSession {
    /// A message from the reply bar, which has let go of `words`. What a command gives back goes into the bar; so do the words
    /// when the chat isn't attached, and the banner says why (#924). False when something went back.
    @discardableResult
    func sendFromBar(_ words: UnsentWords) async -> Bool {
        // Before the first wait: whichever of several hears first that it didn't go, they come back in this order (#988).
        var words = words
        words.sent = ComposerDrafts.nextNumber()
        switch await send(words.message, takingFiles: true) {
        case nil: return true
        case .prefill(let given)?: putBack(UnsentWords(given))
        case .notSent(let why)?:
            putBack(words)
            banner = Self.notSentLine(why)
        }
        return false
    }

    /// Back into the reply bar. The chat's draft has the words at once, so that they're there whatever becomes of the app; a
    /// page that shows the chat takes them into what's in its bar.
    func putBack(_ words: UnsentWords) {
        var words = words
        if words.sent == 0 { words.sent = ComposerDrafts.nextNumber() }
        ComposerDrafts.putBack(words, inOrderFor: self)
        if isOnScreen { unsent.insert(words, at: unsent.firstIndex { $0.sent > words.sent } ?? unsent.endIndex) }
    }

    /// The reply bar once it has the words that wait for it; they wait no longer. A page that comes up with an empty bar takes
    /// the draft in their place: it has them in front of all that was written there. On a page that's up, the bar is empty after
    /// a failed Send too, and the words come back with the message they answer.
    func takeUnsent(into text: String, quote: String, comingUp: Bool) -> UnsentWords {
        let waiting = unsent
        unsent = []
        if comingUp, text.isEmpty, let draft = ComposerDrafts.load(for: self) { return UnsentWords(draft, quote: quote) }
        let bar = UnsentWords.back(waiting, into: text, quote: quote)
        // The draft had them in front of what was saved last; and a page on its way out doesn't see its text change.
        ComposerDrafts.save(bar.words, for: self)
        return bar
    }
}
