import SwiftUI
import VoryCore

extension ChatSession {
    /// The gateway's model list (`/api/model/options`), as the model menu, the model page and the
    /// composer's "/model " chooser all read it. `refresh` asks the gateway to look again. It is
    /// this chat's bot's list (the gateway lists each bot's own providers and keys), not the bot
    /// selected at the time: after a switch elsewhere, a pick sent another bot's provider to
    /// this chat.
    func modelOptions(refresh: Bool = false) async throws -> ModelOptionsResult {
        let key = modelOptionsCacheKey
        if !refresh, let cached = ModelOptionsCache.results[key] { return cached }
        let q = refresh ? [URLQueryItem(name: "refresh", value: "true")] : []
        let result: ModelOptionsResult = try await runtime.api.get("/api/model/options", query: q, profile: Self.modelOptionsProfile(chat: profile, selected: runtime.selectedProfile))
        ModelOptionsCache.results[key] = result
        return result
    }

    /// The list already fetched for this chat's bot, if any (the model menu opens with it).
    var cachedModelOptions: ModelOptionsResult? { ModelOptionsCache.results[modelOptionsCacheKey] }

    /// Fetches the list ahead of the first open of the model menu, quietly: the menu used to
    /// load it on its first open and rebuild itself while it opened (2026-10-11: "load
    /// the stuff behind the model chip so it doesn't look weird on first open").
    func warmModelOptions() async {
        guard cachedModelOptions == nil else { return }
        _ = try? await modelOptions()
    }

    private var modelOptionsCacheKey: String {
        "\(ObjectIdentifier(runtime).hashValue)|\(Self.modelOptionsProfile(chat: profile, selected: runtime.selectedProfile) ?? "")"
    }

    /// The bot whose model list a chat reads: its own, or the selected one for a chat that has
    /// none recorded.
    nonisolated static func modelOptionsProfile(chat: String?, selected: String?) -> String? {
        chat ?? selected
    }
}

/// The model lists fetched this run, one per gateway and bot, shared by the model menu, the
/// model page and the "/model " chooser. "Refresh models" asks the gateway again.
@MainActor enum ModelOptionsCache {
    static var results: [String: ModelOptionsResult] = [:]
}

extension ModelOptionsResult {
    /// Providers the gateway can use first, then by name: the order every model list shows.
    var sortedProviders: [ModelProvider] {
        providers.sorted { ($0.authenticated ?? false ? 0 : 1, $0.name) < ($1.authenticated ?? false ? 0 : 1, $1.name) }
    }
}

/// Stock Menu listing models by provider. Mid-chat switches are session-scoped (`config.set model --session`).
struct ModelPickerMenu: View {
    @Bindable var chat: ChatSession
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Menu {
            ModelMenuContent(chat: chat)
        } label: {
            if sizeClass == .compact {
                Image(systemName: "cpu")
            } else {
                Label(chat.modelName.isEmpty ? "Model" : shortModel(chat.modelName), systemImage: "cpu")
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Model: \(chat.modelName)")
    }

    private func shortModel(_ m: String) -> String {
        let last = m.split(separator: "/").last.map(String.init) ?? m
        return last.count > 22 ? String(last.prefix(21)) + "…" : last
    }
}

/// The menu items themselves, so they can be a top-level menu or a submenu of the chat's … menu.
/// The person's favourite models for this gateway come first, then "All Models…" (the whole list, searchable:
/// ModelChooserSheet), then each provider's featured models (#401).
struct ModelMenuContent: View {
    @Bindable var chat: ChatSession
    @State private var options: ModelOptionsResult?
    @State private var loading = false
    @State private var error: String?
    @State private var favourites = FavouriteModels.shared

    init(chat: ChatSession) {
        self.chat = chat
        // Opens with the list already fetched for this bot (warmed when the chat opened).
        _options = State(initialValue: chat.cachedModelOptions)
    }

