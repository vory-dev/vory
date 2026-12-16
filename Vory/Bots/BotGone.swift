import SwiftUI
import VoryCore

/// A bot on one gateway. By the saved gateway's id and not its runtime: one left and come back to is the same, with a new runtime.
struct BotOnGateway: Hashable {
    let name: String
    let connectionID: UUID
}

/// The deletes on their way, and the bots deleted from here since the app started. A gateway can take ten seconds or more
/// over one: until it has answered, the bot isn't offered for another, and Bots says what is going on.
@MainActor
@Observable
final class BotDeletes {
    static let shared = BotDeletes()
    private var bots: Set<BotOnGateway> = []
    private var deleted: Set<BotOnGateway> = []

    func contains(_ name: String, on connectionID: UUID) -> Bool { bots.contains(BotOnGateway(name: name, connectionID: connectionID)) }
    /// False when that bot's delete is on its way already.
    func start(_ name: String, on connectionID: UUID) -> Bool { bots.insert(BotOnGateway(name: name, connectionID: connectionID)).inserted }
    func end(_ name: String, on connectionID: UUID) { bots.remove(BotOnGateway(name: name, connectionID: connectionID)) }

    func wentThrough(_ name: String, on connectionID: UUID) { deleted.insert(BotOnGateway(name: name, connectionID: connectionID)) }
    /// Whether the pages of `bot` go: it was deleted from here, its gateway is the one in use and has said which bots it has,
    /// and this one isn't among them. One made again under that name, or renamed to it, is, so its pages stay.
    func isGone(_ bot: BotOnGateway, inUse gateway: GatewayRuntime?) -> Bool {
        guard deleted.contains(bot), let gateway, gateway.connection.id == bot.connectionID, gateway.profilesLoaded else { return false }
        return !gateway.profiles.contains { $0.name == bot.name }
    }
    /// What a page that comes up with `gateway` in use shows, for `isGone`. A bot that looks gone then may have been made again
    /// on another device since the list was read, so the gateway is asked once more first.
    func page(of name: String, on gateway: GatewayRuntime) async -> BotOnGateway {
        let bot = BotOnGateway(name: name, connectionID: gateway.connection.id)
        if isGone(bot, inUse: gateway) { await gateway.loadProfiles() }
        return bot
    }
}

extension View {
    /// For a sheet about one bot of the gateway in use, or a page of one over a list: it closes once that bot is deleted, also
    /// when that was while the page or its gateway was away.
    func leaves(withBot bot: String?) -> some View { modifier(LeavesWithBot(bot: bot)) }
    /// For a list whose stack `path` holds one bot's pages (`bot`, until the stack is empty again): back to the list once
    /// that bot is deleted.
    func emptiesStack(_ path: Binding<NavigationPath>, withBot bot: Binding<BotOnGateway?>) -> some View { modifier(EmptiesStackWithBot(path: path, bot: bot)) }
}

private struct LeavesWithBot: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var bot: String?
    /// The gateway in use as the page came up: a bot of the same name on another one isn't this page's.
    @State private var home: UUID?
    /// The bot on that gateway, once `BotDeletes.page` has looked: left before that, it looks again when the gateway is back.
    @State private var page: BotOnGateway?
    private var gone: Bool { page.map { BotDeletes.shared.isGone($0, inUse: model.runtime) } ?? false }
    func body(content: Content) -> some View {
        content
            .task(id: model.runtime?.connection.id) {
                guard page == nil, let bot, let gateway = model.runtime else { return }
                if home == nil { home = gateway.connection.id }
                guard home == gateway.connection.id else { return }
                let asked = await BotDeletes.shared.page(of: bot, on: gateway)
                if !Task.isCancelled { page = asked }
            }
            .onChange(of: gone) { _, gone in if gone { dismiss() } }
    }
}

private struct EmptiesStackWithBot: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var path: NavigationPath
    @Binding var bot: BotOnGateway?
    private var gone: Bool { bot.map { BotDeletes.shared.isGone($0, inUse: model.runtime) } ?? false }
    func body(content: Content) -> some View {
        content
            .onChange(of: path.isEmpty) { _, empty in if empty { bot = nil } }
            // From the start too: the list can have been away with its pages as the bot was deleted.
            .onChange(of: gone, initial: true) { _, gone in if gone { path = NavigationPath() } }
    }
}
