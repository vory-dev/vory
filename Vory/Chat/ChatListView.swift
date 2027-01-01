import SwiftUI
import VoryCore

struct ChatRoute: Hashable, Codable {
    var storedID: String?
    var title: String?
    /// Sessions are profile-scoped on the gateway; when set, the chat screen selects this bot first.
    var profile: String?
    /// Sent as soon as the chat opens: the first message typed in the compose sheet.
    var initialText: String? = nil
    /// Waits in the composer, unsent, when the chat opens (the "Ask in a New Chat" Shortcut,
    /// #875). Not restored with a saved route: the composer draft already keeps these words.
    var prefillText: String? = nil
    /// Files picked in the compose sheet; staged into the chat and sent with the first message.
    var initialAttachments: [AttachmentPreview] = []
    /// Another bot's chat opened from a "Messaged X" notice: the transcript, no composer, no cards.
    var readOnly: Bool = false
    /// A new chat's working folder on the gateway: the project it starts in.
    var cwd: String? = nil
    /// Sets one fresh chat apart from the next on the Mac, where a chat replaces the one beside
    /// the list: two "new chat" routes are otherwise equal and the second would change nothing.
    var token: UUID? = nil
    /// Voice mode as soon as the chat exists (the Chats page's mic, the sheet's Voice mode),
    /// after the first message if there is one.
    var startVoice: Bool = false
    /// The model and reasoning level picked in the compose sheet: set on the new chat before its
    /// first message (#27). Not restored, as the picked files are not.
    var initialModel: ChatSession.ModelPick? = nil
    var initialReasoning: String? = nil

    /// Saved and restored without the picked files: `AttachmentPreview` carries local file
    /// URLs and is not Codable, and a route is only ever restored for a chat that exists.
    private enum CodingKeys: String, CodingKey { case storedID, title, profile, initialText, readOnly, cwd, token, startVoice }
}

