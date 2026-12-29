import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI
import VoryCore
#if os(iOS)
import UIKit
#endif

/// Pure, platform-independent rules for the iPhone Duo's stock navigation bars and `TabView`
/// in every pose. Compiled on both iOS and macOS so unit tests share it cleanly.
enum DuoPoseRules {
    /// Whether this window belongs to an iPhone Duo in any pose:
    /// - Closed (`466×678`) and open on its side / book (`951×669`): `barsVertical` or `statusStrip`.
    /// - Open upright / laptop (`669×951`): `hasFold`, `statusInCorner`, or `remembered` from an earlier Duo pose.
    /// Every non-Duo iPhone (`402×874`, `375×667`) and iPad (`820×1180`) has all five false.
    nonisolated static func isDuo(
        barsVertical: Bool,
        statusStrip: Bool,
        hasFold: Bool,
        statusInCorner: Bool,
        remembered: Bool
    ) -> Bool {
        barsVertical || statusStrip || hasFold || statusInCorner || remembered
    }

    /// A window shape key (size + top/trailing safe insets), matching `HomeLaunchFold`.
    nonisolated static func shapeKey(size: CGSize, safeTop: CGFloat, safeTrailing: CGFloat) -> String {
        String(format: "%.0fx%.0f t%.0f r%.0f", size.width, size.height, safeTop, safeTrailing)
    }

    /// Canonical top-to-bottom order of navigation items in the Duo's vertical side strip
    /// above Apple's stock `TabView` at the foot.
    nonisolated static let verticalStripOrder: [String] = [
        "chats.search",
        "chats.profile",
        "chats.new",
    ]
}

/// Shared stock styling rules for the Duo's vertical strip toolbar items.
/// Search, Compose, and Chat options (`chat.more`) use `.primary` (black in light mode, white in
/// dark mode) instead of the app accent tint; stock Back uses UIKit's label color and Filter keeps
/// its stock look.
enum DuoStripStyle {
    nonisolated static let actionTint: Color = .primary

    nonisolated static func usesPrimaryTint(for id: String) -> Bool {
        id == "chats.search" || id == "chats.new" || id == "chat.more"
    }
}

/// Stable `ToolbarItem(id:)` identifiers shared across Duo root pages and open chats so UIKit's
/// `UIBarButtonItem.identifier` transition matcher morphs items symmetrically on both push and pop
/// (including interactive swipe back).
enum DuoStripItemID {
    nonisolated static let search = "duo.strip.search"
    nonisolated static let leading = "duo.strip.leading"
    nonisolated static let context = "duo.strip.context"
    nonisolated static let trailing = "duo.strip.trailing"
    nonisolated static let chatsFilter = "duo.chats.filter"
    nonisolated static let addTask = "duo.tasks.add"
}

/// Pure presentation model for the Duo's stock Compose toolbar button and its Tap Default setting.
enum DuoComposeMenuModel {
    struct State: Equatable, Sendable {
        var tapAction: ComposeAction
        var skipMenu: Bool
        var symbol: String
        var accessibilityLabel: String
        var accessibilityHint: String
        /// With the standalone mic button removed on the Duo, Voice mode stays reachable from Compose
        /// whenever the press-and-hold menu is enabled or Voice mode is selected as the tap default.
        var voiceModeReachableFromCompose: Bool
    }

    nonisolated static func state(tapRaw: String?, skipMenu: Bool, botName: String) -> State {
        let tap = ComposeAction.duoTap(tapRaw)
        let symbol = tap == .voice ? "waveform.badge.mic" : "square.and.pencil"
        let hint = skipMenu
            ? "Tap to \(tap.spoken)"
            : "Tap to \(tap.spoken); press and hold for options"
        return State(
            tapAction: tap,
            skipMenu: skipMenu,
            symbol: symbol,
            accessibilityLabel: "New Chat",
            accessibilityHint: hint,
            voiceModeReachableFromCompose: !skipMenu || tap == .voice
        )
    }

    /// Reads whether Settings › Appearance › New Chat button › Compose menu is turned on.
    nonisolated static func isMenuEnabled(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: ComposeAction.duoSkipMenuKey)
    }

    /// Writes the Settings › Appearance › New Chat button › Compose menu row (`true` turns the menu back on
    /// after `Skip menu (tap only)` turned it off).
    nonisolated static func setMenuEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(!enabled, forKey: ComposeAction.duoSkipMenuKey)
    }

    /// Reads both the stored Tap Default and Compose menu setting from `defaults`.
    nonisolated static func state(defaults: UserDefaults = .standard, botName: String) -> State {
        state(
            tapRaw: defaults.string(forKey: ComposeAction.tapKey),
            skipMenu: !isMenuEnabled(defaults: defaults),
            botName: botName
        )
    }
}

/// What happens after the first message (or voice mode) is started from the stock New Message
/// compose sheet: close the sheet, wait for dismissal to finish, and push the new chat onto the
/// current tab's own navigation stack without switching tabs.
enum ComposeSheetCompletion: Equatable, Sendable {
    case closeAndPushOnCurrentTab
}

enum DuoComposeSheetBehavior {
    nonisolated static let afterFirstMessage: ComposeSheetCompletion = .closeAndPushOnCurrentTab
}

/// Request identifying an active stock New Message sheet presented over the current tab
/// without ever changing `AppModel.selectedTab`.
struct DuoComposeSheetRequest: Identifiable, Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case quick
        case voice
        case options
    }
    let id: UUID
    let mode: Mode
    let initialProfile: String?
    /// The bot whose projects the sheet offers until one is picked in it (`AppModel.newChatBot`).
    let listBot: String?
    let sourceTab: AppModel.AppTab

    nonisolated init(
        id: UUID = UUID(),
        mode: Mode,
        initialProfile: String? = nil,
        listBot: String? = nil,
        sourceTab: AppModel.AppTab = .chats
    ) {
        self.id = id
        self.mode = mode
        self.initialProfile = initialProfile
        self.listBot = listBot
        self.sourceTab = sourceTab
    }
}

/// Observable Duo-only state shared across root views without adding iOS-only stored fields to `AppModel`.
@MainActor @Observable final class DuoState {
    static let shared = DuoState()
    /// Thread-safe mirror of `shared.isDuo` for nonisolated callers such as `SettingsPage.path`.
    nonisolated private static let isDuoFlag = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isDuoCurrent: Bool { isDuoFlag.withLock { $0 } }

    /// True once this device is recognized as an iPhone Duo (seeded from `DuoDeviceMemory` on cold launch
    /// and latched across all poses so stock `TabView` and its vertical strip mount from frame 0 without
    /// flipping after first layout). Always false on non-Duo iPhones, iPads and macOS.
    var isDuo: Bool {
        didSet {
            let now = isDuo
            Self.isDuoFlag.withLock { $0 = now }
        }
    }

    init() {
        #if os(iOS)
        let remembered = DuoDeviceMemory.shared.isRemembered
        #else
        let remembered = false
        #endif
        self.isDuo = remembered
        Self.isDuoFlag.withLock { $0 = remembered }
    }
    /// Raised when the user taps Search in the Duo vertical strip on a tab with its own search bar (Bots, Settings).
    struct TabSearchRequest: Equatable {
        let tab: AppModel.AppTab
        let id = UUID()
    }
    var tabSearchRequest: TabSearchRequest?
    /// Active stock New Message sheet presented over whichever tab is currently selected (never switches tabs).
    var composeSheet: DuoComposeSheetRequest?
    /// A started chat or group chat waiting to push onto the originating tab's navigation stack.
    enum ComposedDestination: Hashable {
        case chat(ChatRoute)
        case group(RoomRoute)
    }
    /// Concrete push route wrappers for the non-Chats tabs' `NavigationStack` destinations so each
    /// `.navigationDestination(for:)` builds `ConversationView` / `RoomView` directly without a
    /// `switch` (`_ConditionalContent`) wrapper or colliding with tab-local `ChatRoute` destinations.
    struct ComposedChatRoute: Hashable {
        let route: ChatRoute
    }
    struct ComposedRoomRoute: Hashable {
        let route: RoomRoute
    }
    struct PendingComposePush: Equatable {
        let tab: AppModel.AppTab
        let destination: ComposedDestination
    }
    /// Staged by `NewChatSheet` on send / voice start and consumed in `.sheet(onDismiss:)` after the
    /// sheet's dismissal transition finishes so modal dismissal and navigation push never overlap.
    var pendingComposePush: PendingComposePush?
    /// Active composed chat/group pushed onto each non-Chats tab's own `NavigationStack`.
    var composedPushByTab: [AppModel.AppTab: ComposedDestination] = [:]
    #if os(iOS)
    /// Stable identity token held in `@State` by each mounted page on a non-Chats tab.
    final class SheetChatPageToken {
        /// Unique identifier for this mounted page instance.
        let id = UUID()
    }
    /// Weak reference to a mounted page token, paired with whether it marks the tab's first page.
    struct WeakPageToken {
        /// Weak reference to the page's token so deallocated pages drop out on their own.
        weak var token: SheetChatPageToken?
        /// True when this token belongs to the tab's first page (`DuoRootToolbar`).
        var first = false
    }
    /// Weak owner of the active sheet chat on each non-Chats tab; nil means first-page fallback.
    var sheetChatOwnerByTab: [AppModel.AppTab: WeakPageToken] = [:]
    /// Live pages currently visible on each non-Chats tab, ordered oldest to frontmost.
    @ObservationIgnored private var sheetChatPages: [AppModel.AppTab: [WeakPageToken]] = [:]
    /// Identifier of the first-page token live when the active sheet chat opened, or nil if opened deeper.
    @ObservationIgnored private var sheetChatOwnerFirstTokenByTab: [AppModel.AppTab: UUID] = [:]

    /// Records `token` as the frontmost visible page on `tab`, clearing any stale sheet chat on a different first page.
    func sheetChatPageAppeared(_ token: SheetChatPageToken, on tab: AppModel.AppTab, first: Bool = false) {
        if first, sheetChatOwnerByTab[tab] != nil, sheetChatOwnerFirstTokenByTab[tab] != token.id {
            clearSheetChat(on: tab)
        }
        sheetChatPages[tab] = (sheetChatPages[tab] ?? []).filter { $0.token != nil && $0.token !== token }
            + [WeakPageToken(token: token, first: first)]
    }

    /// Removes `token` and any deallocated tokens from `tab`'s visible page list.
    func sheetChatPageDisappeared(_ token: SheetChatPageToken, on tab: AppModel.AppTab) {
        sheetChatPages[tab] = (sheetChatPages[tab] ?? []).filter { $0.token != nil && $0.token !== token }
    }

    /// Opens a chat or group started from the New Message sheet on `tab`, latching the frontmost live page when no live sheet chat is open.
    func openSheetChat(_ destination: ComposedDestination, on tab: AppModel.AppTab) {
        if !hasActiveSheetChat(on: tab) {
            let live = (sheetChatPages[tab] ?? []).filter { $0.token != nil }
            sheetChatPages[tab] = live
            sheetChatOwnerByTab[tab] = live.last.map { WeakPageToken(token: $0.token) }
            sheetChatOwnerFirstTokenByTab[tab] = live.last(where: { $0.first })?.token?.id
        }
        composedPushByTab[tab] = destination
    }

    /// Clears the active sheet chat slot and its owner tracking on `tab`.
    func clearSheetChat(on tab: AppModel.AppTab) {
        composedPushByTab[tab] = nil
        sheetChatOwnerByTab[tab] = nil
        sheetChatOwnerFirstTokenByTab[tab] = nil
    }
    #endif

    /// Whether `tab` holds an active sheet chat whose owner is still alive, or that falls back to the first page.
    func hasActiveSheetChat(on tab: AppModel.AppTab) -> Bool {
        guard composedPushByTab[tab] != nil else { return false }
        #if os(iOS)
        return sheetChatOwnerByTab[tab].map { $0.token != nil } ?? true
        #else
        return true
        #endif
    }
    /// Per-tab `NavigationPath` container so mutating one tab's path never invalidates other tabs.
    @MainActor @Observable final class TabPathBox {
        var path = NavigationPath() {
            didSet { ChatStarts.shared.path(of: self, is: path); if path.isEmpty { first = nil }; if path.count < newAt ?? 0 { newAt = nil } }
        }
        /// The entry of Bots' list whose page the path begins with, the gateway it's on and which of its pages that is.
        var first: (row: String, gateway: UUID, page: AnyHashable)?
        /// Where the first new chat stands in the path.
        var newAt: Int?
        /// How often an entry was tapped.
        var taps = 0
        /// The row that's marked in the list of `gateway`: another one can have a bot of the same name. A new chat is nobody's.
        func marked(on gateway: UUID) -> String? { newAt == nil && first?.gateway == gateway ? first?.row : nil }
        /// The bot whose pages the path holds, on Bots.
        var bot: BotOnGateway?
    }
    @ObservationIgnored private var tabPathBoxes: [AppModel.AppTab: TabPathBox] = [:]
    @ObservationIgnored private var tabComposedDepth: [AppModel.AppTab: Int] = [:]

    func pathBox(for tab: AppModel.AppTab) -> TabPathBox {
        if let existing = tabPathBoxes[tab] { return existing }
        let box = TabPathBox()
        tabPathBoxes[tab] = box
        return box
    }

    func pathBinding(for tab: AppModel.AppTab) -> Binding<NavigationPath> {
        let box = pathBox(for: tab)
        return Binding(
            get: { box.path },
            set: { newValue in
                box.path = newValue
                if let depth = self.tabComposedDepth[tab], newValue.count < depth {
                    self.tabComposedDepth.removeValue(forKey: tab)
                    self.composedPushByTab.removeValue(forKey: tab)
                }
            }
        )
    }

    func appendComposed(_ destination: ComposedDestination, on tab: AppModel.AppTab) {
        let box = pathBox(for: tab)
        Self.append(destination, to: &box.path)
        (tabComposedDepth[tab], box.newAt) = (box.path.count, box.newAt ?? box.path.count)
    }

    static func append(_ destination: ComposedDestination, to path: inout NavigationPath) {
        switch destination {
        case .chat(let route): path.append(ComposedChatRoute(route: route))
        case .group(let route): path.append(ComposedRoomRoute(route: route))
        }
    }

    func isAtRoot(tab: AppModel.AppTab) -> Bool {
        pathBox(for: tab).path.isEmpty
    }
}

extension AppModel {
    /// Whether this device runs Apple's stock Duo tab bar and navigation bars (`DuoState.shared.isDuo`).
    var isDuo: Bool { DuoState.shared.isDuo }

    private var activeComposeBot: String? {
        let candidate = newChatBot ?? listChipProfile
        guard let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }

    /// Presents the stock New Message sheet directly over the current tab without changing `selectedTab`.
    func presentComposeSheet(mode: DuoComposeSheetRequest.Mode, initialProfile: String? = nil) {
        DuoState.shared.pendingComposePush = nil
        DuoState.shared.composeSheet = DuoComposeSheetRequest(
            mode: mode,
            initialProfile: initialProfile,
            listBot: newChatBot,
            sourceTab: selectedTab
        )
    }

    /// Opens the stock New Message sheet pre-addressed to `profile`, else to the active bot, over the current tab (never
    /// switches tabs).
    func duoStartNewChat(_ profile: String? = nil) {
        presentComposeSheet(mode: .quick, initialProfile: profile ?? activeComposeBot)
    }

    /// Opens the full New Message compose sheet (bots, project, first message, files) over the current tab, addressed to
    /// `profile`, else to the bot whose page is in front, if any.
    func duoStartNewChatSheet(_ profile: String? = nil) {
        presentComposeSheet(mode: .options, initialProfile: profile ?? botInFront)
    }

    #if os(iOS)
    /// The same from a button on `page`, a pushed page off the Duo: the chat goes over that page, whichever one the tab noted
    /// last.
    func duoStartNewChatSheet(_ profile: String?, over page: DuoState.SheetChatPageToken?) {
        if let page { DuoState.shared.sheetChatPageAppeared(page, on: selectedTab) }
        duoStartNewChatSheet(profile)
    }
    #endif

    /// Opens the stock New Message sheet in voice mode over the current tab (never switches tabs).
    func duoStartVoiceChat(_ profile: String? = nil) {
        let target = profile ?? activeComposeBot
        presentComposeSheet(mode: .voice, initialProfile: target)
    }

    /// Non-Duo `VoryTabBar` quick-compose action: keeps non-Duo iPhones' quick-chat circle behavior unchanged.
    /// `profile`: the bot whose page asked, so the chat goes over that page.
    func nonDuoStartNewChat(_ profile: String? = nil) {
        // Before the tab changes: from Home it's the bot Home shows, not the chat list's.
        let bot = profile ?? newChatBot
        if (profile ?? botInFront) == nil { duoLeaveForChats() }
        newChatRequest = NewChatRequest(profile: bot)
    }

    /// Non-Duo `VoryTabBar` standalone mic-circle action: keeps non-Duo iPhones' voice circle behavior unchanged.
    func nonDuoStartVoiceChat(_ profile: String? = nil) {
        let bot = profile ?? newChatBot
        duoLeaveForChats()
        voiceChatRequest = VoiceChatRequest(profile: bot)
    }

    /// Stages the chat or group chat started from the New Message sheet so it pushes onto `tab`'s
    /// own navigation stack once the sheet finishes dismissing (never changing `selectedTab`).
    func stageComposedStart(_ start: NewChatSheet.Start, on tab: AppModel.AppTab) {
        let destination: DuoState.ComposedDestination
        switch start {
        case .chat(let profile, let text, let attachments, let cwd, let voice, let initialModel, let initialReasoning):
            destination = .chat(ChatRoute(
                storedID: nil,
                title: nil,
                profile: profile,
                initialText: text,
                initialAttachments: attachments,
                cwd: cwd,
                token: UUID(),
                startVoice: voice,
                initialModel: initialModel,
                initialReasoning: initialReasoning
            ))
        case .group(let room, let text):
            destination = .group(RoomRoute(room: room, initialText: text))
        }
        DuoState.shared.pendingComposePush = DuoState.PendingComposePush(tab: tab, destination: destination)
    }

    /// Runs after the New Message sheet finishes dismissing: pushes the staged chat or group onto
    /// the originating tab's own navigation stack without changing `selectedTab`. On Chats, pushes
    /// onto `chatPath` (or selects into the detail column of the split view); on every other tab, pushes
    /// onto that tab's stack via `DuoState.shared.composedPushByTab`.
    func consumePendingComposePush() {
        guard let pending = DuoState.shared.pendingComposePush else { return }
        DuoState.shared.pendingComposePush = nil
        frontChanges += 1
        if pending.tab == .chats {
            switch pending.destination {
            case .chat(let route):
                if chatsSplit {
                    ChatNavigation.select(route, in: &chatPath)
                    chatSelectionID = ChatNavigation.selectionID(of: route)
                    chatsRowChosen &+= 1
                } else {
                    ChatNavigation.push(route, onto: &chatPath)
                }
            case .group(let route):
                if chatsSplit {
                    ChatNavigation.select(route, in: &chatPath)
                    chatSelectionID = ChatNavigation.selectionID(of: route)
                    chatsRowChosen &+= 1
                } else {
                    ChatNavigation.push(route, onto: &chatPath)
                }
                NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
            }
        } else {
            #if os(iOS)
            if isDuo {
                DuoState.shared.composedPushByTab[pending.tab] = pending.destination
                DuoState.shared.appendComposed(pending.destination, on: pending.tab)
            } else {
                DuoState.shared.openSheetChat(pending.destination, on: pending.tab)
            }
            #else
            DuoState.shared.composedPushByTab[pending.tab] = pending.destination
            #endif
            if case .group = pending.destination {
                NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
            }
        }
    }

    /// Triggers search from the Duo vertical strip's Search button:
    /// - On Bots or Settings: activates that tab's own native `.searchable` bar.
    /// - On Chats, Home, or any other tab: switches to Chats (if needed) and focuses Chats' native search bar.
    func duoTriggerSearch(from tab: AppModel.AppTab) {
        switch tab {
        case .bots, .settings:
            DuoState.shared.tabSearchRequest = DuoState.TabSearchRequest(tab: tab)
        case .chats:
            focusSearchRequest = UUID()
        default:
            composeReturnTab = nil
            selectedTab = .chats
            focusSearchRequest = UUID()
        }
    }

    private func duoLeaveForChats() {
        composeReturnTab = selectedTab == .chats ? nil : selectedTab
        selectedTab = .chats
    }
}

