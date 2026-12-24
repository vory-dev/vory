import Foundation
import SwiftUI
import Testing
@testable import Vory
#if os(iOS)
import UIKit
#endif

#if os(iOS)
/// Verifies `DuoState`'s sheet-chat page list and owner tracking rules (half-swipe, empty-list fallback, dead tokens,
/// dead owners, rebuilt first pages, second New Message while open) and real-stack pop and rebuild recovery.
@MainActor @Suite(.serialized) struct SheetChatOwnerTests {
    private func sampleChat(profile: String = "work") -> DuoState.ComposedDestination {
        .chat(ChatRoute(storedID: nil, title: nil, profile: profile, token: UUID()))
    }

    private func withCleanTab(_ tab: AppModel.AppTab, _ body: () throws -> Void) rethrows {
        let state = DuoState.shared
        let prevPending = state.pendingComposePush
        let prevPushes = state.composedPushByTab
        let prevOwners = state.sheetChatOwnerByTab
        state.pendingComposePush = nil
        state.clearSheetChat(on: tab)
        defer {
            state.clearSheetChat(on: tab)
            state.pendingComposePush = prevPending
            state.composedPushByTab = prevPushes
            state.sheetChatOwnerByTab = prevOwners
        }
        try body()
    }

    private func appearDeadToken(on tab: AppModel.AppTab) -> Bool {
        weak var weakToken: DuoState.SheetChatPageToken?
        func mount() {
            let token = DuoState.SheetChatPageToken()
            weakToken = token
            DuoState.shared.sheetChatPageAppeared(token, on: tab)
        }
        mount()
        return weakToken == nil
    }

    private func openWithDeadOwner(_ destination: DuoState.ComposedDestination, on tab: AppModel.AppTab) -> Bool {
        weak var weakOwner: DuoState.SheetChatPageToken?
        func mountAndOpen() {
            let token = DuoState.SheetChatPageToken()
            weakOwner = token
            DuoState.shared.sheetChatPageAppeared(token, on: tab)
            DuoState.shared.openSheetChat(destination, on: tab)
            DuoState.shared.sheetChatPageDisappeared(token, on: tab)
        }
        mountAndOpen()
        return weakOwner == nil
    }

