#if os(iOS)
import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import Vory

/// #792: a hidden tab's navigation and split controllers leave the accessibility tree, by their container views only, and
/// come back to the default once the tab is selected; a page view is never written, and a page's elements follow its
/// content after a hide and a return; nothing that isn't one tab's own controller is touched. And the DEBUG strip finder
/// (`-vory-strip-finder`) reads only the shown page's strip controls.
@MainActor @Suite struct HiddenPageAccessibilityTests {
    private func attach(_ child: UIViewController, to parent: UIViewController) {
        parent.addChild(child)
        child.view.frame = parent.view.bounds
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
    }

    /// A host in a shown window (not key) on the test host's scene, so the controllers lay their views out as in the app.
    /// `regular`: the host's horizontal size class is regular, as on the iPad where the Chats split stands expanded (on a
    /// compact width a double-column split collapses, and the list's own pages leave the window).
    private func makeHost(width: CGFloat = 393, height: CGFloat = 852, regular: Bool = false) throws -> (window: UIWindow, host: UIViewController) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        if regular { host.traitOverrides.horizontalSizeClass = .regular }
        return (window, host)
    }

    /// A tab's stack: a root page carrying the probe, with a search controller and a pushed page if asked.
    private func makeStack(tab: AppModel.AppTab, withSearch: Bool = false, pushed: UIViewController? = nil)
        -> (nav: UINavigationController, root: UIViewController, search: UISearchController?) {
        let root = UIViewController()
        let probe = TopBarRoomProbe.Probe()
        probe.rootTab = tab
        attach(probe, to: root)
        var search: UISearchController?
        if withSearch {
            let sc = UISearchController(searchResultsController: nil)
            root.navigationItem.searchController = sc
            search = sc
        }
        let nav = UINavigationController(rootViewController: root)
        if let pushed { nav.setViewControllers([root, pushed], animated: false) }
        return (nav, root, search)
    }

    /// Muted here: the view or one above it is hidden with an empty element list.
    private func quiet(_ view: UIView) -> Bool {
        var cursor: UIView? = view
        while let v = cursor {
            if v.accessibilityElementsHidden && v.accessibilityElements?.isEmpty == true { return true }
            cursor = v.superview
        }
        return false
    }

    private func settle(_ views: UIView...) { for v in views { v.setNeedsLayout(); v.layoutIfNeeded() } }

    @Test func hiddenTabsGoQuietAndComeBackWhenSelected() throws {
        let (window, host) = try makeHost(width: 1024, height: 768, regular: true)
        let home = makeStack(tab: .dashboard)
        attach(home.nav, to: host)
        let list = makeStack(tab: .chats, withSearch: true)
        let detailRoot = UIViewController()
        let detail = UINavigationController(rootViewController: detailRoot)
        let split = UISplitViewController(style: .doubleColumn)
        split.setViewController(list.nav, for: .primary)
        split.setViewController(detail, for: .secondary)
        attach(split, to: host)
        let gateways = UIViewController()
        let settings = makeStack(tab: .settings, withSearch: true, pushed: gateways)
        attach(settings.nav, to: host)
        settle(window, host.view)
        // Every page checked below is in the window: a view out of it is in no accessibility tree, and says nothing.
        try #require(list.root.view.window != nil && detailRoot.view.window != nil, "the split isn't expanded")

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        #expect(TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted) > 0)
        #expect(!quiet(home.nav.view) && !quiet(home.nav.navigationBar) && !quiet(home.root.view))
        #expect(quiet(split.view) && quiet(list.nav.view) && quiet(list.nav.navigationBar) && quiet(list.root.view))
        #expect(quiet(detail.view) && quiet(detailRoot.view))
        #expect(quiet(settings.nav.view) && quiet(settings.nav.navigationBar) && quiet(gateways.view))
        for sc in [list.search, settings.search].compactMap({ $0 }) where sc.searchBar.superview != nil {
            #expect(quiet(sc.searchBar))
        }

        TabPageAccessibility.apply(selected: .chats, under: host, muted: &muted)
        #expect(!quiet(split.view) && !quiet(list.nav.navigationBar) && !quiet(list.root.view) && !quiet(detailRoot.view))
        #expect(quiet(home.nav.view) && quiet(settings.nav.view))

        TabPageAccessibility.restoreAll(&muted)
        #expect(muted.isEmpty)
        #expect(!quiet(home.nav.view) && !quiet(settings.nav.view) && !quiet(gateways.view))
        window.isHidden = true
    }

    @Test func aPageViewIsNeverWrittenAndAContainerComesBackToNil() throws {
        let (window, host) = try makeHost()
        let home = makeStack(tab: .dashboard)
        let bots = makeStack(tab: .bots, withSearch: true)
        attach(home.nav, to: host)
        attach(bots.nav, to: host)
        settle(window, host.view)
        // A list on the page's view (as a page's view computes one): this must never be written.
        let own = UIAccessibilityElement(accessibilityContainer: bots.root.view as Any)
        bots.root.view.accessibilityElements = [own]
        let barBefore = bots.nav.navigationBar.accessibilityElementsHidden

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        // The container is muted; the page and its bar are quiet through it, untouched themselves.
        #expect(bots.nav.view.accessibilityElementsHidden && bots.nav.view.accessibilityElements?.isEmpty == true)
        #expect(quiet(bots.root.view) && quiet(bots.nav.navigationBar))
        let mutedFirst = try #require(bots.root.view.accessibilityElements?.first as AnyObject?)
        #expect(ObjectIdentifier(mutedFirst) == ObjectIdentifier(own) && !bots.root.view.accessibilityElementsHidden)
        #expect(bots.nav.navigationBar.accessibilityElementsHidden == barBefore)

        TabPageAccessibility.apply(selected: .bots, under: host, muted: &muted)
        // The container's list back to nil (the default), never a saved one; its hidden flag as it was.
        #expect(bots.nav.view.accessibilityElements == nil && !bots.nav.view.accessibilityElementsHidden)
        let restoredElements = try #require(bots.root.view.accessibilityElements)
        try #require(restoredElements.count == 1)
        let restoredFirst = try #require(restoredElements.first as AnyObject?)
        #expect(ObjectIdentifier(restoredFirst) == ObjectIdentifier(own))
        #expect(!quiet(bots.root.view) && !quiet(bots.nav.navigationBar))
        window.isHidden = true
    }

    @Test func containersHaveNoListOfTheirOwnBeforeAnyMute() throws {
        let (window, host) = try makeHost(width: 1024, height: 768, regular: true)
        let home = makeStack(tab: .dashboard)
        attach(home.nav, to: host)
        let list = makeStack(tab: .chats, withSearch: true)
        let detail = UINavigationController(rootViewController: UIViewController())
        let split = UISplitViewController(style: .doubleColumn)
        split.setViewController(list.nav, for: .primary)
        split.setViewController(detail, for: .secondary)
        attach(split, to: host)
        let settings = makeStack(tab: .settings, withSearch: true, pushed: UIViewController())
        attach(settings.nav, to: host)
        settle(window, host.view)

        // The views a mute would write, read before any mute: plain containers, no list of their own (nil), so the
        // default a select puts back is what they had.
        let containers = TabPageAccessibility.tabContainers(under: host)
        #expect(containers.count == 3)
        var read = 0
        for (tab, container) in containers {
            for v in TabPageAccessibility.targetViews(for: container) {
                read += 1
                #expect(v.accessibilityElements == nil, "\(tab): \(type(of: v)) has a list of its own")
            }
        }
        // Home's stack view; the split's view and its two columns' stack views; Settings' stack view.
        #expect(read == 5)
        window.isHidden = true
    }

    @Test func aContainerWithAListOfItsOwnIsLeftAlone() throws {
        let (window, host) = try makeHost()
        let home = makeStack(tab: .dashboard)
        let bots = makeStack(tab: .bots)
        attach(home.nav, to: host)
        attach(bots.nav, to: host)
        settle(window, host.view)
        let own = UIAccessibilityElement(accessibilityContainer: bots.nav.view as Any)
        bots.nav.view.accessibilityElements = [own]

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        #expect(TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted) == 0)
        let initialElements = try #require(bots.nav.view.accessibilityElements)
        try #require(initialElements.count == 1)
        let initialFirst = try #require(initialElements.first as AnyObject?)
        #expect(ObjectIdentifier(initialFirst) == ObjectIdentifier(own))
        #expect(!bots.nav.view.accessibilityElementsHidden)
        TabPageAccessibility.apply(selected: .bots, under: host, muted: &muted)
        let selectedFirst = try #require(bots.nav.view.accessibilityElements?.first as AnyObject?)
        #expect(ObjectIdentifier(selectedFirst) == ObjectIdentifier(own))
        TabPageAccessibility.restoreAll(&muted)
        let restoredFirst = try #require(bots.nav.view.accessibilityElements?.first as AnyObject?)
        #expect(ObjectIdentifier(restoredFirst) == ObjectIdentifier(own))
        window.isHidden = true
    }

    /// A page whose view computes its element list from what it shows, the way SwiftUI's hosting view and UIKit's bars
    /// do: a stored list wins, else the list is built from the current text. (A unit-test process runs no assistive
    /// technology, so SwiftUI builds no tree to read here; this view has the same getter without one.)
    @Test func aPageThatComputesItsTreeStillFollowsItsContentAfterAHideAndAReturn() throws {
        let (window, host) = try makeHost()
        let home = makeStack(tab: .dashboard)
        attach(home.nav, to: host)
        let page = HiddenPageComputedPage()
        let probe = TopBarRoomProbe.Probe()
        probe.rootTab = .bots
        attach(probe, to: page)
        let nav = UINavigationController(rootViewController: page)
        attach(nav, to: host)
        settle(window, host.view)
        let view = try #require(page.view as? HiddenPageComputedView)
        #expect(view.spoken == ["One"] && !view.hasStoredList)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        #expect(quiet(view) && !view.hasStoredList)
        TabPageAccessibility.apply(selected: .bots, under: host, muted: &muted)
        #expect(!quiet(view) && !view.hasStoredList)
        // After the hide and the return the content changes: the list follows it.
        view.text = "Two"
        #expect(view.spoken == ["Two"])

        // The control: a restore that saves a view's list and sets it back freezes this view, so the test above can
        // tell the two apart. Then the default back.
        let snapshot = view.accessibilityElements
        view.accessibilityElements = snapshot
        view.text = "Three"
        #expect(view.spoken == ["Two"], "a list read and set back should hold the old words")
        view.accessibilityElements = nil
        #expect(view.spoken == ["Three"])
        window.isHidden = true
    }

    @Test func helpersAndTheHostAreNeverMuted() throws {
        let (window, host) = try makeHost()
        let home = makeStack(tab: .dashboard)
        let bots = makeStack(tab: .bots)
        // A navigation controller with no probe, as the strip readers' are.
        let reader = UINavigationController(rootViewController: UIViewController())
        attach(home.nav, to: host)
        attach(bots.nav, to: host)
        attach(reader, to: host)
        settle(window, host.view)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        #expect(!quiet(host.view))
        #expect(!quiet(reader.view) && !quiet(reader.navigationBar))
        #expect(quiet(bots.nav.view))
        window.isHidden = true
    }

    /// No tab in front is the app locked: every page is quiet, the selected one and one with no probe too, and the lock's
    /// own screen beside them is not. A tab chosen meanwhile (a notification's chat) is there once it's open again, and
    /// the others are hidden as before.
    @Test func withTheAppLockedEveryPageIsQuietAndComesBack() throws {
        let (window, host) = try makeHost()
        let home = makeStack(tab: .dashboard)
        let chats = makeStack(tab: .chats, withSearch: true, pushed: UIViewController())
        let bare = UINavigationController(rootViewController: UIViewController())
        let lock = UIViewController()
        attach(home.nav, to: host)
        attach(chats.nav, to: host)
        attach(bare, to: host)
        attach(lock, to: host)
        settle(window, host.view)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        #expect(!quiet(home.nav.view) && quiet(chats.nav.view))

        TabPageAccessibility.apply(selected: nil, under: host, muted: &muted)
        #expect(quiet(home.nav.view) && quiet(home.nav.navigationBar) && quiet(home.root.view))
        #expect(quiet(chats.nav.view) && quiet(bare.view))
        #expect(!quiet(host.view) && !quiet(lock.view))

        TabPageAccessibility.apply(selected: .chats, under: host, muted: &muted)
        #expect(!quiet(chats.nav.view) && !quiet(chats.nav.navigationBar) && !quiet(bare.view))
        #expect(chats.nav.view.accessibilityElements == nil && !chats.nav.view.accessibilityElementsHidden)
        #expect(quiet(home.nav.view))
        window.isHidden = true
    }

    /// The system's tab bar (the iPhone Duo): its whole controller, the bar with it.
    @Test func withTheAppLockedTheSystemsTabBarIsQuietToo() throws {
        let (window, host) = try makeHost()
        let home = UINavigationController(rootViewController: UIViewController())
        let chats = UINavigationController(rootViewController: UIViewController())
        let tabs = UITabBarController()
        tabs.viewControllers = [home, chats]
        attach(tabs, to: host)
        settle(window, host.view)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: nil, under: host, muted: &muted)
        #expect(quiet(tabs.view) && quiet(tabs.tabBar) && quiet(home.view))
        #expect(!quiet(host.view))
        TabPageAccessibility.restoreAll(&muted)
        #expect(muted.isEmpty && !quiet(tabs.view) && !quiet(tabs.tabBar) && !quiet(home.view))
        #expect(tabs.view.accessibilityElements == nil && !tabs.view.accessibilityElementsHidden)
        window.isHidden = true
    }

    /// The helper goes as the app is opened, with an update of its own still on its way: that one mutes nothing.
    @Test func anUpdateThatComesAfterItsHostIsGoneMutesNothing() throws {
        let (window, host) = try makeHost()
        let home = UINavigationController(rootViewController: UIViewController())
        let tabs = UITabBarController()
        tabs.viewControllers = [home]
        attach(tabs, to: host)
        let helper = TabPageAccessibility.Controller()
        helper.selected = nil
        attach(helper, to: host)
        settle(window, host.view)
        helper.sync()
        try #require(quiet(tabs.view) && quiet(home.view), "nothing was muted before")

        TabPageAccessibility.Host.dismantleUIViewController(helper, coordinator: ())
        #expect(!quiet(tabs.view) && !quiet(home.view))
        helper.sync()
        #expect(!quiet(tabs.view) && !quiet(tabs.tabBar) && !quiet(home.view), "muted again after it was taken down")
        window.isHidden = true
    }

    @Test func aControllerAboveTheTabsIsLeftAlone() throws {
        let (window, host) = try makeHost()
        // One navigation controller holding two tabs' root pages: it is no tab's own, and muting it would mute the
        // tab in front too.
        let outerRoot = UIViewController()
        let outer = UINavigationController(rootViewController: outerRoot)
        for tab in [AppModel.AppTab.dashboard, .bots] {
            let page = UIViewController()
            let probe = TopBarRoomProbe.Probe()
            probe.rootTab = tab
            attach(probe, to: page)
            attach(page, to: outerRoot)
        }
        attach(outer, to: host)
        settle(window, host.view)

        #expect(TabPageAccessibility.tabContainers(under: host).isEmpty)
        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        #expect(TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted) == 0)
        #expect(!quiet(outer.view) && !quiet(outerRoot.view))
        window.isHidden = true
    }

    @Test func aStackSwappedForASplitWhileHiddenIsMutedAndTheOldOneGivenBack() throws {
        let (window, host) = try makeHost(width: 1024, height: 768, regular: true)
        let home = makeStack(tab: .dashboard)
        let narrow = makeStack(tab: .chats)
        attach(home.nav, to: host)
        attach(narrow.nav, to: host)
        settle(window, host.view)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        #expect(quiet(narrow.nav.view))

        narrow.nav.willMove(toParent: nil)
        narrow.nav.view.removeFromSuperview()
        narrow.nav.removeFromParent()
        let list = makeStack(tab: .chats)
        let detail = UINavigationController(rootViewController: UIViewController())
        let split = UISplitViewController(style: .doubleColumn)
        split.setViewController(list.nav, for: .primary)
        split.setViewController(detail, for: .secondary)
        attach(split, to: host)
        settle(window, host.view)
        try #require(list.root.view.window != nil, "the split isn't expanded")

        TabPageAccessibility.apply(selected: .dashboard, under: host, muted: &muted)
        #expect(quiet(split.view) && quiet(list.nav.view) && quiet(list.root.view))
        // The swapped-out stack is no longer muted: what it had is given back.
        #expect(!narrow.nav.view.accessibilityElementsHidden && narrow.nav.view.accessibilityElements == nil)

        TabPageAccessibility.apply(selected: .chats, under: host, muted: &muted)
        #expect(!quiet(split.view) && !quiet(list.root.view))
        window.isHidden = true
    }

    #if DEBUG
    @Test func theStripFinderReadsTheShownPagesStripControlsOnly() throws {
        let (window, host) = try makeHost(width: 466, height: 678)
        let settings = makeStack(tab: .settings)
        let chats = makeStack(tab: .chats)
        attach(settings.nav, to: host)
        attach(chats.nav, to: host)
        settle(window, host.view)

        let hiddenSearch = UIButton(frame: CGRect(x: 394, y: 606, width: 48, height: 48))
        hiddenSearch.accessibilityLabel = "Search"
        chats.nav.view.addSubview(hiddenSearch)
        let inPage = UIButton(frame: CGRect(x: 24, y: 200, width: 120, height: 44))
        inPage.accessibilityLabel = "In page"
        settings.nav.view.addSubview(inPage)
        let bareBack = UIButton(frame: CGRect(x: 394, y: 175, width: 48, height: 48))
        bareBack.accessibilityIdentifier = "BackButton"
        settings.nav.view.addSubview(bareBack)
        let save = UIButton(frame: CGRect(x: 394, y: 245, width: 48, height: 48))
        save.accessibilityLabel = "Save"
        settings.nav.view.addSubview(save)
        let faded = UIButton(frame: CGRect(x: 394, y: 315, width: 48, height: 48))
        faded.accessibilityLabel = "Faded"
        faded.alpha = 0
        settings.nav.view.addSubview(faded)

        var muted: [ObjectIdentifier: TabPageAccessibility.Muted] = [:]
        TabPageAccessibility.apply(selected: .settings, under: host, muted: &muted)

        let closedStrip = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84)
        #expect(StripItemsFinder.readout(in: window, safeArea: closedStrip) == "-|BackButton|394.0,175.0,48.0,48.0\nSave|-|394.0,245.0,48.0,48.0")
        // Off a side strip (a phone's insets): explains why ("none: no strip ...").
        let offStrip = StripItemsFinder.readout(in: window, safeArea: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0))
        #expect(offStrip.hasPrefix("none: no strip"), "Expected 'none: no strip ...', got '\(offStrip)'")
        window.isHidden = true
    }

    @Test func stripFinderInStripRuleCoversTrailingAndLeadingStrips() {
        // Trailing strip (closed Duo 466 pt wide, 84 pt trailing inset: strip is x 382..466).
        #expect(StripItemsFinder.inStrip(CGRect(x: 396, y: 175, width: 44, height: 44), windowWidth: 466, safeLeading: 0, safeTrailing: 84))
        #expect(!StripItemsFinder.inStrip(CGRect(x: 338, y: 28, width: 40, height: 40), windowWidth: 466, safeLeading: 0, safeTrailing: 84))
        // Leading strip (84 pt leading inset: strip is x 0..84).
        #expect(StripItemsFinder.inStrip(CGRect(x: 20, y: 175, width: 44, height: 44), windowWidth: 466, safeLeading: 84, safeTrailing: 0))
        #expect(!StripItemsFinder.inStrip(CGRect(x: 100, y: 175, width: 44, height: 44), windowWidth: 466, safeLeading: 84, safeTrailing: 0))
        // Zero-sized frame never matches.
        #expect(!StripItemsFinder.inStrip(.zero, windowWidth: 466, safeLeading: 0, safeTrailing: 84))
    }

    @Test func stripFinderReadsStockTabBarControllerSelectedTabAndTabBarOnly() throws {
        let (window, host) = try makeHost(width: 466, height: 678)
        defer { window.isHidden = true }

        let chats = makeStack(tab: .chats)
        let home = makeStack(tab: .dashboard)
        let tbc = UITabBarController()
        tbc.setViewControllers([home.nav, chats.nav], animated: false)
        tbc.selectedIndex = 1
        attach(tbc, to: host)
        settle(window, host.view)

        let searchBtn = UIButton(frame: CGRect(x: 396, y: 175, width: 44, height: 44))
        searchBtn.accessibilityLabel = "Search"
        searchBtn.accessibilityIdentifier = "chats.search"
        chats.nav.view.addSubview(searchBtn)

        let hiddenHomeBtn = UIButton(frame: CGRect(x: 396, y: 175, width: 44, height: 44))
        hiddenHomeBtn.accessibilityLabel = "HomeOnly"
        home.nav.view.addSubview(hiddenHomeBtn)

        let closedStrip = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84)
        let found = StripItemsFinder.findStripControls(in: window, safeArea: closedStrip)
        #expect(found.contains(where: { $0.id == "chats.search" && $0.label == "Search" }))
        #expect(!found.contains(where: { $0.label == "HomeOnly" }))
    }

    @Test func stripFinderReadsIOS18UITabSelectedTabNonUIControlButtonsAndSeparateWindowContainer() throws {
        guard #available(iOS 18.0, *) else { return }
        let (window, host) = try makeHost(width: 466, height: 678)
        defer { window.isHidden = true }

        let home = makeStack(tab: .dashboard)
        let chats = makeStack(tab: .chats)
        let homeTab = UITab(title: "Home", image: nil, identifier: "dashboard") { _ in home.nav }
        let chatsTab = UITab(title: "Chats", image: nil, identifier: "chats") { _ in chats.nav }
        let tbc = UITabBarController(tabs: [homeTab, chatsTab])
        tbc.selectedTab = chatsTab
        attach(tbc, to: host)
        settle(window, host.view)

        // 1. Non-UIControl glass platter UIView with button accessibility trait inside selected tab's nav.
        let glassPlatter = UIView(frame: CGRect(x: 399, y: 175, width: 38, height: 38))
        glassPlatter.isAccessibilityElement = true
        glassPlatter.accessibilityTraits = .button
        glassPlatter.accessibilityLabel = "Search"
        glassPlatter.accessibilityIdentifier = "chats.search"
        chats.nav.view.addSubview(glassPlatter)

        // 2. Plain UIView bar container hosting a non-UIView UIAccessibilityElement button + avatar UIImageView.
        let avatarContainer = UIView(frame: CGRect(x: 399, y: 235, width: 38, height: 38))
        let avatarImageView = UIImageView(frame: CGRect(x: 6, y: 6, width: 26, height: 26))
        avatarImageView.image = DuoProfileMenuButton.avatarImage(profile: "default", scheme: .light)
        avatarContainer.addSubview(avatarImageView)
        let axBtn = UIAccessibilityElement(accessibilityContainer: avatarContainer)
        axBtn.isAccessibilityElement = true
        axBtn.accessibilityTraits = .button
        axBtn.accessibilityLabel = "Bot: Sprout"
        axBtn.accessibilityIdentifier = "chats.profile"
        axBtn.accessibilityFrame = window.convert(CGRect(x: 399, y: 235, width: 38, height: 38), to: nil)
        avatarContainer.accessibilityElements = [axBtn]
        chats.nav.view.addSubview(avatarContainer)

        // 3. Separate vertical strip container directly in window.subviews (outside front.view).
        let windowStrip = UIView(frame: CGRect(x: 382, y: 0, width: 84, height: 678))
        let composePlatter = UIView(frame: CGRect(x: 17, y: 295, width: 38, height: 38))
        composePlatter.isAccessibilityElement = true
        composePlatter.accessibilityTraits = .button
        composePlatter.accessibilityLabel = "New Chat"
        composePlatter.accessibilityIdentifier = "chats.new"
        windowStrip.addSubview(composePlatter)
        window.addSubview(windowStrip)

        // 4. Unselected tab control (must NOT leak into readout).
        let hiddenBtn = UIButton(frame: CGRect(x: 399, y: 355, width: 38, height: 38))
        hiddenBtn.accessibilityLabel = "HiddenTabBtn"
        home.nav.view.addSubview(hiddenBtn)
        settle(window, host.view, windowStrip)

        let closedStrip = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84)
        let items = StripItemsFinder.findStripControls(in: window, safeArea: closedStrip)
        #expect(items.filter { $0.id == "chats.search" && $0.label == "Search" }.count == 1)
        #expect(items.filter { $0.id == "chats.profile" && $0.label == "Bot: Sprout" }.count == 1)
        #expect(items.filter { $0.id == "chats.new" && $0.label == "New Chat" }.count == 1)
        #expect(!items.contains(where: { $0.label == "HiddenTabBtn" }))

        let imageReadout = DuoStripImageProbe.readout(in: window, safeArea: closedStrip)
        #expect(imageReadout.contains("chats.profile|Bot: Sprout|avatar|"), "Expected avatar classification, got '\(imageReadout)'")

        // Empty strip explains why (never a bare "none").
        tbc.isTabBarHidden = true
        windowStrip.removeFromSuperview()
        glassPlatter.removeFromSuperview()
        avatarContainer.removeFromSuperview()
        settle(window, host.view)
        let emptyReadout = StripItemsFinder.readout(in: window, safeArea: closedStrip)
        #expect(emptyReadout.hasPrefix("none: 0 controls in "), "Expected diagnostic empty reason, got '\(emptyReadout)'")
        let emptyImageReadout = DuoStripImageProbe.readout(in: window, safeArea: closedStrip)
        #expect(emptyImageReadout.hasPrefix("none: 0 controls in "), "Expected diagnostic image probe reason, got '\(emptyImageReadout)'")
    }
    #endif
}

/// A view whose element list is computed from its text unless one is stored, as SwiftUI's hosting view and UIKit's bars
/// behave: the test that a page's tree follows its content after a hide and a return.
final class HiddenPageComputedView: UIView {
    var text = "One"
    override var accessibilityElements: [Any]? {
        get {
            if let stored = super.accessibilityElements { return stored }
            let e = UIAccessibilityElement(accessibilityContainer: self)
            e.accessibilityLabel = text
            e.accessibilityFrameInContainerSpace = bounds
            return [e]
        }
        set { super.accessibilityElements = newValue }
    }
    /// A list stored on it (written by someone), rather than computed.
    var hasStoredList: Bool { super.accessibilityElements != nil }
    /// The labels its list gives now.
    var spoken: [String] { (accessibilityElements ?? []).compactMap { ($0 as? NSObject)?.accessibilityLabel } }
}

final class HiddenPageComputedPage: UIViewController {
    override func loadView() { view = HiddenPageComputedView() }
}
#endif
