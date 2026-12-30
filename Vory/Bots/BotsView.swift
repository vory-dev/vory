import SwiftUI
import VoryCore

/// Bots are the gateway's profiles: each is an agent with its own instructions, model and
/// sessions. A bot's chats are just sessions filtered to that profile. The iPhone and the iPad have them in
/// one list with the group chats (`BotsList`); on the Mac hosted group rooms (`groups.*`) sit under the grid.
struct BotsView: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var showNewBot = false
    @State private var searchText = ""
    @State private var searchPresented = false
    /// A bot being edited in the same sheet that creates one.
    @State private var editing: Asked?
    /// A bot whose folder is being renamed, and one about to be deleted, from its menu (#139).
    @State private var renaming: Asked?
    @State private var deleting: Asked?
    /// The sheet "Pins" (#522).
    @State private var pinsAsked: PinsAsked?
    /// With the gateway it was asked on: the answer can come once Vory is on another one, with a bot of the same name (#933).
    private struct Asked: Identifiable {
        let bot: ProfileInfo
        let runtime: GatewayRuntime
        var id: String { bot.id }
    }
    /// Rename bot… is offered only where the gateway has the route (#315).
    @State private var renameSupported = false
    @State private var path = NavigationPath()
    /// The bot whose pages are over the grid, nil with none (or a group chat) there. The Duo keeps its own beside the path.
    @State private var openedBot: BotOnGateway?

    @Environment(\.wideLayout) private var wide
    #if os(iOS)
    @Environment(\.chatsSplit) private var split
    /// The columns where the list and its pages are two (`BotsSplit`).
    @State private var columns = NavigationSplitViewVisibility.doubleColumn
    /// They have been there, so the one-column stack comes out of a fold.
    @State private var hadTwo = false
    /// By the model and not by the environment, since it's asked after a wait too.
    private var inTwo: Bool { model.isDuo && model.chatsSplit }
    /// Answers to a pull that have come.
    @State private var pulls = 0
    private var isInFront: Bool { model.selectedTab == .bots && (inTwo ? columns != .detailOnly : stack.wrappedValue.isEmpty && DuoState.shared.composedPushByTab[.bots] == nil) }
    #else
    /// The page's width as laid out, for the grid's column count.
    @State private var pageWidth: CGFloat = 0
    /// As many 150 pt columns as fit, kept even so a
    /// fold down the middle (the Duo's book posture) falls between cards.
    private var columns: [GridItem] {
        wide ? EvenColumns.items(EvenColumns.count(width: min(pageWidth, 720), minimum: 150, spacing: 18), spacing: 18)
             : EvenColumns.items(2, spacing: 14)
    }
    #endif

    /// A bot's page, with the gateway it was opened on: it reads from that one and leaves with it (#933).
    struct BotRoute: Hashable {
        var bot: ProfileInfo
        var gateway: InUse
    }

    /// Press and hold a bot: its settings page (colour, look, description, model, instructions).
    struct BotSettingsRoute: Hashable {
        var profile: String
        var gateway: InUse
    }

    /// The stack's path, whichever holds it.
    private var stack: Binding<NavigationPath> {
        #if os(iOS)
        if model.isDuo { return DuoState.shared.pathBinding(for: .bots) }
        #endif
        return $path
    }

    /// Kept where the path is: the Duo takes the page down while another tab is in front, and its path stays.
    private var openBot: Binding<BotOnGateway?> {
        #if os(iOS)
        if model.isDuo {
            let box = DuoState.shared.pathBox(for: .bots)
            return Binding(get: { box.bot }, set: { box.bot = $0 })
        }
        #endif
        return $openedBot
    }

    /// Opens a page over the first one: one of `bot`'s, or a group's chat.
    private func pushToStack<V: Hashable>(_ value: V, of bot: ProfileInfo?, on gateway: GatewayRuntime) {
        openBot.wrappedValue = bot.map { BotOnGateway(name: $0.name, connectionID: gateway.connection.id) }
        model.frontChanges += 1
        #if os(iOS)
        if model.isDuo {
            let box = DuoState.shared.pathBox(for: .bots), chat = value as? ChatRoute
            // The entry whose page it is, a new chat nobody's (`newAt`), and which page: each has one of a kind, but a bot has several chats.
            let row = chat != nil && chat?.storedID == nil ? nil : (bot.map(BotsEntry.bot) ?? (value as? Room).map(BotsEntry.group))?.id
            let page = chat.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(V.self))
            if inTwo {
                // Beside the list a page takes the place of what's there. One that's there already stays, also if its bot or group has changed
                // since (a group does with each message). It asks for its chat again, which changes nothing unless it couldn't open.
                DuoState.shared.clearSheetChat(on: .bots)
                let isOpen = row != nil && row == box.marked(on: gateway.connection.id) && box.first?.page == page && box.path.count == 1
                if !isOpen { box.path = NavigationPath([value]) } else if let id = chat?.storedID { model.openTries[id, default: 0] += 1 }
            } else { box.path.append(value) }
            (box.first, box.newAt, box.taps) = (row.map { ($0, gateway.connection.id, page) }, nil, box.taps + 1)
            return
        }
        #endif
        path.append(value)
    }

    var body: some View {
        page
            // Outside the shapes: a fold makes one of them anew, and what's typed here stays. A deleted bot's page goes also while the list is away.
            .sheet(isPresented: $showNewBot) { if let rt = model.runtime { NewBotSheet(runtime: rt).sheetFrame().withAppModel() } }
            .sheet(item: $editing) { a in NewBotSheet(runtime: a.runtime, editing: a.bot).sheetFrame().withAppModel() }
            .sheet(item: $renaming) { a in BotRenameSheet(profileName: a.bot.name, runtime: a.runtime) { _ in renaming = nil }.sheetFrame().withAppModel() }
            .sheet(item: $pinsAsked) { asked in if let rt = model.runtime { PinsSheet(runtime: rt, asked: asked).sheetFrame().withAppModel() } }
            .emptiesStack(stack, withBot: openBot)
    }

    @ViewBuilder private var page: some View {
        #if os(iOS)
        if model.isDuo, split {
            BotsSplit(path: stack, columns: $columns) { stackContent(inColumn: true) }.onAppear { hadTwo = true }
        } else {
            DuoTabNavigationStack(tab: .bots, path: $path, folded: hadTwo) { stackContent() }
        }
        #else
        DuoTabNavigationStack(tab: .bots, path: $path) { stackContent() }
        #endif
    }

    @ViewBuilder private func stackContent(inColumn: Bool = false) -> some View {
            firstPage
            .modifier(DuoRootLiveScope(tab: .bots))
            .navigationTitle("Bots")
            .pageSearchable(text: $searchText, isPresented: $searchPresented, prompt: "Search bots", always: inColumn)
            .tabRoot(.bots, inColumn: inColumn)
            .background(InteractivePopEnabler())
            .overlay {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-vory-shape-grid") { ShapeSeatGrid() }
                if ProcessInfo.processInfo.arguments.contains("-vory-motion-demo") { MotionDemoView() }
                // The measuring scene: six bots on screen, one of them working.
                if ProcessInfo.processInfo.arguments.contains("-vory-motion-bench") { MotionDemoView(bench: true) }
                #endif
            }
            .modifier(BotsNewBotToolbar(show: !MorphTopBar.active(model) && !model.isInDemo, isDuo: model.isDuo) {
                showNewBot = true
            })
            .confirmationDialog(BotDelete.question(deleting?.bot.label ?? "this bot"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { d in
                Button("Delete bot", role: .destructive) { Task { await delete(d) } }
            } message: { _ in Text(BotDelete.consequence) }
            // The question is closed with its gateway.
            .onChange(of: deleting.map { $0.runtime !== model.runtime } ?? false) { _, left in if left { deleting = nil } }
            // What the last gateway said goes with it, also where the next one isn't connected.
            .onChange(of: model.runtime.map(ObjectIdentifier.init)) { _, _ in (error, renameSupported) = (nil, false) }
            .navigationDestination(for: BotSettingsRoute.self) { r in ProfileCardView(profileName: r.profile, runtime: r.gateway.runtime).untitledPage() }
            .navigationDestination(for: Room.self) { RoomView(room: $0).pushedPage() }
            .navigationDestination(for: ChatRoute.self) { ConversationView(route: $0).pushedPage() }
            #if os(iOS)
            .reloadable(ownWheel: !(model.isDuo && !wide)) { await load(); pulls += 1 }
            // Search in the side strip: a list that's put away comes back for it.
            .onChange(of: DuoState.shared.tabSearchRequest?.id) { _, id in if id != nil, inTwo, model.selectedTab == .bots { columns = .doubleColumn } }
            #else
            .reloadable { await load() }
            .task(id: model.runtime?.connection.id) { await load() }
            #endif
            .onChange(of: model.pageRequest) { _, r in
                guard let r, r.kind == .botsNewBot else { return }
                model.pageRequest = nil; showNewBot = !model.isInDemo
            }
            .onChange(of: DuoState.shared.tabSearchRequest?.id) { _, _ in
                guard DuoState.shared.tabSearchRequest?.tab == .bots else { return }
                DuoState.shared.tabSearchRequest = nil
                searchPresented = true
            }
    }

    #if os(iOS)
    @ViewBuilder private var firstPage: some View {
        if let rt = model.runtime {
            BotsList(runtime: rt, search: searchText, inFront: isInFront, chosen: inTwo ? DuoState.shared.pathBox(for: .bots).marked(on: rt.connection.id) : nil, pulls: pulls, load: load,
                     stillInFront: { model.runtime === rt && isInFront }, push: { push($0, on: rt) }, pinsAsked: $pinsAsked) { notices(rt) } botMenu: { botActions($0, rt) }
                // Another gateway's list begins anew.
                .id(ObjectIdentifier(rt))
        } else {
            noGateway
        }
    }

    private func push(_ page: BotsPage, on rt: GatewayRuntime) {
        switch page {
        case .bot(let bot): pushToStack(BotRoute(bot: bot, gateway: InUse(runtime: rt)), of: bot, on: rt)
        case .chat(let route, let bot): pushToStack(route, of: bot, on: rt)
        case .group(let room): pushToStack(room, of: nil, on: rt)
        }
    }
    #else
    private var firstPage: some View {
        ScrollView {
            pageContent
                // Cards the size of the phone's, in a column, not pills the width of the window.
                .readingColumn(720)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        }
        .onScrollPhaseChange { _, phase in BotAmbient.shared.scrolling = phase != .idle }
    }
    #endif

    private var noGateway: some View { ContentUnavailableView("No gateway selected", systemImage: "antenna.radiowaves.left.and.right.slash") }

    /// What is being deleted and what went wrong, at the top: under a long list nobody saw it.
    @ViewBuilder private func notices(_ rt: GatewayRuntime) -> some View {
        ForEach(rt.profiles.filter { BotDeletes.shared.contains($0.name, on: rt.connection.id) }) { p in
            HStack(spacing: 8) { ProgressView(); Text("Deleting \(p.label)…") }
                .font(.footnote).foregroundStyle(.secondary).padding()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("bots.deleting")
        }
        if let error { Text(error).foregroundStyle(.red).font(.footnote).padding() }
    }

    #if os(macOS)
    /// The notices, the grid of bots and the group chats under it.
    @ViewBuilder private var pageContent: some View {
        if let rt = model.runtime {
            notices(rt)
            let pins = PinnedNow(on: rt), pinned = Set(pins.shown.map(\.id))
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(Array(pins.first(rt.profiles, BotsEntry.bot).filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) || $0.label.localizedCaseInsensitiveContains(searchText) }.enumerated()), id: \.element.id) { i, p in
                    // A click opens the bot's settings (its look, instructions and model); its chats and the rest are a
                    // right-click away (2026-10-13).
                    Button {
                        pushToStack(BotSettingsRoute(profile: p.name, gateway: InUse(runtime: rt)), of: p, on: rt)
                    } label: {
                        BotCardCell(runtime: rt, profile: p, slot: i, slots: rt.profiles.count).pinSign(pinned.contains(BotsEntry.bot(p).id))
                    }
                    .buttonStyle(.plain)
                    // VoiceOver: the menu's items as the card's actions, from the same list.
                    .accessibilityActions { botActions(p, rt) }
                    .accessibilityIdentifier("bots.card.\(p.name)")
                    .contextMenu { botActions(p, rt) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 18)
            if rt.profiles.isEmpty {
                Text("No profiles reported by this gateway.").foregroundStyle(.secondary).font(.footnote).padding()
            }
            // Words, not a control: where the line fits on one line it's 16 pt tall, and the audit took it for a tap target
            // that's too small (#652). VoiceOver still reads it.
            Text("Each bot is a Hermes profile: its own SOUL.md, model and sessions. \(DeviceWords.Tap) one for its chats.")
                .accessibilityRespondsToUserInteraction(false)
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 28).padding(.top, 14)
            if let rooms = rt.botsKept.groups, !rooms.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Group chats").font(.title3.weight(.semibold)).padding(.horizontal, 20).padding(.top, 26)
                    if rt.botsKept.driver == false {
                        Label("The room driver is not running on the gateway; group chats are listed but the bots will not answer in them.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20)
                    }
                    ForEach(pins.first(rooms, BotsEntry.group)) { room in
                        let entry = BotsEntry.group(room)
                        NavigationLink(value: room) { RoomCard(room: room).pinSign(pinned.contains(entry.id)) }.buttonStyle(.plain)
                            .accessibilityActions { pinButtons(entry, on: rt, asked: $pinsAsked) }
                            .contextMenu { pinButtons(entry, on: rt, asked: $pinsAsked) }
                    }
                    Text("Start one from the compose button on Chats by adding more than one bot.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20)
                }
            }
        } else {
            noGateway
        }
    }
    #endif

    /// Everything the Bots page does to one bot, in one menu (#139): what to do with it, then
    /// changing it, then deleting it, last and in red. The default bot's folder is fixed, so it
    /// has neither Rename nor Delete (Edit Bot says why). A bot being deleted isn't changed or deleted again meanwhile.
    /// Nine items at most, a pinned bot's that isn't in use. One more needs room under the bot's card too: `BotPreview.most`.
    @ViewBuilder private func botActions(_ p: ProfileInfo, _ rt: GatewayRuntime) -> some View {
        let going = BotDeletes.shared.contains(p.name, on: rt.connection.id)
        Button { pushToStack(ChatNavigation.tokened(ChatRoute(storedID: nil, title: nil, profile: p.name)), of: p, on: rt) } label: { Label("New chat", systemImage: "square.and.pencil") }
        #if os(macOS)
        let pageName = "Chats"
        #else
        let pageName = "Bot page"
        #endif
        Button { pushToStack(BotRoute(bot: p, gateway: InUse(runtime: rt)), of: p, on: rt) } label: { Label(pageName, systemImage: "bubble.left.and.bubble.right") }
        if rt.selectedProfile != p.name {
            Button { rt.selectedProfile = p.name } label: { Label("Make active", systemImage: "checkmark.circle") }
        }
        pinButtons(.bot(p), on: rt, asked: $pinsAsked)
        Divider()
        // Not in the demo (#494): Edit Bot has the look editor, which wrote the person's own bot's look.
        if !rt.isEphemeral { Button { editing = Asked(bot: p, runtime: rt) } label: { Label("Edit bot…", systemImage: "pencil") }.disabled(going) }
        if renameSupported, p.isDefault != true {
            Button { renaming = Asked(bot: p, runtime: rt) } label: { Label("Rename bot…", systemImage: "folder.badge.gearshape") }.disabled(going)
        }
        Button { pushToStack(BotSettingsRoute(profile: p.name, gateway: InUse(runtime: rt)), of: p, on: rt) } label: { Label("Bot settings", systemImage: "slider.horizontal.3") }
        if BotDelete.canDelete(p, isEphemeral: rt.isEphemeral) {
            Divider()
            Button(role: .destructive) { deleting = Asked(bot: p, runtime: rt) } label: { Label(going ? "Deleting…" : "Delete bot…", systemImage: "trash") }
                .disabled(going)
        }
    }

    private func delete(_ d: Asked) async {
        guard model.runtime === d.runtime else { return }
        let label = d.bot.label
        error = nil
        do {
            try await BotDelete.delete(d.bot.name, runtime: d.runtime, inUse: model.runtime)
        } catch {
            // The page is the gateway in use's.
            if model.runtime === d.runtime { self.error = BotDelete.failure(label, error) }
        }
    }

    /// False when neither the bots nor the groups answered.
    @discardableResult private func load() async -> Bool {
        guard let rt = model.runtime else { return false }
        #if os(iOS)
        async let chats: Void = rt.botChats.load()
        #endif
        await rt.loadProfiles()
        var answered = false
        let asked = rt.botsKept.ask()
        await Self.read(canRename: { await BotRename.supported(on: rt.api) }, call: { try await rt.rpc($0, $1) }, inUse: { model.runtime === rt }) { part in
            switch part {
            case .canRename(let can): renameSupported = can
            case .groups(let rooms, let driver):
                rt.botsKept.take(groups: rooms, driver: driver, asked: asked)
                answered = true
            case .error(let words): error = words
            }
        }
        #if os(iOS)
        do { try await chats } catch {
            if model.runtime === rt, self.error == nil { self.error = error.localizedDescription }
            return answered
        }
        #endif
        return true
    }

    /// What the page reads from its gateway beside the bots.
    enum Part { case canRename(Bool), groups([Room], driver: Bool?), error(String?) }
    /// Reads the parts in turn. `inUse`, asked after each wait, says whether their gateway is still the one in use: an answer
    /// that comes later is nobody's, and the page has the next gateway's group chats by then. A gateway that doesn't know the
    /// call has no group chats. After any other failure those that are known stay.
    static func read(canRename: () async -> Bool, call: (String, [String: JSONValue]) async throws -> JSONValue,
                     inUse: () -> Bool, got: (Part) -> Void) async {
        let can = await canRename()
        guard inUse() else { return }
        got(.canRename(can))
        do {
            let capabilities: GroupsCapabilities = try await call("groups.capabilities", [:]).decode()
            guard inUse() else { return }
            let r: GroupsListResult = try await call("groups.list", ["limit": 50]).decode()
            guard inUse() else { return }
            got(.groups(r.rooms, driver: capabilities.driver))
            got(.error(nil))
        } catch {
            guard inUse() else { return }
            let none = (error as? RPCError)?.code == RPCError.methodNotFound
            if none { got(.groups([], driver: nil)) }
            got(.error(none ? nil : error.localizedDescription))
        }
    }
}