/// Wraps a non-Chats tab's root stack. `/new` and New Chat on a bot's page go on the stack's path (`TabChatPushes`),
/// pushing via stock `.navigationDestination(for:)`, matching Chats' stack push/pop lifecycle; the New Message sheet uses
/// the path on iPhone Duo (`model.isDuo`), `.sheetChatDestination` on iOS off the Duo, and `DuoRootToolbar` on macOS.
/// On iPhone Duo (`model.isDuo`) the path is `DuoState.shared.pathBinding(for: tab)`; everywhere else (other iPhones,
/// iPad, macOS) the stack has its own, or the page's.
struct DuoTabNavigationStack<Content: View>: View {
    @Environment(AppModel.self) private var model
    var tab: AppModel.AppTab
    /// The path of a page that pushes on it itself (Bots), everywhere but on the Duo.
    var path: Binding<NavigationPath>? = nil
    /// The tab had two columns before this stack (Bots, `FoldedStack`).
    var folded = false
    @ViewBuilder var content: () -> Content
    @State private var ownPath = NavigationPath()

    var body: some View {
        #if os(iOS)
        if model.isDuo {
            FoldedStack(path: DuoState.shared.pathBinding(for: tab), tab: tab, folded: folded) {
                content()
                    // A bot's page, over a card on the Bots tab or over its Bot Chat in any tab. Chats has it on its own stacks.
                    .navigationDestination(for: BotsView.BotRoute.self) { r in BotDetailView(profile: r.bot, runtime: r.gateway.runtime).pushedPage() }
                    .navigationDestination(for: DuoState.ComposedChatRoute.self) { composed in
                        ConversationView(route: composed.route).leaves(withBot: composed.route.profile)
                    }
                    .navigationDestination(for: DuoState.ComposedRoomRoute.self) { composed in
                        RoomView(room: composed.route.room, initialText: composed.route.initialText)
                    }
            }
            .modifier(TabChatPushes(tab: tab, path: DuoState.shared.pathBinding(for: tab)))
        } else {
            ownStack
        }
        #else
        ownStack
        #endif
    }

    private var ownStack: some View {
        NavigationStack(path: path ?? $ownPath) {
            content()
                .navigationDestination(for: BotsView.BotRoute.self) { r in BotDetailView(profile: r.bot, runtime: r.gateway.runtime).pushedPage() }
                .navigationDestination(for: DuoState.ComposedChatRoute.self) { composed in
                    ConversationView(route: composed.route).leaves(withBot: composed.route.profile).pushedPage()
                }
                .navigationDestination(for: DuoState.ComposedRoomRoute.self) { composed in
                    RoomView(room: composed.route.room, initialText: composed.route.initialText).pushedPage()
                }
        }
        .modifier(TabChatPushes(tab: tab, path: path ?? $ownPath))
    }
}

/// Puts `/new` and New Chat on a bot's page on `tab`'s stack, over the page in front, so Back leads to that page (#938).
/// When `/new` is typed in a chat that came from the New Message sheet off the Duo, it takes that chat's place on that tab
/// (`composedPushByTab[tab]`), so Back leads to the page before. A modifier of its own, so a request runs this and not the
/// tab's page.
struct TabChatPushes: ViewModifier {
    @Environment(AppModel.self) private var model
    var tab: AppModel.AppTab
    @Binding var path: NavigationPath

    func body(content: Content) -> some View {
        content
            // `/new` in a chat on this tab, and New Chat on a bot's page. The page is there before either can ask.
            .onChange(of: model.newChatRequest?.id) { _, _ in
                guard let r = model.takeNewChatRequest(on: tab) else { return }
                let route = ChatRoute(storedID: nil, title: nil, profile: r.profile, token: UUID())
                if !model.isDuo, DuoState.shared.hasActiveSheetChat(on: tab),
                   let active = DuoState.shared.composedPushByTab[tab], case .chat = active {
                    DuoState.shared.composedPushByTab[tab] = .chat(route)
                } else {
                    DuoState.append(.chat(route), to: &path)
                    DuoState.shared.pathBox(for: tab).newAt = DuoState.shared.pathBox(for: tab).newAt ?? path.count
                }
            }
    }
}

/// Pauses root-page bot animations (`\.botsLive`) on iPhone Duo while a destination is pushed
/// over `tab`'s root stack, without affecting pushed destinations or invalidating the outer
/// `NavigationStack` / toolbar modifiers. No-op on non-Duo iPhones, iPad, and macOS.
struct DuoRootLiveScope: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.botsLive) private var tabLive
    var tab: AppModel.AppTab

    func body(content: Content) -> some View {
        #if os(iOS)
        let rootLive = tabLive && (!model.isDuo || DuoState.shared.isAtRoot(tab: tab) || (tab == .bots && model.chatsSplit))
        #else
        let rootLive = tabLive
        #endif
        content
            .environment(\.botsLive, rootLive)
    }
}

extension ToolbarContent {
    /// Keeps a stock toolbar item in the horizontal top bar on iOS 27.1+ Duo poses (never moved into the
    /// vertical side strip). No-op on non-Duo devices, older iOS, and macOS.
    @ToolbarContentBuilder
    func duoAxisHorizontalOnly(_ active: Bool) -> some ToolbarContent {
        #if os(iOS)
        if #available(iOS 27.1, *), active {
            self.axisBehavior(.horizontalOnly)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Prefers placing a stock toolbar item in the vertical side strip on iOS 27.1+ Duo vertical poses.
    /// No-op on non-Duo devices, older iOS, and macOS.
    @ToolbarContentBuilder
    func duoAxisVerticalPreferred(_ active: Bool) -> some ToolbarContent {
        #if os(iOS)
        if #available(iOS 27.1, *), active {
            self.axisBehavior(.verticalPreferred)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// New Chat on the page of `bot`, the one pushed page that has it: the tabs' own button (`DuoRootToolbar`), where they have
/// it. The page names its bot, so the button never depends on which page the app has noted as in front. Nothing on macOS, nor
/// with Vory's own bars, whose New Chat stands over every page. Outside the iOS part of this file: the Mac has the page too.
private struct BotPageToolbar: ViewModifier {
    @Environment(AppModel.self) private var model
    #if os(iOS)
    @Environment(\.sheetChatPage) private var page
    #endif
    let bot: String

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            if model.isDuo {
                ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                    DuoComposeToolbarButton(pageBot: bot)
                }
                .duoAxisVerticalPreferred(model.tabBarVertical)
            } else if StockBars.enabled {
                ToolbarItem(placement: .topBarTrailing) {
                    DuoComposeToolbarButton(nonDuo: true, pageBot: bot, page: page)
                }
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    func botPageToolbar(bot: String) -> some View { modifier(BotPageToolbar(bot: bot)) }
}

#if os(iOS)
/// Persists Duo device recognition and the last settled window geometry so cold launches on an open
/// Duo upright start in stock `TabView` from the first frame before reserved regions settle.
@MainActor final class DuoDeviceMemory {
    static let shared = DuoDeviceMemory()
    nonisolated static let detectedKey = "vory.duo.detected"
    nonisolated static let windowKey = "vory.duo.lastWindow"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isRemembered: Bool { defaults.bool(forKey: Self.detectedKey) }

    func markDuo() {
        if !defaults.bool(forKey: Self.detectedKey) {
            defaults.set(true, forKey: Self.detectedKey)
        }
    }

    func noteWindow(bounds: CGRect, safeArea: EdgeInsets) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let values: [Double] = [
            Double(bounds.width), Double(bounds.height),
            Double(safeArea.top), Double(safeArea.leading),
            Double(safeArea.bottom), Double(safeArea.trailing),
        ]
        defaults.set(values, forKey: Self.windowKey)
    }

    /// Seeds `RootView`'s initial `WindowGeometry` from the last settled Duo window; empty on non-Duo devices.
    func launchGeometry() -> WindowGeometry {
        let g = WindowGeometry()
        guard isRemembered,
              let v = defaults.array(forKey: Self.windowKey) as? [Double],
              v.count == 6, v[0] > 0, v[1] > 0 else {
            return g
        }
        g.bounds = CGRect(x: 0, y: 0, width: v[0], height: v[1])
        g.safeArea = EdgeInsets(top: v[2], leading: v[3], bottom: v[4], trailing: v[5])
        g.seeded = true
        return g
    }
}

/// Stock tab label used by `DuoTabView`: uses the custom asset-catalog symbol `"vory.bot"`
/// (`Vory/Resources/Assets.xcassets/vory.bot.symbolset`) for Bots and standard SF Symbols for
/// every other tab, applying per-tab `UIImage.SymbolConfiguration` point sizes on the Duo so all
/// 12 tabs render with equal ink size (mean of ink width and height within 3% of the 12-tab median).
///
/// Why per-tab sizes are needed: the tab icons should look the same size, and SF Symbols are balanced by Apple, not equal.
///
/// Duo only: non-Duo iPhones (`VoryTabBar`), macOS (`MacRootView`), and Settings (`GatewayTile`)
/// keep `VoryOutlineIcon` and unadjusted `AppTab.symbol` untouched.
struct DuoTabLabel: View {
    nonisolated static let botsSymbolName = "vory.bot"

    enum IconSource: Equatable, Sendable {
        case customSymbol(String)
        case systemSymbol(String)
    }

    let tab: AppModel.AppTab

    nonisolated static func iconSource(for tab: AppModel.AppTab) -> IconSource {
        tab == .bots ? .customSymbol(botsSymbolName) : .systemSymbol(tab.symbol(isDuo: true))
    }

    /// Stock tab bar symbol name, applying `.fill` where SF Symbols defines a `.fill` variant
    /// (matching Apple's stock iOS tab bar `.symbolVariant(.fill)` resolution).
    nonisolated static func tabBarSymbolName(for tab: AppModel.AppTab) -> String {
        switch tab {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .dashboard: return "house.fill"
        case .bots: return botsSymbolName
        case .files: return "folder.fill"
        case .sessions: return "list.bullet.rectangle.fill"
        case .cron: return "calendar.badge.clock"
        case .kanban: return "rectangle.split.3x1.fill"
        case .approvals: return "checkmark.shield.fill"
        case .system: return "server.rack"
        case .projects: return "folder.fill"
        case .status: return "waveform.path.ecg"
        case .settings: return "ellipsis.circle.fill"
        }
    }

    /// Per-tab point size (`weight: .regular, scale: .medium`) targeting a uniform 25.0 pt
    /// mean(ink width, ink height) across all 12 tabs on the Duo without redrawing any icon.
    nonisolated static func pointSize(for tab: AppModel.AppTab) -> CGFloat {
        switch tab {
        case .chats: return 19.3
        case .dashboard: return 22.7
        case .bots: return 18.2
        case .files: return 24.6
        case .sessions: return 24.0
        case .cron: return 22.4
        case .kanban: return 24.0
        case .approvals: return 27.9
        case .system: return 24.0
        case .projects: return 24.6
        case .status: return 24.7
        case .settings: return 24.8
        }
    }

    nonisolated static func symbolConfiguration(for tab: AppModel.AppTab) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: pointSize(for: tab), weight: .regular, scale: .medium)
    }

    /// Returns the exact stock symbol `UIImage` the Duo tab bar receives for `tab`.
    @MainActor static func tabImage(for tab: AppModel.AppTab, compatibleWith traits: UITraitCollection? = nil) -> UIImage? {
        let baseConfig = symbolConfiguration(for: tab)
        let config: UIImage.Configuration = traits.map { baseConfig.withTraitCollection($0) } ?? baseConfig
        let raw: UIImage?
        switch iconSource(for: tab) {
        case .customSymbol(let name):
            raw = UIImage(named: name, in: .main, with: config)
        case .systemSymbol:
            raw = UIImage(systemName: tabBarSymbolName(for: tab), withConfiguration: config)
        }
        return raw?.withRenderingMode(.alwaysTemplate)
    }

    @MainActor static func tabSwiftUIImage(for tab: AppModel.AppTab) -> Image {
        if let image = tabImage(for: tab) {
            return Image(uiImage: image).renderingMode(.template)
        }
        switch iconSource(for: tab) {
        case .customSymbol(let name):
            return Image(name)
        case .systemSymbol(let name):
            return Image(systemName: name)
        }
    }

    var iconSource: IconSource {
        Self.iconSource(for: tab)
    }

    var body: some View {
        Label {
            Text(tab.title(isDuo: true))
        } icon: {
            Self.tabSwiftUIImage(for: tab)
        }
    }
}

/// Apple's stock `TabView` host for the iPhone Duo in every pose:
/// - Closed (`466×678`) and open on its side / book (`951×669`): UIKit renders a vertical tab strip at the foot.
/// - Open upright (`669×951`): UIKit renders a standard bottom tab bar.
/// Mounted once and kept alive across all pose transitions so open chats and stacks survive folds.
struct DuoTabView<Content: View>: View {
    @Environment(AppModel.self) private var model
    var tabs: [AppModel.AppTab]
    @ViewBuilder var content: (AppModel.AppTab) -> Content

    var body: some View {
        TabView(selection: model.stockTabSelection) {
            ForEach(tabs, id: \.self) { tab in
                Tab(value: tab) {
                    content(tab)
                        .environment(\.botsLive, model.selectedTab == tab)
                } label: {
                    tabLabel(for: tab)
                }
                .badge(badgeCount(for: tab))
            }
        }
        .tabBarMinimizeBehavior(.automatic)
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if DuoStripImageProbe.isOn {
                DuoStripImageProbe.Readout()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
            if DuoUsageMidPushHook.isOn {
                DuoUsageMidPushHook.Readout()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        }
        #endif
    }

    func tabLabel(for tab: AppModel.AppTab) -> DuoTabLabel {
        DuoTabLabel(tab: tab)
    }

    private func badgeCount(for tab: AppModel.AppTab) -> Int {
        tab.badgeCount(of: model.runtime, in: tabs, settingsReasons: SettingsAttention.reasons(for: model))
    }
}

/// Stock bot-picker menu button for the Duo strip (and Duo Chats bar).
/// Uses a stock `Label<Text, Image>` whose icon is the current bot's rendered `.alwaysOriginal`
/// `UIImage` (26 pt, preserving the bot's own picture, colors, and glass finish) and whose title
/// is `"Bot: <name>"`, so UIKit creates a native `UIBarButtonItem(title:image:menu:)` (never a
/// hosted `customView`) that opens `ChatListProfileItems()` on one tap and morphs cleanly across
/// navigation transitions.
struct DuoProfileMenuButton: View {
    static let avatarSize: CGFloat = 26

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    private var prefs: ChatListPrefs { ChatListPrefs.shared }

    private var currentProfile: String {
        model.listChipProfile ?? "?"
    }

    private var currentBotLabel: String {
        guard let rt = model.runtime else { return "none" }
        let name = model.listChipProfile ?? rt.selectedProfile ?? ""
        if name.isEmpty { return "none" }
        return rt.profiles.first { $0.name == name }?.label ?? name
    }

    nonisolated static func accessibilityLabel(for botName: String) -> String {
        "Bot: \(botName)"
    }

    @MainActor static func avatarImage(profile: String, scheme: ColorScheme) -> UIImage {
        BotAvatarImage.cached(profile: profile, size: avatarSize, scheme: scheme)
            .withRenderingMode(.alwaysOriginal)
    }

    /// Stock `Label<Text, Image>` for the `Menu` label so SwiftUI lowers it directly to a stock
    /// image-and-title `UIBarButtonItem` (zero `customView`).
    @MainActor static func menuLabel(profile: String, botName: String, scheme: ColorScheme) -> Label<Text, Image> {
        Label {
            Text(accessibilityLabel(for: botName))
        } icon: {
            Image(uiImage: avatarImage(profile: profile, scheme: scheme))
                .renderingMode(.original)
        }
    }

    var body: some View {
        let spoken = Self.accessibilityLabel(for: currentBotLabel)
        Menu {
            ChatListProfileItems()
        } label: {
            Self.menuLabel(profile: currentProfile, botName: currentBotLabel, scheme: colorScheme)
        }
        .accessibilityLabel(spoken)
        .accessibilityIdentifier("chats.profile")
        .id("\(prefs.botColorsRaw)|\(prefs.botAvatarsRaw)|\(prefs.glassAll)|\(colorScheme == .light)")
    }
}

/// Stock Search toolbar button for the Duo vertical strip, tinted `.primary` (black in light mode,
/// white in dark mode) instead of the app accent blue.
struct DuoSearchToolbarButton: View {
    var tint: Color = DuoStripStyle.actionTint
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Search", systemImage: "magnifyingglass")
                .foregroundStyle(tint)
        }
        .tint(tint)
        .accessibilityLabel("Search")
        .accessibilityIdentifier("chats.search")
    }
}

/// Stock Chat options (`chat.more`) toolbar menu for the Duo, tinted `.primary` (black in light
/// mode, white in dark mode) via the same mechanism as `DuoSearchToolbarButton` and
/// `DuoComposeToolbarButton`.
struct DuoMoreToolbarButton<MenuContent: View>: View {
    var tint: Color = DuoStripStyle.actionTint
    var disabled: Bool = false
    @ViewBuilder var menuContent: () -> MenuContent

    var body: some View {
        Menu {
            menuContent()
        } label: {
            Label("Chat options", systemImage: "ellipsis")
                .foregroundStyle(tint)
        }
        .tint(tint)
        .disabled(disabled)
        .accessibilityLabel("Chat options")
        .accessibilityIdentifier("chat.more")
    }
}

/// Stock Compose button for the Duo strip and horizontal navigation bar:
/// - Tap runs Tap Default (`New chat with <bot>`, `Voice mode`, or `New chat with options…`).
/// - Long-press opens the stock menu (`New chat with <bot>`, `Voice mode`, `New chat with options…`, `Tap Default`).
/// - When `Skip menu (tap only)` is chosen, renders a plain stock button running Tap Default.
/// - Tinted `.primary` (black in light mode, white in dark mode) instead of the app accent blue.
struct DuoComposeToolbarButton: View {
    var tint: Color = DuoStripStyle.actionTint
    /// True on non-Duo iPhones and iPads with `StockBars.enabled`, where tap starts a blank chat or voice mode directly.
    var nonDuo: Bool = false
    /// On a bot's page (`BotPageToolbar`): that page's bot, whichever the app has in front or selected.
    var pageBot: String? = nil
    /// Off the Duo, that page itself: a chat from the New Message sheet goes over it.
    var page: DuoState.SheetChatPageToken? = nil
    @Environment(AppModel.self) private var model
    @AppStorage(ComposeAction.tapKey) private var tapRaw = ComposeAction.tapDefault.rawValue
    @AppStorage(ComposeAction.duoSkipMenuKey) private var skipMenu = false

    private var botLabel: String {
        guard let rt = model.runtime else { return "bot" }
        let name = pageBot ?? model.newChatBot ?? ""
        return rt.profiles.first { $0.name == name }?.label ?? (name.isEmpty ? "bot" : name)
    }

    private func startQuickChat() {
        if nonDuo {
            model.nonDuoStartNewChat(pageBot)
        } else {
            model.duoStartNewChat(pageBot)
        }
    }

    private func startVoiceChat(_ profile: String? = nil) {
        if nonDuo {
            model.nonDuoStartVoiceChat(profile ?? pageBot)
        } else {
            model.duoStartVoiceChat(profile ?? pageBot)
        }
    }

    private func startOptionsSheet() { model.duoStartNewChatSheet(pageBot, over: page) }

    private func run(_ action: ComposeAction) {
        switch action {
        case .quick: startQuickChat()
        case .voice: startVoiceChat()
        case .sheet: startOptionsSheet()
        case .none: break
        }
    }

    var body: some View {
        let state = DuoComposeMenuModel.state(tapRaw: tapRaw, skipMenu: skipMenu, botName: botLabel)
        Group {
            if state.skipMenu {
                Button {
                    run(state.tapAction)
                } label: {
                    Label("New Chat", systemImage: state.symbol)
                        .foregroundStyle(tint)
                }
            } else {
                Menu {
                    Button {
                        startQuickChat()
                    } label: {
                        Label("New chat with \(botLabel)", systemImage: "square.and.pencil")
                    }
                    Button {
                        startVoiceChat()
                    } label: {
                        Label("Voice mode", systemImage: "waveform.badge.mic")
                    }
                    if nonDuo, let profiles = model.runtime?.profiles, profiles.count > 1 {
                        Menu {
                            ForEach(profiles) { profile in
                                Button {
                                    startVoiceChat(profile.name)
                                } label: {
                                    Text(profile.label)
                                }
                            }
                        } label: {
                            Label("Voice mode with…", systemImage: "waveform.badge.mic")
                        }
                    }
                    Button {
                        startOptionsSheet()
                    } label: {
                        Label("New chat with options…", systemImage: "slider.horizontal.3")
                    }
                    Divider()
                    Menu {
                        Button {
                            tapRaw = ComposeAction.quick.rawValue
                        } label: {
                            Label("New chat with \(botLabel)", systemImage: state.tapAction == .quick ? "checkmark" : "square.and.pencil")
                        }
                        Button {
                            tapRaw = ComposeAction.voice.rawValue
                        } label: {
                            Label("Voice mode", systemImage: state.tapAction == .voice ? "checkmark" : "waveform.badge.mic")
                        }
                        Button {
                            tapRaw = ComposeAction.sheet.rawValue
                        } label: {
                            Label("New chat with options…", systemImage: state.tapAction == .sheet ? "checkmark" : "slider.horizontal.3")
                        }
                        Divider()
                        Button {
                            skipMenu = true
                        } label: {
                            Label("Skip menu (tap only)", systemImage: "hand.tap")
                        }
                    } label: {
                        Label("Tap Default", systemImage: "hand.tap")
                    }
                } label: {
                    Label("New Chat", systemImage: state.symbol)
                        .foregroundStyle(tint)
                } primaryAction: {
                    run(state.tapAction)
                }
            }
        }
        .tint(tint)
        .disabled(model.runtime == nil)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityHint(state.accessibilityHint)
        .accessibilityIdentifier("chats.new")
    }
}

