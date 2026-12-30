import SwiftUI
import VoryCore

/// Why the sheet "Pins" is open: to edit them, or a seventh was wanted.
enum PinsAsked: String, Identifiable {
    case edit, full
    var id: String { rawValue }
}

/// An item of a bot's or a group's menu. Every menu of theirs, its swipe and VoiceOver's actions are made from these.
@MainActor struct MenuLine: Identifiable {
    enum What { case open, chat, page, use, pin, unpin, editPins, edit, rename, settings, archive, delete }
    typealias Act = @MainActor (What) -> Void
    /// Once in a menu, also while its words change to "Deleting…".
    nonisolated let id: What
    var title: String, symbol: String, isDestructive = false, isOff = false, beginsGroup = false
    var act: @MainActor () -> Void

    init(_ what: What, _ title: String, _ symbol: String, isDestructive: Bool = false, isOff: Bool = false, beginsGroup: Bool = false, act: @escaping Act) {
        (id, self.title, self.symbol, self.isDestructive, self.isOff, self.beginsGroup) = (what, title, symbol, isDestructive, isOff, beginsGroup)
        self.act = { act(what) }
    }

    var button: some View { Button(role: isDestructive ? .destructive : nil, action: act) { Label(title, systemImage: symbol) } }

    /// Pin, or Unpin and "Edit Pins…". A swipe has the first alone.
    static func pins(isPinned: Bool, inMenu: Bool = true, act: @escaping Act) -> [MenuLine] {
        guard isPinned else { return [MenuLine(.pin, "Pin", "pin", act: act)] }
        return [MenuLine(.unpin, "Unpin", "pin.slash", act: act)] + (inMenu ? [MenuLine(.editPins, "Edit Pins…", "list.bullet", act: act)] : [])
    }

    /// What to do with a bot, then changing it, then deleting it, last and in red. The default bot's folder is fixed, so it
    /// has neither Rename nor Delete (Edit Bot says why). A bot being deleted isn't changed or deleted again meanwhile.
    /// Nine items at most, a pinned bot's that isn't in use. One more needs room under the bot's card too: `BotPreview.most`.
    static func bot(_ bot: ProfileInfo, pins: [MenuLine], isInUse: Bool, isDemo: Bool, canRename: Bool, isGoing: Bool, act: @escaping Act) -> [MenuLine] {
        #if os(macOS)
        let pageName = "Chats"
        #else
        let pageName = "Bot page"
        #endif
        var use = [MenuLine(.chat, "New chat", "square.and.pencil", act: act), MenuLine(.page, pageName, "bubble.left.and.bubble.right", act: act)]
        if !isInUse { use.append(MenuLine(.use, "Make active", "checkmark.circle", act: act)) }
        var change: [MenuLine] = []
        // Not in the demo (#494): Edit Bot has the look editor, which wrote the person's own bot's look.
        if !isDemo { change.append(MenuLine(.edit, "Edit bot…", "pencil", isOff: isGoing, act: act)) }
        if canRename, bot.isDefault != true { change.append(MenuLine(.rename, "Rename bot…", "folder.badge.gearshape", isOff: isGoing, act: act)) }
        change.append(MenuLine(.settings, "Bot settings", "slider.horizontal.3", act: act))
        change[0].beginsGroup = true
        if BotDelete.canDelete(bot, isEphemeral: isDemo) {
            change.append(MenuLine(.delete, isGoing ? "Deleting…" : "Delete bot…", "trash", isDestructive: true, isOff: isGoing, beginsGroup: true, act: act))
        }
        return use + pins + change
    }

    static func group(pins: [MenuLine], act: @escaping Act) -> [MenuLine] {
        [MenuLine(.open, "Open", "bubble.left", act: act)] + pins
            + [MenuLine(.archive, "Archive", "archivebox", act: act), MenuLine(.delete, "Delete", "trash", isDestructive: true, beginsGroup: true, act: act)]
    }
}

struct MenuLines: View {
    var lines: [MenuLine]
    init(_ lines: [MenuLine]) { self.lines = lines }
    var body: some View {
        ForEach(lines) { line in
            if line.beginsGroup { Divider() }
            // The app's accent stays out of a menu: it would color the symbols, and the red trash can too.
            line.button.disabled(line.isOff).tint(nil)
        }
    }
}

/// The pins' items for an entry's menu or its swipe.
@MainActor func pinLines(_ entry: BotsEntry, on runtime: GatewayRuntime, asked: Binding<PinsAsked?>, inMenu: Bool = true) -> [MenuLine] {
    let pins = BotPins.shared, gateway = runtime.connection.id
    return MenuLine.pins(isPinned: pins.list(gateway).contains(entry.pin), inMenu: inMenu) { what in
        if what == .editPins { asked.wrappedValue = .edit }
        else if what == .unpin { pins.remove(entry.pin, gateway) }
        else if PinnedNow(on: runtime).count < BotPins.most { pins.add(entry.pin, gateway) }
        else { asked.wrappedValue = .full }
    }
}

