#if os(iOS)
import ActivityKit
#endif
import SwiftUI
import UserNotifications
import VoryCore

/// Whether the system lets Vory show Live Activities; there are none on the Mac.
private var activitiesEnabled: Bool {
    #if os(iOS)
    ActivityAuthorizationInfo().areActivitiesEnabled
    #else
    false
    #endif
}

/// The Status tab and the Mac's Status page: whether each part of Vory is working. In Settings the same rows stand under
/// the gateways (`GatewaysAndStatusView`).
struct StatusView: View {
    @State private var status = StatusReading()

    var body: some View {
        SettingsList {
            SettingsHeaderSection(title: "Status", symbol: "waveform.path.ecg", color: .green, description: "Whether each part of Vory is working right now. \(DeviceWords.Tap) a row for the page that fixes it.")
            StatusSections(status: status)
        }
        .untitledPage()
        .readsStatus(status)
    }
}

/// What Status reads for its page, which keeps it while rows scroll in and out.
@MainActor
@Observable
final class StatusReading {
    fileprivate(set) var setup = PushSetupModel()
    fileprivate(set) var activitiesAllowed = activitiesEnabled
    /// The gateway form for signing in, as a sheet on the Mac.
    fileprivate var signingIn = false
}

extension View {
    /// For the page `StatusSections` stands on: reads what it shows, as the page comes up and for each new connection.
    @ViewBuilder func readsStatus(_ status: StatusReading?) -> some View {
        if let status { modifier(ReadsStatus(status: status)) } else { self }
    }
}

private struct ReadsStatus: ViewModifier {
    @Environment(AppModel.self) private var model
    let status: StatusReading

    func body(content: Content) -> some View {
        content
            .task { await model.push.refreshAuthorization(); status.activitiesAllowed = activitiesEnabled }
            // Read anew for each connection, while the page and what is open on top of it stay. A check still on its way for the
            // last one answers into the setup that is gone.
            .onChange(of: InUse(runtime: model.runtime)) { _, _ in status.setup = PushSetupModel() }
            .reads(status.setup, from: model.runtime, onlyChecks: true)
            .reloadable { if let rt = model.runtime { await status.setup.checkCompanion(runtime: rt) }; await model.push.refreshAuthorization() }
            #if os(macOS)
            .onChange(of: model.store.activeConnectionID) { _, _ in status.signingIn = false }
            #endif
    }
}

/// In plain words, whether each part of Vory is working: the gateway, the sign-in, the Companion, notifications, the Live
/// Activity and approval requests. Green is fine, orange needs a look, red is broken. Each row opens the page that fixes it.
struct StatusSections: View {
    @Environment(AppModel.self) private var model
    let status: StatusReading
    /// Under the list of gateways, the gateway's row has nowhere else to go.
    var underGateways = false
    private var setup: PushSetupModel { status.setup }
    private var activitiesAllowed: Bool { status.activitiesAllowed }

    enum Light { case good, warn, bad, off
        var color: Color { switch self { case .good: .green; case .warn: .orange; case .bad: .red; case .off: .secondary } }
    }