struct ChatListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    /// The closed Duo (#693, #697): single-surface list background and flat Scheduled break while the vertical
    /// side strip sits beside the list.
    private var closedStrip: Bool { TopBarRoom.closedStrip(barsVertical: model.tabBarVertical, size: windowGeometry.bounds.size) }
    /// The closed Duo's list has no sections (#697): the Scheduled row, its chats, each project's header and the chats
    /// are rows of one section. There the page is one surface (#693), and the gap the list keeps between two sections
    /// stood as an empty band between its groups. As rows the list draws no gap, and its own line between every two.
    private var flatGroups: Bool { closedStrip }
    /// The break after the open Scheduled section there, before the person's chats (#673 keeps one of 16 pt or more):
    /// half a point over, so on a 3x screen it is drawn 16 1/3 or 16 2/3 pt, never a hair under 16.
    private static let scheduledBreak: CGFloat = 16.5
    /// 59: the gap the system's search drawer leaves above the list's first section, as measured (testListGaps, the iPad
    /// and the iPhone, 2026-11-17: 10 pt). The drawer is the system's and the list can't read its bottom, so the break
    /// after the Scheduled card is this constant, and the UI test checks the two gaps stay equal.
    private static let searchRhythm: CGFloat = 10
    #else
    private var flatGroups: Bool { false }
    #endif
    /// The Mac keeps this page mounted behind the others (`macPageShown`, MainSplitView).
    @Environment(\.macPageShown) private var pageShown
    /// The Mac's split view hands in the detail column's path: chats open there, beside the list,
    /// and a click replaces the one showing. On the phone the list owns its own stack and pushes.
    var detailPath: Binding<NavigationPath>? = nil
    /// A stack around the list that someone else owns (ChatsSplitPage's one-column root): the
    /// list pushes onto it instead of its own; the destinations are the owner's.
    /// Inside the stack the Chats page owns (`AppModel.chatPath`): the list pushes onto it and
    /// mounts no stack of its own. A flag, not a binding: a binding handed down on every path
    /// change made SwiftUI see a new view each time and re-run the whole list on every Back.
    var inModelStack = false
    /// The list's settings (filters, sort, the look keys): one observable object instead of
    /// fifteen @AppStorage properties, so this view's stored properties compare equal when its
    /// parent hands it a fresh copy on every path change, and SwiftUI skips the body instead of
    /// rebuilding a hundred rows on every Back (2026-10-11).
    private var prefs: ChatListPrefs { ChatListPrefs.shared }
    /// One reload per window (see `LoadCoalescer`). Every background trigger asks for a load;
    /// the window folds a burst into one (#819: the seven triggers used to read every bot's
    /// chats and projects each on its own: one capture held 13 GETs within half a second, and
    /// a reconnect fires several triggers at once).
    @State private var listLoads = LoadCoalescer()
    /// The list asking again by itself when a load failed, or some bots' requests did (#871).
    @State private var listRetries = LoadRetries()
    @State private var sessions: [StoredSession] = []
    /// The gateway `sessions` came from.
    @State private var sessionsFrom: UUID?
    /// The list `sessions` was read for, which says whose rows show a face (`RowOwner.showsFace`). Nil for one kept on disk
    /// that can be any list's.
    @State private var sessionsFor: ListedBots?
    /// Bumped by a tap on the selected Chats tab: the list scrolls to its first row.
    @State private var scrollToTop = 0
    /// Rows waiting for their swipe action or menu to close before they move (#372): their pin
    /// and archive as they were, kept by a reload that lands in the wait, so the change cannot
    /// arrive unanimated ahead of its own move. Once moved, their new ones, until the gateway answered (`HeldRows`).
    @State private var heldRows = HeldRows()
    /// Until when a row's move is playing: a reload placed in the middle of it left a blank row
    /// where the moving one was going, so it waits.
    @State private var movingUntil = Date.distantPast
    /// How long a row's swipe action, or its menu's preview, takes to close: the row moves after.
    /// Moved while its swipe was still closing, it went with its actions out and its place blank
    /// but for faint Pin and Archive circles, then popped in (#372, feedback on 24). 400 ms was set
    /// while the move itself also left a blank slot; with a pinned row leaving and arriving
    /// (`listRowID`) the circles are gone about 0.1 s after the tap and the row is back by about
    /// 0.3 s, so the move starts as the swipe settles (1.5 (26); two clean runs at 250).
    static let closeBeforeMove: Duration = .milliseconds(250)
    /// The move itself (a snappy spring), for `movingUntil`.
    static let moveLength: TimeInterval = 0.4
    /// Chats the user deleted here, on this gateway: every list read and the cached list leave them out (`DroppedChats`).
    @State private var dropped = DroppedChats()
    @State private var searchText = ""
    @State private var searchPresented = false
    #if os(macOS)
    @FocusState private var searchFocused: Bool
    #endif
    /// The chat VoiceOver is on after a pin or an unpin: the row it was on leaves (`listRowID`),
    /// and focus follows the chat to where it arrives.
    @AccessibilityFocusState private var spokenRow: String?
    @State private var searchResults: [StoredSession] = []
    /// The gateway `searchResults` came from.
    @State private var searchedOn: UUID?
    /// The list `searchResults` was searched for, as `sessionsFor`.
    @State private var searchedFor: ListedBots?
    /// The search (`searchKey`) every bot has answered: until then, nothing found isn't "No results".
    @State private var searchAnswered: String?
    /// What went wrong with the last search: it failed, or some bots' did, so their chats aren't among the results.
    @State private var searchProblem: String?
    @State private var loading = false
    @State private var errorText: String?
    /// A pin, an unpin or an archive the gateway refused, said in an alert: the list's red line
    /// was cleared by the next refresh, which a list of scheduled runs does every few minutes, and
    /// all a tester saw was the row going back (#406).
    @State private var actionFailure: ActionFailure?
    /// The gateway keeps chats' pins (`PinSupport`): Pin is offered only then.
    @State private var pinsKept = true
    @State private var ownPath = NavigationPath()
    private var path: Binding<NavigationPath> {
        if let detailPath { return detailPath }
        if inModelStack { let m = model; return Binding(get: { m.chatPath }, set: { m.chatPath = $0 }) }
        return $ownPath
    }
    /// The row a force click is peeking (Mac).
    @State private var peeking: StoredSession?
    /// The chat showing in the detail column (Mac), for the row's highlight.
    /// The highlighted row: `AppModel.chatSelectionID`, so it survives the list being rebuilt.
    private var selectedID: String? {
        get { model.chatSelectionID }
        nonmutating set { model.chatSelectionID = newValue }
    }
    @State private var pendingDelete: ChosenChats?
    /// Every profile's chats in one list, newest first, with the bot's avatar on each row.
    @State private var showNewChat = false
    /// The New Message sheet started a chat (as against being cancelled).
    @State private var sheetStarted = false
    /// The bot whose projects the sheet offers until one is picked in it.
    @State private var sheetBot: String?
    @State private var showNewBot = false
    private var aiSummaries: Bool { prefs.aiTitles || prefs.aiPreviews }
    private var summarizer: ChatSummarizer { ChatSummarizer.shared }
    @State private var listedRooms = ListedRooms()
    private var rooms: [Room] { listedRooms.rooms }
    /// Each room's recent log, for the row's preview and its summary.
    @State private var roomLogs: [String: [RoomEvent]] = [:]
    // Filters (the funnel button): what to show and in which order.
    /// "" for every chat, a project id, or "__none__" for chats in no project.
    @State private var showProjects = false
    /// Chats under their projects, each one foldable, instead of one flat list.
    /// Projects showing every chat instead of the first few.
    @State private var shownInFull: Set<String> = []
    /// Picking several chats to move, archive or delete together.
    @State private var selecting = false
    @State private var selection: Set<String> = []
    /// The chosen chats as they were when the Move sheet, or Delete's question, opened: the list can change under either.
    @State private var moving: ChosenChats?
    @State private var asked: ChosenChats?
    @State private var pendingDeleteMany = false
    /// Rooms have no archive on the gateway; archived ones are remembered here.
    @State private var pendingRoomDelete: Room?
    private var filtering: Bool { prefs.filtering }
    /// The bots whose chats the list shows: its own choice, whichever bot is selected.
    private var listedBots: ListedBots { runtime.map { prefs.listed($0) } ?? .nameless }
    /// The list that the rows on the page were read for: the list's own, or the search's results.
    private var rowsFor: ListedBots? { searchText.isEmpty ? sessionsFor : searchedFor }
    /// Whose chat a row on the page is.
    private func rowOwner(of s: StoredSession) -> RowOwner { RowOwner(s.profile, readFor: rowsFor, now: listedBots) }
    /// The profile menu's icons are rendered images; UIKit keeps the built menu, so it is given a
    /// new identity whenever a bot's colour or look changes.
    @Environment(\.colorScheme) private var colorScheme
    /// Mirrors the tab bar's minimize-on-scroll so the compose circle drops beside the collapsed bar.

    private var runtime: GatewayRuntime? { model.runtime }

    /// The list's one order, which the drawing, the Mac's keys and the scroll to the top read (`ChatListOrder`). `held`: what
    /// the list holds with its filters on (`listed`).
    private func ordered(_ held: [StoredSession], runtime: GatewayRuntime) -> ChatListOrder {
        let drawn = parts(held)
        // With the "Group chats" filter on, rooms sit among the chats by recency, as chats.
        let visibleRooms = prefs.choices.groupChats
            ? rooms.filter { (prefs.choices.archived || !prefs.archivedRooms.contains($0.roomId)) && (searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)) }
            : []
        return ChatListOrder(chats: drawn.chats, scheduled: drawn.scheduled, scheduledOpen: prefs.scheduledOpen,
                             rooms: visibleRooms, sort: prefs.choices.sort,
                             groups: grouped(runtime) ? groups(drawn.chats, runtime: runtime) : nil,
                             collapsed: collapsed, shownInFull: shownInFull)
    }

    #if os(macOS)
    /// Opens the chat `direction` rows away from the open one (the first when none is open), through the rows as drawn.
    private func step(_ direction: Int, runtime: GatewayRuntime) {
        let list = ordered(listed, runtime: runtime).entries
        guard !list.isEmpty else { return }
        let current = list.firstIndex { e in
            switch e {
            case .session(let s): return s.id == selectedID
            case .room(let r): return ChatNavigation.selectionID(ofRoom: r.roomId) == selectedID
            }
        }
        let next = current.map { min(max($0 + direction, 0), list.count - 1) } ?? 0
        switch list[next] {
        case .session(let s): open(ChatRoute(storedID: s.id, title: s.displayTitle, profile: rowOwner(of: s).bot))
        case .room(let r): open(RoomRoute(room: r))
        }
    }
    #endif

    /// Opens a chat or a group chat: pushed when the list owns its stack (the phone); beside a
    /// detail column (the Mac; the iPad and the open Duo in 1.5) it replaces whatever the column
    /// shows, the way selecting a conversation does in Messages (`ChatNavigation`). `back` is the
    /// tab to return to when this chat closes (the compose circle tapped elsewhere); any other
    /// way in forgets a pending one. `coming` is the chat asked for from outside, when this is one.
    private func open(_ route: some Hashable, returningTo back: AppModel.AppTab? = nil, coming: AppModel.ComingChat? = nil) {
        model.composeReturnTab = back
        if detailPath != nil { selectedID = ChatNavigation.selectionID(of: route) }
        model.openInChats(route, path: path, beside: detailPath != nil, coming: coming)
        // Also for the chat that's open already: its row puts a list that stands over it away.
        if detailPath != nil { model.chatsRowChosen &+= 1 }
    }

    var body: some View {
        if detailPath != nil || inModelStack {
            // A column of the split view (the detail column's stack shows the chats), or inside
            // a stack the page owns (`stackPath`).
            content
        } else {
            NavigationStack(path: path) {
                content
                    .navigationDestination(for: ChatRoute.self) { route in ConversationView(route: route, inChats: true).countsChatOnScreen() }
                    .navigationDestination(for: RoomRoute.self) { r in RoomView(room: r.room, initialText: r.initialText).countsChatOnScreen(room: true) }
                    .navigationDestination(for: BotsView.BotRoute.self) { r in BotDetailView(profile: r.bot, runtime: r.gateway.runtime).pushedPage() }
            }
        }
    }

    private func listWithChrome(_ held: [StoredSession], chosen: ChosenChats) -> some View {
            Group {
                if let runtime {
                    list(runtime, held: held)
                } else {
                    ContentUnavailableView("No gateway selected", systemImage: "antenna.radiowaves.left.and.right.slash", description: Text(model.activationError ?? "Choose a gateway in \(StockBars.usesMore(isDuo: model.isDuo) ? "More" : "Settings")."))
                }
            }
            .navigationTitle(windowTitle(chosen))
            .navigationBarTitleDisplayMode(.inline)
            #if os(iOS)
            // The search field is tucked under the title and revealed by a pull, as on the Bots
            // and Settings pages (2026-10-12). On iOS 26 this drawer coexists with
            // pull-to-refresh (Bots does both), so the pinned custom field it replaced, from
            // before this iOS, is gone; the field no longer rides in and out with the bar on the
            // way back from a chat.
            // On the closed Duo, Search sits at the top of the vertical side strip and presents
            // this native search drawer (`searchPresented`), leaving top-right free for Filter.
            // In two columns, where the list is the split view's column (`detailPath`), the field is always shown (#537).
            // Left to the system there (`.automatic`), it was shown or tucked away afresh each time the column was laid
            // out again (a launch with a short list, a way back from another app, the column hidden and shown, the Duo
            // closed and opened), and tucked, the rows moved up into its place. Always shown, it no longer scrolls away
            // under the title.
            .searchable(text: $searchText,
                        isPresented: $searchPresented,
                        placement: .navigationBarDrawer(displayMode: detailPath != nil ? .always : .automatic),
                        prompt: Text(searchPromptText))
            // Wherever the floating bar stands over the system's band (non-Duo iPhones, #648), keep the bar while
            // searching so the field and its Close button never ride up under the trailing capsule.
            .searchPresentationToolbarBehavior(TopBarRoom.keepsBarWhileSearching(
                floatingBar: TopBarRoom.floatingBarOverBand(barOn: MorphTopBar.active(model), barsVertical: model.tabBarVertical,
                                                            size: windowGeometry.bounds.size)) ? .avoidHidingContent : .automatic)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            #endif
            // One column on a window wider than a phone (a narrow iPad window): the
            // bar centred its title, which landed beside the trailing buttons; the title goes
            // into the leading group after the bot circle, as on a phone.
            #if os(iOS)
            // In two columns as well: the list column is narrow, and the system's centred
            // inline title had 30 pt between the bot circle and the trailing group ("Ch…" on
            // the open Duo, 2026-10-12). The morph bar draws the title itself on one column.
            .pageHeading(selecting ? chosen.title : "Chats", on: !MorphTopBar.active(model),
                         narrow: detailPath != nil && model.chatsListOverlays)
            #endif
            #if os(iOS)
            .modifier(ChatsIOSBarChrome(inSplitColumn: detailPath != nil, searchPresented: $searchPresented))
            #endif
            .background(InteractivePopEnabler())
            // The stack's path is watched by whoever owns it (ChatsSplitPage for the model's
            // stack, this view for its own) and reported through `chatsPathOpen`: reading the
            // path here made every path change re-run the whole list.
            .onChange(of: model.chatsPathOpen, initial: true) { was, open in
                // Collapsed to one column, the list is back in front with nothing open beside it.
                // The path is asked too: a chat opened as the list first appears is on it before `chatsPathOpen` says so.
                if !open, path.wrappedValue.isEmpty, selectedID != nil { selectedID = nil }
                // A chat composed from another tab closes back onto that tab, not onto this list.
                if was, !open { returnFromCompose() }
            }
            .modifier(OwnPathWatch(path: inModelStack || detailPath != nil ? nil : $ownPath))
            .onChange(of: model.popToRoot[.chats]) { _, _ in
                #if DEBUG
                ChatPathProbe.shared.note("list popToRoot \(detailPath != nil ? "split-list" : inModelStack ? "stack" : "own")")
                #endif
                path.wrappedValue = NavigationPath()
            }
            // A tap on the Chats tab while it is selected also brings the list back to the top.
            .onChange(of: model.tabReselected[.chats]) { _, _ in scrollToTop += 1 }
            .toolbar { chatsToolbar(chosen) }
    }

    /// The list's compose/action handlers and sheets, split out of `content` so Swift's type
    /// checker evaluates each modifier chain independently on both iOS and macOS.
    private func listWithSheets(_ held: [StoredSession], chosen: ChosenChats) -> some View {
        listWithChrome(held, chosen: chosen)
            // Compose: one tap is a fresh chat with the current bot, straight in (a tester:
            // "I shouldn't have to name it or choose appearance"); a long press is the
            // Messages-style sheet (To: bots, project, first message, files).
            // Asked for before the list was there, it's done as the list appears; so are the next two.
            .onChange(of: model.newChatRequest?.id, initial: true) { _, _ in if let r = model.takeNewChatRequest(on: .chats) { openFreshChat(with: r.profile) } }
            // The list's own actions asked for from outside (the morph prototype's bar, the
            // shared menu items).
            .onChange(of: model.chatListRequest) { _, r in
                guard let r else { return }
                model.chatListRequest = nil
                switch r.kind {
                // No New bot in the demo (#494): its look editor wrote the person's own bot's look.
                case .newBot: showNewBot = !model.isInDemo
                case .manageProjects: showProjects = true
                case .selectChats: withAnimation(selectMotion) { selecting = true }
                // Select's controls in the morph bar (#408).
                case .selectDone: endSelecting()
                case .selectMove: moveSelected()
                case .selectArchive: archiveSelected()
                case .selectDelete: askToDelete()
                }
            }
            .onChange(of: model.newChatSheetRequest, initial: true) { _, _ in
                guard model.takeNewChatSheetRequest() else { return }
                guard runtime != nil else { returnFromCompose(); return }
                sheetStarted = false
                sheetBot = model.newChatSheetBot
                showNewChat = true
            }
            // The mic circle beside it: a fresh chat, straight into voice mode (#237).
            .onChange(of: model.voiceChatRequest?.id, initial: true) { _, _ in if let r = model.takeVoiceChatRequest() { openVoiceChat(r) } }
            .sheet(isPresented: $showNewBot) { if let runtime { NewBotSheet(runtime: runtime).sheetFrame().withAppModel() } }
            .sheet(isPresented: $showProjects) { NavigationStack { GatewayPage { ProjectsView(rt: $0, inSheet: true, bot: listedBots.bot) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showProjects = false } } } }.sheetFrame().withAppModel() }
            .sheet(item: $moving) { moving in
                if let runtime {
                    MoveToProjectSheet(sessions: moving.chats, runtime: runtime, readFor: moving.readFor) { endSelecting() }.sheetFrame(.compact).withAppModel()
                }
            }
            // Cancelled from another tab's compose circle: straight back to that tab.
            .sheet(isPresented: $showNewChat, onDismiss: { if !sheetStarted { returnFromCompose() } }) {
                if let runtime {
                    NewChatSheet(runtime: runtime, initialProjectID: Self.sheetProject(for: sheetBot, filter: prefs.project, projects: runtime.projects), listBot: sheetBot) { start in
                        sheetStarted = true
                        let back = model.composeReturnTab
                        switch start {
                        case .chat(let profile, let text, let attachments, let cwd, let voice, let model, let reasoning):
                            open(ChatRoute(storedID: nil, title: nil, profile: profile, initialText: text, initialAttachments: attachments, cwd: cwd, startVoice: voice,
                                           initialModel: model, initialReasoning: reasoning), returningTo: back)
                        case .group(let room, let text): listedRooms.rooms.insert(room, at: 0); open(RoomRoute(room: room, initialText: text), returningTo: back)
                        }
                    }
                    .sheetFrame()
                    .withAppModel()
                }
            }
            // A task, so a new letter cancels the search before it: each ran to its end, and a late answer to an earlier
            // letter could take the place of a newer one's (#874). It also runs when the list comes back on screen, by Back
            // from a result or a tab: a search every bot has answered isn't asked again then, as its results are still there.
            .task(id: searchKey) { if searchAnswered != searchKey { await search(searchText) } }
    }

    /// The page. What the list holds is worked out here, once each time the page is drawn, and handed on: while chats were
    /// chosen the title, the bar and the rows each filtered and sorted the whole list for themselves.
    private var content: some View {
        #if DEBUG
        ChatListProbe.shared.noteDraw()
        #endif
        let held = listed
        return page(held, chosen: chosen(in: held))
            .onChange(of: source) { was, now in if was.isLeft(for: now) { leaveChats() } }
    }

    private func page(_ held: [StoredSession], chosen: ChosenChats) -> some View {
        listWithSheets(held, chosen: chosen)
            #if os(macOS)
            .refreshable { await refresh() }
            // Chat > Refresh Chats (Cmd-R). A held key repeats: `refreshFromKey()` keeps it to one load per window.
            .onReceive(NotificationCenter.default.publisher(for: .refreshChats)) { _ in Task { await refreshFromKey() } }
            #else
            // Vory's own pull-to-refresh, the wheel beside the title (PageChrome.swift): the
            // system's pull spinner drew inside the search drawer (2026-10-10).
            // No wheel item of its own (#537): the list's wheel has a place in every layout, beside the title in two
            // columns (`pageHeading`) and in the top bar's title capsule otherwise (`pullStates`, below). Its own item
            // stood in the bar whenever neither had claimed the list's state yet, which a change of layout could leave so
            // (the Duo closed and opened, a way back from another app): an empty slot at the bar's leading edge, with the
            // bot circle and the title a slot further in.
            .pullRefresh { await refresh() }
            // Cmd-R on a hardware keyboard refreshes the list: the same notification the Mac's Cmd-R posts on the
            // other side of this #if. A held key repeats: `refreshFromKey()` keeps it to one load per window.
            .onReceive(NotificationCenter.default.publisher(for: .refreshChats)) { _ in Task { await refreshFromKey() } }
            // The list's pull state, for the morph bar's title capsule to host the wheel (the
            // other roots publish theirs from TabRoot; the Chats page has no TabRoot).
            .onPreferenceChange(PullRefreshKey.self) { r in Task { @MainActor in model.pullStates[.chats] = r.state } }
            #endif
            // One load per window for all of these (LoadCoalescer): a reconnect fires the socket,
            // sign-in and bot-list triggers at once, and #819 measured bursts of thirteen list
            // GETs within half a second. Folded, the list reads the gateway once per moment
            // instead of once per trigger.
            .task(id: listLoads.tick) {
                // Once per tick: this body runs again whenever the list appears, with the same tick, and the list
                // appearing asks through the keyed call below instead. Tick 0 is before any load was signaled.
                let generation = listLoads.tick
                guard listLoads.claim(generation) else { return }
                await load()
                listLoads.finishRun(generation: generation)
                // This task's own wait: a newer load, another gateway or the list going away cancels it. Nothing is asked for
                // while the app is out of sight: the list reloads when it's back.
                await listRetries.askAgain(for: listKey, unless: { runtime?.isAway == true }) { listLoads.request() }
            }
            // What the list shows: the gateway, the bot, All bots, Archived and Kanban chats shown or hidden (the list
            // asks for them only while they're shown, `listQuery`), and the bots once they arrive or change, a
            // rename included. A change replaces the running load, which answers a question nobody asks any more.
            // The same key again (this body runs anew whenever the list appears, after Back or on a return to its
            // tab) is only a request, so the window holds. One task for all of them: more modifiers made this
            // chain too much for the compiler.
            .task(id: listKey) {
                let key = listKey
                settleList()
                // Another bot now: the new key brings its own load.
                if listKey == key { listLoads.keyed(key) }
            }
            // The socket coming up is when the gateway becomes reachable; do not wait for a pull.
            .onChange(of: runtime?.socketState) { _, s in if case .open? = s { listLoads.request() } }
            .onReceive(NotificationCenter.default.publisher(for: .hermesSessionsChanged)) { _ in listLoads.request() }
            // A chat asked for from outside, or a new one asked for by Siri: taken as soon as the list is here and a
            // gateway is up, and once. The same one asked for again opens its chat again: the same "Messaged X" notice
            // after Back did nothing (#448).
            .onChange(of: AskedFor(route: model.pendingRoute, waits: model.routeWaits, newChat: model.newChatAsk, gatewayUp: runtime != nil), initial: true) { _, asked in
                if let r = model.takeRoute(gatewayUp: asked.gatewayUp, path: path.wrappedValue) {
                    open(ChatRoute(storedID: r.storedSessionID, title: r.title ?? (r.kind == "readonly" ? "Bot Chat" : nil), profile: r.profile, readOnly: r.kind == "readonly"),
                         returningTo: r.returnTab, coming: .stored(r.storedSessionID))
                }
                // Siri's and a Shortcut's go to the selected bot, whatever the list shows.
                if let ask = model.takeNewChat(gatewayUp: asked.gatewayUp) { openFreshChat(with: ask.profile ?? runtime?.selectedProfile) }
            }
            .alert("Delete group chat?", isPresented: Binding(get: { pendingRoomDelete != nil }, set: { if !$0 { pendingRoomDelete = nil } }), presenting: pendingRoomDelete) { _ in
                Button("Delete", role: .destructive) { if let r = pendingRoomDelete, roomsAreTheirs { Task { await deleteRoom(r) } } }
                Button("Cancel", role: .cancel) {}
            } message: { room in Text("This deletes “\(room.name)” on the gateway. Its messages stay in the gateway's log.") }
            .alert(asked?.deleteQuestion ?? "", isPresented: $pendingDeleteMany) {
                Button("Delete", role: .destructive) { deleteSelected() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes the sessions and their transcripts from the gateway.") }
            // A modifier of its own: one more alert inline put this chain past the type checker.
            .modifier(ActionFailureAlert(failure: $actionFailure))
            // Select mode's state for the morph bar (#408), a modifier of its own for the same reason.
            .modifier(ChatsSelectPublisher(state: selectBarState(chosen)))
            .alert("Delete chat?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
                Button("Delete", role: .destructive) { if let one = pendingDelete { send { await delete(one) } } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes the session and its transcript from the gateway.") }
    }

    /// The list's navigation bar items, kept in their own builder so `ChatListView.content` stays
    /// well within Swift's type-checker budget on both iOS and macOS.
    @MainActor @ToolbarContentBuilder
    private func chatsToolbar(_ chosen: ChosenChats) -> some ToolbarContent {
        if selecting {
            // Select mode outlives a page switch now that the Mac keeps this page mounted;
            // its Done and actions stand in the bar only while the page is on show. Under
            // the morph bar they are the bar's own (`AppModel.chatsSelect`): here they sat
            // under its capsules, out of reach (#408).
            #if os(iOS)
            if pageShown, !MorphTopBar.active(model) {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { endSelecting() }.accessibilityIdentifier("chats.select.done") }
                ToolbarItemGroup(placement: .topBarTrailing) { selectionActions(chosen) }
            } else if MorphTopBar.active(model) {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 44).accessibilityHidden(true) }
            }
            #else
            if pageShown, !MorphTopBar.active(model) {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { endSelecting() }.accessibilityIdentifier("chats.select.done") }
                ToolbarItemGroup(placement: .topBarTrailing) { selectionActions(chosen) }
            }
            #endif
        } else {
            #if os(macOS)
            // Only while the Chats page is the one on show: the Mac keeps this page mounted
            // behind the other pages, and its items must not stand in their toolbar.
            if pageShown {
                ToolbarItem(placement: .topBarLeading) { profileMenu }
                // Two buttons, the same size, that fit over the list at its narrowest: a button
                // each for refresh, new bot, sort and filters ran past the column's edge and sat
                // over the chat beside it, and moved about as the window was resized.
                ToolbarItem(placement: .primaryAction) { viewMenu }
                ToolbarItem(placement: .primaryAction) { voiceMenu }
                ToolbarItem(placement: .primaryAction) { composeMenu }
            }
            #else
            if model.isDuo {
                // iPhone Duo:
                // - Vertical strip (top to bottom): Search (pinnedTrailing), Bot (leading), Compose (trailing, verticalPreferred),
                //   then Apple's stock TabView at the foot.
                // - Chats horizontal top right: Filter (trailing, horizontalOnly), where Search was in the probe.
                if #available(iOS 27.1, *), model.tabBarVertical, detailPath == nil {
                    ToolbarItem(id: DuoStripItemID.search, placement: .topBarPinnedTrailing) {
                        DuoSearchToolbarButton { searchPresented = true }
                    }
                    .axisBehavior(.verticalPreferred)
                }
                ToolbarItem(id: DuoStripItemID.leading, placement: .topBarLeading) {
                    DuoProfileMenuButton()
                }
                .duoAxisVerticalPreferred(model.tabBarVertical && detailPath == nil)
                ToolbarItem(id: DuoStripItemID.chatsFilter, placement: .topBarTrailing) {
                    Menu { viewSortRow; viewFilterRow } label: {
                        Label(filtering ? "Filters (on)" : "Filter",
                              systemImage: filtering || prefs.choices.sort != .recent
                                  ? "line.3.horizontal.decrease.circle.fill"
                                  : "line.3.horizontal.decrease.circle")
                    }
                    .simultaneousGesture(TapGesture().onEnded { Smooth.animate("viewMenu") })
                    .accessibilityLabel(filtering ? "Filters (on)" : "Filter")
                    .accessibilityIdentifier("chats.view")
                }
                .duoAxisHorizontalOnly(true)
                // Beside the chat Compose stands in the side strip, the detail column's. Over it (the open Duo upright)
                // the list covers that bar and has its own.
                if detailPath == nil || model.chatsListOverlays {
                    ToolbarItem(id: DuoStripItemID.trailing, placement: .topBarTrailing) {
                        DuoComposeToolbarButton()
                    }
                    .duoAxisVerticalPreferred(model.tabBarVertical)
                }
            } else if MorphTopBar.active(model) {
                // An empty bar collapses (the Duo's search drawer rode up under the capsules): an
                // invisible item keeps it at its height under the prototype.
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 44).accessibilityHidden(true)
                }
            } else if StockBars.enabled {
                ToolbarItem(placement: .topBarLeading) { profileMenu }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu { viewSortRow; viewFilterRow } label: {
                        Label(filtering ? "Filters (on)" : "Filter",
                              systemImage: filtering || prefs.choices.sort != .recent
                                  ? "line.3.horizontal.decrease.circle.fill"
                                  : "line.3.horizontal.decrease.circle")
                    }
                    .simultaneousGesture(TapGesture().onEnded { Smooth.animate("viewMenu") })
                    .accessibilityLabel(filtering ? "Filters (on)" : "Filter")
                    .accessibilityIdentifier("chats.view")
                    DuoComposeToolbarButton(nonDuo: true)
                }
            } else {
                ToolbarItem(placement: .topBarLeading) { profileMenu }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !model.isInDemo { Button { showNewBot = true } label: { Image(systemName: "plus") }.accessibilityLabel("New bot").accessibilityIdentifier("chats.newBot") }
                    if model.wideLayout {
                        Menu { viewSortRow; viewFilterRow } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                            .simultaneousGesture(TapGesture().onEnded { Smooth.animate("viewMenu") })
                            .accessibilityLabel("View")
                            .accessibilityIdentifier("chats.view")
                    } else {
                        sortMenu
                        filterMenu
                    }
                }
            }
            #endif
        }
    }

    #if os(iOS)
    /// iOS root bar chrome for `ChatListView`, kept in its own modifier so `ChatListView.content`
    /// stays well within Swift's type-checker budget.
    private struct ChatsIOSBarChrome: ViewModifier {
        @Environment(AppModel.self) private var model
        var inSplitColumn: Bool
        @Binding var searchPresented: Bool

        func body(content: Content) -> some View {
            content
                // The morph prototype draws the list's controls over the page (MorphTopBar): the bar
                // stays, empty (its title removed, its items below skipped), so the rows keep the
                // bar's room and the search drawer. Hiding the bar here made the pushed chat's own
                // hidden bar come back (the system title and back button drew over the prototype).
                .toolbar(removing: MorphTopBar.active(model) ? .title : nil)
                // Out of the accessibility tree while another tab is up (#326; TabRoot does the
                // same for the other roots, inside their stacks where the flag is honoured).
                .accessibilityHidden(model.selectedTab != .chats)
                // Registers the Chats stack for `TabPageAccessibility` on non-Duo iPhones; room is 0.
                .background(TopBarRoomProbe(tab: .chats, room: 0).frame(width: 0, height: 0))
                .onChange(of: model.focusSearchRequest, initial: true) { _, r in
                    guard r != nil else { return }
                    model.focusSearchRequest = nil
                    searchPresented = true
                }
                .background(DuoChatsRootBarBridge(active: model.isDuo && !inSplitColumn && !model.wideLayout))
        }
    }
    #endif

    /// The compose circle's tap, `/new`, or a new chat from Siri: a fresh chat with the bot asked for (else the one the list
    /// shows), in the project the list is narrowed to, with nothing to fill in first. The "Ask in a New Chat" Shortcut
    /// rides the same request (#875), carrying words for this chat alone.
    private func openFreshChat(with bot: String?) {
        // Taken before the guard: a request answered elsewhere, or dropped, must not leave its words for the next plain
        // New Chat.
        let handoff = model.takeNewChatHandoff()
        guard model.selectedTab == .chats, let runtime else { returnFromCompose(); return }
        let bot = bot ?? model.newChatBot
        var route = Self.composeRoute(bot, selectedProfile: runtime.selectedProfile, filter: prefs.project.id(for: bot), projects: runtime.projects)
        if let handoff {
            if handoff.sendImmediately { route.initialText = handoff.text } else { route.prefillText = handoff.text }
        }
        open(route, returningTo: model.composeReturnTab, coming: .new)
    }

    /// The chat New Chat opens: a fresh one with the bot asked for, else the bot the list shows.
    static func composeRoute(_ bot: String?, selectedProfile: String?, filter: String, projects: ProjectsStore) -> ChatRoute {
        let profile = bot ?? selectedProfile
        return ChatRoute(storedID: nil, title: nil, profile: profile, cwd: filterFolder(for: profile, filter: filter, projects: projects))
    }

    /// Where a fresh chat with `profile` starts: in the project the list is narrowed to, when that's one of the bot's own
    /// open projects. Nil for another bot's, and while the bot's projects aren't known (#887).
    static func filterFolder(for profile: String?, filter: String, projects: ProjectsStore) -> String? {
        projects.open(for: profile)?.first { $0.id == filter }?.startPath
    }

    /// The project New Chat With begins in: the one the list is narrowed to when it's that bot's own, else that bot's active one.
    static func sheetProject(for bot: String?, filter: ProjectChoice, projects: ProjectsStore) -> String? {
        let own = filter.id(for: bot)
        return own.isEmpty ? projects.scope(of: bot)?.activeID : own
    }

    /// A fresh chat with the bot asked for (else by `AppModel.newChatBot`), in the filter's project,
    /// and voice mode as soon as it exists; ending voice mode leaves the person in the chat.
    private func openVoiceChat(_ request: AppModel.VoiceChatRequest) {
        guard model.selectedTab == .chats, let runtime else { returnFromCompose(); return }
        let bot = request.profile ?? model.newChatBot
        open(Self.voiceRoute(request, selectedProfile: bot, filter: prefs.project.id(for: bot), projects: runtime.projects),
             returningTo: model.composeReturnTab)
    }

    /// The chat a Voice Chat request opens: a fresh one with the bot asked for, else the bot
    /// the list shows, in the project filtered to, straight into voice mode.
    static func voiceRoute(_ request: AppModel.VoiceChatRequest, selectedProfile: String?, filter: String, projects: ProjectsStore) -> ChatRoute {
        let profile = request.profile ?? selectedProfile
        return ChatRoute(storedID: nil, title: nil, profile: profile, cwd: filterFolder(for: profile, filter: filter, projects: projects), startVoice: true)
    }

    /// Back to the tab the compose circle was tapped on, if it was not this one.
    private func returnFromCompose() {
        guard let back = model.composeReturnTab else { return }
        model.composeReturnTab = nil
        withAnimation(.snappy(duration: 0.28)) { model.selectedTab = back }
    }

    /// The list's title; while the Mac keeps this page mounted behind another page, that page's
    /// (the deepest title wins the window's, and this one read "Chats" over Settings).
    private func windowTitle(_ chosen: ChosenChats) -> String {
        if !pageShown { return model.selectedTab.title }
        if selecting { return chosen.title }
        return "Chats"
    }

    private var profileMenu: some View {
        Menu {
            ChatListProfileItems()
        } label: {
            // A fixed-size avatar: a text label changed width with each profile name and the bar
            // visibly jumped as it re-laid out.
            // A rendered, untinted image: live glass went murky on the toolbar's glass and a
            // painted view picked up the toolbar's tint in light mode.
            // Memoised: drawn afresh on every pass it flashed while the bar re-laid out (a pull).
            BarFaceCircle(profile: model.listChipProfile ?? "?", size: 26, scheme: colorScheme)
                .accessibilityLabel("Profile: \(model.listChipProfile ?? "none")")
        }
        .accessibilityIdentifier("chats.profile")
        .id("\(prefs.botColorsRaw)|\(prefs.botAvatarsRaw)|\(prefs.glassAll)|\(colorScheme == .light)")
    }

    /// Sort on its own button: inside the filter menu it sat under every project, a long
    /// scroll away once there were many.
    private var sortItems: some View { ChatListSortItems() }

    #if os(macOS)
    /// Refresh, sort, filters and Select in one menu.
    private var viewMenu: some View {
        Menu {
            Button { Task { await refresh() } } label: { MenuLabel("Refresh", systemImage: "arrow.clockwise") }
            Menu { sortItems.pickerStyle(.inline).labelsHidden() } label: { MenuLabel("Sort By", systemImage: "arrow.up.arrow.down") }
            filterItems
        } label: {
            Label(filtering ? "View options (filters on)" : "View options", systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .help(filtering ? "Sort and filters (filters on)" : "Sort and filters")
        .accessibilityIdentifier("chats.filters")
    }

    /// New Chat: a click is a fresh chat with the current bot; hold, or right-click, for the
    /// sheet with bots, a project and a first message.
    private var composeMenu: some View {
        Menu {
            Button { model.newChatRequest = AppModel.NewChatRequest() } label: { MenuLabel("New Chat", systemImage: "square.and.pencil") }
            Button { model.askForNewChatSheet() } label: { MenuLabel("New Chat With…", systemImage: "person.2") }
        } label: {
            Label("New Chat", systemImage: "square.and.pencil")
        } primaryAction: {
            model.newChatRequest = AppModel.NewChatRequest()
        }
        .menuIndicator(.hidden)
        .disabled(model.runtime == nil)
        .help("New Chat (⌘N). Hold for bots, a project and a first message (⇧⌘N).")
        .accessibilityLabel("New Chat")
        .accessibilityHint("Starts a chat with the current bot. Hold for the bots and a project.")
        .accessibilityIdentifier("chats.compose")
    }

    /// Voice chat: a click is a fresh chat with the bot the list shows (the default bot under
    /// All bots), straight into voice mode in its window; hold, or right-click, for the bots.
    private var voiceMenu: some View {
        Menu {
            ForEach(model.runtime?.profiles ?? []) { p in
                Button { model.voiceChatRequest = .init(profile: p.name) } label: { MenuLabel(p.label, systemImage: "person.fill") }
            }
        } label: {
            Label("Voice Chat", systemImage: "mic.fill")
        } primaryAction: {
            model.voiceChatRequest = .init(profile: nil)
        }
        .menuIndicator(.hidden)
        .disabled(model.runtime == nil)
        .help("Voice chat with the current bot. Hold to choose a bot.")
        .accessibilityLabel("Voice Chat")
        .accessibilityHint("Starts a voice chat with the current bot. Hold to choose a bot.")
        .accessibilityIdentifier("chats.voice")
    }
    #endif

    private var sortMenu: some View {
        Menu {
            sortItems
        } label: {
            Image(systemName: prefs.choices.sort == .recent ? "arrow.up.arrow.down" : "arrow.up.arrow.down.circle.fill")
                .accessibilityLabel("Sort: \(prefs.choices.sort.rawValue)")
        }
        .accessibilityIdentifier("chats.sort")
    }

    private var filterMenu: some View {
        Menu {
            filterItems
        } label: {
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .accessibilityLabel(filtering ? "Filters (on)" : "Filters")
        }
        .simultaneousGesture(TapGesture().onEnded { Smooth.animate("viewMenu") })
        .accessibilityIdentifier("chats.filters")
    }

    /// The View menu's two rows (#698). Inside another menu a submenu's row is drawn from its label, and a label
    /// that is an image alone made a row with a symbol and no word. Each row here is a stock labeled row, the word
    /// with its symbol, and holds what the button of the same name holds where it stands alone in a bar
    /// (`sortMenu`, `filterMenu`, which stay symbol only). The symbols still tell the state: filled when the order
    /// is not Recent, filled when a filter is on.
    private var viewSortRow: some View {
        Menu {
            sortItems
        } label: {
            MenuLabel("Sort", systemImage: prefs.choices.sort == .recent ? "arrow.up.arrow.down" : "arrow.up.arrow.down.circle.fill")
        }
        .accessibilityIdentifier("chats.sort")
    }

    private var viewFilterRow: some View {
        Menu {
            filterItems
        } label: {
            MenuLabel("Filter", systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("chats.filters")
    }

    private var filterItems: some View { ChatListFilterItems() }

    /// The filters and the sort applied to the loaded (or searched) sessions.
    private func filtered(_ list: [StoredSession], runtime: GatewayRuntime) -> [StoredSession] {
        #if DEBUG
        ChatListProbe.shared.noteFiltered()
        #endif
        // A scheduled task's run with no messages is never listed, nor found (#673).
        var out = list.filter(ScheduledChats.isListed)
        let choices = prefs.choices
        switch choices.show {
        case .all: break
        case .needsYou: out = out.filter { runtime.needsAttention.contains($0.id) }
        case .working: out = out.filter { runtime.chatForStored($0.id)?.isRunning ?? false }
        case .pinned: out = out.filter { $0.pinned == true }
        }
        if !choices.archived { out = out.filter { $0.archived != true } }
        // The kanban workers' chats, while the filter has them out (#838), and the scheduled tasks'. The list isn't asked for
        // them then, but a search's answer has them, and so have the rows from before the next load.
        if !choices.kanban { out = out.filter { !KanbanChats.isKanban($0) } }
        if !choices.scheduled { out = out.filter { !ScheduledChats.isScheduled($0) } }
        if prefs.project != .any {
            // Each chat by its own bot's grouping. One whose bot can't be told is in no project.
            let projects = runtime.projects, readFor = rowsFor, now = listedBots
            out = out.filter { s in
                guard let bot = try? RowOwner(s.profile, readFor: readFor, now: now).name() else { return prefs.project == .none }
                return prefs.project.lets(s.id, of: bot) { projects.projectID(forSession: $0, of: $1) }
            }
        }
        // Every order keeps pinned chats first; within each half the chosen key decides, and
        // equal keys fall back to most recent (the sort is not stable on its own).
        func recent(_ a: StoredSession, _ b: StoredSession) -> Bool { (a.lastActive ?? a.startedAt ?? 0) > (b.lastActive ?? b.startedAt ?? 0) }
        func text(_ a: String, _ b: String, _ x: StoredSession, _ y: StoredSession) -> Bool {
            let c = a.localizedCaseInsensitiveCompare(b)
            return c == .orderedSame ? recent(x, y) : c == .orderedAscending
        }
        func shortModel(_ s: StoredSession) -> String { (s.model ?? "").split(separator: "/").last.map(String.init) ?? (s.model ?? "") }
        out.sort { a, b in
            let pa = a.pinned ?? false, pb = b.pinned ?? false
            if pa != pb { return pa }
            switch choices.sort {
            case .name: return text(a.displayTitle, b.displayTitle, a, b)
            case .bot: return text(a.profile ?? "", b.profile ?? "", a, b)
            case .model: return text(shortModel(a), shortModel(b), a, b)
            case .recent: return recent(a, b)
            }
        }
        return out
    }

    private func connectionSymbol(_ s: SocketState) -> String {
        switch s {
        case .open: return "checkmark.circle.fill"
        case .connecting, .reconnecting, .unreachable(.restarting, _): return "arrow.triangle.2.circlepath"
        case .authRejected, .failed: return "xmark.octagon.fill"
        case .unreachable: return "exclamationmark.triangle.fill"
        case .idle: return "circle"
        }
    }

    #if os(macOS)
    /// The Mac's search field, pinned over the list (the window toolbar put it at the far end,
    /// over the open chat). The phone uses the native `.searchable` drawer instead.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(searchPromptText, text: $searchText)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onExitCommand { searchText = ""; searchFocused = false }
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    // A 28 pt target around the 13 pt glyph; the negative padding keeps its place
                    // and the field's width as they were.
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
                .padding(.horizontal, -7.5).padding(.vertical, -6)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: .capsule)
        // The whole capsule is the field: a click beside the 16 pt line of text (the glass, the
        // padding) went nowhere. The text field and the clear button keep their own clicks.
        .contentShape(.capsule)
        .onTapGesture { searchFocused = true }
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 6)
    }
    #endif

    @ViewBuilder private func list(_ runtime: GatewayRuntime, held: [StoredSession]) -> some View {
        let order = ordered(held, runtime: runtime)
        let scheduled = order.scheduled
        #if DEBUG
        let _ = Perf.tick("chatlist-body")
        #endif
        ScrollViewReader { proxy in
        List {
            #if os(macOS)
            topRows(runtime)
            // The scheduled tasks' chats, above the person's own, in a section of their own (#673).
            if !scheduled.isEmpty { scheduledSection(scheduled, runtime: runtime) }
            #else
            if flatGroups && prefs.scheduledOpen && !scheduled.isEmpty {
                // The closed Duo with the Scheduled section open (#697): the rows down to its last chat are the list's one
                // section, so the list's own gap after it is the break before the person's chats (#673), at the size
                // set below (`scheduledBreak`). Nothing else on the page ends a section there.
                Section {
                    topRows(runtime)
                    scheduledRows(scheduled, runtime: runtime)
                }
            } else {
                topRows(runtime)
                // The scheduled tasks' chats, above the person's own, in a section of their own (#673).
                if !scheduled.isEmpty { scheduledSection(scheduled, runtime: runtime) }
            }
            #endif
            switch order.content {
            case .grouped(let groups, let rooms):
                groupedRows(groups, rooms: rooms, runtime: runtime)
            case .flat(let entries):
                if entries.isEmpty && scheduled.isEmpty && !loading && emptyIsKnown {
                    if let waiting = model.needsSignIn {
                        ContentUnavailableView("Sign in to see your chats", systemImage: "person.badge.key",
                                               description: Text("\(waiting.name) has no sign-in on \(DeviceWords.this) yet."))
                            .listRowSeparator(.hidden)
                            #if os(iOS)
                            .listRowBackground(closedStrip ? Color.clear : nil)   // #693 (B2)
                            #endif
                    } else {
                        ContentUnavailableView(searchText.isEmpty ? "No chats yet" : "No results", systemImage: "bubble.left.and.bubble.right",
                                               description: Text(searchText.isEmpty ? "Start a new chat with the compose button." : "Try another search."))
                            .listRowSeparator(.hidden)
                            #if os(iOS)
                            .listRowBackground(closedStrip ? Color.clear : nil)   // #693 (B2)
                            #endif
                    }
                }
                ForEach(entries) { entry in
                    switch entry {
                    case .session(let s): sessionRow(s, runtime: runtime)
                    case .room(let room): roomRow(room, runtime: runtime)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        #if os(iOS)
        // #693 (B2): on the closed Duo the page is one surface, as the Bots page is, so the side column stands on one
        // color from top to bottom. The rows' own backgrounds are cleared where the rows are made (the same tag).
        .scrollContentBackground(closedStrip ? .hidden : .automatic)
        .background(closedStrip ? Color(.systemBackground) : Color.clear)
        // #697: there the list's one gap between sections is the break after the open Scheduled section.
        .listSectionSpacing(flatGroups ? .custom(Self.scheduledBreak) : .default)
        #endif
        #if os(macOS)
        // The search field sits over the list it searches (in the top inset below), as in
        // Messages: in the window's toolbar it landed at the far end, over the open chat.
        .onChange(of: model.focusSearchRequest) { _, r in if r != nil { searchFocused = true } }
        // ⌥⌘↓ / ⌥⌘↑ from the Chat menu: the row after or before the open one.
        .onChange(of: model.chatStepRequest?.id) { _, _ in if let r = model.chatStepRequest { step(r.direction, runtime: runtime) } }
        #endif
        // Wider rows: the card hugs the screen edges and the rows their card.
        #if os(iOS)
        // On the closed Duo the trailing side keeps the list's own margin, so the rows end left of the side column as
        // every other tab's rows do (#693). The leading side is as it was.
        .contentMargins(.leading, ChatRowStyle.cardInset, for: .scrollContent)
        .contentMargins(.trailing, closedStrip ? nil : ChatRowStyle.cardInset, for: .scrollContent)
        #else
        .contentMargins(.horizontal, ChatRowStyle.cardInset, for: .scrollContent)
        #endif
        #if os(iOS)
        // The tab bar's room at the list's end, its own and constant (it replaces the root's): the
        // root's drops to 0 while a chat is up, and a list scrolled to its end had its offset
        // clamped to the shorter content then, so after Back it sat that much lower, 59 pt, its
        // last row under the bar (feedback on 1.5 (11): the list "drops" after a swipe back).
        // On the Duo and with stock bars enabled, Apple's stock TabView insets scroll content natively.
        .contentMargins(.bottom, model.tabBarVertical || model.isDuo || StockBars.enabled ? 0 : VoryTabBar.reservedHeight(in: windowGeometry) + 16, for: .scrollContent)
        #endif
        #if os(macOS)
        // The list runs a little way under the column's edge, which cut the scroll bar in half
        // down its length; the bar is brought back inside the column.
        .contentMargins(.trailing, 8, for: .scrollIndicators)
        #endif
        .overlay {
            if searchText.isEmpty ? sessions.isEmpty && (loading || emptyList == .waiting)
                : searchResults.isEmpty && searchProblem == nil && searchAnswered != searchKey && model.needsSignIn == nil { ProgressView() }
        }
        // `-vory-list-probe` (#858): the rows' ids for the delete checks, at the leading edge, off every row's center.
        .overlay(alignment: .leading) { ChatListReadout(sessions: sessions) }
        // Idle faces hold their blinks while the list moves (one write per phase change).
        .onScrollPhaseChange { _, phase in BotAmbient.shared.scrolling = phase != .idle }
        // At the foot of the list, like Mail's status line: at the top it lay over the first
        // chat's title. The list is anchored at its top, so the rows do not move when it
        // comes and goes.
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { SummaryProgressStrip() }
        #else
        // On the phone the tab bar floats over the pages and lists do not get its height as
        // safe area (RootView gives them a content margin instead), so a bottom inset still
        // lands behind the bar. The pill floats just above the bar, and at the bottom edge
        // when the bar is away (search with the keyboard up).
        .overlay(alignment: .bottom) { SummaryStripAboveBar() }
        #endif
        // A bar, not a plain inset: the rows fade out under it the way they do under the
        // toolbar, instead of showing through behind the search field. On the phone too (by request):
        // the system's search drawer sat exactly where the pull-to-refresh spinner draws, so
        // the spinner turned inside the field; our field is pinned above the list and the
        // spinner turns below it.
        .safeAreaBar(edge: .top, spacing: 0) { topBars(runtime) }
        .animation(.snappy, value: runtime.restartRequired == nil)
        .animation(.snappy, value: model.needsSignIn == nil)
        .onChange(of: scrollToTop) { _, _ in
            // The Scheduled section's row when there is one: it stands above the first chat (#673).
            let first = scheduled.isEmpty ? order.entries.first?.id : ScheduledChats.rowID
            if let first { withAnimation(.snappy) { proxy.scrollTo(first, anchor: .top) } }
        }
        }
    }

    /// What sits over the list: the search field on the Mac (the phone uses the native search
    /// drawer), then whatever needs saying.
    private func topBars(_ runtime: GatewayRuntime) -> some View {
        VStack(spacing: 0) {
            #if os(macOS)
            searchField
            #endif
            if let waiting = model.needsSignIn {
                GatewaySignInBanner(connection: waiting)
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let msg = runtime.restartRequired {
                RestartRequiredBanner(runtime: runtime, message: msg)
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    // MARK: Scheduled (#673)

    /// The rows as drawn: the person's chats, and the scheduled ones for their section. A search's results are one flat
    /// list, as they are with projects.
    private func parts(_ rows: [StoredSession]) -> (chats: [StoredSession], scheduled: [StoredSession]) {
        searchText.isEmpty ? ScheduledChats.split(rows) : (rows, [])
    }

    /// The Scheduled section: its row, which opens and closes it, and its chats while it's open, in the list's order.
    @ViewBuilder private func scheduledSection(_ runs: [StoredSession], runtime: GatewayRuntime) -> some View {
        #if os(macOS)
        // Open, its chats end in a band before the person's: the Mac's inset list draws no gap between sections and
        // no line of its own at a section's end, as the iPhone's and iPad's groups do, so the person's chats ran
        // straight on from them. The band is the list's own footer row: its content 16 pt of space with no words, its
        // line running the list's full width. Closed, its row is the break, and there's no band. The rows are the
        // iPhone's and iPad's, below.
        Section {
            ScheduledSectionRow(count: runs.count, open: prefs.scheduledOpen,
                                working: runs.filter { runtime.chatForStored($0.id)?.isRunning ?? false }.count,
                                waiting: runs.filter { runtime.needsAttention.contains($0.id) }.count,
                                onToggle: { withAnimation(.snappy) { prefs.scheduledOpen.toggle() } })
                .listRowInsets(EdgeInsets(top: 6, leading: ChatRowStyle.rowInset, bottom: 6, trailing: 8))
                .id(ScheduledChats.rowID)
            if prefs.scheduledOpen {
                ForEach(runs, id: \.listRowID) { s in sessionRow(s, runtime: runtime) }
            }
        } footer: {
            if prefs.scheduledOpen { Color.clear.frame(height: 16).accessibilityHidden(true) }
        }
        #else
        if flatGroups {
            // The closed Duo, the section closed (#697): its row is a row among the others. Open, the list makes the one
            // section itself (`list`).
            scheduledRows(runs, runtime: runtime)
        } else {
            Section { scheduledRows(runs, runtime: runtime) }
                // 59 (feedback on 58's open Duo): the break after the Scheduled card is the gap above it, between the
                // search field and the card, one rhythm down the column (it was the list's default, 35 pt, against 10).
                // This section alone: the project groups keep the list's default gap.
                .listSectionSpacing(.custom(Self.searchRhythm))
        }
        #endif
    }

    /// The rows above every chat: the gateway's error line, and the project the list is narrowed to.
    @ViewBuilder private func topRows(_ runtime: GatewayRuntime) -> some View {
        // Not signed in on this device: the banner above says so and has the button; the
        // gateway's own "session expired" line under it would only repeat it in red.
        // A search's own line first while searching: its results aren't all there is.
        if let line = (searchText.isEmpty ? nil : searchProblem) ?? errorText, model.needsSignIn == nil { Text(line).foregroundStyle(.red).font(.footnote) }
        // Which project the list is narrowed to, since the rows' own chips are hidden then.
        if prefs.project != .any {
            HStack(spacing: 8) {
                let line = ChatProjectGroups.filterLine(prefs.project, projects: runtime.projects)
                if let p = line.project { ProjectIcon(project: p, size: 22) }
                else { Image(systemName: prefs.project == .none ? "folder.badge.questionmark" : "folder").foregroundStyle(.secondary) }
                Text(line.words).font(.subheadline.weight(.medium))
                Spacer()
                Button("Show all") { withAnimation { prefs.project = .any } }.font(.subheadline).buttonStyle(.borderless)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 16))
        }
    }

    #if !os(macOS)
    /// The Scheduled section's rows on the iPhone and iPad: its own row, and its chats while it's open.
    @ViewBuilder private func scheduledRows(_ runs: [StoredSession], runtime: GatewayRuntime) -> some View {
        ScheduledSectionRow(count: runs.count, open: prefs.scheduledOpen,
                            working: runs.filter { runtime.chatForStored($0.id)?.isRunning ?? false }.count,
                            waiting: runs.filter { runtime.needsAttention.contains($0.id) }.count,
                            onToggle: { withAnimation(.snappy) { prefs.scheduledOpen.toggle() } })
            .listRowInsets(EdgeInsets(top: 6, leading: ChatRowStyle.rowInset, bottom: 6, trailing: 8))
            #if os(iOS)
            .listRowBackground(closedStrip ? Color.clear : nil)   // #693 (B2)
            #endif
            .id(ScheduledChats.rowID)
        if prefs.scheduledOpen {
            ForEach(runs, id: \.listRowID) { s in sessionRow(s, runtime: runtime) }
        }
    }
    #endif

    // MARK: Grouped by project

    private var collapsed: Set<String> { ChatProjectGroups.collapsed(prefs.collapsedRaw) }

    /// Projects on top, each opening to its chats: when the switch is on, the gateway has
    /// projects, and the list is not already narrowed to one or showing search results.
    private func grouped(_ runtime: GatewayRuntime) -> Bool {
        ChatProjectGroups.isGrouped(byProject: prefs.choices.layout == .byProject, filter: prefs.project, search: searchText, projects: runtime.projects)
    }

    /// The projects of the list's bot, whichever is selected; with every bot listed the selected one's, and the others'.
    private func groups(_ rows: [StoredSession], runtime: GatewayRuntime) -> [ChatProjectGroup] {
        let store = runtime.projects, bot = listedBots.bot, own = store.scope(of: bot)
        return ChatProjectGroups.make(rows, own: own?.projects ?? [], membership: own?.membership ?? [:], selected: bot ?? runtime.selectedProfile,
                                      others: listedBots.several ? store.others : [:], keepEmpty: !filtering)
    }

    @ViewBuilder private func groupedRows(_ groups: [ChatListOrder.Group], rooms: [Room], runtime: GatewayRuntime) -> some View {
        ForEach(groups) { g in
            if flatGroups {
                // A row where a section's header was (#697): the header's own room around it, said as a header.
                projectHeader(g.project, folded: g.folded, runtime: runtime, asRow: true)
                    .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                    .listRowBackground(Color.clear)
                projectRows(g, runtime: runtime)
            } else {
                Section { projectRows(g, runtime: runtime) } header: { projectHeader(g.project, folded: g.folded, runtime: runtime, asRow: false) }
            }
        }
        if !rooms.isEmpty {
            if flatGroups {
                Text("Group chats").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
                ForEach(rooms, id: \.listRowID) { roomRow($0, runtime: runtime) }
            } else {
                Section("Group chats") { ForEach(rooms, id: \.listRowID) { roomRow($0, runtime: runtime) } }
            }
        }
    }

    /// A project's chats under its header: the first few, "Show all", or the line that says there are none.
    @ViewBuilder private func projectRows(_ g: ChatListOrder.Group, runtime: GatewayRuntime) -> some View {
        if !g.folded {
            ForEach(g.visible, id: \.listRowID) { s in sessionRow(s, runtime: runtime, showProject: false) }
            if g.visible.count < g.project.sessions.count {
                Button { withAnimation(.snappy) { _ = shownInFull.insert(g.id) } } label: {
                    Text("Show all \(g.project.sessions.count)").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.borderless)
            }
            if g.project.sessions.isEmpty {
                Text("No chats here yet.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func projectHeader(_ g: ChatProjectGroup, folded: Bool, runtime: GatewayRuntime, asRow: Bool) -> ProjectSectionHeader {
        ProjectSectionHeader(group: g, collapsed: folded,
                             working: g.sessions.filter { runtime.chatForStored($0.id)?.isRunning ?? false }.count,
                             waiting: g.sessions.filter { runtime.needsAttention.contains($0.id) }.count,
                             showBot: listedBots.several,
                             asRow: asRow,
                             onToggle: { withAnimation(.snappy) { prefs.collapsedRaw = ChatProjectGroups.toggled(prefs.collapsedRaw, g.id) } },
                             onNewChat: selecting ? nil : { startChat(in: g, runtime: runtime) })
    }

    /// The + on a project: a fresh chat with that project's bot, working in its folder. On the chats in no project, one
    /// with the bot the list shows.
    private func startChat(in g: ChatProjectGroup, runtime: GatewayRuntime) {
        open(ChatRoute(storedID: nil, title: nil, profile: g.profile ?? listedBots.bot ?? runtime.selectedProfile, cwd: g.project?.startPath))
    }

    // MARK: Selecting several chats

    /// What the list holds with its filters on, in its order.
    private var listed: [StoredSession] { runtime.map { filtered(searchText.isEmpty ? sessions : searchResults, runtime: $0) } ?? [] }

    /// The chosen chats: what the title and the question count, and what the actions act on. Out of what the list holds with
    /// its filters on, not of all that is loaded: with "Needs you" on, a chosen chat leaves the list once it's answered on
    /// another device, and it was still counted, and deleted with the others (#1001). A folded project's chats are held too.
    private func chosen(in held: @autoclosure () -> [StoredSession]) -> ChosenChats {
        ChosenChats(selection, in: rowsAreTheirs ? held() : [], readFor: rowsFor) { runtime?.isKnownBotChat($0) == true }
    }
    /// The same at a tap.
    private var chosenNow: ChosenChats { chosen(in: listed) }

    /// Whether the rows came from the gateway in use. Right after a switch they're still the last one's, until the list is read.
    private var rowsAreTheirs: Bool { runtime.map { (searchText.isEmpty ? sessionsFrom : searchedOn) == $0.connection.id } ?? false }

    private var roomsAreTheirs: Bool { runtime.map { listedRooms.connection == $0.connection.id } ?? false }

    /// A tap's change to chats of the list, sent to the gateway they're on or to none.
    private func send(_ change: @escaping @MainActor () async -> Void) {
        guard rowsAreTheirs, let gateway = runtime?.connection.id else { return }
        Task { if runtime?.connection.id == gateway { await change() } }
    }

    /// Whose chats the list shows. A chat opened with another bot changes nothing here.
    private var source: ListSource { ListSource(gateway: runtime?.connection.id, bot: listedBots.bot, allBots: listedBots.several) }

    /// Another gateway, or another bot: what was asked about the last one's chats goes, and so does the choice (#1006). A Delete
    /// went to the new gateway with the old one's chats.
    private func leaveChats() {
        pendingDelete = nil
        pendingRoomDelete = nil
        pendingDeleteMany = false
        moving = nil
        if selecting { endSelecting() }
    }

    private func endSelecting() { withAnimation(selectMotion) { selecting = false; selection = [] } }

    private func moveSelected() {
        let now = chosenNow
        if !now.isEmpty { moving = now }
    }

    private func archiveSelected() {
        let now = chosenNow
        guard !now.isEmpty else { return }
        endSelecting()
        send { await archive(now) }
    }

    private func askToDelete() {
        let now = chosenNow
        guard !now.isEmpty else { return }
        asked = now
        pendingDeleteMany = true
    }

    /// Delete in select mode, its question answered: of the chats it asked about, those still in the list. The chosen rows
    /// go in the same update that ends select mode, before the gateway is asked,
    /// as a single chat's row goes at once (`delete(_ s:)`). Left until every delete had answered, they went in an update
    /// of their own after select mode had ended, and the list could keep showing them, with other rows twice, until it
    /// was scrolled (#858). A refusal brings its chat's row back at once (`delete(_ list:)`).
    private func deleteSelected() {
        guard let runtime, let list = asked?.still(in: chosenNow), !list.isEmpty else { endSelecting(); return }
        // One whose bot can't be told keeps its row: nothing is sent for it.
        let ids = Set(list.owned(now: listedBots).filter { $0.owner != .unknown }.map { $0.s.id })
        // Animated where select mode is (a wide window, the Mac): a list read that lands in it waits it out, as one in a
        // row's move does (`movingUntil`). The phone's is not animated, so nothing waits there.
        if selectMotion != nil { movingUntil = Date().addingTimeInterval(Self.moveLength) }
        let taken = withAnimation(selectMotion) {
            selecting = false; selection = []
            return TakenRows(ids, from: &sessions, &searchResults, &dropped, on: runtime.connection.id, search: searchKey)
        }
        send { await delete(list, taken) }
    }

    /// Select mode on and off. Not animated where the pages had the cut (#372): a row is a
    /// different view while selecting (`rowLink`), so animated it cross-fades, its words doubled
    /// for a moment, rather than sliding over for the circle. As 24 until the row is reworked to
    /// slide. A wide window's list (iPad) keeps its step: it sits in a split view's column, in
    /// UIKit's hosting like a pushed chat, which the cut did not reach (likely the same for the
    /// column; not recorded). The Mac never had the cut.
    private var selectMotion: Animation? { (StockBars.enabled || MorphTopBar.cutsPages) && !model.wideLayout ? nil : .snappy }

    /// What the morph bar shows while selecting (#408): nil when not selecting, the page is not on
    /// show, or the bar is not over the list (a wide window, the Mac: the toolbar has them).
    private func selectBarState(_ chosen: ChosenChats) -> AppModel.ChatsSelect? {
        guard selecting, pageShown, MorphTopBar.active(model) else { return nil }
        return AppModel.ChatsSelect(title: chosen.title,
                                    canAct: !chosen.isEmpty,
                                    canMove: runtime?.projects.available == true && runtime?.projects.canMove == true)
    }

    @ViewBuilder private func selectionActions(_ chosen: ChosenChats) -> some View {
        let none = chosen.isEmpty
        if let runtime, runtime.projects.available == true, runtime.projects.canMove {
            Button { moveSelected() } label: { Label("Move to Project", systemImage: "folder") }
                .disabled(none).help("Move to Project").accessibilityIdentifier("chats.select.move")
        }
        Button { archiveSelected() } label: { Label("Archive", systemImage: "archivebox") }
            .disabled(none).help("Archive").accessibilityIdentifier("chats.select.archive")
        Button(role: .destructive) { askToDelete() } label: { Label("Delete", systemImage: "trash") }
            .disabled(none).help("Delete").accessibilityIdentifier("chats.select.delete")
    }

    private func archive(_ list: ChosenChats) async {
        guard let runtime else { return }
        // Whose chats they are is settled at the tap: another bot can be chosen for the list before the last one is sent.
        let tap = runtime.chatTap(), chats = list.owned(now: listedBots).filter { $0.s.archived != true }
        var failed: [(StoredSession, Error)] = []
        for (s, owner) in chats {
            do { try await runtime.archiveChat(s.id, title: s.title, profile: owner.name(), unpin: s.pinned == true, tap: tap) }
            catch { failed.append((s, error)) }
        }
        // One alert for the batch, not one per chat (and not a red line the reload below clears).
        if let (first, error) = failed.first {
            actionFailure = ActionFailure(title: failed.count == 1 ? "Could not archive \(Self.named(first, on: runtime))" : "Could not archive \(failed.count) chats",
                                          message: PinSupport.reason(error))
        }
        // The chats archived marked so in the list before it's read again, as a row's own Archive does (`patch`): the
        // gateway may leave them out of its list now (#474), and the list keeps a left-out chat's flags as they were.
        let done = Set(chats.map { $0.s.id }).subtracting(failed.map { $0.0.id })
        // Not in the rows of a gateway that was picked meanwhile.
        if sessionsFrom == runtime.connection.id {
            withAnimation(.snappy) {
                for i in sessions.indices where done.contains(sessions[i].id) { sessions[i].archived = true; sessions[i].pinned = false }
            }
        }
        await loadNow()
    }

    private func delete(_ list: ChosenChats, _ taken: TakenRows) async {
        guard let runtime else { return }
        let tap = runtime.chatTap(), chats = list.owned(now: listedBots)
        var failed: [(StoredSession, Error)] = []
        // Their rows are gone already and their ids held (`deleteSelected()`).
        for (s, owner) in chats {
            // A refusal is said, and the chat stays: swallowed, it came back with the next list as if deleted and
            // undeleted by itself (#467, a newer Hermes refusing every delete without its revision).
            do { try await runtime.deleteChat(s.id, title: s.title, profile: owner.name(), tap: tap) }
            catch { failed.append((s, error)); await putBack(s.id, of: taken) }
        }
        if let (first, error) = failed.first {
            actionFailure = ActionFailure(title: failed.count == 1 ? "Could not delete \(Self.named(first, on: runtime))" : "Could not delete \(failed.count) chats",
                                          message: PinSupport.reason(error))
            // Read again all the same: only the rows the results had were put back.
            searchAnswered = nil
            if !searchText.isEmpty { await search(searchText) }
        }
        await loadNow()
    }

    /// The chat stays: the gateway refused its delete, or couldn't be asked. Its row is back at once (#1004), not animated, and
    /// after a row's move under way (`movingUntil`).
    private func putBack(_ id: String, of taken: TakenRows) async {
        _ = await Self.settled(after: movingUntil.timeIntervalSinceNow, wanted: { true })
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            taken.putBack(id, to: &sessions, &searchResults, &dropped, listOf: sessionsFrom,
                          bots: listedBots, needsYou: runtime?.needsAttention.contains(id) ?? false, resultsOf: searchedOn, search: searchKey)
        }
    }

    /// A pull, or Refresh on the Mac. When the gateway has not answered for its bots yet (the
    /// first answer failed and the socket stayed up, so no reconnect asks again), ask for them
    /// first: with All bots the list cannot load without them. Only here, not in `load()`,
    /// which every trigger calls.
    private func refresh() async {
        if let runtime, !runtime.profilesLoaded { await runtime.loadProfiles() }
        await loadNow()
    }

    /// Refresh Chats from the keyboard (Cmd-R). A held key repeats many times a second: a load at once only when
    /// none is running and the last by hand began a window ago (`beginManualFromKey()`), otherwise folded as a
    /// request into the window.
    private func refreshFromKey() async {
        if let runtime, !runtime.profilesLoaded { await runtime.loadProfiles() }
        guard let generation = listLoads.beginManualFromKey() else { return }
        defer { listLoads.finishManual(generation: generation) }
        await load()
    }

    /// Reload at once, skipping the window: the person did something and wants to see it (a pull,
    /// a pin, a delete). It counts as the window's load, so the coalescer does not read the same
    /// gateway twice for the same moment; requests landing during it get the trailing load.
    private func loadNow() async {
        let generation = listLoads.beginManual()
        defer { listLoads.finishManual(generation: generation) }
        await load()
    }

    /// The gateway's bot names once it has answered for them, nil before: the list's reload
    /// trigger when they arrive or change.
    private var loadedBotNames: [String]? {
        guard let runtime, runtime.profilesLoaded else { return nil }
        return runtime.profiles.map(\.name)
    }

    /// The gateway has named its bots: the default bot as the app starts, and never one that's gone.
    private func settleList() {
        guard let runtime, let bots = loadedBotNames, prefs.gateway == runtime.connection.id else { return }
        prefs.settle(bots: bots, selected: runtime.selectedProfile, defaultBot: runtime.defaultProfile)
    }

    /// What the list shows, as one key for `LoadCoalescer.keyed(_:)`: the gateway, the list's bot or every bot, the chats it
    /// asks for only while they're shown (Archived, Kanban, Scheduled), and the bots' names once they have arrived ("-"
    /// before). Not the selected bot: opening a chat selects its bot, and the list stays as it is.
    private var listKey: String {
        let c = prefs.choices
        return [runtime?.connection.id.uuidString ?? "", listedBots.cache ?? "", "\(c.archived)", "\(c.kanban)", "\(c.scheduled)",
                loadedBotNames?.joined(separator: ",") ?? "-"].joined(separator: "|")
    }

    /// The bots whose chats a search looks through, as the list shows them (#874). For every bot's, until the gateway has
    /// answered for its bots, the selected one, "" when none is.
    private var searchedBots: [String] { Self.searchedBots(listedBots, selected: runtime?.selectedProfile) }
    nonisolated static func searchedBots(_ listed: ListedBots, selected: String?) -> [String] {
        listed == .waiting ? [selected ?? ""] : listed.asked
    }

    /// The search field's words (#874): whose chats a search looks through, so a search of one bot doesn't read as one of
    /// them all. Several bots by how many, one by its name, and the plain words with none chosen.
    nonisolated static func searchPrompt(bots: [String]) -> String {
        guard bots.count < 2 else { return "Search \(bots.count) bots' chats" }
        guard let bot = bots.first, !bot.isEmpty else { return "Search chats" }
        return "Search \(bot)'s chats"
    }
    /// `searchPrompt` for the bots searched now, by the names the list shows them by.
    private var searchPromptText: String {
        Self.searchPrompt(bots: searchedBots.map { bot in bot.isEmpty ? "" : runtime?.profiles.first { $0.name == bot }?.label ?? bot })
    }

    /// What a search is of, as one key: the gateway, the list ("-" until the gateway has named its bots, while every bot's is
    /// asked for), the bots, and the words. The list too, not only whom it asks: the results say which list they're for
    /// (`searchedFor`), and before the names every bot's list asks the selected one alone, as that bot's own does.
    private var searchKey: String {
        [runtime?.connection.id.uuidString ?? "", listedBots == .waiting ? "-" : listedBots.cache ?? "", searchedBots.joined(separator: ","), searchText].joined(separator: "|")
    }

    /// How long the typing has to rest before every bot is asked: each search of All bots is one request a bot.
    static let searchPause: Duration = .milliseconds(300)
    /// How long the first bots' matches wait for the others', so the rows come in once and not a bot at a time.
    static let searchHold: Duration = .seconds(1)

    /// What the page says with no chat in the list: that there are none; the wheel, while the gateway hasn't answered for its
    /// bots and so nobody has been asked for a chat; or nothing of its own, under the red line (#871). A gateway that needs a
    /// sign-in has its own words in place of "No chats yet".
    enum EmptyList { case known, waiting, failed }
    private var emptyList: EmptyList {
        Self.emptyList(canList: listedBots != .waiting,
                       line: errorText, needsSignIn: model.needsSignIn != nil)
    }
    nonisolated static func emptyList(canList: Bool, line: String?, needsSignIn: Bool) -> EmptyList {
        if needsSignIn { return .known }
        if !canList { return .waiting }
        return line == nil ? .known : .failed
    }

    /// Whether an empty list means there are no chats, or no results: those once every bot has answered.
    private var emptyIsKnown: Bool {
        searchText.isEmpty ? emptyList == .known : searchAnswered == searchKey || model.needsSignIn != nil
    }

    /// The list's request: the most recent chats, a page of `limit`, with archived chats asked for only while the
    /// Archived filter shows them (#474). A Hermes that leaves them out unless asked (`archived=exclude`, its default
    /// since 1eda335a) sent none, so turning Archived on showed nothing; and with them hidden, they aren't asked for, so
    /// the page's rows aren't spent on chats nobody sees. An older Hermes ignores the parameter and lists every chat;
    /// the filter on the device (`filtered`) still hides the archived ones there. Without the scheduled tasks' chats,
    /// which are asked for apart (`ScheduledChats.query`): on a gateway whose tasks run every few minutes, a page of 100
    /// held only hours of their runs, and the person's own chats fell off it (#673). The kanban workers' chats the same
    /// way, once the filter has them out: on a busy board the page would hold its dispatches instead (#838). Shown, as
    /// by default, they come back on the page, and the device's filter has nothing to hide.
    nonisolated static func listQuery(limit: Int, showArchived: Bool, showKanban: Bool = true) -> [URLQueryItem] {
        [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: String(limit)),
         URLQueryItem(name: "archived", value: showArchived ? "include" : "exclude"),
         URLQueryItem(name: "exclude_sources", value: showKanban ? ScheduledChats.source : "\(ScheduledChats.source),\(KanbanChats.source)")]
    }

    /// Asks every bot at once and gives each one's rows by its name, each row marked with the bot it was asked of unless
    /// the gateway named one. A bot whose request failed isn't in the answer: one that timed out threw away what every
    /// other bot had sent, and the list stood still (#871). When all of them failed, the first one's error is thrown, in
    /// the order of `bots`. "" asks for whichever bot the gateway has in use, and its rows stay unmarked.
    ///
    /// With a `hold`, `soFar` gets the answers in hand, and the bots whose request has failed, once that long has passed
    /// with some bot still to answer, then again as each late one answers or fails (#874); never with no answer in hand, and
    /// never when every bot is done within it.
    static func askEachBot(_ bots: [String], hold: Duration? = nil,
                           sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                           for rows: @escaping @Sendable (String) async throws -> [StoredSession],
                           soFar: ([String: [StoredSession]], Set<String>) -> Void = { _, _ in }) async throws -> [String: [StoredSession]] {
        guard !bots.isEmpty else { return [:] }
        var answers: [String: [StoredSession]] = [:]
        var failures: [String: any Error] = [:]
        // nil is the hold, over.
        await withTaskGroup(of: (String, Result<[StoredSession], any Error>)?.self) { group in
            for bot in bots {
                group.addTask {
                    do {
                        return (bot, .success(try await rows(bot).map { var s = $0; if s.profile?.isEmpty ?? true { s.profile = bot.isEmpty ? nil : bot }; return s }))
                    } catch { return (bot, .failure(error)) }
                }
            }
            if let hold { group.addTask { try? await sleep(hold); return nil } }
            var holding = true
            for await item in group {
                switch item {
                case nil: holding = false
                case (let bot, .success(let rows))?: answers[bot] = rows
                case (let bot, .failure(let error))?: failures[bot] = error
                }
                // Every bot has answered: a hold still running has nothing left to wait for.
                if answers.count + failures.count == bots.count { group.cancelAll(); break }
                if !holding, !answers.isEmpty, !Task.isCancelled { soFar(answers, Set(failures.keys)) }
            }
        }
        // Canceled, every request under way fails: not the bots' doing.
        try Task.checkCancellation()
        if answers.isEmpty, let first = bots.compactMap({ failures[$0] }).first { throw first }
        return answers
    }

    /// The bots' answers as one list, in the order of `bots`, whichever answered first: a chat the gateway lists under
    /// several bots kept whichever listing arrived first, so its bot and avatar flipped between loads (2026-10-12: "the
    /// bots and chats glitch out"). One row per chat: a gateway whose bots share a store (and the mock) lists the same
    /// chat under every bot, and All bots showed each one twice.
    nonisolated static func oneList(_ answers: [String: [StoredSession]], bots: [String]) -> [StoredSession] {
        var seen = Set<String>()
        return bots.flatMap { answers[$0] ?? [] }.filter { seen.insert($0.id).inserted }
    }

    /// The rows in `old` of the bots whose request failed, without the chats another bot's answer has in `new` (#871).
    nonisolated static func kept(_ old: [StoredSession], of failed: Set<String>, besides new: [StoredSession]) -> [StoredSession] {
        guard !failed.isEmpty else { return [] }
        let listed = Set(new.map(\.id))
        return old.filter { failed.contains($0.profile ?? "") && !listed.contains($0.id) }
    }

    /// `new`, with each chat `old` has under a bot that didn't answer still that bot's: several bots can list one chat,
    /// and its bot and face changed to another's until the next load they all answered (#871).
    nonisolated static func staying(_ new: [StoredSession], with unanswered: Set<String>, in old: [StoredSession]) -> [StoredSession] {
        guard !unanswered.isEmpty else { return new }
        let theirs = Dictionary(old.filter { unanswered.contains($0.profile ?? "") }.map { ($0.id, $0.profile) }, uniquingKeysWith: { first, _ in first })
        return new.map { var s = $0; if let bot = theirs[s.id] { s.profile = bot }; return s }
    }

    /// The list's line for the bots whose chats are missing from it: one by what it's called, several by how many; nil
    /// for none.
    nonisolated static func missingLine(_ bots: [String]) -> String? {
        guard let first = bots.first else { return nil }
        return bots.count == 1 ? "Couldn't load \(first)'s chats." : "Couldn't load the chats of \(bots.count) bots."
    }

    /// The list's line when it, or a search of it, got no answer. That's said in Vory's words: the system's own ("The
    /// request timed out.") didn't say what had failed (#871). An answer that says what to do (a session that ended, a
    /// gateway that is restarting) is shown as it came.
    nonisolated static func problemLine(_ error: any Error, searching: Bool = false) -> String {
        if case .transport? = error as? HermesAPIError { return searching ? "Couldn't search your chats." : "Couldn't refresh the chat list." }
        return error.localizedDescription
    }

    /// Lets a row's move under way play out for `seconds`, then says whether the load that waited is still wanted: not once
    /// it was canceled, or the list shows something else (another gateway, another bot, Archived). It's the last wait before
    /// a load writes, and a load that didn't ask again wrote its rows under the gateway picked meanwhile (#871).
    static func settled(after seconds: TimeInterval,
                        sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                        wanted: () -> Bool) async -> Bool {
        if seconds > 0 { try? await sleep(seconds) }
        return !Task.isCancelled && wanted()
    }

    private func load() async {
        guard let runtime else { return }
        let shown = listKey
        // The bots this load asks; the key above changes with them.
        let listed = prefs.listed(runtime)
        let cacheProfile = listed.cache
        // Another gateway: the chats deleted or held on the last one are let go, and so are its rows, its group chats and its red line.
        // A bot there whose request fails keeps its rows (below), and they're never another gateway's, where a bot can have
        // the same name.
        if dropped.connection != runtime.connection.id { dropped.follow(runtime.connection.id) }
        if heldRows.connection != runtime.connection.id { heldRows.follow(runtime.connection.id) }
        if listedRooms.connection != runtime.connection.id { listedRooms.follow(runtime.connection.id) }
        if sessionsFrom != runtime.connection.id { sessions = []; errorText = nil; sessionsFrom = runtime.connection.id }
        if sessions.isEmpty {
            sessions = dropped.filter(listed.marked(SessionCache.load(connection: runtime.connection.id, profile: cacheProfile)), on: runtime.connection.id)
            sessionsFor = listed
            // A cold launch before the bot is known: any list for this gateway beats a blank page.
            if sessions.isEmpty {
                sessions = dropped.filter(SessionCache.loadAny(connection: runtime.connection.id), on: runtime.connection.id)
                sessionsFor = nil
            }
        }
        // All bots before the bots are known (a cold launch: every trigger, the socket's opening
        // included, can come before /api/profiles answers): nothing to ask for yet, and the empty
        // answer wiped the list until another page loaded it again (feedback on 1.5 (20)). The list
        // loads once the bots arrive (the `profiles` trigger above).
        guard listed != .waiting else { return }
        loading = sessions.isEmpty; defer { loading = false }
        // The projects with the rows, as part of this load: read beside them and awaited at the end. A load that is
        // canceled (another bot, the list gone) stops waiting, and asks for no more of the other bots. The store's own
        // reads are shared and coalesced, and go on without it; this only asks for them.
        let projects = runtime.projects, asked = listed.asked
        async let projectsRead: Void = projects.refreshForList(asked)
        do {
            let bots = listed.asked, page = listed.page
            let choices = prefs.choices
            // Each row carries the bot it was listed for: opening it later must not depend on which bot is selected by then.
            let answers = try await Self.askEachBot(bots) { bot in
                // The bot's chats, and apart from them its scheduled chats with a reply (#673), unless those are left out.
                try await ScheduledChats.fetch(
                    chats: {
                        let r: SessionListResponse = try await runtime.api.get("/api/sessions", query: Self.listQuery(limit: page, showArchived: choices.archived, showKanban: choices.kanban), profile: bot)
                        return r.sessions
                    },
                    scheduled: {
                        guard choices.scheduled else { return [] }
                        let r: SessionListResponse = try await runtime.api.get("/api/sessions", query: ScheduledChats.query(limit: ScheduledChats.limit, showArchived: choices.archived), profile: bot)
                        return r.sessions
                    })
            }
            var all = Self.oneList(answers, bots: bots)
            // The bots whose request failed while another's didn't.
            let failed = Set(bots).subtracting(answers.keys)
            // Canceled, or the answer is for a list no longer shown (another gateway, another bot, Archived): the load for
            // the one that is has its own.
            guard !Task.isCancelled, listKey == shown else { return }
            // By what the gateway sent, so before any kept row: the app's own rows for running chats (below) carry a pin
            // whether the gateway keeps them or not. Nothing to go by when the bots that answered have no chats.
            if failed.isEmpty || !all.isEmpty { pinsKept = PinSupport.kept(rows: all, connection: runtime.connection.id) }
            // A bot whose request failed keeps its rows (#871). Taken here, not when the load began, so a pin or an
            // archive made meanwhile stands.
            all = Self.staying(all, with: failed, in: sessions) + Self.kept(sessions, of: failed, besides: all)
            // One with no row is said, once the list is in: its chats are missing. One that has rows isn't: they're only
            // a little old.
            let missing = failed.subtracting(all.compactMap(\.profile))
            // Chats open in the app that the gateway does not list yet: a new chat gets its
            // stored row on the first prompt and the row fills in as the turn flushes, so a chat
            // started moments ago (or one still running) could vanish from the list on the way
            // back from it. They stay listed from the live session until the gateway has them.
            let known = Set(all.map(\.id))
            // No local "keep" of pinned rows the gateway left out: the gateway lists every
            // pinned chat itself, so the only rows such a keep held were stale ones (a chat
            // compressed onto a new id, one deleted elsewhere), and those could never be
            // unpinned or archived again (the row was the app's own copy).
            // Such a row keeps the pin and archive the list last had for it: a Hermes that lists archived chats only
            // when asked (#474) leaves out a chat archived here on purpose, and added as unarchived it came straight
            // back, unarchived, while Archived was hidden. Kept archived, the filter decides.
            let before = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let now = Date().timeIntervalSince1970
            for chat in runtime.chats where !known.contains(chat.storedID) && !chat.storedID.isEmpty
                && (chat.isRunning || !chat.items.isEmpty)
                && listed.shows(chatOf: chat.profileName, needsYou: runtime.needsAttention.contains(chat.storedID)) {
                let last = chat.items.last?.timestamp.timeIntervalSince1970 ?? now
                all.append(StoredSession(id: chat.storedID, title: chat.title == "New chat" ? nil : chat.title,
                                         preview: chat.items.first.flatMap { if case .user(let t, _) = $0.kind { return t }; return nil },
                                         source: "ios", model: chat.modelName.isEmpty ? nil : chat.modelName,
                                         startedAt: chat.items.first?.timestamp.timeIntervalSince1970 ?? now, lastActive: max(last, now - 1),
                                         messageCount: chat.items.count, isActive: chat.isRunning,
                                         archived: before[chat.storedID]?.archived ?? false, pinned: before[chat.storedID]?.pinned ?? false,
                                         profile: chat.profileName))
            }
            // A chat keeps its place until it has new messages: the gateway counts an attach as
            // activity, so the chat just read floated to the top on the way back and every row
            // shifted (2026-10-12: "the chats list jumps ... we want it to remain the same
            // when going into a chat and out of"). Its old time stays until something was said.
            all = all.map { s in
                guard let p = before[s.id], p.messageCount == s.messageCount, let was = p.lastActive, (s.lastActive ?? 0) > was else { return s }
                var kept = s; kept.lastActive = was; return kept
            }
            // A row's move under way plays out first; a row still waiting for its swipe or menu to
            // close keeps its pin and archive as they were until it moves (#372).
            guard await Self.settled(after: movingUntil.timeIntervalSinceNow, wanted: { listKey == shown }) else { return }
            // Once more after that wait: a refused delete can have put a row back in it (#1004).
            all += Self.kept(sessions, of: failed, besides: all)
            all = heldRows.applied(to: all, on: runtime.connection.id)
            // Never a chat deleted here: a read that set out before the delete still listed it (#858).
            all = dropped.filter(all, on: runtime.connection.id)
            // Placed without animation: rows whose words changed cross-faded over themselves.
            var tx = Transaction(); tx.disablesAnimations = true
            withTransaction(tx) {
                sessions = all.sorted { ($0.pinned ?? false ? 1 : 0, $0.lastActive ?? 0) > ($1.pinned ?? false ? 1 : 0, $1.lastActive ?? 0) }
                sessionsFor = listed
                #if DEBUG
                ChatListProbe.shared.noteApplied()
                #endif
            }
            // What Siri can name without the app on screen: the bots and the recent chats' titles (#310); and the list
            // for the next launch. Neither for the demo (#392): its bots and chats stay out of Siri, Spotlight and the cache.
            if !runtime.isEphemeral {
                SiriCatalog.rememberBots(runtime.profiles)
                // Not the scheduled tasks' empty runs, which aren't listed (#673).
                SiriCatalog.rememberChats(sessions.filter(ScheduledChats.isListed))
                SessionCache.save(sessions, connection: runtime.connection.id, profile: cacheProfile)
            }
            errorText = Self.missingLine(runtime.profiles.filter { missing.contains($0.name) }.map(\.label))
            listRetries.ended(shown, whole: failed.isEmpty)
            // Group chats live on the gateway's room driver; none when it has no rooms.
            if let r: GroupsListResult = try? await runtime.rpc("groups.list", ["limit": 50], timeout: 10).decode() {
                listedRooms.take(r.rooms, from: runtime.connection.id)
            }
        } catch is CancellationError {
            // A newer load (the bot or the gateway changed) took over.
        } catch {
            // Canceled: a request comes back as CancellationError only by way of the relay, else as a failed one.
            if Task.isCancelled || listKey != shown { return }
            errorText = Self.problemLine(error)
            // A cold launch can ask before the session is refreshed or the gateway answers, too.
            listRetries.ended(shown, whole: false)
        }
        await projectsRead
    }

    /// A search's line while bots are still to answer, a row over the results: the last search's as a new one begins, so they
    /// don't jump with every letter, then that of the bots that have failed in this one. With no result listed there is none,
    /// and the wheel shows instead (#874).
    nonisolated static func lineKept(_ line: String?, over results: [StoredSession]) -> String? { results.isEmpty ? nil : line }

    /// Looks through the chats of every bot the list shows: with All bots on, only the selected one's were searched, and
    /// nothing said so (#874). The list puts the results in order itself (`filtered`).
    private func search(_ q: String) async {
        guard let runtime, !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = []; searchProblem = nil; searchAnswered = searchKey
            return
        }
        // Another gateway's results go at once; the same one's stay until the new answer replaces them.
        if searchedOn != runtime.connection.id {
            searchResults = []; searchProblem = nil; searchAnswered = nil
            searchedOn = runtime.connection.id
        }
        searchProblem = Self.lineKept(searchProblem, over: searchResults)
        let bots = searchedBots, several = bots.count > 1
        let asked = searchKey, list = listedBots
        func show(_ answers: [String: [StoredSession]]) {
            // Never a chat deleted here, as the list's own reads (#858); and one the list shows under a bot that hasn't
            // answered is still that bot's, so its face doesn't change as the late answers come.
            let found = Self.staying(Self.oneList(answers, bots: bots), with: Set(bots).subtracting(answers.keys), in: sessions)
            searchResults = dropped.filter(found, on: runtime.connection.id)
            searchedFor = list
        }
        /// The red line for the bots in `missing`, in the order they were asked.
        func line(_ missing: Set<String>) -> String? {
            Self.missingLine(bots.filter { missing.contains($0) }.map { bot in runtime.profiles.first { $0.name == bot }?.label ?? bot })
        }
        do {
            if several { try await Task.sleep(for: Self.searchPause) }
            let answers = try await Self.askEachBot(bots, hold: several ? Self.searchHold : nil, for: { bot in
                let r: JSONValue = try await runtime.api.get("/api/sessions/search", query: [URLQueryItem(name: "q", value: q)], profile: bot.isEmpty ? nil : bot)
                let rows = r["sessions"]?.arrayValue ?? r["results"]?.arrayValue ?? r.arrayValue ?? []
                return rows.compactMap { try? $0.decode(StoredSession.self) }
            }, soFar: { inHand, failed in
                guard searchKey == asked else { return }
                // The results of the search answered last are gone with this: going back to its words asks again. Its red
                // line gives way to that of the bots that have failed in this one.
                searchAnswered = nil
                show(inHand)
                searchProblem = Self.lineKept(line(failed), over: searchResults)
            })
            guard !Task.isCancelled, searchKey == asked else { return }
            show(answers)
            searchProblem = line(Set(bots).subtracting(answers.keys))
            searchAnswered = searchProblem == nil ? asked : nil
        } catch {
            if Task.isCancelled || searchKey != asked { return }
            searchProblem = Self.problemLine(error, searching: true)
            searchAnswered = nil
        }
    }

    /// A row that opens `route`: a link on the phone, a button into the detail column on the Mac.
    /// `pick`: the chat's id, for a row that can be chosen while selecting. `face`: the bot and
    /// chat of the face the row shows, which reacts to the tap where the row stays on screen.
    @ViewBuilder private func rowLink<Label: View>(_ route: some Hashable, selected: Bool = false, pick: String? = nil, face: RowFace? = nil, @ViewBuilder label: () -> Label) -> some View {
        if selecting {
            let on = pick.map(selection.contains) ?? false
            Button {
                guard let pick else { return }
                if on { selection.remove(pick) } else { selection.insert(pick) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(pick == nil ? 0.25 : 0.7))
                    label()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(pick == nil)
            .accessibilityAddTraits(on ? .isSelected : [])
        } else {
            openLink(route, selected: selected, face: face, label: label)
        }
    }

    /// The face a row shows: its bot and its chat.
    struct RowFace { let profile: String; let session: String }

    @ViewBuilder private func openLink<Label: View>(_ route: some Hashable, selected: Bool, face: RowFace? = nil, @ViewBuilder label: () -> Label) -> some View {
        if detailPath != nil {
            // Beside a detail column (the Mac, the iPad, the open Duo, and the same split view
            // collapsed on a phone): the row selects into the detail path (`open`), never a
            // NavigationLink, which would push onto the list's own stack instead.
            // The row stays beside the chat it opens, so its face reacts to the tap. On the phone
            // the chat covers the list at once: the link alone, with no gesture over its row.
            Button {
                if let face { BotAmbient.shared.tap(profile: face.profile, session: face.session) }
                open(route)
            } label: { label().contentShape(.rect) }.buttonStyle(.plain)
                #if os(macOS)
                // The open chat's row, tinted like the selected conversation in Messages. Drawn
                // here: the Mac's list did not show a listRowBackground on these rows.
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.16))
                            .padding(.horizontal, -8).padding(.vertical, -7)
                    }
                }
                #endif
        } else {
            NavigationLink(value: route) { label() }
        }
    }

    #if os(iOS)
    /// 59 (feedback on 58's open Duo): the open chat's row beside a detail column (the iPad, the open Duo), outside Select
    /// mode. Never on the closed Duo's list, which pushes its chats.
    private func isOpenRow(_ selected: Bool) -> Bool { selected && detailPath != nil && !selecting && !closedStrip }
    /// The row's background: on the closed Duo the page's one surface (#693, B2, as before); the open chat's row is the
    /// List's own row background, the section's grey with the accent's tint over it, so the List draws it to the cell's
    /// edges and clips it to the section's corners (the stock look), with no line beside it. It was a rounded tint inside
    /// the row: 4 pt in on the left, 3 at the top and bottom, flush on the right, its line still drawn.
    private func rowBackground(selected: Bool) -> AnyView? {
        if closedStrip { return AnyView(Color.clear) }
        // The tint reaches past a safe area by itself, the gray only when told: a Duo held as a book has one at its fold.
        if isOpenRow(selected) { return AnyView(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .horizontal).overlay(Color.accentColor.opacity(0.16))) }
        return nil
    }
    #endif

    /// The bot beside a chat: on the phone where the list's own bot doesn't say it (`RowOwner.showsFace`), always on the
    /// Mac (the list reads like a list of conversations with someone).
    private func showsFace(_ owner: RowOwner) -> Bool {
        #if os(macOS)
        let always = true
        #else
        let always = false
        #endif
        return owner.showsFace(always: always, readFor: rowsFor, now: listedBots)
    }

    @ViewBuilder private func sessionRow(_ s: StoredSession, runtime: GatewayRuntime, showProject: Bool = true) -> some View {
        // Taken with the row: its menu can be open while the list is read again.
        let readFor = rowsFor
        let owner = rowOwner(of: s), bot = owner.bot
        let showBot = showsFace(owner)
        let route = ChatRoute(storedID: s.id, title: s.displayTitle, profile: bot)
        // A Bot Chat is opened and pinned here, and an archived one brought back. All that Select does isn't for it either:
        // it can't be chosen, like a group chat.
        let botChat = runtime.isKnownBotChat(s.id)
                rowLink(route, selected: selectedID == s.id, pick: botChat ? nil : s.id, face: showBot ? RowFace(profile: bot ?? "", session: s.id) : nil) {
                    SessionRow(session: s, needsYou: runtime.needsAttention.contains(s.id), live: runtime.chatForStored(s.id)?.isRunning ?? false, showBot: showBot,
                               botProfile: bot,
                               thinking: runtime.chatForStored(s.id).map { $0.isRunning && ($0.statusLine ?? "Thinking…") == "Thinking…" } ?? false,
                               state: runtime.chatForStored(s.id)?.botState ?? .idle,
                               project: showProject && prefs.project == .any && owner != .unknown ? runtime.projects.project(forSession: s.id, of: bot) : nil,
                               step: runtime.needsAttention.contains(s.id) ? nil : runtime.chatForStored(s.id)?.statusLine,
                               summary: summarizer.shown(summarizer.summary(for: s), title: s.displayTitle, preview: s.preview ?? "", renamed: ChatSession.renamedByPerson(s.id)))
                        .task(id: "\(s.id)-\(s.lastActive ?? 0)-\(aiSummaries)") { if aiSummaries, owner != .unknown { summarizer.refresh(s, runtime: runtime, profile: bot) } }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: ChatRowStyle.rowInset, bottom: 10, trailing: 8))
                #if os(iOS)
                .listRowBackground(rowBackground(selected: selectedID == s.id))   // #693 (B2); 59: the open chat's row
                .listRowSeparator(isOpenRow(selectedID == s.id) ? .hidden : .automatic, edges: .all)
                .accessibilityAddTraits(isOpenRow(selectedID == s.id) ? .isSelected : [])
                #endif
                .accessibilityFocused($spokenRow, equals: s.id)
                #if os(macOS)
                // A firm press on the trackpad peeks the conversation, as the long press does on the phone.
                .onForceClick { peeking = s }
                .popover(isPresented: Binding(get: { peeking?.id == s.id }, set: { if !$0 { peeking = nil } })) {
                    SessionPreview(session: s, runtime: runtime, owner: owner).withAppModel()
                }
                #endif
                // In Select mode a long press or a swipe does nothing: the row's menu and swipes are
                // the list's, and opened while selecting they acted on the one row (a tester read the
                // selection as not taking, #408).
                .heldMenu {
                    if !selecting {
                    Button { open(route) } label: { Label("Open", systemImage: "bubble.left") }
                    if pinsKept {
                        Button { send { await patch(s, readFor: readFor, ["pinned": .bool(!(s.pinned ?? false))], afterClose: true) } } label: { Label(s.pinned == true ? "Unpin" : "Pin", systemImage: s.pinned == true ? "pin.slash" : "pin") }
                    }
                    if !botChat || s.archived == true {
                        Button { send { await patch(s, readFor: readFor, ["archived": .bool(!(s.archived ?? false))], afterClose: true) } } label: { Label(s.archived == true ? "Unarchive" : "Archive", systemImage: "archivebox") }
                    }
                    if !botChat {
                    if rowsAreTheirs, runtime.projects.available == true, runtime.projects.canMove {
                        Menu {
                            ProjectMoveMenu(sessions: [s], runtime: runtime, readFor: readFor) { errorText = $0 }
                        } label: { Label("Move to Project", systemImage: "folder") }
                    }
                    Button { withAnimation(selectMotion) { selecting = true; selection = [s.id] } } label: { Label("Select", systemImage: "checkmark.circle") }
                    Divider()
                    Button(role: .destructive) { if rowsAreTheirs { pendingDelete = ChosenChats(s, readFor: readFor) } } label: { Label("Delete", systemImage: "trash") }
                    }
                    }
                } preview: {
                    SessionPreview(session: s, runtime: runtime, owner: owner).withAppModel()
                }
                // Delete alone on the trailing edge; Archive lives with Pin on the leading edge so
                // the two are never a thumb-width apart.
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !selecting, !botChat { Button(role: .destructive) { if rowsAreTheirs { pendingDelete = ChosenChats(s, readFor: readFor) } } label: { Label("Delete", systemImage: "trash") } }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    // No Pin where the gateway does not keep pins: it went back as soon as it was made (#406).
                    if !selecting, pinsKept {
                        Button { send { await patch(s, readFor: readFor, ["pinned": .bool(!(s.pinned ?? false))], afterClose: true) } } label: { Label(s.pinned == true ? "Unpin" : "Pin", systemImage: s.pinned == true ? "pin.slash" : "pin") }.tint(.yellow)
                    }
                    if !selecting, !botChat || s.archived == true {
                    Button { send { await patch(s, readFor: readFor, ["archived": .bool(!(s.archived ?? false))], afterClose: true) } } label: { Label(s.archived == true ? "Unarchive" : "Archive", systemImage: "archivebox") }.tint(.orange)
                    }
                }
    }

    @ViewBuilder private func roomRow(_ room: Room, runtime: GatewayRuntime) -> some View {
        let archived = prefs.archivedRooms.contains(room.roomId)
        let log = roomLogs[room.roomId] ?? []
        let summary = summarizer.shown(summarizer.summary(forRoom: room, events: log), title: room.name, preview: Room.lastLine(room, log) ?? "")
                rowLink(RoomRoute(room: room, initialText: nil), selected: selectedID == ChatNavigation.selectionID(ofRoom: room.roomId)) {
                    HStack(spacing: 12) {
                        HStack(spacing: -12) {
                            ForEach(Array(room.members.prefix(3).enumerated()), id: \.offset) { _, m in
                                BotAvatar(profile: m.profile ?? m.handle ?? "?", size: 30)
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if archived { Image(systemName: "archivebox").font(.caption2).foregroundStyle(.secondary) }
                                Image(systemName: "person.2.fill").font(.caption2).foregroundStyle(.secondary)
                                Text(summary?.title ?? room.name).font(.body.weight(.medium)).lineLimit(1)
                                SummarySparkle(key: ChatSummarizer.roomKey(room), done: summary != nil)
                            }
                            // The summary, else the last thing said, else who is in it.
                            Text(summary?.summary ?? Room.lastLine(room, log) ?? room.members.compactMap { $0.displayName ?? $0.handle ?? $0.profile }.joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: ChatRowStyle.rowInset, bottom: 10, trailing: 8))
                #if os(iOS)
                .listRowBackground(rowBackground(selected: selectedID == ChatNavigation.selectionID(ofRoom: room.roomId)))   // #693 (B2); 59
                .listRowSeparator(isOpenRow(selectedID == ChatNavigation.selectionID(ofRoom: room.roomId)) ? .hidden : .automatic, edges: .all)
                .accessibilityAddTraits(isOpenRow(selectedID == ChatNavigation.selectionID(ofRoom: room.roomId)) ? .isSelected : [])
                #endif
                .task(id: "\(room.roomId)-\(room.latestSeq ?? 0)-\(aiSummaries)") {
                    if roomLogs[room.roomId] == nil || (room.latestSeq ?? 0) > (roomLogs[room.roomId]?.last?.seq ?? 0),
                       let r: GroupsLogResult = try? await runtime.rpc("groups.log", ["room_id": .string(room.roomId), "since_seq": .number(Double(room.since(last: 40))), "limit": 40], timeout: 10).decode() {
                        roomLogs[room.roomId] = r.events
                    }
                    if aiSummaries, let events = roomLogs[room.roomId] { summarizer.refreshRoom(room, events: events) }
                }
                .heldMenu {
                    if !selecting {
                    Button { open(RoomRoute(room: room, initialText: nil)) } label: { Label("Open", systemImage: "bubble.left") }
                    Button { prefs.setArchived(room, !archived) } label: { Label(archived ? "Unarchive" : "Archive", systemImage: "archivebox") }
                    Divider()
                    Button(role: .destructive) { if roomsAreTheirs { pendingRoomDelete = room } } label: { Label("Delete", systemImage: "trash") }
                    }
                } preview: {
                    RoomPreview(room: room, runtime: runtime, most: RoomPreview.most(in: windowGeometry.bounds.height, at: typeSize)).withAppModel()
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !selecting { Button(role: .destructive) { if roomsAreTheirs { pendingRoomDelete = room } } label: { Label("Delete", systemImage: "trash") } }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    if !selecting { Button { prefs.setArchived(room, !archived) } label: { Label(archived ? "Unarchive" : "Archive", systemImage: "archivebox") }.tint(.orange) }
                }
    }

    private func deleteRoom(_ room: Room) async {
        guard let runtime else { return }
        do {
            try await runtime.disband(room)
            listedRooms.rooms.removeAll { $0.roomId == room.roomId }
            prefs.setArchived(room, false)
        } catch { errorText = "Could not delete the group chat: \(error.localizedDescription)" }
    }

    /// `one`: the chat of a row, as its question was asked.
    private func delete(_ one: ChosenChats) async {
        guard let runtime, let (s, owner) = one.owned(now: listedBots).first else { return }
        // The chat's own bot, and neither the list's nor the selected one in its place. Not known, nothing is sent and the row
        // stays where it is.
        let tap = runtime.chatTap()
        let taken = TakenRows(owner == .unknown ? [] : [s.id], from: &sessions, &searchResults, &dropped, on: runtime.connection.id, search: searchKey)
        // A refusal is said and the chat comes back at once, not silently with the next list (#467), nor only once there's a
        // connection (#1004).
        do { try await runtime.deleteChat(s.id, title: s.title, profile: owner.name(), tap: tap) }
        catch {
            await putBack(s.id, of: taken)
            actionFailure = ActionFailure(title: "Could not delete \(Self.named(s, on: runtime))", message: PinSupport.reason(error))
            // Read again all the same: only the row the results had was put back.
            searchAnswered = nil
            if !searchText.isEmpty { await search(searchText) }
        }
        await loadNow()
    }

    /// A chat as an alert names it, which can come up on another page by then: a Bot Chat with its bot, since each bot's is
    /// called that.
    static func named(_ s: StoredSession, on runtime: GatewayRuntime) -> String {
        let title = "\u{201C}\(s.displayTitle)\u{201D}"
        guard s.title == BotChats.title, let bot = runtime.botChats.bot(of: s.id) ?? s.profile, !bot.isEmpty else { return title }
        return "\(runtime.profiles.first { $0.name == bot }?.label ?? bot)\u{2019}s \(title)"
    }

    /// The alert of a row's refused Archive. A chat without a title isn't called by its first words.
    static func notArchived(_ s: StoredSession, on runtime: GatewayRuntime) -> String {
        (s.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Could not archive the chat" : "Could not archive \(named(s, on: runtime))"
    }

    /// A row's own change, by what it says of the chat.
    private static func send(_ s: StoredSession, pinned: Bool?, archived: Bool?, of owner: RowOwner, on runtime: GatewayRuntime, tap: ChatTap) async throws {
        let bot = try owner.name()
        switch archived {
        case true?: try await runtime.archiveChat(s.id, title: s.title, profile: bot, unpin: s.pinned == true, tap: tap)
        case false?: try await runtime.unarchiveChat(s.id, profile: bot)
        case nil: if let pinned { try await runtime.setPinned(pinned, chat: s.id, profile: bot) }
        }
    }

    /// `afterClose`: from a row's swipe action or its menu, which close as the button is tapped.
    /// The gateway is told at once; the row moves (a pin, an unpin) or goes (an archive) once the
    /// swipe or the menu's preview has closed, in one animated step (`closeBeforeMove`). `readFor`: the list the row was read for.
    private func patch(_ s: StoredSession, readFor: ListedBots?, _ fields: [String: JSONValue], afterClose: Bool = false) async {
        guard let runtime else { return }
        let tap = runtime.chatTap(), change = UUID()
        let was = (pinned: s.pinned, archived: s.archived)
        let archived = fields["archived"]?.boolValue
        // Archiving a pinned chat unpins it too (`GatewayRuntime.archiveChat`).
        let pinned: Bool? = archived == true && s.pinned == true ? false : fields["pinned"]?.boolValue
        heldRows.begin(s.id, pinned: was.pinned, archived: was.archived, by: change, on: runtime.connection.id)
        // Fenced on a newer Hermes (#467): the chat's revision with the edit.
        let owner = RowOwner(s.profile, readFor: readFor, now: listedBots)
        async let sent: Void = Self.send(s, pinned: pinned, archived: archived, of: owner, on: runtime, tap: tap)
        if afterClose { try? await Task.sleep(for: Self.closeBeforeMove) }
        // Shown now, by the row's id (a reload in the wait may have reordered the list); the
        // gateway's answer decides whether it stays that way, and until then no reload changes it. Not once another tap has
        // changed the row in the wait: it shows that one's.
        if heldRows.move(s.id, pinned: pinned ?? was.pinned, archived: archived ?? was.archived, by: change) {
            movingUntil = Date().addingTimeInterval(Self.moveLength)
            withAnimation(.snappy) {
                if let i = sessions.firstIndex(where: { $0.id == s.id }) {
                    if let pinned { sessions[i].pinned = pinned }
                    if let archived { sessions[i].archived = archived }
                }
            }
            // A pin moves the chat to a new row: VoiceOver goes with it once it has arrived, instead of
            // wherever the system puts focus when the row it was on leaves (nothing without VoiceOver).
            if pinned != nil, archived == nil {
                Task { try? await Task.sleep(for: .seconds(Self.moveLength)); spokenRow = s.id }
            }
        }
        do {
            _ = try await sent
            heldRows.end(s.id, by: change)
        } catch HermesAPIError.http(let status, _) where status == 404 {
            heldRows.end(s.id, by: change)
            // The gateway no longer has this id (compressed onto a new one, deleted elsewhere):
            // the row was stale, and the gateway's list is the truth.
            withAnimation(.snappy) { sessions.removeAll { $0.id == s.id }; searchResults.removeAll { $0.id == s.id } }
            dropped.insert(s.id, on: runtime.connection.id)
        } catch {
            // As it was, unless another tap touched the row since: then the list is read again (below).
            let alone = heldRows.end(s.id, by: change)
            withAnimation(.snappy) {
                if alone, let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i].pinned = was.pinned; sessions[i].archived = was.archived }
            }
            if pinned != nil, archived == nil, PinSupport.isOldGatewayRefusal(error) {
                PinSupport.noteRefused(runtime.connection.id)
                pinsKept = false
                actionFailure = ActionFailure(title: "Pinning is not available", message: PinSupport.tooOld)
            } else {
                let title = archived == true ? Self.notArchived(s, on: runtime) : archived != nil ? "Could not unarchive the chat" : pinned == false ? "Could not unpin the chat" : pinned != nil ? "Could not pin the chat" : "Could not update the chat"
                actionFailure = ActionFailure(title: title, message: PinSupport.reason(error))
            }
            if alone { return }
        }
        await loadNow()
    }
}

/// Whether a gateway keeps chats' pins (#406). Hermes from before it kept them (2026-07-24) sends
/// rows without "pinned" and refuses a pin as having nothing to update; Pin is not offered there,
/// as it went back as soon as it was made. Decided from the key, not its value: a row that says
/// false is a gateway that keeps pins. A refusal is remembered per connection, until the first
/// list of a later launch whose rows carry the key (the gateway's Hermes was updated).
@MainActor
enum PinSupport {
    static let tooOld = "This gateway\u{2019}s Hermes is too old to pin chats. Update Hermes to pin."
    private static let key = "vory.pins.refused"

    static func refused(_ connection: UUID) -> Bool { (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(connection.uuidString) }
    static func noteRefused(_ connection: UUID) {
        guard connection != GatewayConnection.demoID else { return }
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        ids.insert(connection.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: key)
    }
    private static func clear(_ connection: UUID) {
        guard refused(connection) else { return }
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != connection.uuidString }, forKey: key)
    }

    /// Connections listed since launch: the first list is a fresh connect.
    private static var listedThisLaunch: Set<UUID> = []

    /// From rows the gateway listed: kept when any carries "pinned" and no refusal stands; not
    /// when none does. An empty list says nothing, and what was remembered stands.
    static func kept(rows: [StoredSession], connection: UUID) -> Bool {
        let fresh = listedThisLaunch.insert(connection).inserted
        guard !rows.isEmpty else { return !refused(connection) }
        let carries = rows.contains { $0.pinned != nil }
        if carries, fresh { clear(connection) }
        return carries && !refused(connection)
    }

    /// An older Hermes's answer to a PATCH with nothing it knows (a pin alone).
    static func isOldGatewayRefusal(_ error: Error) -> Bool {
        if let e = error as? HermesAPIError, case .http(400, let detail) = e { return detail.localizedCaseInsensitiveContains("nothing to update") }
        return false
    }

    /// The gateway's reason in plain words, without the HTTP status: a fenced edit's refusal in Vory's own (#467).
    static func reason(_ error: Error) -> String {
        if let words = SessionMutation.message(for: error) { return words }
        if let e = error as? HermesAPIError, case .http(_, let detail) = e, !detail.isEmpty { return detail }
        return error.localizedDescription
    }
}

/// A change to a chat the gateway refused, for the list's alert.
struct ActionFailure: Equatable {
    var title: String
    var message: String
}

struct ActionFailureAlert: ViewModifier {
    @Binding var failure: ActionFailure?
    func body(content: Content) -> some View {
        content.alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure?.message ?? "")
        }
    }
}

