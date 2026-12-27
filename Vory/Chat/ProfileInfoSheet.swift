import SwiftUI
import VoryCore

/// Tapping the title pill in a chat opens this: the bot's card (header plus Info), with the
/// chat's own rows when opened from one. The card edits through the dashboard API
/// (`PUT /api/profiles/{name}/description|model|soul`).
struct ProfileInfoSheet: View {
    var chat: ChatSession?
    var profileName: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Opens at the medium height; the tall one is a pull away.
    /// Full height from the start (2026-10-10): at the medium height the sheet's glass let
    /// the thread show through beside the face. Medium stays a drag away.
    @State private var detent: PresentationDetent = .large
    /// "All Models…" from the card's Model menu (#401): opened over the card, as the chat under it cannot while it is up.
    @State private var choosingModel = false

    /// The Context row's value, from the fill the ring draws: "N% of MAX", with "About" for an estimate. None when the
    /// fill is unknown, and the row isn't drawn.
    nonisolated static func contextRowValue(for fill: ContextFill) -> String? {
        guard case .known(let percent, _, let maximum, let estimated) = fill else { return nil }
        let value = "\(percent)% of \(maximum.formatted())"
        return estimated ? "About \(value)" : value
    }

    private var gateway: GatewayRuntime? { Self.gateway(ofChat: chat?.runtime, inUse: model.runtime) }

    /// The gateway the card works on: the one in use, for a card opened without a chat and for a chat of the same saved
    /// gateway. After signing in to that one again the chat still has the runtime from before. With another gateway in use it
    /// stays the chat's own, and the card closes.
    static func gateway(ofChat chat: GatewayRuntime?, inUse: GatewayRuntime?) -> GatewayRuntime? {
        guard let chat else { return inUse }
        return inUse?.connection.id == chat.connection.id ? inUse : chat
    }

    var body: some View {
        NavigationStack {
            #if os(iOS)
            // The card's own round buttons over its header stand in for the bar.
            ProfileCardView(profileName: profileName, runtime: gateway, chat: chat, floatingControls: true, onClose: { dismiss() })
                .toolbar(.hidden, for: .navigationBar)
            #else
            ProfileCardView(profileName: profileName, runtime: gateway, chat: chat)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            #endif
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        // A pick from the card's Model row the gateway asks about is asked here, over the card: the chat under it can't
        // present it. With no chat (a bot's card from the Bots page or a mention), the card holds any question until it closes.
        .modelConfirmationHost(chat, in: .sheet)
        // Up from the chat's face or pill: the face here plays the reaction the sheet covered.
        .background(ArrivalProbe(profile: profileName))
        .onChange(of: model.modelChooser?.id) { _, _ in
            guard let r = model.modelChooser, let chat, r.chat === chat else { return }
            model.modelChooser = nil
            choosingModel = true
        }
        .sheet(isPresented: $choosingModel) { if let chat { ModelChooserSheet(chat: chat).sheetFrame().withAppModel() } }
    }
}

/// What's typed in a bot's editors and not saved. A fold of the Duo makes their pages anew, and the words are there again as the editor is
/// opened (#725). In memory only, by field, gateway and bot, until they're saved or the instructions are left by Back. `over`: the
/// gateway's text as the typing began. An instance is one card's: whether it shows, for the editor over it.
@MainActor final class Unsaved {
    static var words: [String: (typed: String, over: String)] = [:]
    var cardShows = false

