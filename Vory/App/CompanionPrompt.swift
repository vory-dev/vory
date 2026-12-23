import SwiftUI
import VoryCore

/// Asked once, right after the first gateway connects. Two shapes: a gateway with no Companion
/// yet gets "install now or later"; one that already runs it (set up from another device) only
/// needs notifications allowed here, and the device registers itself from there.
struct CompanionPromptSheet: View {
    /// The Companion's version on the gateway, when one is already installed.
    var found: String?
    var install: () -> Void
    var allow: () -> Void
    var later: () -> Void

    #if os(macOS)
    private static let device = "this Mac"
    private static let pitch = "The Companion is a small plugin on your gateway. With it, replies arrive as notifications and approval cards reach you the moment a bot needs a yes."
    #else
    private static let device = DeviceWords.this
    private static let pitch = "The Companion is a small plugin on your gateway. With it, replies arrive as notifications, a Live Activity follows every turn, and approval cards reach \(DeviceWords.your) the moment a bot needs a yes."
    #endif

    var body: some View {
        FittedSheet { card }
    }

    private var card: some View {
        VStack(spacing: 18) {
            BotFaceView(spec: BotLookSpec.vory, size: 96, active: true)
            if let found {
                Text("The Companion is already here").font(.title2.weight(.bold)).multilineTextAlignment(.center)
                Text("This gateway runs Companion \(found), set up from another device. Allow notifications on \(Self.device) and it will start sending here too; nothing to install.")
                    .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    Button(action: allow) { Text("Allow notifications").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                        .buttonStyle(.glassProminent)
                    Button(action: later) { Text("Not now").font(.subheadline) }
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
                Text("\(SettingsPage.notifications.path) can turn it on later.").font(.caption).foregroundStyle(.tertiary)
            } else {
                Text("Unlock Vory's full potential").font(.title2.weight(.bold)).multilineTextAlignment(.center)
                Text(Self.pitch)
                    .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    Button(action: install) { Text("Install now").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                        .buttonStyle(.glassProminent)
                    Button(action: later) { Text("Later").font(.subheadline) }
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
                Text("Later is fine. \(StockBars.usesMore(isDuo: DuoState.shared.isDuo) ? "More" : "Settings") will remind you.").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 24)
        #if os(macOS)
        .frame(width: 420)
        #else
        .frame(maxWidth: 440)
        #endif
    }

    /// The gateway in use, once it is one of the person's own and has said where its files are. One that has only just been
    /// added needs a moment for both, and the demo it may take the place of has to end first. Up to ten seconds in all, as on
    /// the Mac, and nil after that.
    @MainActor static func gatewayToAsk(_ inUse: () -> GatewayRuntime?, tries: Int = 40, every pause: Duration = .milliseconds(250)) async -> GatewayRuntime? {
        for _ in 0..<tries {
            if let runtime = inUse(), !runtime.isEphemeral, runtime.profileHome != nil { return runtime }
            try? await Task.sleep(for: pause)
        }
        return nil
    }

    /// The Companion's version on the gateway, or nil when it is not installed there. A quick
    /// read of its manifest; the same check Status makes. Throws when the gateway couldn't be read: that is no
    /// reason to offer an install (#901).
    @MainActor static func installedVersion(on runtime: GatewayRuntime) async throws -> String? {
        let probe = PushSetupModel()
        await probe.checkCompanion(runtime: runtime)
        guard probe.companionRead else { throw NotRead() }
        return probe.installedVersion
    }
    struct NotRead: Error {}
}