extension StoredSession {
    /// A chat's row identity in the list, which changes with its pin: List animates a move by
    /// sliding the row underneath the opaque rows it passes, so a pinned row vanished from its
    /// place, a blank slot opened at the top and the row popped into it, and an unpinned one flew
    /// up over the search field before landing (feedback on 1.5 (25): "a really weird animation").
    /// As one row leaving and another arriving, each place animates on its own: the row fades
    /// out where it was while the rows close up, and fades in where it goes as they open.
    var listRowID: String { (pinned == true ? "pinned:" : "") + id }
}

struct SessionRow: View {
    var session: StoredSession
    var needsYou: Bool
    var live: Bool
    var showBot = false
    /// Whose face to draw when the session itself does not say (the selected bot's list).
    var botProfile: String? = nil
    var thinking = false
    /// What the chat's bot is doing, as the header shows it (1.5): the row's face shows the same.
    var state: BotFace.State = .idle
    var project: Project? = nil
    /// The step the bot is on while it works ("Running terminal…"), shown when no goal line is written.
    var step: String? = nil
    /// The on-device summary, when Vory Summaries is on and one is ready for this chat.
    var summary: ChatSummarizer.Summary? = nil

    var body: some View {
        let _ = Perf.tick("list-row")
        HStack(spacing: 12) {
            // In the list: the eyes and the held pose (a squint, the pebble), no routines.
            if showBot { BotAvatar(profile: session.profile ?? botProfile ?? "?", size: 34, active: live, mood: BotFaceView.Mood(session: session.id, state: live ? state : .idle)) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if session.pinned == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                    if session.archived == true { Image(systemName: "archivebox").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Archived") }
                    Text(summary?.title ?? session.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                    SummarySparkle(key: session.id, done: summary != nil)
                }
                // While the bot works: what it is working on, over one line of the preview, so
                // the row keeps its height.
                if live { ChatGoalLine(storedID: session.id, step: step) }
                // A scheduled task's chat with no preview has no empty line under its title: its row is as tall as its words.
                let preview = summary?.summary ?? session.preview ?? ""
                if !(preview.isEmpty && ScheduledChats.isScheduled(session)) {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(live ? max(1, ChatRowStyle.previewLines - 1) : ChatRowStyle.previewLines)
                }
                HStack(spacing: 8) {
                    if let project { ProjectChip(project: project) }
                    if let m = session.model, !m.isEmpty { Text(m).font(.caption2).foregroundStyle(.tertiary).lineLimit(1) }
                    if let d = session.lastDate { Text(d, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary) }
                }
            }
            Spacer(minLength: 0)
            if needsYou {
                Text("Needs you").font(.caption2.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.red.opacity(0.15), in: .capsule).foregroundStyle(.red)
            } else if live {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}


/// The long-press peek for a chat row: the tail of the conversation as small bubbles, like
/// peeking a thread in Messages. Open stays in the menu; SwiftUI previews cannot be tapped through.
struct SessionPreview: View {
    var session: StoredSession
    var runtime: GatewayRuntime?
    /// Whose chat it is. Not known, it has no face, and nobody is asked for its messages.
    var owner: RowOwner
    /// On a held bot's card, what the bot's row says, if only that it has no words: the newest message here is that one, of `most` at most. Nil on a chat's card.
    var newest: String?, most = 3
    private var bot: String? { owner.bot }
    @State private var messages: [TranscriptMessage] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let bot { BotAvatar(profile: bot, size: 24) }
                Text(session.displayTitle).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                // A bot's time stands here, so that its card is lower.
                if newest != nil, let d = session.lastDate { Text(BotsEntry.short(d)).font(.subheadline).foregroundStyle(.secondary).fixedSize() }
            }
            if messages.isEmpty {
                if let p = session.preview, !p.isEmpty {
                    Text(p).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
                }
                if !loaded, runtime != nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { i, m in
                        HStack {
                            if m.role == "user" { Spacer(minLength: 40) }
                            // A bot's menu is long: only the newest message has its room there. Fixed, or a card a fraction too low drops a whole line.
                            Text(m.cardWords).font(.footnote).lineLimit(newest == nil || i == messages.count - 1 ? 4 : 1).fixedSize(horizontal: false, vertical: newest != nil)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(m.role == "user" ? .white : .primary)
                                .background(m.role == "user" ? Color.vory : Color(.systemGray5), in: .rect(cornerRadius: 12))
                            if m.role != "user" { Spacer(minLength: 40) }
                        }
                    }
                }
            }
            if newest == nil {
                HStack(spacing: 10) {
                    if let n = session.messageCount { Label(n == 1 ? "1 message" : "\(n) messages", systemImage: "text.bubble") }
                    if let m = session.model, !m.isEmpty { Label(m.split(separator: "/").last.map(String.init) ?? m, systemImage: "cpu").lineLimit(1) }
                    if let d = session.lastDate { Text(d, format: .relative(presentation: .named)) }
                }
                .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .task {
            defer { loaded = true }
            if let cached = runtime.flatMap({ TranscriptCache.load(connection: $0.connection.id, storedID: session.id) }), !cached.isEmpty {
                // The copy can be older than what the row says; then the gateway is asked. The row has a message's first words alone, and two can begin alike,
                // so its time counts too. A minute is for clocks that differ. A Bot Chat that's open here writes its copy as a turn ends, and a long reply
                // has the time it began at: there the words are enough.
                let end = newest == nil ? nil : cached.last { $0.rowWords != nil }, isLater = (session.lastActive ?? 0) > (end?.timestamp ?? 0) + 60
                if newest == nil || newest == end?.rowWords && (!isLater || bot.flatMap({ runtime?.botsKept.heardChat(of: $0) }) != nil) { messages = last(cached); return }
            }
            guard owner != .unknown, let runtime, let r: JSONValue = try? await runtime.api.get("/api/sessions/\(session.id)/messages",
                                                                             query: [URLQueryItem(name: "order", value: "latest"), URLQueryItem(name: "limit", value: "12")],
                                                                             profile: bot) else { return }
            let all = TranscriptItem.withPromotedAnswers((r["messages"]?.arrayValue ?? []).compactMap { try? $0.decode(TranscriptMessage.self) })
            messages = last(all)
        }
    }

    private func last(_ all: [TranscriptMessage]) -> [TranscriptMessage] {
        newest == nil ? Array(all.filter { ($0.role == "user" || $0.role == "assistant") && !($0.text ?? "").isEmpty }.suffix(6))
            : all.lazy.reversed().filter { $0.rowWords != nil }.prefix(most).reversed().map(\.onBotCard)
    }
}

/// The long-press peek for a group chat: the bots in it and the last few messages.
struct RoomPreview: View {
    var room: Room
    var runtime: GatewayRuntime
    var most = 5
    @State var events: [RoomEvent] = []

    /// How many messages of three lines have room over the longest menu, a pinned group's with five items. At the usual text size five need 751 points: a card
    /// of 459, a menu of 252 and 40 around them, and one less saves 70. Larger text needs more of each. A Mac's window has no height here.
    static func most(in height: CGFloat, at size: DynamicTypeSize) -> Int {
        let (rest, each): (CGFloat, CGFloat) = size > .large ? (456, 83) : (402, 70)
        return height > 0 ? min(5, max(2, Int((height - rest) / each))) : 5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: -10) {
                    ForEach(Array(room.members.prefix(4).enumerated()), id: \.offset) { _, m in BotAvatar(profile: m.profile ?? m.handle ?? "?", size: 26) }
                }
                Text(room.name).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(room.members.compactMap { $0.displayName ?? $0.handle ?? $0.profile }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                ForEach(events.suffix(most)) { ev in
                    let user = ev.kind == "message.user"
                    HStack {
                        if user { Spacer(minLength: 40) }
                        Text(TranscriptMessage(role: user ? "user" : "assistant", text: ev.payload["text"]?.stringValue).cardWords).font(.footnote).lineLimit(3)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .foregroundStyle(user ? .white : .primary)
                            .background(user ? Color.vory : Color(.systemGray5), in: .rect(cornerRadius: 12))
                        if !user { Spacer(minLength: 40) }
                    }
                }
            }
            Label("Group chat", systemImage: "person.3").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .task {
            if let r: GroupsLogResult = try? await runtime.rpc("groups.log", ["room_id": .string(room.roomId), "since_seq": .number(Double(room.since(last: 60))), "limit": 60], timeout: 10).decode() {
                events = r.events.filter { $0.kind == "message.user" || $0.kind == "message.member" }
            }
        }
    }
}

/// The chats deleted from the list on one gateway (#858): the list's reads and its cached copy leave them out, so a read
/// that set out before a delete, or the cache written before it, cannot bring a deleted row back. Held with its gateway:
/// it never filters another gateway's rows, and it is let go when the list shows another gateway.
struct DroppedChats: Equatable {
    private(set) var connection: UUID?
    private(set) var ids: Set<String> = []