/// Attaches Bots' trailing New Bot toolbar button only when it is shown, avoiding an empty
/// `.toolbar` item in demo mode or under `MorphTopBar`.
private struct BotsNewBotToolbar: ViewModifier {
    var show: Bool
    var isDuo: Bool
    var action: @MainActor () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if show {
            content.pageToolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { action() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New bot")
                        .accessibilityIdentifier("bots.newBot")
                }
                .duoAxisHorizontalOnly(isDuo)
            }
        } else {
            content
        }
    }
}

#if os(macOS)
/// Isolates each bot card's `runtime.chats` / `isRunning` observation from `BotsView.body`,
/// pausing working-state reads while `\.botsLive` is false (another tab or covered by a push)
/// while keeping the last live status so a covered page or swipe-back never flashes idle.
private struct BotCardCell: View {
    var runtime: GatewayRuntime
    var profile: ProfileInfo
    var slot: Int
    var slots: Int
    @Environment(\.botsLive) private var botsLive
    @State private var lastWorking = false

    var body: some View {
        let working = botsLive
            ? runtime.chats.contains { $0.profileName == profile.name && $0.isRunning }
            : lastWorking
        BotCard(profile: profile, isActive: runtime.selectedProfile == profile.name, working: working, slot: slot, slots: slots)
            .onChange(of: working, initial: true) { _, next in
                if botsLive, lastWorking != next { lastWorking = next }
            }
    }
}

