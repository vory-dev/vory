import SwiftUI
import VoryCore

/// Every page of Settings and of More, once: its name, its group, what it opens, and the way to it. Both pages draw their
/// rows from here and the search finds them here. A sentence that sends someone to one of them takes the way from `path`,
/// so it can't name a place the page has left.
enum SettingsPage: String, CaseIterable, Identifiable {
    case gateways
    case projects, cron, kanban, sessions, files
    case plugins, tools, skills, mcp, channels
    case system
    case model, config, env, approvals
    case notifications, haptics, security, icloud, bots, appearance, home, summaries, voice, siri, companion
    case troubleshooting, about

    /// The sections the rows stand in, in their order: More's first, then Settings'. The gateway's page has its own card at
    /// the top of both (`SettingsGatewaySection`), and a row only among what a search finds.
    enum Group: String, CaseIterable, Identifiable {
        case gateway, work, abilities, system, hermes, app, help

        var id: String { rawValue }
        var title: String {
            switch self {
            case .gateway: "Gateway"
            case .work: "Work"
            case .abilities: "Abilities"
            case .system: "System"
            case .hermes: "Hermes setup"
            case .app: "App"
            case .help: "About and help"
            }
        }
        /// The page its rows are on.
        var place: Place {
            switch self {
            case .work, .abilities, .system: .more
            case .gateway, .hermes, .app, .help: .settings
            }
        }
        static func on(_ place: Place) -> [Group] { allCases.filter { $0.place == place && $0 != .gateway } }
    }