/// The Tasks tab's Add scheduled task, asked of its page (`CronView`) through `pageRequest`.
private struct AddTaskToolbarButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button { model.pageRequest = .init(.cronNew) } label: { Label("Add scheduled task", systemImage: "plus") }
            .accessibilityIdentifier("cron.add")
    }
}

/// Attaches the Duo's stock strip items to any root tab (Home, Bots, Settings, etc. and empty split detail):
/// - Vertical strip poses (`model.tabBarVertical`): Search (`.topBarPinnedTrailing`), Bot (`.topBarLeading`),
///   Compose (`.topBarTrailing`, `.verticalPreferred`), sitting top-to-bottom above Apple's stock `TabView`.
/// - Open Duo upright (`!model.tabBarVertical`): Compose in the horizontal top bar.
/// - For non-Chats tabs off the Duo, hosts `.sheetChatDestination(tab: tab, first: true)` on iOS
///   (`.navigationDestination(item:)` on macOS) for New Message sheet pushes without changing
///   `model.selectedTab`; on the Duo, hosts its pre-configured stock Back item and root bar bridge for clean strip
///   handover and interactive tab-bar return.
struct DuoRootToolbar: ViewModifier {
    @Environment(AppModel.self) private var model
    var tab: AppModel.AppTab
    /// False on the list's column of a split view: the side strip has the other column's buttons then, Search and Compose too.
    var includeLeadingBot: Bool = true
    /// False where another bar on the page has Compose: the chat list's, standing over the empty detail column.
    var includeCompose: Bool = true

    #if !os(iOS)
    private var composedDestination: Binding<DuoState.ComposedDestination?> {
        Binding(
            get: { DuoState.shared.composedPushByTab[tab] },
            set: { newValue in
                if let newValue {
                    DuoState.shared.composedPushByTab[tab] = newValue
                } else {
                    DuoState.shared.composedPushByTab.removeValue(forKey: tab)
                }
            }
        )
    }
    #endif

    @MainActor @ToolbarContentBuilder private func stripToolbarItems() -> some ToolbarContent {
        if model.isDuo {
            if #available(iOS 27.1, *), model.tabBarVertical, includeLeadingBot {
                ToolbarItem(id: DuoStripItemID.search, placement: .topBarPinnedTrailing) {
                    DuoSearchToolbarButton {
                        model.duoTriggerSearch(from: tab)
                    }
                }
                .axisBehavior(.verticalPreferred)
            }
            if model.tabBarVertical, includeLeadingBot {
                ToolbarItem(id: DuoStripItemID.leading, placement: .topBarLeading) {
                    DuoProfileMenuButton()
                }
                .duoAxisVerticalPreferred(true)
            }
            if includeCompose {
                // Tasks' + in the page's own bar, as Chats' filter is, so the side strip stays at three buttons.
                if addsTask {
                    ToolbarItem(id: DuoStripItemID.addTask, placement: .topBarTrailing) { AddTaskToolbarButton() }
                        .duoAxisHorizontalOnly(true)
                }
                ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                    DuoComposeToolbarButton()
                }
                .duoAxisVerticalPreferred(model.tabBarVertical)
            }
        } else if StockBars.enabled, tab != .chats, includeCompose {
            // Non-Duo root tabs carry one top-right New Chat menu (with Voice mode) when Apple's bars are on.
            // Chats emits its own in ChatListView so wide iPad never duplicates chats.new on NoChatPlaceholder.
            if tab == .cron {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if addsTask { AddTaskToolbarButton() }
                    DuoComposeToolbarButton(nonDuo: true)
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    DuoComposeToolbarButton(nonDuo: true)
                }
            }
        }
    }

    /// Tasks' + stands here beside Compose and not in `CronView`'s own toolbar, inside this one: declared together, Compose
    /// is last, also when the + comes later, with the jobs list.
    private var addsTask: Bool { tab == .cron && CronCreateSupport.shared.onActiveGateway }

    @ViewBuilder func body(content: Content) -> some View {
        if tab == .chats || !includeLeadingBot {
            content.toolbar { stripToolbarItems() }
        } else if model.isDuo {
            // Match ChatListView's exact modifier order: DuoChatsRootBarBridge, InteractivePopEnabler,
            // then the strip .toolbar (concrete .navigationDestination registrations live outermost on
            // DuoTabNavigationStack, matching ChatsSplitPage).
            content
                .background(DuoChatsRootBarBridge(active: !model.wideLayout, tab: tab))
                .background(InteractivePopEnabler())
                .toolbar { stripToolbarItems() }
        } else {
            #if os(iOS)
            content
                .toolbar { stripToolbarItems() }
                .sheetChatDestination(tab: tab, first: true)
            #else
            content
                .toolbar { stripToolbarItems() }
                .navigationDestination(item: composedDestination) { destination in
                    switch destination {
                    case .chat(let route):
                        ConversationView(route: route).leaves(withBot: route.profile).id(route).pushedPage()
                    case .group(let route):
                        RoomView(room: route.room, initialText: route.initialText).id(route).pushedPage()
                    }
                }
            #endif
        }
    }
}

extension View {
    func duoRootToolbar(tab: AppModel.AppTab, includeLeadingBot: Bool = true, includeCompose: Bool = true) -> some View {
        modifier(DuoRootToolbar(tab: tab, includeLeadingBot: includeLeadingBot, includeCompose: includeCompose))
    }
}

#if os(iOS)
extension EnvironmentValues {
    /// The pushed page this view is on, as `SheetChatDestination` notes it. Nil on a tab's first page and on the Duo.
    @Entry var sheetChatPage: DuoState.SheetChatPageToken? = nil
}

