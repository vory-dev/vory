#if os(iOS)
import Testing
import UIKit
@testable import Vory

/// When the Duo's tab bar is told to go as a chat's page comes. With a movement it goes along with it. Without one (the app opens
/// the chat as it starts, the Duo is turned or closed, Chats comes back with its chat) it goes a turn after the page stands, never in
/// the layout that puts the page in: told there, the tabs lay out all they hold at once, views that aren't ready for it with it.
@MainActor @Suite(.serialized) struct TabBarHiderOrderTests {
    /// Tabs that note each time they're told to hide their bar or to show it.
    private final class Tabs: UITabBarController {
        struct Told { var hidden: Bool, whilePutIn: Bool, appeared: Bool }
        var told: [Told] = []
        /// Set by the test while the page is being put in.
        var puttingIn = false
        weak var page: Page?

        override func setTabBarHidden(_ hidden: Bool, animated: Bool) {
            told.append(Told(hidden: hidden, whilePutIn: puttingIn, appeared: page?.appeared == true))
            super.setTabBarHidden(hidden, animated: animated)
        }
    }

    /// The stack's first page, noting when its own appearance has finished.
    private final class FirstPage: UIViewController {
        var appeared = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }
    }

    private final class Page: UIViewController {
        /// As the page was about to appear: whether it came with a transition, and whether the tab bar was in sight. nil before that.
        var moving: Bool?, barInSight: Bool?
        var appeared = false
        /// Off: the test tells the hider itself when its page comes and goes.
        var passesOn = true
        override var shouldAutomaticallyForwardAppearanceMethods: Bool { passesOn }

        /// Apple's own mark comes too late for a chat's page, so the bar has to be told. Here it never comes.
        override var hidesBottomBarWhenPushed: Bool { get { false } set {} }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard moving == nil else { return }
            moving = (transitionCoordinator ?? navigationController?.transitionCoordinator) != nil
            barInSight = tabBarController.map { DuoTabBarHider.tabBarVisiblyOnScreen($0) }
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }
    }

    /// Two tabs in a window of their own, and a page that isn't in the first one's stack yet.
    @MainActor private final class Stage {
        let window: UIWindow, tabs = Tabs(), first = FirstPage(), nav: UINavigationController, page = Page()
        private let previous: UIWindow?

        private var transitionOn: Bool {
            first.transitionCoordinator != nil || nav.transitionCoordinator != nil || tabs.transitionCoordinator != nil
        }

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            nav = UINavigationController(rootViewController: first)
            nav.tabBarItem = UITabBarItem(title: "One", image: UIImage(systemName: "circle"), tag: 0)
            let other = UIViewController()
            other.tabBarItem = UITabBarItem(title: "Two", image: UIImage(systemName: "circle"), tag: 1)
            tabs.viewControllers = [nav, other]
            tabs.page = page
            window.rootViewController = tabs
            window.makeKeyAndVisible()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        func until(_ seconds: Double, _ met: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while !met(), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        }

        /// Puts the page in, its hider with it, and lays the window out. Then waits until the page has appeared and the bar has gone.
        /// Because `until` checks first and `tabBarVisiblyOnScreen` only needs a window, a frame and some alpha on the bar, the push
        /// can otherwise go out in the same turn as `makeKeyAndVisible()`, before the first page has appeared. When `animated` is true,
        /// this waits for the first page to appear with no transition running and checks that animations are still on before pushing;
        /// when `animated` is false it pushes right away, standing for a chat opened at launch before anything has appeared.
        func bring(animated: Bool) async throws {
            try await until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(tabs) }
            try #require(DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "NOT TESTED: the tab bar isn't in sight")
            try #require(tabs.told.isEmpty, "NOT TESTED: the bar was told something before the page came")

            if animated {
                try await until(3) { first.appeared && !transitionOn }
            }
            let firstAppeared: Bool = first.appeared
            let transitionBeforePush: Bool = transitionOn
            let animationsOn: Bool = UIView.areAnimationsEnabled
            if animated {
                try #require(firstAppeared, "NOT TESTED: the first page never appeared")
                try #require(!transitionBeforePush, "NOT TESTED: a movement is still on before the push")
                try #require(animationsOn, "NOT TESTED: an earlier test left animations switched off")
            }

            tabs.puttingIn = true
            nav.pushViewController(page, animated: animated)
            let hider = DuoTabBarHider.Controller(active: true)
            page.addChild(hider)
            page.view.addSubview(hider.view)
            hider.didMove(toParent: page)
            window.layoutIfNeeded()
            tabs.puttingIn = false

            try await until(3) { page.appeared && tabs.isTabBarHidden }
            try #require(page.moving != nil, "NOT TESTED: the page was never put in"); let moving = page.moving ?? false
            try #require(
                moving == animated,
                "NOT TESTED: the page came \(moving ? "with" : "without") a movement (firstAppeared=\(firstAppeared), transitionOn=\(transitionBeforePush), animationsOn=\(animationsOn))"
            )
            try #require(page.barInSight == true || !tabs.told.isEmpty, "NOT TESTED: the bar had gone before the page came")
            try #require(page.appeared, "NOT TESTED: the page never appeared")
        }

        /// The page in front, come without a movement, and in it a hider that hasn't heard of it yet.
        func bringUntold() async throws -> DuoTabBarHider.Controller {
            try await until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(tabs) }
            page.passesOn = false
            nav.pushViewController(page, animated: false)
            let hider = DuoTabBarHider.Controller(active: true)
            page.addChild(hider)
            page.view.addSubview(hider.view)
            hider.didMove(toParent: page)
            window.layoutIfNeeded()
            try await until(3) { page.appeared && page.transitionCoordinator == nil && nav.transitionCoordinator == nil }
            try #require(page.appeared, "NOT TESTED: the page never appeared")
            try #require(page.transitionCoordinator == nil && nav.transitionCoordinator == nil, "NOT TESTED: a movement is still on")
            try #require(tabs.told.isEmpty, "NOT TESTED: the hider heard of its page by itself")
            try #require(DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "NOT TESTED: the tab bar isn't in sight")
            return hider
        }
    }

    /// What becomes of the chat in the same turn in which it appeared, before the turn in which the bar goes.
    enum Then: String, CaseIterable { case stays, popped, covered, anotherTab, wide }

    /// `viewDidAppear` can come in the layout that puts the page in. So the bar goes a turn later, and only if the chat still stands in
    /// front then.
    @Test(arguments: Then.allCases) func theBarGoesATurnLaterAndOnlyFromAChatStillInFront(_ then: Then) async throws {
        let stage = try Stage()
        defer { stage.close() }
        let hider = try await stage.bringUntold()

        hider.beginAppearanceTransition(true, animated: false)
        hider.endAppearanceTransition()
        #expect(stage.tabs.told.isEmpty, "the bar was told in the turn in which the page appeared")
        switch then {
        case .stays: break
        case .popped: stage.nav.popViewController(animated: false)
        case .covered: stage.nav.pushViewController(UIViewController(), animated: false)
        case .anotherTab:
            hider.beginAppearanceTransition(false, animated: false)
            hider.endAppearanceTransition()
            stage.tabs.selectedIndex = 1
        case .wide: hider.setActive(false)
        }

        if then == .stays {
            try await stage.until(3) { stage.tabs.isTabBarHidden }
            #expect(stage.tabs.told.count == 1 && stage.tabs.isTabBarHidden, "the bar was told \(stage.tabs.told)")
        } else {
            try await Task.sleep(for: .milliseconds(400))
            #expect(stage.tabs.told.isEmpty, "the bar was told \(stage.tabs.told)")
            #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the bar is gone, and no chat is in front")
        }
    }

    @Test func withoutAMovementTheBarGoesOnceThePageStands() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.bring(animated: false)
        #expect(!stage.tabs.told.contains { $0.whilePutIn }, "the bar was told to go while the page was being put in")
        #expect(!stage.tabs.told.isEmpty && stage.tabs.told.allSatisfy(\.hidden), "the bar was told \(stage.tabs.told)")
        #expect(stage.tabs.isTabBarHidden)
    }

    /// Another tab's first page brings the bar back while the chat stays open on this one, and the hider isn't told. Coming back, the
    /// bar has to go again.
    @Test func comingBackToItsTabTheBarGoesAgain() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.bring(animated: false)
        try #require(stage.tabs.isTabBarHidden, "NOT TESTED: the bar didn't go the first time")

        stage.tabs.selectedIndex = 1
        stage.window.layoutIfNeeded()
        stage.tabs.setTabBarHidden(false, animated: false)
        stage.page.appeared = false
        try await stage.until(3) { stage.page.viewIfLoaded?.window == nil && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(stage.page.viewIfLoaded?.window == nil, "NOT TESTED: the page is still in front")
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the bar didn't come back")

        stage.tabs.selectedIndex = 0
        try await stage.until(3) { stage.page.appeared && stage.tabs.isTabBarHidden }
        try #require(stage.page.appeared, "NOT TESTED: the page never came back")
        #expect(stage.tabs.isTabBarHidden, "the bar stands over the chat")
    }

    /// Switching away from a chat to another tab that has a pushed non-hiding page left open must restore the
    /// tab bar without relying on the target tab's root view appearing, and hide it again on return.
    @Test func leavingForAPageOpenOnAnotherTabBringsTheBarBack() async throws {
        let stage = try Stage()
        defer { stage.close() }
        let otherNav = UINavigationController(rootViewController: UIViewController())
        otherNav.tabBarItem = UITabBarItem(title: "Two", image: UIImage(systemName: "circle"), tag: 1)
        otherNav.pushViewController(UIViewController(), animated: false)
        stage.tabs.viewControllers = [stage.nav, otherNav]
        stage.window.layoutIfNeeded()

        try await stage.bring(animated: false)
        try #require(stage.tabs.isTabBarHidden, "NOT TESTED: the bar did not hide over the chat")

        stage.tabs.selectedIndex = 1
        stage.window.layoutIfNeeded()
        try await stage.until(3) { !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        #expect(!stage.tabs.isTabBarHidden, "the tab bar stayed hidden over a pushed page on another tab")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not visible on the other tab")

        stage.page.appeared = false
        stage.tabs.selectedIndex = 0
        try await stage.until(3) { stage.page.appeared && stage.tabs.isTabBarHidden }
        try #require(stage.page.appeared, "NOT TESTED: the chat page never came back")
        #expect(stage.tabs.isTabBarHidden, "the tab bar did not hide again when returning to the open chat")
    }

    @Test func withAMovementTheBarGoesAlongWithIt() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.bring(animated: true)
        #expect(!stage.tabs.told.isEmpty && stage.tabs.told.allSatisfy(\.hidden), "the bar was told \(stage.tabs.told)")
        #expect(stage.tabs.told.first?.appeared == false, "the bar went only after the movement")
        #expect(stage.tabs.isTabBarHidden)
    }

    /// Interactive pop driver that animates a navigation pop and lets a test cancel it mid-flight.
    @MainActor private final class InteractivePopDriver: NSObject, UINavigationControllerDelegate, UIViewControllerAnimatedTransitioning {
        let interactor = UIPercentDrivenInteractiveTransition()
        var interactive = true
        var sawPop = false
        var wasCancelled = false

        func navigationController(
            _ navigationController: UINavigationController,
            animationControllerFor operation: UINavigationController.Operation,
            from fromVC: UIViewController,
            to toVC: UIViewController
        ) -> (any UIViewControllerAnimatedTransitioning)? {
            guard interactive, operation == .pop else { return nil }
            sawPop = true
            return self
        }

        func navigationController(
            _ navigationController: UINavigationController,
            interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
        ) -> (any UIViewControllerInteractiveTransitioning)? {
            interactive ? interactor : nil
        }

        func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0.25 }

        func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
            guard let fromView = transitionContext.view(forKey: .from),
                  let toView = transitionContext.view(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            let container = transitionContext.containerView
            toView.frame = container.bounds
            container.insertSubview(toView, belowSubview: fromView)
            UIView.animate(withDuration: transitionDuration(using: transitionContext), animations: {
                fromView.frame.origin.x = container.bounds.width
            }, completion: { _ in
                let cancelled = transitionContext.transitionWasCancelled
                self.wasCancelled = cancelled
                if cancelled {
                    fromView.frame.origin.x = 0
                }
                transitionContext.completeTransition(!cancelled)
            })
        }
    }

    /// A pushed hiding page that keeps Apple's `hidesBottomBarWhenPushed` storage so `applyHidesBottomBar` marks it.
    private final class HidingPage: UIViewController {
        var passesOn = true
        var onDidAppear: (() -> Void)?
        var onDidDisappear: (() -> Void)?
        override var shouldAutomaticallyForwardAppearanceMethods: Bool { passesOn }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onDidAppear?()
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            onDidDisappear?()
        }
    }

    /// Swipe back let go over another pushed page must keep `didCoordinateHide` set so the next real Back brings the bar back.
    @Test func cancelledInteractivePopThenBackOverPushedPageRestoresBar() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")
        try #require(UIView.areAnimationsEnabled, "NOT TESTED: animations are switched off")

        let middle = UIViewController()
        stage.nav.pushViewController(middle, animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.nav.topViewController === middle && stage.nav.transitionCoordinator == nil }

        try await stage.bring(animated: false)
        try #require(stage.tabs.isTabBarHidden, "NOT TESTED: the bar did not hide over the pushed page")
        try #require(stage.nav.viewControllers.count == 3, "NOT TESTED: expected root, middle, and hiding page")

        let driver = InteractivePopDriver()
        stage.nav.delegate = driver
        stage.nav.popViewController(animated: true)
        driver.interactor.update(0.35)
        try await Task.sleep(for: .milliseconds(60))
        driver.interactor.cancel()

        try await stage.until(3) { driver.wasCancelled && stage.nav.transitionCoordinator == nil }
        try #require(driver.sawPop && driver.wasCancelled, "NOT TESTED: interactive pop cancellation did not run")
        try #require(stage.nav.topViewController === stage.page, "NOT TESTED: cancelled pop did not stay on the hiding page")
        try await stage.until(2) { stage.tabs.isTabBarHidden }
        #expect(stage.tabs.isTabBarHidden, "the tab bar stayed visible after a cancelled interactive pop")

        driver.interactive = false
        stage.nav.delegate = nil
        stage.nav.popViewController(animated: true)
        try await stage.until(3) { stage.nav.topViewController === middle && stage.nav.transitionCoordinator == nil && !stage.tabs.isTabBarHidden }
        try #require(stage.nav.topViewController === middle, "NOT TESTED: real Back did not return to the pushed middle page")
        #expect(!stage.tabs.isTabBarHidden, "the tab bar stayed hidden after a real Back following a cancelled swipe")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not visibly on screen over the pushed middle page")
    }

    private func runCrossTabChatSwitch(newPageAppearsFirst: Bool) async throws {
        let stage = try Stage()
        defer { stage.close() }
        let homeNav = UINavigationController(rootViewController: UIViewController())
        homeNav.tabBarItem = UITabBarItem(title: "Home", image: UIImage(systemName: "house"), tag: 0)
        let chatsNav = UINavigationController(rootViewController: UIViewController())
        chatsNav.tabBarItem = UITabBarItem(title: "Chats", image: UIImage(systemName: "bubble"), tag: 1)
        stage.tabs.viewControllers = [homeNav, chatsNav]
        stage.window.layoutIfNeeded()
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        let oldPage = HidingPage()
        let oldHider = DuoTabBarHider.Controller(active: true)
        homeNav.pushViewController(oldPage, animated: false)
        oldPage.addChild(oldHider)
        oldPage.view.addSubview(oldHider.view)
        oldHider.didMove(toParent: oldPage)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden }
        try #require(stage.tabs.isTabBarHidden, "NOT TESTED: the bar did not hide over Home's open chat")

        let newPage = HidingPage()
        let newHider = DuoTabBarHider.Controller(active: true)
        newPage.passesOn = false
        chatsNav.pushViewController(newPage, animated: false)
        newPage.addChild(newHider)
        newPage.view.addSubview(newHider.view)
        newHider.didMove(toParent: newPage)
        try #require(newPage.hidesBottomBarWhenPushed, "NOT TESTED: applyHidesBottomBar did not mark the target chat page")

        oldPage.passesOn = false
        let toldBefore = stage.tabs.told.count
        var order: [String] = []
        stage.tabs.selectedIndex = 1
        stage.window.layoutIfNeeded()

        if newPageAppearsFirst {
            newHider.beginAppearanceTransition(true, animated: false)
            newHider.endAppearanceTransition()
            order.append("new.viewDidAppear")
            oldHider.beginAppearanceTransition(false, animated: false)
            oldHider.endAppearanceTransition()
            order.append("old.viewDidDisappear")
        } else {
            oldHider.beginAppearanceTransition(false, animated: false)
            oldHider.endAppearanceTransition()
            order.append("old.viewDidDisappear")
            newHider.beginAppearanceTransition(true, animated: false)
            newHider.endAppearanceTransition()
            order.append("new.viewDidAppear")
        }
        print("HIDER_ORDER \(newPageAppearsFirst ? "new-first" : "old-first"): \(order.joined(separator: " -> "))")

        try await Task.sleep(for: .milliseconds(250))
        let added = Array(stage.tabs.told.dropFirst(toldBefore))
        let noneRestored = added.allSatisfy(\.hidden)
        #expect(stage.tabs.isTabBarHidden, "the tab bar reappeared over the target tab's open chat (\(order))")
        #expect(noneRestored, "viewDidDisappear restored the bar over another hiding page: \(added)")
    }

    /// A notification opens a chat in Chats while a chat is open on Home: new page's viewDidAppear runs before old page's viewDidDisappear.
    @Test func switchingFromOpenChatToAnotherTabsOpenChatNewAppearsFirst() async throws {
        try await runCrossTabChatSwitch(newPageAppearsFirst: true)
    }

    /// A notification opens a chat in Chats while a chat is open on Home: old page's viewDidDisappear runs before new page's viewDidAppear.
    @Test func switchingFromOpenChatToAnotherTabsOpenChatOldDisappearsFirst() async throws {
        try await runCrossTabChatSwitch(newPageAppearsFirst: false)
    }
}
#endif
