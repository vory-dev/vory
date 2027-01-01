import SwiftUI
import TipKit
import VoryCore

/// One entry of the Bots tab's list: a bot, or a group chat.
enum BotsEntry: Identifiable, Hashable {
    case bot(ProfileInfo), group(Room)

    /// A bot and a group can have one name.
    var id: String {
        switch self {
        case .bot(let bot): "bot." + bot.name
        case .group(let room): "group." + room.roomId
        }
    }
    var name: String {
        switch self {
        case .bot(let bot): bot.label
        case .group(let room): room.name
        }
    }

    /// Each bot and each group once, by what's known now: a group adds nothing for its bots. Archived groups aren't in it.
    @MainActor static func all(on runtime: GatewayRuntime, archived: Set<String>) -> [BotsEntry] {
        runtime.botsKept.bots.map(BotsEntry.bot) + (runtime.botsKept.groups ?? []).filter { !archived.contains($0.roomId) }.map(BotsEntry.group)
    }

    /// When something was said last. A group whose messages weren't read yet goes by its last change of any kind.
    @MainActor func time(on runtime: GatewayRuntime) -> Date? {
        switch self {
        case .bot(let bot): return runtime.botsKept.lastActive(of: bot.name)
        case .group(let room):
            return runtime.botsKept.groupSaid[room.roomId]?.at ?? (room.updatedAt > 0 ? Date(timeIntervalSince1970: room.updatedAt) : nil)
        }
    }

    /// Newest first. Those without a time come after them, as they came, and so do two with one time among each other.
    static func newestFirst(_ entries: [BotsEntry], at time: (BotsEntry) -> Date?) -> [BotsEntry] {
        let timed: [(place: Int, entry: BotsEntry, at: Date)] = entries.enumerated().map { ($0.offset, $0.element, time($0.element) ?? .distantPast) }
        return timed.sorted { $0.at != $1.at ? $0.at > $1.at : $0.place < $1.place }.map(\.entry)
    }

    /// The rows from top to bottom: in the `order` that was set last, and what has come since under them. Without those in `leavingOut`, and by
    /// name in a search.
    static func rows(_ entries: [BotsEntry], order: [String], leavingOut: Set<String> = [], search: String = "") -> [BotsEntry] {
        let place = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return entries.enumerated().filter { !leavingOut.contains($0.element.id) && (search.isEmpty || $0.element.matches(search)) }
            .sorted { (place[$0.element.id] ?? .max, $0.offset) < (place[$1.element.id] ?? .max, $1.offset) }.map(\.element)
    }

    private func matches(_ search: String) -> Bool {
        if case .bot(let bot) = self, bot.name.localizedCaseInsensitiveContains(search) { return true }
        return name.localizedCaseInsensitiveContains(search)
    }

    /// As Messages writes it: the time today, "Yesterday", the weekday for up to six days, then the date.
    static func short(_ date: Date, now: Date = .now, in calendar: Calendar = .autoupdatingCurrent, for locale: Locale = .autoupdatingCurrent) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case ...0: return date.formatted(style.hour().minute())
        case 1: return "Yesterday"
        case 2...6: return date.formatted(style.weekday(.wide))
        default: return date.formatted(style.month(.defaultDigits).day().year(.twoDigits))
        }
    }
}

/// The order of the rows, by the entries' ids. It's set as the tab comes to the front, once more by the first answers after that, and by a pull.
/// Never under a finger, nor while the list is scrolled: then it's set once the list rests at its top again.
struct BotsOrder {
    private(set) var ids: [String] = []
    /// The first answers are still to come; and an answer is in that the rows don't stand by yet.
    private var isOwed = false, isIn = false
    /// No answer has come yet. The first one sets the order without a movement: rows would slide through each other as the list begins.
    private(set) var isNew = true

    mutating func cameToFront(_ now: [String]) { (ids, isOwed, isIn) = (now, true, false) }
    /// What has come since goes under the others and keeps its place. The first ones there set the order.
    mutating func add(_ now: [String]) { ids += now.filter { !ids.contains($0) } }
    /// `isCalm`: no finger is on the list, and it stands at its top.
    mutating func answered(_ now: [String], byPull: Bool = false, isCalm: Bool) {
        isNew = false
        isIn = isIn || isOwed || byPull
        if isCalm { rested(now) }
    }
    mutating func rested(_ now: [String]) { if isIn { (ids, isOwed, isIn) = (now, false, false) } }
}

