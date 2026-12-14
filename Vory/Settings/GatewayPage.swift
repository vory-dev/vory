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
private struct InUse: Hashable {
    let runtime: GatewayRuntime?
    static func == (a: InUse, b: InUse) -> Bool { a.runtime === b.runtime }
    func hash(into hasher: inout Hasher) { hasher.combine(runtime.map(ObjectIdentifier.init)) }
}

extension View {
    /// For a page pushed from a `GatewayPage`, which shows something of `gateway`: it goes back when another one comes.
    func leaves(with gateway: GatewayRuntime?) -> some View { modifier(LeavesWithGateway(gateway: gateway)) }
}

private struct LeavesWithGateway: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var gateway: GatewayRuntime?
    func body(content: Content) -> some View {
        content.onChange(of: model.runtime === gateway) { _, same in if !same { dismiss() } }
    }
}
