import SwiftUI
import VoryCore

/// The Chats tab on iOS: the chat list and the open chat as the two columns of a split view.
/// On a wide window (iPad, the open iPhone Duo on its side) they stand side by side, like Mail;
/// on the open Duo upright the list stands over the chat and goes away as one is chosen; on a
/// narrow window (any phone, the closed Duo, a narrow iPad window) there is one column and the
/// chat is pushed over the list, as it always was.
///
/// The detail path lives in `AppModel.chatPath`, so collapsing and expanding keep the open
/// chat, and `ChatNavigation` (shared with the Mac) decides what selecting a row does to it.
struct ChatsSplitPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.wideLayout) private var wide
    @Environment(\.chatsSplit) private var chatsSplit
    /// The list stands over the chat: the open Duo upright.
    private var listOverlays: Bool { chatsSplit && !wide }
    @Environment(\.reservedRegions) private var regions
    @State private var columns = NavigationSplitViewVisibility.doubleColumn
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    /// `-vory-path-probe` (#831): a name for this page's own state, made once when SwiftUI makes the state. A new name
    /// in the probe's `page appear` notes means the page was made again, its state with it; the same name means it
    /// only appeared again.
    @State private var probeName = String(UUID().uuidString.prefix(6))
    #endif
    /// The columns as they stood when the scene went into the background in a split, kept until it is active again. In the
    /// background the system lays the scene out for its snapshot at its own compact size class (the open Duo on its
    /// side), the split view collapses there, and it came back showing the chat alone, the list column gone (#537). For
    /// that trip the split view's writes are let go. The hold goes once the scene is active, whichever branch is on
    /// screen then, and the page's own columns are put back only on a return to a split of the same kind, the list beside
    /// the chat or over it. Folded closed while away, the return is narrow: the hold outlived the split branch and dropped
    /// the next wide window's sidebar button (58). While nothing is held (a narrowed iPad window, a turn, the sidebar
    /// button) every write is taken.
    @State private var columnsBeforeBackground: HeldColumns?
    private var columnsBinding: Binding<NavigationSplitViewVisibility> {
        Binding(get: { columns }, set: { new in
            guard Self.takesSplitWrite(held: columnsBeforeBackground), !firstHideGivesWay(new) else { return }
            columns = new
            takeFirstAnswer(new)
        })
    }
    /// Until when the split view on screen still owes its first answer to the columns it was made with; nil once that came.
    /// It is made with the list there, and a moment later it writes "all". A chat that opened in between (a link from
    /// Home, a launch into a chat) had put the list away already, and that write stood the list over it. A button tapped
    /// later writes "all" as well, and that one is the person's: so one answer only, and only right after it was made.
    @State private var firstAnswerDue: ContinuousClock.Instant?
    /// The split view on screen has appeared before: coming back to the tab doesn't make it again.
    @State private var splitMade = false
    /// The split view's leading edge in the window (a bar down the leading side moves it in).
    @State private var leading: CGFloat = 0

    /// The list's column: 380 pt where the window is wide enough for both columns at that (the
    /// iPad, the open Duo in landscape), narrower where it isn't. Over the chat (the open Duo
    /// upright, 669 pt) 340 pt, which leaves room beside it to tap the list away.
    /// With a fold up the window (the open Duo half open like a book) the list ends at the
    /// fold instead, so the fold is the line between the list and the chat rather than running
    /// through the chat (Duo stage 2, `ReservedRegions.listWidth`).
    private var listWidth: (min: CGFloat, ideal: CGFloat) {
        Self.listWidth(overlays: listOverlays, window: windowGeometry.bounds.width, atFold: regions.listWidth(leading: leading, range: 280...480))
    }

    /// The model's path as a binding: the list selects into it, the detail stack shows it. `writer` names who holds
    /// this binding ("split-list", "split-detail" or "stack"), for the probe's note on each write; Release ignores it.
    private func chatPath(_ writer: String) -> Binding<NavigationPath> {
        #if DEBUG
        return Binding(get: { model.chatPath }, set: {
            ChatPathProbe.shared.note("write \(writer) \(model.chatPath.count)->\($0.count) mw \(model.wideLayout ? "yes" : "no")")
            model.chatPath = $0
        })
        #else
        return Binding(get: { model.chatPath }, set: { model.chatPath = $0 })
        #endif
    }

    var body: some View {
        page
            #if DEBUG
            .onAppear { ChatPathProbe.shared.note("page appear \(probeName)") }
            #endif
            // On the page, not the split branch: the hold goes on the return whichever branch is on screen (58).
            .onChange(of: scenePhase) { _, phase in
                take(Self.columnsOnPhase(phase, split: chatsSplit, overlays: listOverlays, pathEmpty: model.chatPath.isEmpty,
                                         columns: columns, held: columnsBeforeBackground))
            }
            // The list starts or stops standing over the chat (a turn, or the page coming up upright). Not as the page comes
            // up with the list beside the chat: one the person hid stays hidden.
            .onChange(of: listOverlays, initial: true) { was, overlays in
                let want = Self.columnsFor(overlays: overlays, pathEmpty: model.chatPath.isEmpty)
                model.chatsListShows = overlays && want != .detailOnly
                guard was || overlays else { return }
                if columns != want { columns = want }
            }
            .onChange(of: columns) { _, c in model.chatsListShows = listOverlays && c != .detailOnly }
            // A chat chosen, or the open one closed, while the list stands over it.
            .onChange(of: model.chatsRowChosen) { _, _ in overlayFollowsPath() }
            .onChange(of: model.chatPath.isEmpty) { _, _ in overlayFollowsPath() }
            #if DEBUG
            .onChange(of: columns, initial: true) { _, c in ChatPathProbe.shared.columns = Self.columnsName(c) }
            #endif
    }

    private func take(_ next: (columns: NavigationSplitViewVisibility, held: HeldColumns?)) {
        if next.held != columnsBeforeBackground { columnsBeforeBackground = next.held }
        if next.columns != columns { columns = next.columns }
    }

    /// A write by the split view. The first one that shows the list ends the wait; with a chat open the list goes again,
    /// on the next turn, once the split view is through with its own change.
    private func takeFirstAnswer(_ answer: NavigationSplitViewVisibility) {
        guard let due = firstAnswerDue, answer != .detailOnly else { return }
        firstAnswerDue = nil
        guard Self.firstAnswerYields(answer, inTime: ContinuousClock.now < due, overlays: listOverlays, pathEmpty: model.chatPath.isEmpty) else { return }
        Task { @MainActor in overlayFollowsPath() }
    }

    /// As it's made, the split view may put the list away by itself. With nothing open that isn't taken in the first second, and the list is asked
    /// for on the next turn, by the value the columns don't have: the same one again wouldn't reach the split view. Its "all" comes back and ends
    /// the wait, and gives way to a chat opened meanwhile. From then on it's the person who puts the list away.
    private func firstHideGivesWay(_ answer: NavigationSplitViewVisibility) -> Bool {
        guard answer == .detailOnly, let due = firstAnswerDue,
              Self.firstHideYields(timeLeft: ContinuousClock.now.duration(to: due), overlays: listOverlays, pathEmpty: model.chatPath.isEmpty) else { return false }
        let other: NavigationSplitViewVisibility = columns == .all ? .doubleColumn : .all
        Task { @MainActor in
            if columnsBeforeBackground == nil, listOverlays, model.chatPath.isEmpty { Self.still { columns = other } }
        }
        return true
    }

    private func overlayFollowsPath() {
        take(Self.columnsOnOpen(overlays: listOverlays, pathEmpty: model.chatPath.isEmpty, columns: columns, held: columnsBeforeBackground))
    }

    @ViewBuilder private var page: some View {
        #if DEBUG
        let _ = ChatPathProbe.shared.body(split: chatsSplit)
        #endif
        if chatsSplit {
            NavigationSplitView(columnVisibility: columnsBinding) {
                ChatListView(detailPath: chatPath("split-list"))
                    .onChange(of: model.chatPath.isEmpty, initial: true) { _, empty in
                        model.chatsPathOpen = !empty; model.tabAtRoot[.chats] = empty
                    }
                    // The split's own sidebar button stays everywhere: with the list hidden, its Show Sidebar stands in the
                    // chat's bar and is the way back to the list (no Back there).
                    // The column's width last, outside everything else on the column: put inside a toolbar
                    // modifier, the split no longer read it and gave the list its own 320 pt.
                    #if DEBUG
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { ChatPathProbe.shared.moved("list", $0, $1) }
                    #endif
                    .navigationSplitViewColumnWidth(min: listWidth.min, ideal: listWidth.ideal, max: 480)
            } detail: {
                ChatDetailStack(path: chatPath("split-detail")) { NoChatPlaceholder(listOver: listOverlays && columns != .detailOnly) }
            }
            .modifier(ChatsSplitStyle(overlays: listOverlays))
            .modifier(OnceAsColumnsComeUp { firstAnswerDue = ContinuousClock.now + Self.answerTime })
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { leading = $0 }
            .onAppear {
                guard !splitMade else { return }
                splitMade = true
            }
            #if DEBUG
            .onAppear { ChatPathProbe.shared.note("split appear") }
            #endif
        } else {
            // One column (a phone, the closed Duo, a narrow window): the
            // list's own stack on the same path. The split view collapsed to one column left
            // its empty detail column (the placeholder, with a back button) in front after a
            // chat's Back, instead of the list. The open chat is `AppModel.chatPath`, the draft
            // `ComposerDrafts` and the cursor and scroll place `ChatViewMemory`, so the switch
            // between the two roots loses nothing the person had.
            FoldedStack(path: chatPath("stack"), tab: .chats, folded: splitMade) {
                ChatListView(inModelStack: true)
                    // The bar starts coming back the instant a pop begins (the path empties at
                    // the start of the transition), reported for the list and the bar.
                    .onChange(of: model.chatPath.isEmpty, initial: true) { _, empty in
                        Perf.stamp("pop: path empty=\(empty)")
                        model.chatsPathOpen = !empty; model.tabAtRoot[.chats] = empty
                    }
                    .navigationDestination(for: ChatRoute.self) { route in
                        ConversationView(route: route, inChats: true).countsChatOnScreen()
                            #if DEBUG
                            .onAppear { ChatPathProbe.shared.note("shown stack \(route.title ?? "-")") }
                            #endif
                    }
                    .navigationDestination(for: RoomRoute.self) { r in RoomView(room: r.room, initialText: r.initialText).countsChatOnScreen(room: true) }
                    .navigationDestination(for: BotsView.BotRoute.self) { r in BotDetailView(profile: r.bot, runtime: r.gateway.runtime).pushedPage() }
                    // The bar follows a chat's push and pop in this stack (`MorphState.follow`).
                    .chatsStackProbe()
            }
            // Two columns again for the next wide window: collapsing on a turn upright, the split view writes "detail only",
            // and with the pages no longer rebuilt as the bar moves (#533) the next turn on its side came back with the
            // list hidden (#547). The open chat is the model's path, so nothing the person had goes with it.
            .onAppear { columns = .doubleColumn; splitMade = false; firstAnswerDue = nil }
        }
    }
}