/// A group's face: its first three bots in one round place, or two. `working`: those at work, by their profiles; they move.
struct GroupFace: View {
    var members: [RoomMember]
    var size: CGFloat = 44
    var working: Set<String> = []

    var body: some View {
        let three = members.count > 2, part = size * (three ? 0.52 : 0.6)
        let places: [Alignment] = three ? [.top, .bottomLeading, .bottomTrailing] : [.topLeading, .bottomTrailing]
        ZStack {
            ForEach(Array(members.prefix(3).enumerated()), id: \.offset) { i, member in
                let bot = member.profile ?? member.handle ?? "?"
                BotAvatar(profile: bot, size: part, active: working.contains(bot)).frame(width: size, height: size, alignment: places[i])
            }
        }
        .frame(width: size, height: size)
    }
}

#if os(iOS)
/// What the Bots tab opens over its list.
enum BotsPage { case bot(ProfileInfo), chat(ChatRoute, ProfileInfo), group(Room) }

/// A tap on a bot, from the tap until its page opens. One at a time.
@MainActor @Observable final class BotsTap {
    /// The tap that waits for the gateway, with `AppModel.frontChanges` as it began.
    private var waiting: (bot: String, since: Int)?
    /// The bot whose tap waits; nil once the list was left, also when the person is back. `now`: `frontChanges` as it stands.
    func opening(_ now: Int) -> String? { waiting?.since == now ? waiting?.bot : nil }

    func open(_ bot: ProfileInfo, on runtime: GatewayRuntime, frontChanges: @escaping () -> Int, stillInFront: @escaping () -> Bool, show: @escaping (BotsPage) -> Void,
              failed: @escaping (any Error) -> Void) {
        // Nothing opens over a page that came meanwhile: two quick taps open one.
        let since = frontChanges()
        guard opening(since) == nil, stillInFront() else { return }
        guard runtime.botChats.opensAtATap else { show(.bot(bot)); return }
        // Without a connection nothing can answer: the chat of the run before opens at once.
        if !runtime.botChats.hasBotChat(bot.name), !runtime.socketState.isOpen, let chat = remembered(bot, on: runtime) { show(.chat(chat, bot)); return }
        waiting = (bot.name, since)
        Task {
            var page: BotsPage?, problem: (any Error)?
            do {
                let chat = try await runtime.botChat(of: bot.name)
                // Asked again: the version can have come meanwhile.
                page = chat.flatMap { runtime.botChats.opensAtATap ? .chat(ChatRoute(storedID: $0.storedID, title: BotChats.title, profile: bot.name), bot) : nil } ?? .bot(bot)
            } catch {
                page = remembered(bot, on: runtime).map { .chat($0, bot) }
                problem = error
            }
            // The list was left since. A later tap may wait by now, and it isn't ended by this one.
            guard frontChanges() == since else { return }
            waiting = nil
            guard stillInFront() else { return }
            if let page { show(page) } else if let problem { failed(problem) }
        }
    }

    /// The Bot Chat that the run before knew, if messages of it are kept here. No answer of this run says whose it is.
    private func remembered(_ bot: ProfileInfo, on runtime: GatewayRuntime) -> ChatRoute? {
        guard let id = runtime.botChats.lastSaid[bot.name]?.chat, TranscriptCache.load(connection: runtime.connection.id, storedID: id)?.isEmpty == false else { return nil }
        return ChatRoute(storedID: id, title: BotChats.title, profile: bot.name)
    }
}

/// The Bots tab on the iPhone and the iPad: bots and group chats in one list, newest first, each once (#725). `BotsView` keeps the page around
/// it, and the Mac's grid.
struct BotsList<Notices: View>: View {
    var runtime: GatewayRuntime
    var search: String
    /// The tab's first page is what the person sees.
    var inFront: Bool
    /// The entry whose page is open beside the list.
    var chosen: String?
    /// Goes up as the answer to a pull is in.
    var pulls: Int
    /// Reads the bots and the groups; false when neither came.
    var load: () async -> Bool
    /// Asked after a wait: whether the list is still what the person sees, on this gateway.
    var stillInFront: () -> Bool
    var push: (BotsPage) -> Void
    @Binding var pinsAsked: PinsAsked?
    /// What went wrong and what's on its way, above the first entry.
    @ViewBuilder var notices: Notices
    var botMenu: (ProfileInfo) -> [MenuLine]

