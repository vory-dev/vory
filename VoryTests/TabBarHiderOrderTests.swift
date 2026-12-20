#if os(iOS)
import SwiftUI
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
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "NOT TESTED: no connected UIWindowScene"
            )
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
        try #require(stage.nav.topViewController === middle && stage.nav.transitionCoordinator == nil, "NOT TESTED: middle page did not settle")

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

    /// Helper: attaches an active `DuoTabBarHider.Controller` child to `page` after it is pushed, so the hider
    /// sets `hidesBottomBarWhenPushed` and hides the bar via `setTabBarHidden(true, animated: false)`.
    @discardableResult
    private func attachHider(to page: UIViewController, active: Bool = true) -> DuoTabBarHider.Controller {
        let hider = DuoTabBarHider.Controller(active: active)
        page.addChild(hider)
        page.view.addSubview(hider.view)
        hider.didMove(toParent: page)
        return hider
    }

    /// A, then B pushed over A in the same stack: Back from B leaves the bar away over A, and Back from A shows it.
    @Test func hidingPageOverHidingPageLeavesBarAwayOnFirstBackAndShowsOnSecond() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        let pageA = HidingPage()
        stage.nav.pushViewController(pageA, animated: false)
        attachHider(to: pageA)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed }
        try #require(stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed, "NOT TESTED: A did not hide the tab bar")

        let pageB = HidingPage()
        var bAppeared = false
        pageB.onDidAppear = { bAppeared = true }
        stage.nav.pushViewController(pageB, animated: false)
        attachHider(to: pageB)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed }
        try #require(bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed, "NOT TESTED: B did not appear and mark hidesBottomBarWhenPushed over A")
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.tabs.isTabBarHidden, "the tab bar reappeared after pushing B over A")

        let toldBeforePopB = stage.tabs.told.count
        var aReturned = false
        pageA.onDidAppear = { aReturned = true }
        stage.nav.popViewController(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { aReturned && stage.nav.topViewController === pageA }
        try #require(aReturned && stage.nav.topViewController === pageA, "NOT TESTED: Back from B did not return to A")
        try await Task.sleep(for: .milliseconds(150))
        let addedOnPopB = Array(stage.tabs.told.dropFirst(toldBeforePopB))
        let noneRestoredOnPopB = addedOnPopB.allSatisfy(\.hidden)
        #expect(stage.tabs.isTabBarHidden, "Back from B showed the tab bar over A")
        #expect(noneRestoredOnPopB, "Back from B called setTabBarHidden(false) over A: \(addedOnPopB)")

        stage.nav.popViewController(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.nav.topViewController === stage.first && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(stage.nav.topViewController === stage.first, "NOT TESTED: Back from A did not reach the first page")
        #expect(!stage.tabs.isTabBarHidden, "Back from A left the tab bar hidden")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back from A")
    }

    /// A, then B over A, then a cancelled interactive swipe back from B toward A: the bar must stay away over B
    /// (A's cancelled `viewWillAppear` completion must not show it), then Back to A leaves it away, then Back shows it.
    @Test func cancelledSwipeFromBToAKeepsBarHiddenThenTwoBacksRestoreIt() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")
        try #require(UIView.areAnimationsEnabled, "NOT TESTED: animations are switched off")

        let pageA = HidingPage()
        stage.nav.pushViewController(pageA, animated: false)
        attachHider(to: pageA)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed }
        try #require(stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed, "NOT TESTED: A did not hide the tab bar")

        let pageB = HidingPage()
        var bAppeared = false
        pageB.onDidAppear = { bAppeared = true }
        stage.nav.pushViewController(pageB, animated: false)
        attachHider(to: pageB)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed }
        try #require(bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed, "NOT TESTED: B did not appear and mark hidesBottomBarWhenPushed over A")

        let toldBeforeSwipe = stage.tabs.told.count
        let driver = InteractivePopDriver()
        stage.nav.delegate = driver
        stage.nav.popViewController(animated: true)
        driver.interactor.update(0.35)
        try await Task.sleep(for: .milliseconds(60))
        driver.interactor.cancel()

        try await stage.until(3) { driver.wasCancelled && stage.nav.transitionCoordinator == nil }
        try #require(driver.sawPop && driver.wasCancelled, "NOT TESTED: interactive pop cancellation did not run")
        try #require(stage.nav.topViewController === pageB, "NOT TESTED: cancelled swipe did not stay on B")
        try await Task.sleep(for: .milliseconds(150))
        let addedDuringCancel = Array(stage.tabs.told.dropFirst(toldBeforeSwipe))
        let noneRestoredOnCancel = addedDuringCancel.allSatisfy(\.hidden)
        #expect(stage.tabs.isTabBarHidden, "cancelled swipe from B to A left the tab bar visible over B")
        #expect(noneRestoredOnCancel, "cancelled swipe from B to A called setTabBarHidden(false): \(addedDuringCancel)")

        driver.interactive = false
        stage.nav.delegate = nil
        var aReturned = false
        pageA.onDidAppear = { aReturned = true }
        let toldBeforePopB = stage.tabs.told.count
        stage.nav.popViewController(animated: true)
        try await stage.until(3) { aReturned && stage.nav.topViewController === pageA && stage.nav.transitionCoordinator == nil }
        try #require(aReturned && stage.nav.topViewController === pageA && stage.nav.transitionCoordinator == nil, "NOT TESTED: Back from B did not settle on A")
        try await Task.sleep(for: .milliseconds(150))
        let addedOnPopB = Array(stage.tabs.told.dropFirst(toldBeforePopB))
        let noneRestoredOnPopB = addedOnPopB.allSatisfy(\.hidden)
        #expect(stage.tabs.isTabBarHidden, "Back from B to A showed the tab bar over A")
        #expect(noneRestoredOnPopB, "Back from B to A restored the bar: \(addedOnPopB)")

        stage.nav.popViewController(animated: true)
        try await stage.until(3) { stage.nav.topViewController === stage.first && stage.nav.transitionCoordinator == nil && !stage.tabs.isTabBarHidden }
        try #require(stage.nav.topViewController === stage.first && stage.nav.transitionCoordinator == nil, "NOT TESTED: Back from A did not settle on root")
        #expect(!stage.tabs.isTabBarHidden, "Back from A to root left the tab bar hidden")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back from A")
    }

    /// A, then B over A, then pop directly to the first page: the tab bar returns in sight.
    @Test func hidingPageOverHidingPagePopToRootShowsBar() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        let pageA = HidingPage()
        stage.nav.pushViewController(pageA, animated: false)
        attachHider(to: pageA)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed }
        try #require(stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed, "NOT TESTED: A did not hide the tab bar")

        let pageB = HidingPage()
        var bAppeared = false
        pageB.onDidAppear = { bAppeared = true }
        stage.nav.pushViewController(pageB, animated: false)
        attachHider(to: pageB)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed }
        try #require(bAppeared && stage.nav.topViewController === pageB && pageB.hidesBottomBarWhenPushed, "NOT TESTED: B did not appear and mark hidesBottomBarWhenPushed over A")

        stage.nav.popToRootViewController(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.nav.topViewController === stage.first && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(stage.nav.topViewController === stage.first, "NOT TESTED: pop to root did not reach the first page")
        #expect(!stage.tabs.isTabBarHidden, "pop to root from B over A left the tab bar hidden")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after pop to root")
    }

    private struct HostedHidingBody: View {
        var body: some View {
            Color.clear.background(DuoTabBarHider(active: true))
        }
    }

    /// A pushed hiding page whose `DuoTabBarHider` joins via SwiftUI's `UIViewControllerRepresentable`
    /// when the hosting controller builds and lays out, with no hand-set `hidesBottomBarWhenPushed`.
    private final class SwiftUIHidingPage: UIHostingController<HostedHidingBody> {
        var onDidAppear: (() -> Void)?

        init() {
            super.init(rootView: HostedHidingBody())
        }

        @available(*, unavailable)
        required init?(coder aDecoder: NSCoder) { nil }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onDidAppear?()
        }
    }

    /// A replaced by C in the same stack with no animation and no hand-set mark on C: C's hider joins
    /// through SwiftUI, every `setTabBarHidden` call is recorded, the bar is never shown in between,
    /// and Back from C brings the bar back.
    @Test func replacingHidingPageWithAnotherInSameStackNeverShowsBarUntilBack() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        // After its checks only a weak reference to A is kept, so when C replaces it A is released as in the
        // app, and its hider's dismantle and detach restore run.
        weak var weakA: SwiftUIHidingPage?
        do {
            let pageA = SwiftUIHidingPage()
            weakA = pageA
            stage.nav.pushViewController(pageA, animated: false)
            stage.window.layoutIfNeeded()
            try await stage.until(3) { stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed }
            try #require(stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed, "NOT TESTED: A did not hide the tab bar")
        }

        let pageC = SwiftUIHidingPage()
        try #require(!pageC.hidesBottomBarWhenPushed, "NOT TESTED: replacement page C already had hidesBottomBarWhenPushed set before entering the stack")
        try #require(pageC.children.isEmpty, "NOT TESTED: replacement page C already had a hider child before entering the stack")
        var cAppeared = false
        pageC.onDidAppear = { cAppeared = true }

        let toldBeforeReplace = stage.tabs.told.count
        stage.nav.setViewControllers([stage.first, pageC], animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { cAppeared && stage.nav.topViewController === pageC && pageC.hidesBottomBarWhenPushed && weakA == nil }
        try #require(cAppeared && stage.nav.topViewController === pageC, "NOT TESTED: replacement page C did not appear")
        try #require(pageC.hidesBottomBarWhenPushed, "NOT TESTED: SwiftUI hider did not mark replacement page C")
        try #require(weakA == nil, "NOT TESTED: page A was still alive after the replace, so its release path never ran")
        try await Task.sleep(for: .milliseconds(150))
        let addedDuringReplace = Array(stage.tabs.told.dropFirst(toldBeforeReplace))
        let neverShownInBetween = addedDuringReplace.allSatisfy(\.hidden)
        #expect(neverShownInBetween, "replacing A with C showed the tab bar in between: \(addedDuringReplace)")
        #expect(stage.tabs.isTabBarHidden, "the tab bar is visible over replacement page C")

        stage.nav.popViewController(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.nav.topViewController === stage.first && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(stage.nav.topViewController === stage.first, "NOT TESTED: Back from C did not reach the first page")
        #expect(!stage.tabs.isTabBarHidden, "Back from replacement page C left the tab bar hidden")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back from C")
    }

    /// A full-screen cover presented over A and dismissed must leave A owning the hidden bar so Back shows it.
    @Test func fullScreenCoverOverHidingPageAndDismissedThenBackShowsBar() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        let pageA = HidingPage()
        stage.nav.pushViewController(pageA, animated: false)
        attachHider(to: pageA)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed }
        try #require(stage.tabs.isTabBarHidden && pageA.hidesBottomBarWhenPushed, "NOT TESTED: A did not hide the tab bar")

        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        var aDisappeared = false
        pageA.onDidDisappear = { aDisappeared = true }
        let toldBeforeCover = stage.tabs.told.count
        stage.tabs.present(cover, animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.presentedViewController === cover && aDisappeared }
        try #require(stage.tabs.presentedViewController === cover, "NOT TESTED: full-screen cover did not present")
        try #require(aDisappeared, "NOT TESTED: A did not disappear under the full-screen cover")
        let addedOnCover = Array(stage.tabs.told.dropFirst(toldBeforeCover))
        let noneRestoredOnCover = addedOnCover.allSatisfy(\.hidden)
        #expect(noneRestoredOnCover, "presenting full-screen cover over A called setTabBarHidden(false): \(addedOnCover)")
        #expect(stage.tabs.isTabBarHidden, "presenting full-screen cover over A showed the tab bar")

        var aReappeared = false
        pageA.onDidAppear = { aReappeared = true }
        stage.tabs.dismiss(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.presentedViewController == nil && aReappeared }
        try #require(stage.tabs.presentedViewController == nil, "NOT TESTED: full-screen cover did not dismiss")
        try #require(aReappeared, "NOT TESTED: A did not reappear after dismissing the cover")
        #expect(stage.tabs.isTabBarHidden, "the tab bar reappeared over A after dismissing the cover")

        stage.nav.popViewController(animated: false)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.nav.topViewController === stage.first && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(stage.nav.topViewController === stage.first, "NOT TESTED: Back from A did not reach the first page")
        #expect(!stage.tabs.isTabBarHidden, "Back from A after full-screen cover left the tab bar hidden")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back from A")
    }

    private func runCrossTabChatSwitch(
        newPageAppearsFirst: Bool,
        overPushedPage: Bool,
        returnToHomeTabBeforeBack: Bool = false
    ) async throws {
        let stage = try Stage()
        defer { stage.close() }
        // Plain roots with no DuoChatsRootBarBridge, as on a normal iPhone.
        let homeRoot = UIViewController()
        let homeNav = UINavigationController(rootViewController: homeRoot)
        homeNav.tabBarItem = UITabBarItem(title: "Home", image: UIImage(systemName: "house"), tag: 0)
        let chatsRoot = UIViewController()
        let chatsNav = UINavigationController(rootViewController: chatsRoot)
        chatsNav.tabBarItem = UITabBarItem(title: "Chats", image: UIImage(systemName: "bubble"), tag: 1)
        stage.tabs.viewControllers = [homeNav, chatsNav]
        stage.window.layoutIfNeeded()
        try await stage.until(3) { DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
        try #require(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "NOT TESTED: the tab bar is not in sight")

        let homeUnder: UIViewController
        let chatsUnder: UIViewController
        if overPushedPage {
            let homeMiddle = UIViewController()
            let chatsMiddle = UIViewController()
            homeNav.pushViewController(homeMiddle, animated: false)
            chatsNav.pushViewController(chatsMiddle, animated: false)
            stage.window.layoutIfNeeded()
            homeUnder = homeMiddle
            chatsUnder = chatsMiddle
        } else {
            homeUnder = homeRoot
            chatsUnder = chatsRoot
        }

        let oldPage = HidingPage()
        homeNav.pushViewController(oldPage, animated: false)
        let oldHider = attachHider(to: oldPage)
        stage.window.layoutIfNeeded()
        try await stage.until(3) { stage.tabs.isTabBarHidden }
        try #require(stage.tabs.isTabBarHidden, "NOT TESTED: the bar did not hide over Home's open chat")

        let newPage = HidingPage()
        newPage.passesOn = false
        chatsNav.pushViewController(newPage, animated: false)
        let newHider = attachHider(to: newPage)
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
        print("HIDER_ORDER \(newPageAppearsFirst ? "new-first" : "old-first") overPushed=\(overPushedPage): \(order.joined(separator: " -> "))")

        try await Task.sleep(for: .milliseconds(250))
        let added = Array(stage.tabs.told.dropFirst(toldBefore))
        let noneRestored = added.allSatisfy(\.hidden)
        #expect(stage.tabs.isTabBarHidden, "the tab bar reappeared over the target tab's open chat (\(order))")
        #expect(noneRestored, "viewDidDisappear restored the bar over another hiding page: \(added)")

        newPage.passesOn = true
        oldPage.passesOn = true

        if returnToHomeTabBeforeBack {
            // Switch back from Chats' open chat to Home's open chat by its tab: bar stays hidden, and Back on Home restores it.
            let toldBeforeReturn = stage.tabs.told.count
            var homeChatAppeared = false
            oldPage.onDidAppear = { homeChatAppeared = true }
            stage.tabs.selectedIndex = 0
            stage.window.layoutIfNeeded()
            try await stage.until(3) { homeChatAppeared && stage.tabs.selectedViewController === homeNav }
            try #require(homeChatAppeared && stage.tabs.selectedViewController === homeNav, "NOT TESTED: switching back to Home did not show Home's open chat")
            try await Task.sleep(for: .milliseconds(200))
            let addedOnReturn = Array(stage.tabs.told.dropFirst(toldBeforeReturn))
            let noneRestoredOnReturn = addedOnReturn.allSatisfy(\.hidden)
            #expect(stage.tabs.isTabBarHidden, "switching back to Home's open chat showed the tab bar")
            #expect(noneRestoredOnReturn, "switching back to Home's open chat called setTabBarHidden(false): \(addedOnReturn)")

            homeNav.popViewController(animated: false)
            stage.window.layoutIfNeeded()
            try await stage.until(3) { homeNav.topViewController === homeUnder && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
            try #require(homeNav.topViewController === homeUnder, "NOT TESTED: Back on Home did not land on expected page")
            #expect(!stage.tabs.isTabBarHidden, "Back on Home after returning from Chats' chat left the bar hidden")
            #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back on Home")

            // Switching to Chats' still-open chat takes the bar out of sight again, and Back there brings it back too.
            // UIKit keeps the bar away here through the chat page's hidesBottomBarWhenPushed, without setting
            // isTabBarHidden, so the check reads what the user sees rather than that flag.
            let toldBeforeChatsReturn = stage.tabs.told.count
            var chatsChatAppeared = false
            newPage.onDidAppear = { chatsChatAppeared = true }
            stage.tabs.selectedIndex = 1
            stage.window.layoutIfNeeded()
            try await stage.until(3) { chatsChatAppeared && !DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
            try #require(chatsChatAppeared && stage.tabs.selectedViewController === chatsNav, "NOT TESTED: switching back to Chats did not show Chats' open chat")
            let addedOnChatsReturn = Array(stage.tabs.told.dropFirst(toldBeforeChatsReturn))
            let noneRestoredOnChatsReturn = addedOnChatsReturn.allSatisfy(\.hidden)
            #expect(!DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is in sight over Chats' still-open chat after returning to it")
            #expect(noneRestoredOnChatsReturn, "returning to Chats' still-open chat called setTabBarHidden(false): \(addedOnChatsReturn)")

            chatsNav.popViewController(animated: false)
            stage.window.layoutIfNeeded()
            try await stage.until(3) { chatsNav.topViewController === chatsUnder && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
            try #require(chatsNav.topViewController === chatsUnder, "NOT TESTED: Back on Chats did not land on expected page")
            #expect(!stage.tabs.isTabBarHidden, "Back on Chats left the bar hidden")
            #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back on Chats")
        } else {
            // Real Back from Chats' chat must bring the bar back even with no DuoChatsRootBarBridge on the root.
            chatsNav.popViewController(animated: false)
            stage.window.layoutIfNeeded()
            try await stage.until(3) { chatsNav.topViewController === chatsUnder && !stage.tabs.isTabBarHidden && DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs) }
            try #require(chatsNav.topViewController === chatsUnder, "NOT TESTED: Back on Chats did not land on expected page")
            #expect(!stage.tabs.isTabBarHidden, "Back on Chats after cross-tab switch left the bar hidden (overPushed=\(overPushedPage))")
            #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs), "the tab bar is not in sight after Back on Chats (overPushed=\(overPushedPage))")
        }
    }

    /// A notification opens a chat in Chats while a chat is open on Home: new page appears first, then Back restores the bar.
    @Test(arguments: [false, true]) func switchingFromOpenChatToAnotherTabsOpenChatNewAppearsFirst(_ overPushedPage: Bool) async throws {
        try await runCrossTabChatSwitch(newPageAppearsFirst: true, overPushedPage: overPushedPage)
    }

    /// A notification opens a chat in Chats while a chat is open on Home: old page disappears first, then Back restores the bar.
    @Test(arguments: [false, true]) func switchingFromOpenChatToAnotherTabsOpenChatOldDisappearsFirst(_ overPushedPage: Bool) async throws {
        try await runCrossTabChatSwitch(newPageAppearsFirst: false, overPushedPage: overPushedPage)
    }

    /// Home's open chat -> Chats' open chat -> back to Home's open chat by its tab -> Back on Home (and then Back on Chats).
    @Test(arguments: [false, true]) func crossTabChatSwitchAndReturnToHomeChatRestoresBarOnBack(_ overPushedPage: Bool) async throws {
        try await runCrossTabChatSwitch(newPageAppearsFirst: true, overPushedPage: overPushedPage, returnToHomeTabBeforeBack: true)
    }

    /// True only on a non-Duo iPad host, where UIKit can form regular-width iPad windows and expanded splits.
    private nonisolated static func runsOnIPadHost() async -> Bool {
        await MainActor.run { UIDevice.current.userInterfaceIdiom == .pad && !DuoState.shared.isDuo }
    }

    /// Regular-width iPad (including 678x1024 half screen) renders tabs at the top with the bottom `tabBar` hidden:
    /// `tabBarVisiblyOnScreen` must treat the bar as in sight while `!isTabBarHidden`, hide on push, and restore on Back.
    @Test(.enabled("NOT TESTED: requires a non-Duo iPad host") { await TabBarHiderOrderTests.runsOnIPadHost() })
    func topTabsOnRegularWidthHalfScreenIPadHideAndRestoreOnBack() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "NOT TESTED: no connected UIWindowScene"
        )
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 678, height: 1024)
        let tabs = Tabs()
        tabs.traitOverrides.userInterfaceIdiom = .pad
        tabs.traitOverrides.horizontalSizeClass = .regular
        let first = FirstPage()
        let nav = UINavigationController(rootViewController: first)
        nav.tabBarItem = UITabBarItem(title: "Chats", image: UIImage(systemName: "bubble"), tag: 0)
        let other = UIViewController()
        other.tabBarItem = UITabBarItem(title: "More", image: UIImage(systemName: "ellipsis"), tag: 1)
        tabs.viewControllers = [nav, other]
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        window.frame = CGRect(x: 0, y: 0, width: 678, height: 1024)
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        let gotSize = "\(Int(window.bounds.width.rounded()))x\(Int(window.bounds.height.rounded()))"
        if DuoState.shared.isDuo {
            try Test.cancel("NOT TESTED: host is Duo; top-tab iPad placement does not apply on Duo")
        }
        if Int(window.bounds.width.rounded()) != 678
            || Int(window.bounds.height.rounded()) != 1024
            || tabs.traitCollection.userInterfaceIdiom != .pad
            || tabs.traitCollection.horizontalSizeClass != .regular {
            try Test.cancel("NOT TESTED: host could not make a 678x1024 regular-width iPad window (got \(gotSize), idiom=\(tabs.traitCollection.userInterfaceIdiom.rawValue), hClass=\(tabs.traitCollection.horizontalSizeClass.rawValue))")
        }

        // Simulate iPadOS hiding the legacy bottom tabBar while floating top tabs are shown.
        tabs.tabBar.isHidden = true
        #expect(DuoTabBarHider.tabBarStandsAtTop(tabs))
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "regular-width iPad top tabs must count as in sight while !isTabBarHidden")

        let page = HidingPage()
        nav.pushViewController(page, animated: false)
        attachHider(to: page)
        window.layoutIfNeeded()
        let deadline = Date().addingTimeInterval(3)
        while !tabs.isTabBarHidden, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(nav.topViewController === page, "NOT TESTED: hiding page did not push on 678x1024 regular-width iPad")
        #expect(tabs.isTabBarHidden, "hiding page did not hide top tabs on 678x1024 regular-width iPad")
        #expect(!DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "hidden top tabs must not count as in sight")

        nav.popViewController(animated: false)
        window.layoutIfNeeded()
        let popDeadline = Date().addingTimeInterval(3)
        while tabs.isTabBarHidden, Date() < popDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(nav.topViewController === first, "NOT TESTED: Back did not return to root on 678x1024 regular-width iPad")
        #expect(!tabs.isTabBarHidden, "Back did not restore top tabs on 678x1024 regular-width iPad")
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "restored top tabs must count as in sight again")
    }

    /// Only non-Duo regular-width iPad uses the top-tab rule; compact iPad, every iPhone, and Duo keep bottom-bar visibility checks.
    @Test func tabBarVisiblyOnScreenRespectsTopVsBottomPlacement() async throws {
        if DuoState.shared.isDuo {
            try Test.cancel("NOT TESTED: host is Duo; top-tab iPad placement does not apply on Duo")
        }
        let stage = try Stage()
        defer { stage.close() }

        stage.tabs.tabBar.isHidden = true
        stage.tabs.traitOverrides.userInterfaceIdiom = .pad
        stage.tabs.traitOverrides.horizontalSizeClass = .regular
        stage.window.layoutIfNeeded()
        try #require(
            stage.tabs.traitCollection.userInterfaceIdiom == .pad && stage.tabs.traitCollection.horizontalSizeClass == .regular,
            "NOT TESTED: traitOverrides did not apply pad/regular traits"
        )
        #expect(DuoTabBarHider.tabBarStandsAtTop(stage.tabs, isDuo: false))
        #expect(!DuoTabBarHider.tabBarStandsAtTop(stage.tabs, isDuo: true))
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs))
        stage.tabs.setTabBarHidden(true, animated: false)
        #expect(!DuoTabBarHider.tabBarVisiblyOnScreen(stage.tabs))
        stage.tabs.setTabBarHidden(false, animated: false)

        // At the bottom the bar view itself decides, unlike at the top, where a hand-hidden bar still counts as in
        // sight. setTabBarHidden(false) above shows the bar view again, so each bottom case hides it by hand first.
        stage.tabs.traitOverrides.horizontalSizeClass = .compact
        stage.window.layoutIfNeeded()
        #expect(!DuoTabBarHider.tabBarStandsAtTop(stage.tabs, isDuo: false))
        try expectBottomBarReadsItsView(stage.tabs, "compact iPad")

        // An iPad host given the phone idiom is still an iPad's tab bar controller, so this leg stands for an iPhone only
        // on a phone host.
        if UIDevice.current.userInterfaceIdiom == .phone {
            stage.tabs.traitOverrides.userInterfaceIdiom = .phone
            stage.tabs.traitOverrides.horizontalSizeClass = .regular
            stage.window.layoutIfNeeded()
            #expect(!DuoTabBarHider.tabBarStandsAtTop(stage.tabs, isDuo: false))
            try expectBottomBarReadsItsView(stage.tabs, "regular-width iPhone")
        } else {
            try? FileHandle.standardError.write(contentsOf: Data("NOT TESTED: the regular-width iPhone leg needs a phone host\n".utf8))
        }
    }

    /// A bottom bar hidden by hand is out of sight, and in sight again once shown.
    private func expectBottomBarReadsItsView(_ tabs: UITabBarController, _ placement: String) throws {
        tabs.tabBar.isHidden = true
        try #require(tabs.tabBar.isHidden, "NOT TESTED: the bottom bar did not stay hidden (\(placement))")
        #expect(!DuoTabBarHider.tabBarVisiblyOnScreen(tabs), "a hand-hidden bottom bar counts as in sight (\(placement))")
        tabs.tabBar.isHidden = false
        let bar = tabs.tabBar
        #expect(DuoTabBarHider.tabBarVisiblyOnScreen(tabs), """
            a shown bottom bar does not count as in sight (\(placement)): window \(bar.window != nil), isHidden \(bar.isHidden), \
            alpha \(bar.alpha), layer opacity \(bar.layer.opacity), \
            frame \(bar.window.map { bar.convert(bar.bounds, to: $0) } ?? .null) in \(bar.window?.bounds ?? .null)
            """)
    }

    /// Upright open Duo's split-view tab-bar handoff helper is strictly Duo-only and only true for Chats with a chat alone or pending.
    @Test func duoSplitChatsKeepsBarHiddenOnlyOnUprightOpenDuoChats() {
        #expect(!DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: false, selectedTab: .chats, chatHasChatsAlone: true, chatsListOverlays: true, hasPendingChatRoute: true
        ))
        #expect(!DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: true, selectedTab: .dashboard, chatHasChatsAlone: true, chatsListOverlays: true, hasPendingChatRoute: true
        ))
        #expect(!DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: true, selectedTab: .chats, chatHasChatsAlone: false, chatsListOverlays: true, hasPendingChatRoute: false
        ))
        #expect(!DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: true, selectedTab: .chats, chatHasChatsAlone: false, chatsListOverlays: false, hasPendingChatRoute: true
        ))
        #expect(DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: true, selectedTab: .chats, chatHasChatsAlone: true, chatsListOverlays: true, hasPendingChatRoute: false
        ))
        #expect(DuoTabBarHider.duoSplitChatsKeepsBarHidden(
            isDuo: true, selectedTab: .chats, chatHasChatsAlone: false, chatsListOverlays: true, hasPendingChatRoute: true
        ))
    }

    /// `selectedTabTopHidesBar` follows only what is in front: never buried stack pages and never unselected tabs.
    /// Runs on every iPhone, Duo, and iPad host.
    @Test func selectedTabTopHidesBarFollowsOnlyFrontChildren() {
        // 1. Buried hiding page inside a nested stack underneath a non-hiding top page must be ignored.
        let nestedRoot = UIViewController()
        let nestedHiding = UIViewController()
        nestedHiding.hidesBottomBarWhenPushed = true
        let nestedNav = UINavigationController(rootViewController: nestedRoot)
        nestedNav.pushViewController(nestedHiding, animated: false)

        let buriedHost = UIViewController()
        buriedHost.addChild(nestedNav)
        nestedNav.didMove(toParent: buriedHost)
        let frontPlain = UIViewController()
        let outerNav = UINavigationController(rootViewController: UIViewController())
        outerNav.pushViewController(buriedHost, animated: false)
        outerNav.pushViewController(frontPlain, animated: false)
        #expect(!DuoTabBarHider.selectedTabTopHidesBar(outerNav), "buried page below topViewController must not count")

        // 2. Unselected child of a nested tab bar controller must be ignored.
        let selectedNav = UINavigationController(rootViewController: UIViewController())
        let hiddenTabNav = UINavigationController(rootViewController: UIViewController())
        let hiddenTabPage = UIViewController()
        hiddenTabPage.hidesBottomBarWhenPushed = true
        hiddenTabNav.pushViewController(hiddenTabPage, animated: false)
        let nestedTBC = UITabBarController()
        nestedTBC.viewControllers = [selectedNav, hiddenTabNav]
        nestedTBC.selectedIndex = 0
        #expect(!DuoTabBarHider.selectedTabTopHidesBar(nestedTBC), "unselected tab child must not count")
        nestedTBC.selectedIndex = 1
        #expect(DuoTabBarHider.selectedTabTopHidesBar(nestedTBC), "selected tab child with hiding top must count")
    }

    /// In an expanded split view in `.secondaryOnly`, `selectedTabTopHidesBar` ignores the hidden primary column
    /// and counts only the visible detail column. Requires a non-Duo iPad host for an expanded split.
    @Test(.enabled("NOT TESTED: requires a non-Duo iPad host") { await TabBarHiderOrderTests.runsOnIPadHost() })
    func selectedTabTopHidesBarFollowsOnlyVisibleSplitColumns() throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "NOT TESTED: no connected UIWindowScene"
        )
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 800)
        let split = UISplitViewController(style: .doubleColumn)
        split.traitOverrides.horizontalSizeClass = .regular
        let primaryNav = UINavigationController(rootViewController: UIViewController())
        let primaryHiding = UIViewController()
        primaryHiding.hidesBottomBarWhenPushed = true
        primaryNav.pushViewController(primaryHiding, animated: false)
        let detailNav = UINavigationController(rootViewController: UIViewController())
        split.setViewController(primaryNav, for: .primary)
        split.setViewController(detailNav, for: .secondary)
        split.preferredDisplayMode = .secondaryOnly
        window.rootViewController = split
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        if split.isCollapsed || split.displayMode != .secondaryOnly {
            try Test.cancel("NOT TESTED: host split view did not enter expanded secondaryOnly mode (collapsed=\(split.isCollapsed), mode=\(split.displayMode.rawValue))")
        }
        #expect(!DuoTabBarHider.selectedTabTopHidesBar(split), "hidden primary column must be ignored in secondaryOnly mode")

        let detailHiding = UIViewController()
        detailHiding.hidesBottomBarWhenPushed = true
        detailNav.pushViewController(detailHiding, animated: false)
        #expect(DuoTabBarHider.selectedTabTopHidesBar(split), "visible detail column hiding page must count in secondaryOnly mode")
    }
}
#endif
