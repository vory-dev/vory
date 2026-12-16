import Foundation
import VoryCore

/// One setting on the Config page: what its row may be, and what may be saved over it. Text saved over a list or a group
/// is text to the gateway from then on (a rule that a command never runs stops matching), so those are only read there.
enum ConfigSetting {
    enum Row: Equatable { case toggle, menu, number, text, readOnly }

    /// The row for a setting of the gateway's `type` that holds `value` for this bot. Only a "string" that holds text, a
    /// plain number or nothing can be typed in; a type the app doesn't know is read.
    static func row(type: String, value: JSONValue?) -> Row {
        switch type {
        case "boolean": return .toggle
        case "select": return .menu
        case "number": return .number
        case "string":
            switch value {
            case nil, .null, .string, .number: return .text
            case .bool, .array, .object: return .readOnly
            }
        default: return .readOnly
        }
    }

    /// The value at a dotted key. A list met on the way there is what the key holds: saving under it would replace it.
    static func value(at dotted: String, in config: JSONValue) -> JSONValue? {
        var value: JSONValue? = config
        for part in dotted.split(separator: ".") {
            if case .array = value { return value }
            value = value?[String(part)]
        }
        return value
    }

    /// Whether saving `new` would put a single value in place of a list or a group.
    static func refuses(_ new: JSONValue, over old: JSONValue?) -> Bool {
        switch (old, new) {
        case (.array, .array), (.object, .object): return false
        case (.array, _), (.object, _): return true
        default: return false
        }
    }

    /// The choice a menu shows for `value`. "off" without quotes in a config file is read as false.
    static func choice(for value: JSONValue?, of options: [String]) -> String {
        switch value {
        case .bool(false) where options.contains("off"): return "off"
        case nil, .array, .object: return ""
        case let value?: return value.displayText
        }
    }

    /// A read-only setting's value: a list of plain values one to a line. What can hold a key or a password is only counted
    /// or said to be set: a group, a list with a group or a list in it, and anything under a name that says so.
    static func shown(_ value: JSONValue?, of key: String) -> String {
        guard let value else { return "(none)" }
        let secret = namesASecret(key)
        if let list = value.arrayValue {
            if list.isEmpty { return "(none)" }
            let plain = !secret && list.allSatisfy { $0.arrayValue == nil && $0.objectValue == nil }
            return plain ? list.map(\.displayText).joined(separator: "\n") : list.count == 1 ? "1 entry" : "\(list.count) entries"
        }
        if let group = value.objectValue { return group.isEmpty ? "(none)" : group.count == 1 ? "1 setting" : "\(group.count) settings" }
        if value.displayText.isEmpty { return "(none)" }
        return secret ? "(set)" : value.displayText
    }

    /// Whether a setting's name says it holds a key, a token, a secret or a password: one of its whole parts is such a word,
    /// so "api_key" does and "keyboard" doesn't.
    static func namesASecret(_ key: String) -> Bool {
        let words: Set<String> = ["key", "keys", "token", "tokens", "secret", "secrets", "password", "passwords"]
        return key.lowercased().split(whereSeparator: { "._-".contains($0) }).contains { words.contains(String($0)) }
    }

    /// Where a read-only setting can be changed.
    static func whereToChange(_ key: String, isDuo: Bool = DuoState.isDuoCurrent) -> String {
        key == "command_allowlist" ? "Change this in \(SettingsPage.approvals.path(isDuo: isDuo))." : "Change this in the bot's config file on the gateway."
    }
}
