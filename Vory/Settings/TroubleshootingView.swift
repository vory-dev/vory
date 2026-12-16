import SwiftUI
import VoryCore

/// What to check when connecting, signing in, the Companion or notifications go wrong. Plain
/// lists, one section per symptom, written for someone standing at a gateway they run themselves.
struct TroubleshootingView: View {
    /// What a test build adds at the foot of the page, in order (`TestBuild`): every row on the one flag
    /// (`AppModel.testBuild`), none on any other build.
    enum TestBuildRow: CaseIterable { case replayTour, screenLayout }
    static func testBuildRows(testBuild: Bool) -> [TestBuildRow] { testBuild ? TestBuildRow.allCases : [] }

    @Environment(AppModel.self) private var model
    private struct Topic: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let checks: [String]
    }

    private var topics: [Topic] { [
        Topic(id: "connect", title: "The connection test stops", symbol: "wifi.exclamationmark", checks: [
            "Open the same URL in Safari on \(DeviceWords.this). If the Hermes dashboard does not load there, the \(DeviceWords.kind) cannot reach the gateway and the app cannot either.",
            "Use the dashboard's address (hermes serve, port 9119 unless you changed it), not a chat web UI or an SSH app.",
            "At home or on a tailnet the address is plain http. Type http:// yourself if the form guessed https, or https:// if you put a certificate in front.",
            "Tailscale: the Tailscale app on \(DeviceWords.this) must be connected, and the gateway machine must be on the same tailnet.",
            "Behind a reverse proxy: put the proxy's path in Path prefix (for example /hermes), and make sure the proxy passes WebSocket upgrades through.",
            "Cloudflare Access: always https, with a service token. A browser login for Access cannot be used by the app.",
        ]),
        Topic(id: "signin", title: "Sign-in fails", symbol: "person.badge.key", checks: [
            "Sign in with browser needs a Hermes with native sign-in. If the app says the gateway lacks it, update Hermes on the gateway, or use a session token from the dashboard instead.",
            "Nginx Proxy Manager with Block Common Exploits on used to reject the sign-in request; the app now encodes it fully. If a proxy still answers 403, check its rules for the /api path.",
            "The browser closed without handing the app its code: the gateway's callback must reach \(DeviceWords.this). A dashboard that only listens on the gateway machine cannot call back over the internet.",
            "Username and password only works on a gateway that offers password sign-in. A browser-only gateway says so in the test; use the browser there.",
            "Session token: copy HERMES_DASHBOARD_SESSION_TOKEN from the gateway's environment, or after a Hermes update, the token in ~/.hermes/webapp/session-token on the gateway machine. It is refused when the gateway has its auth gate on.",
        ]),
        Topic(id: "companion", title: "The Companion will not install or restart", symbol: "puzzlepiece.extension", checks: [
            "Install writes files through the dashboard's file API. If it fails, the signed-in account needs permission to write under the profile's home.",
            "Restart reports through the dashboard that is restarting, so its status often never comes back. The app watches for the Companion's first heartbeat instead; give it two minutes.",
            "If the restart says the session expired, the app renews it once and tries again. If it still fails, sign in again from the card; if \(SettingsPage.companion.path) already shows it running, the restart happened.",
            "After a restart, the gateway must be able to start the plugin: run hermes serve by hand once and read its output if the Companion never reports in.",
            "Update the Companion from \(SettingsPage.companion.path) › Software Update whenever a build asks for it; old versions miss newer features.",
            "After a Hermes update, sign in again here first. Then, in \(SettingsPage.companion.path), sign the companion in again if it has its own sign-in, and install it again.",
        ]),
        Topic(id: "push", title: DeviceWords.isMac ? "No notifications" : "No notifications or Live Activity", symbol: "bell.slash", checks: [
            "\(SettingsPage.companion.path) › This device must show the relay registered and the device file published. Register again if either is missing.",
            "\(DeviceWords.settings) › Notifications › Vory must allow alerts\(!DeviceWords.isMac ? ", and Live Activities must be on" : "").",
            "The Companion sends only for chats it mirrors: it attaches to running sessions when they start, so a turn already running when it was installed will not report.",
            "Focus modes and Notification Summary hold alerts back; check the Focus that is on.",
            "One device, one registration: signing in on a second one does not stop the first.",
        ]),
        Topic(id: "interrupted", title: "A long task stops with \u{201C}Operation interrupted\u{201D}", symbol: "stop.circle", checks: [
            "The gateway stops a turn when no app has been connected to its chat for a while. " + (DeviceWords.isMac ? "A Mac that sleeps or loses its network drops the connection." : "iOS suspends Vory shortly after it leaves the screen, which drops the connection."),
            "Update Hermes on the gateway (\(SettingsPage.system.path)). Versions since September 2026 leave a turn that is still working alone and only stop one that has done nothing for ten minutes.",
            "On an older Hermes, make it wait longer: \(SettingsPage.system.path) › Keep work running. The dashboard service reads it when it starts, so restart it on the gateway machine afterwards.",
            "\(AwayGrace.envKey) in the gateway's environment wins over that setting. If it is there (\(SettingsPage.env.path)), change or remove it.",
            "Stop, pressed in any app that has the chat open, ends the turn with the same words.",
            "The chat is intact either way. Send a message such as \u{201C}continue\u{201D} and the bot carries on from what it had done.",
        ]),
        Topic(id: "approvals", title: "No approval cards", symbol: "checkmark.shield", checks: [
            "\(SettingsPage.gateways.path) › Approval requests says whether the gateway agreed to send them and how many arrived. If it has not agreed, reconnect, or update Hermes on the gateway.",
            "Only actions the gateway's approval mode holds for a person reach \(DeviceWords.this). In a mode that approves low-risk commands on its own, most turns never ask.",
            "A card answered on another client (the dashboard, a terminal) disappears here too; the first answer wins.",
            DeviceWords.isMac ? "With Confirm from notifications on, an Allow once from a notification opens the chat and asks once more for risky actions. \(SettingsPage.security.path) changes that." : "With Confirm from the Lock Screen on, an Allow once from the Live Activity opens the chat and asks once more for risky actions. \(SettingsPage.security.path) changes that.",
        ]),
    ] }

    var body: some View {
        SettingsList {
            SettingsHeaderSection(title: "Troubleshooting", symbol: "wrench.and.screwdriver", color: .orange, description: "What to check, symptom by symptom. Each item is something to look at on \(DeviceWords.this) or on the gateway machine.")
            // What the system has told Vory about closes and freezes (#668), on every build: kept on this device only.
            Section {
                NavigationLink { HealthReportsView().pushedPage() } label: {
                    Label("Crash and freeze reports", systemImage: "waveform.path.ecg")
                }
                .accessibilityIdentifier("troubleshooting.healthReports")
            }
            Section {
                Button("Clear cached chats") { SessionCache.clearAll(); TranscriptCache.clearAll() }
            } footer: {
                Text("Vory keeps your chat list and recent messages on \(DeviceWords.this) so chats open instantly. Clearing them removes only these copies; your chats stay on the gateway and load again when you open them. A chat that is open now saves again after its next reply.")
            }
            ForEach(topics) { t in
                Section {
                    ForEach(Array(t.checks.enumerated()), id: \.offset) { i, c in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(i + 1)").font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
                            Text(c).font(.subheadline)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Label(t.title, systemImage: t.symbol)
                }
            }
            Section {
                Text("Still stuck? Take a screenshot in the app to send it through TestFlight, or write to matt@vory.dev with what the connection test showed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #if os(iOS)
            // A test build's own rows (`testBuildRows`), all on the one flag; none on the App Store's build.
            ForEach(Self.testBuildRows(testBuild: model.testBuild), id: \.self) { row in
                switch row {
                case .replayTour:
                    // The first launch's tour again (#487): nothing in the app changes.
                    Section {
                        Button { model.replayingTour = true } label: {
                            Label("Replay the welcome tour", systemImage: "sparkles")
                        }
                        .accessibilityHint("Shows the first launch's tour again, over the app as it is.")
                        .accessibilityIdentifier("troubleshooting.replayTour")
                    } footer: {
                        Text("Test builds only. Your gateways, chats and settings stay as they are.")
                    }
                case .screenLayout:
                    // The numbers the layout works from (#516), for a screenshot from a device.
                    Section {
                        NavigationLink { ScreenLayoutView().pushedPage() } label: {
                            Label("Screen layout", systemImage: "ruler")
                        }
                        .accessibilityIdentifier("troubleshooting.screenLayout")
                    } footer: {
                        Text("For testing. Shows how Vory measures this screen. A screenshot of it helps fix layouts on your device.")
                    }
                }
            }
            // What the build check decided and why (#532), on every build but a confirmed App Store install.
            if let line = model.testBuildFlag.last?.reason {
                Section {} footer: {
                    Text(line).accessibilityIdentifier("troubleshooting.buildCheck")
                }
            }
            #endif
        }
        .untitledPage()
        #if os(iOS)
        // Coming here asks again while the answer is still no (#532); the rows and the line above follow its answer.
        .task { await model.testBuildFlag.refresh() }
        #endif
    }
}
