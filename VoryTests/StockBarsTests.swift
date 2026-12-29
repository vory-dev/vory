import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Vory

/// Apple's bars on the iPhone and the iPad (`StockBars`): what the app decides with the switch on by default on iOS,
/// with the switch off, and on macOS where it stays off.
@Suite struct StockBarsTests {
    @Test func noChatHasABarWithTheSwitchOff() {
        for isDuo in [false, true] {
            for wide in [false, true] {
                #expect(!StockBars.chatHasBar(isDuo: isDuo, wide: wide, enabled: false), "isDuo \(isDuo), wide \(wide)")
            }
        }
    }

    /// With the switch on: an iPhone's chat, and an iPad's in a narrow window. The Duo's bar comes without it.
    @Test func withTheSwitchOnANarrowWindowHasOne() {
        #expect(StockBars.chatHasBar(isDuo: false, wide: false, enabled: true))
        #expect(!StockBars.chatHasBar(isDuo: false, wide: true, enabled: true))
        #expect(!StockBars.chatHasBar(isDuo: true, wide: false, enabled: true))
        #expect(!StockBars.chatHasBar(isDuo: true, wide: true, enabled: true))
    }

    /// The title is the pill on the Duo, whatever the switch says, and on an iPhone with Apple's bar. An iPad has none, in a
    /// narrow window either.
    @Test func theTitleIsThePillOnTheDuoAndInAnIPhonesBar() {
        for wide in [false, true] {
            for enabled in [false, true] {
                #expect(StockBars.titleIsPill(isDuo: true, isPhone: true, wide: wide, enabled: enabled), "Duo, wide \(wide), enabled \(enabled)")
                #expect(StockBars.titleIsPill(isDuo: false, isPhone: true, wide: wide, enabled: enabled) == (enabled && !wide), "iPhone, wide \(wide), enabled \(enabled)")
                #expect(!StockBars.titleIsPill(isDuo: false, isPhone: false, wide: wide, enabled: enabled), "iPad, wide \(wide), enabled \(enabled)")
            }
        }
    }

    #if os(iOS)
    /// The same with the switch as iOS has it by default. Under -vory-custom-bars the switch is off, so this is NOT TESTED.
    @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func byDefaultANarrowWindowHasOne() {
        #expect(StockBars.chatHasBar(isDuo: false, wide: false))
        #expect(!StockBars.chatHasBar(isDuo: false, wide: true))
        #expect(!StockBars.chatHasBar(isDuo: true, wide: false))
    }
    #endif

    /// Only the open Duo upright keeps the tab bar under a chat: its Chats page is a split view in a window that isn't wide.
    @Test func theTabBarStaysInAChatOnTheOpenDuoUprightOnly() {
        #expect(StockBars.staysInChat(isDuo: true, split: true, wide: false))
        #expect(!StockBars.staysInChat(isDuo: true, split: true, wide: true))    // on its side, or as a book
        #expect(!StockBars.staysInChat(isDuo: true, split: false, wide: false))  // closed
        for split in [false, true] {
            for wide in [false, true] {
                #expect(!StockBars.staysInChat(isDuo: false, split: split, wide: wide), "split \(split), wide \(wide)")
            }
        }
    }

    @Test func noPageHidesApplesTabBarWithTheSwitchOff() {
        for isDuo in [false, true] {
            for wide in [false, true] {
                for alsoWide in [false, true] {
                    #expect(!StockBars.pageHidesTabBar(isDuo: isDuo, wide: wide, alsoWide: alsoWide, enabled: false), "isDuo \(isDuo), wide \(wide), alsoWide \(alsoWide)")
                }
            }
        }
    }

    /// With the switch on: in a narrow window, in a wide one only for a page that asks for it, and never on the Duo.
    @Test func withTheSwitchOnAPageHidesItOffTheDuo() {
        #expect(StockBars.pageHidesTabBar(isDuo: false, wide: false, alsoWide: false, enabled: true))
        #expect(StockBars.pageHidesTabBar(isDuo: false, wide: false, alsoWide: true, enabled: true))
        #expect(!StockBars.pageHidesTabBar(isDuo: false, wide: true, alsoWide: false, enabled: true))
        #expect(StockBars.pageHidesTabBar(isDuo: false, wide: true, alsoWide: true, enabled: true))
        for wide in [false, true] {
            #expect(!StockBars.pageHidesTabBar(isDuo: true, wide: wide, alsoWide: true, enabled: true))
        }
    }