    /// A cancelled half-swipe causes the page underneath to appear and disappear again while the front page never
    /// fires `onAppear` again: the front page stays at the end of the list and becomes the owner. Also verifies that
    /// a half-swipe toward the first page neither empties the list (no chat open) nor clears a chat owned by the
    /// first page itself (including when the first page carries two modifiers, as on Home).
    @Test func halfSwipeKeepsFrontPageInList() {
        let tab = AppModel.AppTab.settings
        withCleanTab(tab) {
            let state = DuoState.shared
            let root = DuoState.SheetChatPageToken()
            let rootUntitled = DuoState.SheetChatPageToken()
            let page1 = DuoState.SheetChatPageToken()
            let page2 = DuoState.SheetChatPageToken()
            let chatToken = DuoState.SheetChatPageToken()
            defer {
                for t in [root, rootUntitled, page1, page2, chatToken] {
                    state.sheetChatPageDisappeared(t, on: tab)
                }
            }

            // Stack: [root, page1, page2]
            state.sheetChatPageAppeared(root, on: tab, first: true)
            state.sheetChatPageDisappeared(root, on: tab)
            state.sheetChatPageAppeared(page1, on: tab)
            state.sheetChatPageDisappeared(page1, on: tab)
            state.sheetChatPageAppeared(page2, on: tab)

            // Cancelled half-swipe from page2 toward page1: page1 appears then disappears; page2 stays in front.
            state.sheetChatPageAppeared(page1, on: tab)
            state.sheetChatPageDisappeared(page1, on: tab)

            let dest1 = sampleChat(profile: "home")
            state.openSheetChat(dest1, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == page2.id, "half-swipe lost the front page as owner")
            #expect(state.composedPushByTab[tab] == dest1)

            // Cancelled half-swipe from page1 toward root while no chat is open must not empty the list.
            state.clearSheetChat(on: tab)
            state.sheetChatPageDisappeared(page2, on: tab)
            state.sheetChatPageAppeared(page1, on: tab)
            state.sheetChatPageAppeared(root, on: tab, first: true)
            state.sheetChatPageDisappeared(root, on: tab)

            let dest2 = sampleChat(profile: "work")
            state.openSheetChat(dest2, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == page1.id, "first page appearing during half-swipe emptied the list")

            // Cancelled half-swipe from [root(+untitled), chat] toward root must not clear a chat owned by the first page.
            state.clearSheetChat(on: tab)
            state.sheetChatPageDisappeared(page1, on: tab)
            state.sheetChatPageAppeared(root, on: tab, first: true)
            state.sheetChatPageAppeared(rootUntitled, on: tab)

            let dest3 = sampleChat(profile: "home")
            state.openSheetChat(dest3, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == rootUntitled.id)
            state.sheetChatPageDisappeared(root, on: tab)
            state.sheetChatPageDisappeared(rootUntitled, on: tab)
            state.sheetChatPageAppeared(chatToken, on: tab)

            state.sheetChatPageAppeared(root, on: tab, first: true)
            #expect(state.composedPushByTab[tab] == dest3, "first page cleared its own chat during half-swipe")
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == rootUntitled.id, "first page cleared its own owner during half-swipe")
        }
    }

    /// When no live page is in the tab's list, `openSheetChat` leaves `sheetChatOwnerByTab[tab]` nil so the tab's
    /// first page answers via fallback, and the first page appearing later does not clear that fallback slot.
    @Test func emptyListFallsBackToFirstPage() {
        let tab = AppModel.AppTab.projects
        withCleanTab(tab) {
            let state = DuoState.shared
            let root = DuoState.SheetChatPageToken()
            defer { state.sheetChatPageDisappeared(root, on: tab) }

            let dest = sampleChat(profile: "work")
            state.openSheetChat(dest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab] == nil, "empty list must leave owner nil for first-page fallback")
            #expect(state.composedPushByTab[tab] == dest, "empty list must still fill composedPushByTab")

            // Half-swipe making the first page appear under its own fallback chat must not clear the slot.
            state.sheetChatPageAppeared(root, on: tab, first: true)
            #expect(state.composedPushByTab[tab] == dest, "first page cleared a fallback chat it owns")
            #expect(state.sheetChatOwnerByTab[tab] == nil)
        }
    }

    /// Deallocated tokens held weakly in the list are skipped: a live page underneath wins, and if only dead tokens
    /// remain, owner falls back to nil (first page).
    @Test func deadTokenIsSkipped() throws {
        let tab = AppModel.AppTab.status
        try withCleanTab(tab) {
            let state = DuoState.shared
            let live = DuoState.SheetChatPageToken()
            defer { state.sheetChatPageDisappeared(live, on: tab) }

            state.sheetChatPageAppeared(live, on: tab)
            try #require(appearDeadToken(on: tab), "NOT TESTED: transient token was not deallocated")

            let dest1 = sampleChat(profile: "home")
            state.openSheetChat(dest1, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == live.id, "dead token was not skipped in favor of live page")
            #expect(state.composedPushByTab[tab] == dest1)

            // Only a dead token left -> falls back to nil (first page).
            state.clearSheetChat(on: tab)
            state.sheetChatPageDisappeared(live, on: tab)
            try #require(appearDeadToken(on: tab), "NOT TESTED: second transient token was not deallocated")

            let dest2 = sampleChat(profile: "work")
            state.openSheetChat(dest2, on: tab)
            #expect(state.sheetChatOwnerByTab[tab] == nil, "dead-only list did not fall back to nil owner")
            #expect(state.composedPushByTab[tab] == dest2)
        }
    }

    /// A second New Message while the slot is already full keeps the latched owner (never switching to the chat's
    /// own pushed-page token) and replaces `composedPushByTab[tab]` in place.
    @Test func secondNewMessageKeepsOwnerAndReplacesChat() {
        let tab = AppModel.AppTab.cron
        withCleanTab(tab) {
            let state = DuoState.shared
            let page1 = DuoState.SheetChatPageToken()
            let chatToken = DuoState.SheetChatPageToken()
            defer {
                state.sheetChatPageDisappeared(page1, on: tab)
                state.sheetChatPageDisappeared(chatToken, on: tab)
            }

            state.sheetChatPageAppeared(page1, on: tab)
            let firstDest = sampleChat(profile: "home")
            state.openSheetChat(firstDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == page1.id)
            #expect(state.composedPushByTab[tab] == firstDest)

            // The opened chat is a pushed page itself and enters the list while page1 disappears.
            state.sheetChatPageDisappeared(page1, on: tab)
            state.sheetChatPageAppeared(chatToken, on: tab)

            let secondDest = sampleChat(profile: "work")
            state.openSheetChat(secondDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == page1.id, "second New Message moved the latched owner")
            #expect(state.composedPushByTab[tab] == secondDest, "second New Message did not replace the active chat")
        }
    }

    /// When a sheet chat's owner token has been deallocated, `hasActiveSheetChat` treats the slot as empty so
    /// `/new` does not overwrite a dead slot and the next `openSheetChat` latches the current frontmost page.
    @Test func deadOwnerCountsAsEmptySlot() throws {
        let tab = AppModel.AppTab.cron
        try withCleanTab(tab) {
            let state = DuoState.shared
            let page1 = DuoState.SheetChatPageToken()
            defer { state.sheetChatPageDisappeared(page1, on: tab) }

            let staleDest = sampleChat(profile: "home")
            try #require(openWithDeadOwner(staleDest, on: tab), "NOT TESTED: owner token was not deallocated")
            #expect(state.composedPushByTab[tab] == staleDest)
            #expect(state.sheetChatOwnerByTab[tab] != nil && state.sheetChatOwnerByTab[tab]?.token == nil)
            #expect(!state.hasActiveSheetChat(on: tab), "dead owner was treated as an active sheet chat")

            state.sheetChatPageAppeared(page1, on: tab)
            let freshDest = sampleChat(profile: "work")
            state.openSheetChat(freshDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == page1.id, "next sheet chat did not re-latch onto live page")
            #expect(state.composedPushByTab[tab] == freshDest)
            #expect(state.hasActiveSheetChat(on: tab))
        }
    }

    /// When a tab's stack is rebuilt while a sheet chat stands over its first page (single- or double-modifier root),
    /// the new first page carries a new token id and clears the stale slot on appear so the next chat opens cleanly.
    @Test func newFirstPageTokenClearsSlot() {
        let tab = AppModel.AppTab.dashboard
        withCleanTab(tab) {
            let state = DuoState.shared
            let oldRoot = DuoState.SheetChatPageToken()
            let oldRootUntitled = DuoState.SheetChatPageToken()
            let newRoot = DuoState.SheetChatPageToken()
            defer {
                for t in [oldRoot, oldRootUntitled, newRoot] {
                    state.sheetChatPageDisappeared(t, on: tab)
                }
            }

            // Single-modifier first page rebuilt while chat stands over it.
            state.sheetChatPageAppeared(oldRoot, on: tab, first: true)
            let firstDest = sampleChat(profile: "home")
            state.openSheetChat(firstDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == oldRoot.id)

            state.sheetChatPageDisappeared(oldRoot, on: tab)
            state.sheetChatPageAppeared(newRoot, on: tab, first: true)
            #expect(state.composedPushByTab[tab] == nil, "new first-page token did not clear stale sheet chat")
            #expect(state.sheetChatOwnerByTab[tab] == nil, "new first-page token did not clear stale owner")

            let secondDest = sampleChat(profile: "work")
            state.openSheetChat(secondDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == newRoot.id, "next chat did not latch the new first page")
            #expect(state.composedPushByTab[tab] == secondDest)

            // Double-modifier first page (untitledPage + tabRoot) rebuilt while chat stands over it.
            state.clearSheetChat(on: tab)
            state.sheetChatPageDisappeared(newRoot, on: tab)
            state.sheetChatPageAppeared(oldRoot, on: tab, first: true)
            state.sheetChatPageAppeared(oldRootUntitled, on: tab)
            state.openSheetChat(firstDest, on: tab)
            #expect(state.sheetChatOwnerByTab[tab]?.token?.id == oldRootUntitled.id)

            state.sheetChatPageDisappeared(oldRoot, on: tab)
            state.sheetChatPageDisappeared(oldRootUntitled, on: tab)
            state.sheetChatPageAppeared(newRoot, on: tab, first: true)
            #expect(state.composedPushByTab[tab] == nil, "new first-page token did not clear double-modifier root chat")
            #expect(state.sheetChatOwnerByTab[tab] == nil, "new first-page token did not clear double-modifier root owner")
        }
    }

    /// Real-stack test: two pushed pages, then a sheet chat on top, then `popToRootViewController` (as when tapping
    /// the tab bar item in `TabRoot`). Slot and owner must both clear when the first page reappears, and a
    /// subsequent New Message must open again cleanly on the first page.
    @Test func popToRootClearsSlotAndOwnerAndAllowsNewMessage() throws {
        let tab = AppModel.AppTab.settings
        try withCleanTab(tab) {
            let m = AppModel()
            m.selectedTab = tab
            try onScreen(
                DuoTabNavigationStack(tab: tab) {
                    OwnerChainPage(remaining: 2).tabRoot(tab)
                }
                .environment(\.pageTab, tab),
                m
            ) { host in
                let nav = try #require(findNav(in: host), "NOT TESTED: no navigation controller found")
                try openLink(in: nav)
                try openLink(in: nav)
                try #require(nav.viewControllers.count == 3, "NOT TESTED: setup didn't reach depth 2")

                m.stageComposedStart(
                    .chat(profile: "home", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav) == 4, "sheet chat didn't open over the two pushed pages")
                #expect(DuoState.shared.composedPushByTab[tab] != nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab]?.token != nil)

                _ = nav.popToRootViewController(animated: false)
                #expect(pages(nav) == 1, "popToRootViewController didn't return to the first page")
                #expect(DuoState.shared.composedPushByTab[tab] == nil, "composedPushByTab stayed full after popToRootViewController")
                #expect(DuoState.shared.sheetChatOwnerByTab[tab] == nil, "sheetChatOwnerByTab stayed set after popToRootViewController")

                // New Message must open cleanly again on the first page.
                m.stageComposedStart(
                    .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav) == 2, "New Message didn't open again after popToRootViewController")
                #expect(DuoState.shared.composedPushByTab[tab] != nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab]?.token != nil)

                _ = nav.popViewController(animated: false)
                #expect(pages(nav) == 1)
                #expect(DuoState.shared.composedPushByTab[tab] == nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab] == nil)
            }
        }
    }

    /// Real-stack test: a sheet chat stands over the first page (using `DuoRootToolbar`'s own `tab` without relying on
    /// `\.pageTab`), then the stack is rebuilt by changing an `.id` (as on gateway switch). The rebuilt first page must
    /// clear the stale slot so the next New Message opens a chat again.
    @Test func rebuiltStackClearsSlotAndAllowsNewMessage() throws {
        let tab = AppModel.AppTab.settings
        try withCleanTab(tab) {
            let m = AppModel()
            m.selectedTab = tab
            let box = StackRebuildBox()
            try onScreen(RebuildableStackHost(tab: tab, box: box), m) { host in
                let nav1 = try #require(findNav(in: host), "NOT TESTED: no navigation controller found")
                try #require(nav1.viewControllers.count == 1, "NOT TESTED: initial stack did not start at depth 0")

                m.stageComposedStart(
                    .chat(profile: "home", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav1) == 2, "sheet chat didn't open over the first page")
                #expect(DuoState.shared.composedPushByTab[tab] != nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab]?.token != nil)

                // Rebuild the entire tab stack by bumping `.id` while the chat stands over the first page.
                box.generation += 1
                wait()
                let nav2 = try #require(findNav(in: host), "NOT TESTED: rebuilt stack has no navigation controller")
                #expect(nav2.viewControllers.count == 1, "rebuilt stack did not start at depth 0")
                #expect(DuoState.shared.composedPushByTab[tab] == nil, "rebuilt first page didn't clear composedPushByTab")
                #expect(DuoState.shared.sheetChatOwnerByTab[tab] == nil, "rebuilt first page didn't clear sheetChatOwnerByTab")

                // New Message must open a chat again on the rebuilt stack.
                m.stageComposedStart(
                    .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav2) == 2, "New Message didn't open a chat on the rebuilt stack")
                #expect(DuoState.shared.composedPushByTab[tab] != nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab]?.token != nil)

                _ = nav2.popViewController(animated: false)
                #expect(pages(nav2) == 1)
                #expect(DuoState.shared.composedPushByTab[tab] == nil)
                #expect(DuoState.shared.sheetChatOwnerByTab[tab] == nil)
            }
        }
    }

    /// Real-stack test: two pushed pages, then a sheet chat on top, then `popToViewController` straight back to the
    /// first pushed page (jumping two pages without returning to the first page). The next New Message must open on
    /// top of that first pushed page; if SwiftUI kept the popped page's token alive, the failure says so explicitly.
    @Test func popToEarlierPushedPageAllowsNewMessage() throws {
        let tab = AppModel.AppTab.settings
        try withCleanTab(tab) {
            let m = AppModel()
            m.selectedTab = tab
            try onScreen(
                DuoTabNavigationStack(tab: tab) {
                    OwnerChainPage(remaining: 2).tabRoot(tab)
                }
                .environment(\.pageTab, tab),
                m
            ) { host in
                let nav = try #require(findNav(in: host), "NOT TESTED: no navigation controller found")
                try openLink(in: nav)
                try openLink(in: nav)
                let before = nav.viewControllers
                try #require(before.count == 3, "NOT TESTED: setup didn't reach depth 2")

                m.stageComposedStart(
                    .chat(profile: "home", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav) == 4, "sheet chat didn't open over the two pushed pages")

                let firstPushed = before[1]
                _ = nav.popToViewController(firstPushed, animated: false)
                #expect(pages(nav) == 2, "popToViewController didn't return to the first pushed page")
                #expect(nav.topViewController === firstPushed, "popToViewController didn't land on the first pushed page")

                let ownerAfterPop = DuoState.shared.sheetChatOwnerByTab[tab]?.token
                #expect(
                    ownerAfterPop == nil,
                    "SwiftUI kept the popped page's token alive after popToViewController; dead-owner recovery could not trigger"
                )

                m.stageComposedStart(
                    .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav) == 3, "New Message didn't open on top of the first pushed page after popToViewController")
                #expect(
                    nav.viewControllers.count >= 2 && Array(nav.viewControllers.prefix(2)) == Array(before.prefix(2)),
                    "the first pushed page underneath the new sheet chat was lost"
                )

                _ = nav.popViewController(animated: false)
                #expect(pages(nav) == 2 && nav.topViewController === firstPushed, "Back didn't return to the first pushed page")
                #expect(DuoState.shared.composedPushByTab[tab] == nil, "composedPushByTab wasn't cleared after Back")
                #expect(DuoState.shared.sheetChatOwnerByTab[tab] == nil, "sheetChatOwnerByTab wasn't cleared after Back")
            }
        }
    }

    /// Real-stack test: a button on a pushed page hands that page over, so its New Message chat goes on top of it although
    /// the tab noted it as gone. The page is the one `pushedPage()` gives the views on it.
    @Test func askingPageGetsItsChatWhenNotedAsGone() throws {
        let tab = AppModel.AppTab.settings
        try withCleanTab(tab) {
            let state = DuoState.shared
            let prevSheet = state.composeSheet
            defer { state.composeSheet = prevSheet }
            let m = AppModel()
            m.selectedTab = tab
            let pageBox = PageBox()
            try onScreen(
                DuoTabNavigationStack(tab: tab) {
                    List { NavigationLink { AskingPage(box: pageBox).pushedPage() } label: { Text("Open") } }
                        .tabRoot(tab)
                }
                .environment(\.pageTab, tab),
                m
            ) { host in
                let nav = try #require(findNav(in: host), "NOT TESTED: no navigation controller found")
                try openLink(in: nav)
                let before = nav.viewControllers
                let page = try #require(pageBox.page, "the pushed page's views weren't given their page")

                // Control: noted as gone, the page doesn't get the chat of a sheet that names no page.
                state.sheetChatPageDisappeared(page, on: tab)
                state.openSheetChat(sampleChat(), on: tab)
                try #require(state.sheetChatOwnerByTab[tab]?.token !== page, "NOT TESTED: the page noted as gone still gets the chat")
                state.clearSheetChat(on: tab)
                try #require(pages(nav) == 2 && nav.viewControllers == before, "NOT TESTED: the control left another page in front")
                state.sheetChatPageDisappeared(page, on: tab)

                m.duoStartNewChatSheet("work", over: page)
                #expect(state.composeSheet?.initialProfile == "work" && state.composeSheet?.sourceTab == tab)
                m.stageComposedStart(
                    .chat(profile: "work", text: "", attachments: [], cwd: nil, voice: false, model: nil, reasoning: nil),
                    on: tab
                )
                m.consumePendingComposePush()
                #expect(pages(nav) == 3, "the chat didn't open over the page that asked")
                #expect(state.sheetChatOwnerByTab[tab]?.token === page)

                _ = nav.popViewController(animated: false)
                #expect(pages(nav) == 2 && nav.topViewController === before[1], "Back didn't land on the page that asked")
            }
        }
    }

    // MARK: - Stack helpers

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

    private func wait() { RunLoop.current.run(until: Date().addingTimeInterval(1)) }

    private func pages(_ nav: UINavigationController) -> Int {
        wait()
        return nav.viewControllers.count
    }

    private func findNav(in root: UIViewController) -> UINavigationController? {
        var queue: [UIViewController] = [root]
        while !queue.isEmpty {
            let controller = queue.removeFirst()
            if let nav = controller as? UINavigationController { return nav }
            queue.append(contentsOf: controller.children)
        }
        return nil
    }

    private func openLink(in nav: UINavigationController) throws {
        func list(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            for sub in view.subviews { if let found = list(in: sub) { return found } }
            return nil
        }
        let count = nav.viewControllers.count, row = IndexPath(item: 0, section: 0)
        let links = try #require(nav.topViewController.flatMap { list(in: $0.view) }, "NOT TESTED: no list to tap in")
        links.delegate?.collectionView?(links, didSelectItemAt: row)
        if pages(nav) == count { links.delegate?.collectionView?(links, performPrimaryActionForItemAt: row) }
        try #require(pages(nav) == count + 1, "NOT TESTED: plain link didn't open its page")
    }
}

@MainActor private final class PageBox {
    var page: DuoState.SheetChatPageToken?
}

/// A pushed page that keeps the page it was given in `box`.
private struct AskingPage: View {
    @Environment(\.sheetChatPage) private var page
    let box: PageBox
    var body: some View {
        Text("Asking page").onAppear { box.page = page }
    }
}

private struct OwnerChainPage: View {
    var remaining: Int
    var body: some View {
        List {
            if remaining > 0 {
                NavigationLink { OwnerChainPage(remaining: remaining - 1).pushedPage() } label: { Text("Open \(remaining)") }
            } else {
                Text("Leaf")
            }
        }
    }
}

@MainActor @Observable private final class StackRebuildBox {
    var generation = 0
}

private struct RebuildableStackHost: View {
    var tab: AppModel.AppTab
    @Bindable var box: StackRebuildBox
    var body: some View {
        DuoTabNavigationStack(tab: tab) {
            Text("First page \(box.generation)")
                .tabRoot(tab)
        }
        .id(box.generation)
    }
}
#endif
