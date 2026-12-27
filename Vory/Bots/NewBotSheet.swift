import SwiftUI
import VoryCore

/// Creates a bot: a Hermes profile on the gateway (name, description, default model) plus its
/// look from the Creator Studio, kept on this device under the new name.
struct NewBotSheet: View {
    /// The gateway in use as the sheet opened. Once Vory has left it, the sheet closes (#933): the one in use then can have a
    /// bot of the same name.
    @State private var runtime: GatewayRuntime
    /// Set, the sheet edits this bot instead of creating one: description, model and look, with
    /// Delete at the bottom. The name stays, because the gateway has no rename call (a profile
    /// is its folder); the sheet says so.
    var editing: ProfileInfo?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var confirmDelete = false
    @State private var description = ""
    @State private var cloneFrom = ""
    @State private var options: ModelOptionsResult?
    @State private var provider = ""
    @State private var modelName = ""
    @State private var choice: BotAvatarChoice = .default
    /// A new bot's color and photo, until Create.
    @State private var draft = BotLookDraft()
    @AppStorage(BotAvatarStore.glassAllKey) private var glassAll = false
    @State private var busy = false
    /// The bot's delete is on its way: leaving wouldn't stop it, so there is no Cancel meanwhile.
    @State private var deleting = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool
    /// Rename bot… under the name when editing, where the gateway has the route (#315).
    @State private var renameSupported = false
    @State private var renamingBot = false

    init(runtime: GatewayRuntime, editing: ProfileInfo? = nil) {
        _runtime = State(initialValue: runtime)
        self.editing = editing
    }

    /// Profile names are folder names on the gateway: letters, digits, dash and underscore.
    private var cleanName: String { BotRename.cleaned(name) }
    private var canCreate: Bool { editing != nil ? !busy : (!cleanName.isEmpty && !busy && !runtime.profiles.contains { $0.name == cleanName }) }