    #if os(iOS)
    /// The same with the switch as iOS has it by default. Under -vory-custom-bars the switch is off, so this is NOT TESTED.
    @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func byDefaultAPageHidesItOffTheDuo() {
        #expect(StockBars.pageHidesTabBar(isDuo: false, wide: false, alsoWide: false))
        #expect(StockBars.pageHidesTabBar(isDuo: false, wide: true, alsoWide: true))
        #expect(!StockBars.pageHidesTabBar(isDuo: false, wide: true, alsoWide: false))
        #expect(!StockBars.pageHidesTabBar(isDuo: true, wide: false, alsoWide: true))
    }
    #endif

    @Test func fiveTabsAndMoreWithTheSwitchOn() {
        #expect(StockBars.usesMore(isDuo: true, enabled: false))
        #expect(StockBars.usesMore(isDuo: true, enabled: true))
        #expect(!StockBars.usesMore(isDuo: false, enabled: false))
        #expect(StockBars.usesMore(isDuo: false, enabled: true))
        #if os(macOS)
        #expect(!StockBars.usesMore(isDuo: false))
        #else
        #expect(TabLayout.maxTabs(isDuo: false, stockBars: false) == 4)
        #expect(TabLayout.maxTabs(isDuo: false, stockBars: true) == 5)
        // Fresh install and untouched old 4-tab default get the five-tab default.
        let fresh = TabLayout.resolved(raw: nil, duoRaw: nil, isDuo: false, stockBars: true)
        #expect(fresh.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        #expect(fresh.maxTabs == 5)
        let oldDefault = TabLayout.resolved(raw: "dashboard,chats,bots,settings", duoRaw: nil, isDuo: false, stockBars: true)
        #expect(oldDefault.tabs == [.bots, .chats, .cron, .dashboard, .settings])
        // Custom picks stay in their saved order with the five-tab cap and More in place of Settings.
        let custom = TabLayout.resolved(raw: "chats,files,projects,settings", duoRaw: nil, isDuo: false, stockBars: true)
        #expect(custom.tabs == [.chats, .files, .projects, .settings])
        #expect(custom.maxTabs == 5)
        #expect(AppModel.AppTab.settings.title(isDuo: false, stockBars: true) == "More")
        #expect(AppModel.AppTab.settings.symbol(isDuo: false, stockBars: true) == "ellipsis.circle")
        #expect(SettingsPage.gateways.path(isDuo: false, stockBars: true) == "More › Gateways and Status")
        #expect(SettingsPage.system.path(isDuo: false, stockBars: true) == "More › System")
        #expect(SettingsPage.appearance.path(isDuo: false, stockBars: true) == "More › Settings › Appearance")
        #endif
    }

    /// StockBars is always off on macOS (including DEBUG) so shared views never flip Mac behavior.
    @Test func stockBarsIsAlwaysOffOnMacOS() throws {
        #if os(macOS)
        #expect(!StockBars.enabled)
        #expect(!StockBars.chatHasBar(isDuo: false, wide: false))
        #expect(!StockBars.pageHidesTabBar(isDuo: false, wide: false, alsoWide: true))
        #expect(!StockBars.usesMore(isDuo: false))
        #endif
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Vory/App/StockBars.swift"), encoding: .utf8)
        let lines = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = try #require(lines.firstIndex(of: "nonisolated static let enabled: Bool = {"))
        let last = try #require(lines[first...].firstIndex(of: "}()"))
        let body = Array(lines[(first + 1)..<last])
        let macStart = try #require(body.firstIndex(of: "#if os(macOS)"))
        let macElse = try #require(body[(macStart + 1)...].firstIndex(of: "#else"))
        let macBranch = Array(body[(macStart + 1)..<macElse])
        #expect(macBranch == ["return false"])
    }

