import CoreGraphics

/// Rules for a chat's stock vertical navigation bar on the iPhone Duo (`model.tabBarVertical`).
/// Pure and platform-independent so unit tests and macOS builds share it cleanly.
enum VerticalChatBar {
    /// Whether the chat's vertical side strip should include a Back item.
    /// - Closed Duo (`!wide`): always true from the first frame.
    /// - Open Duo on its side / book (`wide`): true once the chat pane's leading edge is measured
    ///   and sits at the window's leading safe area (sidebar hidden / `detailOnly`); false while
    ///   the chat list stands beside the chat (`doubleColumn`) or before the first measure.
    /// - In the Chats page's detail column there (`sidebarButton`): never, the split view's own Show
    ///   Sidebar is the way to the list.
    nonisolated static func showsBack(barsVertical: Bool, wide: Bool, paneMeasured: Bool, paneMinX: CGFloat, safeLeading: CGFloat,
                                      sidebarButton: Bool = false) -> Bool {
        guard barsVertical else { return false }
        if !wide { return true }
        if sidebarButton { return false }
        return paneMeasured && paneMinX <= safeLeading + 1
    }
}
