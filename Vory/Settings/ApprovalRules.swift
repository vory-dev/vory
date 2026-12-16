import Foundation
import Observation
import VoryCore

/// One bot on one gateway: whose values a page shows, and who its saves are for. The gateway counts as well as the name,
/// since two gateways can each have a "default".
struct PageBot: Hashable {
    let runtime: GatewayRuntime
    let name: String?

    static func == (a: PageBot, b: PageBot) -> Bool { a.runtime === b.runtime && a.name == b.name }
    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(runtime))
        hasher.combine(name)
    }

    /// The app's current bot, where there is a gateway.
    @MainActor init?(current runtime: GatewayRuntime?) {
        guard let runtime else { return nil }
        self.init(runtime: runtime, name: runtime.selectedProfile)
    }
    init(runtime: GatewayRuntime, name: String?) {
        self.runtime = runtime
        self.name = name
    }

    @MainActor var label: String { runtime.profiles.first { $0.name == name }?.label ?? name ?? "this bot" }
}

/// What the Approvals page shows and saves: one bot's mode, timeout and always-allowed rules. They are given out only for
/// the bot they were read from, so one bot's rules are never drawn under another's name, and a save goes to that bot or
/// nowhere.
@MainActor @Observable final class ApprovalRules {
    struct Values: Equatable {
        var mode: String
        var timeout: Double
        var allowlist: [String]
    }
    enum Change: Equatable {
        case mode(String)
        case timeout(Double)
        case removeRule(String)

        var row: Row {
            switch self {
            case .mode: .mode
            case .timeout: .timeout
            case .removeRule(let rule): .rule(rule)
            }
        }
    }
    enum Row: Equatable { case mode, timeout, rule(String) }

    /// Whose `shown` and `loadError` these are.
    private var bot: PageBot?
    private var shown: Values?
    private var loadError: String?
    /// A save the gateway refused. It names its bot, and stays when the page has moved on to another.
    private(set) var saveError: String?
    /// Counts the loads: an answer that comes after a later load was asked for is dropped.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// The rows whose save hasn't been answered yet, each with its bot.
    private var saving: [(bot: PageBot, row: Row)] = []

    func values(for page: PageBot?) -> Values? { page != nil && bot == page ? shown : nil }
    func loadError(for page: PageBot?) -> String? { page != nil && bot == page ? loadError : nil }
    /// Whether a save for this row is on its way: it still shows the value from before.
    func isSaving(_ row: Row, for page: PageBot?) -> Bool { saving.contains { $0.bot == page && $0.row == row } }

    static let modes = ["smart", "manual", "off"]
    /// The mode the gateway goes by for what a config holds: "off" without quotes (false) is Off, and a missing one, a
    /// true or a word it doesn't know is Manual.
    static func mode(_ value: JSONValue?) -> String {
        let word = ConfigSetting.choice(for: value, of: modes).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return modes.contains(word) ? word : "manual"
    }

    /// Reads the page's bot: on a switch, on coming back to the page, and (`read`) after a save.
    func load(_ page: PageBot?) async {
        if bot == page { saveError = nil }
        await read(page)
    }

    private func read(_ page: PageBot?) async {
        if bot != page { bot = page; shown = nil; loadError = nil }
        loads += 1
        guard let page else { return }
        let mine = loads
        do {
            let config = try await Self.config(of: page)
            guard mine == loads else { return }
            shown = Values(mode: Self.mode(config["approvals"]?["mode"]),
                           timeout: config["approvals"]?["timeout"]?.doubleValue ?? 300,
                           allowlist: config["command_allowlist"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            loadError = nil
        } catch {
            // Leaving the page ends its load: nothing went wrong.
            guard mine == loads, !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    /// Saves what the person picked on rows drawn for `drawn`, while the page still shows that bot (`page`) and its values
    /// have been read; otherwise nothing is sent. Saves go one after another, each to the bot it was made for.
    @discardableResult
    func save(_ change: Change, drawn: PageBot?, page: PageBot?) -> Task<Void, Never>? {
        guard let drawn, drawn == page, values(for: drawn) != nil else { return nil }
        saveError = nil
        saving.append((drawn, change.row))
        let before = sending
        let task = Task {
            await before?.value
            await send(change, to: drawn)
            if let i = saving.firstIndex(where: { $0.bot == drawn && $0.row == change.row }) { saving.remove(at: i) }
        }
        sending = task
        return task
    }

    private func send(_ change: Change, to bot: PageBot) async {
        do {
            let body: [String: JSONValue]?
            switch change {
            case .mode(let mode): body = ["approvals": ["mode": .string(mode)]]
            case .timeout(let seconds): body = ["approvals": ["timeout": .number(seconds)]]
            case .removeRule(let rule):
                // The list is sent whole, so it is read again first: a rule added in a chat since the page was read stays,
                // and one removed since stays away.
                let rules = try await Self.config(of: bot)["command_allowlist"]?.arrayValue ?? []
                let left = rules.filter { $0.stringValue != rule }
                body = left.count == rules.count ? nil : ["command_allowlist": .array(left)]
            }
            if let body {
                let _: JSONValue = try await bot.runtime.api.send("PUT", "/api/config", profile: bot.name, json: ["config": .object(body)])
            }
            // An earlier save's refusal stays: this one going through doesn't undo it.
            if self.bot == bot {
                // The page shows what was saved even if reading it back fails.
                switch change {
                case .mode(let mode): shown?.mode = mode
                case .timeout(let seconds): shown?.timeout = seconds
                case .removeRule(let rule): shown?.allowlist.removeAll { $0 == rule }
                }
                await read(bot)
            }
        } catch {
            saveError = "Could not save for \(bot.label): \(error.localizedDescription)"
        }
    }

    private static func config(of bot: PageBot) async throws -> JSONValue {
        let answer: JSONValue = try await bot.runtime.api.get("/api/config", profile: bot.name)
        return answer["config"] ?? answer
    }
}