    /// The newest list fetched for this chat's bot (the model list's pull to refresh updates it too), else this menu's own.
    private var shown: ModelOptionsResult? { chat.cachedModelOptions ?? options }

    var body: some View {
        Group {
            let options = shown
            let favs = favourites.list(chat.runtime.connection.id)
            if !favs.isEmpty {
                Section("Favorites") {
                    ForEach(favs) { f in favouriteItem(f) }
                }
            }
            // The menu closes as this is picked; the chat's page (or the bot card over it) opens the list.
            Button { Perf.stamp("models: All Models… picked"); AppModel.shared.modelChooser = ModelChooserRequest(chat: chat) } label: { MenuLabel("All Models…", systemImage: "magnifyingglass") }
                .accessibilityIdentifier("models.all")
            if let options {
                ForEach(options.sortedProviders) { p in
                    Section(p.name + (p.authenticated == false ? " (no key)" : p.warning != nil ? " (needs setup)" : "")) {
                        if let w = p.warning, !w.isEmpty { Text(w) }
                        ForEach(p.featuredModels ?? p.models ?? [], id: \.self) { m in
                            Button { select(provider: p.slug, model: m) } label: {
                                if chat.modelName == m { MenuLabel(m, systemImage: "checkmark") } else { Text(m) }
                            }
                        }
                        if let more = p.models, let featured = p.featuredModels, more.count > featured.count {
                            Menu("All \(more.count) models") {
                                ForEach(more, id: \.self) { m in Button(m) { select(provider: p.slug, model: m) } }
                            }
                        }
                    }
                }
            } else if loading {
                Text("Loading models…")
            } else if let error {
                Text(RestartRequiredCallout.matches(error) ? "Hermes needs a restart — see \(SettingsPage.system.path)" : error)
            }
            Divider()
            // Reasoning effort is its own item in the chat's menu (ReasoningEffortMenu, #301).
            if currentCapabilities?.fast == true {
                Toggle("Fast mode", isOn: Binding(get: { chat.info?.fast ?? false }, set: { v in Task { try? await chat.setFast(v) } }))
            }
            Toggle("YOLO (skip approvals, this session)", isOn: Binding(get: { chat.info?.yolo ?? false }, set: { v in Task { try? await chat.setYolo(v) } }))
            Button { Task { await load(refresh: true) } } label: { MenuLabel("Refresh models", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("models.refresh")
        }
        .task { if options == nil { await load(refresh: false) } }
    }

    /// A favourite: its model, its provider under it, ticked when it is the chat's. One the gateway no longer offers
    /// is shown, and cannot be picked, until it is removed in the list.
    @ViewBuilder private func favouriteItem(_ f: FavouriteModel) -> some View {
        let offered = shown?.offers(f) ?? true
        let provider = shown?.providerName(f.provider) ?? f.provider
        Button { select(provider: f.provider, model: f.model) } label: {
            if chat.modelName == f.model && (chat.providerSlug ?? f.provider) == f.provider { MenuLabel(f.model, systemImage: "checkmark") } else { Text(f.model) }
            Text(offered ? provider : "\(provider) · unavailable")
        }
        .disabled(!offered)
        .accessibilityIdentifier("models.fav.\(f.id)")
    }

    private var currentCapabilities: ModelCapabilities? {
        shown?.providers.first { $0.slug == chat.providerSlug }?.capabilities?[chat.modelName]
    }

    private func load(refresh: Bool) async {
        loading = true; defer { loading = false }
        do {
            options = try await chat.modelOptions(refresh: refresh)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func select(provider: String, model: String) {
        Task {
            do { try await chat.setModel(provider: provider, model: model) }
            catch { chat.banner = error.localizedDescription }
        }
    }
}

/// Reasoning effort as its own item in the chat's … menu, next to Model (#301): the level
/// now, and a short list to pick from. Hidden once the model is known to have no reasoning
/// setting; until the model list has loaded it is offered as is.
enum ReasoningEffort {
    /// The levels every model is offered when the gateway says nothing at all: Hermes's own set
    /// (`VALID_REASONING_EFFORTS`), never just three (#319).
    static let standard = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    /// The known levels, weakest first: the order the list keeps whichever of them appear.
    /// Hermes's own set (`VALID_REASONING_EFFORTS`); a level only a gateway knows goes after.
    static let byStrength = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    /// How a level reads in the menu; the raw value is what the gateway is sent. "xhigh" is
    /// the one that is not a word (#319); the rest are their own name, capitalised.
    static func name(of level: String) -> String {
        let l = level.trimmingCharacters(in: .whitespaces)
        if l == "xhigh" { return "Extra high" }
        return l.prefix(1).uppercased() + l.dropFirst()
    }

    /// The levels to list: the standard three plus whatever the gateway's own config schema
    /// offers for `agent.reasoning_effort`, the known ones by strength (minimal, low, medium,
    /// high, xhigh, max, ultra), any the gateway alone knows after them in its order, without
    /// repeats or the empty "unset" choice. The schema is the only source: Hermes keeps each
    /// model's own `supported_efforts` out of its model options on purpose (the catalogs
    /// under-report levels that work), so the list is the gateway's, not the model's (#319).
    static func levels(offered: [String]?) -> [String] {
        let given = (offered ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let wanted = Set(standard + given)
        var out = byStrength.filter { wanted.contains($0) }
        for g in given where !out.contains(g) { out.append(g) }
        return out
    }

    /// The item's title: the level the chat runs at, or that none is set.
    static func title(current: String?) -> String {
        let c = (current ?? "").trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? "Reasoning: not set" : "Reasoning: \(name(of: c))"
    }

    /// The schema's offered levels, from `GET /api/config/schema`: `fields["agent.reasoning_effort"].options`
    /// when the gateway lists them, else `fields["delegation.reasoning_effort"].options` (the one
    /// reasoning select Hermes's schema carries; `agent.reasoning_effort` is built from the config
    /// with a type but no options, which is what left the menu at three levels, #319), else nil
    /// and the full known set is shown.
    static func offered(in schema: JSONValue) -> [String]? {
        for key in ["agent.reasoning_effort", "delegation.reasoning_effort"] {
            if let o = schema["fields"]?[key]?["options"]?.arrayValue?.compactMap(\.stringValue), !o.isEmpty { return o }
        }
        return nil
    }
}

struct ReasoningEffortMenu: View {
    @Bindable var chat: ChatSession
    @State private var capabilities: ModelCapabilities?
    @State private var offered: [String]?
    @State private var loaded = false

    var body: some View {
        if capabilities?.reasoning != false {
            Menu {
                ForEach(ReasoningEffort.levels(offered: offered), id: \.self) { level in
                    Button {
                        Task {
                            do { try await chat.setReasoning(level) } catch { chat.banner = error.localizedDescription }
                        }
                    } label: {
                        if chat.reasoningEffort == level { MenuLabel(ReasoningEffort.name(of: level), systemImage: "checkmark") } else { Text(ReasoningEffort.name(of: level)) }
                    }
                }
            } label: {
                MenuLabel(ReasoningEffort.title(current: chat.reasoningEffort), systemImage: "brain")
            }
            .accessibilityIdentifier("chat.reasoning")
            .task {
                guard !loaded else { return }
                loaded = true
                if let o = try? await chat.modelOptions() {
                    capabilities = o.providers.first { $0.slug == chat.providerSlug }?.capabilities?[chat.modelName]
                }
                let profile = ChatSession.modelOptionsProfile(chat: chat.profile, selected: chat.runtime.selectedProfile)
                do {
                    let schema: JSONValue = try await chat.runtime.api.get("/api/config/schema", profile: profile)
                    offered = ReasoningEffort.offered(in: schema)
                } catch {
                    // The full known set still shows; the failure is only worth a line in the log.
                    #if DEBUG
                    print("reasoning levels: the config schema could not be read (\(error.localizedDescription)); showing the known set")
                    #endif
                }
            }
        }
    }
}

/// Pure sizing and segment rules for `ContextBreakdownSheet`, kept apart from the view so unit tests cover them directly.
enum ContextPanelLayout {
    struct Summary: Equatable, Sendable {
        var used: Int
        var maximum: Int
        var percent: Int
        var model: String?
        var estimated: Bool
    }

    struct Segment: Identifiable, Equatable, Sendable {
        var id: String
        var label: String
        var tokens: Int
        var share: CGFloat
    }

    nonisolated static let standardPopoverWidth: CGFloat = 340
    nonisolated static let accessibilityPopoverWidth: CGFloat = 380
    nonisolated static let minPopoverHeight: CGFloat = 240
    nonisolated static let maxPopoverHeight: CGFloat = 500
    nonisolated static let maxAccessibilityPopoverHeight: CGFloat = 540
    nonisolated static let minSheetHeight: CGFloat = 280
    /// Caps the fitted sheet high enough for the summary, breakdown, and session cards to sit
    /// completely above the floating sheet's bottom safe area and corner rounding at rest.
    nonisolated static let maxSheetHeight: CGFloat = 680
    /// Local hit-target size for Close and Refresh on iOS. Partial-detent floating sheets
    /// scale content by `(W - 16) / W` on iPhones (e.g. `386 / 402 = 0.9602` on iPhone 17 Pro),
    /// shrinking a 44 pt view to 42.2 pt; 48 pt keeps the visible 44 pt circle intact while
    /// landing at >= 45.9 pt even on 375 pt iPhones.
    nonisolated static let sheetChromeTapSide: CGFloat = 48

    /// True when presented as an anchored popover rather than a bottom sheet:
    /// opened from a ring on macOS or in a regular-width, regular-height iOS window.
    nonisolated static func usePopover(
        asPopover: Bool,
        horizontalCompact: Bool,
        verticalCompact: Bool,
        isMac: Bool
    ) -> Bool {
        guard asPopover else { return false }
        if isMac { return true }
        return !horizontalCompact && !verticalCompact
    }

    nonisolated static func popoverWidth(accessibilityType: Bool) -> CGFloat {
        accessibilityType ? accessibilityPopoverWidth : standardPopoverWidth
    }

    nonisolated static func popoverHeight(forContent height: CGFloat, accessibilityType: Bool = false) -> CGFloat {
        let cap = accessibilityType ? maxAccessibilityPopoverHeight : maxPopoverHeight
        return min(max(height, minPopoverHeight), cap)
    }

    nonisolated static func sheetHeight(forContent height: CGFloat) -> CGFloat {
        min(max(height, minSheetHeight), maxSheetHeight)
    }

    /// The usage summary, built from the chat's fill: the same figures the ring draws, with the same precedence (the
    /// usage, then a breakdown with a window, else nil). Only the model name comes from the breakdown, else the usage,
    /// else the chat's own model.
    nonisolated static func summary(
        fill: ContextFill,
        breakdown: ContextBreakdown?,
        usage: Usage?,
        fallbackModel: String = ""
    ) -> Summary? {
        guard case .known(let percent, let used, let maximum, let estimated) = fill else { return nil }
        let model = (breakdown?.model?.isEmpty == false ? breakdown?.model : nil)
            ?? (usage?.model?.isEmpty == false ? usage?.model : nil)
            ?? (fallbackModel.isEmpty ? nil : fallbackModel)
        return Summary(
            used: used,
            maximum: maximum,
            percent: percent,
            model: model,
            estimated: estimated
        )
    }

    /// Filled categories for the usage bar, skipping "free" and zero-token rows so the empty track shows free space.
    nonisolated static func barSegments(from categories: [ContextCategory], contextMax: Int) -> [Segment] {
        let filled = categories.filter { $0.id != "free" && $0.tokens > 0 }
        guard !filled.isEmpty else { return [] }
        let usedSum = filled.reduce(0) { $0 + $1.tokens }
        let denominator = max(contextMax, usedSum, 1)
        return filled.map { c in
            let share = min(1, max(0, CGFloat(c.tokens) / CGFloat(denominator)))
            return Segment(id: c.id, label: c.label, tokens: c.tokens, share: share)
        }
    }
}

/// Context usage breakdown presented as a floating glass popover anchored to the tapped ring on wide
/// layouts and macOS, or as a fitted bottom sheet on narrow screens and from the chat options menu.
struct ContextBreakdownSheet: View {
    var chat: ChatSession
    var asPopover = false
    /// iOS: whether the view that presents this panel is in a regular-width window, read by that presenter and passed
    /// in. Inside a presented sheet on the iPad the size class can read compact, so the panel doesn't read it for
    /// `stockBar`. Only the More sheet passes it (ConversationView); every other presenter leaves it false.
    var presenterRegularWidth = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .body) private var textClipPad: CGFloat = 2
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    /// The chat's own last breakdown, the one the ring reads too.
    private var breakdown: ContextBreakdown? { chat.contextBreakdownSnapshot }
    @State private var error: String?
    @State private var loading = false
    @State private var headerHeight: CGFloat = 60
    @State private var cardsHeight: CGFloat = 340

    private var isPopover: Bool {
        #if os(macOS)
        ContextPanelLayout.usePopover(
            asPopover: asPopover,
            horizontalCompact: false,
            verticalCompact: false,
            isMac: true
        )
        #else
        ContextPanelLayout.usePopover(
            asPopover: asPopover,
            horizontalCompact: horizontalSizeClass == .compact,
            verticalCompact: verticalSizeClass == .compact,
            isMac: false
        )
        #endif
    }

    /// iOS: true only for the panel the chat's More menu presents as a sheet (`asPopover` false), on an iPad whose
    /// presenter is in a regular-width window (`presenterRegularWidth`, read by the presenter). That sheet alone draws its
    /// title over the sheet's own glass with no card behind it; there the system's inline title and toolbar items replace
    /// the custom header. Every ring path (`asPopover` true, popover or adapted to a sheet), every iPhone and Duo path,
    /// and a compact-width iPad keep the custom header.
    private var stockBar: Bool {
        #if os(iOS)
        !asPopover && UIDevice.current.userInterfaceIdiom == .pad && presenterRegularWidth
        #else
        false
        #endif
    }

    private var totalHeight: CGFloat { headerHeight + cardsHeight }

    private var chromeSide: CGFloat {
        #if os(iOS)
        44
        #else
        30
        #endif
    }

    private var chromeTapSide: CGFloat {
        #if os(iOS)
        ContextPanelLayout.sheetChromeTapSide
        #else
        30
        #endif
    }

    private var chromeInset: CGFloat { (chromeTapSide - chromeSide) / 2 }

    private static var cardFill: Color {
        #if os(iOS)
        Color(.secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    var body: some View {
        let accessibilityType = dynamicTypeSize.isAccessibilitySize
        content
            .frame(
                width: isPopover ? ContextPanelLayout.popoverWidth(accessibilityType: accessibilityType) : nil,
                height: isPopover ? ContextPanelLayout.popoverHeight(forContent: totalHeight, accessibilityType: accessibilityType) : nil
            )
            .frame(maxWidth: isPopover ? nil : .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("context.panel")
            #if os(iOS)
            .presentationCompactAdaptation(horizontal: .sheet, vertical: .sheet)
            .presentationDetents([.height(ContextPanelLayout.sheetHeight(forContent: totalHeight)), .large])
            .presentationDragIndicator(.visible)
            #endif
            .task { await reload() }
    }

    /// iOS: on the stock bar's sheet (`stockBar`), the cards under a stock inline navigation title, close and refresh
    /// in the toolbar, so the system draws the title and its controls with its own contrast handling. Every other path,
    /// the Mac included, keeps `panelStack`.
    @ViewBuilder private var content: some View {
        #if os(iOS)
        if stockBar {
            NavigationStack {
                ScrollView {
                    cards
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                // The bar's height, for the fitted detent (`totalHeight`). A zero read (before the bar is laid out)
                // keeps the last height, so the default 60 stands until the bar is measured.
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { if $0 > 0 { headerHeight = $0 } }
                .navigationTitle("Context")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { stockCloseButton }
                    ToolbarItem(placement: .topBarTrailing) { stockRefreshButton }
                }
            }
        } else {
            panelStack
        }
        #else
        panelStack
        #endif
    }

    private var panelStack: some View {
        VStack(spacing: 0) {
            topBar
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollView {
                cards
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var topBar: some View {
        let accessibilityType = dynamicTypeSize.isAccessibilitySize
        let sheetTopPad: CGFloat = accessibilityType ? 26 : 16
        return GlassEffectContainer(spacing: 12) {
            HStack(alignment: accessibilityType ? .top : .center, spacing: 10) {
                customCloseButton
                panelTextRow(isHeader: true) {
                    Text("Context")
                        .font(.headline)
                }
                customRefreshButton
            }
        }
        .padding(.horizontal, 16 - chromeInset)
        .padding(.top, (isPopover ? 12 : sheetTopPad) - chromeInset)
        .padding(.bottom, max(4, 8 - chromeInset))
    }

    private var customCloseButton: some View {
        Button { dismiss() } label: {
            chromeGlyph("xmark")
                .frame(width: chromeSide, height: chromeSide)
                .modifier(ContextChromeSurface(shape: Circle(), reduceTransparency: reduceTransparency, fill: Self.cardFill))
                .frame(width: chromeTapSide, height: chromeTapSide)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("context.close")
        .accessibilityShowsLargeContentViewer { Label("Close", systemImage: "xmark") }
    }

    private var customRefreshButton: some View {
        Button { Task { await reload() } } label: {
            Group {
                if loading {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else {
                    chromeGlyph("arrow.clockwise")
                }
            }
            .frame(width: chromeSide, height: chromeSide)
            .modifier(ContextChromeSurface(shape: Circle(), reduceTransparency: reduceTransparency, fill: Self.cardFill))
            .frame(width: chromeTapSide, height: chromeTapSide)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .keyboardShortcut("r", modifiers: .command)
        .help("Refresh context usage")
        .accessibilityLabel("Refresh context usage")
        .accessibilityIdentifier("context.refresh")
        .accessibilityShowsLargeContentViewer { Label("Refresh", systemImage: "arrow.clockwise") }
    }

    #if os(iOS)
    /// The system's own close button: its glyph, its label and its toolbar styling.
    private var stockCloseButton: some View {
        Button(role: .close) { dismiss() }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("context.close")
    }

    /// Refresh has no system role: a plain symbol, styled by the toolbar. The label keeps one size while loading (the
    /// arrow stays in place, hidden, under the spinner), so the item doesn't resize between states.
    private var stockRefreshButton: some View {
        Button { Task { await reload() } } label: {
            ZStack {
                Image(systemName: "arrow.clockwise").opacity(loading ? 0 : 1)
                if loading { ProgressView().controlSize(.small).accessibilityHidden(true) }
            }
        }
        .disabled(loading)
        .keyboardShortcut("r", modifiers: .command)
        .help("Refresh context usage")
        .accessibilityLabel("Refresh context usage")
        .accessibilityIdentifier("context.refresh")
        .accessibilityShowsLargeContentViewer { Label("Refresh", systemImage: "arrow.clockwise") }
    }
    #endif

    private var cards: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = ContextPanelLayout.summary(
                fill: chat.contextFill,
                breakdown: breakdown,
                usage: chat.usage,
                fallbackModel: chat.modelName
            ) {
                summaryCard(summary)
            } else if !loading {
                // No figure from any source: said plainly, in place of the summary.
                sectionCard(id: "context.unavailable") {
                    panelTextRow {
                        Text("Context usage isn't available yet.")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                    }
                }
            }
            categoriesSection
            sessionSection
            if let error {
                sectionCard(id: "context.errorCard") {
                    panelTextRow {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(ContextRingStyle.criticalTint)
                    }
                }
            }
        }
    }

    private func summaryCard(_ summary: ContextPanelLayout.Summary) -> some View {
        let segments = breakdown.map {
            ContextPanelLayout.barSegments(from: $0.categories, contextMax: $0.contextMax)
        } ?? []
        return sectionCard(id: "context.summaryCard") {
            VStack(alignment: .leading, spacing: 10) {
                summaryHeader(summary)
                usageBar(segments: segments, fallbackPercent: summary.percent)
                if let model = summary.model {
                    panelTextRow {
                        Text(model)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                }
                if summary.estimated {
                    panelTextRow {
                        Text("Token counts are estimated.")
                            .font(.caption2)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var categoriesSection: some View {
        if let b = breakdown {
            sectionCard(title: "What fills it", id: "context.categoriesCard") {
                VStack(spacing: 0) {
                    ForEach(Array(b.categories.enumerated()), id: \.element.id) { index, c in
                        categoryRow(c)
                        if index < b.categories.count - 1 {
                            Divider().padding(.vertical, 6)
                        }
                    }
                }
            }
        } else if loading {
            sectionCard(title: "What fills it", id: "context.categoriesCard") {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    panelTextRow {
                        Text("Loading breakdown…")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var sessionSection: some View {
        if let u = chat.usage {
            let rows = Self.sessionRows(u)
            if !rows.isEmpty {
                sectionCard(title: "Session", id: "context.sessionCard") {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            metricRow(row.title, value: row.value)
                            if index < rows.count - 1 {
                                Divider().padding(.vertical, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Wraps standalone panel text in a full-width, vertically padded combined row so it grows
    /// cleanly at every Dynamic Type size and its accessibility frame stays larger than its
    /// unscaled font metrics under iPhone partial-detent floating sheet scaling.
    @ViewBuilder private func panelTextRow<Content: View>(
        isHeader: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        let row = HStack(spacing: 0) {
            content()
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, textClipPad)
        .accessibilityElement(children: .combine)
        if isHeader {
            row.accessibilityAddTraits(.isHeader)
        } else {
            row
        }
    }

    private func sectionCard<Content: View>(
        title: String? = nil,
        id: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            if let title {
                panelTextRow(isHeader: true) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Self.cardFill, in: shape)
        .overlay {
            if reduceTransparency {
                shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func summaryHeader(_ s: ContextPanelLayout.Summary) -> some View {
        let tokensLine = s.maximum > 0
            ? "\(s.used.formatted()) of \(s.maximum.formatted()) tokens"
            : "\(s.used.formatted()) tokens"
        let percentLine = "\(s.percent)% used"
        let tint = ContextRingStyle.labelTint(for: s.percent)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(percentLine)
                    .font(.headline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(tokensLine)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tokensLine)
                    .font(.headline)
                    .monospacedDigit()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(percentLine)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func usageBar(segments: [ContextPanelLayout.Segment], fallbackPercent: Int) -> some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                if !segments.isEmpty {
                    let available = max(0, geo.size.width - CGFloat(max(0, segments.count - 1)))
                    ForEach(segments) { s in
                        Rectangle()
                            .fill(color(for: s.id))
                            .frame(width: max(2, available * s.share))
                    }
                } else if fallbackPercent > 0 {
                    let fill = ContextRingStyle.fillFraction(for: fallbackPercent)
                    Rectangle()
                        .fill(barFallbackTint(fallbackPercent))
                        .frame(width: max(2, geo.size.width * fill))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 12)
        .clipShape(.capsule)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func categoryRow(_ c: ContextCategory) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Circle().fill(color(for: c.id)).frame(width: 10, height: 10).accessibilityHidden(true)
                    Text(c.label)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(c.tokens.formatted())
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 8) {
                Circle().fill(color(for: c.id)).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(c.label)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(c.tokens.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func metricRow(_ title: String, value: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(value)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 8) {
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func chromeGlyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityHidden(true)
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        error = nil
        // A gateway that doesn't serve the breakdown returns no error here: the unavailable card says enough.
        let failure = await chat.refreshUsageAndContext()
        guard !Task.isCancelled, let failure, !(failure is CancellationError) else { return }
        self.error = failure.localizedDescription
    }

    private func barFallbackTint(_ pct: Int) -> Color {
        switch ContextRingStyle.level(for: pct) {
        case .critical: return .red
        case .warning: return .orange
        case .quiet: return Color.vory
        }
    }

    private func color(for id: String) -> Color {
        switch id {
        case "system", "system_prompt": return .blue
        case "tools": return .purple
        case "skills": return .teal
        case "memory": return .green
        case "mcp": return .indigo
        case "conversation", "messages": return .orange
        case "free": return Color(.systemFill)
        default: return .gray
        }
    }

    private static func sessionRows(_ u: Usage) -> [(title: String, value: String)] {
        var rows: [(title: String, value: String)] = [
            ("Input tokens", (u.input ?? 0).formatted()),
            ("Output tokens", (u.output ?? 0).formatted()),
        ]
        if let r = u.reasoning, r > 0 { rows.append(("Reasoning tokens", r.formatted())) }
        rows.append(("Model calls", "\(u.calls ?? 0)"))
        if let c = u.compressions, c > 0 { rows.append(("Compressions", "\(c)")) }
        if let p = u.cacheHitPct { rows.append(("Cache hit", "\(p)%")) }
        if let cost = u.costUsd {
            let suffix = u.costStatus == "estimated" ? " (est.)" : ""
            rows.append(("Cost", String(format: "$%.4f%@", cost, suffix)))
        }
        return rows
    }
}

private struct ContextChromeSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var reduceTransparency: Bool
    var fill: Color

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(
                shape.fill(fill).overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            )
        } else {
            content.glassEffect(.regular.interactive(), in: shape)
        }
    }
}

/// The model picker as a page, for where a menu cannot go: a card in the thread, say.
/// Providers the gateway can use come first; the ones without a key or with a warning are
/// marked so nobody picks them blind.
struct ModelSheet: View {
    @Bindable var chat: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var options: ModelOptionsResult?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            SettingsList {
                if let options {
                    ForEach(options.sortedProviders) { p in
                        Section {
                            if let w = p.warning, !w.isEmpty { Text(w).font(.footnote).foregroundStyle(.orange) }
                            ForEach(p.models ?? p.featuredModels ?? [], id: \.self) { m in
                                Button { pick(p.slug, m) } label: {
                                    HStack {
                                        Text(m).foregroundStyle(.primary)
                                        Spacer()
                                        if chat.modelName == m { Image(systemName: "checkmark").foregroundStyle(Color.vory) }
                                    }
                                }
                                .disabled(busy)
                            }
                        } header: {
                            HStack {
                                Text(p.name)
                                if p.authenticated == false { Text("no key").font(.caption2).foregroundStyle(.orange) }
                                else if p.warning != nil { Text("needs setup").font(.caption2).foregroundStyle(.orange) }
                            }
                        }
                    }
                } else if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Model for this chat").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                do { options = try await chat.modelOptions() }
                catch { self.error = error.localizedDescription }
            }
        }
        // A pick the gateway asks about is asked here, over the page: the chat under it can't present it.
        .modelConfirmationHost(chat, in: .sheet, onUse: { dismiss() })
    }

    private func pick(_ provider: String, _ model: String) {
        busy = true
        Task {
            do {
                try await chat.setModel(provider: provider, model: model)
                // The gateway asks first: the page stays for its question. Use closes it; Cancel leaves the list up.
                if chat.pendingModelConfirmation == nil { dismiss() } else { busy = false }
            }
            catch { chat.banner = error.localizedDescription; busy = false }
        }
    }
}
