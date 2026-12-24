import FoundationModels
import SwiftUI
import VoryCore
import WidgetKit

/// Home: a greeting, the month in numbers and blocks, which bots are busy, the chats to pick
/// back up, and what changed since the last visit (summed up on the phone by the on-device
/// model when there is one). The cards, their order and their size come from `HomeLayout`;
/// the numbers from the gateway's analytics endpoint; the sessions from its chat list.
/// Home's "since you were here" mark (`dashboard.lastVisit`): the later of the one kept and this visit's start. A visit
/// in the demo keeps none (#392), not even the key: after leaving the demo, the person's own Home measures from their own
/// last visit, as if the demo had never been opened.
enum HomeVisit {
    /// The mark to keep after a visit, or nil to leave the stored one as it is (and absent if it was).
    static func mark(kept: Double, visitStart: Double, inDemo: Bool) -> Double? { inDemo ? nil : max(kept, visitStart) }
}

/// Home's last numbers and chats, per gateway (#720): drawn from Home's first frame at a cold launch, where it stood
/// empty until the load came, and replaced in place by the load. Small JSON in the standard defaults under its own
/// prefix, apart from the chat lists' cache (`SessionCache`), whose clear and size in Settings cover it as well. Never
/// the demo's or an in-process gateway's (#493), and taken away with its gateway (`AppModel.deleteConnection`).
enum HomeCache {
    static let prefix = "home.cache."

    static func sessionsKey(connection: UUID, profile: String?, allBots: Bool) -> String {
        prefix + "sessions." + connection.uuidString + "." + (profile ?? "-") + (allBots ? ".all" : ".one")
    }
    static func usageKey(connection: UUID, profile: String?, days: Int) -> String {
        prefix + "usage." + connection.uuidString + "." + (profile ?? "-") + "." + String(days)
    }

    /// Whether a gateway's Home is kept: never the demo's, never one that runs in-process (`GatewayRuntime.isEphemeral`).
    static func keeps(connection: UUID, ephemeral: Bool) -> Bool { !ephemeral && connection != GatewayConnection.demoID }

    static func sessions(connection: UUID, profile: String?, allBots: Bool, ephemeral: Bool, in d: UserDefaults = .standard) -> [StoredSession]? {
        guard keeps(connection: connection, ephemeral: ephemeral),
              let data = d.data(forKey: sessionsKey(connection: connection, profile: profile, allBots: allBots)) else { return nil }
        return try? JSONDecoder().decode([StoredSession].self, from: data)
    }

    static func usage(connection: UUID, profile: String?, days: Int, ephemeral: Bool, in d: UserDefaults = .standard) -> UsageAnalytics? {
        guard keeps(connection: connection, ephemeral: ephemeral),
              let data = d.data(forKey: usageKey(connection: connection, profile: profile, days: days)) else { return nil }
        return try? JSONDecoder().decode(UsageAnalytics.self, from: data)
    }

    static func save(sessions: [StoredSession], connection: UUID, profile: String?, allBots: Bool, ephemeral: Bool, in d: UserDefaults = .standard) {
        guard keeps(connection: connection, ephemeral: ephemeral), let data = try? JSONEncoder().encode(sessions) else { return }
        d.set(data, forKey: sessionsKey(connection: connection, profile: profile, allBots: allBots))
    }

    static func save(usage: UsageAnalytics, connection: UUID, profile: String?, days: Int, ephemeral: Bool, in d: UserDefaults = .standard) {
        guard keeps(connection: connection, ephemeral: ephemeral), let data = try? JSONEncoder().encode(usage) else { return }
        d.set(data, forKey: usageKey(connection: connection, profile: profile, days: days))
    }

    /// Everything kept for one gateway, when it is removed.
    static func forget(connection: UUID, in d: UserDefaults = .standard) {
        let id = connection.uuidString
        for k in d.dictionaryRepresentation().keys where k.hasPrefix(prefix) && k.contains(id) { d.removeObject(forKey: k) }
    }
}