    static func key(_ field: String, of bot: String, on runtime: GatewayRuntime?) -> String { [field, runtime?.connection.id.uuidString ?? "", bot].joined(separator: " ") }
    /// Said where words were brought back.
    static func note(_ key: String, now: String, changed: String) -> String? { words[key].map { $0.over == now ? "You have unsaved changes." : changed } }
}

extension View {
    /// `card`: the one under this editor. It shows as the editor goes: that was Back, and the words go too. A swipe back that's let go takes
    /// the card away again, and at a fold it never came. Without one nobody can tell, and the words stay.
    func keepsUnsaved(_ typed: String, over saved: String, as key: String, card: Unsaved? = nil) -> some View {
        onChange(of: typed) { _, typed in Unsaved.words[key] = typed == saved ? nil : (typed: typed, over: Unsaved.words[key]?.over ?? saved) }
            .onDisappear { if card?.cardShows == true { Unsaved.words[key] = nil } }
    }
}

/// The bot's card: a hero header (the face, then the name and description on one card, with
/// round Close and … buttons over it in a sheet), then the Info content: Character, Instructions,
/// Description, Model, the chat's rows when opened from a chat, Show in chats, Home. Built so a
/// row of tabs can go between the header and the content later without redoing the header.
/// Every setting saves as it is changed.
struct ProfileCardView: View {
    var profileName: String
    /// The gateway the card was opened on: it reads from it and saves to it. Once Vory has left it, the card closes, and what
    /// was typed and not saved goes with it (#933): the one in use then can have a bot of the same name.
    @State private var rt: GatewayRuntime?
    var chat: ChatSession? = nil
    /// Round buttons over the header (a sheet); a pushed page keeps the navigation bar's.
    var floatingControls = false
    var onClose: (() -> Void)? = nil
    /// The section on show. This chat from a chat; Look from the Bots page or anywhere else.
    @State private var tab: ProfileTab
    /// How far the card has scrolled up: the band behind the round buttons shows only once
    /// rows have run under them, as the system's scroll edge does; at rest the face is clear.
    @State private var scrolled: CGFloat = 0
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(BotColors.storageKey) private var colorsRaw = ""
    @State private var description = ""
    @State private var unsaved = Unsaved()
    @State private var unsavedNote: String?
    @State private var tint: Color = .accentColor
    @State private var avatar: BotAvatarChoice = .default
    @AppStorage(BotAvatarStore.storageKey) private var avatarsRaw = ""
    /// Read in the header so a name saved in the sheet (#315) redraws it: `label` goes through
    /// `ProfileInfo.ownNames`, which reads this key.
    @AppStorage(BotNames.storageKey) private var namesRaw = ""
    @State private var options: ModelOptionsResult?
    @State private var status: String?
    @State private var loaded = false
    @State private var renaming = false
    /// The bot's own name and title (#315): the header's pencil opens it.
    @State private var editingNames = false
    /// Rename bot… (#315, part two): shown once the gateway says it has the route.
    @State private var renameSupported = false
    @State private var renamingBot = false
    @AppStorage(ChatStyle.showToolCalls) private var showToolCalls = true
    @AppStorage(ChatStyle.showReasoning) private var showReasoning = true
    @AppStorage(ChatStyle.showTurnStats) private var showTurnStats = true
    @AppStorage(ChatStyle.showSystemNotes) private var showSystemNotes = true
    @AppStorage(ChatStyle.showBots) private var showBots = false

    init(profileName: String, runtime: GatewayRuntime?, chat: ChatSession? = nil, floatingControls: Bool = false, onClose: (() -> Void)? = nil) {
        self.profileName = profileName
        _rt = State(initialValue: runtime)
        self.chat = chat
        self.floatingControls = floatingControls
        self.onClose = onClose
        _tab = State(initialValue: chat != nil ? .thisChat : (AppModel.shared.isInDemo ? .instructions : .look))
    }