    enum Place: String {
        case settings, more
        var title: String { self == .more ? "More" : "Settings" }
        /// The way there.
        var path: String { path(isDuo: false, stockBars: false) }
        func path(isDuo: Bool, stockBars: Bool = StockBars.enabled) -> String {
            if StockBars.usesMore(isDuo: isDuo, enabled: stockBars) { return self == .more ? "More" : "More › Settings" }
            return self == .more ? "Settings › More" : "Settings"
        }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .gateways: .gateway
        case .projects, .cron, .kanban, .sessions, .files: .work
        case .plugins, .tools, .skills, .mcp, .channels: .abilities
        case .system: .system
        case .model, .config, .env, .approvals: .hermes
        case .notifications, .haptics, .security, .icloud, .bots, .appearance, .home, .summaries, .voice, .siri, .companion: .app
        case .troubleshooting, .about: .help
        }
    }

    var place: Place { group.place }

    /// The way to the page on this device, as a sentence says it: "Settings › More › System", or "More › System" with More as the tab.
    var path: String { path(isDuo: DuoState.isDuoCurrent) }

    func path(isDuo: Bool, stockBars: Bool = StockBars.enabled) -> String {
        if StockBars.usesMore(isDuo: isDuo, enabled: stockBars), self == .gateways { return "More › \(title)" }
        return "\(place.path(isDuo: isDuo, stockBars: stockBars)) › \(title)"
    }

    var title: String {
        switch self {
        case .gateways: "Gateways and Status"
        case .projects: "Projects"
        case .cron: "Scheduled Tasks"
        case .kanban: "Board"
        case .sessions: "Sessions"
        case .files: "Files"
        case .plugins: "Plugins"
        case .tools: "Tools"
        case .skills: "Skills"
        case .mcp: "MCP Servers"
        case .channels: "Channels"
        case .system: "System"
        case .model: "Model"
        case .config: "Advanced"
        case .env: "API Keys & Environment"
        case .approvals: "Approval rules"
        case .notifications: "Notifications"
        case .haptics: "Haptics"
        case .security: "Security"
        case .icloud: "iCloud Sync"
        case .bots: "Bots"
        case .appearance: "Appearance"
        case .home: "Home"
        case .summaries: "Vory Summaries"
        case .voice: "Voice"
        case .siri: "Siri"
        case .companion: "Companion"
        case .troubleshooting: "Troubleshooting"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .gateways: "network"
        case .projects: "folder.fill"
        case .cron: "timer"
        case .kanban: "rectangle.split.3x1"
        case .sessions: "list.bullet.rectangle"
        case .files: "doc.fill"
        case .plugins: "puzzlepiece.extension.fill"
        case .tools: "wrench.and.screwdriver"
        case .skills: "sparkles"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .channels: "antenna.radiowaves.left.and.right"
        case .system: "server.rack"
        case .model: "cpu"
        case .config: "slider.horizontal.3"
        case .env: "key.fill"
        case .approvals: "checkmark.shield"
        case .notifications: "bell.badge"
        case .haptics: "hand.tap.fill"
        case .security: "faceid"
        case .icloud: "icloud.fill"
        case .bots: "cloud.fill"
        case .appearance: "circle.lefthalf.filled"
        case .home: "house.fill"
        case .summaries: "sparkles"
        case .voice: "waveform"
        case .siri: "mic.circle.fill"
        case .companion: "puzzlepiece.fill"
        case .troubleshooting: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .projects, .bots: .indigo
        case .gateways, .files, .model, .home, .companion, .about: .blue
        case .plugins, .env, .kanban, .troubleshooting: .orange
        case .config: .gray
        case .tools: .teal
        case .skills, .summaries, .siri: .purple
        case .mcp: .mint
        case .approvals, .security: .green
        case .cron, .voice, .haptics: .pink
        case .sessions, .icloud: .cyan
        case .channels: .brown
        case .system: .secondary
        case .notifications: .red
        case .appearance: .black
        }
    }

    /// What else the search finds it by: the name it had, or a row that moved onto it.
    var otherWords: [String] {
        switch self {
        case .gateways: ["Try the demo"]
        case .config: ["Config"]
        case .approvals: ["Approvals"]
        case .haptics: ["Typing haptics"]
        case .bots: ["Profile"]
        case .troubleshooting: ["Clear cached chats"]
        default: []
        }
    }

    /// Whether it needs a gateway to read from: without one its row is off.
    var needsGateway: Bool {
        switch group {
        case .work, .abilities, .system, .hermes: true
        case .gateway, .app, .help: false
        }
    }

    /// The pages there are here: the Board only where the gateway has its plugin, and haptics only on a device that has them.
    static func shown(board: Bool) -> [SettingsPage] {
        allCases.filter { page in
            switch page {
            case .kanban: board
            case .haptics: !DeviceWords.isMac
            default: true
            }
        }
    }

    static func rows(of group: Group, board: Bool) -> [SettingsPage] { shown(board: board).filter { $0.group == group } }

    static func found(_ text: String, board: Bool) -> [SettingsPage] {
        shown(board: board).filter { page in ([page.title] + page.otherWords).contains { $0.localizedCaseInsensitiveContains(text) } }
    }

    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .gateways: GatewaysAndStatusView()
        case .projects: GatewayPage { ProjectsView(rt: $0) }
        case .cron: GatewayPage { CronView(rt: $0) }
        case .kanban: GatewayPage { KanbanView(rt: $0, embedded: true) }
        case .sessions: BotPage(.more) { SessionsView(bot: $0) }
        case .files: GatewayPage { FilesView(rt: $0, embedded: true) }
        case .plugins: BotPage(.more) { PluginsView(bot: $0) }
        case .tools: BotPage(.more) { ToolsView(bot: $0) }
        case .skills: BotPage(.more) { SkillsView(bot: $0) }
        case .mcp: BotPage(.more) { MCPView(bot: $0) }
        case .channels: BotPage(.more) { ChannelsView(bot: $0) }
        case .system: GatewayPage { SystemView(rt: $0) }
        case .model: BotPage(.hermesSetup) { ModelSettingsView(bot: $0) }
        case .config: BotPage(.hermesSetup) { ConfigFormView(bot: $0) }
        case .env: BotPage(.hermesSetup) { EnvView(bot: $0) }
        case .approvals: ApprovalsView()
        case .notifications: NotificationsView()
        case .haptics: HapticsView()
        case .security: SecurityView()
        case .icloud: CloudSyncView()
        case .bots: BotsSettingsView()
        case .appearance: AppearanceView()
        case .home: HomeSettingsView()
        case .summaries: SummariesSettingsView()
        case .voice: VoiceSettingsView()
        case .siri: SiriSettingsView()
        case .companion: CompanionView()
        case .troubleshooting: TroubleshootingView()
        case .about: AboutView()
        }
    }
}

/// A page's row, the same on Settings, on More and among what a search finds.
struct SettingsPageRow: View {
    @Environment(AppModel.self) private var model
    let page: SettingsPage
    /// Among what a search finds, where both pages' rows stand together, it says which one it is from.
    var saysPlace = false

