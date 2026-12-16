#if os(iOS)
import SwiftUI
import VoryCore

/// Apple's stock `TabView` host for normal iPhones and iPads when `StockBars.enabled` is on.
/// Uses the default tab view style so iPhones and compact iPad windows show a bottom tab bar
/// and regular-width iPad windows show Apple's floating top tab bar (no left sidebar).
struct StandardTabView<Content: View>: View {
    @Environment(AppModel.self) private var model
    var tabs: [AppModel.AppTab]
    @ViewBuilder var content: (AppModel.AppTab) -> Content

    var body: some View {
        TabView(selection: model.stockTabSelection) {
            ForEach(tabs, id: \.self) { tab in
                Tab(value: tab) {
                    content(tab)
                        .environment(\.botsLive, model.selectedTab == tab)
                } label: {
                    tabLabel(for: tab)
                }
                .badge(badgeCount(for: tab))
            }
        }
        .tabBarMinimizeBehavior(.automatic)
    }

    @ViewBuilder private func tabLabel(for tab: AppModel.AppTab) -> some View {
        Label {
            Text(tab.title(isDuo: false, stockBars: true))
        } icon: {
            if tab == .bots {
                Image(DuoTabLabel.botsSymbolName)
            } else {
                Image(systemName: tab.symbol(isDuo: false, stockBars: true))
            }
        }
    }

    private func badgeCount(for tab: AppModel.AppTab) -> Int {
        tab.badgeCount(chatsWaiting: model.runtime?.needsAttention.count ?? 0, settingsReasons: SettingsAttention.reasons(for: model))
    }
}
#endif
