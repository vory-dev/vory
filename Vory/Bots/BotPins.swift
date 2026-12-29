import Foundation
import Observation
import SwiftUI
import VoryCore

/// A bot or a group chat that's kept on top of the Bots tab (#522).
struct BotPin: SyncedItem, Sendable {
    enum Kind: String, Codable { case bot, group }
    var kind: Kind
    /// A bot's name, or a group's id.
    var name: String
    /// As `BotsEntry.id`: a bot and a group can have one name.
    var id: String { kind.rawValue + "." + name }

    enum CodingKeys: String, CodingKey { case kind = "k", name = "n" }

    static let storageKey = "bots.pins", cloudPrefix = "pin.", cloudOrderPrefix = "pino."
    var cloudFields: [String: String] { ["k": kind.rawValue, "n": name] }
}

extension BotPin {
    init?(cloudFields e: [String: Any]) {
        guard let kind = (e["k"] as? String).flatMap(Kind.init(rawValue:)), let name = e["n"] as? String else { return nil }
        self.init(kind: kind, name: name)
    }
}

extension BotsEntry {
    var pin: BotPin {
        switch self {
        case .bot(let bot): BotPin(kind: .bot, name: bot.name)
        case .group(let room): BotPin(kind: .group, name: room.roomId)
        }
    }

    /// The Bots tab from top to bottom: the faces of the pinned ones, and a row for each of the others. At the accessibility sizes the pinned
    /// ones are rows too, on top. In a search every hit is an ordinary row.
    static func page(_ entries: [BotsEntry], pinned: [BotsEntry], order: [String], search: String, large: Bool) -> (faces: [BotsEntry], rows: [BotsEntry]) {
        guard search.isEmpty else { return ([], rows(entries, order: order, search: search)) }
        let ids = pinned.map(\.id)
        return large ? ([], rows(entries, order: ids + order)) : (pinned, rows(entries, order: order, leavingOut: Set(ids)))
    }
}

/// Each gateway's pins, in the order the person keeps them. On this device in UserDefaults, on the others by `CloudMerge`, as the favourite
/// models. A pin goes only by what a person does: Unpin, or its bot or group is deleted here.
@MainActor @Observable final class BotPins {
    static let shared = BotPins()
    /// Two rows of three.
    static let most = 6

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    private var all: [String: [BotPin]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        all = BotPin.decode(defaults.string(forKey: BotPin.storageKey))
        // The sync writes the same key when another device changed it.
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        var stored = BotPin.decode(defaults.string(forKey: BotPin.storageKey))
        // The demo's stay for the app's run: never stored or synced.
        stored[Self.demo] = all[Self.demo]
        if stored != all { all = stored }
    }

    private static let demo = GatewayConnection.demoID.uuidString

    func list(_ gateway: UUID) -> [BotPin] { all[gateway.uuidString] ?? [] }
    func add(_ pin: BotPin, _ gateway: UUID) { change(gateway) { if !$0.contains(pin) { $0.append(pin) } } }
    func remove(_ pin: BotPin, _ gateway: UUID) { change(gateway) { $0.removeAll { $0 == pin } } }
    func move(_ gateway: UUID, from source: IndexSet, to destination: Int) { change(gateway) { $0.move(fromOffsets: source, toOffset: destination) } }

    /// A bot that was renamed here keeps its place. A pin that a bot of the new name left behind goes.
    func rename(_ old: String, to new: String, _ gateway: UUID) {
        let was = BotPin(kind: .bot, name: old), now = BotPin(kind: .bot, name: new)
        guard was != now, list(gateway).contains(was) else { return }
        change(gateway) { pins in pins.removeAll { $0 == now }; pins = pins.map { $0 == was ? now : $0 } }
    }

    private func change(_ gateway: UUID, _ how: (inout [BotPin]) -> Void) {
        var pins = list(gateway)
        how(&pins)
        guard pins != list(gateway) else { return }
        all[gateway.uuidString] = pins.isEmpty ? nil : pins
        if let s = BotPin.encode(all.filter { $0.key != Self.demo }) { defaults.set(s, forKey: BotPin.storageKey) } else { defaults.removeObject(forKey: BotPin.storageKey) }
    }
}

/// Which of a gateway's pins show now.
struct PinnedNow {
    enum Place: Hashable {
        case here(BotsEntry), archived(BotsEntry)
        /// The gateway has said what it has, and this isn't in it.
        case gone
        /// No answer yet, or not a whole one.
        case notKnown
    }

    let pins: [(pin: BotPin, place: Place)]

    init(_ pins: [BotPin], bots: [ProfileInfo], hasAllBots: Bool, groups: [Room], hasAllGroups: Bool, archived: Set<String>) {
        let entries = Dictionary((bots.map(BotsEntry.bot) + groups.map(BotsEntry.group)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.pins = pins.map { pin in
            guard let entry = entries[pin.id] else { return (pin, (pin.kind == .bot ? hasAllBots : hasAllGroups) ? .gone : .notKnown) }
            return (pin, pin.kind == .group && archived.contains(pin.name) ? .archived(entry) : .here(entry))
        }
    }

    @MainActor init(on runtime: GatewayRuntime) {
        let kept = runtime.botsKept
        self.init(BotPins.shared.list(runtime.connection.id), bots: kept.bots, hasAllBots: runtime.profilesLoaded, groups: kept.groups ?? [],
                  hasAllGroups: kept.hasAllGroups, archived: ChatListPrefs.shared.archivedRooms)
    }

    var shown: [BotsEntry] { pins.compactMap { if case .here(let entry) = $0.place { entry } else { nil } } }
    /// Toward the six. One that's gone or archived doesn't count, one that isn't known does.
    var count: Int { pins.count { switch $0.place { case .here, .notKnown: true; case .gone, .archived: false } } }

    /// `items` with the pinned ones in front, in the pins' order.
    func first<Item>(_ items: [Item], _ entry: (Item) -> BotsEntry) -> [Item] {
        let place = Dictionary(pins.enumerated().map { ($0.element.pin.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { (place[entry($0.element).id] ?? .max, $0.offset) < (place[entry($1.element).id] ?? .max, $1.offset) }.map(\.element)
    }
}
