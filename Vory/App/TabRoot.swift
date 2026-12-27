#if os(iOS)
import SwiftUI
import UIKit
import VoryCore

/// Marks a tab's root page: on screen means the tab is at its root. Chats reports through its
/// navigation path instead (a pushed chat keeps the list alive underneath). A tap on the tab
/// while deeper pops the stack the way a swipe back would, animated.
struct TabRoot: ViewModifier {
    @Environment(AppModel.self) private var model
    /// The page's pull-to-refresh state when its `.reloadable` is applied outside this marker
    /// (Bots, Files): by environment then, by preference when it sits inside (Home, Projects,
    /// the Board, Status, Sessions, Tasks). The bar's title capsule hosts the wheel either way;
    /// Bots and Files had no wheel (2026-10-12).
    @Environment(PullRefreshState.self) private var pullAround: PullRefreshState?
    @State private var pullBelow: PullRefreshState?
    var tab: AppModel.AppTab
    /// The page is the list's column of a split view (Bots on the open Duo).
    var inColumn = false
    private func publishPull() { guard !model.isDuo, !StockBars.enabled else { return }; model.pullStates[tab] = pullBelow ?? pullAround }
    func body(content: Content) -> some View {
        content
            // The bar draws this page's actions (`barTab`); the page leaves its own out.
            .environment(\.barTab, tab)
            // Every root page shares the Chats page's heading (2026-10-12); the pull-to-
            // refresh wheel sits beside it on the pages that can refresh.
            .pageHeading(tab.title(isDuo: model.isDuo), on: (inColumn || !model.wideLayout) && !MorphTopBar.active(model), narrow: inColumn && !model.wideLayout)
            // On the Duo, every root tab carries the shared vertical strip items (Search, Bot, Compose) or upright Compose.
            .duoRootToolbar(tab: tab, includeLeadingBot: !inColumn, includeCompose: !inColumn || !model.wideLayout)
            // Out of the accessibility tree while another tab is up. RootView hides the whole
            // page, but that flag sits outside the navigation stack, a UIKit container the flag
            // does not pass through: Home's blocks, bots and chat rows stayed in the Chats
            // tab's tree, off-screen, and VoiceOver and XCTest found the same chat twice (#326).
            .accessibilityHidden(model.selectedTab != tab)
            // The page's pull-to-refresh state, for the bar's title capsule to host its wheel.
            .onPreferenceChange(PullRefreshKey.self) { r in Task { @MainActor in pullBelow = r.state; publishPull() } }
            .onChange(of: pullAround.map(ObjectIdentifier.init), initial: true) { _, _ in publishPull() }
            // Registers this tab's stack for `TabPageAccessibility` on non-Duo iPhones; room is 0.
            .background(TopBarRoomProbe(tab: tab, room: 0).frame(width: 0, height: 0))
            .background(PopToRootProbe(tab: tab))
            // Non-Duo MorphTopBar chrome & arrival probe only; on Duo, `.pageHeading`, `.duoRootToolbar`,
            // and `DuoChatsRootBarBridge` own the stock bar and root tracking with no extra child VC.
            .modifier(TabRootMorphChrome(tab: tab, morphActive: MorphTopBar.active(model), isDuo: model.isDuo))
    }
}

/// A zero-size view under a tab's root page that finds the UIKit navigation controller behind
/// the NavigationStack and pops it to the root, animated, whenever `popToRoot` bumps.
private struct PopToRootProbe: UIViewRepresentable {
    @Environment(AppModel.self) private var model
    var tab: AppModel.AppTab

    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: UIView, context: Context) {
        let bump = model.popToRoot[tab, default: 0]
        guard bump != context.coordinator.seen else { return }
        context.coordinator.seen = bump
        guard bump > 0 else { return }
        DispatchQueue.main.async {
            var r: UIResponder? = v
            while let n = r { if let nav = n as? UINavigationController { nav.popToRootViewController(animated: true); return }; r = n.next }
            // The probe sits in the root page, which is inside the stack's hosting controller.
            if let nav = v.parentViewController?.navigationController { nav.popToRootViewController(animated: true) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var seen = 0 }
}

extension UIView {
    var parentViewController: UIViewController? {
        var r: UIResponder? = self
        while let n = r { if let vc = n as? UIViewController { return vc }; r = n.next }
        return nil
    }
}

/// Takes Apple's tab bar away while this pushed page is in front (`StockBars.pageHidesTabBar`). With the switch off nothing is
/// put on the page.
private struct HidesStockTabBar: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.wideLayout) private var wide
    var alsoWide: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if StockBars.enabled {
            content.background(DuoTabBarHider(active: StockBars.pageHidesTabBar(isDuo: model.isDuo, wide: wide, alsoWide: alsoWide)))
        } else {
            content
        }
    }
}

extension View {
    func tabRoot(_ tab: AppModel.AppTab, inColumn: Bool = false) -> some View { modifier(TabRoot(tab: tab, inColumn: inColumn)) }
    func hidesStockTabBar(alsoWide: Bool = false) -> some View { modifier(HidesStockTabBar(alsoWide: alsoWide)) }
}

extension AppModel {
    /// The selection of Apple's tab bar. Picking the tab that is already in front takes it back to its first page, and the
    /// page hears that it was picked again.
    var stockTabSelection: Binding<AppTab> {
        Binding(
            get: { self.selectedTab },
            set: { newTab in
                if self.composeReturnTab != nil { self.composeReturnTab = nil }
                if newTab == self.selectedTab {
                    #if DEBUG
                    ChatPathProbe.shared.note("tab reselect \(newTab) atRoot \(self.tabAtRoot[newTab].map { $0 ? "yes" : "no" } ?? "unset")")
                    #endif
                    if self.tabAtRoot[newTab] == false {
                        self.popToRoot[newTab, default: 0] += 1
                    }
                    self.tabReselected[newTab, default: 0] += 1
                } else {
                    self.selectedTab = newTab
                }
            }
        )
    }
}

extension AppModel.AppTab {
    /// The number on the tab in Apple's tab bar: Chats counts waiting cards; Settings counts the reasons listed at the top of
    /// its page (#824), as Vory's own tab bar does.
    func badgeCount(chatsWaiting: Int, botsWaiting: Int = 0, settingsReasons: [SettingsAttention.Reason]) -> Int {
        switch self {
        case .chats: return chatsWaiting
        case .bots: return botsWaiting
        case .settings: return settingsReasons.count
        default: return 0
        }
    }

    /// The same in a bar with these `tabs`. A Bot Chat that waits counts on Bots, whose row says so, and on Chats where the bar has no Bots.
    @MainActor func badgeCount(of runtime: GatewayRuntime?, in tabs: [Self], settingsReasons: [SettingsAttention.Reason]) -> Int {
        let kept = tabs.contains(.bots) ? runtime?.botsKept : nil
        let chats = runtime?.chatsWaiting.count(where: { kept?.hasRow(for: $0) != true }) ?? 0
        return badgeCount(chatsWaiting: chats, botsWaiting: kept?.waiting ?? 0, settingsReasons: settingsReasons)
    }
}
#endif
