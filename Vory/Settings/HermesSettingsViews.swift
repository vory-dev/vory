import SwiftUI
import VoryCore

// MARK: The demo's read-only pages (#392)

/// In the demo the gateway is the app's own sample, which keeps nothing it is sent: a change on these pages looked
/// accepted, then the page read the old value back. So in the demo they are read-only, under this line saying why, on
/// iPhone, iPad and the Mac; out of the demo they are as they were.
struct DemoReadOnlyNote: View {
    @Environment(AppModel.self) private var model
    static let words = "This is the demo's sample setup. Connect your own gateway to make changes."
    var body: some View {
        if model.isInDemo {
            Section {
                // The symbol beside the words, hidden from accessibility (it is decoration), and the words a plain Text of
                // their own: the element VoiceOver and the audit read is that Text, its label its own words, with no
                // symbol, stack or label of ours in it (with either, the audit read the line's Dynamic Type as partly
                // unsupported at every size, while it grew). Both scale with the text size; the words wrap, no line limit.
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "info.circle").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(Self.words).accessibilityIdentifier("demo.readonly")
                }
                .font(.subheadline)
            }
        }
    }
}

// MARK: Model

struct ModelSettingsView: View {
    /// "provider/model" for the Current line: the id as the gateway gives it when it already
    /// names its provider, else the provider put in front; "not set" with no model.
    static func currentModelLine(provider: String?, model: String?) -> String {
        guard let model, !model.isEmpty else { return "not set" }
        guard let provider, !provider.isEmpty, !model.hasPrefix(provider + "/") else { return model }
        return "\(provider)/\(model)"
    }

    @Environment(AppModel.self) private var model
    @State private var models = BotModels()

    let bot: PageBot?

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .hermesSetup)
            SettingsHeaderSection(title: "Model", symbol: "cpu", color: .blue, description: "The default model and provider for this bot.")
            DemoReadOnlyNote()
            // With the models there too: a pick the gateway refused is said on the page it was made on. The same words once.
            if let refusal = models.refusal { said(refusal) }
            if let trouble = models.loadError, trouble != models.refusal { said(trouble) }
            if let o = models.options {
                Section {
                    // The gateway's model id carries its provider ("anthropic/…"): shown as it is,
                    // the provider put in front only when the id lacks it (it read "x/x/model").
                    LabeledContent("Current", value: Self.currentModelLine(provider: o.provider, model: o.model))
                    // The gateway keeps each provider's model list for an hour and serves a
                    // stale one for up to a week while it refreshes behind; only an explicit
                    // refresh asks every provider again (15 s or more).
                    Button { Task { await models.load(bot, refresh: true) } } label: {
                        HStack { Label(models.refreshing ? "Asking the providers…" : "Refresh model list", systemImage: "arrow.clockwise"); if models.refreshing { Spacer(); ProgressView().controlSize(.small) } }
                    }
                    .disabled(models.refreshing)
                    modelMenu(title: "Change default model", providers: o.providers) { p, m in save(BotModels.Pick(row: .init(scope: "main", task: nil), provider: p, model: m)) }
                } header: { Text("Main model") } footer: { Text("Writes model.default and model.provider in this profile's config.yaml. New sessions use it; running chats keep their own model.") }
                if let tasks = models.auxiliary?["tasks"]?.arrayValue {
                    Section("Auxiliary models") {
                        ForEach(tasks, id: \.self) { t in
                            let task = t["task"]?.stringValue ?? ""
                            let prov = t["provider"]?.stringValue ?? "auto"
                            let mdl = t["model"]?.stringValue ?? ""
                            // The model id may name its provider already: not repeated (as Current).
                            modelMenu(title: task.replacingOccurrences(of: "_", with: " ").capitalized + ": " + (mdl.isEmpty ? prov : Self.currentModelLine(provider: prov, model: mdl)), providers: o.providers, allowAuto: true) { p, m in
                                save(BotModels.Pick(row: .init(scope: "auxiliary", task: task), provider: p, model: m))
                            }
                        }
                    }
                }
            } else if models.loadError == nil { ProgressView() }
        }
        .reloadable { await models.load(bot, refresh: true) }
        .task { await models.load(bot) }
        .alert("Confirm model", isPresented: Binding(get: { models.confirm != nil }, set: { if !$0 { models.confirm = nil } })) {
            Button("Use it anyway") { if let c = models.confirm { save(c.pick, confirmed: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(models.confirm?.message ?? "") }
    }

    private func save(_ pick: BotModels.Pick, confirmed: Bool = false) { Task { await models.save(pick, confirmed: confirmed, for: bot) } }

    private func modelMenu(title: String, providers: [ModelProvider], allowAuto: Bool = false, pick: @escaping (String, String) -> Void) -> some View {
        Menu {
            if allowAuto { Button("Auto (follow main)") { pick("auto", "") } }
            ForEach(providers) { p in
                Section(p.name + (p.authenticated == false ? " (no key)" : p.warning != nil ? " (needs setup)" : "")) {
                    if let w = p.warning, !w.isEmpty { Text(w) }
                    ForEach(p.models ?? [], id: \.self) { m in Button(m) { pick(p.slug, m) } }
                }
            }
        } label: { Text(title) }
        .disabled(model.isInDemo)
    }

    /// What the gateway said, with the way out where it is a restart.
    @ViewBuilder private func said(_ words: String) -> some View {
        if let bot, RestartRequiredCallout.matches(words) { RestartRequiredCallout(message: words, bot: bot) }
        else { Text(words).foregroundStyle(.red) }
    }
}

// MARK: Config (schema-driven form over /api/config)

struct ConfigFormView: View {
    @Environment(AppModel.self) private var model
    @State private var config: JSONValue = .object([:])
    @State private var schema: ConfigSchemaResponse?
    @State private var error: String?
    @State private var search = ""
    @State private var saving: Set<String> = []
    /// What the gateway has taken since the config was last read, by key.
    @State private var saved: [String: JSONValue] = [:]
    @State private var loads = LatestLoad()

    let bot: PageBot?

    private var categories: [(String, [(String, ConfigSchemaField)])] {
        guard let s = schema else { return [] }
        let order = s.categoryOrder ?? []
        var groups: [String: [(String, ConfigSchemaField)]] = [:]
        for (k, f) in s.fields where search.isEmpty || k.localizedCaseInsensitiveContains(search) || (f.description ?? "").localizedCaseInsensitiveContains(search) {
            groups[f.category ?? "other", default: []].append((k, f))
        }
        return groups.keys.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? Int.max, ib = order.firstIndex(of: b) ?? Int.max
            return ia == ib ? a < b : ia < ib
        }.map { ($0, groups[$0]!.sorted { $0.0 < $1.0 }) }
    }

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .hermesSetup)
            SettingsHeaderSection(title: SettingsPage.config.title, symbol: "slider.horizontal.3", color: .gray, description: "Every setting in this bot's config, grouped the way the gateway reports them.")
            DemoReadOnlyNote()
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(categories, id: \.0) { cat, fields in
                Section(cat.capitalized) {
                    ForEach(fields, id: \.0) { key, field in
                        row(key: key, field: field)
                    }
                }
            }
        }
        .pageSearchable(text: $search, prompt: "Search config keys", always: true)
        .overlay { if schema == nil && error == nil { ProgressView() } }
        .reloadable { await load() }
        .task { await load() }
    }

    @ViewBuilder private func row(key: String, field: ConfigSchemaField) -> some View {
        let current = value(at: key)
        VStack(alignment: .leading, spacing: 4) {
            switch ConfigSetting.row(type: field.type, value: current) {
            case .toggle:
                Toggle(key, isOn: Binding(get: { current?.boolValue ?? false }, set: { v in Task { await write(key, .bool(v)) } }))
                    .disabled(model.isInDemo)
            // In the demo a choice, a number or a string is a value to read, in the stock read-only row (as the model
            // page's Current), not a disabled picker or field: disabled, their values drew dimmed without telling
            // VoiceOver they aren't enabled (the audit's missing NotEnabled trait). The toggle stays a disabled control.
            case .menu:
                let choice = ConfigSetting.choice(for: current, of: field.options ?? [])
                if model.isInDemo {
                    LabeledContent(key, value: choice.isEmpty ? "(none)" : choice)
                } else {
                    Picker(key, selection: Binding(get: { choice }, set: { v in Task { await write(key, .string(v)) } })) {
                        ForEach(field.options ?? [], id: \.self) { Text($0.isEmpty ? "(none)" : $0).tag($0) }
                    }
                }
            case .number:
                if model.isInDemo { LabeledContent(key, value: NumberField.shown(current?.doubleValue ?? 0)) } else {
                    LabeledContent(key) {
                        NumberField(value: current?.doubleValue ?? 0) { v in
                            await write(key, .number(v))
                            return value(at: key)?.doubleValue ?? 0
                        }
                    }
                }
            case .text:
                if model.isInDemo { LabeledContent(key, value: current?.displayText ?? "") } else {
                    LabeledContent(key) {
                        StringField(value: current?.displayText ?? "") { v in Task { await write(key, .string(v)) } }
                    }
                }
            case .readOnly:
                Text(key)
                // Words, not controls, as the description below: one line of them is 14 to 20 pt tall, and the audit took each for a
                // tap target that's too small. VoiceOver still reads them. The value can't be selected: text that can be is a target.
                Text(ConfigSetting.shown(current, of: key)).font(.callout.monospaced()).foregroundStyle(.secondary).accessibilityRespondsToUserInteraction(false)
                if !model.isInDemo { Text(ConfigSetting.whereToChange(key)).font(.caption).foregroundStyle(.secondary).accessibilityRespondsToUserInteraction(false) }
            }
            if let d = field.description, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).accessibilityRespondsToUserInteraction(false) }
        }
        .waitsForSave(saving.contains(key))
    }

    private func value(at dotted: String) -> JSONValue? { saved[dotted] ?? ConfigSetting.value(at: dotted, in: config["config"] ?? config) }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let values: JSONValue = try await bot.runtime.api.get("/api/config", profile: bot.name)
            guard turn.counts else { return }
            config = values; saved = [:]
            let fields: ConfigSchemaResponse = try await bot.runtime.api.get("/api/config/schema", profile: bot.name)
            guard turn.counts else { return }
            schema = fields; error = nil
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    private func write(_ dotted: String, _ v: JSONValue) async {
        guard let bot else { return }
        // Whatever asked for it: a list or a group saved as one value is lost, and its rules with it.
        guard !ConfigSetting.refuses(v, over: value(at: dotted)) else {
            error = "\(dotted) holds a list or a group, so it wasn't changed. \(ConfigSetting.whereToChange(dotted))"
            return
        }
        saving.insert(dotted); defer { saving.remove(dotted) }
        var nested: JSONValue = v
        for part in dotted.split(separator: ".").reversed() { nested = .object([String(part): nested]) }
        do {
            let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/config", profile: bot.name, json: .object(["config": nested]))
            // The page shows what was saved even if reading it back fails.
            saved[dotted] = v
            await load()
        } catch { self.error = "\(dotted): \(error.localizedDescription)" }
    }
}

