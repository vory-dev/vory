import SwiftUI
import VoryCore

/// What the list on Settings › Bots offers: each bot's sheet and a new bot, for someone who took the Bots tab off the bar. In
/// the demo it only shows the bots, as the Bots page has neither there: the sheet's look editor would write the person's own
/// bot's look (#494).
struct YourBots {
    enum Use { case shown, opens, deleting }
    struct Row: Identifiable {
        let bot: ProfileInfo
        let use: Use
        var id: String { bot.name }
    }
    let rows: [Row]
    let makesNew: Bool
    /// With nothing to show or offer, the section isn't there.
    var isEmpty: Bool { rows.isEmpty && !makesNew }

    /// `isDeleting`: whether the bot's delete is on its way. Its sheet would edit what is going.
    init(_ bots: [ProfileInfo], isEphemeral: Bool, isDeleting: (ProfileInfo) -> Bool) {
        rows = bots.map { Row(bot: $0, use: isEphemeral ? .shown : isDeleting($0) ? .deleting : .opens) }
        makesNew = !isEphemeral
    }
}

/// A bot's sheet, or the one for a new bot, with the gateway it was asked for on (#933).
struct BotSheetAsked: Identifiable {
    let id = UUID()
    /// Nil for a new one.
    let bot: ProfileInfo?
    let runtime: GatewayRuntime
}

struct YourBotsSection: View {
    let runtime: GatewayRuntime
    let glassAll: Bool
    /// The page presents the sheet.
    @Binding var asked: BotSheetAsked?

    var body: some View {
        let list = YourBots(runtime.profiles, isEphemeral: runtime.isEphemeral) { BotDeletes.shared.contains($0.name, on: runtime.connection.id) }
        if !list.isEmpty {
            Section {
                ForEach(list.rows) { row in
                    if row.use == .shown {
                        face(row)
                    } else {
                        Button { asked = BotSheetAsked(bot: row.bot, runtime: runtime) } label: { face(row) }
                            .buttonStyle(.plain)
                            .disabled(row.use == .deleting)
                            .accessibilityIdentifier("settings.bots.bot.\(row.bot.name)")
                    }
                }
                if list.makesNew {
                    Button { asked = BotSheetAsked(bot: nil, runtime: runtime) } label: { Label("New bot", systemImage: "plus") }
                        .accessibilityIdentifier("settings.bots.new")
                }
            } header: { Text("Your bots") } footer: {
                if list.makesNew, !list.rows.isEmpty { Text("\(DeviceWords.Tap) a bot to edit or delete it.") }
            }
        }
    }

    private func face(_ row: YourBots.Row) -> some View {
        HStack(spacing: 12) {
            // The face has a tap of its own; here the tap is the row's.
            BotAvatar(profile: row.bot.name, size: 34).allowsHitTesting(row.use == .shown)
            Text(row.bot.label)
            Spacer()
            if row.use == .deleting { Text("Deleting…").foregroundStyle(.secondary) }
            if glassAll || BotAvatarStore.choice(for: row.bot.name).isGlass { Image(systemName: "sparkles").foregroundStyle(.secondary).accessibilityLabel("Glass") }
        }
        .contentShape(.rect)
    }
}