    var body: some View {
        NavigationLink { page.destination.untitledPage() } label: {
            if saysPlace {
                LabeledContent { Text(page == .gateways && StockBars.usesMore(isDuo: model.isDuo) ? "More" : page.place.title) } label: { label }
            } else {
                label
            }
        }
        .accessibilityIdentifier("settings.row.\(page.rawValue)")
        .disabled(page.needsGateway && model.runtime == nil)
    }

    private var label: some View {
        HStack {
            SettingsLabel(page.title, page.symbol, page.color)
            if page == .companion, model.companionUpdateAvailable {
                Spacer(minLength: 8)
                CountBadge(1)
            }
        }
    }
}

/// The groups of one of the two pages, each a section of rows.
struct SettingsPageGroups: View {
    @Environment(AppModel.self) private var model
    let place: SettingsPage.Place

    var body: some View {
        ForEach(SettingsPage.Group.on(place)) { group in
            Section(group.title) {
                ForEach(SettingsPage.rows(of: group, board: model.runtime?.kanban.isPresent == true)) { SettingsPageRow(page: $0) }
            }
        }
    }
}

/// What a search on Settings or on More finds: the pages of both, so nobody has to know where one is.
struct SettingsSearchResults: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        let found = SettingsPage.found(text, board: model.runtime?.kanban.isPresent == true)
        Section {
            if found.isEmpty {
                ContentUnavailableView.search(text: text).listRowBackground(Color.clear)
            } else {
                ForEach(found) { SettingsPageRow(page: $0, saysPlace: true) }
            }
        }
    }
}

/// Settings › More (or the More tab's first page on the iPhone Duo): the gateway's own pages, what the bots work on
/// and what they can do. Settings keeps how Hermes and the app are set up.
struct MoreView: View {
    var asRoot = false
    @State private var search = ""
    @State private var searchPresented = false
    /// No page is open over this one.
    @State private var inFront = false

    var body: some View {
        let list = SettingsList {
            if search.isEmpty {
                if !asRoot {
                    SettingsHeaderSection(title: "More", symbol: "ellipsis", color: .gray, description: "What your bots work on, what they can do, and the machine they run on.")
                }
                SettingsAttentionSection()
                if asRoot { SettingsCompanionCard() }
                SettingsGatewaySection(on: .more)
                if asRoot {
                    Section {
                        NavigationLink { SettingsView(asRoot: false).pushedPage() } label: { SettingsLabel("Settings", "gear", .gray) }
                            .accessibilityIdentifier("more.row.settings")
                    }
                }
                SettingsPageGroups(place: .more)
            } else {
                SettingsSearchResults(text: search)
            }
        }
        .pageSearchable(text: $search, isPresented: $searchPresented, prompt: "Search More and Settings", always: !asRoot)
        .onAppear { inFront = true }
        .onDisappear { inFront = false }
        // The Duo's Search, for the Settings tab.
        .onChange(of: DuoState.shared.tabSearchRequest?.id) { _, _ in
            guard inFront, DuoState.shared.tabSearchRequest?.tab == .settings else { return }
            DuoState.shared.tabSearchRequest = nil
            searchPresented = true
        }
        if asRoot {
            list
                .navigationTitle("More")
                .tabRoot(.settings)
                .background(InteractivePopEnabler())
        } else {
            list
        }
    }
}

/// Settings › Haptics: what Vory lets the phone's taptic engine do.
struct HapticsView: View {
    @AppStorage("hapticsEnabled") private var haptics = true
    @AppStorage(TypingHaptics.key) private var typingHaptics = false

    var body: some View {
        SettingsList {
            SettingsHeaderSection(title: "Haptics", symbol: "hand.tap.fill", color: .pink, description: "The ticks and taps you feel while you use Vory.")
            Section {
                Toggle("Haptics", isOn: $haptics)
                Toggle(isOn: $typingHaptics) {
                    HStack(spacing: 6) {
                        Text("Typing haptics")
                        Text("BETA").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.vory.opacity(0.15))).foregroundStyle(Color.vory)
                    }
                }
                .disabled(!haptics)
            } footer: {
                Text("Typing haptics: a soft tick under your thumb as the reply's text arrives, for the chat on screen. Beta.")
            }
        }
    }
}