struct StringField: View {
    var value: String
    var commit: (String) -> Void
    @State private var text = ""
    var body: some View {
        TextField("", text: $text).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never)
            .onAppear { text = value }
            .onChange(of: value) { _, v in text = v }
            .onSubmit { if text != value { commit(text) } }
    }
}

/// A number in a settings row. Return saves it, and the field keeps it until the save is answered. Then, and when it is left
/// without Return, the field shows the saved number.
struct NumberField: View {
    var value: Double
    /// Saves a number, and gives back the one that is saved after that.
    var commit: @MainActor (Double) async -> Double
    @State private var entry = Entry()
    @FocusState private var focused: Bool

    var body: some View {
        // The number pads have no Return key, so nothing typed on one could be saved.
        TextField("", text: $entry.text).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { entry.show(value, typing: focused) }
            .onChange(of: value) { _, new in entry.show(new, typing: focused) }
            .onChange(of: focused) { _, now in entry.show(value, typing: now) }
            .onSubmit {
                guard let typed = entry.submit(over: value) else { return }
                Task {
                    let saved = await commit(typed)
                    entry.answered(with: saved)
                }
            }
    }

    /// What the field holds: the saved number, one being typed, or one whose save isn't answered yet.
    struct Entry {
        var text = ""
        /// The number sent and not answered. One at most: its row is disabled meanwhile.
        private var sent: Double?

        /// The saved number came in, or the field was left. Never over what somebody is typing.
        mutating func show(_ saved: Double, typing: Bool) {
            if !typing { text = NumberField.shown(sent ?? saved) }
        }
        /// Return: the number to save. With no number in the field, or the saved one written another way, nothing is saved and
        /// the field shows the saved one.
        mutating func submit(over saved: Double) -> Double? {
            guard sent == nil, let typed = NumberField.number(text), typed != saved else { show(saved, typing: false); return nil }
            sent = typed
            show(saved, typing: false)
            return typed
        }
        /// The save is over, and this is the saved number now: the one sent, or the one from before if it was refused.
        mutating func answered(with saved: Double) {
            sent = nil
            show(saved, typing: false)
        }
    }