/// A bot on the Bots page: the bot floating above a glass pill with its name and model, like the
/// header of its chat. It blinks and glances on its own; while it works it moves.
struct BotCard: View {
    var profile: ProfileInfo
    var isActive: Bool
    var working: Bool
    /// This card's turn in the grid: only one bot moves its body per five-second block.
    var slot = 0
    var slots = 1

    private var ambient: BotAmbient { BotAmbient.shared }
    @AppStorage(BotAvatarStore.storageKey) private var avatarsRaw = ""
    @AppStorage(BotAvatarStore.glassAllKey) private var glassAll = false
    /// Every shape ends at a different height (a pill well above the frame, a blob near its
    /// bottom); the overlap is measured from the shape's real base so each bot sits the same.
    /// From the stored looks this view reads, so a changed shape re-seats it: read from the store
    /// directly, the card kept the old shape's seat (a cloud changed to a circle sat 10 pt low,
    /// over its own name; feedback on 1.5 (17): "it now broke the look").
    private var overlap: CGFloat {
        Self.overlap(shape: BotAvatarStore.choice(for: profile.name, overrides: BotLookMaps.map(avatarsRaw)).spec(hex: "").shape)
    }
    static func overlap(shape: String) -> CGFloat { 10 + 78 * BotFace.seatDrop(shape) }

