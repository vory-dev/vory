import SwiftUI
import VoryCore

/// A settings page for the gateway in use. It is given that gateway to read from and save to, and it is made anew when
/// another one comes, so nothing shown, typed or asked for one gateway stays for the next: the bot's name alone doesn't tell
/// them apart, since two gateways can each have a "default". A connection that drops and comes back keeps the page as it is.
struct GatewayPage<Page: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var page: (GatewayRuntime?) -> Page

    var body: some View { page(model.runtime).id(InUse(runtime: model.runtime)) }
}

/// By the runtime and not the saved gateway: one whose address was edited keeps its id and gets a new runtime, while a
/// reconnect keeps the runtime it has.
struct InUse: Hashable {
    let runtime: GatewayRuntime?
    static func == (a: InUse, b: InUse) -> Bool { a.runtime === b.runtime }
    func hash(into hasher: inout Hasher) { hasher.combine(runtime.map(ObjectIdentifier.init)) }
}

/// A settings page for the bot picked on its group of pages (`PageBotPickerSection`), or the bot in use while none is. It is given
/// that bot to read from and save to, and goes by it and never by the one in use.
struct BotPage<Page: View>: View {
    @Environment(AppModel.self) private var model
    private let scope: PageBotScope
    private let page: (PageBot?) -> Page

    init(_ scope: PageBotScope, @ViewBuilder page: @escaping (PageBot?) -> Page) {
        self.scope = scope
        self.page = page
    }

    var body: some View { PageOfBot(bot: model.pageBot(on: scope), page: page) }
}

/// A page made anew when its bot or the gateway changes, as `GatewayPage` is for the gateway: nothing of the last bot's is shown,
/// kept in a field or sent to the next one, and a late answer reaches only the page that asked for it.
struct PageOfBot<Page: View>: View {
    let bot: PageBot?
    @ViewBuilder var page: (PageBot?) -> Page

    var body: some View { page(bot).id(bot) }
}

extension AppModel {
    /// The bot a group of pages is on, where there is a gateway.
    func pageBot(on scope: PageBotScope) -> PageBot? {
        guard let runtime else { return nil }
        return PageBot(runtime: runtime, name: botStore(for: scope).bot(for: runtime))
    }
}

extension View {
    /// For a page pushed from a `GatewayPage`, which shows something of `gateway`: it goes back when another one comes.
    func leaves(with gateway: GatewayRuntime?) -> some View { modifier(LeavesWithGateway(gateway: gateway)) }
    /// For a page pushed from a `BotPage` of this group, which shows something of `bot`: it goes back when the group's bot is
    /// another one, or the gateway is.
    func leaves(with bot: PageBot?, on scope: PageBotScope) -> some View { modifier(LeavesWithPageBot(bot: bot, scope: scope)) }
}

private struct LeavesWithPageBot: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var bot: PageBot?
    var scope: PageBotScope
    func body(content: Content) -> some View {
        // From the start too, as below.
        content.onChange(of: model.pageBot(on: scope) == bot, initial: true) { _, same in if !same { dismiss() } }
    }
}

private struct LeavesWithGateway: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var gateway: GatewayRuntime?
    func body(content: Content) -> some View {
        // From the start too: the gateway can have changed between the tap on the row and the page.
        content.onChange(of: model.runtime === gateway, initial: true) { _, same in if !same { dismiss() } }
    }
}

/// A page that keeps its own work for a gateway, as the Companion's do: made anew when another saved gateway is picked. It goes
/// by the saved gateway, so that signing in to the same one again, which makes a new runtime, doesn't throw away a setup or a
/// restart being waited for. The page is told which one it is for, and works on `AppModel.runtime(of:)` that one.
struct SavedGatewayPage<Page: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var page: (UUID?) -> Page

    var body: some View {
        let gateway = model.store.activeConnectionID
        page(gateway).id(gateway)
    }
}

extension AppModel {
    /// The runtime in use while it is this saved gateway's, else none.
    func runtime(of gateway: UUID?) -> GatewayRuntime? {
        guard let runtime, runtime.connection.id == gateway else { return nil }
        return runtime
    }
}

extension View {
    /// For a page pushed from a `SavedGatewayPage` with its work in hand: it goes back when another saved gateway is picked.
    func leavesWithSavedGateway(_ gateway: UUID?) -> some View { modifier(LeavesWithSavedGateway(gateway: gateway)) }
}

private struct LeavesWithSavedGateway: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gateway: UUID?
    func body(content: Content) -> some View {
        // From the start too, as above.
        content.onChange(of: model.store.activeConnectionID == gateway, initial: true) { _, same in if !same { dismiss() } }
    }
}