    /// A whole number without its ".0"; anything Int can't hold (infinite, NaN or past 1e15) as Double prints it. Also
    /// the demo's read-only rows' value.
    nonisolated static func shown(_ value: Double) -> String {
        value.isFinite && abs(value) < 1e15 && value.rounded() == value ? String(Int(value)) : String(value)
    }
    /// What was typed, as a number a config can hold: "nan" and "inf" are words here. A comma counts as the decimal point
    /// where the region writes it so; elsewhere "1,000" is no number.
    nonisolated static func number(_ typed: String, decimal: String = Locale.current.decimalSeparator ?? ".") -> Double? {
        let plain = typed.trimmingCharacters(in: .whitespaces)
        guard let d = Double(decimal == "," ? plain.replacingOccurrences(of: ",", with: ".") : plain), d.isFinite else { return nil }
        return d
    }
}

// MARK: Env (API keys)

struct EnvView: View {
    @Environment(AppModel.self) private var model
    @State private var vars: [String: EnvVarInfo] = [:]
    @State private var error: String?
    @State private var editing: String?
    /// The key a row's Clear asks about.
    @State private var pendingClear: String?
    @State private var newValue = ""
    @State private var search = ""
    @State private var showAdd = false
    @State private var newKey = ""
    @State private var loads = LatestLoad()

