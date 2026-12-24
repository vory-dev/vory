/// Apple's tab bar and navigation bars on the iPhone and the iPad, in place of Vory's own (`VoryTabBar`, `MorphTopBar`). One
/// switch for both and for what goes with them, so that a page never has two bars or two New Chat buttons. The iPhone Duo has
/// Apple's bars already and doesn't ask.
enum StockBars {
    /// Fixed for a launch. Always off on macOS (including DEBUG). On iOS, a DEBUG build takes `-vory-stock-bars`
    /// and `-vory-custom-bars`, from the arguments kept for a launch by a link too (`DemoMode.given`).
    nonisolated static let enabled: Bool = {
        #if os(macOS)
        return false
        #else
        #if DEBUG
        if DemoMode.given.contains("-vory-stock-bars") { return true }
        if DemoMode.given.contains("-vory-custom-bars") { return false }
        #endif
        return true
        #endif
    }()

    /// Whether an open chat has Apple's bar along the top because of the switch: on an iPhone and in an iPad's narrow window.
    /// A chat in a wide window keeps its own header, and the Duo's bar doesn't depend on the switch.
    nonisolated static func chatHasBar(isDuo: Bool, wide: Bool, enabled: Bool = StockBars.enabled) -> Bool { enabled && !isDuo && !wide }

    /// Whether a pushed page takes Apple's tab bar away because of the switch. A wide window keeps it, unless the page has
    /// `alsoWide`. On the Duo only a chat takes it away, and that doesn't depend on the switch.
    nonisolated static func pageHidesTabBar(isDuo: Bool, wide: Bool, alsoWide: Bool, enabled: Bool = StockBars.enabled) -> Bool {
        enabled && !isDuo && (alsoWide || !wide)
    }

    /// Whether the tab bar stays under an open chat: on the open Duo upright (`split`: its Chats page is a split view, with
    /// the list over the chat). Everywhere else what takes the bar away from a chat is as it was.
    nonisolated static func staysInChat(isDuo: Bool, split: Bool, wide: Bool) -> Bool { isDuo && split && !wide }

    /// Whether this device uses the five-tab bar with More in place of Settings: always on the Duo, and on other iPhones
    /// and iPads when the switch is on. On macOS, both `isDuo` and `StockBars.enabled` are false.
    nonisolated static func usesMore(isDuo: Bool, enabled: Bool = StockBars.enabled) -> Bool {
        isDuo || enabled
    }
}