    @Environment(AppModel.self) private var model
    @Environment(\.wideLayout) private var wide
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.reservedRegions) private var regions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var order = BotsOrder()
    @State private var touched = false
    @State private var atTop = true
    @State private var tap = BotsTap()
    private var opening: String? { tap.opening(model.frontChanges) }
    /// The chats changed since the last round.
    @State private var changed = false
    /// Drawn again as the first "working" runs out.
    @State private var ranOut = 0
    @State private var failure: ActionFailure?
    @State private var deleting: Room?
    @State private var showsTip = false
    /// The list's place in the window, inside the safe area, and what a strip takes at its trailing edge.
    @State private var frame = CGRect.zero
    @State private var strip: CGFloat = 0
    private var prefs: ChatListPrefs { .shared }
    private var kept: BotsKept { runtime.botsKept }

    private var entries: [BotsEntry] {
        BotsEntry.newestFirst(BotsEntry.all(on: runtime, archived: prefs.archivedRooms)) { $0.time(on: runtime) }
    }
    /// On early versions of iOS 26 the pinned ones are rows, as at the largest text sizes: whether the faces' own menus work there isn't known.
    private static var pinsAreRows: Bool { if #available(iOS 26.5, *) { false } else { true } }

    var body: some View {
        let _ = ranOut
        let all = entries, pinned = PinnedNow(on: runtime).shown
        let (faces, rows) = BotsEntry.page(all, pinned: pinned, order: order.ids, search: search, large: typeSize.isAccessibilitySize || Self.pinsAreRows)
        let margins = BotsColumn.margins(frame: frame, strip: strip, wide: wide, fold: regions.verticalFold)
        let closedStrip = TopBarRoom.closedStrip(barsVertical: model.tabBarVertical, size: windowGeometry.bounds.size)
        List {
            notices.listRowSeparator(.hidden).listRowBackground(Color.clear)
            if showsTip, search.isEmpty, runtime.botChats.opensAtATap, (faces + rows).contains(where: hasBotChat) {
                TipView(BotsTip()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            if !faces.isEmpty {
                PinnedFaces(entries: faces, runtime: runtime, state: state, chosen: chosen, opening: isOpening, open: open, menu: menu)
                    .padding(.top, 6).padding(.bottom, 14)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(rows) { entry in
                row(entry, isPinned: search.isEmpty && pinned.contains(entry))
                    .listRowInsets(EdgeInsets(top: 9, leading: 6, bottom: 9, trailing: 16))
                    // No line above the first one.
                    .listRowSeparator(entry.id == rows.first?.id ? .hidden : .automatic, edges: .top)
                    .listRowBackground(entry.id == chosen ? Color.accentColor.opacity(0.16) : .clear)
            }
            if kept.driver == false, (faces + rows).contains(where: { if case .group = $0 { true } else { false } }) {
                Text("The gateway's room driver isn't running, so bots won't answer in group chats.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .accessibilityIdentifier("bots.driver")
            }
        }
        .listStyle(.plain)
        .contentMargins(.leading, margins.leading, for: .scrollContent)
        .contentMargins(.trailing, closedStrip ? nil : margins.trailing, for: .scrollContent)
        .contentMargins(.bottom, model.tabBarVertical || model.isDuo || StockBars.enabled ? 0 : VoryTabBar.reservedHeight(in: windowGeometry) + 16, for: .scrollContent)
        .accessibilityIdentifier("bots.list")
        .animation(reduceMotion ? nil : .default, value: pinned.map(\.id))
        .overlay { if rows.isEmpty { nobody.allowsHitTesting(false) } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.trailing } action: { strip = $0 }
        .onScrollPhaseChange { _, phase in
            touched = phase != .idle
            BotAmbient.shared.scrolling = touched
            if phase == .idle, atTop { arrange { $0.rested($1) } }
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _, top in atTop = top }
        .onChange(of: inFront, initial: true) { _, inFront in if inFront { order.cameToFront(entries.map(\.id)) } }
        .onChange(of: Set(all.map(\.id))) { _, _ in order.add(entries.map(\.id)) }
        .onChange(of: pulls) { _, _ in arrange { $0.answered($1, byPull: true, isCalm: atTop && !touched) } }
        .onReceive(NotificationCenter.default.publisher(for: .hermesSessionsChanged)) { _ in changed = true }
        .task(id: Watch(inFront: inFront, connected: runtime.socketState.isOpen)) { if inFront, runtime.socketState.isOpen { await watch() } }
        // Not read in `body`: every word would draw the whole list again.
        .task(id: Watch(inFront: inFront, connected: runtime.socketState.isOpen)) {
            await kept.followGroups(while: { stillInFront() && runtime.socketState.isOpen && !runtime.isAway }) {
                (try await runtime.rpc("groups.list", ["limit": 50], timeout: 10).decode() as GroupsListResult).rooms
            }
        }
        .task(id: runtime.botChats.workingUntil) {
            guard let until = runtime.botChats.workingUntil, (try? await Task.sleep(until: until, clock: .continuous)) != nil else { return }
            ranOut += 1
        }
        .task { for await shows in BotsTip().shouldDisplayUpdates { showsTip = shows } }
        .alert("Delete group chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { room in
            Button("Delete", role: .destructive) { Task { await delete(room) } }
            Button("Cancel", role: .cancel) {}
        } message: { room in Text("This deletes “\(room.name)” on the gateway. Its messages stay in the gateway's log.") }
        .modifier(ActionFailureAlert(failure: $failure))
    }

    private func row(_ entry: BotsEntry, isPinned: Bool) -> some View {
        Button { open(entry) } label: { BotsRow(entry: entry, runtime: runtime, state: state(entry), opening: isOpening(entry), isPinned: isPinned) }
            .buttonStyle(.plain)
            .accessibilityActions { MenuLines(menu(entry)) }
            .accessibilityIdentifier(entry.rowID)
            .accessibilityAddTraits(entry.id == chosen ? .isSelected : [])
            .modifier(BotsRowMenu(entry: entry, runtime: runtime) { MenuLines(menu(entry)) })
            .swipeActions(edge: .leading, allowsFullSwipe: false) { pinLines(entry, on: runtime, asked: $pinsAsked, inMenu: false)[0].button.tint(.yellow) }
            // Only for a row in view, and only when something happened in the group since.
            .task(id: LogRead(inFront: inFront, connected: runtime.socketState.isOpen, latest: entry.latestSeq)) {
                if inFront, runtime.socketState.isOpen, case .group(let room) = entry { await kept.readLast(of: room) { try await runtime.log(of: room, since: $0, limit: $1) } }
            }
    }

    /// Nobody in the list: only after an answer that says so, or in a search.
    @ViewBuilder private var nobody: some View {
        if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if runtime.profilesLoaded, runtime.profiles.isEmpty, kept.groups?.isEmpty == true {
            ContentUnavailableView("No Bots", systemImage: "person.2", description: Text("A bot is a Hermes profile with its own instructions, model and chats."))
        }
    }

    // MARK: An entry

    /// A tap on a bot whose Bot Chat is known waits for nobody, so its row stays as it is.
    func state(_ entry: BotsEntry) -> BotsKept.Doing {
        guard case .bot(let bot) = entry else { return .rest }
        return opening == bot.name && !hasBotChat(entry) ? .working : kept.doing(bot.name)
    }

    private func isOpening(_ entry: BotsEntry) -> Bool { entry.id == "bot." + (opening ?? "") && !hasBotChat(entry) }

    private func hasBotChat(_ entry: BotsEntry) -> Bool { if case .bot(let bot) = entry { runtime.botChats.hasBotChat(bot.name) } else { false } }

    /// A bot's Bot Chat, or its page where it has none; a group's chat.
    func open(_ entry: BotsEntry) {
        guard opening == nil else { return }
        switch entry {
        case .group(let room): if stillInFront() { push(.group(room)) }
        case .bot(let bot):
            BotAmbient.shared.tap(profile: bot.name)
            BotAmbient.shared.markArrival(profile: bot.name)
            tap.open(bot, on: runtime, frontChanges: { model.frontChanges }, stillInFront: stillInFront) { page in
                push(page)
                if case .chat = page { BotsTip().invalidate(reason: .actionPerformed) }
            } failed: { failure = ActionFailure(title: "Could not open the chat with \(bot.label)", message: $0.localizedDescription) }
        }
    }

    func menu(_ entry: BotsEntry) -> [MenuLine] {
        switch entry {
        case .bot(let bot): botMenu(bot)
        case .group(let room):
            MenuLine.group(pins: pinLines(entry, on: runtime, asked: $pinsAsked)) {
                switch $0 {
                case .open: open(entry)
                case .archive: prefs.setArchived(room, true)
                case .delete: deleting = room
                case .chat, .page, .use, .pin, .unpin, .editPins, .edit, .rename, .settings: break
                }
            }
        }
    }

    private func delete(_ room: Room) async {
        do {
            try await runtime.disband(room)
            kept.remove(room)
            prefs.setArchived(room, false)
            NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
        } catch { failure = ActionFailure(title: "Could not delete the group chat", message: error.localizedDescription) }
    }

    // MARK: The order, and the rounds

    private func arrange(_ change: (inout BotsOrder, [String]) -> Void) { withAnimation(reduceMotion || order.isNew ? nil : .default) { change(&order, entries.map(\.id)) } }

    private struct Watch: Equatable { var inFront: Bool, connected: Bool }
    private struct LogRead: Equatable { var inFront: Bool, connected: Bool, latest: Int? }

    /// While the list is in front: everything once, and the order by it (`BotsOrder`). Then who works and waits, again after 15 seconds if the
    /// chats changed or somebody does.
    private func watch() async {
        // Not cut off when the tab is left: what the gateway answers is kept for the next look.
        let isIn = await Task { await load() }.value
        guard !Task.isCancelled else { return }
        if isIn { arrange { $0.answered($1, isCalm: atTop && !touched) } }
        await runtime.askWhoWorks()
        while (try? await Task.sleep(for: .seconds(15))) != nil {
            let chats = runtime.botChats
            guard changed || chats.workingUntil != nil || kept.bots.contains(where: { chats.needsYou($0.name) }) else { continue }
            changed = false
            try? await chats.load()
            await runtime.askWhoWorks()
        }
    }
}

extension BotsEntry {
    var rowID: String {
        switch self {
        case .bot(let bot): "bots.row." + bot.name
        case .group(let room): "bots.group." + room.roomId
        }
    }
    var latestSeq: Int? { if case .group(let room) = self { room.latestSeq } else { nil } }
}

/// Where the rows stand: across the page, in a column of 720 points where it's wider, and left of a fold that runs up the window.
enum BotsColumn {
    /// `frame`: the list's in the window, without the `strip` that bars take at its trailing edge. A margin counts from the screen's edge, so
    /// the strip comes on top of it.
    static func margins(frame: CGRect, strip: CGFloat, wide: Bool, fold: CGRect?) -> (leading: CGFloat, trailing: CGFloat) {
        if let fold, fold.minX > frame.minX, fold.minX < frame.maxX { return (0, frame.maxX + strip - fold.minX) }
        let side = wide ? max(0, (frame.width - 720) / 2) : 0
        return (side, side + strip)
    }
}

/// Said once to whoever knew the Bots tab before.
struct BotsTip: Tip {
    var title: Text { Text("Tap a bot to chat with it.") }
    var message: Text? { Text("Touch and hold it for its page.") }

    static let knewItKey = "bots.tip"
    /// At the app's start. Whoever has a gateway as this runs for the first time had Vory before.
    @MainActor static func begin(hasGateway: Bool, inDemo: Bool) {
        if UserDefaults.standard.object(forKey: knewItKey) == nil { UserDefaults.standard.set(hasGateway, forKey: knewItKey) }
        #if DEBUG
        // Screen tests launch with arguments. The one about the tip names it.
        let args = ProcessInfo.processInfo.arguments.dropFirst()
        if !args.isEmpty, !args.contains("-" + knewItKey) { return }
        #endif
        if !inDemo, UserDefaults.standard.bool(forKey: knewItKey) { try? Tips.configure() }
    }
}

/// Press and hold: the last messages come up with the menu, a group's or those of the bot's Bot Chat.
struct BotsRowMenu<Items: View>: ViewModifier {
    var entry: BotsEntry
    var runtime: GatewayRuntime
    @ViewBuilder var items: () -> Items
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if case .group(let room) = entry {
            content.contextMenu { items() } preview: { RoomPreview(room: room, runtime: runtime, most: RoomPreview.most(in: windowGeometry.bounds.height, at: typeSize)).withAppModel() }
        } else if case .bot(let bot) = entry {
            content.contextMenu { items() } preview: { BotPreview(bot: bot, runtime: runtime, most: BotPreview.most(in: windowGeometry.bounds.height)).withAppModel() }
        }
    }
}

/// A chat's card, under the bot's name. Where the row has no words the gateway isn't asked for any.
struct BotPreview: View {
    var bot: ProfileInfo, runtime: GatewayRuntime, most = 3
    /// How many messages have room over the longest menu, which has nine items (`botActions`): at the usual text size three need 694 points, a card of 214,
    /// a menu of 440 and 40 around them. In a lower window there are two.
    static func most(in height: CGFloat) -> Int { height < 720 ? 2 : 3 }
    var body: some View {
        let kept = runtime.botsKept, words = kept.lastWords(of: bot.name), chat = words == nil ? nil : runtime.botChats.lastSaid[bot.name]?.chat
        SessionPreview(session: StoredSession(id: chat ?? "", title: bot.label, preview: words ?? "No messages to show", lastActive: kept.lastActive(of: bot.name)?.timeIntervalSince1970),
                       runtime: chat == nil ? nil : runtime, owner: .bot(bot.name), newest: words ?? "", most: most)
    }
}

/// "Needs you", or the small spinner of a bot at work.
struct BotsStateMark: View {
    var state: BotsKept.Doing
    var body: some View {
        switch state {
        case .needsYou:
            Text("Needs you").font(.caption2.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                .background(.red.opacity(0.15), in: .capsule).foregroundStyle(.red).lineLimit(1).fixedSize()
        case .working: ProgressView().controlSize(.small)
        case .rest: EmptyView()
        }
    }
}

/// A bot's face as it is now, or a group's.
struct BotsFace: View {
    var entry: BotsEntry
    var runtime: GatewayRuntime
    var state: BotsKept.Doing
    var opening = false
    var size: CGFloat = 44

    var body: some View {
        switch entry {
        case .bot(let bot):
            let chat = runtime.botsKept.heardChat(of: bot.name), isWorking = state == .working && !opening
            BotAvatar(profile: bot.name, size: size, active: isWorking,
                      mood: BotFaceView.Mood(session: chat?.storedID, state: state == .needsYou ? .awaitingApproval : isWorking ? chat?.botState ?? .working : .idle))
        case .group(let room): GroupFace(members: room.members, size: size)
        }
    }
}

/// A row. It reads its own chat and words, so a reply that runs draws one row again and not the list.
struct BotsRow: View {
    var entry: BotsEntry
    var runtime: GatewayRuntime
    var state: BotsKept.Doing
    /// The spinner is a tap's that waits for the gateway: the bot does nothing.
    var opening = false
    var isPinned = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Read so that a name given on this device shows at once.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    private var isWorking: Bool { state == .working && !opening }
    /// What the bot does now, else what was said last; for a group without a message, who is in it.
    private var words: String? {
        switch entry {
        case .group(let room): return runtime.botsKept.groupSaid[room.roomId]?.words ?? room.memberNames
        case .bot(let bot):
            guard isWorking else { return runtime.botsKept.lastWords(of: bot.name) }
            let chat = runtime.botsKept.heardChat(of: bot.name)
            return chat.map { ChatGoals.shared.goal(for: $0.storedID) ?? $0.statusLine ?? "Thinking…" } ?? "Working…"
        }
    }

    var body: some View {
        let _ = namesRaw
        let words = words, date = entry.time(on: runtime), large = typeSize.isAccessibilitySize
        HStack(spacing: 6) {
            // The unread dot's place.
            Color.clear.frame(width: 10, height: 10)
            HStack(spacing: 12) {
                BotsFace(entry: entry, runtime: runtime, state: state, opening: opening)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                        Text(entry.name).font(.body.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading).lineLimit(large ? 2 : 1)
                        Spacer(minLength: 0)
                        if !large { time(date) }
                    }
                    if words != nil || state != .rest {
                        HStack(alignment: .top, spacing: 8) {
                            // Room for two lines always, so that a row keeps its height as the words change.
                            Text(words ?? "").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                .lineLimit(2, reservesSpace: true)
                            Spacer(minLength: 0)
                            if !large { BotsStateMark(state: state).padding(.top, 2) }
                        }
                    }
                    if large, date != nil || state != .rest {
                        HStack(spacing: 8) { time(date); Spacer(minLength: 0); BotsStateMark(state: state) }
                    }
                }
                // The line between two rows runs from the text to where the time ends.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(words, date))
    }

    @ViewBuilder private func time(_ date: Date?) -> some View {
        if let date { Text(BotsEntry.short(date)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).fixedSize() }
    }

    func spoken(_ words: String?, _ date: Date?) -> String {
        var parts = [entry.name]
        if case .group = entry { parts.append("group chat") }
        if isPinned { parts.append("pinned") }
        if state == .needsYou { parts.append("needs you") } else if state == .working { parts.append(opening ? "opening" : "working") }
        if let words, words != "Working…" { parts.append(words) }
        if let date { parts.append(date.formatted(date: .long, time: .shortened)) }
        return parts.joined(separator: ", ")
    }
}
#endif
