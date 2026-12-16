import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Vory

/// Apple's bars on the iPhone and the iPad are off until every page is ready for them (`StockBars`): what the app decides with
/// the switch in it is what it decided without.
@Suite struct StockBarsTests {
    @Test func noChatHasABarFromTheSwitch() {
        for isDuo in [false, true] {
            for wide in [false, true] {
                #expect(!StockBars.chatHasBar(isDuo: isDuo, wide: wide), "isDuo \(isDuo), wide \(wide)")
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

    /// Read in the source, since these tests run in a DEBUG build: without its DEBUG lines the switch only says off.
    @Test func theSwitchIsOffInARelease() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Vory/App/StockBars.swift"), encoding: .utf8)
        let lines = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = try #require(lines.firstIndex(of: "nonisolated static let enabled: Bool = {"))
        let last = try #require(lines[first...].firstIndex(of: "}()"))
        var release: [String] = []
        var debug = false
        for line in lines[(first + 1)..<last] {
            switch line {
            case "#if DEBUG": debug = true
            case "#endif": debug = false
            default: if !debug { release.append(line) }
            }
        }
        #expect(release == ["return false"])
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

    /// The open Duo held upright comes first: its bar, the one an iPhone's chat would get, is what this reads.
    @MainActor @Test func anIPhonesChatHasNoBarOfApples() throws {
        let page = ConversationView(route: ChatRoute(storedID: "a chat", title: "Soil"))
        let duo = try bar(over: page, isDuo: true)
        #expect(duo.shown && duo.buttons > 0, "nothing read: \(duo)")
        let phone = try bar(over: page, isDuo: false)
        #expect(!phone.shown && phone.buttons == 0, "\(phone)")
    }

    /// New Chat stands in Apple's bar on the Duo only, as on an iPhone it's beside the tabs.
    @MainActor @Test func anIPhonesTabHasNoNewChatInApplesBar() throws {
        let page = Color.clear.tabRoot(.bots)
        let duo = try bar(over: page, isDuo: true)
        #expect(duo.buttons > 0, "nothing read: \(duo)")
        let phone = try bar(over: page, isDuo: false)
        #expect(phone.buttons == 0, "\(phone)")
    }

    @MainActor @Test func anIPhoneKeepsVorysBarsAndTheirRoom() {
        let wasDuo = DuoState.shared.isDuo
        defer { DuoState.shared.isDuo = wasDuo }
        DuoState.shared.isDuo = false
        let model = AppModel()
        model.wideLayout = false
        model.selectedTab = .bots
        #expect(MorphTopBar.on)
        #expect(MorphTopBar.active(model))
        #expect(model.tabBarReserved)
        #expect(model.tabBarReservedAtRest)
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
    #endif
}