    let bot: PageBot?
    private var grouped: [(String, [String])] {
        let keys = vars.keys.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        let g = Dictionary(grouping: keys) { vars[$0]?.category ?? "Other" }
        return g.keys.sorted().map { ($0, g[$0]!.sorted()) }
    }

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .hermesSetup)
            SettingsHeaderSection(title: "API Keys & Environment", symbol: "key.fill", color: .orange, description: "Provider keys and environment variables the gateway uses.")
            DemoReadOnlyNote()
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section {
                Text("These are the keys in the .env file of the bot \((bot?.name).map { "\"\($0)\"" } ?? "selected"). Each bot has its own file. A key the gateway gets from its environment or from a login is used but not listed here.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(grouped, id: \.0) { cat, keys in
                Section(cat) {
                    ForEach(keys, id: \.self) { k in
                        Button { editing = k; newValue = "" } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(k).font(.body.monospaced())
                                    Spacer()
                                    Text(vars[k]?.hasValue == true ? (vars[k]?.preview ?? "Set") : "Not set").font(.caption).foregroundStyle(vars[k]?.hasValue == true ? .green : .secondary)
                                }
                                if let d = vars[k]?.description { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }
                        }
                        .tint(.primary)
                        .disabled(model.isInDemo)
                        .rowActions {
                            if vars[k]?.hasValue == true, !model.isInDemo { Button(role: .destructive) { pendingClear = k } label: { Label("Clear", systemImage: "trash") } }
                        }
                    }
                }
            }
        }
        .pageSearchable(text: $search, always: true)
        // Never a tab's root: under the morph bar (a page pushed from Settings) the bar draws its Add
        // beside its Back, in the one morph as the page comes in (#435); elsewhere it is the page's
        // own. Hidden under the bar with nothing drawing it, a variable could not be added (#426).
        .pageToolbar { ToolbarItem(placement: .primaryAction) { if !MorphTopBar.active(model), !model.isInDemo { Button { showAdd = true } label: { Label("Add variable", systemImage: "plus") }.accessibilityIdentifier("env.add") } } }
        // No Add in the demo (#392): nothing it is given is kept.
        .morphPageActions(model.isInDemo ? [] : [MorphPageAction(id: "env.add", symbol: "plus", label: "Add variable") { showAdd = true }], on: MorphTopBar.active(model))
        .reloadable { await load() }
        .task { await load() }
        .alert(editing ?? "", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            SecureField("Value", text: $newValue)
            Button("Save") { if let k = editing { Task { await save(k, newValue) } } }
            if vars[editing ?? ""]?.hasValue == true { Button("Clear", role: .destructive) { if let k = editing { Task { await clear(k) } } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The value is sent to your gateway's .env and never shown again.") }
        .alert(Text(verbatim: "Clear \(pendingClear ?? "")?"), isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } })) {
            Button("Clear", role: .destructive) { if let k = pendingClear { Task { await clear(k) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the key from the gateway. Vory can't bring it back.") }
        .alert("Add variable", isPresented: $showAdd) {
            TextField("NAME", text: $newKey).textInputAutocapitalization(.characters)
            SecureField("Value", text: $newValue)
            Button("Save") { Task { await save(newKey.trimmingCharacters(in: .whitespaces), newValue) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let answer: [String: EnvVarInfo] = try await bot.runtime.api.get("/api/env", profile: bot.name)
            if turn.counts { vars = answer; error = nil }
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    private func save(_ key: String, _ value: String) async {
        guard let bot, !key.isEmpty else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/env", profile: bot.name, json: ["key": .string(key), "value": .string(value)])
            newValue = ""; newKey = ""
            await load()
        } catch { self.error = error.localizedDescription }
    }

    private func clear(_ key: String) async {
        guard let bot else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("DELETE", "/api/env", profile: bot.name, json: ["key": .string(key)])
            await load()
        } catch HermesAPIError.http(let status, _) where status == 404 {
            await load()   // not in the file any more: already cleared
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Tools / Skills / MCP

struct ToolsView: View {
    @Environment(AppModel.self) private var model
    @State private var toolsets: [ToolsetInfo] = []
    @State private var error: String?
    @State private var loads = LatestLoad()
    let bot: PageBot?

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .more)
            SettingsHeaderSection(title: "Tools", symbol: "wrench.and.screwdriver", color: .teal, description: "What the bot may do: each tool on or off.")
            DemoReadOnlyNote()
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(toolsets) { t in
                Toggle(isOn: Binding(get: { t.enabled }, set: { v in Task { await toggle(t, v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(t.label ?? t.name); if t.configured == false { Text("needs setup").font(.caption2).foregroundStyle(.orange) } }
                        if let d = t.description { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        if let tools = t.tools, !tools.isEmpty { Text(tools.joined(separator: ", ")).font(.caption2).foregroundStyle(.tertiary).lineLimit(1) }
                    }
                }
                .disabled(model.isInDemo)
                .accessibilityIdentifier("tool.toggle.\(t.name)")
            }
        }
        .accessibilityIdentifier("settings.tools.page")
        .reloadable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let answer: [ToolsetInfo] = try await bot.runtime.api.get("/api/tools/toolsets", profile: bot.name)
            if turn.counts { toolsets = answer; error = nil }
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    private func toggle(_ t: ToolsetInfo, _ enabled: Bool) async {
        guard let bot else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/tools/toolsets/\(t.name)", profile: bot.name, json: ["enabled": .bool(enabled)])
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

struct SkillsView: View {
    @Environment(AppModel.self) private var model
    @State private var skills: [SkillInfo] = []
    @State private var error: String?
    @State private var search = ""
    @State private var loads = LatestLoad()
    let bot: PageBot?

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .more)
            SettingsHeaderSection(title: "Skills", symbol: "sparkles", color: .purple, description: "The skills installed for this bot and what they add.")
            DemoReadOnlyNote()
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(skills.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { s in
                Toggle(isOn: Binding(get: { s.enabled ?? true }, set: { v in Task { await toggle(s, v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(s.name); if let p = s.provenance { Text(p).font(.caption2).foregroundStyle(.tertiary) } }
                        if let d = s.description { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
                .disabled(model.isInDemo)
            }
        }
        .pageSearchable(text: $search, always: true)
        .reloadable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let answer: [SkillInfo] = try await bot.runtime.api.get("/api/skills", profile: bot.name)
            if turn.counts { skills = answer; error = nil }
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    private func toggle(_ s: SkillInfo, _ enabled: Bool) async {
        guard let bot else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/skills/toggle", profile: bot.name, json: ["name": .string(s.name), "enabled": .bool(enabled)])
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

struct MCPView: View {
    @Environment(AppModel.self) private var model
    @State private var servers: [MCPServerInfo] = []
    @State private var error: String?
    @State private var testResult: String?
    @State private var pendingDelete: MCPServerInfo?
    @State private var loads = LatestLoad()
    let bot: PageBot?

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .more)
            SettingsHeaderSection(title: "MCP Servers", symbol: "point.3.connected.trianglepath.dotted", color: .mint, description: "External tool servers the bot can call, and whether each is on.")
            DemoReadOnlyNote()
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let testResult { Text(testResult).font(.footnote) }
            ForEach(servers) { s in
                Toggle(isOn: Binding(get: { s.enabled ?? true }, set: { v in Task { await setEnabled(s, v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name)
                        Text(s.url ?? ([s.command].compactMap { $0 } + (s.args ?? [])).joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .disabled(model.isInDemo)
                .rowActions {
                    if !model.isInDemo {
                        Button(role: .destructive) { pendingDelete = s } label: { Label("Remove", systemImage: "trash") }
                        Button { Task { await test(s) } } label: { Label("Test", systemImage: "bolt") }.tint(.blue)
                    }
                }
            }
        }
        .reloadable { await load() }
        .task { await load() }
        .alert("Remove MCP server?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Remove", role: .destructive) { if let s = pendingDelete { Task { await remove(s) } } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let raw: JSONValue = try await bot.runtime.api.get("/api/mcp/servers", profile: bot.name)
            if turn.counts { servers = Self.parse(raw); error = nil }
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    static func parse(_ raw: JSONValue) -> [MCPServerInfo] {
        let container = raw["servers"] ?? raw
        if let arr = container.arrayValue { return arr.compactMap { try? $0.decode(MCPServerInfo.self) } }
        if let obj = container.objectValue {
            return obj.keys.sorted().compactMap { name in
                var o = obj[name]?.objectValue ?? [:]
                o["name"] = .string(name)
                return try? JSONValue.object(o).decode(MCPServerInfo.self)
            }
        }
        return []
    }

    private func setEnabled(_ s: MCPServerInfo, _ enabled: Bool) async {
        guard let bot else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/mcp/servers/\(s.name)/enabled", profile: bot.name, json: ["enabled": .bool(enabled)])
            await load()
        } catch { self.error = error.localizedDescription }
    }

    private func test(_ s: MCPServerInfo) async {
        guard let bot else { return }
        do {
            let r: JSONValue = try await bot.runtime.api.send("POST", "/api/mcp/servers/\(s.name)/test", profile: bot.name, body: EmptyBody())
            testResult = "\(s.name): \(r["status"]?.stringValue ?? (r["ok"]?.boolValue == true ? "ok" : r.displayText)) — \(r["tool_count"]?.intValue.map { "\($0) tools" } ?? "")"
        } catch { testResult = "\(s.name): \(error.localizedDescription)" }
    }

    private func remove(_ s: MCPServerInfo) async {
        guard let bot else { return }
        do {
            let _: JSONValue = try await bot.runtime.api.send("DELETE", "/api/mcp/servers/\(s.name)", profile: bot.name, body: EmptyBody())
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Approvals

struct ApprovalsView: View {
    @Environment(AppModel.self) private var model
    @State private var rules = ApprovalRules()
    /// Not in a `BotPage`: what it shows goes by the bot already, and a refused save stays on the page after another is picked.
    private var pageBot: PageBot? { model.pageBot(on: .hermesSetup) }
    /// The picker's titles by the gateway's mode, for the demo's read-only row.
    static let modeTitles = ["smart": "Smart", "manual": "Manual", "off": "Off"]

    var body: some View {
        let bot = pageBot
        SettingsList {
            PageBotPickerSection(scope: .hermesSetup)
            SettingsHeaderSection(title: SettingsPage.approvals.title, symbol: "checkmark.shield", color: .green, description: "How commands get approved (manual, smart or off) and what is always allowed.")
            DemoReadOnlyNote()
            if let bot {
                // Nothing is shown as the bot's until its config has been read.
                if let values = rules.values(for: bot) { sections(values, of: bot) }
                else if rules.loadError(for: bot) == nil { ProgressView() }
            }
            if let error = rules.loadError(for: bot) { Text(error).foregroundStyle(.red).font(.footnote) }
            if let error = rules.saveError { Text(error).foregroundStyle(.red).font(.footnote) }
        }
        .task(id: bot) { await rules.load(bot) }
    }

    @ViewBuilder private func sections(_ values: ApprovalRules.Values, of bot: PageBot) -> some View {
        let save = { (change: ApprovalRules.Change) in _ = rules.save(change, drawn: bot, page: pageBot) }
        Section {
            // In the demo the mode and the timeout are values to read, as the config page's.
            if model.isInDemo { LabeledContent("Mode", value: Self.modeTitles[values.mode] ?? values.mode) } else {
                // Only the person's pick saves: a change of the value also comes from a load.
                Picker("Mode", selection: Binding(get: { values.mode }, set: { v in if v != values.mode { save(.mode(v)) } })) {
                    Text("Smart").tag("smart"); Text("Manual").tag("manual"); Text("Off").tag("off")
                }
                .waitsForSave(rules.isSaving(.mode, for: bot))
            }
            if model.isInDemo { LabeledContent("Timeout (seconds)", value: NumberField.shown(values.timeout)) } else {
                LabeledContent("Timeout (seconds)") {
                    NumberField(value: values.timeout) { v in
                        _ = await rules.save(.timeout(v), drawn: bot, page: pageBot)?.value
                        return rules.values(for: bot)?.timeout ?? values.timeout
                    }
                }
                .waitsForSave(rules.isSaving(.timeout, for: bot))
            }
        } header: { Text("approvals") } footer: {
            Text("Smart lets a guardian model auto-approve routine commands and escalate risky ones. Manual asks you for every dangerous command. Off disables the gate. YOLO (skip approvals) is per session, default off, and lives in the chat's model menu.")
        }
        Section {
            if values.allowlist.isEmpty {
                Text("Nothing yet. Answering \u{201C}Always\u{201D} on an approval card adds a rule here.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(values.allowlist, id: \.self) { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule).font(.system(.body, design: .monospaced)).lineLimit(2)
                        // Words, not a control, as the config page's captions.
                        Text(ruleKind(rule)).font(.caption).foregroundStyle(.secondary).accessibilityRespondsToUserInteraction(false)
                    }
                    #if os(macOS)
                    .contextMenu {
                        if !model.isInDemo { Button(role: .destructive) { save(.removeRule(rule)) } label: { Label("Remove rule", systemImage: "trash") } }
                    }
                    #endif
                    .waitsForSave(rules.isSaving(.rule(rule), for: bot))
                    .deleteDisabled(model.isInDemo || rules.isSaving(.rule(rule), for: bot))
                }
                .onDelete { offsets in for rule in offsets.map({ values.allowlist[$0] }) { save(.removeRule(rule)) } }
            }
        } header: { Text("Always allowed · \(bot.label)") } footer: {
            Text("Each rule is a command pattern or a tool, not one exact command, and it belongs to this bot's gateway profile: every chat with \(bot.label) runs matching commands without asking. \(DeviceWords.isMac ? "Right-click" : "Swipe") a rule to remove it; new chats pick that up at once.")
        }
    }

    /// The rule in words: a command pattern, a tool, or a tool rule (see `ApprovalRequest.alwaysScope`).
    private func ruleKind(_ rule: String) -> String {
        if let colon = rule.firstIndex(of: ":") { return "Tool rule · \(rule[..<colon])" }
        if rule == "execute_code" || !rule.contains(" ") && !rule.contains("*") && rule.allSatisfy({ $0.isLetter || $0 == "_" }) { return "Tool" }
        return "Command pattern"
    }
}

private extension View {
    /// Dim while a row's save is on its way, and not changed again until it is answered: the Config and Approvals pages' rows.
    func waitsForSave(_ saving: Bool) -> some View { opacity(saving ? 0.5 : 1).disabled(saving) }
}

// MARK: Cron

struct CronView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.barTab) private var barTab
    @State private var jobs: [CronJob] = []
    @State private var raw: [String: JSONValue] = [:]
    @State private var error: String?
    @State private var showCreate = false
    @State private var loads = LatestLoad()
    let rt: GatewayRuntime?
    /// Add scheduled task, where the gateway can make one (#428, `CronCreateSupport`).
    private var canCreate: Bool { CronCreateSupport.shared.canCreate(on: rt) }

    var body: some View {
        SettingsList {
            SettingsHeaderSection(title: "Scheduled Tasks", symbol: "timer", color: .pink, description: "Prompts your bots run on a schedule.")
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if jobs.isEmpty, error == nil { ContentUnavailableView("No cron jobs", systemImage: "clock", description: Text("Jobs scheduled on any profile of this gateway appear here.")) }
            ForEach(jobs, id: \.identity) { j in
                NavigationLink { CronJobDetailView(rt: rt, job: j, raw: raw[j.identity] ?? .null, onChange: { Task { await load() } }).leaves(with: rt).pushedPage(keepsOwnBar: true) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: j.enabled == false || j.state == "paused" ? "pause.circle" : "clock").foregroundStyle(j.enabled == false || j.state == "paused" ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(j.name?.isEmpty == false ? j.name! : (j.jobId ?? j.id ?? "job")).font(.body.weight(.medium))
                            Text(CronSchedule.describe(j.schedule)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let n = j.nextRunAt, let d = ISO8601DateFormatter().date(from: n) { Text(d, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary) }
                    }
                }
            }
        }
        .contentMargins(.top, 14, for: .scrollContent)
        // Add scheduled task at the top as on every page that can make something (#428): pushed from Settings the bar draws
        // it beside its Back (`morphPageActions`); as its own tab the bar draws it as the tab's + (`tabChrome`, asked
        // through `pageRequest`), and with Apple's bars the tab has it beside Compose (`DuoRootToolbar`, asked the same way);
        // elsewhere (pushed from More, the Mac) the page's own toolbar has it. None where the gateway can't make a task.
        .pageToolbar {
            if !MorphTopBar.active(model), canCreate, !(barTab == .cron && StockBars.usesMore(isDuo: model.isDuo)) {
                // On the Duo it goes in the side strip, like Gateways' and API Keys'.
                ToolbarItem(placement: .primaryAction) {
                    Button { showCreate = true } label: { Label("Add scheduled task", systemImage: "plus") }
                        .accessibilityIdentifier("cron.add")
                }
            }
        }
        .morphPageActions([MorphPageAction(id: "cron.add", symbol: "plus", label: "Add scheduled task") { showCreate = true }],
                          on: MorphTopBar.active(model) && barTab != .cron && canCreate)
        // Only the tab's own page answers the tab's +: one open under Settings as well would put up its form too.
        .onChange(of: model.pageRequest) { _, r in
            guard barTab == .cron, let r, r.kind == .cronNew else { return }
            model.pageRequest = nil
            showCreate = true
        }
        .sheet(isPresented: $showCreate) { NavigationStack { CronCreateView(rt: rt) { Task { await load() } } }.sheetFrame().withAppModel() }
        .reloadable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let rt else { return }
        let turn = loads.next()
        do {
            // No profile filter: the dashboard lists every profile's jobs when none is given.
            let r: JSONValue = try await rt.api.get("/api/cron/jobs")
            guard turn.counts else { return }
            let arr = r["jobs"]?.arrayValue ?? r["items"]?.arrayValue ?? r.arrayValue ?? []
            var out: [CronJob] = []; var rawMap: [String: JSONValue] = [:]
            for j in arr {
                let c: CronJob
                if let d = try? j.decode(CronJob.self), d.id != nil || d.jobId != nil || d.name != nil { c = d }
                else { c = CronJob(id: j["id"]?.stringValue ?? j["job_id"]?.stringValue, name: j["name"]?.stringValue, schedule: CronSchedule.expression(of: j["schedule"]), prompt: j["prompt"]?.stringValue, enabled: j["enabled"]?.boolValue, state: j["state"]?.stringValue) }
                var c2 = c
                // Some gateways send the schedule as an object ({kind, expr, …}); keep the expression.
                if let e = CronSchedule.expression(of: j["schedule"]), c2.schedule?.hasPrefix("{") ?? true { c2.schedule = e }
                out.append(c2); rawMap[c2.identity] = j
            }
            jobs = out; raw = rawMap; error = nil
            // The list is the gateway's word that it keeps scheduled tasks: the + comes with it (`CronCreateSupport`).
            await CronCreateSupport.shared.listLoaded(on: rt)
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }
}

/// Human wording for the common cron shapes; anything else is shown verbatim.
enum CronSchedule {
    /// The cron expression out of whatever the gateway sent: a string, or an object with the
    /// expression under one of the usual keys, or an interval.
    static func expression(of v: JSONValue?) -> String? {
        guard let v else { return nil }
        if let s = v.stringValue { return s }
        for k in ["cron", "expr", "expression", "spec", "value"] { if let s = v[k]?.stringValue, !s.isEmpty { return s } }
        if let every = v["every"]?.stringValue ?? v["interval"]?.stringValue { return "every \(every)" }
        if let secs = v["every_seconds"]?.doubleValue ?? v["interval_seconds"]?.doubleValue {
            return secs >= 3600 ? "every \(Int(secs / 3600)) h" : "every \(Int(secs / 60)) min"
        }
        if let at = v["at"]?.stringValue { return "at \(at)" }
        return v.displayText
    }

    /// The cron line for one of the pickers' shapes (`kind`: daily, weekdays, weekends, weekly, monthly) at `time`: a
    /// task's page and the new-task form build theirs the same way.
    static func build(kind: String, weekday: Int, monthDay: Int, time: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: time)
        let hm = "\(c.minute ?? 0) \(c.hour ?? 0)"
        switch kind {
        case "weekdays": return "\(hm) * * 1-5"
        case "weekends": return "\(hm) * * 0,6"
        case "weekly": return "\(hm) * * \(weekday)"
        case "monthly": return "\(hm) \(monthDay) * *"
        default: return "\(hm) * * *"
        }
    }

    static func describe(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "no schedule" }
        let p = s.split(separator: " ").map(String.init)
        guard p.count == 5, let hours = numbers(p[1], upTo: 23), let minutes = numbers(p[0], upTo: 59) else { return s }
        // Every time of day the line names, in the day's order: a list of hours ("0 9,15,21 * * *") read raw before (#783).
        let times = hours.flatMap { h in minutes.map { m in
            String(format: "%d:%02d", h == 0 ? 12 : (h > 12 ? h - 12 : h), m) + (h >= 12 ? " PM" : " AM")
        } }
        let time = spoken(times)
        let days = ["0": "Sunday", "1": "Monday", "2": "Tuesday", "3": "Wednesday", "4": "Thursday", "5": "Friday", "6": "Saturday", "7": "Sunday"]
        if p[2] == "*", p[3] == "*" {
            switch p[4] {
            case "*": return "Daily at \(time)"
            case "1-5": return "Weekdays at \(time)"
            case "0,6", "6,0": return "Weekends at \(time)"
            default: if let d = days[p[4]] { return "\(d)s at \(time)" }
            }
        }
        if p[2] != "*", p[3] == "*", p[4] == "*" { return "Day \(p[2]) of every month at \(time)" }
        return s
    }

    /// A cron field that is one number or a list of them ("9", "9,15,21"), each in `0...max`, in order and once each; nil
    /// for anything else (a star, a range, a step), and the line is then shown as it is.
    static func numbers(_ field: String, upTo max: Int) -> [Int]? {
        let parts = field.split(separator: ",", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }
        guard !values.isEmpty, values.count == parts.count, values.allSatisfy({ (0...max).contains($0) }) else { return nil }
        return Array(Set(values)).sorted()
    }

    /// Times as the line's sentence says them: "9:00 AM", "9:00 AM and 3:00 PM", "9:00 AM, 3:00 PM and 9:00 PM". Joined
    /// here, in English as the rest of the line is: a list format in another language put its own "and" in it.
    static func spoken(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// One job as a form: the fields of its JSON as native controls (name, on/off, a schedule built
/// from pickers with the cron line kept in step, the prompt, delivery, profile), and under them
/// the raw JSON in an editor for anything the form does not cover. Both save to the same job.
struct CronJobDetailView: View {
    @Environment(\.dismiss) private var dismiss
    /// The gateway the task is on.
    let rt: GatewayRuntime?
    var job: CronJob
    var raw: JSONValue
    var onChange: () -> Void
    @State private var name = ""
    @State private var schedule = ""
    @State private var prompt = ""
    @State private var deliver = ""
    @State private var enabled = true
    @State private var rawText = ""
    @State private var rawError: String?
    @State private var loaded = false
    @State private var status: String?
    @State private var showRaw = false
    // Schedule pickers
    @State private var repeatKind = "daily"      // daily, weekdays, weekends, weekly, monthly, custom
    @State private var weekday = 1               // 0 = Sunday
    @State private var monthDay = 1
    @State private var time = Calendar.current.date(from: DateComponents(hour: 9, minute: 0)) ?? Date()

    private var original: (name: String, schedule: String, prompt: String, deliver: String, enabled: Bool) {
        (job.name ?? "", job.schedule ?? "", job.prompt ?? raw["prompt"]?.stringValue ?? job.promptPreview ?? raw["prompt_preview"]?.stringValue ?? "", job.deliver ?? raw["deliver"]?.stringValue ?? "",
         !(job.enabled == false || job.state == "paused"))
    }
    private var dirty: Bool {
        name != original.name || schedule != original.schedule || prompt != original.prompt || deliver != original.deliver || enabled != original.enabled || rawDirty
    }
    private var rawDirty: Bool { rawText != Self.pretty(raw) }
    private var deliverOptions: [String] { Array(Set(["local", "telegram", "discord", "slack", "email", deliver].filter { !$0.isEmpty })).sorted() }

    var body: some View {
        SettingsList {
            Section {
                TextField("Name", text: $name)
                Toggle("Enabled", isOn: $enabled)
            } header: { Text("Task") }
            Section {
                Picker("Repeats", selection: $repeatKind) {
                    Text("Every day").tag("daily")
                    Text("Weekdays").tag("weekdays")
                    Text("Weekends").tag("weekends")
                    Text("Weekly").tag("weekly")
                    Text("Monthly").tag("monthly")
                    Text("Custom cron").tag("custom")
                }
                if repeatKind == "weekly" {
                    Picker("Day", selection: $weekday) {
                        ForEach(0..<7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0]).tag($0) }
                    }
                }
                if repeatKind == "monthly" {
                    Picker("Day of month", selection: $monthDay) { ForEach(1...28, id: \.self) { Text("\($0)").tag($0) } }
                }
                if repeatKind != "custom" {
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                } else {
                    TextField("min hour day month weekday", text: $schedule).font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                LabeledContent("Cron") { Text(schedule).font(.caption.monospaced()).foregroundStyle(.secondary) }
                Text(CronSchedule.describe(schedule)).font(.caption).foregroundStyle(.secondary)
            } header: { Text("When") } footer: { Text("Times are in the gateway machine's time zone.") }
            .onChange(of: repeatKind) { _, _ in rebuildSchedule() }
            .onChange(of: weekday) { _, _ in rebuildSchedule() }
            .onChange(of: monthDay) { _, _ in rebuildSchedule() }
            .onChange(of: time) { _, _ in rebuildSchedule() }
            Section {
                TextEditor(text: $prompt).frame(minHeight: 120).font(.body)
            } header: { Text("What it does") } footer: { Text("The prompt the agent runs on schedule.") }
            Section {
                Picker("Delivers to", selection: $deliver) {
                    ForEach(deliverOptions, id: \.self) { Text($0).tag($0) }
                }
                if let p = raw["profile"]?.stringValue { LabeledContent("Bot", value: rt?.profiles.first { $0.name == p }?.label ?? p) }
                LabeledContent("Status", value: job.state ?? (job.enabled == false ? "paused" : "active"))
                if let n = job.nextRunAt, let d = ISO8601DateFormatter().date(from: n) { LabeledContent("Next run", value: d.formatted(date: .abbreviated, time: .shortened)) }
                if let l = job.lastRunAt, let d = ISO8601DateFormatter().date(from: l) { LabeledContent("Last run", value: d.formatted(date: .abbreviated, time: .shortened)) }
                if let s = job.lastStatus { LabeledContent("Last result", value: s) }
            } header: { Text("Details") }
            Section {
                DisclosureGroup(isExpanded: $showRaw) {
                    TextEditor(text: $rawText)
                        .font(.caption.monospaced())
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .frame(minHeight: 220)
                    if let rawError { Text(rawError).font(.caption).foregroundStyle(.red) }
                } label: {
                    Label("Raw JSON", systemImage: "curlybraces")
                }
            } footer: { Text("Everything the gateway holds for this task. Edit here for fields the form does not show; the form and the JSON save to the same task.") }
            Section {
                Button { Task { await runNow() } } label: {
                    Label {
                        Text(run.title).contentTransition(.opacity)
                    } icon: {
                        if let symbol = run.symbol { Image(systemName: symbol) } else { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(run.isBusy)
                .accessibilityIdentifier("cron.runNow")
            } footer: {
                if let note = run.note { Text(note.text).foregroundStyle(note.isProblem ? Color.red : Color.secondary) }
            }
            Section {
                Button(role: .destructive) { Task { await act("delete") } } label: { Label("Delete task", systemImage: "trash") }
            }
            if let status { Section { Text(status).font(.footnote).foregroundStyle(status.hasPrefix("Saved") || status.hasPrefix("Done") ? Color.secondary : Color.red) } }
        }
        .navigationTitle(job.name?.isEmpty == false ? job.name! : "Scheduled task")
        .navigationBarTitleDisplayMode(.inline)
        .pageToolbar { ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(!dirty) } }
        .task {
            guard !loaded else { return }
            loaded = true
            name = original.name; schedule = original.schedule; prompt = original.prompt; deliver = original.deliver; enabled = original.enabled
            rawText = Self.pretty(raw)
            readSchedule(schedule)
        }
        // The job reloaded under the page (after Run now its last run and result change): the
        // JSON follows unless it has been edited, or Save lit up for nothing and would have sent
        // the old run fields back.
        .onChange(of: raw) { old, new in
            if rawText == Self.pretty(old) { rawText = Self.pretty(new) }
        }
    }

    /// The pickers from a cron line, when it is one of the shapes they can express.
    private func readSchedule(_ s: String) {
        let p = s.split(separator: " ").map(String.init)
        guard p.count == 5, let m = Int(p[0]), let h = Int(p[1]) else { repeatKind = "custom"; return }
        time = Calendar.current.date(from: DateComponents(hour: h, minute: m)) ?? time
        switch (p[2], p[3], p[4]) {
        case ("*", "*", "*"): repeatKind = "daily"
        case ("*", "*", "1-5"): repeatKind = "weekdays"
        case ("*", "*", "0,6"), ("*", "*", "6,0"): repeatKind = "weekends"
        case ("*", "*", let d) where Int(d) != nil: repeatKind = "weekly"; weekday = Int(d)! % 7
        case (let d, "*", "*") where Int(d) != nil: repeatKind = "monthly"; monthDay = Int(d)!
        default: repeatKind = "custom"
        }
    }

    private func rebuildSchedule() {
        guard repeatKind != "custom" else { return }
        schedule = CronSchedule.build(kind: repeatKind, weekday: weekday, monthDay: monthDay, time: time)
    }

    private static func pretty(_ v: JSONValue) -> String {
        guard let data = try? JSONEncoder().encode(v), let obj = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return v.displayText }
        return String(decoding: out, as: UTF8.self)
    }

    private func save() async {
        guard let rt else { return }
        var updates: [String: JSONValue] = [:]
        // The raw editor wins for whatever it changed; the form's fields go on top of that.
        if rawDirty {
            guard let data = rawText.data(using: .utf8), let edited = try? JSONDecoder().decode(JSONValue.self, from: data), let obj = edited.objectValue else {
                rawError = "The JSON does not parse."; return
            }
            rawError = nil
            for (k, v) in obj where raw[k] != v { updates[k] = v }
        }
        if name != original.name { updates["name"] = .string(name) }
        if schedule != original.schedule { updates["schedule"] = .string(schedule) }
        if prompt != original.prompt { updates["prompt"] = .string(prompt) }
        if deliver != original.deliver, !deliver.isEmpty { updates["deliver"] = .string(deliver) }
        do {
            if !updates.isEmpty {
                let _: JSONValue = try await rt.api.send("PUT", "/api/cron/jobs/\(job.identity)", json: .object(["updates": .object(updates)]))
            }
            if enabled != original.enabled {
                let _: JSONValue = try await rt.api.send("POST", "/api/cron/jobs/\(job.identity)/\(enabled ? "resume" : "pause")", body: EmptyBody())
            }
            status = "Saved."; onChange()
        } catch { status = error.localizedDescription }
    }

    /// This task's Run now, kept app-wide so it outlives the page (see `CronRuns`).
    private var runKey: String { "\(rt?.connection.id.uuidString ?? "")|\(job.identity)" }
    private var run: CronRun { CronRuns.shared.run(runKey) }

    /// Run now: Running… at once, one request however often it is pressed, then Started or
    /// Finished for a moment, or the error in plain words.
    private func runNow() async {
        guard let rt else { return }
        let key = runKey
        var go = false
        CronRuns.shared.update(key) { go = $0.begin() }
        guard go else { return }
        let attempt = CronRuns.shared.run(key).attempt
        let before = job.lastRunAt ?? raw["last_run_at"]?.stringValue
        do {
            let reply: JSONValue = try await rt.api.send("POST", "/api/cron/jobs/\(job.identity)/trigger", body: EmptyBody())
            CronRuns.shared.update(key) { $0.answered(reply, lastRunBefore: before) }
        } catch {
            // No answer at all may only mean the task outlasted the wait: the gateway says whether
            // it is still running.
            var now: JSONValue?
            if CronRun.mayStillBeRunning(after: error) { now = try? await rt.api.get("/api/cron/jobs/\(job.identity)") }
            CronRuns.shared.update(key) { $0.failed(error, jobNow: now, lastRunBefore: before) }
        }
        guard CronRuns.shared.run(key).isBusy else { return }
        onChange()
        try? await Task.sleep(for: .seconds(CronRun.confirmationSeconds))
        withAnimation(.snappy) { CronRuns.shared.update(key) { $0.settle(attempt: attempt) } }
    }

    private func act(_ action: String) async {
        guard let rt else { return }
        do {
            if action == "delete" { let _: JSONValue = try await rt.api.send("DELETE", "/api/cron/jobs/\(job.identity)", body: EmptyBody()); onChange(); dismiss(); return }
            let _: JSONValue = try await rt.api.send("POST", "/api/cron/jobs/\(job.identity)/\(action)", body: EmptyBody())
            status = "Done: \(action)."; onChange()
        } catch { status = error.localizedDescription }
    }
}

// MARK: Sessions

struct SessionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.barTab) private var barTab
    @State private var sessions: [StoredSession] = []
    @State private var search = ""
    @State private var error: String?
    @State private var stats: JSONValue?
    @State private var showAdvanced = false
    @State private var pendingDelete: StoredSession?
    @State private var loads = LatestLoad()
    let bot: PageBot?
    /// The Sessions tab's root under the phone's morph bar, which draws Options.
    private var barDrawsOptions: Bool { MorphTopBar.active(model) && barTab == .sessions }
    /// Pushed (Settings › More › Sessions) under the morph bar: the bar draws Options beside its Back (#435).
    private var pushedUnderBar: Bool { MorphTopBar.active(model) && barTab != .sessions }

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .more)
            SettingsHeaderSection(title: "Sessions", symbol: "list.bullet.rectangle", color: .cyan, description: "Every conversation on the gateway, with search and storage.")
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section {
                ForEach(sessions) { s in
                    Button { model.pendingRoute = PendingRoute(connectionID: bot?.runtime.connection.id, storedSessionID: s.id, profile: bot?.name); model.selectedTab = .chats } label: {
                        VStack(alignment: .leading) { Text(s.displayTitle).lineLimit(1); Text("\(s.messageCount ?? 0) messages · \(s.model ?? "")").font(.caption).foregroundStyle(.secondary) }
                    }
                    .tint(.primary)
                    .rowActions { Button(role: .destructive) { pendingDelete = s } label: { Label("Delete", systemImage: "trash") } }
                }
            }
        }
        .pageSearchable(text: $search, always: true)
        .onChange(of: search) { _, _ in Task { await load() } }
        .reloadable { await load() }
        .task { await load() }
        .onChange(of: model.pageRequest) { _, r in
            guard barDrawsOptions, let r, r.kind == .sessionsAdvanced else { return }
            model.pageRequest = nil; showAdvanced = true
        }
        .pageToolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // The Sessions tab's root under the morph bar: the bar draws Options. Pushed from
                // Settings › More › Sessions the page has its own (#426).
                if !barDrawsOptions && !pushedUnderBar {
                Menu {
                    Button { showAdvanced = true } label: { Label("Advanced", systemImage: "internaldrive") }
                } label: { Label("Options", systemImage: "gearshape") }
                .accessibilityIdentifier("sessions.options")
                }
            }
        }
        .morphPageActions([MorphPageAction(id: "sessions.options", symbol: "gearshape", label: "Options",
                                           menu: [.init(label: "Advanced", symbol: "internaldrive") { showAdvanced = true }])],
                          on: pushedUnderBar)
        .sheet(isPresented: $showAdvanced) { SessionStoreSheet(stats: stats).sheetFrame().withAppModel() }
        .alert("Delete chat?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) { if let s = pendingDelete { Task { await delete(s) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the session and its transcript from the gateway.") }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let found: [StoredSession]
            if search.isEmpty {
                let r: SessionListResponse = try await bot.runtime.api.get("/api/sessions", query: [URLQueryItem(name: "archived", value: "include"), URLQueryItem(name: "limit", value: "100")], profile: bot.name)
                found = r.sessions
            } else {
                let r: JSONValue = try await bot.runtime.api.get("/api/sessions/search", query: [URLQueryItem(name: "q", value: search)], profile: bot.name)
                found = (r["sessions"]?.arrayValue ?? r["results"]?.arrayValue ?? []).compactMap { try? $0.decode(StoredSession.self) }
            }
            guard turn.counts else { return }
            sessions = found
            let totals: JSONValue? = try? await bot.runtime.api.get("/api/sessions/stats", profile: bot.name)
            guard turn.counts else { return }
            stats = totals; error = nil
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }

    private func delete(_ s: StoredSession) async {
        guard let bot else { return }
        // A refusal is said; swallowed, the chat came back with the list as if never deleted (#467).
        var failure: String?
        if let chat = bot.runtime.chatForStored(s.id) { bot.runtime.closeChat(chat) }
        do { try await SessionMutation.deleteAndForget(bot.runtime.api, id: s.id, profile: bot.name, connection: bot.runtime.connection.id) }
        catch { failure = SessionMutation.message(for: error) ?? error.localizedDescription }
        await load()
        if let failure { error = "Could not delete \u{201C}\(s.displayTitle)\u{201D}: \(failure)" }
    }
}

// MARK: Channels (read-only)

struct ChannelsView: View {
    let bot: PageBot?
    @State private var platforms: [JSONValue] = []
    @State private var error: String?
    @State private var loads = LatestLoad()

    var body: some View {
        SettingsList {
            PageBotPickerSection(scope: .more)
            SettingsHeaderSection(title: "Channels", symbol: "antenna.radiowaves.left.and.right", color: .brown, description: "Messaging platforms the gateway is connected to.")
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(Array(platforms.enumerated()), id: \.offset) { _, p in
                HStack {
                    VStack(alignment: .leading) {
                        Text(p["label"]?.stringValue ?? p["name"]?.stringValue ?? p["id"]?.stringValue ?? "?")
                        Text(p["status"]?.stringValue ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if p["enabled"]?.boolValue == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
            Section { Text("Channel setup (bot tokens, allowlists) happens on the gateway machine or its web dashboard.").font(.footnote).foregroundStyle(.secondary) }
        }
        .task { await load() }
    }

    private func load() async {
        guard let bot else { return }
        let turn = loads.next()
        do {
            let raw: JSONValue = try await bot.runtime.api.get("/api/messaging/platforms", profile: bot.name)
            guard turn.counts else { return }
            let container = raw["platforms"] ?? raw
            if let arr = container.arrayValue { platforms = arr }
            else if let obj = container.objectValue { platforms = obj.keys.sorted().map { k in var o = obj[k]?.objectValue ?? [:]; o["id"] = .string(k); return .object(o) } }
            error = nil
        } catch { if turn.reportsFailure { self.error = error.localizedDescription } }
    }
}