extension ChatsSplitPage {
    /// What is held while the scene is in the background: the columns, and whether the list stood over the chat.
    struct HeldColumns: Equatable {
        var columns: NavigationSplitViewVisibility
        var overlays = false
    }

    /// The list's column. `atFold`: where a fold that runs up the window ends it. The Bots tab's is as wide (`BotsSplit`).
    nonisolated static func listWidth(overlays: Bool, window: CGFloat, atFold: CGFloat?) -> (min: CGFloat, ideal: CGFloat) {
        overlays ? (320, 340) : (280, atFold ?? min(380, max(280, (window * 0.42).rounded(.down))))
    }

    /// The columns a split starts with: a list that stands over the chat stays away from an open one until it's asked
    /// for; beside the chat, or with no chat open, it shows.
    nonisolated static func columnsFor(overlays: Bool, pathEmpty: Bool) -> NavigationSplitViewVisibility {
        overlays && !pathEmpty ? .detailOnly : .doubleColumn
    }

    /// The columns' hold across a trip to the background (#537, 58). Inputs: the scene's new phase; whether the page is
    /// a split then and its list stands over the chat (both held while the scene is in the background, so the window as it
    /// stood when the scene left, and the live one once the scene is back); whether no chat is open; the columns; and what
    /// is held. Held as the scene goes into the background in a split. Let go once the scene is active, split or not. Put
    /// back only on the same kind of split; another kind starts anew (`columnsFor`), as a list over nothing does. A narrow
    /// return has set two columns for the next wide window already (#547), which a held "detail only" would undo.
    nonisolated static func columnsOnPhase(_ phase: ScenePhase, split: Bool, overlays: Bool, pathEmpty: Bool,
                                           columns: NavigationSplitViewVisibility, held: HeldColumns?)
        -> (columns: NavigationSplitViewVisibility, held: HeldColumns?) {
        switch phase {
        case .background where split && held == nil: return (columns, HeldColumns(columns: columns, overlays: overlays))
        case .active:
            guard split, let held else { return (columns, nil) }
            let same = held.overlays == overlays && !(overlays && pathEmpty)
            return (same ? held.columns : columnsFor(overlays: overlays, pathEmpty: pathEmpty), nil)
        default: return (columns, held)
        }
    }