    var body: some View {
        VStack(spacing: -overlap) {
            // The bot sits on the pill, its base a few points over the top edge.
            // Only a working bot moves (the battery rule); while the page scrolls the eyes follow
            // the scroll (BotAmbient's gaze), nothing else (decision C).
            BotAvatar(profile: profile.name, size: 78, active: working,
                      mood: BotFaceView.Mood(profile: profile.name, followsTilt: true, groupIndex: slot, groupCount: slots))
                .zIndex(1)
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Text(profile.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if isActive { Circle().fill(Color.vory).frame(width: 6, height: 6).accessibilityLabel("active") }
                }
                Text(profile.model.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? "no model")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 7)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.label), \(profile.model ?? "no model")\(isActive ? ", active" : "")\(working ? ", working" : "")")
    }
}
#endif

#if DEBUG
/// Every body shape on its pill, for checking that each one sits the same.
private struct ShapeSeatGrid: View {
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(BotLookSpec.shapes, id: \.self) { shape in
                    VStack(spacing: -(10 + 78 * BotFace.seatDrop(shape))) {
                        BotFaceView(spec: BotLookSpec(shape: shape, eyes: "classic", hex: "#0A84FF", finish: "glass"), size: 78, active: false, mood: BotFaceView.Mood(profile: "grid-\(shape)"))
                            .zIndex(1)
                        VStack(spacing: 2) { Text(shape).font(.subheadline.weight(.semibold)); Text("model").font(.caption2).foregroundStyle(.secondary) }
                            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 7).frame(maxWidth: .infinity)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
    }
}
#endif