    var body: some View {
        NavigationStack {
            SettingsList {
                Section {
                    VStack(spacing: 6) {
                        if let e = editing { BotAvatar(profile: e.name, size: 84, active: true, override: choice) } else { draftFace }
                        Text(cleanName.isEmpty ? "New bot" : cleanName).font(.title3.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                Section {
                    CreatorStudio(profile: editing?.name ?? cleanName, gateway: runtime.connection.id, choice: $choice, draft: editing == nil ? $draft : nil)
                } header: { Text("Creator Studio") }
                Section {
                    TextField("Name", text: $name)
                        .focused($nameFocused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(editing != nil)
                        .foregroundStyle(editing != nil ? .secondary : .primary)
                        .accessibilityIdentifier("botSheet.name")
                    if editing == nil, !name.isEmpty, cleanName != name { Text("Saved as \(cleanName)").font(.caption).foregroundStyle(.secondary) }
                    if editing == nil, runtime.profiles.contains(where: { $0.name == cleanName }) { Text("A bot with this name already exists.").font(.caption).foregroundStyle(.red) }
                    TextField("Description", text: $description, axis: .vertical).lineLimit(1...3)
                        .accessibilityIdentifier("botSheet.description")
                    if let e = editing, renameSupported, e.isDefault != true {
                        Button { renamingBot = true } label: { Label("Rename bot…", systemImage: "folder.badge.gearshape") }
                            .disabled(busy)
                            .accessibilityIdentifier("editBot.renameBot")
                    }
                } header: { Text("Bot") } footer: {
                    Text(editing == nil ? "The description is what other Hermes surfaces show for this bot."
                         : renameSupported && editing?.isDefault != true
                         ? "The name is the bot's folder on the gateway; Rename bot… moves it and restarts the bot. The description is what other Hermes surfaces show for this bot."
                         : "The name is the bot's folder on the gateway and stays; give the bot a name of its own from its card. The description is what other Hermes surfaces show for this bot.")
                }
                Section {
                    if let o = options {
                        Menu {
                            ForEach(o.providers) { p in
                                Section(p.name) {
                                    ForEach(p.models ?? [], id: \.self) { m in Button(m) { provider = p.slug; modelName = m } }
                                }
                            }
                        } label: { LabeledContent("Default model", value: modelName.isEmpty ? "Gateway default" : modelName) }
                        .tint(.primary)
                    } else { ProgressView() }
                    if editing == nil {
                        Picker("Start from", selection: $cloneFrom) {
                            Text("A fresh profile").tag("")
                            ForEach(runtime.profiles) { Text($0.label).tag($0.name) }
                        }
                    }
                } header: { Text("Model") } footer: { Text(editing == nil ? "Starting from another bot copies its config, skills and instructions." : "New chats with this bot use the model; running chats keep theirs.") }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
                if let e = editing {
                    let deletable = BotDelete.canDelete(e, isEphemeral: runtime.isEphemeral)
                    Section {
                        Button(role: .destructive) { confirmDelete = true } label: { Label(deleting ? "Deleting \(e.label)…" : "Delete \(e.label)", systemImage: "trash") }
                            .disabled(busy || !deletable)
                            // Asked from its own button, so the bubble opens beside it and not at the top of the form.
                            .confirmationDialog(BotDelete.question(editing?.label ?? "this bot"), isPresented: $confirmDelete, titleVisibility: .visible) {
                                Button("Delete bot", role: .destructive) { Task { await deleteBot() } }
                            } message: { Text(BotDelete.consequence) }
                    } footer: {
                        Text(deletable ? BotDelete.consequence : "The default bot cannot be deleted.")
                    }
                }
            }
            .navigationTitle(editing == nil ? "New Bot" : "Edit Bot")
            // The preview starts right under the bar; the studio is the first thing to touch.
            .contentMargins(.top, 6, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(deleting) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(deleting ? "Deleting…" : busy ? (editing == nil ? "Creating…" : "Saving…") : (editing == nil ? "Create" : "Save")) { Task { if editing == nil { await create() } else { await save() } } }.disabled(!canCreate)
                }
            }
            .task {
                if let e = editing, name.isEmpty {
                    name = e.name
                    description = e.description ?? ""
                    modelName = e.model ?? ""
                    provider = e.provider ?? ""
                    choice = BotAvatarStore.choice(for: e.name)
                }
                options = try? await runtime.api.get("/api/model/options", profile: runtime.selectedProfile)
                if editing != nil { renameSupported = await BotRename.supported(on: runtime.api) }
            }
            .sheet(isPresented: $renamingBot) {
                // This sheet edits the old name; the renamed bot's card is the place for the rest.
                if let e = editing { BotRenameSheet(profileName: e.name, runtime: runtime) { _ in dismiss() }.sheetFrame().withAppModel() }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(deleting)
        .leaves(with: runtime)
        .leaves(withBot: editing?.name)
    }

    /// The bot as it will look: `BotAvatar` shows what's stored, and nothing of a new bot is.
    private var draftFace: some View {
        Group {
            if choice == .photo, let data = draft.photo, let photo = UIImage(data: data) {
                Image(uiImage: photo).resizable().scaledToFill().frame(width: 84, height: 84).clipShape(Circle())
            } else {
                BotFaceView(spec: BotAvatarStore.drawn(choice, glassAll: glassAll).spec(hex: draft.hex(for: cleanName)), size: 84, active: true, mood: .init(profile: cleanName.isEmpty ? "new-bot" : cleanName))
            }
        }
        .frame(width: 84, height: 84)
        .accessibilityHidden(true)
    }

    private func save() async {
        guard let e = editing else { return }
        busy = true; defer { busy = false }
        do {
            try await BotEdit(description: description, provider: provider, model: modelName, look: choice).save(e, runtime: runtime, inUse: model.runtime)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func deleteBot() async {
        guard let e = editing else { return }
        busy = true; deleting = true; error = nil
        defer { busy = false; deleting = false }
        do {
            // The sheet closes with the bot, or with its gateway.
            try await BotDelete.delete(e.name, runtime: runtime, inUse: model.runtime)
        } catch { self.error = BotDelete.failure(e.label, error) }
    }

    private func create() async {
        guard model.runtime === runtime else { return }
        busy = true; defer { busy = false }
        let n = cleanName
        do {
            var body: [String: JSONValue] = ["name": .string(n)]
            if !cloneFrom.isEmpty { body["clone_from"] = .string(cloneFrom) }
            let _: JSONValue = try await runtime.api.send("POST", "/api/profiles", json: .object(body))
            let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
            if !d.isEmpty { let _: JSONValue? = try? await runtime.api.send("PUT", "/api/profiles/\(n)/description", json: .object(["description": .string(d)])) }
            if !modelName.isEmpty { let _: JSONValue? = try? await runtime.api.send("PUT", "/api/profiles/\(n)/model", json: .object(["provider": .string(provider), "model": .string(modelName)])) }
            draft.give(choice, to: n, gateway: runtime.connection.id)
            await runtime.loadProfiles()
            NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// What Edit bot saves: the description and the model on the bot's gateway, and the look on this device.
struct BotEdit {
    var description: String
    var provider: String
    var model: String
    var look: BotAvatarChoice

    /// `inUse`: the gateway Vory is on as Save is tapped. When it isn't the bot's own any more, nothing is sent or kept, and
    /// this is false.
    @discardableResult
    @MainActor func save(_ bot: ProfileInfo, runtime: GatewayRuntime, inUse: GatewayRuntime?) async throws -> Bool {
        guard inUse === runtime else { return false }
        let n = bot.name
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if d != (bot.description ?? "") { let _: JSONValue = try await runtime.api.send("PUT", "/api/profiles/\(n)/description", json: .object(["description": .string(d)])) }
        if !model.isEmpty, model != (bot.model ?? "") || provider != (bot.provider ?? "") {
            let _: JSONValue = try await runtime.api.send("PUT", "/api/profiles/\(n)/model", json: .object(["provider": .string(provider), "model": .string(model)]))
        }
        // Vory can be on another gateway by now, with a bot of the same name.
        BotAvatarStore.set(look, for: n, gateway: runtime.connection.id)
        await runtime.loadProfiles()
        return true
    }
}

/// Deleting a bot: its profile and its folder on the gateway. Edit Bot's Delete and the Bots
/// page's menu (#139) both ask first, with the same words (`question`, `consequence`).
enum BotDelete {
    static func question(_ label: String) -> String { "Delete \(label)?" }
    static let consequence = "This removes the bot's folder on the gateway: its SOUL.md, config, skills, chats and API keys. Its gateway is stopped first. This cannot be undone."

    enum Failure: LocalizedError {
        /// The gateway's own words.
        case refused(String)
        /// No answer, and the bot is still there: its folder goes last, so the gateway can still be at it.
        case unanswered
        /// No answer, and no list of bots to tell by.
        case unknown
        var errorDescription: String? {
            switch self {
            case .refused(let words): words
            case .unanswered: "The gateway didn't answer in time, and the bot is still there."
            case .unknown: "The gateway didn't answer. Check Bots before you try again."
            }
        }
    }

    /// What is said when a delete failed. One that may have gone through, or still may, isn't called a failure.
    static func failure(_ label: String, _ error: any Error) -> String {
        switch error {
        case Failure.unanswered: "The gateway didn't answer in time, and \(label) is still there. The delete may still finish. Check Bots again in a minute."
        case Failure.unknown: error.localizedDescription
        default: "Could not delete \(label): \(error.localizedDescription)"
        }
    }

    /// Not the default bot, which is the gateway's own home and Hermes refuses to delete, and none in the demo.
    static func canDelete(_ bot: ProfileInfo, isEphemeral: Bool) -> Bool {
        !isEphemeral && bot.isDefault != true && bot.name != "default"
    }

    /// The bot the app goes to when the one it was on is deleted: the one set as the default bot, else the gateway's
    /// default, else the first one left.
    static func next(after deleted: String, defaultBot: String?, bots: [ProfileInfo]) -> String? {
        let left = bots.filter { $0.name != deleted }
        return (left.first { $0.name == defaultBot } ?? left.first { $0.isDefault == true } ?? left.first)?.name
    }

    /// Whether a failure says that the bot is still there. The others don't: the answer got lost, or it was an error of the
    /// gateway's own, which can come once the folder is gone. "Not found" is a bot that went before.
    static func isRefusal(_ error: any Error) -> Bool {
        switch error {
        case HermesAPIError.http(let status, _): (400..<500).contains(status) && status != 404
        case HermesAPIError.unauthorized, HermesAPIError.sessionExpired, HermesAPIError.cloudflareAccess, HermesAPIError.insecureRedirect,
             Failure.refused: true
        default: false
        }
    }

    /// The gateway can take ten seconds or more: it stops the bot's own gateway first. `inUse`: the gateway Vory is on as
    /// the question is answered. When it isn't the bot's own any more, or the bot's delete is on its way already, nothing is
    /// sent, and this is false.
    @discardableResult
    @MainActor static func delete(_ name: String, runtime: GatewayRuntime, inUse: GatewayRuntime?) async throws -> Bool {
        let connectionID = runtime.connection.id
        guard inUse === runtime, BotDeletes.shared.start(name, on: connectionID) else { return false }
        defer { BotDeletes.shared.end(name, on: connectionID) }
        do {
            let r: JSONValue = try await runtime.api.send("DELETE", "/api/profiles/\(name)", body: EmptyBody())
            if r["ok"]?.boolValue == false { throw Failure.refused(r["error"]?.stringValue ?? "The gateway refused.") }
        } catch where !isRefusal(error) {
            // The gateway's bots say whether it went through.
            guard let now: ProfilesResponse = try? await runtime.api.get("/api/profiles") else { throw Failure.unknown }
            if now.profiles.contains(where: { $0.name == name }) {
                if case HermesAPIError.transport = error { throw Failure.unanswered }
                throw error
            }
        }
        runtime.closeChats(ofDeletedBot: name)
        // Before the app goes to the next bot: a chat that doesn't know its bot goes by the current one.
        NotificationCenter.default.post(name: .hermesBotDeleted, object: runtime, userInfo: ["name": name, "connectionID": connectionID])
        BotDeletes.shared.wentThrough(name, on: connectionID)
        BotPins.shared.remove(BotPin(kind: .bot, name: name), connectionID)
        takeOff(name, from: runtime)
        await runtime.loadProfiles()
        NotificationCenter.default.post(name: .hermesSessionsChanged, object: nil)
        return true
    }

    /// A deleted bot isn't the current one any more, nor on its gateway's list here: the read that follows can fail.
    @MainActor static func takeOff(_ name: String, from runtime: GatewayRuntime) {
        if runtime.selectedProfile == name {
            runtime.selectedProfile = next(after: name, defaultBot: runtime.defaultProfile, bots: runtime.profiles)
        }
        runtime.profiles.removeAll { $0.name == name }
    }

    /// The gateway in use, when it has to be asked for its bots again after a delete that went through `sender`: Vory left
    /// that gateway meanwhile and came back, and the list it read then can still have the bot.
    @MainActor static func needsList(_ inUse: GatewayRuntime?, after sender: GatewayRuntime?, on connectionID: UUID) -> GatewayRuntime? {
        guard let inUse, inUse !== sender, inUse.connection.id == connectionID else { return nil }
        return inUse
    }
}
