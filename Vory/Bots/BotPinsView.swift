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
                    row(pin, place).heldMenu { unpin(pin) }.swipeActions(allowsFullSwipe: false) { unpin(pin) }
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
    @Environment(\.windowGeometry) private var windowGeometry
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Read so that a name given on this device is spoken at once.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""

    var body: some View {
        let _ = namesRaw
        let columns = min(max(entries.count, 1), 3)
        FacesInTheMiddle(columns: columns) { grid(columns) }
    }

    private func grid(_ columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 16) {
            ForEach(entries) { entry in
                let face = PinnedFace(entry: entry, runtime: runtime, state: state(entry), opening: opening(entry))
                // The list measures the room, so that a new text size counts at once, and UIKit's view fills it.
                PinnedFace.room(entry.name).overlay {
                    WithMenu(lines: { menu(entry) }, card: { card(entry) }) {
                        Button { open(entry) } label: { face }
                            .buttonStyle(.plain)
                            .background(entry.id == chosen ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 12))
                    }
                    .accessibilityHidden(true)
                }
                // Not inside the view in UIKit: after a start that one has nothing for VoiceOver until it's drawn again.
                .accessibilityElement()
                .accessibilityLabel(face.spoken)
                .accessibilityAddTraits(entry.id == chosen ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { open(entry) }
                .accessibilityActions { MenuLines(menu(entry)) }
                .accessibilityIdentifier("bots.pin." + entry.id)
                // A face alone in its row gets the row's frame from the list. That one reaches under the closed Duo's buttons, so its middle isn't the face's.
                .accessibilityActivationPoint(.center)
            }
        }
    }

    /// The card is the one that a row has.
    @ViewBuilder private func card(_ entry: BotsEntry) -> some View {
        switch entry {
        case .group(let room): RoomPreview(room: room, runtime: runtime, most: RoomPreview.most(in: windowGeometry.bounds.height, at: typeSize))
        case .bot(let bot): BotPreview(bot: bot, runtime: runtime, most: BotPreview.most(in: windowGeometry.bounds.height))
        }
    }
}

/// One or two faces stand in the middle, each as wide as it is among three.
private struct FacesInTheMiddle: Layout {
    var columns: Int
    private func room(_ row: CGFloat) -> ProposedViewSize { ProposedViewSize(width: max(0, CGFloat(columns) * (row + 8) / 3 - 8), height: nil) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: row, height: subviews[0].sizeThatFits(room(row)).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: room(bounds.width))
    }
}

/// A view with a menu and a card of its own at a touch and hold, also where several share a row of a list. SwiftUI gives such a row one menu for all of
/// it, so this one is UIKit's, on a view around the content.
private struct WithMenu<Content: View, Card: View>: UIViewRepresentable {
    var lines: () -> [MenuLine]
    var card: () -> Card
    @ViewBuilder var content: Content

    func makeCoordinator() -> Holder { Holder(self) }
    func makeUIView(context: Context) -> UIView {
        let view = hosted(context).makeContentView()
        view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.now = self
        // A value that nobody reads here doesn't reach the view in UIKit when it changes.
        let page = context.environment
        _ = (page.dynamicTypeSize, page.legibilityWeight, page.colorSchemeContrast, page.colorScheme)
        (view as? any UIContentView)?.configuration = hosted(context)
    }
    /// It fills the room it's given.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    /// A view in UIKit has none of the page's environment by itself.
    private func hosted(_ context: Context) -> some UIContentConfiguration {
        UIHostingConfiguration { content.environment(\.self, context.environment) }.margins(.all, 0)
    }

    final class Holder: NSObject, UIContextMenuInteractionDelegate {
        var now: WithMenu
        init(_ now: WithMenu) { self.now = now }
        private weak var page: UIViewController?

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            let now = self.now
            page = nil
            return UIContextMenuConfiguration(identifier: nil) { [weak self] in
                let page = UIHostingController(rootView: now.card().withAppModel())
                self?.page = page
                // Its size is known before it comes up, and grows with messages that come late. Its ground stays the page's: the card draws none.
                page.preferredContentSize = page.sizeThatFits(in: UIView.layoutFittingExpandedSize)
                page.sizingOptions = .preferredContentSize
                return page
            } actionProvider: { _ in
                var groups: [[UIMenuElement]] = [[]]
                for line in now.lines() {
                    if line.beginsGroup { groups.append([]) }
                    var attributes: UIMenuElement.Attributes = line.isDestructive ? .destructive : []
                    if line.isOff { attributes.insert(.disabled) }
                    groups[groups.count - 1].append(UIAction(title: line.title, image: UIImage(systemName: line.symbol), attributes: attributes) { _ in line.act() })
                }
                return UIMenu(children: groups.map { UIMenu(options: .displayInline, children: $0) })
            }
        }
        /// The card opens out of a tall, narrow face, and the system blows its words up on the way. The card's own ground lies over them and goes as the
        /// card takes its size. Without the system's animation there's no cover, and VoiceOver reads the words from the start.
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
            guard let animator, let card = page?.view else { return }
            let cover = UIView(frame: card.bounds)
            cover.backgroundColor = card.backgroundColor
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            card.addSubview(cover)
            animator.addAnimations { cover.alpha = 0 }
            animator.addCompletion { cover.removeFromSuperview() }
        }
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { lifted(interaction) }
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { lifted(interaction) }
        /// Nil once the view is gone, after Unpin: then the card just fades.
        private func lifted(_ interaction: UIContextMenuInteraction) -> UITargetedPreview? {
            guard let view = interaction.view, view.window != nil, !view.bounds.isEmpty else { return nil }
            let look = UIPreviewParameters()
            look.visiblePath = UIBezierPath(roundedRect: view.bounds.insetBy(dx: 0, dy: -6), cornerRadius: 16)
            return UITargetedPreview(view: view, parameters: look)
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
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// A face's room without the face: as high as `body` at every text size.
    static func room(_ name: String) -> some View {
        VStack(spacing: 12) {
            Color.clear.frame(height: 88)
            Text(name).font(.subheadline).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .hidden()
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