    /// The list now shows `connection`: the chats held for another gateway are let go.
    mutating func follow(_ connection: UUID) {
        guard connection != self.connection else { return }
        self.connection = connection
        ids = []
    }

    /// A chat deleted on `connection`.
    mutating func insert(_ id: String, on connection: UUID) {
        follow(connection)
        ids.insert(id)
    }

    /// A delete the gateway refused on `connection`: the chat is listed again. Another gateway's refusal changes nothing.
    mutating func remove(_ id: String, on connection: UUID) {
        guard connection == self.connection else { return }
        ids.remove(id)
    }

    /// `rows` without the chats deleted on `connection`; another gateway's rows as they are.
    func filter(_ rows: [StoredSession], on connection: UUID) -> [StoredSession] {
        guard connection == self.connection, !ids.isEmpty else { return rows }
        return rows.filter { !ids.contains($0.id) }
    }
}

/// Rows whose pin or archive was changed here, held as the list shows them until the gateway answered: an archive can wait for
/// its word that this is no Bot Chat, and a read in that wait has the row as it was. Held with their gateway, as `DroppedChats`.
struct HeldRows: Equatable {
    private struct Row: Equatable { var pinned: Bool?, archived: Bool?, change: UUID }
    private(set) var connection: UUID?
    private var rows: [String: Row] = [:]
    /// The changes on their way, by chat, and whether another one touched the row beside each: what the row was before it isn't
    /// to go by then.
    private var out: [String: [UUID: Bool]] = [:]