/// What Home's desk answers in place, and in what order (Duo stage 4, `DeskSplit`).
enum DeskCards {
    /// An approval, with its choices. A question or a value prompt needs typing, and the keyboard would cover the half,
    /// so it opens the chat instead.
    static func answersInPlace(_ card: PendingCard) -> Bool { card.approval != nil }
    /// The chats waiting on the person, as Home's chat list orders them (the latest first), then any it doesn't list.
    static func waiting(ids: Set<String>, order: [String]) -> [String] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.sorted { (place[$0] ?? .max, $0) < (place[$1] ?? .max, $1) }
    }
    /// The word on a waiting chat's line: none when its card is answered here, "Answer in the chat" for one that needs
    /// typing, "Needs you" for a chat whose card isn't loaded.
    static func note(for card: PendingCard?) -> String? {
        guard let card else { return "Needs you" }
        return answersInPlace(card) ? nil : "Answer in the chat"
    }
}

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("user.name") private var userName = ""
    @AppStorage("dashboard.range") private var rangeDays = 30
    @AppStorage("dashboard.lastVisit") private var lastVisit: Double = 0
    @AppStorage("dashboard.greeting") private var cachedGreeting = ""
    @AppStorage("dashboard.greetingKey") private var cachedGreetingKey = ""
    @AppStorage(ChatSummarizer.titlesKey) private var aiOn = ChatSummarizer.titlesOn
    @AppStorage(HomeLayout.storageKey) private var layoutRaw = ""
    @State private var usage: UsageAnalytics?
    @AppStorage(HomeLayout.allBotsKey) private var homeAllBots = false
    @State private var sessions: [StoredSession] = []
    @State private var error: String?
    @State private var loading = false
    @State private var sinceSummary: String?
    @State private var summarizing = false
    @State private var visitStart: Double = 0
    /// The page's own liveness (the phone's tab in front; on the Mac the page on show in a window
    /// in front): its loads wait while it is hidden.
    @Environment(\.botsLive) private var pageLive
    /// The Mac keeps the page mounted behind the others: a visit starts and ends with it on show.
    @Environment(\.macPageShown) private var pageShown
    @State private var visits = 0
    @State private var loadedKey = ""
    /// The range changed: its load's numbers count over and the card's height glides (#377).
    @State private var rangeMoved = false
    /// The range moves under the title at the accessibility sizes.
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A window that can fold: the tiles go two to a row, either side of the fold (`HomeTiles`).
    @Environment(\.reservedRegions) private var regions
    /// The tiles' span in the window, the width the card offers them (`OfferedWidth`), for the fold's place in it.
    @State private var tilesFrame = CGRect.zero
    /// The tiles' columns as `HomeTiles` lays them out here, for `TileGrid`'s change in one frame (#720).
    private var tilesKey: String {
        let fold = homeRegions.upFold ?? homeRegions.verticalFold
        return "\(HomeTiles.columns(regions: homeRegions)) \(fold.map { "\($0.minX) \($0.width)" } ?? "none") \(tilesFrame.minX) \(tilesFrame.width)"
    }
    /// The page in the window (under our top bar's row, to the window's safe bottom), for the desk's halves.
    @State private var pageFrame = CGRect.zero
    #if os(iOS)
    @Environment(\.windowGeometry) private var windowGeometry
    /// The tab bar's height under Home, when it is there and runs along the bottom. The page's scroll runs on under the
    /// bar (its content margin keeps the last card clear), so `pageFrame` reaches the window's safe bottom; the desk's
    /// bottom half ends at the bar's top, as the chat's dock does.
    private var barReserve: CGFloat { !StockBars.enabled && model.tabBarReserved && !model.tabBarVertical ? VoryTabBar.reservedHeight(in: windowGeometry) : 0 }
    /// The window's shape, for the fold Home keeps from one launch to the next (`HomeLaunchFold`).
    private var shape: String {
        DuoPoseRules.shapeKey(size: windowGeometry.bounds.size, safeTop: windowGeometry.safeArea.top, safeTrailing: windowGeometry.safeArea.trailing)
    }
    /// The regions Home's tiles lay out in: the live ones, or through a launch's first second the fold last seen for this
    /// window's shape (`HomeLaunchFold`, #720). The desk reads the live fold across, as before.
    private var homeRegions: ReservedRegions { HomeLaunchFold.regions(live: regions, kept: HomeLaunchFold.kept(for: shape)) }
    private func noteFold() { HomeLaunchFold.note(regions, shape: shape, size: windowGeometry.bounds.size) }
    #else
    private var barReserve: CGFloat { 0 }
    private var homeRegions: ReservedRegions { regions }
    #endif
    /// The page the desk is laid in: `pageFrame` less our tab bar's reserve at its foot.
    private var deskPage: CGRect { CGRect(x: pageFrame.minX, y: pageFrame.minY, width: pageFrame.width, height: max(0, pageFrame.height - barReserve)) }
    /// Home as a desk, the window folded across like a laptop (`DeskSplit`); nil for Home as everywhere else.
    private var desk: (top: CGFloat, gap: CGFloat, bottom: CGFloat)? {
        DeskSplit.halves(page: deskPage, fold: deskFold, accessibilityText: typeSize.isAccessibilitySize, editing: editingHome)
    }
    /// The fold the desk lays out against: the window's, taken a main-actor turn after the system reports it (see the
    /// onChange that sets it).
    @State private var deskFold: CGRect?
    /// The idle bots' faces on the desk: 44 pt (from build 39's stills), 36 at the two largest text sizes short of
    /// the accessibility ones, so the row keeps clear of Who's working's rows and the fold. Hit areas stay at least 44.
    private var idleFace: CGFloat { typeSize >= .xxLarge ? 36 : 44 }
    /// Home in two columns on a wide page held wider than tall (#541, `HomeColumns`), `page` in window space; nil for one
    /// column, as everywhere else, and always on the desk. Read off the page as it is laid out (the body's geometry
    /// reader), not off a frame measured afterwards, so a launch on its side draws two columns from its first frame:
    /// the page's shape stands for the window's, which isn't read until after. The fold is the one Home lays out in
    /// (`homeRegions`): through a launch's first second the one kept for this shape, so the columns' widths don't move
    /// when the live fold comes (#720). iOS only: the Mac keeps its one column.
    private func columns(page: CGRect) -> (leading: CGFloat, gap: CGFloat, trailing: CGFloat)? {
        #if os(iOS)
        guard desk == nil else { return nil }
        return HomeColumns.split(content: page.insetBy(dx: 16, dy: 0), window: page.size,
                                 fold: homeRegions.upFold ?? homeRegions.verticalFold, wide: wideLayout,
                                 accessibilityText: typeSize.isAccessibilitySize, editing: editingHome)
        #else
        nil
        #endif
    }
    @Environment(\.wideLayout) private var wideLayout
    @Environment(\.scenePhase) private var scenePhase
    /// The page `columns(page:)` reads, as last laid out outside the background, held while the scene is there
    /// (`WindowGeometry.held`), as `wide` and the reserved regions are: the background's snapshot pass lays the window out
    /// at another size (466 x 678 on the open Duo on its side), and read live there Home went to one column and back on
    /// every trip, its cards built anew each way.
    @State private var shownPage: CGRect?
    /// The gateway the last finished load ran against (see `shouldLoad`).
    @State private var loadedConnection: UUID?

    private var runtime: GatewayRuntime? { model.runtime }
    /// This visit kept as "since you were here" (`HomeVisit`): never one of the demo's.
    private func markVisit() { if let mark = HomeVisit.mark(kept: lastVisit, visitStart: visitStart, inDemo: model.isInDemo) { lastVisit = mark } }
    private var layout: HomeLayout { HomeLayout.parse(layoutRaw) }
    private func update(_ change: (inout HomeLayout) -> Void) { var l = layout; change(&l); layoutRaw = l.encoded }
    /// On iPhone Duo, ignore transient global-frame shifts while a pushed page covers Home so the
    /// horizontal push slide does not mutate `@State` geometry and invalidate Home mid-transition.
    private var updatesDuoRootGeometry: Bool {
        !model.isDuo || DuoState.shared.isAtRoot(tab: .dashboard)
    }

    var body: some View {
        let desk = desk
        // One tree in every pose: half open like a laptop the desk's top half stands over the scroll, which keeps its
        // place, its position and its numbers, so a posture change loads nothing (Duo stage 4).
        VStack(spacing: 0) {
            if let desk {
                // The fold's band as padding, no view of its own: a hidden Color.clear there still stood in the
                // accessibility audit as an element with no description, the fold's frame exactly.
                deskTop.frame(height: desk.top, alignment: .top).padding(.bottom, desk.gap)
            }
            // Home's columns are read off the page in the same layout pass that draws it (`columns(page:)`), so it
            // never draws one column first; the page holds while the scene is in the background (`shownPage`).
            GeometryReader { proxy in
                let page = proxy.frame(in: .global)
                let columns = self.columns(page: WindowGeometry.held(live: page, holding: scenePhase == .background, last: shownPage))
                ScrollView {
                    if let columns {
                        twoColumns(columns)
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            // On the desk the greeting stands in its top half, and what needs you opens the bottom one.
                            if desk == nil { header() }
                            // Home opens first on a restored device: the sign-in it still owes is asked for here too.
                            if let waiting = model.needsSignIn { GatewaySignInBanner(connection: waiting) }
                            if let runtime, desk != nil { deskNeedsYou(runtime) }
                            else if let runtime, !runtime.needsAttention.isEmpty { needsYou(runtime) }
                            // On the desk the bots stand in its top half, as who's working.
                            ForEach(desk == nil ? layout.items : layout.items.filter { $0.card != .bots }) { item in homeCard(item) }
                            errorLine
                            HStack(spacing: 10) { editHomeButton; homeSettingsButton }
                                .padding(.top, 4)
                            if editingHome {
                                Text("Press, hold and drag a card onto another to put it there.").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
                        .animation(.snappy, value: layoutRaw)
                        // A reading width in the middle of a wide window, not cards the width of the screen.
                        .readingColumn(640)
                    }
                }
                .scrollPosition($scrollPosition)
                .reloadable(ownWheel: !(model.isDuo && !wideLayout)) { await Task { await load(); await summarizeSince(force: true) }.value }
                .onChange(of: page, initial: true) { _, p in if scenePhase != .background, updatesDuoRootGeometry { shownPage = p } }
                .onChange(of: scenePhase) { _, phase in if phase != .background, updatesDuoRootGeometry { shownPage = page } }
            }
        }
        .modifier(DuoRootLiveScope(tab: .dashboard))
        // The desk comes and goes in one frame. The system changes the posture inside an animation, and with it the
        // scroll's frame glided from the fold up to the page's top going flat, the greeting passing mid-screen (seen on
        // build 39; the recording put the slide at 0.2 s).
        .transaction(value: desk != nil) { $0.animation = nil }
        // The system reports a posture change inside its own UIKit animation, and a layout change made in that pass
        // glided with it (the scroll view's frame is a UIKit view's, out of SwiftUI's transactions' reach). Taken on
        // the next turn, the desk comes and goes outside it, in one frame. At once when Home appears, so a launch
        // already half open shows the desk from its first frame.
        .onAppear { deskFold = regions.horizontalFold }
        .onChange(of: regions.horizontalFold) { _, fold in Task { @MainActor in deskFold = fold } }
        #if os(iOS)
        // Each read of the regions, kept for the next launch's first second (`HomeLaunchFold`).
        .onChange(of: regions, initial: true) { _, _ in noteFold() }
        .onChange(of: shape) { _, _ in noteFold() }
        #endif
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if updatesDuoRootGeometry { pageFrame = $0 } }
        #if DEBUG && os(iOS)
        .overlay(alignment: .topTrailing) {
            if Self.columnsProbe {
                Text(columnsReadout).font(.system(size: 1)).opacity(0.01).frame(width: 1, height: 1)
                    .accessibilityIdentifier("home.columns").accessibilityLabel(columnsReadout)
            }
        }
        #endif
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if Self.deskProbe {
                Text(deskReadout).font(.system(size: 1)).opacity(0.01).frame(width: 1, height: 1)
                    .accessibilityIdentifier("desk.frames").accessibilityLabel(deskReadout)
            }
        }
        #endif
        // A tap on the Home tab while it is in front brings the page back to its top, as the
        // other tabs' lists do (a tester asked for it).
        .onChange(of: model.tabReselected[.dashboard]) { _, _ in withAnimation(.snappy) { scrollPosition.scrollTo(edge: .top) } }
        .untitledPage()
        .alert(tileNote?.title ?? "", isPresented: Binding(get: { tileNote != nil }, set: { if !$0 { tileNote = nil } })) {
            Button("OK") { tileNote = nil }
        } message: { Text(tileNote?.text ?? "") }
        // See `shouldLoad`. The rows and numbers are replaced in place, so a return shows no reload.
        .task(id: "\(runtime?.connection.id.uuidString ?? "")|\(runtime?.selectedProfile ?? "")|\(rangeDays)|\(homeAllBots)|\(visits)|\(pageLive)") {
            let connection = runtime?.connection.id
            let key = "\(connection?.uuidString ?? "")|\(runtime?.selectedProfile ?? "")|\(rangeDays)|\(homeAllBots)|\(visits)"
            guard Self.shouldLoad(pageLive: pageLive, connection: connection, loadedConnection: loadedConnection, key: key, loadedKey: loadedKey) else { return }
            let gotList = await load()
            // Counted only when it ran to the end against a gateway and got the chat list: a load
            // with none (Home mounted before activation), one cut short by a hide, or one the
            // gateway did not answer (the launch load before the route is up) loads again.
            if Self.counts(cancelled: Task.isCancelled, hasGateway: runtime != nil, gotList: gotList) { loadedKey = key; loadedConnection = connection }
        }
        // The last numbers and chats from Home's first frame, as soon as a gateway is there (`showKept`, #720).
        .onChange(of: "\(runtime?.connection.id.uuidString ?? "")|\(runtime?.selectedProfile ?? "")|\(rangeDays)|\(homeAllBots)", initial: true) { _, _ in showKept() }
        .onAppear { visitStart = Date().timeIntervalSince1970 }
        .onDisappear { markVisit(); editingHome = false }
        .onChange(of: pageShown) { _, shown in
            if shown { visitStart = Date().timeIntervalSince1970; visits += 1 } else { markVisit(); editingHome = false }
        }
        .navigationDestination(for: ChatRoute.self) { route in ConversationView(route: route).leaves(withBot: route.profile).pushedPage() }
        .onChange(of: rangeDays) { _, _ in rangeMoved = true }
    }

    /// Whether Home loads now. Hidden (the phone's other tab in front, or another Mac page), it loads
    /// only for a gateway it has not loaded from yet: at launch, where Home mounts behind the tab in
    /// front before the gateway is up and its load also refreshes the Overview widget, and after a
    /// switch of gateway. Other changes made while it is hidden (another bot, the range) wait for its
    /// return, as does each new Mac visit (`key` counts them). Live, it loads whenever the key moved.
    static func counts(cancelled: Bool, hasGateway: Bool, gotList: Bool) -> Bool { !cancelled && hasGateway && gotList }

    static func shouldLoad(pageLive: Bool, connection: UUID?, loadedConnection: UUID?, key: String, loadedKey: String) -> Bool {
        guard key != loadedKey else { return false }
        if pageLive { return true }
        return connection != nil && connection != loadedConnection
    }

    @State private var editingHome = false
    @State private var scrollPosition = ScrollPosition()

    @ViewBuilder private func cardMenu(_ item: HomeLayout.Item) -> some View {
                            Section("Size") {
                                Button { update { $0.set(item.card, size: .compact) } } label: { Label(item.card.sizeWords.compact, systemImage: item.size == .compact ? "checkmark" : "rectangle.compress.vertical") }
                                Button { update { $0.set(item.card, size: .full) } } label: { Label(item.card.sizeWords.full, systemImage: item.size == .full ? "checkmark" : "rectangle.expand.vertical") }
                            }
                            if item.card == .pickUp || item.card == .since {
                                Section("Chats from") {
                                    Button { homeAllBots = false } label: { Label("This bot", systemImage: homeAllBots ? "person" : "checkmark") }
                                    Button { homeAllBots = true } label: { Label("All bots", systemImage: homeAllBots ? "checkmark" : "person.2") }
                                }
                            }
                            Button(role: .destructive) { withAnimation(.snappy) { update { $0.remove(item.card) } } } label: { Label("Hide from Home", systemImage: "eye.slash") }
    }

    /// A card as Home lays it, with its menu.
    private func homeCard(_ item: HomeLayout.Item) -> some View {
        editableCard(item)
            // While Home is being edited the press is a drag, so the menu stands
            // aside; otherwise a long press races the drag and the menu won.
            .contextMenu(menuItems: { if !editingHome { cardMenu(item) } })
    }

    @ViewBuilder private var errorLine: some View {
        if let error, model.needsSignIn == nil { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 4) }
    }

    // Edit: the cards can be dragged onto one another until Done; Settings has the
    // sizes, the hidden cards, the name and the opening tab.
    private var editHomeButton: some View {
        Button { withAnimation(.snappy) { editingHome.toggle() } } label: {
            Label(editingHome ? "Done" : "Edit Home", systemImage: editingHome ? "checkmark" : "arrow.up.arrow.down").font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
        }
        .buttonStyle(.bordered).tint(editingHome ? Color.vory : .secondary)
    }

    private var homeSettingsButton: some View {
        NavigationLink { HomeSettingsView().pushedPage() } label: {
            Label("Settings", systemImage: "slider.horizontal.3").font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
        }
        .buttonStyle(.bordered).tint(.secondary)
    }

    // MARK: Two columns (#541)

    /// The cards on the left (you: the chats); the rest stand on the right (your bots: the Overview and Bots).
    private static let leftCards: Set<HomeCard> = [.pickUp, .since]

    /// The sign-in Home still owes, and the chats waiting on the person.
    @ViewBuilder private var attention: some View {
        if let waiting = model.needsSignIn { GatewaySignInBanner(connection: waiting) }
        if let runtime, !runtime.needsAttention.isEmpty { needsYou(runtime) }
    }

    /// Home in two columns (`HomeColumns`, #541, layout A), the cards as they are in one: you on the left (the
    /// greeting, what needs you, then Pick up and Since), your bots on the right (the Overview, then Bots), each side in
    /// the Settings order; a card never changes side. Edit Home under the left column and Settings under the right, the
    /// fold the gap between them on the Duo. Each column is read whole by VoiceOver, the left first.
    private func twoColumns(_ c: (leading: CGFloat, gap: CGFloat, trailing: CGFloat)) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: c.gap) {
                VStack(alignment: .leading, spacing: 16) {
                    header()
                    attention
                    ForEach(layout.items.filter { Self.leftCards.contains($0.card) }) { item in homeCard(item) }
                    errorLine
                }
                .frame(width: c.leading, alignment: .topLeading)
                .environment(\.homeColumnWidth, c.leading)
                .accessibilityElement(children: .contain).accessibilitySortPriority(1)
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(layout.items.filter { !Self.leftCards.contains($0.card) }) { item in homeCard(item) }
                }
                .frame(width: c.trailing, alignment: .topLeading)
                .environment(\.homeColumnWidth, c.trailing)
                .accessibilityElement(children: .contain)
            }
            HStack(alignment: .top, spacing: c.gap) {
                editHomeButton.frame(width: c.leading)
                homeSettingsButton.frame(width: c.trailing)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        .animation(.snappy, value: layoutRaw)
        .frame(maxWidth: .infinity)
        #if DEBUG
        .onAppear { probeColumnsBuilt += 1 }
        #endif
    }

    /// The card, and while Home is being edited, a drag source and a drop target with a dashed
    /// edge to say so.
    @ViewBuilder private func editableCard(_ item: HomeLayout.Item) -> some View {
        if editingHome {
            card(item)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.vory.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                .draggable(item.card.rawValue) {
                    Label(item.card.title, systemImage: item.card.symbol).font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                }
                .dropDestination(for: String.self) { dropped, _ in
                    guard let raw = dropped.first, let moved = HomeCard(rawValue: raw), moved != item.card else { return false }
                    withAnimation(.snappy) {
                        update { l in
                            guard let from = l.items.firstIndex(where: { $0.card == moved }), let to = l.items.firstIndex(where: { $0.card == item.card }) else { return }
                            l.items.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
                        }
                    }
                    return true
                }
        } else {
            card(item).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func card(_ item: HomeLayout.Item) -> some View {
        switch item.card {
        case .overview: overviewCard(full: item.size == .full)
        case .bots: botsCard(full: item.size == .full)
        case .pickUp: pickUpCard(full: item.size == .full)
        case .since: sinceCard(full: item.size == .full)
        }
    }

    private func cardBackground<V: View>(_ v: V) -> some View {
        #if os(macOS)
        // The window is already white; the card is a faint fill with a hairline edge.
        v.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        #else
        v.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        #endif
    }

    // MARK: Greeting

    private var dayPart: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "morning"
        case 12..<17: return "afternoon"
        case 17..<22: return "evening"
        default: return "night"
        }
    }

    private var plainGreeting: String {
        let who = userName.trimmingCharacters(in: .whitespaces)
        let name = who.isEmpty ? "" : ", \(who)"
        switch dayPart {
        case "morning": return "Good morning\(name)"
        case "afternoon": return "Good afternoon\(name)"
        case "evening": return "Good evening\(name)"
        default: return who.isEmpty ? "Still up?" : "Still up, \(who)?"
        }
    }

    private var greeting: String {
        let key = "\(dayPart)|\(userName)|\(Calendar.current.component(.day, from: Date()))"
        return cachedGreetingKey == key && !cachedGreeting.isEmpty ? cachedGreeting : plainGreeting
    }

    /// The greeting and the date; on one line on the desk, where the top half is short.
    private func header(oneLine: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                BotFaceView(spec: AboutView.voryBot, size: 34, active: BotAmbient.shared.decorativeActive)
                Text(greeting).font(.title.weight(.bold)).lineLimit(oneLine ? 1 : 2).minimumScaleFactor(0.8)
            }
            Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day()).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
        // The page's heading for the UI tests that hold it clear of the top bar's capsules (#516).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.heading")
        .task(id: "\(dayPart)|\(userName)") { await freshenGreeting() }
    }

    /// A one-line greeting from the on-device model, once per part of the day; the plain one otherwise.
    private func freshenGreeting() async {
        let key = "\(dayPart)|\(userName)|\(Calendar.current.component(.day, from: Date()))"
        guard cachedGreetingKey != key, aiOn, ChatSummarizer.isAvailable else { return }
        let who = userName.trimmingCharacters(in: .whitespaces)
        do {
            let ai = LanguageModelSession(instructions: "You write one short, warm greeting for the home screen of an app. At most eight words. No emoji, no exclamation marks, no quotes. Use the person's name if given.")
            let line = try await ai.respond(to: "It is \(dayPart). \(who.isEmpty ? "No name is known." : "The person's name is \(who).") Write the greeting.").content
                .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'."))
            if (3...60).contains(line.count), !line.contains("\n") { cachedGreeting = line; cachedGreetingKey = key }
        } catch {}
    }

    // MARK: Needs you

    private func needsYou(_ rt: GatewayRuntime) -> some View {
        let n = rt.needsAttention.count
        return Button { model.selectedTab = .chats } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.red)
                Text(n == 1 ? "One chat needs you" : "\(n) chats need you").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: The desk (Duo stage 4)

    /// The desk's top half: the greeting, then who's working (the bots working or waiting first, as the Bots card's list
    /// shows them, more than fit scrolling in the panel; then the idle ones' faces).
    private var deskTop: some View {
        VStack(alignment: .leading, spacing: 16) {
            header(oneLine: true)
            cardBackground(VStack(alignment: .leading, spacing: 10) {
                Text("Who's working").font(.headline)
                if let rt = runtime, !rt.profiles.isEmpty {
                    let busy = rt.profiles.filter { let s = botStatus(rt, $0); return s.working != nil || s.waiting }
                    let idle = rt.profiles.filter { let s = botStatus(rt, $0); return s.working == nil && !s.waiting }
                    if busy.isEmpty {
                        Text("No one's working right now.").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        // The rows take what the half leaves them and scroll in it: without a floor of 0 the list stood
                        // at its whole height and the panel ran onto the fold with two bots working (the Duo, 2026-10-27).
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) { ForEach(busy) { p in botRow(rt, p) } }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                        .layoutPriority(-1)
                    }
                    if !idle.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(idle) { p in
                                    Button { showChats(of: p.name, on: rt) } label: {
                                        BotAvatar(profile: p.name, size: idleFace).frame(width: idleFace + 8, height: idleFace + 8).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(p.label): idle")
                                }
                            }
                        }
                    }
                } else {
                    Text("Connect a gateway to see your bots.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top))
            #if DEBUG
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probePanel = $0 }
            #endif
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
        .readingColumn(640)
    }

    /// What needs you, at the head of the desk's bottom half: each waiting chat's first card, an approval answered here
    /// with its choices at the large size, a question or a value prompt with the way into its chat (`DeskCards`), and a
    /// chat whose card isn't loaded with its line alone. One quiet line when nothing waits.
    private func deskNeedsYou(_ rt: GatewayRuntime) -> some View {
        let ids = DeskCards.waiting(ids: rt.needsAttention.union(rt.chats.filter(\.needsAttention).map(\.storedID)), order: sessions.map(\.id))
        return Group {
            if ids.isEmpty {
                Text("Nothing needs you").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(ids, id: \.self) { id in
                        let chat = rt.chatForStored(id)
                        let stored = sessions.first { $0.id == id }
                        let card = chat?.firstCard
                        VStack(alignment: .leading, spacing: 8) {
                            deskChatLine(id: id, title: chat?.title ?? stored?.displayTitle ?? "A chat",
                                         profile: chat?.profileName ?? stored?.profile ?? rt.selectedProfile ?? "default", note: DeskCards.note(for: card))
                            if let chat, let card, DeskCards.answersInPlace(card) {
                                PendingCardView(chat: chat, card: card).controlSize(.large)
                            }
                        }
                    }
                }
            }
        }
        #if DEBUG
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probeCards = $0 }
        #endif
    }

    /// A waiting chat's line on the desk: its bot's face, its title, and what it wants when that isn't answered here. A
    /// tap opens the chat, as Pick up's rows do.
    @ViewBuilder private func deskChatLine(id: String, title: String, profile: String, note: String?) -> some View {
        let line = HStack(spacing: 8) {
            BotAvatar(profile: profile, size: 24, mood: BotFaceView.Mood(session: id, state: .awaitingApproval))
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 8)
            if let note { Text(note).font(.caption.weight(.medium)).foregroundStyle(.red) }
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        if MorphTopBar.active(model) {
            Button { model.openStoredChat(id: id, profile: profile, title: title, returningTo: .dashboard) } label: { line }.buttonStyle(.plain)
        } else {
            NavigationLink(value: ChatRoute(storedID: id, title: title, profile: profile)) { line }.buttonStyle(.plain)
        }
    }

    #if DEBUG
    /// DEBUG `-vory-desk-frames`: the page, the desk's panel and what needs you (window space), the fold, the split and
    /// how many loads have run (a posture change must add none), read by the hinge legs as `desk.frames`' label. Checked
    /// absent from Release.
    private static let deskProbe = ProcessInfo.processInfo.arguments.contains("-vory-desk-frames")
    #if os(iOS)
    /// DEBUG `-vory-columns-frames` (#541): Home's columns (leading, gap, trailing, or none), the fold up the window
    /// (active or not), the page, the window, and how many times the two columns have been built (a trip to the
    /// background and back must not build them again), as `home.columns`' label, for HomeColumnsUITests. Checked absent
    /// from Release.
    private static let columnsProbe = ProcessInfo.processInfo.arguments.contains("-vory-columns-frames")
    private var columnsReadout: String {
        func r(_ f: CGRect) -> String { String(format: "%.1f %.1f %.1f %.1f", f.minX, f.minY, f.width, f.height) }
        let c = columns(page: pageFrame).map { String(format: "%.1f %.1f %.1f", $0.leading, $0.gap, $0.trailing) } ?? "none"
        return "columns \(c);upfold \((homeRegions.upFold ?? homeRegions.verticalFold).map(r) ?? "none");page \(r(pageFrame));window \(String(format: "%.0f %.0f", windowGeometry.bounds.width, windowGeometry.bounds.height));built \(probeColumnsBuilt)"
    }
    #endif
    @State private var probePanel: CGRect = .zero
    @State private var probeCards: CGRect = .zero
    @State private var probeLoads = 0
    @State private var probeColumnsBuilt = 0
    private var deskReadout: String {
        func r(_ f: CGRect) -> String { String(format: "%.1f %.1f %.1f %.1f", f.minX, f.minY, f.width, f.height) }
        return "page \(r(deskPage));panel \(r(probePanel));cards \(r(probeCards));fold \(regions.horizontalFold.map(r) ?? "none");split \(desk == nil ? "no" : "yes");loads \(probeLoads)"
    }
    #endif

    // MARK: Overview

    private var periodSessions: [StoredSession] {
        let cutoff = Date().timeIntervalSince1970 - Double(rangeDays) * 86400
        return sessions.filter { ($0.startedAt ?? $0.lastActive ?? 0) >= cutoff }
    }

    private func overviewCard(full: Bool) -> some View {
        cardBackground(VStack(alignment: .leading, spacing: 12) {
            // The range beside the title where it fits at its own size; on a row of its own under
            // it at the accessibility sizes, or wherever it does not fit.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { Text("Overview").font(.headline); rangePicker }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { Text("Overview").font(.headline); Spacer(); rangePicker.fixedSize() }
                    VStack(alignment: .leading, spacing: 10) { Text("Overview").font(.headline); rangePicker }
                }
            }
            let t = usage?.totals
            let tokens = (t?.totalInput ?? 0) + (t?.totalOutput ?? 0) + (t?.totalCacheRead ?? 0)
            let messages = periodSessions.reduce(0) { $0 + ($1.messageCount ?? 0) }
            let activeDays = Set((usage?.daily ?? []).filter { ($0.sessions ?? 0) > 0 }.map(\.day)).count
            // Three to a row on a phone, an iPad and the Mac: six tiles fill two rows that way,
            // where four left a short second row on the Mac. Two to a row on a window that can
            // fold, so a fold up the middle falls between the tiles (`HomeTiles`, Duo stage 2).
            // The span the fold's place is read against is the width the card offers the tiles, whatever their columns
            // add up to (`OfferedWidth`). In one of Home's two columns (#541) no fold crosses the grid (`TileGrid`).
            OfferedWidth {
                TileGrid(others: HomeTiles.items(regions: homeRegions, frame: tilesFrame, spacing: 8), othersKey: tilesKey) {
                    tile("Sessions", t.map { Format.count($0.totalSessions ?? 0) } ?? Format.count(periodSessions.count))
                    tile("Messages", Format.count(messages))
                    tile("Tokens", tokens > 0 ? Format.tokens(tokens) : "–")
                    tile("Active days", "\(activeDays > 0 ? activeDays : Set(periodSessions.compactMap { $0.startedAt.map { Calendar.current.startOfDay(for: Date(timeIntervalSince1970: $0)) } }).count)")
                    tile("Peak hour", peakHour ?? "–")
                    tile("Top model", favoriteModel ?? "–")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            // Its span across the window only: Home scrolls, and its height and place down the page are no business
            // of the columns (a full frame changed on every frame of a scroll and re-ran the whole page).
            .onGeometryChange(for: CGRect.self) { g in
                let f = g.frame(in: .global); return CGRect(x: f.minX, y: 0, width: f.width, height: 0)
            } action: { if updatesDuoRootGeometry { tilesFrame = $0 } }
            #endif
            if full {
                ActivityGrid(daily: usage?.daily ?? [], sessions: sessions, weeks: 13)
                    .contentShape(.rect)
                    .onTapGesture { tileNote = ("Activity", "One block per day for the last thirteen weeks, a column per week with Monday at the top. The more chats started that day, the brighter the block.") }
                if let cost = t?.totalEstimatedCost, cost > 0.005 {
                    Text("About \(cost, format: .currency(code: "USD").precision(.fractionLength(2))) estimated for the period, as the gateway counts it.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if usage == nil, !loading {
                    Text("Token counts need a gateway with the analytics API; sessions and messages come from the chat list.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        })
    }

    /// The system's segmented control (#377, call #35): its glass thumb slides to the range, and
    /// a finger can drag it along. Ours snapped: its lens jumped from one option to the next. The
    /// short labels are spoken in full. The numbers that hang on the range alone move with it.
    /// "Range" names the group for VoiceOver; the Mac drew it beside the segments as well.
    private var rangePicker: some View {
        Picker("Range", selection: $rangeDays.animation(.snappy(duration: 0.3))) {
            Text("7d").accessibilityLabel("7 days").tag(7)
            Text("30d").accessibilityLabel("30 days").tag(30)
            Text("90d").accessibilityLabel("90 days").tag(90)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    /// What each tile counts, for a tap on it.
    private static let tileNotes: [String: String] = [
        "Sessions": "Chats started in the period, as the gateway's analytics count them. On a gateway without the analytics API it is the chats in the list instead.",
        "Messages": "Messages sent and received across the chats of the period.",
        "Tokens": "Input, output and cached tokens the models used in the period, added up.",
        "Active days": "Days in the period with at least one chat started.",
        "Peak hour": "The hour of the day your chats most often start.",
        "Top model": "The model used by the most chats in the period.",
    ]
    @State private var tileNote: (title: String, text: String)?

    private func tile(_ title: String, _ value: String) -> some View {
        // A number sits on one line; a name (the model) may take two, in a smaller face.
        let isText = value.rangeOfCharacter(from: .letters) != nil && value.count > 6
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(isText ? .subheadline.weight(.semibold) : .title3.weight(.semibold).monospacedDigit())
                .lineLimit(isText ? 2 : 1).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true)
                // A change of range counts the number over (#377).
                .contentTransition(.numericText())
        }
        .frame(minHeight: 58, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .contentShape(.rect)
        .onTapGesture { if let t = Self.tileNotes[title] { tileNote = (title, t) } }
        .accessibilityHint("Tap for what this counts")
        #if os(macOS)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        #else
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        #endif
    }

    private var peakHour: String? {
        let hours = periodSessions.compactMap { $0.startedAt.map { Calendar.current.component(.hour, from: Date(timeIntervalSince1970: $0)) } }
        guard !hours.isEmpty else { return nil }
        let counts = Dictionary(grouping: hours) { $0 }.mapValues(\.count)
        guard let best = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        var c = DateComponents(); c.hour = best
        return Calendar.current.date(from: c).map { $0.formatted(.dateTime.hour()) }
    }

    private var favoriteModel: String? {
        if let m = usage?.byModel?.max(by: { ($0.inputTokens ?? 0) + ($0.outputTokens ?? 0) < ($1.inputTokens ?? 0) + ($1.outputTokens ?? 0) })?.model, !m.isEmpty {
            return m.split(separator: "/").last.map(String.init)
        }
        let models = periodSessions.compactMap(\.model).filter { !$0.isEmpty }
        guard !models.isEmpty else { return nil }
        let counts = Dictionary(grouping: models) { $0 }.mapValues(\.count)
        return counts.max(by: { $0.value < $1.value })?.key.split(separator: "/").last.map(String.init)
    }

    // MARK: Bots

    /// A bot tapped on Home: it's selected, and the chat list shows its chats.
    private func showChats(of bot: String, on rt: GatewayRuntime) {
        rt.selectedProfile = bot
        ChatListPrefs.shared.choose(.one(bot))
        model.selectedTab = .chats
    }

    private func botStatus(_ rt: GatewayRuntime, _ p: ProfileInfo) -> (working: ChatSession?, waiting: Bool) {
        let chats = rt.chats.filter { $0.profileName == p.name }
        return (chats.first { $0.isRunning }, chats.contains { $0.needsAttention })
    }

    /// A bot with its face, its name and what it's doing (the goal or status line, "Needs you", or "Idle"); a tap opens
    /// its chats. The Bots card's list, and the desk's who's working.
    private func botRow(_ rt: GatewayRuntime, _ p: ProfileInfo) -> some View {
        let (working, waiting) = botStatus(rt, p)
        return Button { showChats(of: p.name, on: rt) } label: {
            HStack(spacing: 12) {
                BotAvatar(profile: p.name, size: 36, active: working != nil, mood: BotFaceView.Mood(session: working?.storedID, state: waiting ? .awaitingApproval : (working?.botState ?? .idle)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.label).font(.body.weight(.medium))
                    Text(waiting ? "Needs you" : (working.map { ChatGoals.shared.goal(for: $0.storedID) ?? $0.statusLine ?? "Working…" } ?? "Idle"))
                        .font(.caption).foregroundStyle(waiting ? .red : (working != nil ? .blue : .secondary)).lineLimit(1)
                }
                Spacer()
                Circle().fill(waiting ? Color.red : (working != nil ? Color.blue : Color.secondary.opacity(0.4))).frame(width: 8, height: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func botsCard(full: Bool) -> some View {
        cardBackground(VStack(alignment: .leading, spacing: 10) {
            Text("Bots").font(.headline)
            if let rt = runtime, !rt.profiles.isEmpty {
                DashboardBotsCardContent(runtime: rt, full: full) { showChats(of: $0, on: rt) }
            } else {
                Text("Connect a gateway to see your bots.").font(.subheadline).foregroundStyle(.secondary)
            }
        })
    }

    // MARK: Pick up

    private func recent(_ n: Int) -> [StoredSession] {
        Array(sessions.filter { $0.archived != true }.sorted { ($0.lastActive ?? 0) > ($1.lastActive ?? 0) }.prefix(n))
    }

    private func pickUpCard(full: Bool) -> some View {
        let list = recent(full ? 5 : 3)
        return cardBackground(VStack(alignment: .leading, spacing: 10) {
            Text("Pick up where you left off").font(.headline)
            if list.isEmpty {
                Text(loading ? "Loading…" : (error == nil ? "No chats yet. Start one from the Chats tab." : "The chat list did not load. Pull down to try again.")).font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(list) { s in
                // Under the phone's morph bar a chat has its bar (its bot, its actions, the morph)
                // on Chats only: pushed here it got the page Back alone and late, and with a chat
                // left open on Chats a bar stuck on Home's title with no Back (#378). It opens on
                // Chats as from the list, and its Back comes back to Home. Elsewhere (the Mac, a
                // wide window) the chat's own header stands over it here.
                if MorphTopBar.active(model) {
                    Button { model.openStoredChat(id: s.id, profile: s.profile, title: s.displayTitle, returningTo: .dashboard) } label: { pickUpRow(s) }
                        .buttonStyle(.plain)
                } else {
                    NavigationLink(value: ChatRoute(storedID: s.id, title: s.displayTitle, profile: s.profile)) { pickUpRow(s) }
                        .buttonStyle(.plain)
                }
            }
        })
    }

    private func pickUpRow(_ s: StoredSession) -> some View {
        HStack(spacing: 10) {
            BotAvatar(profile: s.profile ?? runtime?.selectedProfile ?? "default", size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.displayTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(s.preview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let d = s.lastDate { Text(d, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary) }
            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    // MARK: Since you were here

    /// The last visit, or the last day when there is none yet: the card has something to say
    /// from the first open.
    private var sinceStamp: Double { lastVisit > 0 ? lastVisit : Date().timeIntervalSince1970 - 86400 }
    private var changedSinceVisit: [StoredSession] {
        sessions.filter { ($0.lastActive ?? 0) > sinceStamp }.sorted { ($0.lastActive ?? 0) > ($1.lastActive ?? 0) }
    }

    private func sinceCard(full: Bool) -> some View {
        cardBackground(VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lastVisit > 0 ? "Since you were here" : "The last day").font(.headline)
                Spacer()
                // A pull on Home sums it up afresh; the card's own refresh button is gone (#377).
                if summarizing { ProgressView().controlSize(.small) }
            }
            if let sinceSummary {
                Text(sinceSummary).font(.subheadline).lineLimit(full ? nil : 3)
                Text("Summed up on \(DeviceWords.this).").font(.caption2).foregroundStyle(.tertiary)
            } else if changedSinceVisit.isEmpty, !loading {
                Text(lastVisit > 0 ? "Nothing new since \(Date(timeIntervalSince1970: lastVisit), format: .relative(presentation: .named))." : "Nothing happened in the last day.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(changedSinceVisit.prefix(full ? 5 : 3)) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(.secondary).frame(width: 5, height: 5).padding(.top, 6)
                        Text("\(s.displayTitle): \(s.preview ?? "updated")").font(.subheadline).lineLimit(2)
                    }
                }
            }
        })
        // Summed up from a load's chats, never the kept ones (`HomeCache`, #720): a summary made from those stood after the
        // load, as one is made only once unless forced.
        .task(id: "\(changedSinceVisit.map(\.id).joined())|\(pageLive)|\(loadedKey.isEmpty)") { if pageLive, !loadedKey.isEmpty { await summarizeSince(force: false) } }
    }

    private func summarizeSince(force: Bool) async {
        let changed = changedSinceVisit
        guard !changed.isEmpty, aiOn, ChatSummarizer.isAvailable, !summarizing else { if changed.isEmpty { sinceSummary = nil }; return }
        if !force, sinceSummary != nil { return }
        summarizing = true; defer { summarizing = false }
        let lines = changed.prefix(8).map { "- \($0.displayTitle) (\($0.profile ?? "bot")): \(($0.preview ?? "").prefix(200))" }
        let running = runtime?.chats.filter { $0.isRunning }.map { "- \($0.title) is still working: \($0.statusLine ?? "thinking")" } ?? []
        do {
            let ai = LanguageModelSession(instructions: "You sum up, for the owner of some AI assistants, what the assistants did while the owner was away. Two or three short sentences, plain words, no bullet points, no greeting. Name the chats. Do not say it is a summary.")
            let text = try await ai.respond(to: "Chats that changed since the last visit:\n" + (lines + running).joined(separator: "\n")).content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { sinceSummary = text }
        } catch {}
    }

    // MARK: Data

    /// The recent chats: the current bot's page, or one page per bot merged, each row tagged
    /// with its bot so the avatars and the chat routes know whose it is.
    static func chats(_ rt: GatewayRuntime, allBots: Bool) async throws -> [StoredSession] {
        let query = [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "limit", value: allBots ? "50" : "100")]
        guard allBots, rt.profiles.count > 1 else {
            let bot = rt.selectedProfile
            let r: SessionListResponse = try await rt.api.get("/api/sessions", query: query, profile: bot)
            return tagged(r.sessions, bot: bot)
        }
        return try await withThrowingTaskGroup(of: [StoredSession].self) { group in
            for p in rt.profiles.map(\.name) {
                group.addTask {
                    let r: SessionListResponse = try await rt.api.get("/api/sessions", query: query, profile: p)
                    return tagged(r.sessions, bot: p)
                }
            }
            var all: [StoredSession] = []
            for try await part in group { all += part }
            return all
        }
    }

    /// The rows with the bot whose list they're from, where the gateway doesn't say it.
    nonisolated private static func tagged(_ sessions: [StoredSession], bot: String?) -> [StoredSession] {
        sessions.map { var s = $0; if s.profile?.isEmpty ?? true { s.profile = bot }; return s }
    }

    /// The month's numbers, or nil with `keep` when the fetch was cancelled or never reached the
    /// gateway: a refresh pulled and let go used to blank the card until the next launch, so
    /// those keep the numbers the card has; a gateway that answers without the analytics API
    /// clears them, which is what the footer explains.
    private static func usage(_ rt: GatewayRuntime, days: Int) async -> (UsageAnalytics?, keep: Bool) {
        do {
            let a: UsageAnalytics = try await rt.api.get("/api/analytics/usage", query: [URLQueryItem(name: "days", value: String(days))], profile: rt.selectedProfile)
            return (a, false)
        } catch is CancellationError { return (nil, true) }
        catch let e as URLError where e.code == .cancelled || e.code == .notConnectedToInternet || e.code == .timedOut { return (nil, true) }
        catch { return (nil, false) }
    }

    /// Whether the chat list arrived (a failed one may still leave the last list showing).
    @discardableResult private func load() async -> Bool {
        guard let rt = runtime else { return false }
        loading = true; defer { loading = false }
        #if DEBUG
        probeLoads += 1
        #endif
        // The gateway caps a page at 100 (a larger ask is refused outright).
        let allBots = homeAllBots
        let profile = rt.selectedProfile, days = rangeDays
        async let u: (UsageAnalytics?, keep: Bool) = Self.usage(rt, days: rangeDays)
        async let s: [StoredSession]? = try? Self.chats(rt, allBots: allBots)
        let (usageResult, list) = await (u, s)
        // After a change of range the numbers count over, the grid's blocks fade to their new
        // shades and the card's height glides, so the cards below move with it instead of jumping
        // (#377). Any other load lands at once, as before.
        let animated = rangeMoved
        rangeMoved = false
        withAnimation(animated ? .snappy(duration: 0.4) : nil) {
            if let a = usageResult.0 { usage = a } else if !usageResult.keep { usage = nil }
            if let list { sessions = list; error = nil }
            else if sessions.isEmpty { error = "Could not load the chat list." }
        }
        if let a = usageResult.0 { Self.keepForWidgets(a, sessions: list, runtime: rt) }
        // Kept for the next cold launch (`HomeCache`, #720), from a load that wasn't cut short and whose gateway is still
        // the one in use (one removed meanwhile keeps nothing). A gateway that answered without the analytics API keeps
        // no numbers, as the card shows none.
        if !Task.isCancelled, runtime?.connection.id == rt.connection.id {
            let c = rt.connection.id
            if let list { HomeCache.save(sessions: list, connection: c, profile: profile, allBots: allBots, ephemeral: rt.isEphemeral) }
            if let a = usageResult.0 { HomeCache.save(usage: a, connection: c, profile: profile, days: days, ephemeral: rt.isEphemeral) }
            else if !usageResult.keep { UserDefaults.standard.removeObject(forKey: HomeCache.usageKey(connection: c, profile: profile, days: days)) }
        }
        return list != nil
    }

    /// Home's last numbers and chats (`HomeCache`, #720), shown until the first load replaces them in place. Only while
    /// nothing has loaded yet: after that a change of bot or range shows what it showed until its own load lands, as before.
    private func showKept() {
        guard let rt = runtime, loadedKey.isEmpty, usage == nil, sessions.isEmpty else { return }
        let c = rt.connection.id, p = rt.selectedProfile
        if let list = HomeCache.sessions(connection: c, profile: p, allBots: homeAllBots, ephemeral: rt.isEphemeral) { sessions = homeAllBots ? list : Self.tagged(list, bot: p) }
        if let a = HomeCache.usage(connection: c, profile: p, days: rangeDays, ephemeral: rt.isEphemeral) { usage = a }
    }

    /// The month's numbers into the shared snapshot the Overview widget and complications draw from: a gateway's own,
    /// never the demo's (#493: its numbers stayed on the saved gateway's widget after leaving it).
    static func keepForWidgets(_ a: UsageAnalytics, sessions: [StoredSession]?, runtime rt: GatewayRuntime) {
        guard !rt.isEphemeral, var snap = WidgetSnapshot.load() else { return }
        snap.usage = WidgetSnapshot.Usage.make(analytics: a, sessions: sessions, previous: snap.usage)
        snap.save()
        WidgetCenter.shared.reloadTimelines(ofKind: "vory.overview")
    }
}

/// Snapshot of a bot's live status for Home's Bots card, cached per cell while `\.botsLive` is
/// false so covering Home with a pushed chat (or swiping back) keeps the last status without
/// reading `runtime.chats`.
private struct DashboardBotStatus: Equatable, Sendable {
    var working: Bool
    var waiting: Bool
    var mood: BotFaceView.Mood
    var subtitle: String

    @MainActor static let idle = DashboardBotStatus(
        working: false,
        waiting: false,
        mood: BotFaceView.Mood(session: nil, state: .idle),
        subtitle: "Idle"
    )

    @MainActor
    static func live(runtime: GatewayRuntime, profile: ProfileInfo) -> DashboardBotStatus {
        let chats = runtime.chats.filter { $0.profileName == profile.name }
        let working = chats.first { $0.isRunning }
        let waiting = chats.contains { $0.needsAttention }
        let mood = BotFaceView.Mood(
            session: working?.storedID,
            state: waiting ? .awaitingApproval : (working?.botState ?? .idle)
        )
        let subtitle = waiting
            ? "Needs you"
            : (working.map { ChatGoals.shared.goal(for: $0.storedID) ?? $0.statusLine ?? "Working…" } ?? "Idle")
        return DashboardBotStatus(
            working: working != nil,
            waiting: waiting,
            mood: mood,
            subtitle: subtitle
        )
    }
}

/// Isolates Home's Bots card `runtime.chats` / `isRunning` observation from `DashboardView.body`
/// and keeps the last live status per bot while `\.botsLive` is false (another tab or covered by a push).
private struct DashboardBotsCardContent: View {
    var runtime: GatewayRuntime
    var full: Bool
    var onSelect: @MainActor (String) -> Void

    var body: some View {
        if full {
            ForEach(runtime.profiles) { p in
                DashboardBotCell(runtime: runtime, profile: p, full: true, onSelect: onSelect)
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(runtime.profiles) { p in
                        DashboardBotCell(runtime: runtime, profile: p, full: false, onSelect: onSelect)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// One bot entry inside Home's Bots card. Reads live `runtime.chats` only while `\.botsLive` is
/// true and shows its cached last live status while paused.
private struct DashboardBotCell: View {
    var runtime: GatewayRuntime
    var profile: ProfileInfo
    var full: Bool
    var onSelect: @MainActor (String) -> Void
    @Environment(\.botsLive) private var botsLive
    @State private var cachedStatus: DashboardBotStatus = .idle

    var body: some View {
        let status = botsLive ? DashboardBotStatus.live(runtime: runtime, profile: profile) : cachedStatus
        cellContent(status: status)
            .onChange(of: status, initial: true) { _, next in
                if botsLive, cachedStatus != next { cachedStatus = next }
            }
    }

    @ViewBuilder
    private func cellContent(status: DashboardBotStatus) -> some View {
        if full {
            Button { onSelect(profile.name) } label: {
                HStack(spacing: 12) {
                    BotAvatar(profile: profile.name, size: 36, active: status.working, mood: status.mood)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.label).font(.body.weight(.medium))
                        Text(status.subtitle)
                            .font(.caption).foregroundStyle(status.waiting ? .red : (status.working ? .blue : .secondary)).lineLimit(1)
                    }
                    Spacer()
                    Circle().fill(status.waiting ? Color.red : (status.working ? Color.blue : Color.secondary.opacity(0.4))).frame(width: 8, height: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Button { onSelect(profile.name) } label: {
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        BotAvatar(profile: profile.name, size: 44, active: status.working, mood: status.mood)
                        if status.waiting || status.working {
                            Circle().fill(status.waiting ? Color.red : Color.blue).frame(width: 10, height: 10).offset(x: 2, y: -2)
                        }
                    }
                    Text(profile.label).font(.caption2).lineLimit(1).frame(width: 60)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(profile.label): \(status.waiting ? "needs you" : (status.working ? "working" : "idle"))")
        }
    }
}

extension EnvironmentValues {
    /// The width of the column of Home's two (#541) a card stands in; nil in one column, as everywhere else.
    @Entry var homeColumnWidth: CGFloat? = nil
}

/// Home's six tiles: in one of Home's two columns (`homeColumnWidth`, #541) no fold crosses them, so three to a row as on
/// the phone, two from xxLarge in a narrow column (`HomeTiles.inColumn`); elsewhere `others` (`HomeTiles.items`), which
/// `othersKey` names. A change of columns lands in one frame (#720): the fold is reported inside the system's own
/// animation, and the tiles slid from three to a row to two, over one another, as the numbers came.
private struct TileGrid<Content: View>: View {
    @Environment(\.homeColumnWidth) private var column
    @Environment(\.dynamicTypeSize) private var typeSize
    var others: [GridItem]
    var othersKey: String
    @ViewBuilder var content: Content
    var body: some View {
        let inColumn = column.map { HomeTiles.inColumn(width: $0, large: typeSize >= .xxLarge) }
        LazyVGrid(columns: inColumn.map { EvenColumns.items($0, spacing: 8) } ?? others, spacing: 8) {
            content
        }
        .transaction(value: inColumn.map { "column \($0)" } ?? othersKey) { $0.animation = nil }
    }
}

/// The last `weeks` weeks as blocks, one column per week, one row per weekday, darker for busier
/// days (sessions started that day). Like the usage blocks in a coding terminal.
struct ActivityGrid: View {
    var daily: [UsageAnalytics.Day]
    var sessions: [StoredSession]
    var weeks: Int
    /// In one of Home's two columns (#541) at most 22 pt a block, as on the Mac: an iPad's column made them 33.
    @Environment(\.homeColumnWidth) private var column

    private var counts: [Date: Int] {
        let cal = Calendar.current
        var out: [Date: Int] = [:]
        if !daily.isEmpty {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
            for d in daily { if let date = f.date(from: d.day) { out[cal.startOfDay(for: date), default: 0] += d.sessions ?? 0 } }
        } else {
            for s in sessions { if let t = s.startedAt { out[cal.startOfDay(for: Date(timeIntervalSince1970: t)), default: 0] += 1 } }
        }
        return out
    }

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)   // 1 = Sunday
        let daysBack = weeks * 7 - (7 - weekday)             // the grid ends on today's column
        let start = cal.date(byAdding: .day, value: -(daysBack - 1), to: today)!
        let counts = counts
        let peak = max(1, counts.values.max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 3) {
                ForEach(0..<weeks, id: \.self) { w in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { d in
                            let day = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                            let n = counts[day] ?? 0
                            let future = day > today
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(future ? Color.clear : (n == 0 ? Color.primary.opacity(0.07) : Color.vory.opacity(0.25 + 0.75 * min(1, Double(n) / Double(peak)))))
                                .aspectRatio(1, contentMode: .fit)
                                .accessibilityLabel(future ? "" : "\(day.formatted(date: .abbreviated, time: .omitted)): \(n) sessions")
                                // A day still to come is a blank square, not an element: in one of Home's two columns
                                // (#541) VoiceOver and the audit met it as an element with no description.
                                .accessibilityHidden(future)
                        }
                    }
                }
            }
            HStack {
                Text(start, format: .dateTime.month(.abbreviated).day()).font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Text("Today").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.top, 4)
        #if os(macOS)
        // Blocks the size of a terminal's, not of a window: at most 22 pt each.
        .frame(maxWidth: CGFloat(weeks) * 22 + CGFloat(weeks - 1) * 3, alignment: .leading)
        #else
        .frame(maxWidth: column != nil ? CGFloat(weeks) * 22 + CGFloat(weeks - 1) * 3 : nil, alignment: .leading)
        #endif
    }
}

enum Format {
    static func count(_ n: Int) -> String { n.formatted(.number) }
    static func tokens(_ n: Int) -> String {
        switch n {
        case ..<1000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fk", Double(n) / 1000)
        case ..<1_000_000_000: return String(format: "%.1fM", Double(n) / 1_000_000)
        default: return String(format: "%.2fB", Double(n) / 1_000_000_000)
        }
    }
}