    /// A chat was opened, or the open one closed. Only a list that stands over the chat moves: away from a chat, back with
    /// none. While the scene is away (a notification's chat) the hold is changed with it, not let go: without it the
    /// background's collapse of the split view would be taken (#537).
    nonisolated static func columnsOnOpen(overlays: Bool, pathEmpty: Bool, columns: NavigationSplitViewVisibility, held: HeldColumns?)
        -> (columns: NavigationSplitViewVisibility, held: HeldColumns?) {
        guard overlays else { return (columns, held) }
        let want = columnsFor(overlays: true, pathEmpty: pathEmpty)
        return (want, held == nil ? nil : HeldColumns(columns: want, overlays: true))
    }

    /// The split view's first answer ("all") gives way to a chat that opened before it came, where the list stands over it.
    nonisolated static func firstAnswerYields(_ answer: NavigationSplitViewVisibility, inTime: Bool, overlays: Bool, pathEmpty: Bool) -> Bool {
        inTime && answer != .detailOnly && columnsFor(overlays: overlays, pathEmpty: pathEmpty) == .detailOnly
    }

    /// How long the split view's first answer is waited for, and how much of that a hide still counts as its own.
    nonisolated static let answerTime = Duration.seconds(3), hideTime = Duration.seconds(1)

    /// As it's made, the split view may put the list away by itself ("detail only"), and it stayed away. Over a page with nothing open nobody
    /// asked for that, so the list comes back. That hide comes within a tenth of a second, so its time is shorter than the one for the "all"
    /// (`firstAnswerYields`): a list hidden later, say behind a Back from an open chat, is the person's.
    nonisolated static func firstHideYields(timeLeft: Duration, overlays: Bool, pathEmpty: Bool) -> Bool {
        timeLeft > answerTime - hideTime && overlays && pathEmpty
    }

