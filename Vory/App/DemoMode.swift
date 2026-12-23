import Foundation
import Security
import VoryCore

#if DEBUG
/// The demo copy of the app, for recording it: the same debug build under its own bundle id
/// (ending in `.demo`), ad-hoc signed, so it has its own settings and never sees the real
/// app's gateways, chats or iCloud. It is made by `Tools/dev/make-demo-app.sh` (the Mac app) or
/// `Tools/dev/make-demo-app-sim.sh` (the iPhone app, on a simulator).
///
/// Such a copy has no Keychain it may use and no iCloud, so credentials are kept in memory
/// and iCloud is a dictionary. What it shows comes from launch arguments:
///   -vory-demo-gateway <url> <session token> <name>   one saved gateway, connected at launch
///   -vory-demo-cloud <url> <session token> <name>     an iCloud backup to restore from, holding
///                                                     that gateway, a name and a few bot looks
///   -vory-demo-keychain-locked                        every saved-gateway read refused, as on a phone
///                                                     still locked after a restart
///   -vory-demo-biometry yes|no                        Face ID's answer, for the remembered
///                                                     sign-in (a simulator has no Face ID)
/// None of this exists in a release build.
@MainActor
enum DemoMode {
    nonisolated static let isOn = Bundle.main.bundleIdentifier?.hasSuffix(".demo") == true

    /// `-vory-test-keep-arguments`: this launch's arguments, and the settings given with them, are kept for the next launch.
    /// A link that starts the app brings none, so a UI test starts the app once with this, ends it, and opens the link.
    /// Any launch takes what was kept out of the copy's settings before anything else, so it counts for one launch only, and
    /// one that has arguments of its own doesn't use it. `prepare` reads this before the app reads a setting.
    nonisolated private static let launch: (arguments: [String], note: String?) = {
        let own = ProcessInfo.processInfo.arguments
        guard isOn else { return (own, nil) }
        let defaults = UserDefaults.standard, key = "vory.demo.keptArguments", given = UserDefaults.argumentDomain
        let kept = defaults.dictionary(forKey: key)
        defaults.removeObject(forKey: key)
        if own.contains("-vory-demo-gateway") {
            if own.contains("-vory-test-keep-arguments") {
                defaults.set(["arguments": own.filter { $0 != "-vory-test-keep-arguments" }, "settings": defaults.volatileDomain(forName: given)] as [String: Any], forKey: key)
            }
            return (own, nil)
        }
        guard let words = kept?["arguments"] as? [String], let settings = kept?["settings"] as? [String: Any] else { return (own, nil) }
        let all = settings.merging(defaults.volatileDomain(forName: given)) { _, now in now }
        defaults.removeVolatileDomain(forName: given)
        defaults.setVolatileDomain(all, forName: given)
        return (words, defaults.object(forKey: key) == nil ? "arguments kept" : "arguments kept, and still saved")
    }()
    /// What this launch was started with: its own arguments, or the ones kept for it.
    nonisolated static var given: [String] { launch.arguments }

    /// The launch arguments, and for a copy opened from Finder (where arguments cannot be
    /// given: they read as documents to open) the same words from its own settings:
    /// `defaults write com.vorantx.vory.demo vory.demo.launchArgs "-vory-demo-gateway <url> <token> <name>"`.
    static var arguments: [String] {
        let given = Self.given
        guard let saved = UserDefaults.standard.string(forKey: "vory.demo.launchArgs"), !given.contains("-vory-demo-gateway") else { return given }
        return given + saved.split(separator: " ").map(String.init)
    }

    private static func values(after flag: String) -> (url: String, token: String, name: String)? {
        let args = arguments
        guard let i = args.firstIndex(of: flag), i + 3 < args.count else { return nil }
        return (args[i + 1], args[i + 2], args[i + 3])
    }

    /// First thing at launch, before anything reads the Keychain.
    static func prepare() {
        guard isOn else { return }
        if let note = launch.note { ChatPathProbe.shared.note(note) }
        Keychain.memoryOnly = true
        // `-vory-demo-keychain-locked`: every saved-gateway read answers as a phone still locked after a restart does,
        // so the app opens on the screen that waits for the unlock (its accessibility audit).
        if arguments.contains("-vory-demo-keychain-locked") { Keychain.forcedReadStatus = errSecInteractionNotAllowed }
        seedCloudGateway()
    }

