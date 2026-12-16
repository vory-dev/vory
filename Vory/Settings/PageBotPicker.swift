import Foundation
import Observation
import SwiftUI
import VoryCore

/// Which pages share a bot choice: More's pages share one for each gateway, and Settings' Hermes setup pages another.
enum PageBotScope: String, Equatable, Sendable, CaseIterable {
    case more
    case hermesSetup
}

/// The bot chosen on a group of pages, kept for each gateway apart from the app's current bot
/// (`GatewayRuntime.selectedProfile`), which it starts from and never changes.
///
/// A choice is checked against the gateway's bots each time it is read, not dropped when the list changes: a rename
/// reloads the list before it says which name became which, and the choice has to be there still to follow it. A bot that
/// was deleted is forgotten: one made later under its name isn't the one that was chosen.
@MainActor
@Observable
final class PageBotStore {
    let scope: PageBotScope
    private var chosenByConnection: [UUID: String] = [:]

    init(scope: PageBotScope, center: NotificationCenter = .default) {
        self.scope = scope
        center.addObserver(forName: .hermesBotRenamed, object: nil, queue: .main) { [weak self] note in
            guard let old = note.userInfo?["old"] as? String, let new = note.userInfo?["new"] as? String,
                  let connectionID = note.userInfo?["connectionID"] as? UUID else { return }
            MainActor.assumeIsolated { self?.renamed(old, to: new, connectionID: connectionID) }
        }
        center.addObserver(forName: .hermesBotDeleted, object: nil, queue: .main) { [weak self] note in
            guard let name = note.userInfo?["name"] as? String, let connectionID = note.userInfo?["connectionID"] as? UUID else { return }
            MainActor.assumeIsolated { self?.deleted(name, connectionID: connectionID) }
        }
    }

    /// The bot a page shows: the one chosen there while the gateway has it, else the app's current bot, else the
    /// gateway's default, else its first. Before the gateway has listed its bots, the choice or the current bot as it is.
    static func resolvedBot(chosen: String?, selectedProfile: String?, profiles: [ProfileInfo]) -> String? {
        let wanted = [chosen, selectedProfile].compactMap { $0 }.filter { !$0.isEmpty }
        if profiles.isEmpty { return wanted.first }
        return wanted.first { name in profiles.contains { $0.name == name } }
            ?? profiles.first { $0.isDefault == true }?.name
            ?? profiles.first?.name
    }

    /// What that bot is called on the page.
    static func resolvedLabel(for bot: String?, profiles: [ProfileInfo]) -> String {
        guard let bot, !bot.isEmpty else { return "default" }
        return profiles.first { $0.name == bot }?.label ?? bot
    }

    func bot(connectionID: UUID, selectedProfile: String?, profiles: [ProfileInfo]) -> String? {
        Self.resolvedBot(chosen: chosenByConnection[connectionID], selectedProfile: selectedProfile, profiles: profiles)
    }

    func bot(for runtime: GatewayRuntime?) -> String? {
        guard let runtime else { return nil }
        return bot(connectionID: runtime.connection.id, selectedProfile: runtime.selectedProfile, profiles: runtime.profiles)
    }

    func label(for runtime: GatewayRuntime?) -> String {
        Self.resolvedLabel(for: bot(for: runtime), profiles: runtime?.profiles ?? [])
    }

    /// The person's choice on a page, for that gateway alone.
    func select(_ bot: String, connectionID: UUID) {
        guard !bot.isEmpty else { return }
        chosenByConnection[connectionID] = bot
    }

    private func renamed(_ old: String, to new: String, connectionID: UUID) {
        guard !new.isEmpty, chosenByConnection[connectionID] == old else { return }
        chosenByConnection[connectionID] = new
    }

    private func deleted(_ name: String, connectionID: UUID) {
        if chosenByConnection[connectionID] == name { chosenByConnection[connectionID] = nil }
    }
}

/// The bot picker at the top of a page that reads or writes one bot. Not shown when the gateway has a single bot.
struct PageBotPickerSection: View {
    var scope: PageBotScope
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(BotColors.storageKey) private var botColorsRaw = ""
    @AppStorage(BotAvatarStore.storageKey) private var botAvatarsRaw = ""
    @AppStorage(BotAvatarStore.glassAllKey) private var glassAll = false
    @ScaledMetric(relativeTo: .body) private var pickerFace: CGFloat = 24

    var body: some View {
        if let rt = model.runtime, rt.profiles.count > 1 {
            let store = model.botStore(for: scope)
            Section {
                Picker("Bot", selection: Binding(
                    get: { store.bot(for: rt) ?? "" },
                    set: { next in
                        guard !next.isEmpty, next != store.bot(for: rt) else { return }
                        store.select(next, connectionID: rt.connection.id)
                        AccessibilityNotification.Announcement("Bot: \(store.label(for: rt))").post()
                    }
                )) {
                    ForEach(rt.profiles) { p in
                        Label { Text(p.label) } icon: { Image(uiImage: BotAvatarImage.cached(profile: p.name, size: pickerFace.rounded(), scheme: colorScheme)).renderingMode(.original) }.tag(p.name)
                    }
                }
                // The menu's icons are rendered images; a new identity redraws them when a look changes.
                .id("page-bot-picker|\(scope.rawValue)|\(rt.connection.id)|\(botColorsRaw)|\(botAvatarsRaw)|\(glassAll)|\(colorScheme == .light)")
                #if os(macOS)
                // The Mac's form shows the title beside the pop-up as separate text.
                .accessibilityLabel("Bot")
                #endif
                .accessibilityIdentifier("page.botPicker")
            }
        }
    }
}
