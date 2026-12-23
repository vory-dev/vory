import Foundation
import SwiftUI
import Testing
@testable import Vory
#if os(iOS)
import UIKit
#endif

#if os(iOS)
/// Verifies that a New Message sheet chat off the Duo opens on top of pushed pages through the app's own
/// `DuoTabNavigationStack`, `tabRoot`/`duoRootToolbar`, `pushedPage()`, and `untitledPage()`.
@MainActor @Suite(.serialized) struct SheetChatDestinationTests {
    private func onScreen(_ page: some View, _ m: AppModel, _ check: (UIViewController) throws -> Void) throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "NOT TESTED: no window scene"
        )
        let wasDuo = DuoState.shared.isDuo
        DuoState.shared.isDuo = false
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: page.environment(m))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        wait()
        try check(host)
    }

    private func findNavControllers(in root: UIViewController) -> [UINavigationController] {
        var found: [UINavigationController] = []
        var queue: [UIViewController] = [root]
        while !queue.isEmpty {
            let controller = queue.removeFirst()
            if let nav = controller as? UINavigationController {
                found.append(nav)
            } else {
                queue.append(contentsOf: controller.children)
            }
        }
        return found
    }

    private func wait() { RunLoop.current.run(until: Date().addingTimeInterval(1)) }

    private func pages(_ nav: UINavigationController) -> Int {
        wait()
        return nav.viewControllers.count
    }

    private func openTheLink(in nav: UINavigationController, kind: String = "plain") throws {
        func list(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            for sub in view.subviews { if let found = list(in: sub) { return found } }
            return nil
        }
        let count = nav.viewControllers.count, row = IndexPath(item: 0, section: 0)
        let links = try #require(nav.topViewController.flatMap { list(in: $0.view) }, "NOT TESTED: no list to tap in")
        links.delegate?.collectionView?(links, didSelectItemAt: row)
        if pages(nav) == count { links.delegate?.collectionView?(links, performPrimaryActionForItemAt: row) }
        try #require(pages(nav) == count + 1, "NOT TESTED: the \(kind) link didn't open its page")
    }

    private func runSheetChatOverPages<V: View>(
        tab: AppModel.AppTab,
        depth: Int,
        _ page: V,
        openPages: (UINavigationController) throws -> Void
    ) throws {
        let m = AppModel()
        m.selectedTab = tab
        let prevPending = DuoState.shared.pendingComposePush
        let prevPushes = DuoState.shared.composedPushByTab
        DuoState.shared.pendingComposePush = nil
        DuoState.shared.composedPushByTab.removeValue(forKey: tab)
        defer {
            DuoState.shared.pendingComposePush = prevPending
            DuoState.shared.composedPushByTab = prevPushes
        }
        try onScreen(page.environment(\.pageTab, tab), m) { host in
            let nav = try #require(findNavControllers(in: host).first, "NOT TESTED: no navigation controller found")
            try openPages(nav)
            let before = nav.viewControllers
            try #require(before.count == depth + 1, "NOT TESTED: setup didn't reach depth \(depth) (got \(before.count) pages)")
            m.stageComposedStart(
                .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                on: tab
            )
            m.consumePendingComposePush()
            let afterOpen = pages(nav)
            #expect(afterOpen == depth + 2, "expected one sheet chat on top of the pushed pages (got \(afterOpen) total, wanted \(depth + 2))")
            #expect(afterOpen - before.count == 1, "opened \(afterOpen - before.count) pages instead of one chat")
            #expect(
                nav.viewControllers.count >= before.count && Array(nav.viewControllers.prefix(before.count)) == before,
                "a pushed page underneath the sheet chat was lost"
            )
            for level in stride(from: depth, through: 0, by: -1) {
                let popped = nav.popViewController(animated: false) != nil
                #expect(popped && pages(nav) == level + 1, "Back didn't return to depth \(level)")
                #expect(nav.topViewController === before[level], "Back didn't land on the page at depth \(level)")
                if level == depth {
                    #expect(DuoState.shared.composedPushByTab[tab] == nil, "composedPushByTab wasn't cleared after Back")
                }
            }
        }
    }

    // MARK: - Six stack shapes through the app's own modifiers

    /// Settings style: 1 plain-link page pushed with `pushedPage()`.
    @Test func settingsStylePlainDepth1() throws {
        try runSheetChatOverPages(
            tab: .settings,
            depth: 1,
            DuoTabNavigationStack(tab: .settings) {
                PlainChainPage(remaining: 1, style: .pushedOnly).tabRoot(.settings)
            }
        ) { nav in
            try openTheLink(in: nav, kind: "plain")
        }
    }

    /// Settings style: 2 plain-link pages deep (`pushedPage()` then `untitledPage()`).
    @Test func settingsStylePlainDepth2() throws {
        try runSheetChatOverPages(
            tab: .settings,
            depth: 2,
            DuoTabNavigationStack(tab: .settings) {
                PlainChainPage(remaining: 2, style: .alternating).tabRoot(.settings)
            }
        ) { nav in
            try openTheLink(in: nav, kind: "plain")
            try openTheLink(in: nav, kind: "plain")
        }
    }

    /// Home style: `DuoTabNavigationStack(tab: .dashboard)` with `.untitledPage()` + `.tabRoot(.dashboard)` and 1 value page.
    @Test func homeStyleValueDepth1() throws {
        try runSheetChatOverPages(
            tab: .dashboard,
            depth: 1,
            HomeStyleHost(plainOverIt: false)
        ) { nav in
            try openTheLink(in: nav, kind: "value")
        }
    }

    /// Home style: 1 value page (`pushedPage()`), then 1 plain page (`pushedPage()` + `untitledPage()`) over it.
    @Test func homeStyleMixedDepth2() throws {
        try runSheetChatOverPages(
            tab: .dashboard,
            depth: 2,
            HomeStyleHost(plainOverIt: true)
        ) { nav in
            try openTheLink(in: nav, kind: "value")
            try openTheLink(in: nav, kind: "plain")
        }
    }

    /// Bots style: `DuoTabNavigationStack(tab: .bots, path: $stack.path)` with `.tabRoot(.bots)` and 1 value page.
    @Test func botsStyleValueDepth1() throws {
        let stack = DestinationPathBox()
        try runSheetChatOverPages(
            tab: .bots,
            depth: 1,
            BotsStyleHost(stack: stack, plainOverIt: false)
        ) { nav in
            stack.path.append(1)
            try #require(pages(nav) == 2 && stack.path.count == 1, "NOT TESTED: the value page didn't open on the path")
        }
    }

    /// Bots style: 1 value page on the path, then 1 plain-link page (`pushedPage()`) over it.
    @Test func botsStyleMixedDepth2() throws {
        let stack = DestinationPathBox()
        try runSheetChatOverPages(
            tab: .bots,
            depth: 2,
            BotsStyleHost(stack: stack, plainOverIt: true)
        ) { nav in
            stack.path.append(1)
            try #require(pages(nav) == 2 && stack.path.count == 1, "NOT TESTED: the value page didn't open on the path")
            try openTheLink(in: nav, kind: "plain")
        }
    }

    // MARK: - Both modifiers on one page, three in a row, and a second mounted tab

    /// Both modifiers on one page: tab root with `untitledPage()` + `tabRoot`, and pushed page with `pushedPage()` + `untitledPage()`.
    /// Must open one chat, not two (`pages(nav) == before.count + 1`).
    @Test func bothModifiersOnOnePage() throws {
        try runSheetChatOverPages(
            tab: .settings,
            depth: 1,
            DuoTabNavigationStack(tab: .settings) {
                PlainChainPage(remaining: 1, style: .bothModifiers)
                    .untitledPage()
                    .tabRoot(.settings)
            }
        ) { nav in
            try openTheLink(in: nav, kind: "plain")
        }
    }

    /// Three pushed pages in a row (depth 3), every page carrying both `pushedPage()` and `untitledPage()`:
    /// catches any guard on an earlier page that leaks to pages pushed from it.
    @Test func threePagesInARowWithBothModifiers() throws {
        try runSheetChatOverPages(
            tab: .settings,
            depth: 3,
            DuoTabNavigationStack(tab: .settings) {
                PlainChainPage(remaining: 3, style: .bothModifiers)
                    .untitledPage()
                    .tabRoot(.settings)
            }
        ) { nav in
            try openTheLink(in: nav, kind: "plain")
            try openTheLink(in: nav, kind: "plain")
            try openTheLink(in: nav, kind: "plain")
        }
    }

    /// Two tabs mounted at once (as in `NonDuoTabHost`): opening a sheet chat on `.settings` must push on `.settings`
    /// over its pushed page while `.dashboard`'s mounted pushed page never answers.
    @Test func secondTabMountedDoesNotAnswer() throws {
        let m = AppModel()
        m.selectedTab = .settings
        let homeStack = DestinationPathBox()
        let prevPending = DuoState.shared.pendingComposePush
        let prevPushes = DuoState.shared.composedPushByTab
        DuoState.shared.pendingComposePush = nil
        DuoState.shared.composedPushByTab.removeValue(forKey: .settings)
        DuoState.shared.composedPushByTab.removeValue(forKey: .dashboard)
        defer {
            DuoState.shared.pendingComposePush = prevPending
            DuoState.shared.composedPushByTab = prevPushes
        }
        let twoTabs = ZStack {
            DuoTabNavigationStack(tab: .settings) {
                PlainChainPage(remaining: 1, style: .pushedOnly).duoRootToolbar(tab: .settings)
            }
            .environment(\.pageTab, .settings)
            HiddenPathTabHost(tab: .dashboard, stack: homeStack)
                .opacity(0)
                .allowsHitTesting(false)
                .environment(\.pageTab, .dashboard)
        }
        try onScreen(twoTabs, m) { host in
            let navs = findNavControllers(in: host)
            try #require(navs.count == 2, "NOT TESTED: expected two mounted tab stacks (got \(navs.count))")
            homeStack.path.append(1)
            wait()
            let homeNav = try #require(navs.first { $0.viewControllers.count == 2 }, "NOT TESTED: hidden tab didn't push its value page")
            let settingsNav = try #require(navs.first { $0 !== homeNav }, "NOT TESTED: active tab stack wasn't found")
            try openTheLink(in: settingsNav, kind: "plain")
            // Push once more on the hidden tab AFTER .settings' page so the hidden tab appeared last in wall-clock time.
            homeStack.path.append(2)
            wait()
            let settingsBefore = settingsNav.viewControllers
            let homeBefore = homeNav.viewControllers
            try #require(
                settingsBefore.count == 2 && homeBefore.count == 3,
                "NOT TESTED: both tabs didn't reach their setup depths"
            )
            m.stageComposedStart(
                .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                on: .settings
            )
            m.consumePendingComposePush()
            #expect(pages(settingsNav) == 3, "the sheet chat didn't open over .settings' pushed page")
            #expect(Array(settingsNav.viewControllers.prefix(2)) == settingsBefore, ".settings lost its pushed page")
            #expect(homeNav.viewControllers == homeBefore, "the hidden tab's stack answered another tab's sheet chat")
            #expect(DuoState.shared.composedPushByTab[.dashboard] == nil, "the hidden tab recorded a sheet chat")
            _ = settingsNav.popViewController(animated: false)
            #expect(pages(settingsNav) == 2 && settingsNav.topViewController === settingsBefore[1], "Back on .settings didn't return to its pushed page")
            #expect(DuoState.shared.composedPushByTab[.settings] == nil, "composedPushByTab[.settings] wasn't cleared after Back")
            #expect(homeNav.viewControllers == homeBefore, "the hidden tab changed after Back on .settings")
        }
    }
}