    /// The list now shows `connection`: what's held for another gateway is let go.
    mutating func follow(_ connection: UUID) {
        guard connection != self.connection else { return }
        self.connection = connection
        rows = [:]; out = [:]
    }

    /// `change` was tapped. The row stays as it is until `move`, while its swipe action or menu closes.
    mutating func begin(_ id: String, pinned: Bool?, archived: Bool?, by change: UUID, on connection: UUID) {
        follow(connection)
        let others = out[id] ?? [:]
        out[id] = others.mapValues { _ in true }.merging([change: !others.isEmpty]) { $1 }
        rows[id] = Row(pinned: pinned, archived: archived, change: change)
    }

    /// The row gets its new pin and archive. False when it isn't `change`'s any more: another tap has it, or another gateway's
    /// list is shown.
    mutating func move(_ id: String, pinned: Bool?, archived: Bool?, by change: UUID) -> Bool {
        guard rows[id]?.change == change else { return false }
        rows[id] = Row(pinned: pinned, archived: archived, change: change)
        return true
    }

    /// The gateway answered `change`. True when no other one touched the row meanwhile: a refused one can put it back as it was.
    @discardableResult
    mutating func end(_ id: String, by change: UUID) -> Bool {
        if rows[id]?.change == change { rows[id] = nil }
        let beside = out[id]?.removeValue(forKey: change)
        if out[id]?.isEmpty == true { out[id] = nil }
        return beside == false
    }