/// Hosts the `.navigationDestination(item:)` slot for chats started from the New Message sheet on iOS off the Duo,
/// registering the page in `DuoState` while visible so the frontmost page opens the chat.
private struct SheetChatDestination: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.pageTab) private var pageTab
    /// Identity token kept in state for this mounted page instance.
    @State private var token = DuoState.SheetChatPageToken()
    /// Explicit tab passed by the tab's first page; pushed pages leave this nil and read `\.pageTab`.
    var tab: AppModel.AppTab? = nil
    /// True only on the tab's first page, which acts as fallback owner and clears stale slots on return.
    var first = false

    /// Whether this modifier owns the sheet chat destination slot on `tab`.
    private func answers(_ tab: AppModel.AppTab) -> Bool {
        DuoState.shared.sheetChatOwnerByTab[tab].map { $0.token === token } ?? first
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let tab = tab ?? pageTab, tab != .chats, !model.isDuo {
            let _ = answers(tab) ? DuoState.shared.composedPushByTab[tab] : nil
            content
                .environment(\.sheetChatPage, first ? nil : token)
                .onAppear { DuoState.shared.sheetChatPageAppeared(token, on: tab, first: first) }
                .onDisappear { DuoState.shared.sheetChatPageDisappeared(token, on: tab) }
                .navigationDestination(item: Binding<DuoState.ComposedDestination?>(
                    get: { answers(tab) ? DuoState.shared.composedPushByTab[tab] : nil },
                    set: { value in
                        guard answers(tab) else { return }
                        if let value {
                            DuoState.shared.composedPushByTab[tab] = value
                        } else {
                            DuoState.shared.clearSheetChat(on: tab)
                        }
                    }
                )) { destination in
                    switch destination {
                    case .chat(let route):
                        ConversationView(route: route).leaves(withBot: route.profile).id(route).pushedPage()
                    case .group(let route):
                        RoomView(room: route.room, initialText: route.initialText).id(route).pushedPage()
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    /// Attaches the iOS non-Duo destination slot for chats started from the New Message sheet.
    func sheetChatDestination(tab: AppModel.AppTab? = nil, first: Bool = false) -> some View {
        modifier(SheetChatDestination(tab: tab, first: first))
    }
}
#endif

/// The chat's name in the middle of Apple's bar in an iPad's narrow window (`StockBars.chatHasBar`), a Chat info button. The Duo
/// and iPhones have `ChatTitlePill` (`StockBars.titleIsPill`).
struct DuoChatPrincipalHeader: View {
    @Bindable var chat: ChatSession
    var onProfile: () -> Void
    var onRename: () -> Void
    @AppStorage(ChatStyle.headerShowsTitle) private var headerShowsTitle = false
    @AppStorage(BotNames.storageKey) private var namesRaw = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    private var botLabel: String {
        _ = namesRaw
        return chat.runtime.profiles.first { $0.name == chat.profileName }?.label ?? chat.profileName
    }

    /// A Bot Chat has the bot's name alone, at rest and at work, whichever name the setting puts first.
    private var nameAlone: Bool { chat.isKnownBotChat }
    private var headline: String { headerShowsTitle && !nameAlone ? chat.title : botLabel }

    private var statusLine: String {
        let goal = chat.isRunning ? ChatGoals.shared.goal(for: chat.storedID) : nil
        let idle = headerShowsTitle ? chat.subtitle : (chat.title.count > 30 ? String(chat.title.prefix(29)) + "…" : chat.title)
        return chat.checkingLine ?? (chat.isRunning ? (goal ?? chat.statusLine ?? "Thinking…") : (chat.showsSyncing ? "Syncing…" : idle))
    }

    var body: some View {
        let open = {
            BotAmbient.shared.tap(profile: chat.profileName, session: chat.storedID)
            BotAmbient.shared.markArrival(profile: chat.profileName)
            onProfile()
        }
        // A Bot Chat keeps its name.
        let renames = !chat.isKnownBotChat
        Button(action: open) {
            HStack(spacing: 8) {
                BotAvatar(
                    profile: chat.profileName,
                    size: 32,
                    active: chat.isRunning,
                    mood: BotFaceView.Mood(session: chat.storedID, state: chat.botState)
                )
                .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        Text(headline.count > 26 ? String(headline.prefix(25)) + "…" : headline)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    if !nameAlone, typeSize < .xxxLarge {
                        Text(statusLine.count > 36 ? String(statusLine.prefix(35)) + "…" : statusLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .contextMenu {
            if renames { Button(action: onRename) { Label("Rename chat", systemImage: "pencil") } }
            Button(action: onProfile) { Label("Bot info", systemImage: "person.text.rectangle") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(nameAlone ? chat.botChatInfo(bot: botLabel) : "Chat info: \(chat.title), \(chat.subtitle)")
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityAction { open() }
        .accessibilityActions {
            if renames { Button("Rename chat", action: onRename) }
            Button("Bot info", action: onProfile)
        }
        .accessibilityShowsLargeContentViewer { Label(nameAlone ? "\(botLabel), Bot Chat" : chat.title, systemImage: "person.text.rectangle") }
        .accessibilityIdentifier("chat.titlePill")
    }
}

/// Stock sheet host presented over `MainTabView` for New Message compose on every tab without ever
/// changing `AppModel.selectedTab`.
/// Closing/canceling without sending leaves the user on the current tab with nothing pushed.
/// Sending the first message (or starting Voice mode) closes the sheet and stages the new chat so
/// `MainTabView`'s `.sheet(onDismiss:)` pushes it onto the current tab's own navigation stack once
/// sheet dismissal finishes.
struct DuoComposeSheetHost: View {
    @Environment(AppModel.self) private var model
    let request: DuoComposeSheetRequest

    private var initialProjectID: String? {
        guard let runtime = model.runtime else { return nil }
        return ChatListView.sheetProject(for: request.initialProfile ?? request.listBot, filter: ChatListPrefs.shared.project, projects: runtime.projects)
    }

    var body: some View {
        Group {
            if let runtime = model.runtime {
                NewChatSheet(
                    runtime: runtime,
                    initialProjectID: initialProjectID,
                    initialProfile: request.initialProfile,
                    listBot: request.listBot,
                    initialVoice: request.mode == .voice
                ) { start in
                    model.stageComposedStart(start, on: request.sourceTab)
                }
            } else {
                ContentUnavailableView("No gateway selected", systemImage: "antenna.radiowaves.left.and.right.slash")
            }
        }
        .sheetFrame()
        .withAppModel()
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if DuoMotionProbe.isOn {
                Color.clear.frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityIdentifier("debug.motionprobe.tab")
                    .accessibilityValue(model.selectedTab.rawValue)
            }
        }
        #endif
    }
}

/// Uses UIKit's stock `UIViewController.hidesBottomBarWhenPushed` on the pushed chat's navigation stack
/// controller so the Duo's stock tab bar hides with the push and returns interactively alongside the pop
/// (both Back tap and interactive swipe back), instead of SwiftUI's `.toolbar(.hidden, for: .tabBar)`
/// which lags ~400 ms after the pop finishes.
///
/// When SwiftUI attaches this child controller after `UINavigationController.pushViewController` has
/// already begun reading `hidesBottomBarWhenPushed`, a transition-coordinator fallback hides and restores
/// `UITabBarController.setTabBarHidden(_:animated:)` inside `transitionCoordinator.animate(alongsideTransition:)`
/// so both push and interactive swipe-back remain 100% locked to the transition (reverting on canceled swipes).
struct DuoTabBarHider: UIViewControllerRepresentable {
    var active: Bool
    var trackSettlement: Bool = false
    var onStripSettledChanged: ((Bool) -> Void)? = nil
    #if DEBUG
    var onDebugAppearanceStart: (() -> Int?)? = nil

    func debugOnAppearanceStart(_ handler: @escaping () -> Int?) -> DuoTabBarHider {
        var copy = self
        copy.onDebugAppearanceStart = handler
        return copy
    }
    #endif

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(
            active: active,
            trackSettlement: trackSettlement,
            onStripSettledChanged: onStripSettledChanged
        )
        #if DEBUG
        controller.setDebugAppearanceStart(onDebugAppearanceStart)
        #endif
        return controller
    }
    func updateUIViewController(_ c: Controller, context: Context) {
        c.setActive(active)
        c.updateSettlementHandlers(
            track: trackSettlement,
            onSettled: onStripSettledChanged
        )
        #if DEBUG
        c.setDebugAppearanceStart(onDebugAppearanceStart)
        #endif
    }
    static func dismantleUIViewController(_ c: Controller, coordinator: ()) { c.restoreOnDetach() }

    static func nearestNavStackChild(from vc: UIViewController) -> (stackVC: UIViewController, nav: UINavigationController)? {
        var cursor: UIViewController? = vc
        while let current = cursor {
            if let nav = current.parent as? UINavigationController {
                return (current, nav)
            }
            cursor = current.parent
        }
        return nil
    }

    /// True only where iPadOS places Apple's stock tabs in the floating top bar: an iPad with a regular
    /// horizontal size class, never on iPhones, compact iPad windows, or the Duo.
    static func tabBarStandsAtTop(_ tbc: UITabBarController, isDuo: Bool = DuoState.shared.isDuo) -> Bool {
        guard !isDuo else { return false }
        let traits = tbc.traitCollection
        return traits.userInterfaceIdiom == .pad && traits.horizontalSizeClass == .regular
    }

    static func tabBarVisiblyOnScreen(_ tbc: UITabBarController) -> Bool {
        if #available(iOS 18.0, *), tbc.isTabBarHidden { return false }
        if #available(iOS 18.0, *), tabBarStandsAtTop(tbc) {
            return tbc.viewIfLoaded?.window != nil
        }
        let bar = tbc.tabBar
        guard let window = bar.window, !bar.isHidden, bar.alpha > 0.01, bar.layer.opacity > 0.01 else { return false }
        let frame = bar.convert(bar.bounds, to: window)
        return !frame.isEmpty && frame.intersects(window.bounds)
    }

    static func isDescendant(_ vc: UIViewController, of ancestor: UIViewController) -> Bool {
        var cur: UIViewController? = vc
        while let c = cur {
            if c === ancestor { return true }
            cur = c.parent
        }
        return false
    }

    /// Follows only what is currently in front under `selected`: the selected tab, the top of each
    /// navigation stack, visible page-view controllers, and only the visible column(s) of a split view.
    static func selectedTabTopHidesBar(_ selected: UIViewController) -> Bool {
        var queue: [UIViewController] = [selected]
        var visited: Set<ObjectIdentifier> = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
            if let nav = current as? UINavigationController {
                if let top = nav.topViewController {
                    if top !== nav.viewControllers.first, top.hidesBottomBarWhenPushed {
                        return true
                    }
                    queue.append(top)
                }
            } else if let tbc = current as? UITabBarController {
                if let front = tbc.selectedViewController {
                    queue.append(front)
                }
            } else if let split = current as? UISplitViewController {
                queue.append(contentsOf: visibleSplitColumns(in: split))
            } else if let page = current as? UIPageViewController {
                if let shown = page.viewControllers {
                    queue.append(contentsOf: shown)
                }
            } else {
                queue.append(contentsOf: current.children)
            }
        }
        return false
    }

    /// Returns only the columns of `split` that are currently in front on screen: compact when collapsed,
    /// `.secondary` alone when the list is away (`.secondaryOnly`), the overlay column(s) when the list
    /// stands over the detail (`.oneOverSecondary`/`.twoOverSecondary`), and side-by-side columns otherwise.
    static func visibleSplitColumns(in split: UISplitViewController) -> [UIViewController] {
        if split.style == .unspecified {
            if split.isCollapsed {
                return split.viewControllers.first.map { [$0] } ?? []
            }
            switch split.displayMode {
            case .secondaryOnly:
                return split.viewControllers.last.map { [$0] } ?? []
            case .oneOverSecondary:
                return split.viewControllers.first.map { [$0] } ?? []
            default:
                return split.viewControllers
            }
        }
        if split.isCollapsed {
            if let compact = split.viewController(for: .compact) { return [compact] }
            return split.viewControllers.first.map { [$0] } ?? []
        }
        switch split.displayMode {
        case .secondaryOnly:
            return split.viewController(for: .secondary).map { [$0] } ?? []
        case .oneOverSecondary:
            return split.viewController(for: .primary).map { [$0] } ?? []
        case .twoOverSecondary:
            return [split.viewController(for: .primary), split.viewController(for: .supplementary)].compactMap { $0 }
        case .oneBesideSecondary:
            return [split.viewController(for: .primary), split.viewController(for: .secondary)].compactMap { $0 }
        case .twoBesideSecondary, .twoDisplaceSecondary:
            return [
                split.viewController(for: .primary),
                split.viewController(for: .supplementary),
                split.viewController(for: .secondary),
            ].compactMap { $0 }
        case .automatic:
            return split.viewControllers
        @unknown default:
            return split.viewControllers
        }
    }

    /// True only on the upright open Duo when the Chats split view owns hiding the tab bar via SwiftUI
    /// (`ChatsSplitPage`), either because a chat stands alone in the detail column or a pending route is
    /// opening one on an active gateway. Always false off the Duo.
    static func duoSplitChatsKeepsBarHidden(
        isDuo: Bool = DuoState.shared.isDuo,
        selectedTab: AppModel.AppTab = AppModel.shared.selectedTab,
        chatHasChatsAlone: Bool = AppModel.shared.chatHasChatsAlone,
        chatsListOverlays: Bool = AppModel.shared.chatsListOverlays && !AppModel.shared.barStaysInChat,
        hasPendingChatRoute: Bool = AppModel.shared.pendingRoute != nil && AppModel.shared.runtime != nil && !AppModel.shared.routeWaits
    ) -> Bool {
        guard isDuo, selectedTab == .chats else { return false }
        return chatHasChatsAlone || (chatsListOverlays && hasPendingChatRoute)
    }

    /// True when the destination view controller in `nav` (other than `leaving`, and not the stack's first page)
    /// hides the bottom bar. Checks `topViewController` once `leaving` is out, falling back to `tc`'s `.to` VC.
    static func destinationHidesBarInStack(
        _ nav: UINavigationController,
        excluding leaving: UIViewController?,
        tc: (any UIViewControllerTransitionCoordinator)? = nil
    ) -> Bool {
        let incoming: UIViewController? = {
            if let top = nav.topViewController, top !== leaving {
                return top
            }
            if let toVC = tc?.viewController(forKey: .to),
               toVC !== leaving,
               nav.viewControllers.contains(where: { $0 === toVC }) {
                return toVC
            }
            return nil
        }()
        guard let incoming, incoming !== nav.viewControllers.first else { return false }
        return incoming.hidesBottomBarWhenPushed
    }

    final class Controller: UIViewController {
        private struct WeakController {
            weak var controller: Controller?
        }
        private static var owners: [ObjectIdentifier: WeakController] = [:]

        private var active: Bool
        private var didCoordinateHide = false
        /// Between `viewDidAppear` and `viewWillDisappear`.
        private var stands = false
        private var hideIsOnItsWay = false
        private var restoreIsOnItsWay = false
        private var restoreScheduledForCoordinatorID: ObjectIdentifier?
        private weak var coordinatedTBC: UITabBarController?
        private weak var coordinatedNav: UINavigationController?
        private weak var coordinatedStackVC: UIViewController?
        private var trackSettlement: Bool
        private var onStripSettledChanged: ((Bool) -> Void)?
        private var stripTransition = DuoStripTrailingGate.TransitionState()
        private var appearanceCoordinatorID: ObjectIdentifier?
        private var disappearCoordinatorID: ObjectIdentifier?
        private var lastDeliveredSettled = false
        private var lastDisappearTransitionActive = false
        private var settleCheckScheduled = false
        #if DEBUG
        private var onDebugAppearanceStart: (() -> Int?)?
        private var debugUsageHookToken: Int?

        func setDebugAppearanceStart(_ handler: (() -> Int?)?) {
            onDebugAppearanceStart = handler
        }

        private func cancelDebugUsageHook() {
            if let token = debugUsageHookToken {
                DuoUsageMidPushHook.cancelPending(token: token)
                debugUsageHookToken = nil
            }
        }
        #endif

        init(
            active: Bool,
            trackSettlement: Bool = false,
            onStripSettledChanged: ((Bool) -> Void)? = nil
        ) {
            self.active = active
            self.trackSettlement = trackSettlement
            self.onStripSettledChanged = onStripSettledChanged
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.isHidden = true
            view = v
        }

        private func claimOwnership(of tbc: UITabBarController) {
            let key = ObjectIdentifier(tbc)
            Self.owners = Self.owners.filter { $0.value.controller != nil }
            if let previous = Self.owners[key]?.controller, previous !== self {
                previous.didCoordinateHide = false
                previous.restoreScheduledForCoordinatorID = nil
            }
            Self.owners[key] = WeakController(controller: self)
            coordinatedTBC = tbc
            didCoordinateHide = true
        }

        private func releaseOwnership() {
            didCoordinateHide = false
            restoreScheduledForCoordinatorID = nil
            if let tbc = coordinatedTBC, Self.owners[ObjectIdentifier(tbc)]?.controller === self {
                Self.owners.removeValue(forKey: ObjectIdentifier(tbc))
            }
        }

        private func isInSelectedTab(_ nav: UINavigationController, of tbc: UITabBarController) -> Bool {
            guard let selected = tbc.selectedViewController else { return true }
            return DuoTabBarHider.isDescendant(nav, of: selected)
        }

        private func anotherHidingPageInFront(
            in tbc: UITabBarController?,
            nav: UINavigationController?,
            stackVC: UIViewController?,
            tc: (any UIViewControllerTransitionCoordinator)? = nil
        ) -> Bool {
            if let nav, let selected = tbc?.selectedViewController,
               !DuoTabBarHider.isDescendant(nav, of: selected) {
                return DuoTabBarHider.selectedTabTopHidesBar(selected) || DuoTabBarHider.duoSplitChatsKeepsBarHidden()
            }
            if let nav {
                return DuoTabBarHider.destinationHidesBarInStack(nav, excluding: stackVC, tc: tc)
            }
            return false
        }

        func setActive(_ active: Bool) {
            let wasActive = self.active
            self.active = active
            applyHidesBottomBar()
            if wasActive, !active, didCoordinateHide {
                let pair = DuoTabBarHider.nearestNavStackChild(from: self)
                let nav = pair?.nav ?? navigationController ?? coordinatedNav
                let stackVC = pair?.stackVC ?? coordinatedStackVC
                let tbc = nav?.tabBarController ?? coordinatedTBC
                if anotherHidingPageInFront(in: tbc, nav: nav, stackVC: stackVC) {
                    releaseOwnership()
                } else {
                    restoreTabBarImmediately()
                }
            }
            // A chat opened with the tab bar under it, and the Duo folded closed since: `hidesBottomBarWhenPushed` does nothing
            // for a page that already stands.
            if !wasActive, active, stands, !didCoordinateHide, DuoState.shared.isDuo { hideATurnLater() }
        }

        func updateSettlementHandlers(
            track: Bool,
            onSettled: ((Bool) -> Void)?
        ) {
            let wasTracking = trackSettlement
            trackSettlement = track
            onStripSettledChanged = onSettled
            if !wasTracking, track {
                if stripTransition.settled != lastDeliveredSettled {
                    let target = stripTransition.settled
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.trackSettlement, self.stripTransition.settled == target else { return }
                        self.deliverSettled(target)
                    }
                } else if !stripTransition.settled, stripTransition.appeared {
                    scheduleSettleCheck()
                }
            } else if wasTracking, !track, lastDeliveredSettled {
                // Tracking stops (the Duo opens upright): deliver false, so the page's state and lastDeliveredSettled
                // agree. When tracking starts again on the side strip, the true above is delivered one turn later and
                // the ring joins after the strip has formed, never on its first frame. Async, as the true is, since
                // this runs inside the view's update; skipped if tracking is back on by then.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.trackSettlement else { return }
                    self.deliverSettled(false)
                }
            }
        }

        override func willMove(toParent parent: UIViewController?) {
            super.willMove(toParent: parent)
            if let parent {
                applyHidesBottomBar(startingFrom: parent)
            } else {
                restoreOnDetach()
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyHidesBottomBar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyHidesBottomBar()
            beginAppearanceTracking()
            guard active, let pair = DuoTabBarHider.nearestNavStackChild(from: self),
                  pair.stackVC !== pair.nav.viewControllers.first,
                  let tbc = pair.nav.tabBarController else { return }
            coordinatedTBC = tbc
            coordinatedNav = pair.nav
            coordinatedStackVC = pair.stackVC
            restoreScheduledForCoordinatorID = nil
            if #available(iOS 18.0, *) {
                let tc = pair.stackVC.transitionCoordinator ?? pair.nav.transitionCoordinator
                var hidInThisTransition = false
                _ = tc?.animate(alongsideTransition: { [weak self, weak tbc] _ in
                    guard let self, self.active, let tbc else { return }
                    if DuoTabBarHider.tabBarVisiblyOnScreen(tbc),
                       (tbc.tabBar.layer.animationKeys()?.isEmpty ?? true) {
                        tbc.setTabBarHidden(true, animated: false)
                        self.claimOwnership(of: tbc)
                        hidInThisTransition = true
                    }
                }, completion: { [weak self, weak tbc] ctx in
                    if ctx.isCancelled, hidInThisTransition, let self, self.didCoordinateHide {
                        if let tbc, tbc.isTabBarHidden {
                            tbc.setTabBarHidden(false, animated: false)
                        }
                        self.releaseOwnership()
                    }
                }) ?? false
                // A bar not hidden along with a transition goes a turn after `viewDidAppear` (`hideATurnLater`): hiding it lays out
                // all the tabs hold at once, and this here can run in the very layout that puts the page in. With no transition at
                // all, a bar in sight now was brought back by another tab while this chat stayed open, so it isn't hidden any more.
                // With one, it can be a swipe back being let go, whose own end hides the bar again.
                if tc == nil, DuoTabBarHider.tabBarVisiblyOnScreen(tbc) { releaseOwnership() }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyHidesBottomBar()
            noteDidAppearForSettlement()
            stands = true
            guard active, !didCoordinateHide,
                  let pair = DuoTabBarHider.nearestNavStackChild(from: self),
                  pair.stackVC !== pair.nav.viewControllers.first,
                  let tbc = pair.nav.tabBarController else { return }
            coordinatedTBC = tbc
            coordinatedNav = pair.nav
            coordinatedStackVC = pair.stackVC
            if #available(iOS 18.0, *) {
                if DuoTabBarHider.tabBarVisiblyOnScreen(tbc) {
                    hideATurnLater()
                } else if tbc.isTabBarHidden,
                          pair.stackVC === pair.nav.topViewController,
                          isInSelectedTab(pair.nav, of: tbc) {
                    // Only the page in front owns a hidden bar: take over once settled with no transition running.
                    if let tc = activeTransitionCoordinator(for: pair) {
                        takeOverAfterTransition(tc: tc)
                    } else {
                        claimOwnership(of: tbc)
                    }
                }
            }
        }

        /// Claims ownership of an already-hidden tab bar once `tc` completes and this page still stands in front.
        private func takeOverAfterTransition(tc: any UIViewControllerTransitionCoordinator) {
            let scheduled = tc.animate(alongsideTransition: nil, completion: { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.takeOverIfReady()
                }
            })
            if !scheduled {
                DispatchQueue.main.async { [weak self] in
                    self?.takeOverIfReady()
                }
            }
        }

        private func takeOverIfReady() {
            guard active, stands, !didCoordinateHide,
                  let pair = DuoTabBarHider.nearestNavStackChild(from: self),
                  pair.stackVC !== pair.nav.viewControllers.first,
                  pair.stackVC === pair.nav.topViewController,
                  activeTransitionCoordinator(for: pair) == nil,
                  let tbc = pair.nav.tabBarController,
                  isInSelectedTab(pair.nav, of: tbc) else { return }
            coordinatedTBC = tbc
            coordinatedNav = pair.nav
            coordinatedStackVC = pair.stackVC
            if #available(iOS 18.0, *), tbc.isTabBarHidden {
                claimOwnership(of: tbc)
            }
        }

        /// Hides the bar in a turn of its own, when no layout runs: `viewDidAppear` can come inside a layout, for a page without a
        /// transition the same one as `viewWillAppear`. If the chat has been left, covered or made wide by then, the bar stays.
        private func hideATurnLater() {
            guard !hideIsOnItsWay else { return }
            hideIsOnItsWay = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hideIsOnItsWay = false
                guard self.active, self.stands, !self.didCoordinateHide,
                      let pair = DuoTabBarHider.nearestNavStackChild(from: self),
                      pair.stackVC !== pair.nav.viewControllers.first, pair.stackVC === pair.nav.topViewController,
                      let tbc = pair.nav.tabBarController,
                      self.isInSelectedTab(pair.nav, of: tbc) else { return }
                self.coordinatedTBC = tbc
                self.coordinatedNav = pair.nav
                self.coordinatedStackVC = pair.stackVC
                if #available(iOS 18.0, *) {
                    if DuoTabBarHider.tabBarVisiblyOnScreen(tbc) {
                        tbc.setTabBarHidden(true, animated: false)
                        self.claimOwnership(of: tbc)
                    } else if tbc.isTabBarHidden, self.activeTransitionCoordinator(for: pair) == nil {
                        self.claimOwnership(of: tbc)
                    }
                }
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stands = false
            #if DEBUG
            cancelDebugUsageHook()
            #endif
            beginDisappearTracking()
            guard didCoordinateHide else { return }
            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
            let nav = pair?.nav ?? navigationController ?? coordinatedNav
            let stackVC = pair?.stackVC ?? coordinatedStackVC
            let tbc = nav?.tabBarController ?? coordinatedTBC
            let popping: Bool = {
                if let pair {
                    if pair.stackVC.isMovingFromParent { return true }
                    if !pair.nav.viewControllers.contains(where: { $0 === pair.stackVC }) { return true }
                    if pair.nav.viewControllers.count <= 1 { return true }
                }
                return isMovingFromParent || parent == nil
            }()
            guard popping, let tbc else { return }
            let tc = pair?.stackVC.transitionCoordinator ?? nav?.transitionCoordinator
            if let tc {
                // Another hiding page is coming in front: keep the flag in case an interactive swipe is cancelled.
                if anotherHidingPageInFront(in: tbc, nav: nav, stackVC: stackVC, tc: tc) {
                    return
                }
                restoreTabBar(using: tbc, tc: tc, nav: nav, stackVC: stackVC)
            } else {
                // With no transition, wait one turn before checking whether the incoming page hides the bar,
                // so a replacement page's SwiftUI hider can attach and mark itself before this page restores.
                restoreTabBarATurnLater(using: tbc, nav: nav, stackVC: stackVC, requireOwnership: true)
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            scheduleDisappearResetCheck()
            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
            let nav = pair?.nav ?? navigationController ?? coordinatedNav
            let stackVC = pair?.stackVC ?? coordinatedStackVC
            let stillInStack = pair.map { p in p.nav.viewControllers.contains(where: { $0 === p.stackVC }) } ?? false
            let tbc = nav?.tabBarController ?? coordinatedTBC
            let leftSelectedTab: Bool = {
                guard let nav, let selected = tbc?.selectedViewController else { return false }
                return !DuoTabBarHider.isDescendant(nav, of: selected)
            }()
            // If another hiding page is now in front (on another tab, below after pop, or pushed on top),
            // clear our flag and leave the bar hidden.
            if anotherHidingPageInFront(in: tbc, nav: nav, stackVC: stackVC) {
                releaseOwnership()
                return
            }
            // Restore when popped or when another tab was selected (the target tab may have a pushed page open
            // over its root, so its root bar bridge does not run to bring the tab bar back). Wait one turn
            // when no transition is running so an incoming hiding page can mark itself first.
            if didCoordinateHide {
                if !stillInStack || leftSelectedTab {
                    guard restoreScheduledForCoordinatorID == nil else { return }
                    if let tbc {
                        restoreTabBarATurnLater(using: tbc, nav: nav, stackVC: stackVC, requireOwnership: true)
                    } else {
                        releaseOwnership()
                    }
                }
            } else if active, leftSelectedTab, #available(iOS 18.0, *), let tbc, tbc.isTabBarHidden {
                restoreTabBarATurnLater(using: tbc, nav: nav, stackVC: stackVC, requireOwnership: false)
            }
        }

        func restoreOnDetach() {
            #if DEBUG
            cancelDebugUsageHook()
            #endif
            guard didCoordinateHide else { return }
            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
            if let pair,
               !pair.stackVC.isMovingFromParent,
               pair.nav.viewControllers.contains(where: { $0 === pair.stackVC }) {
                return
            }
            let nav = pair?.nav ?? navigationController ?? coordinatedNav
            let stackVC = pair?.stackVC ?? coordinatedStackVC
            let tbc = nav?.tabBarController ?? coordinatedTBC
            guard let tbc else {
                releaseOwnership()
                return
            }
            let tc = pair?.stackVC.transitionCoordinator ?? nav?.transitionCoordinator
            if anotherHidingPageInFront(in: tbc, nav: nav, stackVC: stackVC, tc: tc) {
                releaseOwnership()
                return
            }
            if tc == nil, restoreScheduledForCoordinatorID != nil {
                return
            }
            restoreTabBar(using: tbc, tc: tc, nav: nav, stackVC: stackVC)
        }

        private func restoreTabBar(
            using tbc: UITabBarController,
            tc: (any UIViewControllerTransitionCoordinator)?,
            nav: UINavigationController?,
            stackVC: UIViewController?
        ) {
            if #available(iOS 18.0, *) {
                if let tc {
                    let cid = ObjectIdentifier(tc)
                    if restoreScheduledForCoordinatorID == cid { return }
                    restoreScheduledForCoordinatorID = cid
                    var restoredInThisTransition = false
                    let scheduled = tc.animate(alongsideTransition: { [weak self, weak tbc] _ in
                        if let self {
                            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
                            let nav = pair?.nav ?? self.navigationController ?? self.coordinatedNav
                            let stackVC = pair?.stackVC ?? self.coordinatedStackVC
                            if self.anotherHidingPageInFront(in: tbc, nav: nav, stackVC: stackVC) {
                                return
                            }
                        }
                        if let tbc, tbc.isTabBarHidden {
                            tbc.setTabBarHidden(false, animated: false)
                            restoredInThisTransition = true
                        }
                    }, completion: { [weak self, weak tbc] ctx in
                        if self?.restoreScheduledForCoordinatorID == cid {
                            self?.restoreScheduledForCoordinatorID = nil
                        }
                        if ctx.isCancelled {
                            if restoredInThisTransition, let tbc, !tbc.isTabBarHidden {
                                tbc.setTabBarHidden(true, animated: false)
                            }
                        } else {
                            self?.releaseOwnership()
                        }
                    })
                    if scheduled { return }
                }
                restoreTabBarATurnLater(using: tbc, nav: nav, stackVC: stackVC, requireOwnership: true)
            } else {
                releaseOwnership()
            }
        }

        /// Waits one main-queue turn before checking whether a leaving page with no transition should
        /// restore the tab bar, so an incoming hiding page's SwiftUI hider can attach and mark itself first.
        private func restoreTabBarATurnLater(
            using tbc: UITabBarController,
            nav: UINavigationController?,
            stackVC: UIViewController?,
            requireOwnership: Bool
        ) {
            guard !restoreIsOnItsWay else { return }
            restoreIsOnItsWay = true
            DispatchQueue.main.async { [weak tbc, weak nav, weak stackVC] in
                self.restoreIsOnItsWay = false
                guard !self.stands else { return }
                if requireOwnership, !self.didCoordinateHide { return }
                guard let tbc else {
                    if requireOwnership { self.releaseOwnership() }
                    return
                }
                let currentPair = DuoTabBarHider.nearestNavStackChild(from: self)
                let currentNav = currentPair?.nav ?? self.navigationController ?? nav ?? self.coordinatedNav
                let currentStackVC = currentPair?.stackVC ?? stackVC ?? self.coordinatedStackVC
                let stillInStack = currentPair.map { p in p.nav.viewControllers.contains(where: { $0 === p.stackVC }) } ?? false
                let leftSelectedTab: Bool = {
                    guard let currentNav, let selected = tbc.selectedViewController else { return false }
                    return !DuoTabBarHider.isDescendant(currentNav, of: selected)
                }()
                if stillInStack, !leftSelectedTab {
                    return
                }
                if self.anotherHidingPageInFront(in: tbc, nav: currentNav, stackVC: currentStackVC) {
                    if requireOwnership { self.releaseOwnership() }
                    return
                }
                if #available(iOS 18.0, *), tbc.isTabBarHidden {
                    tbc.setTabBarHidden(false, animated: false)
                }
                if requireOwnership { self.releaseOwnership() }
            }
        }

        private func restoreTabBarImmediately() {
            if #available(iOS 18.0, *),
               let tbc = coordinatedTBC ?? navigationController?.tabBarController ?? coordinatedNav?.tabBarController {
                if tbc.isTabBarHidden {
                    tbc.setTabBarHidden(false, animated: false)
                }
            }
            releaseOwnership()
        }

        private func applyHidesBottomBar(startingFrom vc: UIViewController? = nil) {
            guard let pair = DuoTabBarHider.nearestNavStackChild(from: vc ?? self),
                  pair.stackVC !== pair.nav.viewControllers.first else { return }
            coordinatedNav = pair.nav
            coordinatedStackVC = pair.stackVC
            if pair.stackVC.hidesBottomBarWhenPushed != active {
                pair.stackVC.hidesBottomBarWhenPushed = active
            }
        }

        private func activeTransitionCoordinator(
            for pair: (stackVC: UIViewController, nav: UINavigationController)?
        ) -> (any UIViewControllerTransitionCoordinator)? {
            pair?.stackVC.transitionCoordinator ?? pair?.nav.transitionCoordinator ?? transitionCoordinator
        }

        private func isTopInStack(for pair: (stackVC: UIViewController, nav: UINavigationController)?) -> Bool {
            guard let pair else { return true }
            return pair.nav.topViewController === pair.stackVC
        }

        private func isStillInStack(for pair: (stackVC: UIViewController, nav: UINavigationController)?) -> Bool {
            guard let pair else { return false }
            return pair.nav.viewControllers.contains(where: { $0 === pair.stackVC })
        }

        private func deliverSettled(_ settled: Bool) {
            guard lastDeliveredSettled != settled else { return }
            lastDeliveredSettled = settled
            onStripSettledChanged?(settled)
        }

        private func beginAppearanceTracking() {
            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
            var scheduled = false
            #if DEBUG
            var isNewDebugAppearance = true
            #endif
            if let tc = activeTransitionCoordinator(for: pair) {
                let cid = ObjectIdentifier(tc)
                if appearanceCoordinatorID == cid {
                    scheduled = true
                    #if DEBUG
                    isNewDebugAppearance = false
                    #endif
                } else {
                    appearanceCoordinatorID = cid
                    scheduled = tc.animate(alongsideTransition: nil, completion: { [weak self] ctx in
                        guard let self else { return }
                        if self.appearanceCoordinatorID == cid {
                            self.appearanceCoordinatorID = nil
                        }
                        self.stripTransition.appearanceCoordinatorCompleted(cancelled: ctx.isCancelled)
                        if !ctx.isCancelled {
                            self.scheduleSettleCheck()
                        }
                    })
                    if !scheduled {
                        appearanceCoordinatorID = nil
                    }
                }
            }
            #if DEBUG
            if isNewDebugAppearance, trackSettlement, !stripTransition.settled,
               let pair, pair.stackVC !== pair.nav.viewControllers.first {
                cancelDebugUsageHook()
                debugUsageHookToken = onDebugAppearanceStart?()
            }
            #endif
            stripTransition.willAppear(hasScheduledCoordinator: scheduled)
        }

        private func noteDidAppearForSettlement() {
            stripTransition.didAppear()
            scheduleSettleCheck()
        }

        private func scheduleSettleCheck() {
            guard !settleCheckScheduled else { return }
            settleCheckScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.settleCheckScheduled = false
                let pair = DuoTabBarHider.nearestNavStackChild(from: self)
                let hasActiveTC = self.activeTransitionCoordinator(for: pair) != nil
                let top = self.isTopInStack(for: pair)
                let inWindow = self.viewIfLoaded?.window != nil
                if self.stripTransition.settleIfReady(
                    hasActiveCoordinator: hasActiveTC,
                    isTopInStack: top,
                    hasWindow: inWindow
                ), self.trackSettlement {
                    self.deliverSettled(true)
                }
            }
        }

        private func beginDisappearTracking() {
            let pair = DuoTabBarHider.nearestNavStackChild(from: self)
            guard let tc = activeTransitionCoordinator(for: pair) else { return }
            let cid = ObjectIdentifier(tc)
            guard disappearCoordinatorID != cid else { return }
            disappearCoordinatorID = cid
            let scheduled = tc.animate(alongsideTransition: nil, completion: { [weak self] ctx in
                guard let self else { return }
                if self.disappearCoordinatorID == cid {
                    self.disappearCoordinatorID = nil
                }
            })
            if !scheduled {
                disappearCoordinatorID = nil
            }
        }

        private func scheduleDisappearResetCheck() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let pair = DuoTabBarHider.nearestNavStackChild(from: self)
                let hasActiveTC = self.activeTransitionCoordinator(for: pair) != nil
                let stillInStack = self.isStillInStack(for: pair)
                let top = self.isTopInStack(for: pair)
                if self.stripTransition.didDisappear(
                    stillInStack: stillInStack,
                    isTopInStack: top,
                    hasActiveCoordinator: hasActiveTC
                ) {
                    self.appearanceCoordinatorID = nil
                    if self.trackSettlement {
                        self.deliverSettled(false)
                    }
                }
            }
        }
    }
}