/// Every pose the bots know, side by side: the working routines on a few shapes and finishes,
/// then each state held. Tap a bot for the tap turn. Settings › Bots › Preview motion, and
/// DEBUG `-vory-motion-demo` over the Bots tab.
struct MotionDemoView: View {
    private struct Cell: Identifiable { let id: String; let spec: BotLookSpec; let state: BotFace.State; let active: Bool }
    /// Six bots at rest and one working: the scene the CPU and frame time are measured on.
    var bench = false
    private static let benchCells: [Cell] = [
        Cell(id: "working · blob", spec: BotLookSpec(shape: "blob", eyes: "curious", hex: "#E07A5F"), state: .working, active: true),
        Cell(id: "idle · triangle", spec: BotLookSpec(shape: "triangle", eyes: "bold", hex: "#F5A524"), state: .idle, active: false),
        Cell(id: "idle · pill", spec: BotLookSpec(shape: "pill", eyes: "wide", hex: "#F4F4F5", finish: "glass"), state: .idle, active: false),
        Cell(id: "idle · cloud", spec: BotLookSpec(shape: "cloud", eyes: "classic", hex: "#4C8DFF"), state: .idle, active: false),
        Cell(id: "idle · circle", spec: BotLookSpec(shape: "circle", eyes: "classic", hex: "#111111", finish: "glass"), state: .idle, active: false),
        Cell(id: "idle · drop", spec: BotLookSpec(shape: "drop", eyes: "tiny", hex: "#2BB5A0"), state: .idle, active: false),
        Cell(id: "idle · hexagon", spec: BotLookSpec(shape: "hexagon", eyes: "round", hex: "#8E6CFF"), state: .idle, active: false),
    ]
    private let cells: [Cell] = [
        Cell(id: "working · blob", spec: BotLookSpec(shape: "blob", eyes: "curious", hex: "#E07A5F"), state: .working, active: true),
        Cell(id: "working · triangle", spec: BotLookSpec(shape: "triangle", eyes: "bold", hex: "#F5A524"), state: .working, active: true),
        Cell(id: "working · pill", spec: BotLookSpec(shape: "pill", eyes: "wide", hex: "#F4F4F5", finish: "glass"), state: .working, active: true),
        Cell(id: "working · cloud", spec: BotLookSpec(shape: "cloud", eyes: "classic", hex: "#4C8DFF", finish: "glass"), state: .working, active: true),
        Cell(id: "working · circle", spec: BotLookSpec(shape: "circle", eyes: "classic", hex: "#111111", finish: "glass"), state: .working, active: true),
        Cell(id: "working · drop", spec: BotLookSpec(shape: "drop", eyes: "tiny", hex: "#2BB5A0"), state: .working, active: true),
        Cell(id: "thinking", spec: BotLookSpec(shape: "circle", eyes: "classic", hex: "#111111", finish: "glass"), state: .thinking, active: true),
        Cell(id: "using tool", spec: BotLookSpec(shape: "square", eyes: "classic", hex: "#4C8DFF", finish: "glass"), state: .usingTool, active: true),
        Cell(id: "approval", spec: BotLookSpec(shape: "triangle", eyes: "bold", hex: "#F5A524"), state: .awaitingApproval, active: true),
        Cell(id: "error", spec: BotLookSpec(shape: "hexagon", eyes: "round", hex: "#FF453A", finish: "glass"), state: .error, active: true),
        Cell(id: "reconnecting", spec: BotLookSpec(shape: "drop", eyes: "tiny", hex: "#2BB5A0"), state: .reconnecting, active: true),
        Cell(id: "streaming", spec: BotLookSpec(shape: "blob", eyes: "classic", hex: "#BF5AF2"), state: .streaming, active: true),
        Cell(id: "guide (Vory)", spec: BotLookSpec.vory, state: .guide, active: false),
        Cell(id: "idle", spec: BotLookSpec(shape: "cloud", eyes: "sleepy", hex: "#F4F4F5"), state: .idle, active: false),
        Cell(id: "idle · curious", spec: BotLookSpec(shape: "square", eyes: "curious", hex: "#30D158"), state: .idle, active: false),
    ]
    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
    /// Off: the state cells drop to idle (the bodies morph back); on again: they morph in.
    @State private var holding = true
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(bench ? Self.benchCells : cells) { c in
                        let state: BotFace.State = holding || c.state == .working || c.state == .guide ? c.state : .idle
                        VStack(spacing: 6) {
                            BotFaceView(spec: c.spec, size: 72, active: c.active && (holding || c.state == .working), mood: BotFaceView.Mood(profile: "demo-\(c.id)", state: state))
                            Text(c.id).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
                HStack(spacing: 12) {
                    Button(holding ? "Release states" : "Hold states") { holding.toggle() }.buttonStyle(.glass)
                    Button("Finish spin (all)") { for c in (bench ? Self.benchCells : cells) { BotAmbient.shared.turnFinished(profile: "demo-\(c.id)") } }.buttonStyle(.glass)
                }
                .padding(.bottom, 120)
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle("Preview motion")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if os(macOS)
struct RoomCard: View {
    var room: Room
    var body: some View {
        HStack(spacing: 12) {
            // The members' bots, overlapping like a group in Messages.
            HStack(spacing: -12) {
                ForEach(Array(room.members.prefix(3).enumerated()), id: \.offset) { _, m in
                    BotAvatar(profile: m.profile ?? m.handle ?? "?", size: 32)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(room.name).font(.body.weight(.medium)).lineLimit(1)
                Text(room.members.compactMap { $0.displayName ?? $0.handle ?? $0.profile }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
        .padding(.horizontal, 16)
    }
}
#endif

/// Creates a hosted group chat on the gateway for these bots; the name is what the room is called.
enum GroupChats {
    static func create(runtime: GatewayRuntime, name: String, profiles: [ProfileInfo]) async throws -> Room {
        // The gateway does not mint room ids: the client sends one (a string, letters/digits/-._:).
        let roomID = GroupCreate.newRoomID()
        let list: [JSONValue] = profiles.prefix(6).map { .object(["member_id": .string($0.name), "handle": .string($0.name), "profile": .string($0.name), "display_name": .string($0.label)]) }
        let r = try await runtime.rpc("groups.create", GroupCreate.params(name: String(name.prefix(200)), members: list, roomID: roomID))
        // Gateways answer in different shapes (the room, {room}, or an id only); the room list is
        // the one source that always has the full record, so the new room is taken from there.
        let createdID = r["room_id"]?.stringValue ?? r["room"]?["room_id"]?.stringValue ?? r["id"]?.stringValue ?? roomID
        let all: GroupsListResult = try await runtime.rpc("groups.list", ["limit": 100]).decode()
        let room = all.rooms.first { $0.roomId == createdID && !$0.roomId.isEmpty }
            ?? all.rooms.filter { $0.name == name && $0.disbandedAt == nil }.max { $0.updatedAt < $1.updatedAt }
        guard let room, !room.roomId.isEmpty else { throw HermesAPIError.transport("The gateway created the group chat but did not list it.") }
        return room
    }
}

/// "New group" the way Messages does it: a name, then tick the bots (profiles) that take part.
struct NewRoomSheet: View {
    var runtime: GatewayRuntime
    var onCreated: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: Set<String> = []
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            SettingsList {
                Section {
                    TextField("Room name", text: $name)
                } footer: { Text("A hosted group chat on this gateway; every bot you add takes part in one shared thread.") }
                Section {
                    ForEach(runtime.profiles) { p in
                        Button {
                            if members.contains(p.name) { members.remove(p.name) } else { members.insert(p.name) }
                        } label: {
                            HStack(spacing: 12) {
                                BotAvatar(profile: p.name, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.label)
                                    if let d = p.description, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                Image(systemName: members.contains(p.name) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(members.contains(p.name) ? Color.vory : Color.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                    if runtime.profiles.isEmpty { Text("No profiles reported by this gateway.").foregroundStyle(.secondary).font(.footnote) }
                } header: { Text("Bots") }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
            .navigationTitle("New Room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Creating…" : "Create") { Task { await create() } }
                        .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || members.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func create() async {
        busy = true; defer { busy = false }
        let list: [JSONValue] = runtime.profiles.filter { members.contains($0.name) }.map {
            .object(["member_id": .string($0.name), "handle": .string($0.name), "profile": .string($0.name), "display_name": .string($0.label)])
        }
        do {
            _ = try await runtime.rpc("groups.create", GroupCreate.params(name: name.trimmingCharacters(in: .whitespaces), members: list))
            await onCreated()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct BotRow: View {
    var profile: ProfileInfo
    var isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            BotAvatar(profile: profile.name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.label).font(.body.weight(.medium))
                    if isActive { Text("active").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(.tint.opacity(0.15), in: .capsule).foregroundStyle(.tint) }
                }
                Text([profile.description, profile.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One bot: its instructions up top, then its sessions. Opening a session switches the app's
/// selected profile to this bot first, because every session RPC is profile-scoped.
struct BotDetailView: View {
    @Environment(AppModel.self) private var model
    var profile: ProfileInfo
    /// The gateway the page was opened on. It closes once Vory has left it (#933): the one in use then can have a bot of the
    /// same name.
    let runtime: GatewayRuntime?
    @State private var sessions: [StoredSession] = []
    /// The gateway has answered for the list (or there is none to ask): until then it is not known to be empty.
    @State private var loaded = false
    @State private var error: String?
    @State private var pendingDelete: StoredSession?
    @State private var pageID = UUID()
    /// None under Apple's tab bar, which takes a page down with its tab.
    @Environment(\.pageTab) private var pageTab
    /// Read so that the title follows a name given on this device.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    var body: some View {
        let _ = namesRaw
        SettingsList {
            Section {
                NavigationLink { ProfileCardView(profileName: profile.name, runtime: runtime).pushedPage() } label: {
                    HStack(spacing: 12) {
                        BotAvatar(profile: profile.name, size: 36)
                        Text("Profile")
                    }
                }
            }
            Section {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if sessions.isEmpty, loaded, error == nil {
                    Text("No chats with this bot yet.").foregroundStyle(.secondary).font(.footnote)
                }
                ForEach(sessions) { s in
                    NavigationLink(value: ChatRoute(storedID: s.id, title: s.displayTitle, profile: profile.name)) {
                        SessionRow(session: s, needsYou: runtime?.needsAttention.contains(s.id) ?? false, live: runtime?.chatForStored(s.id)?.isRunning ?? false)
                    }
                    // A Bot Chat isn't deleted from here. Delete is all the menu has, so it has none.
                    .modifier(BotRowMenu(on: runtime?.isKnownBotChat(s.id) != true, session: s, bot: profile.name) { pendingDelete = s })
                }
            } header: { Text("Chats") }
        }
        .navigationTitle(profile.label)
        .navigationBarTitleDisplayMode(.inline)
        // Landed from a card's tap: the bot's face here plays the reaction the push covered.
        .background(ArrivalProbe(profile: profile.name))
        .botPageToolbar(bot: profile.name)
        // New Chat while this page is in front is a chat with this bot, on top of the page (`TabChatPushes`). The page's own
        // button names the bot itself; this is for the rest (Command-N, the old bars' circle).
        .onAppear { if (pageTab ?? .bots) == .bots { model.botPages = model.botPages.filter { $0.page != pageID } + [(page: pageID, bot: profile.name)] } }
        .onDisappear { model.botPages.removeAll { $0.page == pageID } }
        .reloadable { await load() }
        .task { await load() }
        .alert("Delete chat?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) { if let s = pendingDelete { Task { await delete(s) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the session and its transcript from the gateway.") }
        .leaves(with: runtime)
    }

    private func load() async {
        guard let rt = runtime else { loaded = true; return }
        do {
            let r: SessionListResponse = try await rt.api.get("/api/sessions", query: [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: "100")], profile: profile.name)
            sessions = r.sessions
            error = nil
            loaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func delete(_ s: StoredSession) async {
        guard let rt = runtime else { return }
        // A refusal is said; swallowed, the chat came back with the list as if never deleted (#467).
        var failure: String?
        do { guard try await Self.delete(s, of: profile.name, runtime: rt, inUse: model.runtime) else { return } }
        catch { failure = SessionMutation.message(for: error) ?? error.localizedDescription }
        await load()
        if let failure { error = "Could not delete \u{201C}\(s.displayTitle)\u{201D}: \(failure)" }
    }

    /// `inUse`: the gateway Vory is on as the question is answered. When it isn't the page's any more, nothing is sent, and
    /// this is false.
    static func delete(_ s: StoredSession, of bot: String, runtime: GatewayRuntime, inUse: GatewayRuntime?) async throws -> Bool {
        guard inUse === runtime else { return false }
        try await runtime.deleteChat(s.id, title: s.title, profile: bot, tap: runtime.chatTap())
        return true
    }
}

struct RoomView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var model
    @Environment(\.wideLayout) private var wide
    #if os(iOS)
    @Environment(\.chatsSplit) private var chatsSplit
    #endif
    var room: Room
    /// The first message, when the chat was started from the compose sheet.
    var initialText: String? = nil
    /// This room stands in a split view's detail column (`ChatDetailStack`), Chats' or, `onBots`, that of the Bots tab.
    var inDetailColumn = false
    var onBots = false
    @State private var events: [RoomEvent] = []
    @State private var text = ""
    @State private var error: String?
    @State private var cursor = 0
    @State private var loaded = false
    @State private var lastSendAt: Date = .distantPast
    @State private var first: Task<Void, Never>?
    @State private var showMembers = false
    /// The messages in view, whether somebody stands at the end, and the scroll under way: where it began.
    @State private var inView: [String] = []
    /// The first of the newest rows, which are always drawn (`thread`): set once, as the log comes in, so no row changes sides under a reader.
    @State private var drawnFrom: String?
    private static let alwaysDrawn = 48
    @State private var atEnd = true
    @State private var scroll = (phase: ScrollPhase.idle, began: (y: CGFloat(0), low: CGFloat(0)))
    @Environment(\.dismiss) private var dismiss
    /// One thread per room composer; the gateway wants the same id on every message.
    private static let threadID = "main"

    /// Its page is the open one beside the list, its gateway named all its groups, and this one isn't among them any more.
    private var isGone: Bool { onBots && model.runtime.map { rt in rt.botsKept.hasAllGroups && DuoState.shared.pathBox(for: .bots).marked(on: rt.connection.id) == BotsEntry.group(room).id && rt.botsKept.groups?.contains { $0.roomId == room.roomId } == false } == true }

    /// Which rows draw: the human's messages as blue bubbles, the bots' as grey ones with the
    /// bot in front, room activity as a quiet line (typing becomes the bubble below instead, and
    /// "settled", which the gateway files after every exchange, says nothing the thread does
    /// not); everything else stays out of the way.
    private var shown: [RoomEvent] {
        events.filter { $0.kind.hasPrefix("message.") || ($0.kind == "room.activity" && !Self.isTyping($0) && Self.status(of: $0) != "settled") }
    }

    private static func status(of ev: RoomEvent) -> String {
        (ev.payload["status"]?.stringValue ?? ev.payload["state"]?.stringValue ?? ev.payload["text"]?.stringValue ?? "").lowercased()
    }
    private static func isTyping(_ ev: RoomEvent) -> Bool {
        let s = status(of: ev); return s.contains("typing") || s.contains("thinking") || s.contains("working") || s.contains("composing")
    }
    /// What the room's log says about who is working, read when the log changes (in `load`), not
    /// in the body: every keystroke in the composer runs the body again.
    @State private var activity = GroupActivity.Reading()
    /// Who is working: the bots the room's log says are on a turn now (`GroupActivity`).
    private var typing: [RoomMember] { activity.working() }

    var body: some View {
        let working = typing
        thread(working: working)
            // The group's own header: its bots over its name, and the member list a tap away.
            #if os(iOS)
            .modifier(GroupChatBar(room: room, working: working, onSplitPage: inDetailColumn, onBack: { dismiss() }, onMembers: { showMembers = true }))
            // Off the Duo the bar is hidden, which switches off the edge swipe back; put it back.
            .background(InteractivePopEnabler())
            // Deleted on another device while its page is open beside the list: it closes, but not over words that aren't sent (#1084). On the next
            // turn, since Back can lead here to a group that's gone already, and the stack is still at it then.
            .onChange(of: isGone) { _, gone in if gone { Task { @MainActor in if isGone, text.isEmpty { DuoState.shared.pathBox(for: .bots).path = NavigationPath() } } } }
            // The group chat's row, also when it was opened while the Duo was closed.
            .onAppear {
                guard inDetailColumn, !onBots, model.isDuo else { return }
                let row = ChatNavigation.selectionID(ofRoom: room.roomId)
                if model.chatSelectionID != row { model.chatSelectionID = row }
            }
            #else
            .pageToolbar {
                ToolbarItem(placement: .principal) {
                    GroupToolbarTitle(room: room, working: working) { showMembers = true }
                }
            }
            .navigationSubtitle(GroupActivity.names(room.members))
            #endif
            .sheet(isPresented: $showMembers) { GroupMembersSheet(room: room, working: working).sheetFrame().withAppModel() }
    }

    @ViewBuilder private func row(_ ev: RoomEvent) -> some View {
        let body = ev.payload["text"]?.stringValue ?? ev.payload["content"]?.stringValue ?? ev.payload["status"]?.stringValue ?? ""
        switch ev.kind {
        case "message.user":
            HStack {
                Spacer(minLength: 56)
                Text(body).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(Color.vory, in: MessageBubbleShape(side: .trailing))
            }
            .roomBubble(.trailing)
        case _ where ev.kind.hasPrefix("message."):
            let member = ev.payload["member_id"]?.stringValue ?? ev.actor.id
            let profile = room.members.first { $0.memberId == member || $0.handle == member }?.profile ?? member
            HStack(alignment: .bottom, spacing: 10) {
                // A still, like the one-to-one thread's rows: an earlier message's
                // face neither blinks nor spins (the battery rule).
                Image(uiImage: BotAvatarImage.cached(profile: profile, size: 28, scheme: colorScheme)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(room.members.first { $0.memberId == member || $0.handle == member }?.displayName ?? member).font(.caption2).foregroundStyle(.secondary)
                    MarkdownView(text: body)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color(.systemGray5), in: MessageBubbleShape(side: .leading))
                }
                Spacer(minLength: 40)
            }
            .roomBubble(.leading)
        default:
            Text(body.isEmpty ? ev.kind : body).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 2)
        }
    }

    private func thread(working typing: [RoomMember]) -> some View {
        let rows = shown, start = drawnFrom.flatMap { id in rows.firstIndex { $0.id == id } } ?? max(0, rows.count - Self.alwaysDrawn)
        return ScrollViewReader { proxy in
            ScrollView {
                // Only the older rows are lazy, as in a single chat: a lazy stack guesses the height of a row it hasn't drawn, so a slide to the end
                // stops short of it.
                VStack(alignment: .leading, spacing: 10) {
                    if start > 0 {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(rows[..<start]) { row($0) }
                                .id("rows")
                        }
                        .scrollTargetLayout()
                    }
                    if start < rows.count {
                        VStack(alignment: .leading, spacing: 10) { ForEach(rows[start...]) { row($0) } }
                            .scrollTargetLayout()
                    }
                    // Whoever is working: their bot (their bots, side by side) beside one typing
                    // bubble, with their names over it. It fades in on its own; nothing else in
                    // the thread is animated with it (an animation of the whole thread slid the
                    // rows under a message that arrived in the same update).
                    if !typing.isEmpty {
                        GroupTypingRow(members: typing)
                            .transition(ChatRowTransition.fadeIn)
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                    Color.clear.frame(height: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                // The same reading column as a single chat on a wide layout.
                .readingColumn(ChatStyle.readingColumn)
                // With its padding: only a thread that rests at its very end is carried along as the keyboard comes.
                .id("bottom")
            }
            .overlay {
                // A long log takes a while (#1073).
                if shown.isEmpty, !loaded, error == nil { ProgressView().accessibilityIdentifier("group.loading") }
                // Nothing said yet: the bots in the room, the way a new chat shows its bot.
                if shown.isEmpty, loaded, error == nil {
                    VStack(spacing: 12) {
                        HStack(spacing: -14) {
                            ForEach(Array(room.members.enumerated()), id: \.offset) { i, m in
                                // The front bot has its eyes; the ones behind it stay still.
                                BotAvatar(profile: m.profile ?? m.handle ?? "?", size: 56, mood: BotFaceView.Mood(profile: "room-\(room.roomId)-\(i)", still: i != 0))
                                    .zIndex(Double(room.members.count - i))
                            }
                        }
                        Text(room.members.compactMap { $0.displayName ?? $0.handle ?? $0.profile }.formatted(.list(type: .and)))
                            .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                        Text("Say something to the group").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 32)
                    .transition(.opacity)
                }
            }
            // A chat: the tab bar steps aside so the composer sits at the bottom, as in a single chat.
            .hidesTabBar()
            #if os(iOS)
            .background {
                if model.isDuo || StockBars.enabled {
                    DuoTabBarHider(active: (model.isDuo && !wide && !inDetailColumn && !StockBars.staysInChat(isDuo: model.isDuo, split: chatsSplit, wide: wide)) || StockBars.pageHidesTabBar(isDuo: model.isDuo, wide: wide, alsoWide: false))
                }
            }
            #endif
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("Message the group", text: $text, axis: .vertical).lineLimit(1...4).padding(.vertical, 6)
                    Button { Task { await send() } } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)) }.buttonStyle(.glassProminent).disabled(text.isEmpty)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .padding(12)
                .readingColumn(ChatStyle.readingColumn)
                #if os(macOS)
                .textFieldStyle(.plain)
                // Return sends, as in a single chat.
                .onSubmit { Task { await send() } }
                #endif
            }
            // A long message is in view with any part of it.
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { inView = $0 }
            // At the end the thread moves in step with the keyboard, as in a single chat. Not on the Mac, as below.
            .defaultScrollAnchor(DeviceWords.isMac ? nil : atEnd ? .bottom : .top, for: .sizeChanges)
            // Two things happen here without a finger. The keyboard goes, and a thread somebody had scrolled up a little stands at its end again. And the
            // keyboard or a message makes a thread longer than the window: it had no end the anchor could hold. No slide there, the keyboard would take its way.
            .onScrollGeometryChange(for: [Bool].self) { g in
                let low = g.contentSize.height + g.contentInsets.bottom
                return [low + g.contentInsets.top > g.visibleRect.height, low - g.visibleRect.maxY < 24, g.contentSize.height > 40]
            } action: { was, now in
                guard scroll.phase == .idle, !DeviceWords.isMac else { return }
                if now[1], !was[1], !atEnd { atEnd = true; keepPlace() }
                // One that stood whole in the window, as after a turn, is at its end too. A page still without its messages (its padding is 32) opens at its old place.
                if now[0], !was[0], atEnd || (was[2] && !inView.isEmpty) { atEnd = true; proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onScrollPhaseChange { was, now, context in
                let g = context.geometry, stands = (y: g.contentOffset.y, low: g.visibleRect.maxY - g.contentInsets.bottom), left = g.contentSize.height - stands.low
                if was == .idle { scroll.began = stands }
                scroll.phase = now
                // A slide with nothing to move never ends by itself, and would put the thread back under the keyboard later on.
                if now == .animating, left < 1, !DeviceWords.isMac { proxy.scrollTo("bottom", anchor: .bottom) }
                guard now == .idle else { return }
                let moved = (y: stands.y - scroll.began.y, low: stands.low - scroll.began.low)
                atEnd = Self.isAtEnd(atEnd, after: was, moved: moved, left: left)
                if atEnd, left >= 24, was != .animating, !DeviceWords.isMac { slideToEnd(proxy) }
                keepPlace()
            }
            .onChange(of: events.count) { was, _ in
                if drawnFrom == nil { drawnFrom = shown.suffix(Self.alwaysDrawn).first?.id }
                // A page made anew, as by a turn or a fold: back to the old place, unless something new came meanwhile.
                if was == 0, let place = ChatViewMemory.place(in: room, on: model.runtime), place.last == shown.last?.id {
                    atEnd = false
                    return proxy.scrollTo(place.message, anchor: .center)
                }
                // Somebody who reads further up, or whose finger is on the thread, stays there. Not on the Mac: whether its wheel gives phases isn't measured.
                if DeviceWords.isMac || (atEnd && (scroll.phase == .idle || scroll.phase == .animating)) { atEnd = true; slideToEnd(proxy) }
                keepPlace()
            }
        }
        #if os(iOS)
        // The name stands in the pill or in the group's own header, never in Apple's bar.
        .navigationTitle("")
        #else
        .navigationTitle(room.name)
        #endif
        .navigationBarTitleDisplayMode(.inline)
        // For a page made anew: a group has no draft of its own.
        .onChange(of: text) { _, t in ChatViewMemory.setWords(t, for: room, on: model.runtime) }
        .task {
            if text.isEmpty { text = ChatViewMemory.words(for: room, on: model.runtime) }
            await sendFirst()
            takeCameBack()
            await load(); await poll()
        }
    }

    /// The first message, once for all the pages its route gets (#936).
    private func sendFirst() async {
        guard let t = initialText, !t.isEmpty, let rt = model.runtime else { return }
        let room = self.room
        if events.isEmpty { lastSendAt = Date() }
        let sending = first ?? ChatStarts.shared.first(of: RoomRoute(room: room, initialText: t)) {
            guard let why = await Self.post(t, to: room, on: rt) else { return }
            ChatViewMemory.setCameBack(.init(words: t, why: why), for: room, on: rt)
        }
        first = sending
        await sending.value
    }

    /// A first message that didn't go: the group's page that's there takes it once, in front of what's typed by now, and says
    /// why. With none there, the next one does.
    private func takeCameBack() {
        guard !Task.isCancelled, let back = ChatViewMemory.takeCameBack(for: room, on: model.runtime, typed: text) else { return }
        text = back.words
        error = back.why
    }

    private func load() async {
        guard let rt = model.runtime else { return }
        let read = await Self.readOn(from: cursor) {
            try await rt.rpc("groups.log", ["room_id": .string(room.roomId), "since_seq": .number(Double($0)), "limit": 200]).decode()
        }
        // Another gateway came in use meanwhile: its group isn't this one.
        guard model.runtime === rt else { return }
        let all = Self.joined(events, read.events)
        if cursor == 0 || all.count > events.count { (events, activity) = (all, GroupActivity.read(members: room.members, events: all)) }
        cursor = max(cursor, read.cursor)
        if let e = read.error { error = e.localizedDescription } else { loaded = true }
    }

    /// The group's log after `start`, page by page until the gateway has no more (#1073): it answers with the oldest events
    /// first. What came before a failure counts, and an answer that doesn't move on ends it.
    static func readOn(from start: Int, page: (Int) async throws -> GroupsLogResult) async -> (events: [RoomEvent], cursor: Int, error: (any Error)?) {
        var events: [RoomEvent] = [], cursor = start
        while true {
            do {
                let r = try await page(cursor)
                events += r.events
                // Without its numbers an answer ends it, and the next poll goes on after the last event.
                let at = r.cursor ?? r.events.last?.seq ?? cursor, more = r.hasMore == true && at > cursor
                cursor = max(cursor, at)
                if !more { return (events, cursor, nil) }
            } catch { return (events, cursor, error) }
        }
    }

    /// The poll and a send can read at the same time: each event once.
    static func joined(_ held: [RoomEvent], _ new: [RoomEvent]) -> [RoomEvent] { held + new.filter { $0.seq > held.last?.seq ?? 0 } }

    /// Quick while someone is typing or a send is fresh (replies land within seconds), lazy
    /// otherwise.
    private func poll() async {
        while !Task.isCancelled {
            let busy = !typing.isEmpty || Date().timeIntervalSince(lastSendAt) < 30
            try? await Task.sleep(for: .seconds(busy ? 1.2 : 4))
            // Opened from the list while another page's first message was still on its way.
            takeCameBack()
            await load()
        }
    }

    /// Whether somebody still stands at the end once a scroll rests. Only a finger leaves it here, never the page's own slide. Two numbers, the offset and the thread's lower edge, since the keyboard moves one without the other.
    nonisolated static func isAtEnd(_ was: Bool, after phase: ScrollPhase, moved: (y: CGFloat, low: CGFloat), left: CGFloat) -> Bool {
        left < 24 || (was && (phase == .animating || (max(moved.y, moved.low) >= -1 && min(moved.y, moved.low) <= 1)))
    }
    private func slideToEnd(_ proxy: ScrollViewProxy) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
    /// Not while the thread moves. Nothing in view, as on a page that goes away, says nothing.
    private func keepPlace() {
        guard scroll.phase == .idle, let last = shown.last?.id, case let seen = shown.filter({ inView.contains($0.id) }), atEnd || !seen.isEmpty else { return }
        ChatViewMemory.setPlace(atEnd ? nil : .init(message: seen[seen.count / 2].id, last: last), in: room, on: model.runtime)
    }

    private func send() async {
        guard let rt = model.runtime else { return }
        let t = text; text = ""; lastSendAt = Date(); atEnd = true
        if let why = await Self.post(t, to: room, on: rt) { error = why; return }
        // Why the one before didn't go is settled once one has.
        error = nil
        await load()
    }

    /// Why it didn't go, or nil.
    private static func post(_ t: String, to room: Room, on rt: GatewayRuntime) async -> String? {
        // The gateway wants exactly {text, thread_id} in the payload and an identifier-shaped
        // event_id per send (letters, digits, - . _ :); it hashes the id itself.
        let eventID = "evt-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        do {
            _ = try await rt.rpc("groups.send", ["room_id": .string(room.roomId), "event_id": .string(eventID),
                                                 "payload": .object(["text": .string(t), "thread_id": .string(threadID)])])
            return nil
        } catch { return error.localizedDescription }
    }
}


private extension View {
    /// A room bubble's share of the reading column on a wide layout, on its side; the phone's
    /// own width is the limit.
    func roomBubble(_ side: Alignment) -> some View { modifier(RoomBubbleWidth(side: side)) }
}

private struct RoomBubbleWidth: ViewModifier {
    @Environment(\.wideLayout) private var wide
    let side: Alignment
    func body(content: Content) -> some View {
        content.frame(maxWidth: wide ? ChatStyle.readingColumn * 0.72 : .infinity, alignment: side).frame(maxWidth: .infinity, alignment: side)
    }
}