    /// `all` as the list shows them; another gateway's as they are.
    func applied(to all: [StoredSession], on connection: UUID) -> [StoredSession] {
        guard connection == self.connection, !rows.isEmpty else { return all }
        return all.map { s in
            guard let h = rows[s.id] else { return s }
            var t = s; t.pinned = h.pinned; t.archived = h.archived; return t
        }
    }
}

/// The rows a delete took out of the list, and of what a search found. One the gateway refuses, or can't be asked about, is put
/// back at once: the next read of the list doesn't come without a connection (#1004).
struct TakenRows {
    private let listed: [StoredSession], found: [StoredSession]
    private let connection: UUID, search: String

    init(_ ids: Set<String>, from sessions: inout [StoredSession], _ results: inout [StoredSession], _ dropped: inout DroppedChats,
         on connection: UUID, search: String) {
        listed = sessions.filter { ids.contains($0.id) }
        found = results.filter { ids.contains($0.id) }
        self.connection = connection
        self.search = search
        for id in ids { dropped.insert(id, on: connection) }
        sessions.removeAll { ids.contains($0.id) }
        results.removeAll { ids.contains($0.id) }
    }

    /// The chat stays. Its row goes back where it was taken from, if that's still what is shown: the same gateway's list with
    /// the chat in it, by the rule for every row (`ListedBots.shows`), and the same search's results. It has the bot it was taken
    /// with: one without a bot, or with an empty name for one, isn't the chat of the bot the list shows by now, and it's left out
    /// there. Never twice: a read can have brought it back (#858).
    func putBack(_ id: String, to sessions: inout [StoredSession], _ results: inout [StoredSession], _ dropped: inout DroppedChats,
                 listOf shown: UUID?, bots: ListedBots, needsYou: Bool, resultsOf searched: UUID?, search: String) {
        dropped.remove(id, on: connection)
        if shown == connection, !sessions.contains(where: { $0.id == id }) {
            sessions += listed.filter { row in
                guard row.id == id else { return false }
                guard let bot = row.profile, !bot.isEmpty else { return bots.bot == nil }
                return bots.shows(chatOf: bot, needsYou: needsYou)
            }
        }
        if searched == connection, search == self.search, !results.contains(where: { $0.id == id }) {
            results += found.filter { $0.id == id }
        }
    }
}

/// The group chats in the list, held with their gateway: another gateway's are let go when the list shows that one, and an
/// answer of theirs that comes after that isn't taken (#908). A gateway without group chats never answers for any, so the
/// last one's stayed in its list.
struct ListedRooms: Equatable {
    private(set) var connection: UUID?
    var rooms: [Room] = []