/// Locates the Duo vertical strip's root bot picker (`chats.profile` / `"Bot:"`) so root pushes can
/// keep the stock `UIBarButtonItem` in layout (pinning Search and Compose in place with zero shift)
/// while fading its rendered single-slot view cleanly out before the stock bar morph starts, and
/// restoring it on cancel, dismantle, deactivation, or return to the root.
@MainActor enum DuoBotPickerLocator {
    nonisolated static let pushHideDuration: CFTimeInterval = 0.08
    nonisolated static let fadeAnimationKey = "vory.duo.botPickerPushFade"

    struct PickerScan {
        var targets: [UIView]
        var singleSlotAncestors: [UIView]
    }

    nonisolated static func isBotPickerIdentity(id: String?, label: String?) -> Bool {
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), id == "chats.profile" {
            return true
        }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), label.hasPrefix("Bot:") {
            return true
        }
        return false
    }

    nonisolated static func isSearchIdentity(id: String?, label: String?) -> Bool {
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), id == "chats.search" {
            return true
        }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), label == "Search" {
            return true
        }
        return false
    }

    nonisolated static func isComposeIdentity(id: String?, label: String?) -> Bool {
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), id == "chats.new" {
            return true
        }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), label == "New Chat" {
            return true
        }
        return false
    }

    nonisolated static func isOtherStripControlIdentity(id: String?, label: String?) -> Bool {
        if isSearchIdentity(id: id, label: label) || isComposeIdentity(id: id, label: label) {
            return true
        }
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines),
           id == "BackButton" || id == "chat.back" || id == "chat.more" {
            return true
        }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines),
           label == "Back" || label == "Chat options" {
            return true
        }
        return false
    }

    /// True when `frame` fits a single vertical-strip item slot (38x38 button up to a ~56x56 glass
    /// platter wrapper) centered on `controlFrame`, strictly smaller than any multi-item stack container
    /// (two adjacent vertical strip slots span >= 98 pt).
    nonisolated static func isSingleSlotFrame(_ frame: CGRect, matching controlFrame: CGRect) -> Bool {
        frame.width >= 16 && frame.width <= 68
            && frame.height >= 16 && frame.height <= 68
            && abs(frame.midX - controlFrame.midX) <= 12
            && abs(frame.midY - controlFrame.midY) <= 12
    }

    nonisolated static func isSingleSlotHeight(_ frame: CGRect) -> Bool {
        frame.height >= 16 && frame.height <= 68
    }

    nonisolated static func overlapsStripBand(_ frame: CGRect, band: (minX: CGFloat, maxX: CGFloat)) -> Bool {
        frame.width > 0 && frame.height > 0
            && frame.maxX > band.minX
            && frame.minX < band.maxX
    }

    nonisolated static func isContainedInStripBand(_ frame: CGRect, band: (minX: CGFloat, maxX: CGFloat)) -> Bool {
        let maxWidth = max(110, band.maxX - band.minX + 20)
        return frame.width >= 16 && frame.width <= maxWidth
            && frame.height > 0
            && frame.minX >= band.minX - 10
            && frame.maxX <= band.maxX + 10
    }

    #if DEBUG
    nonisolated static func matchesPickerViewFrame(_ viewFrame: CGRect, controlFrame: CGRect) -> Bool {
        viewFrame.width >= 16 && viewFrame.width <= 120
            && viewFrame.height >= 16 && viewFrame.height <= 120
            && abs(viewFrame.minX - controlFrame.minX) <= 12
            && abs(viewFrame.minY - controlFrame.minY) <= 12
            && abs(viewFrame.maxX - controlFrame.maxX) <= 12
            && abs(viewFrame.maxY - controlFrame.maxY) <= 12
    }

    /// Largest displacement in points between `baseline` and `current` (center distance and edges).
    nonisolated static func frameShift(from baseline: CGRect, to current: CGRect) -> CGFloat {
        let centerDist = hypot(current.midX - baseline.midX, current.midY - baseline.midY)
        let edgeDelta = max(
            abs(current.minX - baseline.minX),
            abs(current.minY - baseline.minY),
            abs(current.maxX - baseline.maxX),
            abs(current.maxY - baseline.maxY)
        )
        return max(centerDist, edgeDelta)
    }

    static func hasActiveAnimationInAncestorChain(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window else { return false }
        var cursor: UIView? = view
        while let current = cursor, current !== window {
            if !(current.layer.animationKeys()?.isEmpty ?? true) {
                return true
            }
            cursor = current.superview
        }
        return false
    }
    #endif

    /// Deduplicates views by identity and drops any view that is a descendant of another view in the
    /// result so fading never double-applies opacity to both a slot wrapper and its child button.
    static func outermostUniqueViews(_ views: [UIView]) -> [UIView] {
        var seen: Set<ObjectIdentifier> = []
        var unique: [UIView] = []
        for view in views {
            if seen.insert(ObjectIdentifier(view)).inserted {
                unique.append(view)
            }
        }
        return unique.filter { candidate in
            !unique.contains { other in other !== candidate && candidate.isDescendant(of: other) }
        }
    }

    nonisolated static func effectiveOpacity(
        viewAlpha: CGFloat,
        layerOpacity: Float,
        presentationOpacity: Float?,
        hasActiveAnimations: Bool
    ) -> Double {
        if hasActiveAnimations, let presentationOpacity {
            return Double(presentationOpacity)
        }
        return min(Double(viewAlpha), Double(layerOpacity))
    }

    static func stripBand(in window: UIWindow) -> (minX: CGFloat, maxX: CGFloat)? {
        let ins = window.safeAreaInsets
        let safe = EdgeInsets(top: ins.top, leading: ins.left, bottom: ins.bottom, trailing: ins.right)
        if let status = StatusStrip.side(of: safe) {
            return status == .leading
                ? (0, safe.leading)
                : (window.bounds.width - safe.trailing, window.bounds.width)
        }
        if #available(iOS 27.1, *) {
            let winEdge = window.traitCollection.verticalBarEdge
            let vcEdge = window.rootViewController?.traitCollection.verticalBarEdge ?? .unspecified
            let effective = winEdge != .unspecified ? winEdge : vcEdge
            if effective == .trailing {
                let width = max(safe.trailing, 84)
                return (window.bounds.width - width, window.bounds.width)
            }
            if effective == .leading {
                let width = max(safe.leading, 84)
                return (0, width)
            }
        }
        return nil
    }

    static func hasVerticalStrip(in window: UIWindow?) -> Bool {
        guard let window else { return false }
        return stripBand(in: window) != nil
    }

    static func removeOpacityAnimations(from layer: CALayer) {
        layer.removeAnimation(forKey: fadeAnimationKey)
        guard let keys = layer.animationKeys() else { return }
        for key in keys {
            if key.localizedCaseInsensitiveContains("opacity") {
                layer.removeAnimation(forKey: key)
            } else if let prop = layer.animation(forKey: key) as? CAPropertyAnimation,
                      prop.keyPath == "opacity" {
                layer.removeAnimation(forKey: key)
            }
        }
    }

    /// True when `view` is attached to `window` and every ancestor up to `window` is unhidden with
    /// combined on-screen opacity above 0.01 (reading presentation layers while an animation runs).
    static func isEffectivelyVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window else { return false }
        var combined = 1.0
        var cursor: UIView? = view
        while let current = cursor, current !== window {
            if current.isHidden || current.layer.isHidden { return false }
            let hasAnims = !(current.layer.animationKeys()?.isEmpty ?? true)
            let op = effectiveOpacity(
                viewAlpha: current.alpha,
                layerOpacity: current.layer.opacity,
                presentationOpacity: current.layer.presentation()?.opacity,
                hasActiveAnimations: hasAnims
            )
            combined *= op
            if combined <= 0.01 { return false }
            cursor = current.superview
        }
        return combined > 0.01
    }

    private struct MatchedSlot {
        var view: UIView?
        var ownerView: UIView?
        var frame: CGRect
    }

    private static func isMutedView(_ view: UIView) -> Bool {
        view.isHidden || view.alpha <= 0.01
    }

    private static func isShownInWindow(_ view: UIView?, window: UIWindow) -> Bool {
        guard let start = view, start.window === window else { return false }
        var cursor: UIView? = start
        while let current = cursor, current !== window {
            if isMutedView(current) { return false }
            cursor = current.superview
        }
        return true
    }

    private static func cleanText(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func accessibilityIdentifier(of obj: NSObject) -> String {
        if let view = obj as? UIView {
            return cleanText(view.accessibilityIdentifier)
        }
        if let element = obj as? UIAccessibilityElement {
            return cleanText(element.accessibilityIdentifier)
        }
        if let item = obj as? UIBarItem {
            return cleanText(item.accessibilityIdentifier)
        }
        if let identifiable = obj as? UIAccessibilityIdentification {
            return cleanText(identifiable.accessibilityIdentifier)
        }
        return ""
    }

    private static func firstDescendantLabel(in obj: NSObject, depth: Int = 0) -> String? {
        let spoken = cleanText(obj.accessibilityLabel)
        if !spoken.isEmpty { return spoken }
        if let label = obj as? UILabel {
            let text = cleanText(label.text)
            if !text.isEmpty { return text }
        }
        guard depth < 8 else { return nil }
        if let elements = obj.accessibilityElements, !elements.isEmpty {
            for case let child as NSObject in elements where child !== obj {
                if let found = firstDescendantLabel(in: child, depth: depth + 1) { return found }
            }
        } else if !obj.isAccessibilityElement {
            let count = obj.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for i in 0..<min(count, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject, child !== obj,
                       let found = firstDescendantLabel(in: child, depth: depth + 1) {
                        return found
                    }
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews where !isMutedView(sub) {
                if let found = firstDescendantLabel(in: sub, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private static func firstDescendantIdentifier(in obj: NSObject, depth: Int = 0) -> String? {
        let own = accessibilityIdentifier(of: obj)
        if !own.isEmpty {
            if depth > 0, let iv = obj as? UIImageView, !iv.isAccessibilityElement,
               let imgID = iv.image?.accessibilityIdentifier, own == cleanText(imgID) {
                // Ignore UIImageView's implicit UIImage identifier fallback inside a control.
            } else {
                return own
            }
        }
        guard depth < 8 else { return nil }
        if let elements = obj.accessibilityElements, !elements.isEmpty {
            for case let child as NSObject in elements where child !== obj {
                if let found = firstDescendantIdentifier(in: child, depth: depth + 1) { return found }
            }
        } else if !obj.isAccessibilityElement {
            let count = obj.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for i in 0..<min(count, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject, child !== obj,
                       let found = firstDescendantIdentifier(in: child, depth: depth + 1) {
                        return found
                    }
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews where !isMutedView(sub) {
                if let found = firstDescendantIdentifier(in: sub, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    /// True if `obj` or any descendant carries the identity of Search, Compose, Back, or More,
    /// ensuring we never fade a container that owns another strip button.
    static func containsOtherStripControl(_ obj: NSObject, depth: Int = 0) -> Bool {
        let id = accessibilityIdentifier(of: obj)
        let label = cleanText(obj.accessibilityLabel)
        if isOtherStripControlIdentity(id: id, label: label) {
            return true
        }
        guard depth < 8 else { return false }
        if let elements = obj.accessibilityElements, !elements.isEmpty {
            for case let child as NSObject in elements where child !== obj {
                if containsOtherStripControl(child, depth: depth + 1) { return true }
            }
        } else if !obj.isAccessibilityElement {
            let count = obj.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for i in 0..<min(count, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject, child !== obj,
                       containsOtherStripControl(child, depth: depth + 1) {
                        return true
                    }
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews where !isMutedView(sub) {
                if containsOtherStripControl(sub, depth: depth + 1) { return true }
            }
        }
        return false
    }

    private static func activeTabBarController(in window: UIWindow, nav: UINavigationController?) -> UITabBarController? {
        if let tbc = nav?.tabBarController { return tbc }
        guard var front = window.rootViewController else { return nil }
        while let presented = front.presentedViewController, !presented.isBeingDismissed {
            front = presented
        }
        var queue: [UIViewController] = [front]
        var seen = 0
        while !queue.isEmpty, seen < 32 {
            seen += 1
            let current = queue.removeFirst()
            if let tbc = current as? UITabBarController { return tbc }
            queue.append(contentsOf: current.children)
        }
        return nil
    }

    private static func navigationBarRoots(in window: UIWindow, nav: UINavigationController?) -> [UIView] {
        var bars: [UIView] = []
        var seen: Set<ObjectIdentifier> = []

        func addBar(_ bar: UINavigationBar?) {
            guard let bar, isShownInWindow(bar, window: window) else { return }
            if seen.insert(ObjectIdentifier(bar)).inserted {
                bars.append(bar)
            }
        }

        addBar(nav?.navigationBar)
        addBar(nav?.navigationController?.navigationBar)
        if let tbc = activeTabBarController(in: window, nav: nav) {
            if #available(iOS 18.0, *) {
                addBar(tbc.selectedTab?.managingTabGroup?.managingNavigationController?.navigationBar)
                addBar((tbc.selectedTab?.viewController as? UINavigationController)?.navigationBar)
            }
            addBar((tbc.selectedViewController as? UINavigationController)?.navigationBar)
        }
        if let rootNav = window.rootViewController as? UINavigationController {
            addBar(rootNav.navigationBar)
        }
        return bars
    }

    private static func stripChromeFallbackRoots(
        in window: UIWindow,
        nav: UINavigationController?,
        band: (minX: CGFloat, maxX: CGFloat)
    ) -> (roots: [UIView], excluded: Set<ObjectIdentifier>) {
        var roots: [UIView] = []
        var rootIDs: Set<ObjectIdentifier> = []
        var excluded: Set<ObjectIdentifier> = []

        func addRoot(_ view: UIView?) {
            guard let v = view, isShownInWindow(v, window: window) else { return }
            let oid = ObjectIdentifier(v)
            guard !excluded.contains(oid), rootIDs.insert(oid).inserted else { return }
            roots.append(v)
        }

        // Exclude pushed/root page content views so fallback never walks SwiftUI content trees.
        if let nav {
            for vc in nav.viewControllers {
                if let cv = vc.viewIfLoaded {
                    excluded.insert(ObjectIdentifier(cv))
                }
            }
            addRoot(nav.viewIfLoaded)
        }

        let tbc = activeTabBarController(in: window, nav: nav)
        if let tbc {
            var selectedVCs: [UIViewController] = []
            if let svc = tbc.selectedViewController { selectedVCs.append(svc) }
            if #available(iOS 18.0, *) {
                if let stvc = tbc.selectedTab?.viewController { selectedVCs.append(stvc) }
                if let mnav = tbc.selectedTab?.managingTabGroup?.managingNavigationController { selectedVCs.append(mnav) }
            }
            let selectedVCIDs = Set(selectedVCs.map(ObjectIdentifier.init))
            let selectedViews = selectedVCs.compactMap(\.viewIfLoaded)
            for child in (tbc.viewControllers ?? []) + tbc.children {
                if selectedVCIDs.contains(ObjectIdentifier(child)) { continue }
                if let cv = child.viewIfLoaded,
                   selectedViews.contains(where: { $0 === cv || $0.isDescendant(of: cv) }) {
                    continue
                }
                var isOtherTab = (tbc.viewControllers ?? []).contains(where: { $0 === child })
                if #available(iOS 18.0, *), !isOtherTab,
                   let activeTab = tbc.selectedTab, let childTab = child.tab, childTab !== activeTab {
                    isOtherTab = true
                }
                if isOtherTab, let cv = child.viewIfLoaded {
                    excluded.insert(ObjectIdentifier(cv))
                }
            }
            excluded.insert(ObjectIdentifier(tbc.tabBar))
            addRoot(tbc.viewIfLoaded)
        }

        let frontView = window.rootViewController?.viewIfLoaded
        for sub in window.subviews where sub !== frontView {
            let sf = sub.convert(sub.bounds, to: window)
            let emptyNonClipping = (sf.width <= 0 || sf.height <= 0) && !sub.clipsToBounds
            if emptyNonClipping || overlapsStripBand(sf, band: band) {
                addRoot(sub)
            }
        }
        if roots.isEmpty, nav == nil, tbc == nil {
            addRoot(frontView)
        }
        return (roots, excluded)
    }

    private static func promoteToOutermostSingleSlotView(
        _ view: UIView,
        controlFrame: CGRect,
        in window: UIWindow
    ) -> UIView {
        var best = view
        var cursor = view.superview
        while let parent = cursor, parent !== window {
            let pf = parent.convert(parent.bounds, to: window)
            if isSingleSlotFrame(pf, matching: controlFrame),
               !containsOtherStripControl(parent) {
                best = parent
                cursor = parent.superview
            } else {
                break
            }
        }
        return best
    }

    private static func findSingleSlotSubview(
        in container: UIView,
        controlFrame: CGRect,
        band: (minX: CGFloat, maxX: CGFloat),
        excluded: Set<ObjectIdentifier>,
        in window: UIWindow
    ) -> UIView? {
        var queue: [(view: UIView, depth: Int)] = [(container, 0)]
        var visited: Set<ObjectIdentifier> = []
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            let oid = ObjectIdentifier(current)
            guard !excluded.contains(oid), !isMutedView(current), visited.insert(oid).inserted else { continue }
            let vf = current.convert(current.bounds, to: window)
            if vf.width > 0, vf.height > 0 {
                guard overlapsStripBand(vf, band: band) else { continue }
                if isSingleSlotFrame(vf, matching: controlFrame), !containsOtherStripControl(current) {
                    return promoteToOutermostSingleSlotView(current, controlFrame: controlFrame, in: window)
                }
            } else if current.clipsToBounds {
                continue
            }
            guard depth < 16 else { continue }
            for sub in current.subviews {
                queue.append((sub, depth + 1))
            }
        }
        return nil
    }

    /// Direct same-parent siblings centered on the picker's slot (never climbs to wider strip ancestors).
    private static func sameSlotStripPlatterSiblings(
        for slotView: UIView,
        controlFrame: CGRect,
        in window: UIWindow
    ) -> [UIView] {
        guard let parent = slotView.superview, parent !== window else { return [] }
        var extras: [UIView] = []
        for sibling in parent.subviews where sibling !== slotView {
            guard !isMutedView(sibling) else { continue }
            let vf = sibling.convert(sibling.bounds, to: window)
            if isSingleSlotFrame(vf, matching: controlFrame), !containsOtherStripControl(sibling) {
                extras.append(sibling)
            }
        }
        return extras
    }

    private static func scanRoots(
        _ roots: [UIView],
        excluded: Set<ObjectIdentifier>,
        band: (minX: CGFloat, maxX: CGFloat),
        in window: UIWindow
    ) -> PickerScan {
        let screenSpace = (window.windowScene?.screen ?? window.screen).coordinateSpace
        var visited: Set<ObjectIdentifier> = []
        var matchedSlots: [MatchedSlot] = []

        func inBand(_ frame: CGRect) -> Bool {
            frame.width > 0 && frame.height > 0 && frame.midX >= band.minX && frame.midX <= band.maxX
        }

        func walkAX(_ obj: NSObject, ownerView: UIView, level: Int) {
            guard level < 32, matchedSlots.count < 8 else { return }
            if let v = obj as? UIView {
                walkView(v, level: level, ownerButton: nil)
                return
            }
            guard visited.insert(ObjectIdentifier(obj)).inserted else { return }
            guard !obj.accessibilityElementsHidden else { return }
            let id = accessibilityIdentifier(of: obj)
            let label = cleanText(obj.accessibilityLabel)
            if isBotPickerIdentity(id: id, label: label) {
                let axFrame = window.convert(obj.accessibilityFrame, from: screenSpace)
                if inBand(axFrame), axFrame.width >= 10, axFrame.height >= 10, axFrame.width <= 120, axFrame.height <= 120 {
                    matchedSlots.append(MatchedSlot(view: nil, ownerView: ownerView, frame: axFrame))
                    return
                }
            }
            if let elements = obj.accessibilityElements, !elements.isEmpty {
                for case let child as NSObject in elements {
                    walkAX(child, ownerView: ownerView, level: level + 1)
                }
                return
            }
            let count = obj.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                for i in 0..<min(count, 32) {
                    if let child = obj.accessibilityElement(at: i) as? NSObject {
                        walkAX(child, ownerView: ownerView, level: level + 1)
                    }
                }
            }
        }

        func walkView(_ view: UIView, level: Int, ownerButton: UIView?) {
            guard level < 32, matchedSlots.count < 8 else { return }
            let oid = ObjectIdentifier(view)
            guard !excluded.contains(oid),
                  !isMutedView(view),
                  visited.insert(oid).inserted else { return }

            let f = view.convert(view.bounds, to: window)
            let hasArea = f.width > 0 && f.height > 0
            if hasArea {
                // Prune any subtree whose frame lies outside the vertical strip band.
                guard overlapsStripBand(f, band: band) else { return }
            } else if view.clipsToBounds {
                return
            }

            let singleSlot = hasArea && inBand(f) && f.width >= 16 && f.height >= 16 && f.width <= 68 && f.height <= 68
            if singleSlot {
                let ownID = cleanText(view.accessibilityIdentifier)
                let ownLabel = cleanText(view.accessibilityLabel)
                let directMatch = isBotPickerIdentity(id: ownID, label: ownLabel)
                let childMatch: Bool = {
                    if directMatch { return true }
                    let childID = firstDescendantIdentifier(in: view)
                    let childLabel = firstDescendantLabel(in: view)
                    return isBotPickerIdentity(id: childID, label: childLabel)
                }()
                if childMatch, !containsOtherStripControl(view) {
                    matchedSlots.append(MatchedSlot(view: view, ownerView: ownerButton ?? view, frame: f))
                    return
                }
            }

            let nextOwner = singleSlot ? view : ownerButton
            for sub in view.subviews {
                walkView(sub, level: level + 1, ownerButton: nextOwner)
            }

            // Ask for accessibility children only on views strictly inside the strip band so SwiftUI
            // content outside the strip never builds an accessibility tree with VoiceOver off.
            guard hasArea, isContainedInStripBand(f, band: band) else { return }
            if let elements = view.accessibilityElements, !elements.isEmpty {
                for case let child as NSObject in elements {
                    walkAX(child, ownerView: nextOwner ?? view, level: level + 1)
                }
            } else {
                let count = view.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for i in 0..<min(count, 32) {
                        if let child = view.accessibilityElement(at: i) as? NSObject {
                            walkAX(child, ownerView: nextOwner ?? view, level: level + 1)
                        }
                    }
                }
            }
        }

        for root in roots {
            walkView(root, level: 0, ownerButton: nil)
        }

        var targets: [UIView] = []
        var ancestors: [UIView] = []

        func recordSingleSlotAncestor(_ view: UIView?) {
            guard let view, view.window === window, !containsOtherStripControl(view) else { return }
            let vf = view.convert(view.bounds, to: window)
            if isSingleSlotHeight(vf) {
                ancestors.append(view)
            }
        }

        for slot in matchedSlots {
            recordSingleSlotAncestor(slot.view)
            recordSingleSlotAncestor(slot.ownerView)
            var resolved: UIView?
            if let v = slot.view, isSingleSlotFrame(v.convert(v.bounds, to: window), matching: slot.frame),
               !containsOtherStripControl(v) {
                resolved = promoteToOutermostSingleSlotView(v, controlFrame: slot.frame, in: window)
            } else if let ov = slot.ownerView {
                let ovFrame = ov.convert(ov.bounds, to: window)
                if isSingleSlotFrame(ovFrame, matching: slot.frame), !containsOtherStripControl(ov) {
                    resolved = promoteToOutermostSingleSlotView(ov, controlFrame: slot.frame, in: window)
                } else {
                    resolved = findSingleSlotSubview(
                        in: ov,
                        controlFrame: slot.frame,
                        band: band,
                        excluded: excluded,
                        in: window
                    )
                }
            }
            if resolved == nil {
                for root in roots {
                    if let found = findSingleSlotSubview(
                        in: root,
                        controlFrame: slot.frame,
                        band: band,
                        excluded: excluded,
                        in: window
                    ) {
                        resolved = found
                        break
                    }
                }
            }
            if let resolved {
                recordSingleSlotAncestor(resolved)
                targets.append(resolved)
                targets.append(contentsOf: sameSlotStripPlatterSiblings(
                    for: resolved,
                    controlFrame: slot.frame,
                    in: window
                ))
            }
        }

        return PickerScan(
            targets: outermostUniqueViews(targets),
            singleSlotAncestors: outermostUniqueViews(ancestors)
        )
    }

    /// Scans the navigation bar holding the vertical strip first (falling back to strip-pruned bar
    /// chrome only if empty) and returns the resolved single-slot picker view(s) plus any single-slot
    /// ancestors observed during the scan.
    static func scanPicker(
        in window: UIWindow?,
        nav: UINavigationController? = nil
    ) -> PickerScan {
        guard let window, let band = stripBand(in: window) else {
            return PickerScan(targets: [], singleSlotAncestors: [])
        }
        let barRoots = navigationBarRoots(in: window, nav: nav)
        if !barRoots.isEmpty {
            let primary = scanRoots(barRoots, excluded: [], band: band, in: window)
            if !primary.targets.isEmpty || !primary.singleSlotAncestors.isEmpty {
                return primary
            }
        }
        let fallback = stripChromeFallbackRoots(in: window, nav: nav, band: band)
        guard !fallback.roots.isEmpty else {
            return PickerScan(targets: [], singleSlotAncestors: [])
        }
        return scanRoots(fallback.roots, excluded: fallback.excluded, band: band, in: window)
    }

    /// Accepts only candidates descending from an allowed ancestor whose current height is at most
    /// one strip slot (never accepting views outside the first scan's single-slot ancestors).
    static func filterUnderSingleSlotAncestors(
        _ candidates: [UIView],
        allowedAncestors: [UIView],
        in window: UIWindow
    ) -> [UIView] {
        let validAncestors = allowedAncestors.filter { ancestor in
            guard ancestor.window === window else { return false }
            let af = ancestor.convert(ancestor.bounds, to: window)
            return isSingleSlotHeight(af)
        }
        guard !validAncestors.isEmpty else { return [] }
        return outermostUniqueViews(candidates.filter { candidate in
            candidate.window === window
                && validAncestors.contains { ancestor in candidate.isDescendant(of: ancestor) }
        })
    }

    /// Resolves targets for the alongside-transition block without re-scanning when `initialScan`
    /// already found the picker. When `initialScan.targets` is empty, searches only inside first-scan
    /// single-slot ancestors so incoming destination chrome (such as More's glass at the same slot)
    /// can never be faded.
    static func resolveAlongsideTargets(
        initialScan: PickerScan,
        in window: UIWindow
    ) -> [UIView] {
        if !initialScan.targets.isEmpty {
            return initialScan.targets.filter {
                $0.window === window && !containsOtherStripControl($0)
            }
        }
        guard let band = stripBand(in: window) else { return [] }
        let validAncestors = initialScan.singleSlotAncestors.filter { ancestor in
            guard ancestor.window === window else { return false }
            let af = ancestor.convert(ancestor.bounds, to: window)
            return isSingleSlotHeight(af)
        }
        guard !validAncestors.isEmpty else { return [] }
        let narrowed = scanRoots(validAncestors, excluded: [], band: band, in: window)
        return filterUnderSingleSlotAncestors(narrowed.targets, allowedAncestors: validAncestors, in: window)
    }

    /// Finds the active tab's rendered single-slot bot picker view(s) in the vertical strip.
    static func pickerViews(
        in window: UIWindow?,
        nav: UINavigationController? = nil
    ) -> [UIView] {
        scanPicker(in: window, nav: nav).targets
    }
}

/// Attached to the Chats root view (and non-Chats Duo tab roots when pushing a composed chat) so
/// pushing a chat on single-column Duo immediately marks the pushed destination with
/// `hidesBottomBarWhenPushed = true`, keeps the root's bot-picker `UIBarButtonItem` in layout while
/// fading its rendered single-slot view smoothly out before the stock bar morph starts (pinning
/// Search and Compose in place and restoring opacity on cancel, dismantle, deactivation, or return
/// to the root), restores the stock tab bar alongside pop transitions if the fallback hid
/// `UITabBarController.isTabBarHidden`, and (in DEBUG when `-vory-motion-probe` is on) hooks the
/// navigation controller's push and pop transition coordinators for `DuoMotionProbe`.
struct DuoChatsRootBarBridge: UIViewControllerRepresentable {
    var active: Bool
    /// When set (non-Chats tabs), activates tab-bar hiding only while a composed chat/group is pushed
    /// on `tab` so ordinary tab pushes (e.g. Settings rows, Bot detail) keep the stock tab bar visible.
    var tab: AppModel.AppTab? = nil

    func makeUIViewController(context: Context) -> Controller { Controller(active: active, tab: tab) }
    func updateUIViewController(_ c: Controller, context: Context) {
        let wasActive = c.active
        c.active = active
        c.appTab = tab
        if wasActive, !active {
            c.restoreHiddenBotPicker()
        }
    }
    static func dismantleUIViewController(_ c: Controller, coordinator: ()) {
        c.restoreHiddenBotPicker()
    }

    final class Controller: UIViewController {
        private struct WeakFadedViewBox {
            weak var view: UIView?
            var originalAlpha: CGFloat
        }

        var active: Bool
        var appTab: AppModel.AppTab?
        private var sawPushedChild = false
        private var fadedPickerViews: [WeakFadedViewBox] = []

        init(active: Bool, tab: AppModel.AppTab? = nil) {
            self.active = active
            self.appTab = tab
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.isHidden = true
            view = v
        }

        /// While a chat has the Chats page to itself (the open Duo upright) the page keeps the tab bar away (`ChatsSplitPage`),
        /// and its list must not bring it back. With the list there the bar belongs back, also where a chat on another tab
        /// took it away.
        private var chatsPageHasTheBar: Bool {
            (appTab == nil || appTab == .chats) && AppModel.shared.chatHasChatsAlone
        }

        private func handlesCurrentPush() -> Bool {
            guard active, !AppModel.shared.barStaysInChat else { return false }
            if let appTab {
                return DuoState.shared.composedPushByTab[appTab] != nil
            }
            return true
        }

        private func recordFadedPickerView(_ target: UIView) {
            let tid = ObjectIdentifier(target)
            if fadedPickerViews.contains(where: { $0.view.map(ObjectIdentifier.init) == tid }) {
                return
            }
            fadedPickerViews.append(WeakFadedViewBox(
                view: target,
                originalAlpha: target.alpha
            ))
        }

        func restoreHiddenBotPicker() {
            let entries = fadedPickerViews
            fadedPickerViews.removeAll()
            guard !entries.isEmpty else { return }
            UIView.performWithoutAnimation {
                for entry in entries {
                    guard let v = entry.view else { continue }
                    v.layer.removeAnimation(forKey: DuoBotPickerLocator.fadeAnimationKey)
                    v.alpha = entry.originalAlpha
                }
            }
        }

        private func restoreDetachedFadedPickerViews() {
            guard !fadedPickerViews.isEmpty else { return }
            var remaining: [WeakFadedViewBox] = []
            UIView.performWithoutAnimation {
                for entry in fadedPickerViews {
                    guard let v = entry.view else { continue }
                    if v.window == nil {
                        v.layer.removeAnimation(forKey: DuoBotPickerLocator.fadeAnimationKey)
                        v.alpha = entry.originalAlpha
                    } else {
                        remaining.append(entry)
                    }
                }
            }
            fadedPickerViews = remaining
        }

        func fadeBotPickerViews(
            _ targets: [UIView],
            animated: Bool,
            in window: UIWindow,
            nav: UINavigationController? = nil
        ) {
            var newlyFaded: [UIView] = []
            for target in targets {
                guard target.window === window else { continue }
                let alreadyModelHidden = target.alpha <= 0.01
                guard !alreadyModelHidden || DuoBotPickerLocator.isEffectivelyVisible(target, in: window) else {
                    continue
                }
                let startOpacity: Float = {
                    if let pres = target.layer.presentation()?.opacity, pres > 0.01 {
                        return min(1, pres)
                    }
                    let modelOp = Float(target.alpha)
                    return modelOp > 0.01 ? min(1, modelOp) : 1
                }()
                recordFadedPickerView(target)
                DuoBotPickerLocator.removeOpacityAnimations(from: target.layer)
                UIView.performWithoutAnimation {
                    target.alpha = 0
                }
                if animated {
                    let anim = CABasicAnimation(keyPath: "opacity")
                    anim.fromValue = startOpacity
                    anim.toValue = Float(0)
                    anim.duration = DuoBotPickerLocator.pushHideDuration
                    anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    anim.isRemovedOnCompletion = true
                    target.layer.add(anim, forKey: DuoBotPickerLocator.fadeAnimationKey)
                }
                newlyFaded.append(target)
            }
            #if DEBUG
            if DuoMotionProbe.isOn {
                DuoMotionProbe.recordPushPickerFaded(newlyFaded.count, views: newlyFaded, nav: nav)
            }
            #endif
        }

        /// Only for a chat or a group, which has the tab bar hidden. Any other page's first button can take over the picker's
        /// own view in the strip, and would stay as invisible as the picker was made.
        private func hideBotPickerForPush(
            pair: (stackVC: UIViewController, nav: UINavigationController),
            pushed: UIViewController,
            animated: Bool
        ) {
            let nav = pair.nav
            guard pair.stackVC === nav.viewControllers.first else { return }
            guard let win = view.window ?? nav.viewIfLoaded?.window,
                  DuoBotPickerLocator.hasVerticalStrip(in: win) else { return }
            let initialScan = DuoBotPickerLocator.scanPicker(in: win, nav: nav)
            #if DEBUG
            if DuoMotionProbe.isOn {
                DuoMotionProbe.recordPushPickerFound(initialScan.targets.count, nav: nav)
            }
            #endif
            let tc = pair.stackVC.transitionCoordinator ?? nav.transitionCoordinator
            if animated, let tc {
                guard !initialScan.targets.isEmpty || !initialScan.singleSlotAncestors.isEmpty else { return }
                let scheduled = tc.animate(alongsideTransition: { [weak self, weak nav, weak pushed] _ in
                    // Read here: by now the pushed page has said whether it hides the tab bar (`DuoTabBarHider`).
                    guard let self, let nav, pushed?.hidesBottomBarWhenPushed == true,
                          let liveWin = self.view.window ?? nav.viewIfLoaded?.window else { return }
                    let targets = DuoBotPickerLocator.resolveAlongsideTargets(
                        initialScan: initialScan,
                        in: liveWin
                    )
                    #if DEBUG
                    if DuoMotionProbe.isOn, initialScan.targets.isEmpty, !targets.isEmpty {
                        DuoMotionProbe.recordPushPickerFound(targets.count, nav: nav)
                    }
                    #endif
                    guard !targets.isEmpty else { return }
                    self.fadeBotPickerViews(targets, animated: true, in: liveWin, nav: nav)
                }, completion: { [weak self] ctx in
                    guard let self else { return }
                    if ctx.isCancelled {
                        self.restoreHiddenBotPicker()
                    } else {
                        self.restoreDetachedFadedPickerViews()
                    }
                })
                if scheduled { return }
            }
            guard pushed.hidesBottomBarWhenPushed, !initialScan.targets.isEmpty else { return }
            fadeBotPickerViews(initialScan.targets, animated: false, in: win, nav: nav)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard active, let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
            let nav = pair.nav
            guard nav.viewControllers.count > 1, let pushed = nav.topViewController, pushed !== pair.stackVC else { return }
            if handlesCurrentPush() {
                sawPushedChild = true
                if !pushed.hidesBottomBarWhenPushed {
                    pushed.hidesBottomBarWhenPushed = true
                }
                #if DEBUG
                if DuoMotionProbe.isOn {
                    DuoMotionProbe.beginTransition(
                        direction: .push,
                        nav: nav,
                        tbc: nav.tabBarController,
                        window: view.window ?? nav.viewIfLoaded?.window
                    )
                }
                #endif
            }
            hideBotPickerForPush(pair: pair, pushed: pushed, animated: animated)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard active || DuoState.shared.isDuo,
                  let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
            let nav = pair.nav
            let returningToRoot = nav.viewControllers.count <= 1 || nav.topViewController === pair.stackVC
            guard returningToRoot else { return }

            restoreHiddenBotPicker()

            if pair.stackVC.hidesBottomBarWhenPushed {
                pair.stackVC.hidesBottomBarWhenPushed = false
            }

            let tc = pair.stackVC.transitionCoordinator ?? nav.transitionCoordinator
            if #available(iOS 18.0, *), !chatsPageHasTheBar, let tbc = nav.tabBarController, tbc.isTabBarHidden {
                let scheduled = tc?.animate(alongsideTransition: { [weak tbc] _ in
                    if let tbc, tbc.isTabBarHidden {
                        tbc.setTabBarHidden(false, animated: false)
                    }
                }, completion: { [weak tbc] ctx in
                    if ctx.isCancelled, let tbc, !tbc.isTabBarHidden {
                        tbc.setTabBarHidden(true, animated: false)
                    }
                }) ?? false
                if !scheduled, tbc.isTabBarHidden {
                    tbc.setTabBarHidden(false, animated: false)
                }
            }

            guard sawPushedChild else { return }
            let resetScheduled = tc?.animate(alongsideTransition: nil) { [weak self] ctx in
                if !ctx.isCancelled {
                    self?.sawPushedChild = false
                }
            } ?? false
            if !resetScheduled {
                sawPushedChild = false
            }
            #if DEBUG
            if DuoMotionProbe.isOn {
                DuoMotionProbe.beginTransition(
                    direction: .pop,
                    nav: nav,
                    tbc: nav.tabBarController,
                    window: view.window ?? nav.viewIfLoaded?.window
                )
            }
            #endif
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard active || DuoState.shared.isDuo,
                  let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
            let nav = pair.nav
            guard nav.transitionCoordinator == nil,
                  nav.viewControllers.count <= 1 || nav.topViewController === pair.stackVC else { return }
            restoreHiddenBotPicker()
            if pair.stackVC.hidesBottomBarWhenPushed {
                pair.stackVC.hidesBottomBarWhenPushed = false
            }
            if #available(iOS 18.0, *), !chatsPageHasTheBar, let tbc = nav.tabBarController, tbc.isTabBarHidden {
                tbc.setTabBarHidden(false, animated: false)
            }
            if let appTab, AppModel.shared.tabAtRoot[appTab] != true {
                AppModel.shared.tabAtRoot[appTab] = true
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard let appTab, DuoState.shared.isDuo,
                  let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
            let nav = pair.nav
            if nav.transitionCoordinator == nil, nav.viewControllers.count > 1,
               AppModel.shared.tabAtRoot[appTab] != false {
                AppModel.shared.tabAtRoot[appTab] = false
            }
        }
    }
}

#if DEBUG
/// DEBUG-only readout (`-vory-strip-image-probe`) reporting whether each UIKit strip control displays
/// an avatar bitmap image (`avatar` / `avatar-layer` / `avatar-hosted` / `bitmap`) or a system symbol (`symbol`).
/// Format per line: `id|label|kind|w,h`, or `none: <reason>`. Verified absent from Release builds by `relgrep`.
@MainActor enum DuoStripImageProbe {
    nonisolated static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-strip-image-probe")

    static func readout(in window: UIWindow, safeArea overrideSafe: EdgeInsets? = nil) -> String {
        let scan = StripItemsFinder.scanStrip(in: window, safeArea: overrideSafe)
        guard !scan.controls.isEmpty else {
            return scan.emptyReason ?? "none: 0 controls"
        }

        var lines: [String] = []
        for found in scan.controls {
            let (kind, size) = classifyControl(found, in: window)
            let id = clean(found.item.id)
            let label = clean(found.item.label)
            let dims = String(format: "%.1f,%.1f", Double(size.width), Double(size.height))
            lines.append("\(id.isEmpty ? "-" : id)|\(label.isEmpty ? "-" : label)|\(kind)|\(dims)")
        }
        return lines.isEmpty ? "none: 0 classified controls" : lines.joined(separator: "\n")
    }

    private static func classifyControl(_ found: StripItemsFinder.FoundControl, in window: UIWindow) -> (kind: String, size: CGSize) {
        if let view = found.view {
            let direct = classify(in: view)
            if direct.kind != "none" { return direct }
            if let owner = found.ownerView, owner !== view {
                let fromOwner = classify(in: owner, window: window, targetFrame: found.item.frame)
                if fromOwner.kind != "none" { return fromOwner }
            }
            if let parent = (found.ownerView ?? view).superview, parent !== window {
                let fromParent = classify(in: parent, window: window, targetFrame: found.item.frame)
                if fromParent.kind != "none" { return fromParent }
            }
            return direct
        }
        if let owner = found.ownerView {
            let fromOwner = classify(in: owner, window: window, targetFrame: found.item.frame)
            if fromOwner.kind != "none" { return fromOwner }
            if let parent = owner.superview, parent !== window {
                let fromParent = classify(in: parent, window: window, targetFrame: found.item.frame)
                if fromParent.kind != "none" { return fromParent }
            }
        }
        return ("none", .zero)
    }

    static func classify(in control: UIView, window: UIWindow? = nil, targetFrame: CGRect? = nil) -> (kind: String, size: CGSize) {
        let matchBand = targetFrame?.insetBy(dx: -4, dy: -4)

        func viewMatchesBand(_ v: UIView) -> Bool {
            guard let window, let matchBand else { return true }
            let vf = v.convert(v.bounds, to: window)
            return !vf.isEmpty && vf.intersects(matchBand)
        }

        var images: [UIImage] = []
        func collectImages(_ v: UIView, _ depth: Int) {
            guard !v.isHidden, v.alpha > 0.01, v.layer.opacity > 0.01, !(v is ReadoutView) else { return }
            if viewMatchesBand(v) {
                if let btn = v as? UIButton {
                    if let img = btn.currentImage { images.append(img) }
                    if let cfgImg = btn.configuration?.image { images.append(cfgImg) }
                }
                if let iv = v as? UIImageView, let img = iv.image {
                    images.append(img)
                }
            }
            guard depth < 16 else { return }
            for sub in v.subviews { collectImages(sub, depth + 1) }
        }
        collectImages(control, 0)

        if let avatar = images.first(where: { !$0.isSymbolImage && $0.renderingMode == .alwaysOriginal && $0.size.width >= 10 && $0.size.height >= 10 }) {
            return ("avatar", avatar.size)
        }
        if let bitmap = images.first(where: { !$0.isSymbolImage && $0.size.width >= 10 && $0.size.height >= 10 }) {
            return ("bitmap", bitmap.size)
        }
        if let symbol = images.first(where: { $0.isSymbolImage }) {
            return ("symbol", symbol.size)
        }
        if let layerSize = cgImageLayerSize(in: control.layer, window: window, matchBand: matchBand, depth: 0) {
            return ("avatar-layer", layerSize)
        }
        if let hostedSize = hostingViewSize(in: control, window: window, matchBand: matchBand, depth: 0) {
            return ("avatar-hosted", hostedSize)
        }
        return ("none", .zero)
    }

    private static func hostingViewSize(in view: UIView, window: UIWindow?, matchBand: CGRect?, depth: Int) -> CGSize? {
        guard !view.isHidden, view.alpha > 0.01, view.layer.opacity > 0.01, !(view is ReadoutView) else { return nil }
        let name = String(describing: type(of: view))
        if name.contains("Hosting"), view.bounds.width >= 10, view.bounds.height >= 10 {
            if let window, let matchBand {
                let vf = view.convert(view.bounds, to: window)
                if vf.intersects(matchBand) { return view.bounds.size }
            } else {
                return view.bounds.size
            }
        }
        guard depth < 16 else { return nil }
        for sub in view.subviews {
            if let found = hostingViewSize(in: sub, window: window, matchBand: matchBand, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func cgImageLayerSize(in layer: CALayer, window: UIWindow?, matchBand: CGRect?, depth: Int) -> CGSize? {
        guard !layer.isHidden, layer.opacity > 0.01 else { return nil }
        if let contents = layer.contents, CFGetTypeID(contents as AnyObject) == CGImage.typeID,
           layer.bounds.width >= 10, layer.bounds.height >= 10 {
            if let window, let matchBand {
                let lf = layer.convert(layer.bounds, to: window.layer)
                if lf.intersects(matchBand) { return layer.bounds.size }
            } else {
                return layer.bounds.size
            }
        }
        guard depth < 14, let subs = layer.sublayers else { return nil }
        for sub in subs {
            if let found = cgImageLayerSize(in: sub, window: window, matchBand: matchBand, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    final class ReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.stripitems.images" } set {} }
        override var accessibilityLabel: String? { get { "Debug strip images" } set {} }
        override var accessibilityValue: String? {
            get { window.map { DuoStripImageProbe.readout(in: $0) } ?? "none: no window" }
            set {}
        }
    }

    struct Readout: UIViewRepresentable {
        func makeUIView(context: Context) -> ReadoutView { ReadoutView() }
        func updateUIView(_ uiView: ReadoutView, context: Context) {}
    }
}

/// DEBUG-only transition and keyboard-expansion timing probe (`-vory-motion-probe`).
/// Records:
/// 1. For push and pop (Back tap and interactive swipe) on closed Duo: transition `start` and `end`,
///    plus the first timestamp when destination strip items and (for pop) the stock tab bar are visible.
///    Exposed on a 1 pt accessibility readout (`debug.motionprobe`).
/// 2. For reply bar expansion: keyboard notification start/duration/curve alongside the bar's own
///    expansion animation start/duration/curve and pill/card heights.
///    Exposed on a 1 pt accessibility readout (`debug.kbexpand`).
/// 3. On the same readout, each time the keyboard goes away (the field's focus then, and whether the bar folds) and each
///    fold (the keyboard's own, or the wait after the focus ended). Kept here, outside any view's state: nothing redraws.
/// Completely excluded from Release builds (`relgrep` verifies zero hits).
@MainActor enum DuoMotionProbe {
    nonisolated static let isOn = DemoMode.given.contains("-vory-motion-probe")

    enum Direction: Sendable {
        case push
        case pop
    }

    struct MotionRecord: Equatable, Sendable {
        var caseName: String
        var start: TimeInterval
        var end: TimeInterval
        var firstItems: TimeInterval?
        var firstTabBar: TimeInterval?
        var tabBarExpected: Bool
        var cancelled: Bool
        var startEpoch: TimeInterval? = nil

        nonisolated var formatted: String {
            let relEnd = max(0, end - start)
            let itemsStr = firstItems.map { String(format: "%.3f", max(0, $0 - start)) } ?? "missing"
            let tabBarStr: String
            if tabBarExpected {
                tabBarStr = firstTabBar.map { String(format: "%.3f", max(0, $0 - start)) } ?? "missing"
            } else {
                tabBarStr = firstTabBar.map { String(format: "%.3f", max(0, $0 - start)) } ?? "hidden"
            }
            let base = String(
                format: "%@|start=0.000|end=%.3f|items=%@|tabbar=%@|canceled=%@",
                caseName,
                relEnd,
                itemsStr,
                tabBarStr,
                cancelled ? "true" : "false"
            )
            if let startEpoch {
                return base + String(format: "|startEpoch=%.3f", startEpoch)
            }
            return base
        }
    }

    struct PushDetailRecord: Equatable, Sendable {
        var start: TimeInterval
        var firstNavItemSet: TimeInterval?
        var firstBarLayout: TimeInterval?
        var lastPickerVisible: TimeInterval?
        var pickerSeen: Int = 0
        var pickerFound: Int = 0
        var faded: Int = 0
        var maxSearchShift: CGFloat? = nil
        var maxComposeShift: CGFloat? = nil

        nonisolated var formatted: String {
            let navSetStr = firstNavItemSet.map { String(format: "%.3f", max(0, $0 - start)) } ?? "missing"
            let barLayoutStr = firstBarLayout.map { String(format: "%.3f", max(0, $0 - start)) } ?? "missing"
            let pickerGoneStr = lastPickerVisible.map { String(format: "%.3f", max(0, $0 - start)) } ?? "0.000"
            let searchShiftStr = maxSearchShift.map { String(format: "%.1f", Double($0)) } ?? "missing"
            let composeShiftStr = maxComposeShift.map { String(format: "%.1f", Double($0)) } ?? "missing"
            return "push-detail|navItemSet=\(navSetStr)|barLayout=\(barLayoutStr)|pickerGone=\(pickerGoneStr)|pickerSeen=\(pickerSeen)|pickerFound=\(pickerFound)|faded=\(faded)|searchShift=\(searchShiftStr)|composeShift=\(composeShiftStr)"
        }
    }

    struct KeyboardExpandRecord: Equatable, Sendable {
        var seq: Int = 0
        var kbStart: TimeInterval = 0
        var kbDuration: TimeInterval = 0
        var kbCurve: Int = -1
        var kbHeight: CGFloat = 0
        var barStart: TimeInterval = 0
        var barDuration: TimeInterval = 0
        var barCurve: Int = -1
        var pillHeight: CGFloat = 0
        var cardHeight: CGFloat = 0

        nonisolated var deltaMs: Double {
            abs(barStart - kbStart) * 1000.0
        }

        nonisolated var formatted: String {
            guard seq > 0 else { return "none" }
            return String(
                format: "seq=%d|kbStart=%.4f|kbDur=%.4f|kbCurve=%d|barStart=%.4f|barDur=%.4f|barCurve=%d|deltaMs=%.2f|pillH=%.1f|cardH=%.1f|kbH=%.1f",
                seq,
                kbStart,
                kbDuration,
                kbCurve,
                barStart,
                barDuration,
                barCurve,
                deltaMs,
                Double(pillHeight),
                Double(cardHeight),
                Double(kbHeight)
            )
        }
    }

    /// The keyboard going away, as the composer's handler met it: what the fold is decided by, and the answer (#845).
    struct KeyboardHideRecord: Equatable, Sendable {
        var at: TimeInterval
        var focused: Bool
        var firstResponder: Bool
        var resigning: Bool
        var refocusing: Bool
        var folds: Bool

        nonisolated var formatted: String {
            func bit(_ on: Bool) -> Int { on ? 1 : 0 }
            return String(format: "at:%.4f", at)
                + ",focused:\(bit(focused)),first:\(bit(firstResponder)),resigning:\(bit(resigning)),refocusing:\(bit(refocusing)),folds:\(bit(folds))"
        }
    }

    /// The card folding to the pill: with the keyboard, or by the wait after the focus ended, and how long after the
    /// last time the keyboard went away.
    struct KeyboardFoldRecord: Equatable, Sendable {
        enum Cause: String, Sendable { case hide, fallback }
        var cause: Cause
        var at: TimeInterval
        var lastHide: TimeInterval?

        nonisolated var formatted: String {
            let after = lastHide.map { String(format: "%.2f", (at - $0) * 1000) } ?? "none"
            return "by:\(cause.rawValue)," + String(format: "at:%.4f", at) + ",afterHideMs:\(after)"
        }
    }

    @MainActor private final class DisplayLinkProxy: NSObject {
        weak var owner: TransitionTracker?
        init(owner: TransitionTracker) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            owner?.sample(now: CACurrentMediaTime())
        }
    }

    @MainActor private final class TransitionTracker {
        private struct WeakViewBox {
            weak var view: UIView?
        }

        let direction: Direction
        var caseName: String
        let startTime: TimeInterval
        let wallStartTime: TimeInterval
        var endTime: TimeInterval?
        var firstItemsTime: TimeInterval?
        var firstTabBarTime: TimeInterval?
        var firstNavItemSetTime: TimeInterval?
        var firstBarLayoutTime: TimeInterval?
        var lastPickerVisibleTime: TimeInterval?
        var pickerSeenCount = 0
        var pickerFoundCount = 0
        var pickerFadedCount = 0
        var pickerVisibleLastSample = false
        var searchInitialFrame: CGRect?
        var composeInitialFrame: CGRect?
        var maxSearchShift: CGFloat?
        var maxComposeShift: CGFloat?
        var rootItemsMorphStarted = false
        var cancelled = false
        weak var window: UIWindow?
        weak var tbc: UITabBarController?
        weak var nav: UINavigationController?
        weak var sourceVC: UIViewController?
        weak var destinationVC: UIViewController?
        private var trackedPickerViews: [WeakViewBox] = []
        private var displayLink: CADisplayLink?
        private let postEndTail: TimeInterval = 1.0

        init(
            direction: Direction,
            caseName: String,
            startTime: TimeInterval,
            wallStartTime: TimeInterval,
            window: UIWindow?,
            tbc: UITabBarController?,
            nav: UINavigationController?
        ) {
            self.direction = direction
            self.caseName = caseName
            self.startTime = startTime
            self.wallStartTime = wallStartTime
            self.window = window
            self.tbc = tbc
            self.nav = nav
            if direction == .push, let nav {
                self.sourceVC = nav.viewControllers.first
                if nav.viewControllers.count > 1 {
                    self.destinationVC = nav.topViewController
                }
            }
            let proxy = DisplayLinkProxy(owner: self)
            let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
            link.add(to: .main, forMode: .common)
            self.displayLink = link
        }

        func addTrackedPickerViews(_ views: [UIView]) {
            var existing = Set(trackedPickerViews.compactMap { $0.view.map(ObjectIdentifier.init) })
            for view in views {
                let oid = ObjectIdentifier(view)
                if existing.insert(oid).inserted {
                    trackedPickerViews.append(WeakViewBox(view: view))
                }
            }
        }

        private static func controlWindowFrame(
            _ found: StripItemsFinder.FoundControl,
            in window: UIWindow
        ) -> CGRect {
            if let v = found.view, v.window === window {
                if DuoBotPickerLocator.hasActiveAnimationInAncestorChain(v, in: window),
                   let pres = v.layer.presentation() {
                    let targetLayer = window.layer.presentation() ?? window.layer
                    let pf = pres.convert(pres.bounds, to: targetLayer)
                    if !pf.isEmpty, pf.minX.isFinite, pf.minY.isFinite, pf.width.isFinite, pf.height.isFinite {
                        return pf
                    }
                }
                return v.convert(v.bounds, to: window)
            }
            return found.item.frame
        }

        func sample(now: TimeInterval) {
            guard let window else {
                stop()
                return
            }
            let scan = StripItemsFinder.scanStrip(in: window)
            if direction == .push {
                if sourceVC == nil, let first = nav?.viewControllers.first {
                    sourceVC = first
                }
                if destinationVC == nil, let nav, nav.viewControllers.count > 1 {
                    destinationVC = nav.topViewController
                }
                if firstNavItemSetTime == nil,
                   DuoMotionProbe.destinationTrailingItemsSet(on: nav, destinationVC: destinationVC) {
                    firstNavItemSetTime = now
                }
                if firstBarLayoutTime == nil,
                   DuoMotionProbe.navigationBarLaidOutTrailing(in: nav?.navigationBar, controls: scan.controls) {
                    firstBarLayoutTime = now
                }

                // Track Search and Compose window frames before the stock morph starts (or before root items leave).
                let hasDestinationItem = DuoMotionProbe.anyDestinationPushItemPresent(controls: scan.controls)
                    || firstBarLayoutTime != nil
                    || firstItemsTime != nil
                let searchControl = scan.controls.first {
                    DuoBotPickerLocator.isSearchIdentity(id: $0.item.id, label: $0.item.label)
                }
                let composeControl = scan.controls.first {
                    DuoBotPickerLocator.isComposeIdentity(id: $0.item.id, label: $0.item.label)
                }
                if !rootItemsMorphStarted {
                    if hasDestinationItem {
                        rootItemsMorphStarted = true
                    } else {
                        if let searchControl {
                            let f = Self.controlWindowFrame(searchControl, in: window)
                            if let base = searchInitialFrame {
                                let shift = DuoBotPickerLocator.frameShift(from: base, to: f)
                                maxSearchShift = max(maxSearchShift ?? 0, shift)
                            } else {
                                searchInitialFrame = f
                                maxSearchShift = 0
                            }
                        } else if searchInitialFrame != nil {
                            rootItemsMorphStarted = true
                        }
                        if !rootItemsMorphStarted {
                            if let composeControl {
                                let f = Self.controlWindowFrame(composeControl, in: window)
                                if let base = composeInitialFrame {
                                    let shift = DuoBotPickerLocator.frameShift(from: base, to: f)
                                    maxComposeShift = max(maxComposeShift ?? 0, shift)
                                } else {
                                    composeInitialFrame = f
                                    maxComposeShift = 0
                                }
                            } else if composeInitialFrame != nil {
                                rootItemsMorphStarted = true
                            }
                        }
                    }
                }

                let matchingControls = scan.controls.filter {
                    DuoBotPickerLocator.isBotPickerIdentity(id: $0.item.id, label: $0.item.label)
                }
                if let match = matchingControls.first,
                   let candidate = match.view ?? match.ownerView {
                    let candidateFrame = candidate.convert(candidate.bounds, to: window)
                    if DuoBotPickerLocator.matchesPickerViewFrame(candidateFrame, controlFrame: match.item.frame) {
                        addTrackedPickerViews([candidate])
                    }
                }
                let trackedAnimatingOpacityVisible = trackedPickerViews.compactMap(\.view).contains { v in
                    v.window === window
                        && DuoBotPickerLocator.hasActiveAnimationInAncestorChain(v, in: window)
                        && DuoBotPickerLocator.isEffectivelyVisible(v, in: window)
                }
                let pickerVisible = !matchingControls.isEmpty || trackedAnimatingOpacityVisible
                pickerVisibleLastSample = pickerVisible
                if pickerVisible {
                    pickerSeenCount += 1
                    lastPickerVisibleTime = now
                }
            }
            if firstItemsTime == nil, DuoMotionProbe.destinationItemsPresent(direction: direction, controls: scan.controls) {
                firstItemsTime = now
            }
            if direction == .pop, firstTabBarTime == nil, DuoMotionProbe.tabBarPresent(in: window, tbc: tbc, controls: scan.controls) {
                firstTabBarTime = now
            }
            publish()
            if let end = endTime {
                let doneItems = firstItemsTime != nil
                let doneTabBar = (direction == .push) || (firstTabBarTime != nil)
                let doneDetail = (direction != .push) || (firstNavItemSetTime != nil && firstBarLayoutTime != nil && !pickerVisibleLastSample)
                if (doneItems && doneTabBar && doneDetail) || (now - end >= postEndTail) {
                    stop()
                }
            }
        }

        func finish(cancelled: Bool) {
            self.cancelled = cancelled
            let now = CACurrentMediaTime()
            // Sample synchronously right at transition end before stamping endTime so controls
            // already present when the transition finishes record `<= end`.
            if !cancelled {
                sample(now: now)
                if direction == .pop {
                    DuoMotionProbe.recordsByCase.removeValue(forKey: "push")
                    DuoMotionProbe.pushDetail = nil
                    DuoMotionProbe.lastPushNav = nil
                }
            }
            endTime = max(now, startTime)
            publish()
            let doneItems = cancelled || firstItemsTime != nil
            let doneTabBar = cancelled || (direction == .push) || (firstTabBarTime != nil)
            let doneDetail = cancelled || (direction != .push) || (firstNavItemSetTime != nil && firstBarLayoutTime != nil && !pickerVisibleLastSample)
            if doneItems && doneTabBar && doneDetail {
                stop()
            }
        }

        func publish() {
            let record = MotionRecord(
                caseName: caseName,
                start: startTime,
                end: endTime ?? CACurrentMediaTime(),
                firstItems: firstItemsTime,
                firstTabBar: firstTabBarTime,
                tabBarExpected: direction == .pop,
                cancelled: cancelled,
                startEpoch: wallStartTime
            )
            DuoMotionProbe.recordsByCase[caseName] = record
            if direction == .push {
                DuoMotionProbe.pushDetail = PushDetailRecord(
                    start: startTime,
                    firstNavItemSet: firstNavItemSetTime,
                    firstBarLayout: firstBarLayoutTime,
                    lastPickerVisible: lastPickerVisibleTime,
                    pickerSeen: pickerSeenCount,
                    pickerFound: pickerFoundCount,
                    faded: pickerFadedCount,
                    maxSearchShift: maxSearchShift,
                    maxComposeShift: maxComposeShift
                )
            }
        }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
            if DuoMotionProbe.activeTracker === self {
                DuoMotionProbe.activeTracker = nil
            }
        }
    }

    private static var recordsByCase: [String: MotionRecord] = [:]
    private static var pushDetail: PushDetailRecord?
    private static var activeTracker: TransitionTracker?
    private static weak var lastPushNav: UINavigationController?
    private static var trackedCoordinatorID: ObjectIdentifier?
    private static var keyboardRecord = KeyboardExpandRecord()
    private static var keyboardHides: [KeyboardHideRecord] = []
    private static var keyboardFolds: [KeyboardFoldRecord] = []

    static var activePushStartTime: TimeInterval? {
        guard let tracker = activeTracker, tracker.direction == .push else { return nil }
        return tracker.startTime
    }

    static func reset() {
        activeTracker?.stop()
        activeTracker = nil
        lastPushNav = nil
        trackedCoordinatorID = nil
        recordsByCase.removeAll()
        pushDetail = nil
        keyboardRecord = KeyboardExpandRecord()
        keyboardHides.removeAll()
        keyboardFolds.removeAll()
    }

    static func recordPushPickerFound(_ count: Int, nav: UINavigationController?) {
        guard isOn else { return }
        if let tracker = activeTracker, tracker.direction == .push,
           (nav == nil || tracker.nav === nav) {
            tracker.pickerFoundCount = count
            tracker.publish()
        } else if var detail = pushDetail, (nav == nil || lastPushNav === nav) {
            detail.pickerFound = count
            pushDetail = detail
        }
    }

    static func recordPushPickerFaded(_ count: Int, views: [UIView] = [], nav: UINavigationController?) {
        guard isOn else { return }
        if let tracker = activeTracker, tracker.direction == .push,
           (nav == nil || tracker.nav === nav) {
            tracker.pickerFadedCount += count
            if !views.isEmpty {
                tracker.addTrackedPickerViews(views)
            }
            tracker.publish()
        } else if var detail = pushDetail, (nav == nil || lastPushNav === nav) {
            detail.faded += count
            pushDetail = detail
        }
    }

    static func beginTransition(
        direction: Direction,
        nav: UINavigationController?,
        tbc: UITabBarController?,
        window: UIWindow?
    ) {
        guard isOn else { return }
        let tc = nav?.transitionCoordinator ?? nav?.topViewController?.transitionCoordinator
        if let tc {
            let oid = ObjectIdentifier(tc)
            if trackedCoordinatorID == oid { return }
            trackedCoordinatorID = oid
        }
        activeTracker?.stop()

        let resolvedWindow = window ?? nav?.viewIfLoaded?.window ?? tbc?.viewIfLoaded?.window
        let resolvedTBC = tbc ?? nav?.tabBarController ?? resolvedWindow.flatMap { findTabBarController(in: $0) }
        let interactive = tc?.initiallyInteractive ?? tc?.isInteractive ?? false
        let caseName: String
        switch direction {
        case .push:
            caseName = "push"
            pushDetail = nil
            lastPushNav = nav
            recordsByCase.removeValue(forKey: "pop-back")
            recordsByCase.removeValue(forKey: "pop-swipe")
        case .pop:
            caseName = interactive ? "pop-swipe" : "pop-back"
        }

        let start = CACurrentMediaTime()
        let wallStart = Date().timeIntervalSince1970
        let tracker = TransitionTracker(
            direction: direction,
            caseName: caseName,
            startTime: start,
            wallStartTime: wallStart,
            window: resolvedWindow,
            tbc: resolvedTBC,
            nav: nav
        )
        activeTracker = tracker
        tracker.sample(now: start)

        if let tc {
            tc.animate(alongsideTransition: { _ in
                if direction == .pop, tc.isInteractive || tc.initiallyInteractive, tracker.caseName != "pop-swipe" {
                    tracker.caseName = "pop-swipe"
                }
                tracker.sample(now: CACurrentMediaTime())
            }, completion: { ctx in
                if direction == .pop, ctx.initiallyInteractive, tracker.caseName != "pop-swipe" {
                    tracker.caseName = "pop-swipe"
                }
                tracker.finish(cancelled: ctx.isCancelled)
                if let oid = trackedCoordinatorID, oid == ObjectIdentifier(tc) {
                    trackedCoordinatorID = nil
                }
            })
        } else {
            tracker.finish(cancelled: false)
        }
    }

    static func recordKeyboardExpand(
        kbStart: TimeInterval,
        kbDuration: TimeInterval,
        kbCurve: Int,
        kbHeight: CGFloat,
        barStart: TimeInterval,
        barDuration: TimeInterval,
        barCurve: Int
    ) {
        guard isOn else { return }
        keyboardRecord.seq += 1
        keyboardRecord.kbStart = kbStart
        keyboardRecord.kbDuration = kbDuration
        keyboardRecord.kbCurve = kbCurve
        keyboardRecord.kbHeight = kbHeight
        keyboardRecord.barStart = barStart
        keyboardRecord.barDuration = barDuration
        keyboardRecord.barCurve = barCurve
    }

    static func recordKeyboardHide(focused: Bool, firstResponder: Bool, resigning: Bool, refocusing: Bool, folds: Bool) {
        guard isOn else { return }
        keyboardHides.append(.init(at: CACurrentMediaTime(), focused: focused, firstResponder: firstResponder,
                                   resigning: resigning, refocusing: refocusing, folds: folds))
    }

    static func recordKeyboardFold(_ cause: KeyboardFoldRecord.Cause) {
        guard isOn else { return }
        keyboardFolds.append(.init(cause: cause, at: CACurrentMediaTime(), lastHide: keyboardHides.last?.at))
    }

    static func recordComposerHeight(_ height: CGFloat, collapsed: Bool) {
        guard isOn, height > 0 else { return }
        if collapsed {
            keyboardRecord.pillHeight = height
        } else {
            keyboardRecord.cardHeight = max(keyboardRecord.cardHeight, height)
        }
    }

    static func motionReadout() -> String {
        let order = ["push", "pop-back", "pop-swipe"]
        var lines: [String] = []
        for key in order {
            if let rec = recordsByCase[key] {
                lines.append(rec.formatted)
            }
        }
        for (key, rec) in recordsByCase where !order.contains(key) {
            lines.append(rec.formatted)
        }
        if let pushDetail {
            lines.append(pushDetail.formatted)
        }
        return lines.isEmpty ? "none" : lines.joined(separator: "\n")
    }

    static func keyboardReadout() -> String {
        keyboardReadout(expand: keyboardRecord, hides: keyboardHides, folds: keyboardFolds)
    }

    /// The expansion's line as it always was, then the hides and the folds, numbered from 1, once there are any.
    nonisolated static func keyboardReadout(expand: KeyboardExpandRecord, hides: [KeyboardHideRecord], folds: [KeyboardFoldRecord]) -> String {
        guard !hides.isEmpty || !folds.isEmpty else { return expand.formatted }
        var parts = [expand.formatted, "hides=\(hides.count)"]
        for (n, hide) in hides.enumerated() { parts.append("hide\(n + 1)=\(hide.formatted)") }
        parts.append("folds=\(folds.count)")
        for (n, fold) in folds.enumerated() { parts.append("fold\(n + 1)=\(fold.formatted)") }
        return parts.joined(separator: "|")
    }

    private static func destinationTrailingItemsSet(
        on nav: UINavigationController?,
        destinationVC: UIViewController?
    ) -> Bool {
        let target: UIViewController?
        if let destinationVC {
            target = destinationVC
        } else if let nav, nav.viewControllers.count > 1 {
            target = nav.topViewController
        } else {
            target = nil
        }
        guard let item = target?.navigationItem else { return false }
        if let right = item.rightBarButtonItems, !right.isEmpty { return true }
        if item.trailingItemGroups.contains(where: { !$0.barButtonItems.isEmpty }) { return true }
        if let pinned = item.pinnedTrailingGroup, !pinned.barButtonItems.isEmpty { return true }
        return false
    }

    private static func navigationBarLaidOutTrailing(
        in navBar: UINavigationBar?,
        controls: [StripItemsFinder.FoundControl]
    ) -> Bool {
        if controls.contains(where: { $0.item.id == "chat.more" || $0.item.label == "Chat options" }) {
            return true
        }
        guard let navBar else { return false }
        return viewTreeHasLaidOutMore(navBar, depth: 0)
    }

    private static func viewTreeHasLaidOutMore(_ view: UIView, depth: Int) -> Bool {
        guard depth < 20, !view.isHidden else { return false }
        let id = (view.accessibilityIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (view.accessibilityLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if (id == "chat.more" || label == "Chat options"),
           view.bounds.width >= 10, view.bounds.height >= 10 {
            return true
        }
        for sub in view.subviews {
            if viewTreeHasLaidOutMore(sub, depth: depth + 1) { return true }
        }
        return false
    }

    private static func anyDestinationPushItemPresent(controls: [StripItemsFinder.FoundControl]) -> Bool {
        controls.contains { found in
            let id = found.item.id
            let label = found.item.label
            return id == "BackButton" || id == "chat.back" || label == "Back"
                || id == "chat.more" || label == "Chat options"
        }
    }

    private static func destinationItemsPresent(direction: Direction, controls: [StripItemsFinder.FoundControl]) -> Bool {
        let items = controls.map(\.item)
        switch direction {
        case .push:
            let hasBack = items.contains {
                $0.id == "BackButton" || $0.id == "chat.back" || $0.label == "Back"
            }
            let hasMore = items.contains {
                $0.id == "chat.more" || $0.label == "Chat options"
            }
            return hasBack && hasMore
        case .pop:
            let hasSearch = items.contains { $0.id == "chats.search" || $0.label == "Search" }
            let hasBot = items.contains { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") }
            let hasCompose = items.contains { $0.id == "chats.new" || $0.label == "New Chat" }
            return hasSearch && hasBot && hasCompose
        }
    }

    private static func tabBarPresent(
        in window: UIWindow,
        tbc: UITabBarController?,
        controls: [StripItemsFinder.FoundControl]
    ) -> Bool {
        guard let tbc = tbc ?? findTabBarController(in: window) else { return false }
        guard DuoTabBarHider.tabBarVisiblyOnScreen(tbc) else { return false }
        let titles: Set<String> = ["Home", "Chats", "Bots", "Settings", "More", "Files", "Sessions", "Tasks", "Board", "Approvals", "System", "Projects", "Status"]
        let tabHits = controls.filter { titles.contains($0.item.label) }
        return tabHits.count >= 2
    }

    private static func findTabBarController(in window: UIWindow) -> UITabBarController? {
        guard let root = window.rootViewController else { return nil }
        var queue: [UIViewController] = [root]
        var seen = 0
        while !queue.isEmpty, seen < 64 {
            seen += 1
            let vc = queue.removeFirst()
            if let tbc = vc as? UITabBarController { return tbc }
            queue.append(contentsOf: vc.children)
        }
        return nil
    }

    /// Attached to `ConversationView` only when `-vory-motion-probe` is enabled so both push and pop
    /// transitions are hooked directly from the pushed view controller's transition coordinator.
    struct DestinationObserver: UIViewControllerRepresentable {
        func makeUIViewController(context: Context) -> Controller { Controller() }
        func updateUIViewController(_ uiViewController: Controller, context: Context) {}

        final class Controller: UIViewController {
            override func loadView() {
                let v = UIView()
                v.isUserInteractionEnabled = false
                v.isHidden = true
                view = v
            }

            override func viewWillAppear(_ animated: Bool) {
                super.viewWillAppear(animated)
                guard let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
                if pair.nav.viewControllers.count > 1 {
                    DuoMotionProbe.beginTransition(
                        direction: .push,
                        nav: pair.nav,
                        tbc: pair.nav.tabBarController,
                        window: view.window ?? pair.nav.viewIfLoaded?.window
                    )
                }
            }

            override func viewWillDisappear(_ animated: Bool) {
                super.viewWillDisappear(animated)
                guard let pair = DuoTabBarHider.nearestNavStackChild(from: self) else { return }
                let popping = pair.stackVC.isMovingFromParent
                    || !pair.nav.viewControllers.contains(where: { $0 === pair.stackVC })
                    || pair.nav.viewControllers.count <= 1
                if popping {
                    DuoMotionProbe.beginTransition(
                        direction: .pop,
                        nav: pair.nav,
                        tbc: pair.nav.tabBarController,
                        window: view.window ?? pair.nav.viewIfLoaded?.window
                    )
                }
            }
        }
    }

    final class MotionReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.motionprobe" } set {} }
        override var accessibilityLabel: String? { get { "Debug motion probe" } set {} }
        override var accessibilityValue: String? {
            get { DuoMotionProbe.motionReadout() }
            set {}
        }
    }

    struct MotionReadout: UIViewRepresentable {
        func makeUIView(context: Context) -> MotionReadoutView { MotionReadoutView() }
        func updateUIView(_ uiView: MotionReadoutView, context: Context) {}
    }

    final class KeyboardReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.kbexpand" } set {} }
        override var accessibilityLabel: String? { get { "Debug keyboard expand probe" } set {} }
        override var accessibilityValue: String? {
            get { DuoMotionProbe.keyboardReadout() }
            set {}
        }
    }

    struct KeyboardReadout: UIViewRepresentable {
        func makeUIView(context: Context) -> KeyboardReadoutView { KeyboardReadoutView() }
        func updateUIView(_ uiView: KeyboardReadoutView, context: Context) {}
    }

    final class TabReadoutView: UIView {
        var tabRaw: String = ""
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.motionprobe.tab" } set {} }
        override var accessibilityLabel: String? { get { "Debug selected tab" } set {} }
        override var accessibilityValue: String? {
            get { tabRaw }
            set {}
        }
    }

    struct TabReadout: UIViewRepresentable {
        var tab: AppModel.AppTab
        func makeUIView(context: Context) -> TabReadoutView {
            let v = TabReadoutView()
            v.tabRaw = tab.rawValue
            return v
        }
        func updateUIView(_ uiView: TabReadoutView, context: Context) {
            uiView.tabRaw = tab.rawValue
        }
    }
}

/// DEBUG-only test hook (`-vory-usage-mid-push <seconds>`) that schedules one mid-push `ChatSession.usage`
/// change after the configured delay from push start on the closed Duo vertical strip, changing the context
/// percent to a different digit count (e.g. 9 -> 12 or 12 -> 9). Completely excluded from Release builds.
@MainActor enum DuoUsageMidPushHook {
    nonisolated static let delaySeconds: TimeInterval? = {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-vory-usage-mid-push"),
              args.indices.contains(idx + 1),
              let val = Double(args[idx + 1]),
              val >= 0,
              val.isFinite else {
            return nil
        }
        return val
    }()
    nonisolated static var isOn: Bool { delaySeconds != nil }

    struct LandingRecord: Equatable, Sendable {
        var seq: Int
        var push: String
        var at: TimeInterval
        var chatAt: TimeInterval
        var oldPercent: Int?
        var newPercent: Int

        nonisolated var formatted: String {
            let oldStr = oldPercent.map(String.init) ?? "nil"
            return String(
                format: "seq=%d|push=%@|at=%.3f|chatAt=%.3f|old=%@|new=%d",
                seq,
                push,
                at,
                chatAt,
                oldStr,
                newPercent
            )
        }
    }

    private struct PendingPush {
        let resolveChat: @MainActor () -> ChatSession?
        var chatFirstSeenAt: TimeInterval?
    }

    private static var nextToken = 0
    private static var pendingPushes: [Int: PendingPush] = [:]
    private static var landingSeq = 0
    private static var lastLanding: LandingRecord?

    nonisolated static func nextPercent(from old: Int?) -> Int {
        guard let old else { return 12 }
        return old < 10 ? 12 : 9
    }

    static func cancelPending(token: Int) {
        pendingPushes.removeValue(forKey: token)
    }

    @discardableResult
    static func schedulePushLanding(
        pushName: String,
        resolveChat: @escaping @MainActor () -> ChatSession?
    ) -> Int? {
        guard let delay = delaySeconds else { return nil }
        nextToken &+= 1
        let token = nextToken
        let pushStart = DuoMotionProbe.activePushStartTime ?? CACurrentMediaTime()
        let elapsed = max(0, CACurrentMediaTime() - pushStart)
        let firstSeen: TimeInterval? = resolveChat() != nil ? elapsed : nil
        pendingPushes[token] = PendingPush(resolveChat: resolveChat, chatFirstSeenAt: firstSeen)
        let remaining = max(0, delay - elapsed)
        if firstSeen == nil, remaining > 0.005 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) {
                MainActor.assumeIsolated {
                    Self.pollChatArrival(token: token, pushStart: pushStart, delay: delay)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
            MainActor.assumeIsolated {
                Self.attemptLanding(token: token, pushName: pushName, pushStart: pushStart)
            }
        }
        return token
    }

    private static func pollChatArrival(
        token: Int,
        pushStart: TimeInterval,
        delay: TimeInterval
    ) {
        guard var pending = pendingPushes[token], pending.chatFirstSeenAt == nil else { return }
        let at = max(0, CACurrentMediaTime() - pushStart)
        if pending.resolveChat() != nil {
            pending.chatFirstSeenAt = at
            pendingPushes[token] = pending
            return
        }
        if at + 0.005 < delay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) {
                MainActor.assumeIsolated {
                    Self.pollChatArrival(token: token, pushStart: pushStart, delay: delay)
                }
            }
        }
    }

    private static func attemptLanding(
        token: Int,
        pushName: String,
        pushStart: TimeInterval
    ) {
        guard let pending = pendingPushes[token] else { return }
        let now = CACurrentMediaTime()
        let at = max(0, now - pushStart)
        guard let chat = pending.resolveChat() else {
            // Composed pushes and unopened stored chats create their ChatSession asynchronously in
            // open(); retry briefly so a short delay lands as soon as the chat exists during the push.
            if at < 1.5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) {
                    MainActor.assumeIsolated {
                        Self.attemptLanding(token: token, pushName: pushName, pushStart: pushStart)
                    }
                }
            } else {
                pendingPushes.removeValue(forKey: token)
            }
            return
        }
        let chatAt = pending.chatFirstSeenAt ?? at
        pendingPushes.removeValue(forKey: token)

        let oldPct = chat.contextFill.percent
        let newPct = nextPercent(from: oldPct)
        var updated = chat.usage ?? Usage(
            model: chat.modelName.isEmpty ? "demo/assistant" : chat.modelName,
            contextUsed: newPct * 2_000,
            contextMax: 200_000,
            contextPercent: newPct,
            contextEstimated: false
        )
        let maxTokens = max(updated.contextMax ?? 200_000, 100_000)
        updated.contextMax = maxTokens
        updated.contextUsed = maxTokens * newPct / 100
        updated.contextPercent = newPct
        chat.usage = updated

        landingSeq += 1
        lastLanding = LandingRecord(
            seq: landingSeq,
            push: pushName,
            at: at,
            chatAt: chatAt,
            oldPercent: oldPct,
            newPercent: newPct
        )
        let oldStr = oldPct.map(String.init) ?? "nil"
        print("USAGE_MID_PUSH landed push=\(pushName) at=\(String(format: "%.3f", at)) chatAt=\(String(format: "%.3f", chatAt)) old=\(oldStr) new=\(newPct)")
    }

    static func readout() -> String {
        lastLanding?.formatted ?? "none"
    }

    final class ReadoutView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityRespondsToUserInteraction = false
        }
        required init?(coder: NSCoder) { nil }
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.usagemidpush" } set {} }
        override var accessibilityLabel: String? { get { "Debug usage mid push" } set {} }
        override var accessibilityValue: String? {
            get { DuoUsageMidPushHook.readout() }
            set {}
        }
    }

    struct Readout: UIViewRepresentable {
        func makeUIView(context: Context) -> ReadoutView { ReadoutView() }
        func updateUIView(_ uiView: ReadoutView, context: Context) {}
    }
}
#endif
#endif
