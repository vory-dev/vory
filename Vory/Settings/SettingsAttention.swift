import SwiftUI
import VoryCore

/// Why the Settings tab's badge is lit, and what to do about it (#824). The tab's badge counts these reasons and the
/// top of Settings lists them, each with its action, so the badge and the page always agree: both read `reasons`.
enum SettingsAttention {
    enum Reason: String, Equatable, Identifiable, CaseIterable {
        /// The dashboard runs code older than what is on disk (a 503 "Restart required"); `hermes update` relaunches it.
        case restartNeeded
        /// A newer Companion plugin is waiting under Software Update.
        case companionUpdate

        var id: String { rawValue }
    }

    /// The reasons, the gateway's first.
    static func reasons(restartRequired: Bool, companionUpdate: Bool) -> [Reason] {
        var out: [Reason] = []
        if restartRequired { out.append(.restartNeeded) }
        if companionUpdate { out.append(.companionUpdate) }
        return out
    }

    /// The reasons for the app as it stands.
    @MainActor static func reasons(for model: AppModel) -> [Reason] {
        reasons(restartRequired: model.runtime?.restartRequired != nil, companionUpdate: model.companionUpdateAvailable)
    }
}

/// The top of Settings while its badge is lit: one row per reason, each saying what is wrong and carrying its action.
/// Nothing is drawn when there is nothing to do. The Companion's row needs no gateway: its flag can be set while none is
/// connected, and the badge counts it then too.
struct SettingsAttentionSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmUpdate = false

    var body: some View {
        let reasons = SettingsAttention.reasons(for: model)
        if !reasons.isEmpty {
            Section {
                ForEach(reasons) { reason in
                    switch reason {
                    case .restartNeeded: if let rt = model.runtime { restartRow(rt) }
                    case .companionUpdate: companionRow
                    }
                }
            }
        }
    }

    /// The same words and the same update as the banner over Chats (RestartRequiredBanner).
    private func restartRow(_ rt: GatewayRuntime) -> some View {
        let busy = rt.maintenance.isBusy
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hermes needs a restart").font(.headline)
                    Text("The dashboard is running code older than what is on disk, so the model picker is refused until it relaunches.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
            }
            Button { confirmUpdate = true } label: { Text(busy ? "Updating\u{2026}" : "Update Hermes") }
                .disabled(busy)
                .accessibilityIdentifier("settings.attention.updateHermes")
            if case .failed(let why) = rt.maintenance.phase { Text(why).font(.caption2).foregroundStyle(.red) }
        }
        // One element holding its texts and its button, as the banner is, so the identifier names the row.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hermes needs a restart")
        .accessibilityIdentifier("settings.attention.restartNeeded")
        .alert("Update Hermes?", isPresented: $confirmUpdate) {
            Button("Update", role: .destructive) { Task { await rt.maintenance.update(runtime: rt) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs `hermes update` on the gateway machine and relaunches the dashboard, which clears this. It can take a few minutes; the app reconnects afterward.")
        }
    }

    private var companionRow: some View {
        NavigationLink { SoftwareUpdateView().pushedPage() } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Companion update available").font(.headline)
                    Text("Open Software Update to install it.").font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            }
        }
        .accessibilityIdentifier("settings.attention.companionUpdate")
    }
}