    /// The list now shows `connection`.
    mutating func follow(_ connection: UUID) {
        guard connection != self.connection else { return }
        self.connection = connection
        rooms = []
    }

    /// What `connection` answered, without the group chats that have ended.
    mutating func take(_ rooms: [Room], from connection: UUID) {
        guard connection == self.connection else { return }
        self.rooms = rooms.filter { $0.disbandedAt == nil }
    }
}

#if DEBUG
/// `-vory-list-probe` (#858): how many list reads the chat list has applied, for its readout (`debug.chatlist`), which
/// also gives the rows' ids in order. Not in Release.
@MainActor @Observable final class ChatListProbe {
    static let shared = ChatListProbe()
    static let isOn = ProcessInfo.processInfo.arguments.contains("-vory-list-probe")
    private(set) var applied = 0
    /// How often the page was drawn, and how often its list was filtered and sorted. Not watched: they change while it's drawn.
    @ObservationIgnored private var draws = 0
    @ObservationIgnored private var filterings = 0

    func noteApplied() {
        guard Self.isOn else { return }
        applied += 1
    }
    func noteDraw() { if Self.isOn { draws += 1 } }
    func noteFiltered() { if Self.isOn { filterings += 1 } }
    var work: String { "draws \(draws) | filterings \(filterings)" }
}
#endif

/// What the chat list watches for chats asked for from outside it: the requests, whether the first one waits for its own
/// gateway, and whether a gateway is up.
private struct AskedFor: Equatable {
    let route: PendingRoute?
    let waits: Bool
    let newChat: AppModel.NewChatAsk?
    let gatewayUp: Bool
}

/// The list's readout under `-vory-list-probe` (#858): the list reads applied and the rows' ids in order, as
/// `debug.chatlist`, for the delete checks. A view of its own, laid over the list with `.overlay(alignment: .leading)`:
/// a point at the leading edge, off every row's center, so no row reads as covered to the checks that count rows. In
/// Release it is an empty view.
private struct ChatListReadout: View {
    let sessions: [StoredSession]
    /// How often the page was drawn and its list filtered, as `debug.chatlist.work`: read as this is made, once a draw.
    private let work: String

