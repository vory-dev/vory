import SwiftUI
import VoryCore

/// Why the sheet "Pins" is open: to edit them, or a seventh was wanted.
enum PinsAsked: String, Identifiable {
    case edit, full
    var id: String { rawValue }
}

/// Pin, or Unpin and "Edit Pins…", for an entry's menu. Its swipe has the first alone.
@MainActor @ViewBuilder func pinButtons(_ entry: BotsEntry, on runtime: GatewayRuntime, asked: Binding<PinsAsked?>, inMenu: Bool = true) -> some View {
    let pins = BotPins.shared, gateway = runtime.connection.id, isPinned = pins.list(gateway).contains(entry.pin)
    Button {
        if isPinned { pins.remove(entry.pin, gateway) }
        else if PinnedNow(on: runtime).count < BotPins.most { pins.add(entry.pin, gateway) }
        else { asked.wrappedValue = .full }
    } label: { Label(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") }
    if isPinned, inMenu { Button { asked.wrappedValue = .edit } label: { Label("Edit Pins…", systemImage: "list.bullet") } }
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
struct PinnedFaces<Items: View>: View {
    var entries: [BotsEntry]
    var runtime: GatewayRuntime
    var state: (BotsEntry) -> BotsKept.Doing
    /// The entry whose page is open beside the list.
    var chosen: String?
    /// The spinner is a tap's that waits for the gateway.
    var opening: (BotsEntry) -> Bool
    var open: (BotsEntry) -> Void
    @ViewBuilder var menu: (BotsEntry) -> Items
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
                        Menu { Section(entry.name) { menu(entry) } } label: { Color.clear.contentShape(.rect) } primaryAction: { open(entry) }
                            .menuOrder(.fixed)
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .accessibilityLabel(face.spoken)
                            .accessibilityActions { menu(entry) }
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