    /// Read in the source, since these tests run in a DEBUG build: without its DEBUG lines the iOS switch says on.
    @Test func theSwitchIsOnInARelease() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Vory/App/StockBars.swift"), encoding: .utf8)
        let lines = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = try #require(lines.firstIndex(of: "nonisolated static let enabled: Bool = {"))
        let last = try #require(lines[first...].firstIndex(of: "}()"))
        let body = Array(lines[(first + 1)..<last])
        let macElse = try #require(body.firstIndex(of: "#else"))
        let iosEnd = try #require(body.lastIndex(of: "#endif"))
        var release: [String] = []
        var debug = false
        for line in body[(macElse + 1)..<iosEnd] {
            switch line {
            case "#if DEBUG": debug = true
            case "#endif": debug = false
            default: if !debug { release.append(line) }
            }
        }
        #expect(release == ["return true"])
    }

    #if os(iOS)
    /// `value` of the navigation stack in `content`, shown in a window an iPhone's size, on the Duo or not.
    @MainActor private func read<Content: View, Value>(_ content: Content, isDuo: Bool, _ value: (UINavigationController) throws -> Value) throws -> Value {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wasDuo = DuoState.shared.isDuo
        DuoState.shared.isDuo = isDuo
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
        }
        let model = AppModel()
        model.wideLayout = false
        model.tabBarVertical = false
        model.selectedTab = .bots
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: content.environment(model))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        var queue: [UIViewController] = [host]
        var found: UINavigationController?
        while found == nil, !queue.isEmpty {
            let controller = queue.removeFirst()
            found = controller as? UINavigationController
            queue.append(contentsOf: controller.children)
        }
        return try value(try #require(found))
    }

    private struct Bar { var shown: Bool; var buttons: Int }

    /// Apple's bar over `page`: whether it's there, and the buttons at its trailing end.
    @MainActor private func bar<Page: View>(over page: Page, isDuo: Bool) throws -> Bar {
        try read(NavigationStack { page }, isDuo: isDuo) { nav in
            let item = try #require(nav.topViewController?.navigationItem)
            let buttons = item.trailingItemGroups.flatMap(\.barButtonItems) + (item.rightBarButtonItems ?? [])
            return Bar(shown: !nav.isNavigationBarHidden, buttons: Set(buttons.map(ObjectIdentifier.init)).count)
        }
    }

    /// With the switch on, an iPhone chat uses the same stock navigation bar as the open Duo upright.
    @MainActor @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func anIPhonesChatHasApplesBar() throws {
        let page = ConversationView(route: ChatRoute(storedID: "a chat", title: "Soil"))
        let duo = try bar(over: page, isDuo: true)
        #expect(duo.shown && duo.buttons > 0, "nothing read: \(duo)")
        let phone = try bar(over: page, isDuo: false)
        #expect(phone.shown && phone.buttons > 0, "\(phone)")
    }

    /// With the switch on, New Chat stands in Apple's bar on both the Duo and a normal iPhone.
    @MainActor @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func anIPhonesTabHasNewChatInApplesBar() throws {
        let page = Color.clear.tabRoot(.bots)
        let duo = try bar(over: page, isDuo: true)
        #expect(duo.buttons > 0, "nothing read: \(duo)")
        let phone = try bar(over: page, isDuo: false)
        #expect(phone.buttons > 0, "\(phone)")
    }

    /// `page` pushed over an empty one: whether it takes Apple's tab bar away, and whether the view that does it is there.
    @MainActor private func pushed<Page: View>(_ page: Page, isDuo: Bool) throws -> (hides: Bool, hider: Bool) {
        let stack = NavigationStack(path: .constant([1])) {
            Color.clear.navigationDestination(for: Int.self) { _ in page }
        }
        return try read(stack, isDuo: isDuo) { nav in
            try #require(nav.viewControllers.count == 2, "the page wasn't pushed")
            let top = try #require(nav.topViewController)
            var queue = [top]
            var hider = false
            while !hider, !queue.isEmpty {
                let controller = queue.removeFirst()
                hider = controller is DuoTabBarHider.Controller
                queue.append(contentsOf: controller.children)
            }
            return (top.hidesBottomBarWhenPushed, hider)
        }
    }

    /// With the switch on, a pushed chat hides Apple's tab bar on both the Duo and a normal iPhone.
    @MainActor @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func anIPhonesChatHidesApplesTabBar() throws {
        let page = ConversationView(route: ChatRoute(storedID: "a chat", title: "Soil"))
        let duo = try pushed(page, isDuo: true)
        #expect(duo.hides && duo.hider, "nothing read: \(duo)")
        let phone = try pushed(page, isDuo: false)
        #expect(phone.hides && phone.hider, "\(phone)")
    }

    /// A chat inside the Chats split detail column leaves tab bar visibility to the split view instead of `DuoTabBarHider`.
    @MainActor @Test func aDetailColumnChatDoesNotHideApplesTabBarViaHider() throws {
        let detail = ConversationView(route: ChatRoute(storedID: "a chat", title: "Soil"), inChats: true, inDetailColumn: true)
        let result = try pushed(detail, isDuo: true)
        #expect(!result.hides, "detail column chat should not activate DuoTabBarHider: \(result)")
    }

    /// Group chats and the Companion's setup hide Apple's tab bar off the Duo when the switch is on, leaving the Duo unchanged.
    @MainActor @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func aPageThatHidesApplesTabBarDoesSoOffTheDuo() throws {
        let there = try pushed(Color.clear.background(DuoTabBarHider(active: true)), isDuo: false)
        #expect(there.hides && there.hider, "nothing read: \(there)")
        let phone = try pushed(Color.clear.hidesStockTabBar(alsoWide: true), isDuo: false)
        #expect(phone.hides && phone.hider, "phone: \(phone)")
        let duo = try pushed(Color.clear.hidesStockTabBar(alsoWide: true), isDuo: true)
        #expect(!duo.hides, "duo: \(duo)")
    }

    @MainActor @Test(.enabled(if: StockBars.enabled, "NOT TESTED: StockBars.enabled is off (-vory-custom-bars)"))
    func anIPhoneUsesApplesBarsWithoutCustomBarRoom() {
        let wasDuo = DuoState.shared.isDuo
        defer { DuoState.shared.isDuo = wasDuo }
        DuoState.shared.isDuo = false
        let model = AppModel()
        model.wideLayout = false
        model.selectedTab = .bots
        #expect(!MorphTopBar.on)
        #expect(!MorphTopBar.active(model))
        #expect(!model.tabBarReserved)
        #expect(!model.tabBarReservedAtRest)
    }

    /// The selection that Apple's tab bar gets: the tab in front picked again goes back to its first page.
    @MainActor @Test func pickingTheTabInFrontGoesBackToItsFirstPage() {
        let model = AppModel()
        model.selectedTab = .bots
        model.composeReturnTab = .chats
        model.tabAtRoot[.bots] = false
        let selection = model.stockTabSelection
        #expect(selection.wrappedValue == .bots)

        selection.wrappedValue = .bots
        #expect(model.popToRoot[.bots] == 1)
        #expect(model.tabReselected[.bots] == 1)
        #expect(model.composeReturnTab == nil)

        model.tabAtRoot[.bots] = true
        selection.wrappedValue = .bots
        #expect(model.popToRoot[.bots] == 1)
        #expect(model.tabReselected[.bots] == 2)

        selection.wrappedValue = .settings
        #expect(model.selectedTab == .settings)
        #expect(model.popToRoot[.settings] == nil)
        #expect(model.tabReselected[.settings] == nil)
    }

    /// `StandardTabView` mounts UIKit's stock `UITabBarController` with all five tabs and More in place of Settings.
    @MainActor @Test func standardTabViewMountsAStockTabBarController() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        let model = AppModel()
        model.wideLayout = false
        let tabs: [AppModel.AppTab] = [.bots, .chats, .cron, .dashboard, .settings]
        let host = UIHostingController(rootView: StandardTabView(tabs: tabs) { _ in Color.clear }.environment(model))
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        var queue: [UIViewController] = [host]
        var found: UITabBarController?
        while found == nil, !queue.isEmpty {
            let controller = queue.removeFirst()
            found = controller as? UITabBarController
            queue.append(contentsOf: controller.children)
        }
        let tbc = try #require(found, "StandardTabView did not mount a UITabBarController")
        #expect(tbc.tabBar.items?.count == 5)
        #expect(tbc.tabBar.items?.map { $0.title ?? "" } == ["Bots", "Chats", "Tasks", "Home", "More"])
    }

    /// `NoChatPlaceholder` does not add a duplicate New Chat button on non-Duo devices (wide iPad keeps New Chat on `ChatListView`).
    @MainActor @Test func noChatPlaceholderDoesNotEmitTrailingComposeOffTheDuo() throws {
        let duo = try bar(over: NoChatPlaceholder(listOver: false), isDuo: true)
        #expect(duo.buttons > 0, "Duo placeholder should keep its toolbar button")
        let phone = try bar(over: NoChatPlaceholder(listOver: false), isDuo: false)
        #expect(phone.buttons == 0, "non-Duo placeholder must not duplicate chats.new: \(phone)")
    }

    @MainActor @Test func voiceSettingsCopyReflectsStockBarsMenu() {
        let onText = VoiceSettingsView.voiceModeWhere(isDuo: false, stockBars: true)
        #expect(onText.contains("New Chat's press-and-hold menu"))
        #expect(!onText.contains("mic beside the compose button"))
        let duoText = VoiceSettingsView.voiceModeWhere(isDuo: true, stockBars: false)
        #expect(duoText.contains("New Chat's press-and-hold menu"))
        #expect(!duoText.contains("mic beside the compose button"))
        let offText = VoiceSettingsView.voiceModeWhere(isDuo: false, stockBars: false)
        #expect(!offText.contains("New Chat's press-and-hold menu"))
    }
    #endif
}