    /// The gateway named on the command line, saved (in memory) and made the one in use.
    static func addGateway(to store: ConnectionStore) {
        guard isOn, let g = values(after: "-vory-demo-gateway"), let url = try? GatewayURL.normalize(g.url) else { return }
        var conn = GatewayConnection(name: g.name, gateway: url, authMode: .sessionToken)
        conn.connectionKind = "local"
        let args = arguments
        // `-vory-demo-backup <url>`: the gateway with a backup address (#283), for a cold launch
        // with the first address down (the demo's gateways are re-added at every launch).
        if let i = args.firstIndex(of: "-vory-demo-backup"), args.indices.contains(i + 1) { conn.alternate = try? GatewayURL.normalize(args[i + 1]) }
        // `-vory-demo-bot <name>`: the bot an installed app comes back to (its saved last bot), so
        // the bot list arriving at launch does not change the selection.
        if let i = args.firstIndex(of: "-vory-demo-bot"), args.indices.contains(i + 1) { conn.lastProfile = args[i + 1] }
        #if DEBUG
        // `-vory-demo-gateway-id <uuid>`: the gateway keeps this id at every launch (the demo's gateways are re-added
        // with a new one each time), so what this device keeps for it is found again after a relaunch.
        if let i = args.firstIndex(of: "-vory-demo-gateway-id"), args.indices.contains(i + 1),
           let id = UUID(uuidString: args[i + 1]) { conn.id = id }
        #endif
        try? store.upsert(conn, secrets: GatewaySecrets(sessionToken: g.token))
        store.activeConnectionID = conn.id
    }

    private static var wasAway = false
    static func leftFront() { wasAway = true }
    /// `-vory-demo-switch-on-return <name>`: back from the background, the saved gateway of this name becomes the one in use,
    /// as one does for a chat handed over from it: another gateway picked while a page without a tab bar, a form or an
    /// alert is still open.
    static func cameToFront(_ model: AppModel) {
        guard isOn, wasAway else { return }
        wasAway = false
        let args = arguments
        guard let i = args.firstIndex(of: "-vory-demo-switch-on-return"), args.indices.contains(i + 1),
              let other = model.store.connections.first(where: { $0.name == args[i + 1] }), other.id != model.store.activeConnectionID else { return }
        Task { await model.activate(other) }
    }

    /// `-vory-demo-upload <name>`: what Files' Upload sends in place of the system's picker, a small made-up file of this name.
    static func uploadFile() -> URL? {
        let args = arguments
        guard isOn, let i = args.firstIndex(of: "-vory-demo-upload"), args.indices.contains(i + 1) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(args[i + 1])
        do { try Data("made up for a test".utf8).write(to: file) } catch { return nil }
        return file
    }

    /// The stand-in for iCloud: empty, or holding a backup made "on another device".
    static let cloud: MemoryCloudStore? = {
        guard isOn else { return nil }
        let store = MemoryCloudStore()
        guard values(after: "-vory-demo-cloud") != nil else { return store }
        let t = Date().timeIntervalSince1970 - 3 * 3600
        let settings: [(String, Any)] = [(CloudMerge.nameKey, "Sam"), ("colorSchemePreference", "dark")]
        for (key, value) in settings { store.values[CloudMerge.settingPrefix + key] = ["v": value, "t": t] }
        for (bot, hex, look) in [("default", "#3B7BFF", "studio:cloud:classic"), ("work", "#30D158", "studio:blob:curious")] {
            store.values[CloudMerge.lookKey(bot)] = ["n": bot, "hex": hex, "avatar": look, "t": t]
        }
        // The backup was made on the other kind of device: the Mac restores what the iPhone
        // saved, and the iPhone what the Mac saved.
        #if os(macOS)
        let other = "Sam\u{2019}s iPhone"
        #else
        let other = "Sam\u{2019}s Mac"
        #endif
        store.values[CloudMerge.devicePrefix + "demo-other"] = ["name": other, "t": t]
        return store
    }()

    /// The gateway list iCloud Keychain would carry, for the restore.
    private static func seedCloudGateway() {
        guard let g = values(after: "-vory-demo-cloud"), let url = try? GatewayURL.normalize(g.url) else { return }
        var conn = GatewayConnection(name: g.name, gateway: url, authMode: .sessionToken)
        conn.connectionKind = "local"
        let file = CloudGatewayFile(gateways: [CloudGateway(connection: conn, sessionToken: g.token, access: CloudflareAccess(), updatedAt: Date().timeIntervalSince1970 - 3 * 3600)])
        if let data = try? JSONEncoder().encode(file) { try? Keychain.setSynced(data, account: CloudGateways.account) }
    }
}
#endif
