import Testing
@testable import Vory
@testable import VoryCore

/// Which of the Config page's settings can be typed in, and what is never saved over one.
struct ConfigSettingTests {
    private let list: JSONValue = ["git status", "docker ps"]
    private let group: JSONValue = ["EDITOR": "vim"]

    @Test func onlyAStringThatHoldsTextANumberOrNothingIsTyped() {
        for value: JSONValue? in [nil, .null, "", "medium", 40, 0.5] { #expect(ConfigSetting.row(type: "string", value: value) == .text, "\(String(describing: value))") }
        for value: JSONValue in [list, [], group, [:], true, false] { #expect(ConfigSetting.row(type: "string", value: value) == .readOnly, "\(value)") }
    }

    @Test func aListAGroupAndAnUnknownTypeAreRead() {
        for type in ["list", "object", "", "text", "String", "secret"] {
            for value: JSONValue? in [nil, "medium", list, group] { #expect(ConfigSetting.row(type: type, value: value) == .readOnly, "\(type)") }
        }
    }

    @Test func togglesMenusAndNumbersStay() {
        for value: JSONValue? in [nil, true, "off", 3] {
            #expect(ConfigSetting.row(type: "boolean", value: value) == .toggle)
            #expect(ConfigSetting.row(type: "select", value: value) == .menu)
            #expect(ConfigSetting.row(type: "number", value: value) == .number)
        }
    }

    @Test func nothingElseIsSavedOverAListOrAGroup() {
        for new: JSONValue in ["git status, docker ps", "", 3, true, .null] {
            #expect(ConfigSetting.refuses(new, over: list))
            #expect(ConfigSetting.refuses(new, over: []))
            #expect(ConfigSetting.refuses(new, over: group))
        }
        #expect(ConfigSetting.refuses(group, over: list))
        #expect(!ConfigSetting.refuses(["npm test"], over: list))
    }

    /// "mode: off" without quotes arrives as false: a menu's choice goes over it, as over any single value.
    @Test func aSingleValueIsReplaced() {
        for old: JSONValue? in [nil, .null, false, true, "smart", 3] { #expect(!ConfigSetting.refuses("manual", over: old), "\(String(describing: old))") }
    }

    @Test func aKeyFindsItsValueOrTheListInItsWay() {
        let config: JSONValue = ["approvals": ["deny": ["rm *"], "mode": "smart"], "hooks": ["first"]]
        #expect(ConfigSetting.value(at: "approvals.mode", in: config) == "smart")
        #expect(ConfigSetting.value(at: "approvals.deny", in: config) == ["rm *"])
        #expect(ConfigSetting.value(at: "approvals.timeout", in: config) == nil)
        #expect(ConfigSetting.value(at: "logging.level", in: config) == nil)
        #expect(ConfigSetting.value(at: "hooks.launcher", in: config) == ["first"])
    }

    @Test func aMenuShowsOffForFalse() {
        #expect(ConfigSetting.choice(for: false, of: ["manual", "smart", "off"]) == "off")
        #expect(ConfigSetting.choice(for: "smart", of: ["manual", "smart", "off"]) == "smart")
        #expect(ConfigSetting.choice(for: false, of: ["local", "docker"]) == "false")
        #expect(ConfigSetting.choice(for: nil, of: ["manual", "smart", "off"]) == "")
    }

    @Test func aReadOnlyValueIsShownPlainly() {
        #expect(ConfigSetting.shown(list, of: "terminal.env") == "git status\ndocker ps")
        for value: JSONValue? in [nil, .null, "", [], [:]] { #expect(ConfigSetting.shown(value, of: "terminal.env") == "(none)", "\(String(describing: value))") }
        #expect(ConfigSetting.shown(false, of: "terminal.env") == "false")
        // What a group holds isn't shown: one of them can be a key.
        let provider: JSONValue = ["name": "local", "api_key": "test-key-1234"]
        #expect(ConfigSetting.shown(group, of: "terminal.env") == "1 setting")
        #expect(ConfigSetting.shown(provider, of: "terminal.env") == "2 settings")
        #expect(ConfigSetting.shown([provider], of: "terminal.env") == "1 entry")
        #expect(ConfigSetting.shown([provider, "plain", ["nested"]], of: "terminal.env") == "3 entries")
        for value: JSONValue in [provider, [provider], ["providers": provider], [["test-key-1234"]]] {
            #expect(!ConfigSetting.shown(value, of: "terminal.env").contains("test-key-1234"))
            #expect(!ConfigSetting.shown(value, of: "terminal.env").contains("api_key"))
            #expect(ConfigSetting.choice(for: value, of: ["smart", "off"]).isEmpty)
        }
        #expect(ConfigSetting.whereToChange("command_allowlist") == (StockBars.usesMore(isDuo: DuoState.isDuoCurrent) ? "Change this in More › Settings › Approval rules." : "Change this in Settings › Approval rules."))
        #expect(ConfigSetting.whereToChange("approvals.deny").contains("config file"))
    }

    @Test func whatANameSaysIsSecretIsNotShown() {
        let keys: JSONValue = ["test-key-1", "test-key-2"]
        #expect(ConfigSetting.shown(keys, of: "gateway.api_keys") == "2 entries")
        #expect(ConfigSetting.shown(["test-key-1"], of: "tokens") == "1 entry")
        #expect(ConfigSetting.shown("test-key-1", of: "provider.api-key") == "(set)")
        #expect(ConfigSetting.shown(1234, of: "Bot.Password") == "(set)")
        for value: JSONValue? in [nil, "", []] { #expect(ConfigSetting.shown(value, of: "api_key") == "(none)") }
        for word in ["key", "keys", "token", "tokens", "secret", "secrets", "password", "passwords"] {
            for name in [word, "a.\(word)", "\(word)_b", "a-\(word)-b"] { #expect(ConfigSetting.namesASecret(name), "\(name)") }
        }
        // A name that only has the letters in it is shown.
        for name in ["keyboard", "display.keyboards", "max_tokenizer", "monkey.list", "secretary"] {
            #expect(ConfigSetting.shown(keys, of: name) == "test-key-1\ntest-key-2", "\(name)")
            #expect(ConfigSetting.shown("plain", of: name) == "plain", "\(name)")
        }
    }
}