// MARK: - Hosts using the app's own modifiers

@MainActor @Observable private final class DestinationPathBox {
    var path = NavigationPath()
}

private enum PlainLinkStyle {
    case pushedOnly
    case alternating
    case bothModifiers
}

private struct PlainChainPage: View {
    var remaining: Int
    var style: PlainLinkStyle

    var body: some View {
        List {
            if remaining > 0 {
                NavigationLink {
                    nextPage
                } label: {
                    Text("Open \(remaining)")
                }
            } else {
                Text("Leaf")
            }
        }
    }

    @ViewBuilder private var nextPage: some View {
        switch style {
        case .pushedOnly:
            PlainChainPage(remaining: remaining - 1, style: style).pushedPage()
        case .alternating:
            if remaining.isMultiple(of: 2) {
                PlainChainPage(remaining: remaining - 1, style: style).pushedPage()
            } else {
                PlainChainPage(remaining: remaining - 1, style: style).untitledPage()
            }
        case .bothModifiers:
            PlainChainPage(remaining: remaining - 1, style: style).untitledPage().pushedPage()
        }
    }
}

private struct HomeStyleHost: View {
    var plainOverIt: Bool

    var body: some View {
        DuoTabNavigationStack(tab: .dashboard) {
            List {
                NavigationLink(value: 1) { Text("Open value") }
            }
            .untitledPage()
            .navigationDestination(for: Int.self) { _ in
                List {
                    if plainOverIt {
                        NavigationLink {
                            Text("Home settings").untitledPage().pushedPage()
                        } label: {
                            Text("Open plain")
                        }
                    } else {
                        Text("Value page")
                    }
                }
                .pushedPage()
            }
            .tabRoot(.dashboard)
        }
    }
}

private struct BotsStyleHost: View {
    @Bindable var stack: DestinationPathBox
    var plainOverIt: Bool

    var body: some View {
        DuoTabNavigationStack(tab: .bots, path: $stack.path) {
            Text("Bots root")
                .tabRoot(.bots)
                .navigationDestination(for: Int.self) { _ in
                    List {
                        if plainOverIt {
                            NavigationLink {
                                Text("Bot card").pushedPage()
                            } label: {
                                Text("Open plain")
                            }
                        } else {
                            Text("Bot detail")
                        }
                    }
                    .pushedPage()
                }
        }
    }
}

private struct HiddenPathTabHost: View {
    var tab: AppModel.AppTab
    @Bindable var stack: DestinationPathBox

    var body: some View {
        DuoTabNavigationStack(tab: tab, path: $stack.path) {
            Text("Hidden root")
                .duoRootToolbar(tab: tab)
                .navigationDestination(for: Int.self) { _ in
                    Text("Hidden pushed").pushedPage()
                }
        }
    }
}
#endif
