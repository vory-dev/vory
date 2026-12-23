import Foundation
import SwiftUI
import VoryCore

/// Which tabs sit in the bar and in what order. Persisted as a comma-separated list of
/// `AppModel.AppTab` raw values under `tabLayout` (or `tabLayout.duo` on the iPhone Duo, where
/// `tabLayout` is never written); Chats and Settings are always present so the user can never lock
/// themselves out of a screen that gets them back here.
struct TabLayout: Equatable, Sendable {
    static let storageKey = "tabLayout"
    static let duoStorageKey = "tabLayout.duo"
    static let required: [AppModel.AppTab] = [.chats, .settings]
    /// Four on the bar, like Messages, with the compose button floating beside it.
    #if os(macOS)
    /// The Mac's sidebar has room for every page.
    static let maxTabs = AppModel.AppTab.allCases.count
    #else
    static let maxTabs = 4
    #endif
    /// Five on the iPhone Duo's bar, in every pose.
    static let duoMaxTabs = 5

    static func maxTabs(isDuo: Bool, stockBars: Bool = StockBars.enabled) -> Int {
        #if os(macOS)
        return maxTabs
        #else
        return StockBars.usesMore(isDuo: isDuo, enabled: stockBars) ? duoMaxTabs : maxTabs
        #endif
    }

    let maxTabs: Int
    var isFull: Bool { tabs.count >= maxTabs }
    static let `default` = TabLayout(tabs: [.dashboard, .chats, .bots, .settings])
    static let duoDefault = TabLayout(tabs: [.bots, .chats, .cron, .dashboard, .settings], maxTabs: duoMaxTabs)
    /// Set once the one-time switch to the Home-first default has run on this phone.
    static let homeFirstAppliedKey = "tabLayout.homeFirstApplied"

    private(set) var tabs: [AppModel.AppTab]

    init(tabs: [AppModel.AppTab], maxTabs: Int = Self.maxTabs) {
        self.maxTabs = maxTabs
        self.tabs = Self.normalize(tabs, maxTabs: maxTabs)
    }

    /// Parses the stored string; unknown names are dropped, missing required tabs are re-added.
    static func parse(_ raw: String?) -> TabLayout {
        parse(raw, maxTabs: Self.maxTabs, defaultLayout: .default)
    }

    private static func parse(_ raw: String?, maxTabs: Int, defaultLayout: TabLayout) -> TabLayout {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return defaultLayout }
        let parsed = raw.split(separator: ",").compactMap { AppModel.AppTab(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        return TabLayout(tabs: parsed, maxTabs: maxTabs)
    }

    /// Single reader for Duo and non-Duo layouts from raw strings (for `@AppStorage` views).
    /// On a Duo, reads `tabLayout.duo`; while unset, returns `duoDefault` if `tabLayout` is unset
    /// or equals the old four-tab default in its exact order, and otherwise keeps the person's own
    /// picks in their order with the five-tab cap.
    /// Off the Duo with `stockBars` on, reads `tabLayout` with the same five-tab cap and default
    /// upgrade rule so fresh installs get five tabs while custom picks stay in order.
    static func resolved(raw: String?, duoRaw: String?, isDuo: Bool, stockBars: Bool = StockBars.enabled) -> TabLayout {
        #if os(macOS)
        return parse(raw)
        #else
        if isDuo {
            if let duoRaw, !duoRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return parse(duoRaw, maxTabs: duoMaxTabs, defaultLayout: .duoDefault)
            }
        } else if !stockBars {
            return parse(raw)
        }
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .duoDefault }
        let legacy = parse(raw, maxTabs: duoMaxTabs, defaultLayout: .duoDefault)
        if legacy.tabs == Self.default.tabs { return .duoDefault }
        return legacy
        #endif
    }

    /// Single reader from `UserDefaults`.
    static func load(from defaults: UserDefaults = .standard, isDuo: Bool, stockBars: Bool = StockBars.enabled) -> TabLayout {
        resolved(
            raw: defaults.string(forKey: storageKey),
            duoRaw: defaults.string(forKey: duoStorageKey),
            isDuo: isDuo,
            stockBars: stockBars
        )
    }

    /// Single writer to `UserDefaults`: writes `tabLayout.duo` on a Duo and never writes `tabLayout`.
    static func save(_ layout: TabLayout, to defaults: UserDefaults = .standard, isDuo: Bool) {
        #if os(macOS)
        defaults.set(layout.encoded, forKey: storageKey)
        #else
        defaults.set(layout.encoded, forKey: isDuo ? duoStorageKey : storageKey)
        #endif
    }

    /// Single writer for `@AppStorage` views: writes `duoRaw` on a Duo and leaves `raw` untouched.
    static func store(_ layout: TabLayout, raw: inout String, duoRaw: inout String, isDuo: Bool) {
        #if os(macOS)
        raw = layout.encoded
        #else
        if isDuo {
            duoRaw = layout.encoded
        } else {
            raw = layout.encoded
        }
        #endif
    }

    var encoded: String { tabs.map(\.rawValue).joined(separator: ",") }

    func contains(_ tab: AppModel.AppTab) -> Bool { tabs.contains(tab) }

    /// Tabs to render. Bots lists the gateway's profiles, so it is always available; `hasBotMode`
    /// is kept for callers that still pass it and only gates the hosted-rooms section inside.
    /// `hiding` leaves out pages the gateway cannot show (the Board without its plugin) without
    /// touching the saved layout: they come back by themselves.
    func visible(hasBotMode: Bool = true, hiding: Set<AppModel.AppTab> = []) -> [AppModel.AppTab] { tabs.filter { !hiding.contains($0) } }

    mutating func set(_ tab: AppModel.AppTab, enabled: Bool) {
        if Self.required.contains(tab) { return }
        if enabled, !tabs.contains(tab) {
            if isFull { return }
            // New tabs go before Settings so Settings stays last, like the system apps.
            let at = tabs.firstIndex(of: .settings) ?? tabs.endIndex
            tabs.insert(tab, at: at)
        } else if !enabled {
            tabs.removeAll { $0 == tab }
        }
    }

    mutating func move(fromOffsets: IndexSet, toOffset: Int) {
        tabs.move(fromOffsets: fromOffsets, toOffset: toOffset)
        tabs = Self.normalize(tabs, maxTabs: maxTabs)
    }

    /// De-duplicates and keeps Chats and Settings present; any order is fine, theirs included.
    private static func normalize(_ input: [AppModel.AppTab], maxTabs: Int) -> [AppModel.AppTab] {
        var seen = Set<AppModel.AppTab>()
        var out = input.filter { seen.insert($0).inserted }
        if !out.contains(.chats) { out.insert(.chats, at: 0) }
        if !out.contains(.settings) { out.append(.settings) }
        // Drop optional tabs from the end until the layout fits `maxTabs`, keeping Chats and Settings.
        while out.count > maxTabs, let i = out.lastIndex(where: { !required.contains($0) }) { out.remove(at: i) }
        return out
    }
}
