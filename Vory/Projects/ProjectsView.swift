import SwiftUI
import VoryCore

/// Settings › More › Projects, and Chats › Filters › Manage projects: the gateway's projects for the
/// selected bot. A project is a name over folders on the gateway; a chat is in a project when
/// it works inside one of those folders, so a new chat started in a project begins there.
struct ProjectsView: View {
    let rt: GatewayRuntime?
    /// Shown in Manage projects' sheet (Chats › Filters), not pushed: it keeps its own +.
    var inSheet = false
    /// The bot whose projects these are: the chat list's, for its sheet. Nil: the selected one.
    var bot: String? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.barTab) private var barTab
    @State private var showCreate = false
    @State private var renaming: Asked?
    @State private var newName = ""
    @State private var pendingDelete: Asked?
    @State private var error: String?
    /// Counts the bots and gateways this page has shown: a refusal that comes after the next one isn't said there.
    @State private var turn = 0

    /// The project a question is about, with its bot and its gateway's store as they were when it was asked: the answer
    /// went to the bot selected by then, with the first one's project.
    private struct Asked { let project: Project, bot: String?, store: ProjectsStore }
    /// Whose projects are shown, by name.
    private var owner: String? { bot ?? rt?.selectedProfile }
    /// The same with the gateway: once it changes, what was asked here goes.
    private var whose: [String] { [rt?.connection.id.uuidString ?? "", owner ?? ""] }

    @State private var searchText = ""

    /// The Projects tab's root under the phone's morph bar, which draws the + (and asks for it
    /// by `pageRequest`). Pushed from Settings or in Manage projects' sheet, the page has its own.
    private var barDrawsPlus: Bool { MorphTopBar.active(model) && barTab == .projects }
    /// Pushed (Settings › More › Projects) under the morph bar: the bar draws the + beside its Back, in
    /// the one morph as the page comes in (#435).
    private var pushedUnderBar: Bool { MorphTopBar.active(model) && barTab != .projects && !inSheet }

    /// Over the chat list, with several bots on the gateway: whose projects these are.
    private var heading: String {
        guard inSheet, let rt, rt.profiles.count > 1, let name = owner else { return "Projects" }
        return "\(rt.profiles.first { $0.name == name }?.label ?? name)\u{2019}s projects"
    }

    var body: some View {
        SettingsList {
            SettingsHeaderSection(title: "Projects", symbol: "folder.fill", color: .indigo,
                                  description: "A project is a name over one or more folders on the gateway. Chats that work inside a project's folder belong to it, and a new chat started in a project begins in that folder.")
            if let rt {
                let store = rt.projects
                if store.available == false {
                    Section { Text("This gateway's Hermes has no projects yet. Update Hermes on the gateway to use them.").foregroundStyle(.secondary) }
                } else {
                    if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
                    let open = store.open(for: owner) ?? []
                    Section {
                        if !store.isRead(owner), let why = store.lastError(of: owner) {
                            // This bot's first read failed: why, and a way to ask again. It said "Loading" for good.
                            Text(why).foregroundStyle(.red).font(.footnote)
                            Button("Try Again") { store.requestRefresh(of: owner) }
                                .accessibilityIdentifier("projects.retry")
                        } else if open.isEmpty {
                            // Not read yet isn't the same as having none: a bot just selected is still loading.
                            Text(store.isRead(owner) ? "No projects yet. \(DeviceWords.Tap) + to make one." : "Loading…").foregroundStyle(.secondary)
                        }
                        ForEach(open.filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) }) { p in row(p, store: store) }
                    } header: { Text(heading) } footer: {
                        if !open.isEmpty { Text(DeviceWords.isMac ? "Right-click a project to archive it, edit it or more." : "Swipe a project to archive it. Press and hold for more.") }
                    }
                    let archived = (store.scope(of: owner)?.projects ?? []).filter { $0.isArchived && (searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)) }
                    if !archived.isEmpty {
                        Section("Archived") { ForEach(archived) { p in row(p, store: store) } }
                    }
                }
            } else {
                Section { Text("Connect a gateway first.").foregroundStyle(.secondary) }
            }
        }
        .untitledPage()
        .pageSearchable(text: $searchText, prompt: "Search projects")
        .pageToolbar {
            ToolbarItem(placement: .primaryAction) {
                #if os(iOS)
                if barDrawsPlus || pushedUnderBar { EmptyView() } else {
                Button { showCreate = true } label: { Label("Add project", systemImage: "plus") }
                    .disabled(rt?.projects.available != true)
                    .accessibilityIdentifier("projects.new")
                }
                #else
                Button { showCreate = true } label: { Label("Add project", systemImage: "plus") }
                    .disabled(rt?.projects.available != true)
                    .accessibilityIdentifier("projects.new")
                #endif
            }
        }
        .morphPageActions([MorphPageAction(id: "projects.new", symbol: "plus", label: "Add project",
                                           enabled: rt?.projects.available == true) { showCreate = true }],
                          on: pushedUnderBar)
        .sheet(isPresented: $showCreate) { if let rt { NewProjectSheet(runtime: rt, bot: owner).sheetFrame().withAppModel() } }
        .alert("Rename project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let a = renaming { let name = newName; run { try await a.store.rename(a.project, to: name, profile: a.bot) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Delete project?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let a = pendingDelete { run { try await a.store.delete(a.project, profile: a.bot) } }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { Text("The folders and the chats stay on the gateway. Only the grouping goes.") }
        // Asked by the page itself, also when another bot is selected under it: the runtime's own read then comes only once
        // its socket is up, and one that never comes would leave "Loading" here with nothing said.
        .task(id: whose) { await rt?.projects.refresh(of: owner) }
        .reloadable { await rt?.projects.refresh(of: owner) }
        .onChange(of: whose) { renaming = nil; pendingDelete = nil; showCreate = false; error = nil; turn += 1 }
        .onChange(of: model.pageRequest) { _, r in
            guard barDrawsPlus, let r, r.kind == .projectsNew else { return }
            model.pageRequest = nil; showCreate = true
        }
    }

    private func row(_ p: Project, store: ProjectsStore) -> some View {
        let bot = owner, scope = store.scope(of: bot), active = scope?.activeID == p.id
        let count = scope?.membership.values.filter { $0 == p.id }.count ?? 0
        return HStack(spacing: 12) {
            ProjectIcon(project: p)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name)
                    if active {
                        Text("Active").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.tint.opacity(0.15), in: Capsule())
                    }
                }
                Text(p.startPath ?? "").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            if count > 0 { Text("\(count) \(count == 1 ? "chat" : "chats")").font(.caption).foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button { renaming = Asked(project: p, bot: bot, store: store); newName = p.name } label: { Label("Rename", systemImage: "pencil") }
            if active {
                Button { run { try await store.setActive(nil, profile: bot) } } label: { Label("Clear active", systemImage: "star.slash") }
            } else if !p.isArchived {
                Button { run { try await store.setActive(p, profile: bot) } } label: { Label("Make active", systemImage: "star") }
            }
            if p.isArchived {
                Button { run { try await store.archive(p, restore: true, profile: bot) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
            } else {
                Button { run { try await store.archive(p, profile: bot) } } label: { Label("Archive", systemImage: "archivebox") }
            }
            Button(role: .destructive) { pendingDelete = Asked(project: p, bot: bot, store: store) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { pendingDelete = Asked(project: p, bot: bot, store: store) } label: { Label("Delete", systemImage: "trash") }
            if p.isArchived {
                Button { run { try await store.archive(p, restore: true, profile: bot) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }.tint(.blue)
            } else {
                Button { run { try await store.archive(p, profile: bot) } } label: { Label("Archive", systemImage: "archivebox") }.tint(.orange)
            }
        }
    }

    private func run(_ op: @escaping @MainActor () async throws -> Void) {
        let asked = turn
        Task { @MainActor in
            var why: String?
            do { try await op() } catch { why = error.localizedDescription }
            if turn == asked { error = why }
        }
    }
}

/// The name + folder form. The folder must exist on the gateway machine; a path under the
/// gateway's home is offered as a start.
struct NewProjectSheet: View {
    let runtime: GatewayRuntime
    /// The bot the project is for. Nil: the selected one.
    var bot: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var folder = ""
    @State private var makeActive = false
    @State private var busy = false
    @State private var error: String?

    private var ready: Bool { !busy && !name.trimmingCharacters(in: .whitespaces).isEmpty && !folder.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).textInputAutocapitalization(.words)
                    TextField("Folder on the gateway", text: $folder).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("The folder must already exist on the gateway machine. Chats started in this project work inside it, and the gateway reads the AGENTS.md and project skills it finds there.")
                }
                Section { Toggle("Make it the active project", isOn: $makeActive) } footer: { Text("The active project is where the gateway's own terminal starts.") }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
            .navigationTitle("New Project").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(busy ? "Creating…" : "Create") { Task { await create() } }.disabled(!ready) }
            }
            .onAppear { if folder.isEmpty, let home { folder = (home as NSString).deletingLastPathComponent + "/" } }
        }
    }

    /// The bot's own home on the gateway; the selected bot's when it isn't said.
    private var home: String? {
        let own = bot.flatMap { bot in runtime.profiles.first { $0.name == bot }?.path }
        return own?.isEmpty == false ? own : runtime.profileHome
    }

    private func create() async {
        busy = true; defer { busy = false }
        do {
            try await runtime.projects.create(name: name.trimmingCharacters(in: .whitespaces), folder: folder.trimmingCharacters(in: .whitespaces), makeActive: makeActive, profile: bot)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// The painted folder on project rows: the project's own hue when the gateway set one.
struct ProjectIcon: View {
    let project: Project
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(ProjectChip.color(for: project), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// On a chat row: which project the chat is in.
struct ProjectChip: View {
    let project: Project
    static func color(for p: Project) -> Color { p.hue.map { Color(hue: $0, saturation: 0.55, brightness: 0.78) } ?? .indigo }
    var body: some View {
        let c = Self.color(for: project)
        HStack(spacing: 3) {
            Image(systemName: "folder.fill").font(.system(size: 8))
            Text(project.name).lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(c)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(c.opacity(0.14), in: Capsule())
    }
}