    /// A change of the columns without the list's slide.
    @MainActor static func still(_ change: () -> Void) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still, change)
    }

    /// The split view's own writes are taken only while nothing is held.
    nonisolated static func takesSplitWrite(held: HeldColumns?) -> Bool { held == nil }

    #if DEBUG
    nonisolated static func columnsName(_ v: NavigationSplitViewVisibility) -> String {
        v == .detailOnly ? "detailOnly" : v == .doubleColumn ? "doubleColumn" : v == .all ? "all" : "automatic"
    }
    #endif
}

/// Once as the two columns come up. Not again as a turn makes the split view anew, so a list hidden after a turn stays hidden, nor as the tab comes back.
struct OnceAsColumnsComeUp: ViewModifier {
    let run: () -> Void
    @State private var made = false

    func body(content: Content) -> some View { content.onAppear { if !made { made = true; run() } } }
}

/// The list over the chat (the open Duo upright), or beside it.
struct ChatsSplitStyle: ViewModifier {
    var overlays: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if overlays {
            content.navigationSplitViewStyle(.prominentDetail)
        } else {
            content.navigationSplitViewStyle(.balanced)
        }
    }
}

/// The detail column before a chat is chosen (only in a split view; in one column the list is in front).
struct NoChatPlaceholder: View {
    /// The list stands over this page, with Compose in its own bar.
    var listOver = false
    var tab = AppModel.AppTab.chats
    private static let vory = BotLookSpec(shape: "cloud", eyes: "classic", hex: "#3B7BFF", finish: "flat")

    var body: some View {
        VStack(spacing: 12) {
            BotFaceView(spec: Self.vory, size: 72, mood: BotFaceView.Mood(profile: "vory-empty-detail", state: .idle))
            Text("No chat selected").font(.title3.weight(.semibold))
            Text("Pick one from the list, or start a new one.").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(tab == .chats ? "chats.noChat" : "bots.noChat")
        #if os(iOS)
        // On the open Duo on its side or as a book, the detail column owns the vertical side strip
        // while no chat is open, so Search, Bot and Compose stay in the strip above the stock TabView.
        // Upright its bar has Compose only once the list is put away.
        .duoRootToolbar(tab: tab, includeCompose: !listOver)
        #endif
    }
}

/// Counts a chat or room pushed on the Chats tab's own stack while it is on screen
/// (`AppModel.chatsOnScreen`): the bar's reserved size comes back only once it has gone. A group
/// chat is counted apart too (`roomsOnScreen`): it keeps its own header, and the morph bar steps
/// aside from it.
struct CountsChatOnScreen: ViewModifier {
    @Environment(AppModel.self) private var model
    var room = false
    @State private var counted = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !counted else { return }
                counted = true; model.chatsOnScreen += 1
                if room { model.roomsOnScreen += 1 }
            }
            .onDisappear {
                guard counted else { return }
                counted = false; model.chatsOnScreen = max(0, model.chatsOnScreen - 1)
                if room { model.roomsOnScreen = max(0, model.roomsOnScreen - 1) }
            }
    }
}

extension View {
    func countsChatOnScreen(room: Bool = false) -> some View { modifier(CountsChatOnScreen(room: room)) }

    /// Hands the Chats stack to the morph bar (iPhone only; the Mac has no bar).
    @ViewBuilder func chatsStackProbe() -> some View {
        #if os(iOS)
        background(ChatsStackProbe().frame(width: 0, height: 0).accessibilityHidden(true))
        #else
        self
        #endif
    }
}