    /// No Look in the demo (#494): a look edited there, a colour or a photo, went to the person's own bot of the same
    /// name, and to their other devices.
    private var lookShown: Bool { !(rt?.isEphemeral ?? false) }
    private var profile: ProfileInfo? { rt?.profiles.first { $0.name == profileName } }
    private var descriptionKey: String { Unsaved.key("description", of: profileName, on: rt) }
    private var label: String { _ = namesRaw; return profile?.label ?? profileName }
    private var modelLabel: String {
        let s = [profile?.provider, profile?.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
        return s.isEmpty ? "not set" : s
    }
    /// What the header says under the name: the description, or the model until there is one.
    private var headerLine: String {
        let d = (profile?.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty { return d }
        if let m = profile?.model, !m.isEmpty { return m }
        return "No description yet"
    }

    var body: some View {
        SettingsList {
            header
            Section {
                ProfileTabRow(tabs: ProfileTab.available(withChat: chat != nil, look: lookShown), selected: $tab)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            }
            switch tab {
            case .look: if lookShown { lookSections }
            case .instructions: instructionsSections
            case .model: modelSections
            case .thisChat: thisChatSections
            case .display: displaySections
            }
            if let status { Section { Text(status).font(.footnote).foregroundStyle(status.hasPrefix("Saved") ? Color.secondary : Color.red) } }
        }
        .navigationTitle(floatingControls ? "" : label)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scrolled = y }
        // On the card, not its Name row: the … menu over the header asks for it before the
        // list has built that row.
        .sheet(isPresented: $editingNames) {
            BotNameSheet(profileName: profileName, gatewayName: profile?.displayName, gatewayTitle: profile?.botTitle, runtime: rt)
                .sheetFrame()
                .withAppModel()
        }
        .sheet(isPresented: $renaming) {
            if let chat { RenameChatSheet(chat: chat).sheetFrame(.compact).withAppModel() }
        }
        .sheet(isPresented: $renamingBot) {
            // The card is the old name's; it closes with the rename done.
            if let rt {
                BotRenameSheet(profileName: profileName, runtime: rt) { _ in if let onClose { onClose() } else { dismiss() } }
                    .sheetFrame()
                    .withAppModel()
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) { if floatingControls { controlsBand } }
        #endif
        .task {
            guard !loaded else { return }
            loaded = true
            (description, unsavedNote) = (Unsaved.words[descriptionKey]?.typed ?? profile?.description ?? "", Unsaved.note(descriptionKey, now: profile?.description ?? "", changed: "This description changed on the gateway since you started. Saving replaces it."))
            tint = BotColors.color(for: profileName, gateway: rt?.connection.id)
            avatar = BotAvatarStore.choice(for: profileName, gateway: rt?.connection.id)
            if let rt {
                options = try? await rt.api.get("/api/model/options", profile: profileName)
                renameSupported = await BotRename.supported(on: rt.api)
            }
        }
        .keepsUnsaved(description, over: profile?.description ?? "", as: descriptionKey).onAppear { unsaved.cardShows = true }.onDisappear { unsaved.cardShows = false }
        .leaves(with: rt)
    }

    // MARK: The tabs' sections

    /// Look: the shape grid and eyes, the colour row, a photo, Liquid Glass, Reset to default.
    @ViewBuilder private var lookSections: some View {
        Section {
            CreatorStudio(profile: profileName, gateway: rt?.connection.id, choice: $avatar)
                .onChange(of: avatar) { _, c in
                    BotAvatarStore.set(c, for: profileName, gateway: rt?.connection.id)
                    avatarsRaw = String(data: (try? JSONEncoder().encode(BotAvatarStore.stored())) ?? Data(), encoding: .utf8) ?? avatarsRaw
                }
        } footer: { Text("How this bot looks everywhere: chats, \(DeviceWords.isMac ? "the menu bar" : "the Island"), notifications. Stored on this device.") }
    }

    /// Instructions: the SOUL.md page, and the description.
    @ViewBuilder private var instructionsSections: some View {
        Section {
            NavigationLink { SoulEditorView(profileName: profileName, runtime: rt, card: unsaved).pushedPage(keepsOwnBar: true) } label: {
                Label("Instructions (SOUL.md)", systemImage: "doc.text")
            }
        } footer: { Text("The bot's standing instructions. Edits are written to the gateway when you \(DeviceWords.tap) the check mark.") }
        Section {
            TextField("Description", text: $description, axis: .vertical)
                .lineLimit(1...4)
                .onSubmit { Task { await saveDescription() } }
            if let unsavedNote, description != (profile?.description ?? "") { Text(unsavedNote).font(.footnote).foregroundStyle(.secondary) }
            Button("Save description") { Task { await saveDescription() } }
                .disabled(description == (profile?.description ?? ""))
        } header: { Text("Description") } footer: { Text("What other Hermes surfaces show for this bot (and what kanban routing reads).") }
    }

    /// Model: the bot's default model, and its home path last.
    @ViewBuilder private var modelSections: some View {
        Section {
            if let o = options {
                Menu { modelMenuItems(o.providers) } label: { LabeledContent("Default model", value: modelLabel) }
            } else { ProgressView() }
        } footer: { Text("Writes this profile's config.yaml. Running chats keep their own model.") }
        Section {
            // The folder name is the bot's id on the gateway: shown small, changed only through
            // the gateway's own rename (part two), never typed over here.
            LabeledContent("Folder", value: profileName).font(.caption)
            if let p = profile?.path {
                Text(p).font(.caption2.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
            }
            if renameSupported, profile?.isDefault != true {
                Button { renamingBot = true } label: { Label("Rename bot…", systemImage: "folder.badge.gearshape") }
                    .accessibilityHint("Renames the bot's folder on the gateway; the bot restarts")
                    .accessibilityIdentifier("profile.renameBot")
            }
        } header: { Text("Home") } footer: {
            if profile?.isDefault == true { Text("The default bot's folder is fixed; the name above it is the one to change.") }
            else if renameSupported { Text("Renaming the folder restarts the bot; the name above it changes nothing on the gateway.") }
        }
    }

    /// This chat: its name (with the pencil, #286), model and context. Only from a chat.
    @ViewBuilder private var thisChatSections: some View {
        if let chat {
            Section {
                if chat.isKnownBotChat {
                    // It keeps its name.
                    LabeledContent("Name", value: chat.title.isEmpty ? "Untitled" : chat.title)
                } else {
                    Button { renaming = true } label: {
                        LabeledContent("Name") {
                            HStack(spacing: 6) {
                                Text(chat.title.isEmpty ? "Untitled" : chat.title).foregroundStyle(.secondary)
                                Image(systemName: "pencil").foregroundStyle(.tint)
                            }
                        }
                    }
                    .tint(.primary)
                    .accessibilityHint("Renames this chat")
                    .accessibilityIdentifier("profile.rename")
                }
                Menu { ModelMenuContent(chat: chat) } label: {
                    LabeledContent("Model", value: chat.modelName.isEmpty ? "Choose…" : (chat.modelName.split(separator: "/").last.map(String.init) ?? chat.modelName))
                }
                .tint(.primary)
                .accessibilityIdentifier("profile.model")
                if let value = ProfileInfoSheet.contextRowValue(for: chat.contextFill) {
                    LabeledContent("Context", value: value)
                }
            } footer: { Text("The name shows in the chat list and the header. The model is this chat's own.") }
        }
    }

    /// Display: what a chat shows.
    @ViewBuilder private var displaySections: some View {
        Section {
            Toggle("Show tool calls", isOn: $showToolCalls)
            Toggle("Show reasoning", isOn: $showReasoning)
            Toggle("Show tokens per second", isOn: $showTurnStats)
            Toggle("Show system notes", isOn: $showSystemNotes)
            Toggle("Bot beside replies", isOn: $showBots)
        } header: { Text("Show in chats") } footer: { Text("Also under \(SettingsPage.appearance.path).") }
    }

    /// The face, large and centred, then one card with the name and the description under a
    /// hairline. VoiceOver reads the three as one element.
    private var header: some View {
        Section {
            VStack(spacing: 16) {
                BotAvatar(profile: profileName, size: 132, active: true)
                    .padding(.top, floatingControls ? 48 : 6)
                VStack(spacing: 0) {
                    // The name and the title are the bot's to change (#315): a pencil beside
                    // them, like the chat's Name row, opens the sheet. The folder name is
                    // under Model › Home and never changes.
                    Button { editingNames = true } label: {
                        VStack(spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(label)
                                    .font(.title.weight(.bold))
                                    .multilineTextAlignment(.center)
                                Image(systemName: "pencil").font(.body).foregroundStyle(.tint)
                            }
                            if let t = profile?.title {
                                Text(t).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    // The header below is one element for VoiceOver, with this as its action.
                    .focusEffectDisabled()
                    .accessibilityHidden(true)
                    Divider().padding(.horizontal, 16)
                    Text(headerLine)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .frame(maxWidth: .infinity)
                .background(Self.cardFill, in: .rect(cornerRadius: 20))
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label)\(profile?.title.map { ", " + $0 } ?? ""). \(headerLine)")
            // The one element is the way to the name and title editor (#315), on the Mac's
            // accessibility tree and under VoiceOver alike.
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Edit the bot's name and title")
            .accessibilityAction { editingNames = true }
            .accessibilityIdentifier("profile.header")
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    private static var cardFill: Color {
        #if os(iOS)
        Color(.secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    #if os(iOS)
    /// The round buttons on a band of the system's material that fades out under them, so the
    /// card's rows do not show through the circles once it scrolls (the chat header's treatment).
    private var controlsBand: some View {
        // Nothing at rest; the whole band once the header's top has gone 60 pt under the buttons.
        let reveal = min(1, max(0, (scrolled - 20) / 60))
        return controls
            .background(alignment: .top) {
                Rectangle().fill(.regularMaterial)
                    .frame(height: 84)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .ignoresSafeArea()
                    .opacity(reveal)
                    .allowsHitTesting(false)
            }
    }

    /// Round Close on the left and, from a chat, the … menu on the right, over the header.
    private var controls: some View {
        HStack {
            Button { if let onClose { onClose() } else { dismiss() } } label: { circle("xmark") }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("profile.close")
            Spacer()
            // Rename is all it has, and a Bot Chat keeps its name.
            if let chat, !chat.isKnownBotChat {
                Menu {
                    Button { renaming = true } label: { Label("Rename chat", systemImage: "pencil") }
                } label: { circle("ellipsis") }
                .accessibilityLabel("More")
                .accessibilityIdentifier("profile.more")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 12)
    }

    /// A 40 pt glass circle; a solid one under Reduce Transparency.
    @ViewBuilder private func circle(_ symbol: String) -> some View {
        let glyph = Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.primary).frame(width: 40, height: 40).contentShape(.circle)
        if reduceTransparency {
            glyph.background(Circle().fill(Self.cardFill).overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)))
        } else {
            glyph.glassEffect(.regular.interactive(), in: .circle)
        }
    }
    #endif

    @ViewBuilder private func modelMenuItems(_ providers: [ModelProvider]) -> some View {
        ForEach(providers) { p in
            Section(p.name) {
                ForEach(p.models ?? [], id: \.self) { m in
                    Button(m) { Task { await saveModel(provider: p.slug, model: m) } }
                }
            }
        }
    }

    private func saveDescription() async {
        guard let rt else { return }
        do {
            guard try await BotCardSave(bot: profileName, runtime: rt).description(description, inUse: self.model.runtime) else { return }
            (Unsaved.words[descriptionKey], unsavedNote) = (nil, nil)
            await rt.loadProfiles()
            status = "Saved description."
        } catch { status = error.localizedDescription }
    }

    private func saveModel(provider: String, model: String) async {
        guard let rt else { return }
        do {
            guard try await BotCardSave(bot: profileName, runtime: rt).model(model, provider: provider, inUse: self.model.runtime) else { return }
            await rt.loadProfiles()
            status = "Saved model \(model)."
        } catch { status = error.localizedDescription }
    }
}

/// The card's sections, one tab each. More can be added (Documents, Media, Computer) without
/// touching the header or the row.
enum ProfileTab: String, CaseIterable, Identifiable {
    case thisChat, look, instructions, model, display
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thisChat: "This chat"
        case .look: "Look"
        case .instructions: "Instructions"
        case .model: "Model"
        case .display: "Display"
        }
    }
    /// The tabs a card shows: This chat only when it was opened from one; Look only outside the demo (#494).
    static func available(withChat: Bool, look: Bool = true) -> [ProfileTab] {
        let tabs: [ProfileTab] = withChat ? [.thisChat, .look, .instructions, .model, .display] : [.look, .instructions, .model, .display]
        return look ? tabs : tabs.filter { $0 != .look }
    }
    /// Where the arrows go: the tab `delta` places along, held at the ends.
    static func moved(from tab: ProfileTab, by delta: Int, in tabs: [ProfileTab]) -> ProfileTab {
        guard let i = tabs.firstIndex(of: tab) else { return tabs.first ?? tab }
        return tabs[min(max(i + delta, 0), tabs.count - 1)]
    }
}

/// Text tabs with an underline on the chosen one, in a row that scrolls sideways when they do
/// not fit (the largest text sizes). Each tab takes keyboard focus, so Tab reaches them and the
/// arrows move the choice (the Mac, an iPad with a keyboard). VoiceOver reads the row as a tab
/// bar with the chosen tab selected.
struct ProfileTabRow: View {
    var tabs: [ProfileTab]
    @Binding var selected: ProfileTab
    @FocusState private var focused: ProfileTab?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        Button { choose(tab) } label: {
                            VStack(spacing: 6) {
                                Text(tab.title)
                                    .font(.subheadline.weight(selected == tab ? .semibold : .regular))
                                    .foregroundStyle(selected == tab ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .lineLimit(1)
                                    .fixedSize()
                                Capsule().fill(selected == tab ? Color.accentColor : Color.clear).frame(height: 3)
                            }
                            .padding(.horizontal, 14).padding(.top, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .focusable()
                        .focused($focused, equals: tab)
                        .accessibilityAddTraits(selected == tab ? [.isSelected] : [])
                        .accessibilityIdentifier("profile.tab." + tab.rawValue)
                        .id(tab)
                    }
                }
            }
            .onKeyPress(.leftArrow) { move(-1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onChange(of: selected) { _, t in withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(t, anchor: .center) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
        .accessibilityAddTraits(.isTabBar)
        .accessibilityIdentifier("profile.tabs")
    }

    private func choose(_ tab: ProfileTab) {
        withAnimation(.snappy(duration: 0.25)) { selected = tab }
    }

    /// An arrow while a tab has the focus: the choice and the focus move together.
    private func move(_ delta: Int) -> KeyPress.Result {
        guard let f = focused else { return .ignored }
        let next = ProfileTab.moved(from: f, by: delta, in: tabs)
        guard next != f else { return .handled }
        choose(next)
        focused = next
        return .handled
    }
}

/// Full-screen editor for SOUL.md; the check mark writes it back.
struct SoulEditorView: View {
    var profileName: String
    /// The card's gateway. The editor closes with it (#933): the next one's bot of this name never gets these instructions.
    let runtime: GatewayRuntime?
    /// The card it was opened from.
    let card: Unsaved
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var original = ""
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    @State private var note: String?
    private var key: String { Unsaved.key("instructions", of: profileName, on: runtime) }

    var body: some View {
        Group {
            if loading { ProgressView("Loading SOUL.md…") }
            else if model.isInDemo {
                // The demo keeps nothing it is sent (#392): its bot's instructions to read, under the demo's line, and
                // no Save.
                List {
                    DemoReadOnlyNote()
                    Section {
                        Text(text.isEmpty ? "No instructions." : text).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            }
            else {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty { Text("Write the bot's instructions in Markdown…").foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.top, 8).allowsHitTesting(false) }
                    }
            }
        }
        .navigationTitle("SOUL.md")
        .navigationBarTitleDisplayMode(.inline)
        .pageToolbar {
            if !model.isInDemo {
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: { if saving { ProgressView() } else { Image(systemName: "checkmark") } }
                        .disabled(saving || text == original)
                        .accessibilityLabel("Save instructions")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(8) }
            else if let note, text != original { Text(note).font(.footnote).foregroundStyle(.secondary).padding(8) }
        }
        .task {
            guard let runtime else { loading = false; return }
            do {
                let r: JSONValue = try await runtime.api.get("/api/profiles/\(profileName)/soul")
                original = r["content"]?.stringValue ?? ""
            } catch { (self.error, original) = (error.localizedDescription, Unsaved.words[key]?.over ?? original) }
            (text, note) = (Unsaved.words[key]?.typed ?? original, Unsaved.note(key, now: original, changed: "These instructions changed on the gateway since you started. Saving replaces them."))
            loading = false
        }
        .keepsUnsaved(text, over: original, as: key, card: card)
        .leaves(with: runtime)
    }

    private func save() async {
        guard let runtime else { return }
        saving = true; defer { saving = false }
        do {
            guard try await BotCardSave(bot: profileName, runtime: runtime).instructions(text, inUse: model.runtime) else { return }
            Unsaved.words[key] = nil
            original = text
            error = nil
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