    var body: some View {
        let push = model.push
        Section {
            if let rt = model.runtime {
                let s = rt.socketState
                gatewayRow(light: s.isOpen ? .good : (isFailed(s) ? .bad : .warn),
                           detail: s.isOpen ? "Connected to \(rt.connection.name)" : gatewayDetail(s, rt))
                // No sign-in for the demo (#494): it has none, and its form could remember one under the demo's id.
                if !rt.isEphemeral {
                #if os(macOS)
                // A sheet on the Mac, as the sidebar's gateway opens it.
                Button { status.signingIn = true } label: { HStack { rowLabel("Sign-in", light: signInLight(s), detail: signInDetail(s, rt)); Spacer(); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sign-in: \(signInDetail(s, rt))").accessibilityIdentifier("status.signIn")
                    .sheet(isPresented: Bindable(status).signingIn) { GatewayFormSheet(existing: rt.connection).withAppModel() }
                #else
                row("Sign-in", light: signInLight(s), detail: signInDetail(s, rt)) { GatewayFormView(existing: rt.connection).id(rt.connection.id).pushedPage(keepsOwnBar: true) }
                #endif
                }
            } else {
                gatewayRow(light: .off, detail: model.activationError ?? "No gateway connected")
            }
        } header: { Text("Connection") }

        Section {
            if model.runtime != nil {
                row("Companion", light: companionLight, detail: companionDetail) { CompanionView() }
                row("Approval requests", light: approvalsLight, detail: approvalsDetail) { CompanionView() }
            } else {
                row("Companion", light: .off, detail: "Connect a gateway first") { CompanionView() }
            }
        } header: { Text("On the gateway") } footer: {
            Text("The Companion is the plugin on your gateway that sends notifications\(DeviceWords.isMac ? " and approval cards" : ", approval cards and the Live Activity") while Vory is closed.")
        }

        Section {
            row("Notifications", light: notificationsLight(push), detail: notificationsDetail(push)) { NotificationsView() }
            #if os(iOS)
            row("Live Activity", light: liveActivityLight(push), detail: liveActivityDetail(push)) { NotificationsView() }
            #endif
        } header: { Text("On \(DeviceWords.this)") }

        Section {
            LabeledContent("Vory", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
            LabeledContent("Companion this build ships", value: PushSetupModel.bundledPluginVersion)
            if let v = setup.installedVersion { LabeledContent("Companion on the gateway", value: v) }
        } header: { Text("Versions") }
    }

    @ViewBuilder private func gatewayRow(light: Light, detail: String) -> some View {
        if underGateways {
            rowLabel("Gateway", light: light, detail: detail)
                .accessibilityElement(children: .ignore).accessibilityLabel("Gateway: \(detail)")
        } else {
            row("Gateway", light: light, detail: detail) { GatewaysView() }
        }
    }

    private func row<D: View>(_ title: String, light: Light, detail: String, @ViewBuilder destination: () -> D) -> some View {
        NavigationLink { destination().untitledPage() } label: { rowLabel(title, light: light, detail: detail) }
        .accessibilityLabel("\(title): \(detail)")
    }

    private func rowLabel(_ title: String, light: Light, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(light.color).frame(width: 10, height: 10).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Connection

    private func isFailed(_ s: SocketState) -> Bool {
        if case .failed = s { return true }
        if case .authRejected = s { return true }
        // A restart reads as reconnecting, as the pill shows it: the gateway is coming back.
        if case .unreachable(let problem, _) = s { return problem != .restarting }
        return false
    }
    private func gatewayDetail(_ s: SocketState, _ rt: GatewayRuntime) -> String {
        switch s {
        case .connecting: return "Connecting to \(rt.connection.name)…"
        case .reconnecting(let n, _): return "Lost the connection; trying again (attempt \(n))"
        // A restart says what it is as well as what comes next, as the Chats menu does.
        case .unreachable(.restarting, _): return "\(ConnectProblem.restarting.title). \(ConnectProblem.restarting.detail)"
        case .unreachable(let problem, _): return problem.detail
        case .failed(let why): return "Cannot reach \(rt.connection.name): \(why)"
        case .authRejected: return "\(rt.connection.name) refused the sign-in"
        case .idle: return "Not connected yet"
        case .open: return "Connected"
        }
    }
    private func signInLight(_ s: SocketState) -> Light {
        if case .authRejected = s { return .bad }
        return s.isOpen ? .good : .warn
    }
    private func signInDetail(_ s: SocketState, _ rt: GatewayRuntime) -> String {
        if case .authRejected(let why) = s {
            return ConnectProblem.refusedWords(why: why.isEmpty ? "The gateway rejected the session. Sign in again." : why,
                                               authMode: rt.connection.authMode, refreshRefused: rt.refreshRefused)
        }
        switch rt.connection.authMode {
        case .sessionToken: return "Using the gateway's session token"
        case .password: return "Signed in with a username and password"
        case .oauth: return "Signed in with the browser"
        }
    }

    // MARK: Gateway side

    /// Nothing is known yet, which isn't "not installed".
    private var checkingCompanion: Bool { setup.companionCheckedAt == nil }
    private var companionLight: Light {
        if checkingCompanion { return .off }
        if setup.companionCheckError != nil { return .warn }
        guard setup.installedVersion != nil else { return .bad }
        if setup.companionHealthy { return .good }
        return .warn
    }
    private var companionDetail: String { checkingCompanion ? "Checking…" : CompanionStatusLine.of(setup) }
    private var approvalsLight: Light {
        guard let rt = model.runtime else { return .off }
        if rt.serverRequestsAdvertised.isEmpty { return .warn }
        return .good
    }
    private var approvalsDetail: String {
        guard let rt = model.runtime else { return "" }
        if rt.serverRequestsAdvertised.isEmpty { return "The gateway has not agreed to send approval cards on this connection. Reconnect, or update Hermes on the gateway." }
        return rt.serverRequestsReceived == 0 ? "The gateway will send them; none have come yet on this connection" : "\(rt.serverRequestsReceived) received on this connection"
    }

    // MARK: Phone side

    private func notificationsLight(_ push: PushRegistrar) -> Light {
        if !push.notificationsEnabled { return .off }
        if push.authorization == .denied { return .bad }
        if push.authorization == .notDetermined { return .warn }
        if push.registeredAt == nil || push.lastError != nil || push.relayError != nil { return .warn }
        return .good
    }
    private func notificationsDetail(_ push: PushRegistrar) -> String {
        if !push.notificationsEnabled { return "Turned off in \(SettingsPage.notifications.path)" }
        switch push.authorization {
        case .denied: return "Not allowed in \(DeviceWords.settings)"
        case .notDetermined: return "Not asked yet"
        default: break
        }
        if let e = push.relayError ?? push.lastError { return e }
        guard push.registeredAt != nil else { return "Allowed, but \(DeviceWords.this) is not registered with the gateway yet" }
        return PushRelay.isConfigured ? "Allowed and registered with the gateway and the relay" : "Allowed and registered with the gateway"
    }
    private func liveActivityLight(_ push: PushRegistrar) -> Light {
        if !LiveActivityController.isEnabled { return .off }
        if !activitiesAllowed { return .bad }
        return push.pushToStartToken == nil ? .warn : .good
    }
    private func liveActivityDetail(_ push: PushRegistrar) -> String {
        if !LiveActivityController.isEnabled { return "Turned off in \(SettingsPage.notifications.path)" }
        if !activitiesAllowed { return "Not allowed for Vory in Settings" }
        return push.pushToStartToken == nil ? "On. The gateway can update a running one; starting one while Vory is closed is not set up yet on \(DeviceWords.this)" : "On, and the gateway can start one while Vory is closed"
    }
}

/// The Companion row's detail on Status: the first line that holds, read from the setup model.
@MainActor enum CompanionStatusLine {
    static func of(_ setup: PushSetupModel, isDuo: Bool = DuoState.isDuoCurrent) -> String {
        if let e = setup.companionCheckError { return "Could not check: \(e)" }
        guard let v = setup.installedVersion else { return "Not installed. \(SettingsPage.companion.path(isDuo: isDuo)) installs it in one \(DeviceWords.tap)." }
        if setup.companionHealthy { return "Running, version \(v)" }
        // An older script on the gateway's disk is updated first: a restart would only start the old code again.
        if !setup.installedScriptMatches { return "Running an older version than this build ships. Update it from \(SettingsPage.companion.path(isDuo: isDuo))." }
        if setup.needsRestart { return "Installed (\(v)) but the gateway has not restarted with it yet. If this stays, restart the gateway." }
        if setup.heartbeat == nil { return "Installed (\(v)) but it has not reported in. Restart the gateway." }
        return "Installed (\(v)) but its last report is old. Is the gateway running?"
    }
}