    init(sessions: [StoredSession]) {
        self.sessions = sessions
        #if DEBUG
        work = ChatListProbe.isOn ? ChatListProbe.shared.work : ""
        #else
        work = ""
        #endif
    }

    var body: some View {
        #if DEBUG
        if ChatListProbe.isOn {
            Text(work)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityIdentifier("debug.chatlist.work")
            Text("applied \(ChatListProbe.shared.applied) | rows \(sessions.count) | ids \(sessions.map(\.id).joined(separator: ","))")
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityIdentifier("debug.chatlist")
        }
        #else
        EmptyView()
        #endif
    }
}

/// How much room the chat rows get. DEBUG: `-vory-row-style a|b|c` tries the variants
/// (a = the old spacing, b = tighter, c = tighter with a three-line preview).
enum ChatRowStyle {
    static let variant: String = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-vory-row-style"), i + 1 < args.count { return args[i + 1] }
        #endif
        return "b"
    }()
    static var cardInset: CGFloat { variant == "a" ? 16 : 8 }
    static var rowInset: CGFloat { variant == "a" ? 16 : 12 }
    static var previewLines: Int { variant == "c" ? 3 : 2 }
}

/// A group chat as a navigation value, with the first message when it was just started.
struct RoomRoute: Hashable, Codable {
    var room: Room
    var initialText: String?
}


/// The bar's title at the leading edge, after the leading items, instead of centred (iOS,
/// where the layout is not wide). The navigation title stays for accessibility and the back
/// label; only the bar's own drawing of it is removed.


#if os(iOS)
/// The summary strip, lifted above the tab bar: its own view, so the bar's hide and show (every
/// chat open and every Back) does not re-run the list's body and rebuild a hundred rows inside
/// the navigation transition (the 75 ms stalls on Back, 2026-10-11). iOS only: the bar is.
private struct SummaryStripAboveBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.windowGeometry) private var windowGeometry
    var body: some View {
        SummaryProgressStrip().padding(.bottom, model.tabBarHidden || model.tabBarVertical || model.isDuo || StockBars.enabled ? 0 : VoryTabBar.reservedHeight(in: windowGeometry) + 6)
    }
}
#endif


/// The list's own stack (a tab without the split page): its path drives `chatsPathOpen` here.
private struct OwnPathWatch: ViewModifier {
    @Environment(AppModel.self) private var model
    var path: Binding<NavigationPath>?
    func body(content: Content) -> some View {
        if let path {
            content.onChange(of: path.wrappedValue.isEmpty, initial: true) { _, empty in
                model.chatsPathOpen = !empty; model.tabAtRoot[.chats] = empty
            }
        } else {
            content
        }
    }
}

// MARK: The list's menu items, shared with the morph prototype's bar (MorphTopBar)

/// The sort choices.
struct ChatListSortItems: View {
    @Environment(AppModel.self) private var model
    private var prefs: ChatListPrefs { ChatListPrefs.shared }
    private var runtime: GatewayRuntime? { model.runtime }
    @ViewBuilder var body: some View {
        Picker("Sort by", selection: Bindable(prefs).choices.sort) {
            MenuLabel("Recent", systemImage: "clock").tag(ListSort.recent)
            MenuLabel("Title", systemImage: "textformat").tag(ListSort.name)
            MenuLabel("Bot", systemImage: "person").tag(ListSort.bot)
            MenuLabel("Model", systemImage: "cpu").tag(ListSort.model)
        }
        }
}

/// The filters, the project switch and Select.
struct ChatListFilterItems: View {
    @Environment(AppModel.self) private var model
    private var prefs: ChatListPrefs { ChatListPrefs.shared }
    private var runtime: GatewayRuntime? { model.runtime }
    /// Pinned, Needs you and Working now are one choice: turning one on turns the last one off.
    private func only(_ show: ListShow) -> Binding<Bool> {
        Binding { prefs.choices.show == show } set: { prefs.choices.show = $0 ? show : .all }
    }
    private var byProject: Binding<Bool> {
        Binding { prefs.choices.layout == .byProject } set: { prefs.choices.layout = $0 ? .byProject : .chats }
    }
    /// The open projects of each bot the list shows, with the bot's name beside them where there are several.
    private func projects(_ runtime: GatewayRuntime) -> [ProjectRow] {
        let listed = prefs.listed(runtime)
        return listed.asked.flatMap { bot in
            let label = runtime.profiles.first { $0.name == bot }?.label ?? bot
            return (runtime.projects.open(for: bot) ?? []).map { p in
                ProjectRow(id: .project(id: p.id, bot: bot), name: listed.several ? "\(p.name) · \(label)" : p.name)
            }
        }
    }
    private struct ProjectRow: Identifiable { let id: ProjectChoice; let name: String }
    @ViewBuilder var body: some View {
            Section("Show") {
                Toggle(isOn: only(.pinned)) { MenuLabel("Pinned only", systemImage: "pin") }
                Toggle(isOn: only(.needsYou)) { MenuLabel("Needs you", systemImage: "exclamationmark.bubble") }
                Toggle(isOn: only(.working)) { MenuLabel("Working now", systemImage: "bolt") }
                Toggle(isOn: Bindable(prefs).choices.archived) { MenuLabel("Archived", systemImage: "archivebox") }
                Toggle(isOn: Bindable(prefs).choices.groupChats) { MenuLabel("Group chats", systemImage: "person.3") }
                Toggle(isOn: Bindable(prefs).choices.kanban) { MenuLabel("Kanban chats", systemImage: "rectangle.split.3x1") }
            }
            if let runtime, runtime.projects.available == true {
                Section("Project") {
                    Picker("Project", selection: Bindable(prefs).project) {
                        MenuLabel("All projects", systemImage: "folder").tag(ProjectChoice.any)
                        ForEach(projects(runtime)) { p in Label(p.name, systemImage: "folder.fill").tag(p.id) }
                        Label("No project", systemImage: "folder.badge.questionmark").tag(ProjectChoice.none)
                    }
                    Toggle(isOn: byProject) { Label("Group by project", systemImage: "rectangle.grid.1x2") }
                    Button { model.chatListRequest = .init(.manageProjects) } label: { Label("Manage projects…", systemImage: "folder.badge.gearshape") }
                }
            }
            Button { model.chatListRequest = .init(.selectChats) } label: { Label("Select Chats", systemImage: "checkmark.circle") }
            if prefs.filtering {
                Button { prefs.clearFilters() } label: { Label("Clear filters", systemImage: "xmark.circle") }
            }
        }
}

/// The bot picker, All bots, the connection and the gateway switch. In the demo, the connection and Leave demo first.
struct ChatListProfileItems: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    private var prefs: ChatListPrefs { ChatListPrefs.shared }
    private var runtime: GatewayRuntime? { model.runtime }
    @ViewBuilder var body: some View {
            if let runtime {
                // In the demo (#392), the way out is here too, not in Settings only: it leaves as Settings' Leave demo does.
                // Its section comes first, so Leave demo is in reach at every text size (at the largest the menu scrolls,
                // and as its last row it was out of sight).
                if model.isInDemo {
                    Section(sectionTitle(runtime)) {
                        Label(runtime.socketState.label, systemImage: connectionSymbol(runtime.socketState))
                        if case .open = runtime.socketState {} else {
                            Button { Task { await runtime.reconnectNow() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                        }
                        Button { Task { await model.endDemo() } } label: { Label("Leave demo", systemImage: "rectangle.portrait.and.arrow.right") }
                            .accessibilityIdentifier("chats.leaveDemo")
                    }
                }
                // Picked by hand, the bot is the app's and the list's. The one ticked is the one whose face the button shows.
                Picker("Profile", selection: Binding(get: { model.listChipProfile ?? "" }, set: { runtime.selectedProfile = $0; prefs.choose(.one($0)) })) {
                    ForEach(runtime.profiles) { p in
                        Label { Text(p.label) } icon: { Image(uiImage: BotAvatarImage.cached(profile: p.name, scheme: colorScheme)).renderingMode(.original) }.tag(p.name)
                    }
                }
                Toggle(isOn: Binding(get: { prefs.bot == .all }, set: { all in
                    if let one = ListBot.takenOver(allBots: all, selected: runtime.selectedProfile) { prefs.choose(one) }
                })) { Label("All bots", systemImage: "person.2") }
                #if os(macOS)
                if !model.isInDemo { Button { model.chatListRequest = .init(.newBot) } label: { Label("New Bot…", systemImage: "plus") } }
                #endif
                if !model.isInDemo {
                    Divider()
                    Section(sectionTitle(runtime)) {
                        Label(runtime.socketState.label, systemImage: connectionSymbol(runtime.socketState))
                        if case .open = runtime.socketState {} else {
                            Button { Task { await runtime.reconnectNow() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                        }
                    }
                }
                // Two gateways (a main machine and a homelab, say): switch here instead of
                // Settings › Gateways and Status. Sessions belong to each gateway, so the list reloads.
                if model.store.connections.count > 1 {
                    Section("Switch gateway") {
                        ForEach(model.store.connections.filter { $0.id != runtime.connection.id }) { c in
                            Button { Task { await model.activate(c) } } label: { Label(c.name, systemImage: "server.rack") }
                        }
                    }
                }
            }
            }
    /// The connection's section title: with a backup address (#283), the address in use beside the gateway's name.
    private func sectionTitle(_ runtime: GatewayRuntime) -> String {
        [runtime.connection.name, runtime.addressLabel].compactMap { $0 }.joined(separator: " · ")
    }
    private func connectionSymbol(_ s: SocketState) -> String {
        switch s {
        case .open: return "checkmark.circle.fill"
        case .connecting, .reconnecting, .unreachable(.restarting, _): return "arrow.triangle.2.circlepath"
        case .authRejected, .failed: return "xmark.octagon.fill"
        case .unreachable: return "exclamationmark.triangle.fill"
        case .idle: return "circle"
        }
    }
}

extension Notification.Name {
    /// The Mac's Chats › Refresh Chats (⌘R): the Chats list's own refresh, which also asks for
    /// the bots when their first answer failed.
    static let refreshChats = Notification.Name("vory.refreshChats")
}

/// Hands the list's Select mode to the morph bar, and takes it back when the list goes.
private struct ChatsSelectPublisher: ViewModifier {
    var state: AppModel.ChatsSelect?
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        content
            .onChange(of: state, initial: true) { _, s in if model.chatsSelect != s { model.chatsSelect = s } }
            .onDisappear { model.chatsSelect = nil }
    }
}