/// The gateway's pins, to put in order and to unpin.
struct PinsSheet: View {
    var runtime: GatewayRuntime
    var asked: PinsAsked
    @Environment(\.dismiss) private var dismiss
    private var gateway: UUID { runtime.connection.id }

    var body: some View {
        let now = PinnedNow(on: runtime)
        NavigationStack {
            List {
                if let words = Self.words(asked, count: now.count) { Text(words).foregroundStyle(.secondary).accessibilityIdentifier("pins.most") }
                ForEach(now.pins, id: \.pin) { pin, place in
                    // Its own button behind the minus and the swipe, or the list would write "Delete" there. Nothing is deleted, so it has no role.
                    row(pin, place).contextMenu { unpin(pin) }.swipeActions(allowsFullSwipe: false) { unpin(pin) }
                }
                .onMove { BotPins.shared.move(gateway, from: $0, to: $1) }
                .onDelete { for i in $0 { BotPins.shared.remove(now.pins[i].pin, gateway) } }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle("Pins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("pins.done") } }
            .accessibilityIdentifier("pins.sheet")
        }
    }

    /// Two devices can bring more than six together: all of them stay until a person unpins some.
    static func words(_ asked: PinsAsked, count: Int) -> String? {
        if count > BotPins.most { return "Six at most. Unpin \(count - BotPins.most) of these." }
        return asked == .full && count == BotPins.most ? "Six at most. Unpin one first." : nil
    }

    private func unpin(_ pin: BotPin) -> some View {
        Button { withAnimation { BotPins.shared.remove(pin, gateway) } } label: { Label("Unpin", systemImage: "pin.slash") }
    }

    private func row(_ pin: BotPin, _ place: PinnedNow.Place) -> some View {
        let (name, state): (String, String?) = switch place {
        case .here(let entry): (entry.name, nil)
        case .archived(let entry): (entry.name, "Archived")
        case .gone: (pin.kind == .bot ? pin.name : "Group chat", "Not on this gateway")
        case .notKnown: (pin.kind == .bot ? pin.name : "Group chat", nil)
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if let state { Text(state).font(.footnote).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pins.row." + pin.id)
    }
}

extension View {
    /// The Mac's cards of pinned bots and groups.
    func pinSign(_ isPinned: Bool) -> some View {
        overlay(alignment: .topTrailing) {
            if isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).padding(8).accessibilityLabel("Pinned") }
        }
    }
}

#if os(iOS)
/// The pinned bots and groups, three in a row, on top of the list. They scroll away with it.
struct PinnedFaces: View {
    var entries: [BotsEntry]
    var runtime: GatewayRuntime
    var state: (BotsEntry) -> BotsKept.Doing
    /// The entry whose page is open beside the list.
    var chosen: String?
    /// The spinner is a tap's that waits for the gateway.
    var opening: (BotsEntry) -> Bool
    var open: (BotsEntry) -> Void
    var menu: (BotsEntry) -> [MenuLine]
    /// Read so that a name given on this device is over the menu at once.
    @AppStorage(BotNames.storageKey) var namesRaw = ""

    var body: some View {
        let _ = namesRaw
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 16) {
            ForEach(entries) { entry in
                let face = PinnedFace(entry: entry, runtime: runtime, state: state(entry), opening: opening(entry))
                face
                    .background(entry.id == chosen ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                    .overlay {
                        // Not a context menu: a list has one for each of its rows, so whichever face was held, the first one's came.
                        // It lies over the face: with the face inside it, a "!" of glass is drawn twice, and a finger beside the "!" does nothing.
                        // The open menu covers the name too, so it says whose it is.
                        Menu { Section(entry.name) { MenuLines(menu(entry)) } } label: { Color.clear.contentShape(.rect) } primaryAction: { open(entry) }
                            .menuOrder(.fixed)
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .accessibilityLabel(face.spoken)
                            .accessibilityActions { MenuLines(menu(entry)) }
                            .accessibilityIdentifier("bots.pin." + entry.id)
                            .accessibilityAddTraits(entry.id == chosen ? .isSelected : [])
                    }
            }
        }
    }
}

struct PinnedFace: View {
    var entry: BotsEntry
    var runtime: GatewayRuntime
    var state: BotsKept.Doing
    var opening = false
    /// Read so that a name given on this device shows at once.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    var body: some View {
        let _ = namesRaw
        VStack(spacing: 12) {
            BotsFace(entry: entry, runtime: runtime, state: state, opening: opening, size: 88)
                .overlay(alignment: .bottom) {
                    // So far down that the dot of a waiting face's "!" stays in sight.
                    if state != .rest {
                        BotsStateMark(state: state).padding(state == .working ? 5 : 0).background(Color(.systemBackground), in: .capsule).offset(y: 12)
                    }
                }
            Text(entry.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    var spoken: String {
        var parts = [entry.name]
        if case .group = entry { parts.append("group chat") }
        parts.append("pinned")
        if state == .needsYou { parts.append("needs you") } else if state == .working { parts.append(opening ? "opening" : "working") }
        return parts.joined(separator: ", ")
    }
}
#endif
