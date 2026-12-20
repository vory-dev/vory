import XCTest

/// Verification suite for Apple's stock tab and navigation bars on normal iPhones and iPads.
/// Captures a window screenshot of every opened page so layout issues are visible alongside assertions.
@MainActor
final class StockBarsAuditUITests: XCTestCase {
    private var app: XCUIApplication!

    private var mockEnv: (url: String, token: String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func any(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func shot(_ name: String) {
        DuoTestHelpers.capturePicture(self, name: name, app: app)
    }

    /// The lowest item under `root` that `keep` takes, read from one snapshot at a time and never from bound elements read
    /// again: snapshots 0.5 s apart until the lowest item's maxY is the same twice, for up to 5 s. Null or infinite frames
    /// are left out; hittable or not, an item counts. No item, or no settling, fails NOT TESTED naming the leg.
    private func settledLowest(_ root: XCUIElement, leg: String,
                               keep: (any XCUIElementSnapshot) -> Bool) throws -> (frame: CGRect, name: String, snapshots: Int) {
        var lastMaxY: CGFloat?
        var lowest: (frame: CGRect, name: String)?
        var taken = 0
        let deadline = Date().addingTimeInterval(5)
        while true {
            taken += 1
            lowest = nil
            if let tree = try? root.snapshot() {
                func walk(_ node: any XCUIElementSnapshot) {
                    let f = node.frame
                    if !f.isNull, !f.isInfinite, f.minX.isFinite, f.minY.isFinite, f.width.isFinite, f.height.isFinite,
                       !f.isEmpty, keep(node), f.maxY > (lowest?.frame.maxY ?? -CGFloat.greatestFiniteMagnitude) {
                        lowest = (f, node.identifier.isEmpty ? node.label : node.identifier)
                    }
                    for child in node.children { walk(child) }
                }
                walk(tree)
            }
            if let lowest, let lastMaxY, abs(lowest.frame.maxY - lastMaxY) < 0.5 {
                return (lowest.frame, lowest.name, taken)
            }
            lastMaxY = lowest?.frame.maxY
            if Date() >= deadline { break }
            pause(0.5)
        }
        let why = lowest == nil ? "no item in window to check clearance above stock tab bar" : "the lowest item never stood still in 5 s"
        return try XCTUnwrap(nil as (frame: CGRect, name: String, snapshots: Int)?, "NOT TESTED: \(leg): \(why) (\(taken) snapshots)")
    }

    private func launch(tab: String = "chats", extra: [String] = [], preferMock: Bool = false) {
        let e = ProcessInfo.processInfo.environment
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
        } else {
            app = XCUIApplication()
        }
        var args = ["-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none",
                    "-colorSchemePreference", e["HERMES_E2E_LOOK"] ?? "light"]
        if preferMock, let (url, token) = mockEnv {
            args = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            args = ["-vory-demo"] + args
        }
        app.launchArguments = args + extra
        app.launch()
    }

    private func isOpenDuoWindow() -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && DuoTestHelpers.isOpenDuo(app)
    }

    private func isNarrowNonDuo() -> Bool {
        let w = app.windows.firstMatch.frame
        return w.width < 700 && app.sideStrip() == nil && !isOpenDuoWindow()
    }

    private func topFloatingTabs() -> [(id: String, button: XCUIElement)] {
        let w = app.windows.firstMatch.frame
        return app.tabList().tabs.filter {
            $0.button.exists && $0.button.isHittable && !$0.button.frame.isEmpty && $0.button.frame.maxY <= w.minY + 130
        }
    }

    /// Apple's bottom tab bar's frame while it is on screen and in use: in the window's lower half, its top above the
    /// window's bottom edge, and at least one of its tab buttons hittable. A bar moved off screen or hidden gives nil,
    /// so no clearance check passes against it without judging.
    private func bottomStockTabBarFrame() -> CGRect? {
        let w = app.windows.firstMatch.frame
        let bar = app.tabBars.firstMatch
        guard bar.exists, !bar.frame.isEmpty, bar.frame.minY > w.midY, bar.frame.minY < w.maxY - 1 else { return nil }
        let hittableTab = bar.buttons.allElementsBoundByIndex.contains {
            $0.exists && $0.isHittable && !$0.identifier.hasPrefix("keys.") && TabTitles.exactOrBadgedID(forLabel: $0.label) != nil
        }
        return hittableTab ? bar.frame : nil
    }

    private func waitForChatRow(timeout: TimeInterval = 30) -> XCUIElement? {
        let query = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list' OR label CONTAINS[c] 'Disk cleanup'"))
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let hit = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return hit }
            pause(0.25)
        } while Date() < end
        return nil
    }

    // MARK: 1. Narrow root pages show one inline title

    func testNoDoubleTitleOnNarrowRootPages() throws {
        launch(tab: "chats")
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing")
        pause(1.2)
        guard isNarrowNonDuo() else {
            throw XCTSkip("NOT TESTED: narrow non-Duo window required (window \(app.windows.firstMatch.frame))")
        }
        XCTAssertFalse(any("morph.bar").exists, "custom morph.bar must not appear under stock bars")

        let win = app.windows.firstMatch.frame
        let pages: [(id: String, tabTitle: String, headings: [String])] = [
            ("bots", "Bots", ["Bots"]),
            ("chats", "Chats", ["Chats"]),
            ("cron", "Tasks", ["Tasks", "Scheduled Tasks"]),
            ("dashboard", "Home", ["Home"]),
            ("settings", "More", ["More"]),
        ]

        for page in pages {
            guard let tab = app.appTab(page.id, title: page.tabTitle, timeout: 10) else {
                XCTFail("Missing \(page.tabTitle) tab on 5-tab bar")
                continue
            }
            tab.tap()
            pause(1.0)
            shot("stock-title-\(page.id)")

            let topBandMaxY = win.minY + 160
            let matches = app.staticTexts.matching(NSPredicate(format: "label IN %@", page.headings)).allElementsBoundByIndex.filter { el in
                guard el.exists, !el.frame.isEmpty else { return false }
                return el.frame.minY >= win.minY && el.frame.maxY <= topBandMaxY
            }
            let uniqueFrames = matches.reduce(into: [CGRect]()) { acc, el in
                if !acc.contains(where: { abs($0.minY - el.frame.minY) <= 4 && abs($0.minX - el.frame.minX) <= 4 }) {
                    acc.append(el.frame)
                }
            }
            print("STOCK_TITLE \(page.id): matches=\(uniqueFrames.count) frames=\(uniqueFrames)")
            XCTAssertEqual(uniqueFrames.count, 1, "\(page.tabTitle): expected exactly one top heading, found \(uniqueFrames.count) (\(uniqueFrames))")
            // A large title's own text is taller than an inline one's.
            for heading in uniqueFrames {
                XCTAssertLessThanOrEqual(heading.height, 30, "\(page.tabTitle): heading is \(heading.height) pt tall, a large title")
            }

            // The bar's height up to a search field it holds below the heading (Bots and More keep one in their bar);
            // without one, the whole bar.
            let navBars = app.navigationBars.allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty && $0.frame.minY >= win.minY && $0.frame.maxY < win.midY }
            for nav in navBars {
                let bar = nav.frame
                let field = nav.searchFields.firstMatch
                var measured = bar.height
                var fieldSays = "none"
                if field.exists, !field.frame.isEmpty, bar.insetBy(dx: -1, dy: -1).contains(field.frame),
                   let heading = uniqueFrames.first, field.frame.minY >= heading.maxY {
                    measured = field.frame.minY - bar.minY
                    fieldSays = "\(field.frame)"
                }
                print("STOCK_BAR \(page.id): bar=\(bar) search=\(fieldSays) measured=\(measured)")
                XCTAssertLessThanOrEqual(measured, 65, "\(page.tabTitle): navigation bar expanded to large title height \(measured) pt (bar \(bar.height) pt, search field \(fieldSays))")
            }
        }
    }

    // MARK: 2. Custom overlays and page footers clear the stock bottom tab bar

    func testCustomOverlaysClearStockTabBar() throws {
        launch(tab: "chats", preferMock: true)
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing")
        pause(1.2)
        guard isNarrowNonDuo(), let tabBar = bottomStockTabBarFrame() else {
            throw XCTSkip("NOT TESTED: bottom stock tab bar required (window \(app.windows.firstMatch.frame))")
        }

        // Chats root scrolled to bottom. Keep non-hittable cells so cells hidden under the tab bar are judged.
        for _ in 0..<4 { app.windows.firstMatch.swipeUp(velocity: .fast) }
        pause(0.8)
        shot("stock-clear-chats")
        var hadFailure = false
        let win = app.windows.firstMatch.frame
        let chatsCollection = app.collectionViews.containing(.any, identifier: "chats.scheduled").firstMatch
        let chatsRoot: XCUIElement = chatsCollection.exists ? chatsCollection : app
        let lastCell = try settledLowest(chatsRoot, leg: "Chats") { node in
            let f = node.frame
            return node.elementType == .cell && f.maxY > win.minY && f.minY < win.maxY
                && f.minX >= win.minX - 1 && f.maxX <= win.maxX + 1
        }
        print("STOCK_CLEAR chats lastCell=\(lastCell.frame) name='\(lastCell.name)' snapshots=\(lastCell.snapshots) tabBar=\(tabBar)")
        if lastCell.frame.maxY > tabBar.minY + 1 { hadFailure = true }
        XCTAssertLessThanOrEqual(lastCell.frame.maxY, tabBar.minY + 1, "Chats last cell overlaps stock tab bar (\(lastCell.frame) vs \(tabBar))")

        // Home scrolled to bottom. Keep non-hittable items so content under the tab bar is judged too.
        let homeTab = try XCTUnwrap(app.appTab("dashboard", title: "Home", timeout: 10), "Home tab missing")
        homeTab.tap()
        pause(1.2)
        for _ in 0..<6 { app.windows.firstMatch.swipeUp(velocity: .fast) }
        pause(0.8)
        shot("stock-clear-home")
        let homeScroll = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.first { $0.exists && $0.isHittable && !$0.frame.isEmpty },
                                       "NOT TESTED: Home: no scroll view in window to check clearance above stock tab bar")
        let lastHome = try settledLowest(homeScroll, leg: "Home") { node in
            let f = node.frame
            return (node.elementType == .button || node.elementType == .staticText)
                && f.minY >= win.minY + 60 && f.minY < win.maxY
                && f.minX >= win.minX - 1 && f.maxX <= win.maxX + 1
        }
        print("STOCK_CLEAR home lastItem=\(lastHome.frame) name='\(lastHome.name)' snapshots=\(lastHome.snapshots) tabBar=\(tabBar)")
        if lastHome.frame.maxY > tabBar.minY + 1 { hadFailure = true }
        XCTAssertLessThanOrEqual(lastHome.frame.maxY, tabBar.minY + 1, "Home bottom content overlaps stock tab bar (\(lastHome.frame) vs \(tabBar))")

        // More -> Board (if available) for Live updates capsule clearance.
        var notTested: [String] = []
        let moreTab = try XCTUnwrap(app.appTab("settings", title: "More", timeout: 10), "More tab missing")
        moreTab.tap()
        pause(1.0)
        if app.goToPage(with: "kanban") {
            let boardRow = any("settings.row.kanban")
            for _ in 0..<10 where !(boardRow.exists && boardRow.isHittable) {
                app.windows.firstMatch.swipeUp(velocity: .slow)
                pause(0.4)
            }
            if boardRow.exists, boardRow.isHittable {
                boardRow.tap()
                pause(1.5)
                shot("stock-clear-board")
                let live = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Live updates on'")).firstMatch
                let liveShown = live.exists || (mockEnv != nil && live.waitForExistence(timeout: 6))
                if liveShown, !live.frame.isEmpty {
                    let bar = try XCTUnwrap(bottomStockTabBarFrame(), "NOT TESTED: bottom stock tab bar missing on Board")
                    print("STOCK_CLEAR board live=\(live.frame) tabBar=\(bar)")
                    if live.frame.maxY > bar.minY + 1 { hadFailure = true }
                    XCTAssertLessThanOrEqual(live.frame.maxY, bar.minY + 1, "Board Live capsule overlaps stock tab bar (\(live.frame) vs \(bar))")
                } else {
                    notTested.append("Board Live updates capsule not shown")
                }
                app.backToSettings()
                pause(0.8)
            } else {
                notTested.append("Board row (settings.row.kanban) not reachable in More")
            }
        } else {
            notTested.append("Could not navigate to Board from More")
        }

        // More -> Settings -> iCloud Sync footer clearance.
        XCTAssertTrue(app.goToPage(with: "icloud"), "Could not open Settings from More")
        let icloudRow = any("settings.row.icloud")
        for _ in 0..<10 where !(icloudRow.exists && icloudRow.isHittable) {
            app.windows.firstMatch.swipeUp(velocity: .slow)
            pause(0.4)
        }
        XCTAssertTrue(icloudRow.exists && icloudRow.isHittable, "iCloud Sync row missing in Settings")
        icloudRow.tap()
        XCTAssertTrue(app.switches["cloud.autoBackup"].firstMatch.waitForExistence(timeout: 10), "iCloud Sync did not open")
        for _ in 0..<6 { app.windows.firstMatch.swipeUp(velocity: .fast) }
        pause(0.8)
        shot("stock-clear-icloud")
        let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Stays on each device'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5), "iCloud Sync footer missing")
        let icloudBar = try XCTUnwrap(bottomStockTabBarFrame(), "NOT TESTED: bottom stock tab bar missing on iCloud Sync")
        print("STOCK_CLEAR icloud footer=\(footer.frame) tabBar=\(icloudBar)")
        if footer.frame.maxY > icloudBar.minY + 1 { hadFailure = true }
        XCTAssertLessThanOrEqual(footer.frame.maxY, icloudBar.minY + 1, "iCloud Sync footer ends under stock tab bar (\(footer.frame) vs \(icloudBar))")

        if !notTested.isEmpty {
            let reason = "NOT TESTED: \(notTested.joined(separator: "; "))"
            if mockEnv != nil {
                XCTFail(reason)
            } else if !hadFailure {
                throw XCTSkip(reason + " (run with mock gateway for live Board overlay)")
            }
        }
    }

    // MARK: 3. New Chat placement and absence of collisions on crowded bars

    func testNewChatPlacementOnCrowdedBars() throws {
        // First pass: default 5 tabs (Chats, Bots, Tasks), at the largest accessibility text size.
        launch(tab: "chats", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], preferMock: true)
        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing")
        pause(1.2)
        let win = app.windows.firstMatch.frame
        let isWide = win.width >= 700
        guard app.sideStrip() == nil, !isOpenDuoWindow() else {
            app.terminate()
            throw XCTSkip("NOT TESTED: non-Duo device required for stock toolbar check")
        }

        func verifyBar(tag: String, expectSingleCompose: Bool) {
            shot("stock-crowded-\(tag)")
            let composes = app.buttons.matching(identifier: "chats.new").allElementsBoundByIndex.filter {
                $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.minY < win.minY + 160
            }
            if expectSingleCompose {
                XCTAssertEqual(composes.count, 1, "\(tag): expected 1 top-bar chats.new, found \(composes.count)")
                if let compose = composes.first {
                    XCTAssertGreaterThanOrEqual(compose.frame.minX, win.minX - 1, "\(tag): chats.new clipped on left")
                    XCTAssertLessThanOrEqual(compose.frame.maxX, win.maxX + 1, "\(tag): chats.new clipped on right")
                    let barButtons = app.buttons.allElementsBoundByIndex.filter { b in
                        b.exists && b.isHittable && !b.frame.isEmpty && b.frame.minY >= win.minY && b.frame.maxY <= win.minY + 160
                    }.sorted { $0.frame.minX < $1.frame.minX }
                    let unique = barButtons.reduce(into: [XCUIElement]()) { acc, b in
                        if !acc.contains(where: { abs($0.frame.minX - b.frame.minX) <= 2 && abs($0.frame.minY - b.frame.minY) <= 2 }) {
                            acc.append(b)
                        }
                    }
                    // Every pair, by their frames: on a wide iPad the top tabs and the bar's buttons are on two rows, so
                    // neighbors by x can be a row apart.
                    for (i, a) in unique.enumerated() {
                        for b in unique[(i + 1)...] {
                            XCTAssertFalse(a.frame.insetBy(dx: 1, dy: 1).intersects(b.frame), "\(tag): top bar controls overlap: '\(a.identifier.isEmpty ? a.label : a.identifier)' \(a.frame) and '\(b.identifier.isEmpty ? b.label : b.identifier)' \(b.frame)")
                        }
                    }
                }
            }
        }

        // Chats: single chats.new, Filter menu present, no chats.newBot or chats.voice.
        XCTAssertFalse(any("chats.newBot").exists, "Chats bar must not show chats.newBot under stock bars")
        XCTAssertFalse(any("chats.voice").exists, "Chats bar must not show standalone chats.voice under stock bars")
        let filter = try XCTUnwrap(app.chatsFilterButton(timeout: 10), "Chats filter button missing")
        verifyBar(tag: "chats", expectSingleCompose: true)
        if !isWide {
            let compose = try XCTUnwrap(
                app.buttons.matching(identifier: "chats.new").allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }),
                "NOT TESTED: chats.new missing on Chats for filter-order check"
            )
            XCTAssertLessThanOrEqual(filter.frame.maxX, compose.frame.minX + 2, "Chats Filter must sit left of New Chat")
        }

        // Bots & Tasks on default 5-tab bar.
        let bots = try XCTUnwrap(app.appTab("bots", title: "Bots", timeout: 10), "NOT TESTED: Bots tab missing on 5-tab bar")
        bots.tap()
        pause(1.0)
        verifyBar(tag: "bots", expectSingleCompose: !isWide)

        let tasks = try XCTUnwrap(app.appTab("cron", title: "Tasks", timeout: 10), "NOT TESTED: Tasks tab missing on 5-tab bar")
        tasks.tap()
        pause(1.0)
        verifyBar(tag: "tasks", expectSingleCompose: !isWide)
        app.terminate()

        // Second pass: Files & Board as root tabs to test crowded bars (4 and 3 buttons), at the same text size.
        launch(tab: "files", extra: ["-tabLayout", "chats,files,kanban,bots,settings", "-tabLayout.homeFirstApplied", "YES",
                                     "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], preferMock: true)
        defer { app.terminate() }
        XCTAssertNotNil(app.appTab("files", title: "Files", timeout: 30), "Files tab missing")
        pause(1.2)
        verifyBar(tag: "files", expectSingleCompose: !isWide)

        let board = try XCTUnwrap(app.appTab("kanban", title: "Board", timeout: 10), "NOT TESTED: Board tab missing in crowded-bar pass")
        board.tap()
        pause(1.2)
        verifyBar(tag: "board", expectSingleCompose: !isWide)
    }

    // MARK: 4. Stock chat header, 5 stock tabs, and tab-bar hide/restore

    func testStockBarsChatHeaderAndTabBarHideRestore() throws {
        launch(tab: "chats")
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing")
        pause(1.2)
        guard isNarrowNonDuo() else {
            throw XCTSkip("NOT TESTED: narrow non-Duo window required (window \(app.windows.firstMatch.frame))")
        }

        shot("stock-chat-1-list")
        let list = app.tabList()
        let ids = list.tabs.map(\.id)
        print("STOCK_TABS source=\(list.source) ids=\(ids)")
        XCTAssertNotEqual(list.source, "own", "custom VoryTabBar must not be active under stock bars")
        XCTAssertEqual(ids, ["bots", "chats", "cron", "dashboard", "settings"], "Expected default 5 stock tabs")
        XCTAssertFalse(any("morph.bar").exists, "morph.bar must be absent")
        XCTAssertFalse(any("chats.voice").exists, "chats.voice must be absent")
        XCTAssertFalse(any("chats.newBot").exists, "chats.newBot must be absent")

        let hadTopTabs = !topFloatingTabs().isEmpty
        let hadBottomBar = bottomStockTabBarFrame() != nil
        let row = try XCTUnwrap(waitForChatRow(timeout: 20), "No demo chat row found")
        row.tap()
        let titlePill = any("chat.titlePill")
        let more = any("chat.more")
        XCTAssertTrue(titlePill.waitForExistence(timeout: 15), "chat.titlePill missing in open chat")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing in open chat")
        pause(1.0)
        shot("stock-chat-2-open")

        let back = try XCTUnwrap(app.appBack(ids: ["BackButton"], timeout: 10), "Stock BackButton missing in open chat")
        XCTAssertFalse(any("chat.back").exists, "Custom chat.back must be absent under stock bars")
        XCTAssertFalse(any("morph.bar").exists, "Custom morph.bar must be absent in open chat")

        if hadTopTabs {
            let overChat = topFloatingTabs()
            XCTAssertTrue(overChat.isEmpty, "Floating top tabs remained visible over open chat: \(overChat.map(\.id))")
        } else if hadBottomBar {
            let hittableTabs = app.tabBars.buttons.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
            XCTAssertTrue(hittableTabs.isEmpty, "Bottom stock tab bar remained visible over open chat: \(hittableTabs.map(\.label))")
        } else {
            XCTFail("NOT TESTED: neither bottom stock tab bar nor floating top tabs were read before opening chat (source=\(list.source))")
        }

        back.tap()
        pause(1.2)
        shot("stock-chat-3-after-back")
        XCTAssertTrue(any("chats.new").waitForExistence(timeout: 10), "Chats list did not return after Back")
        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 10), "Stock tab bar did not restore after Back")
    }

    // MARK: 5. Five stock tab labels and open chat header at AccessibilityXXXL

    func testFiveTabLabelsAndChatHeaderAtLargestText() throws {
        launch(tab: "chats", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing at AccessibilityXXXL")
        pause(1.5)
        guard isNarrowNonDuo() else {
            throw XCTSkip("NOT TESTED: narrow non-Duo window required (window \(app.windows.firstMatch.frame))")
        }

        let win = app.windows.firstMatch.frame
        shot("stock-xxxl-1-chats")
        let list = app.tabList()
        XCTAssertEqual(list.tabs.count, 5, "Expected 5 stock tabs at AccessibilityXXXL, got \(list.tabs.map(\.id))")
        let sortedTabs = list.tabs.sorted { $0.button.frame.minX < $1.button.frame.minX }
        let xxxlFrames = sortedTabs.map { (id: $0.id, frame: $0.button.frame) }
        for tab in xxxlFrames { print("STOCK_XXXL_TAB xxxl \(tab.id) frame=\(tab.frame)") }
        XCTAssertEqual(sortedTabs.map(\.id), ["bots", "chats", "cron", "dashboard", "settings"],
                       "The five stock tabs are out of order at AccessibilityXXXL")
        for item in sortedTabs {
            let f = item.button.frame
            XCTAssertGreaterThanOrEqual(f.minX, win.minX - 1, "Tab \(item.id) clipped on left: \(f)")
            XCTAssertLessThanOrEqual(f.maxX, win.maxX + 1, "Tab \(item.id) clipped on right: \(f)")
        }
        for (a, b) in zip(sortedTabs, sortedTabs.dropFirst()) {
            XCTAssertGreaterThan(b.button.frame.midX, a.button.frame.midX + 1, "Tabs \(a.id) and \(b.id) share a center at AccessibilityXXXL")
        }
        // Apple's stock bar may lay its buttons' hit frames over each other at this size; that is printed, not judged.
        // The labels are judged by the audit for clipped text on the tab buttons.
        let xxxlOverlaps = zip(xxxlFrames, xxxlFrames.dropFirst()).map { max(0, $0.frame.maxX - $1.frame.minX) }
        var clippedTabs: [String] = []
        var otherClipped = 0
        try app.performAccessibilityAudit(for: [.textClipped]) { issue in
            guard let el = issue.element, sortedTabs.contains(where: { $0.button.frame.intersects(el.frame) }) else {
                otherClipped += 1
                return true
            }
            let line = "'\(issue.compactDescription)' id='\(el.identifier)' label='\(el.label)' frame=\(el.frame)"
            print("STOCK_XXXL_TABAUDIT \(line)")
            clippedTabs.append(line)
            return true
        }
        print("STOCK_XXXL_TABAUDIT tab issues=\(clippedTabs.count) elsewhere=\(otherClipped)")
        XCTAssertTrue(clippedTabs.isEmpty, "Clipped text on the stock tab buttons at AccessibilityXXXL: \(clippedTabs)")

        let row = try XCTUnwrap(waitForChatRow(timeout: 20), "No demo chat row at AccessibilityXXXL")
        row.tap()
        let titlePill = any("chat.titlePill")
        let more = any("chat.more")
        XCTAssertTrue(titlePill.waitForExistence(timeout: 15), "chat.titlePill missing at AccessibilityXXXL")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing at AccessibilityXXXL")
        let back = try XCTUnwrap(app.appBack(ids: ["BackButton"], timeout: 10), "BackButton missing at AccessibilityXXXL")
        pause(1.2)
        shot("stock-xxxl-2-chat")

        XCTAssertGreaterThanOrEqual(back.frame.minX, win.minX - 1, "BackButton clipped left at XXXL")
        XCTAssertLessThanOrEqual(more.frame.maxX, win.maxX + 1, "chat.more clipped right at XXXL")
        XCTAssertLessThanOrEqual(back.frame.maxX, titlePill.frame.minX + 2, "BackButton overlaps chat.titlePill at XXXL")
        XCTAssertLessThanOrEqual(titlePill.frame.maxX, more.frame.minX + 2, "chat.titlePill overlaps chat.more at XXXL")

        var flagged: [String] = []
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            guard let el = issue.element else { return true }
            let inTopBar = el.frame.maxY <= win.minY + 140
            if inTopBar {
                flagged.append("'\(issue.compactDescription)' id='\(el.identifier)' label='\(el.label)' frame=\(el.frame)")
            }
            return true
        }
        XCTAssertTrue(flagged.isEmpty, "Accessibility audit flagged stock chat header at XXXL: \(flagged)")

        // The same five buttons at the default text size, for comparison.
        app.terminate()
        launch(tab: "chats")
        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing at the default text size")
        pause(1.5)
        let defaultFrames = app.tabList().tabs.sorted { $0.button.frame.minX < $1.button.frame.minX }
            .map { (id: $0.id, frame: $0.button.frame) }
        for tab in defaultFrames { print("STOCK_XXXL_TAB default \(tab.id) frame=\(tab.frame)") }
        let defaultOverlaps = zip(defaultFrames, defaultFrames.dropFirst()).map { max(0, $0.frame.maxX - $1.frame.minX) }
        let sameFrames = defaultFrames.count == xxxlFrames.count && zip(defaultFrames, xxxlFrames).allSatisfy {
            $0.id == $1.id && abs($0.frame.minX - $1.frame.minX) < 0.5 && abs($0.frame.width - $1.frame.width) < 0.5
        }
        print("STOCK_XXXL_COMPARE xxxl overlaps=\(xxxlOverlaps) default overlaps=\(defaultOverlaps) same frames=\(sameFrames)")
    }

    // MARK: 6. iPad top floating tabs hiding over pushed chat (half screen) and Companion setup (full + half)

    func testTopTabsHideOnPushedChatAndCompanionSetup() throws {
        launch(tab: "chats", preferMock: true)
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing")
        pause(1.5)
        let win = app.windows.firstMatch.frame
        guard UIDevice.current.userInterfaceIdiom == .pad, win.width >= 600 else {
            throw XCTSkip("NOT TESTED: regular-width iPad window required (idiom=\(UIDevice.current.userInterfaceIdiom.rawValue), window \(win))")
        }
        let topBefore = topFloatingTabs()
        guard !topBefore.isEmpty else {
            shot("stock-ipad-toptabs-missing")
            let list = app.tabList()
            XCTFail("Regular-width iPad (\(Int(win.width))x\(Int(win.height))) did not show floating top tabs (source=\(list.source), tabs=\(list.tabs.map(\.id)))")
            return
        }
        shot("stock-ipad-toptabs-1-root")

        // Narrow half-screen iPad (~678 pt wide, regular horizontal size class, !wideLayout): pushed chat must hide top tabs.
        if win.width < 700 {
            let row = try XCTUnwrap(waitForChatRow(timeout: 20), "No chat row on half-screen iPad")
            row.tap()
            XCTAssertTrue(any("chat.titlePill").waitForExistence(timeout: 15), "Chat did not open on half-screen iPad")
            pause(1.2)
            shot("stock-ipad-toptabs-2-half-chat")
            let overChat = topFloatingTabs()
            print("STOCK_IPAD_TOPTABS half-chat visible=\(overChat.map(\.id))")
            XCTAssertTrue(overChat.isEmpty, "Floating top tabs remained visible over pushed chat on half-screen iPad: \(overChat.map(\.id))")
            let back = try XCTUnwrap(app.appBack(ids: ["BackButton"], timeout: 10), "BackButton missing on half-screen iPad chat")
            back.tap()
            pause(1.2)
            shot("stock-ipad-toptabs-3-half-after-back")
            XCTAssertFalse(topFloatingTabs().isEmpty, "Floating top tabs did not return after chat Back")
        }

        // Full-screen and half-screen iPad: PushSetupView carries hidesStockTabBar(alsoWide: true).
        let moreTab = try XCTUnwrap(app.appTab("settings", title: "More", timeout: 10), "More tab missing on iPad")
        moreTab.tap()
        pause(1.0)
        XCTAssertTrue(app.goToPage(with: "companion"), "Could not open Settings from More")
        let companionRow = any("settings.row.companion")
        for _ in 0..<10 where !(companionRow.exists && companionRow.isHittable) {
            app.windows.firstMatch.swipeUp(velocity: .slow)
            pause(0.4)
        }
        guard companionRow.exists, companionRow.isHittable else {
            throw XCTSkip("NOT TESTED: Companion row not reachable on Settings")
        }
        companionRow.tap()
        pause(1.2)
        shot("stock-ipad-toptabs-4-companion")

        let configure = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure' OR label BEGINSWITH 'Set up'")).firstMatch
        guard configure.waitForExistence(timeout: 8), configure.isHittable else {
            throw XCTSkip("NOT TESTED: Companion setup trigger not offered (run with mock gateway for PushSetupView)")
        }
        configure.tap()
        pause(1.5)
        shot("stock-ipad-toptabs-5-pushsetup")

        let overSetup = topFloatingTabs()
        print("STOCK_IPAD_TOPTABS pushsetup visible=\(overSetup.map(\.id))")
        XCTAssertTrue(overSetup.isEmpty, "Floating top tabs remained visible over PushSetupView: \(overSetup.map(\.id))")

        if any("setup.exit").exists {
            any("setup.exit").tap()
        } else if any("setup.cancel").exists {
            any("setup.cancel").tap()
        } else if let back = app.appBack(timeout: 5) {
            back.tap()
        }
        pause(1.2)
        shot("stock-ipad-toptabs-6-after-pushsetup")
        XCTAssertFalse(topFloatingTabs().isEmpty, "Floating top tabs did not return after leaving PushSetupView")
    }

    // MARK: 7. Wide iPad: floating top tabs (no left sidebar), single New Chat, wide chat.header

    func testWideIPadNoDuplicateNewChatAndTopTabs() throws {
        launch(tab: "chats")
        defer { app.terminate() }

        XCTAssertNotNil(app.appTab("chats", title: "Chats", timeout: 30), "Chats tab missing on wide iPad")
        pause(1.5)
        let win = app.windows.firstMatch.frame
        guard win.width >= 700, !isOpenDuoWindow() else {
            throw XCTSkip("NOT TESTED: wide iPad window required (window \(win))")
        }

        shot("stock-wide-ipad-1-placeholder")
        let topTabs = topFloatingTabs()
        XCTAssertGreaterThanOrEqual(topTabs.count, 4, "Expected floating top tabs on wide iPad, found \(topTabs.map(\.id))")
        // Independently verify no left tab sidebar exists below the top bar (do not filter tabList(), which only reads top tabs).
        let tabTitleSet = Set(["Bots", "Chats", "Tasks", "Home", "More", "Settings"])
        let leftSidebarTabs = (app.buttons.allElementsBoundByIndex + app.cells.allElementsBoundByIndex).filter { el in
            guard el.exists, !el.frame.isEmpty,
                  !el.identifier.hasPrefix("keys."), !el.identifier.hasPrefix("chat."), !el.identifier.hasPrefix("chats."),
                  el.frame.minY > win.minY + 120, el.frame.maxX <= win.minX + 320 else { return false }
            let trimmed = el.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return tabTitleSet.contains(trimmed)
                || tabTitleSet.contains(where: { trimmed.hasPrefix("\($0),") })
        }
        let leftSidebarIDs = Set(leftSidebarTabs.compactMap { TabTitles.id(forLabel: $0.label) })
        XCTAssertLessThan(leftSidebarIDs.count, 2, "Left tab sidebar column appeared on wide iPad: \(leftSidebarIDs.sorted())")
        let scheduled = any("chats.scheduled")
        if scheduled.waitForExistence(timeout: 5), !scheduled.frame.isEmpty {
            XCTAssertLessThan(scheduled.frame.minX, win.minX + 80, "Chats list was pushed right (minX=\(scheduled.frame.minX)) as if a left tab sidebar appeared")
        }

        let composes = app.buttons.matching(identifier: "chats.new").allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        XCTAssertEqual(composes.count, 1, "Expected exactly 1 chats.new on wide iPad with no chat open, found \(composes.count)")
        XCTAssertFalse(any("chats.newBot").exists, "chats.newBot must be absent on wide iPad Chats")
        XCTAssertNotNil(app.chatsFilterButton(timeout: 5), "Chats filter menu missing on wide iPad")

        let row = try XCTUnwrap(waitForChatRow(timeout: 20), "No demo chat row on wide iPad")
        row.tap()
        let wideHeader = any("chat.header")
        XCTAssertTrue(wideHeader.waitForExistence(timeout: 15), "Wide iPad open chat missing chat.header")
        pause(1.0)
        shot("stock-wide-ipad-2-chat-open")
        XCTAssertTrue(row.exists && row.isHittable, "Chat list did not remain visible beside open chat on wide iPad")
    }

    // MARK: 8. Normal iPhone: chat on Home -> link opens chat in Chats -> Back -> Home tab -> Back

    private func assertFiveBottomTabsVisibleAndHittable(stop: String) {
        let win = app.windows.firstMatch.frame
        let expected = ["bots", "chats", "cron", "dashboard", "settings"]
        let deadline = Date().addingTimeInterval(10)
        var visibleIDs: [String] = []
        while Date() < deadline {
            let tabs = app.tabList().tabs.filter {
                $0.button.exists && $0.button.isHittable && !$0.button.frame.isEmpty && $0.button.frame.intersects(win)
            }
            visibleIDs = tabs.map(\.id)
            if expected.allSatisfy({ visibleIDs.contains($0) }) && visibleIDs.count == 5 {
                break
            }
            pause(0.25)
        }
        XCTAssertNotNil(bottomStockTabBarFrame(), "\(stop): bottom stock tab bar is not on screen")
        XCTAssertEqual(visibleIDs.count, 5, "\(stop): expected 5 hittable tabs, saw \(visibleIDs)")
        for id in expected {
            XCTAssertTrue(visibleIDs.contains(id), "\(stop): tab '\(id)' missing or not hittable (saw \(visibleIDs))")
        }
    }

    private func assertNoTabsVisible(stop: String) {
        let win = app.windows.firstMatch.frame
        let hittable = app.tabList().tabs.filter {
            $0.button.exists && $0.button.isHittable && !$0.button.frame.isEmpty && $0.button.frame.intersects(win)
        }
        XCTAssertTrue(hittable.isEmpty, "\(stop): tabs remained visible and hittable: \(hittable.map(\.id))")
        let bar = app.tabBars.firstMatch
        if bar.exists, !bar.frame.isEmpty, bar.frame.intersects(win) {
            XCTAssertFalse(bar.isHittable, "\(stop): bottom tab bar remained hittable at \(bar.frame)")
        }
    }

    func testCrossTabOpenChatBackRestoresFiveTabs() throws {
        launch(tab: "dashboard", extra: ["-tabLayout", "", "-tabLayout.homeFirstApplied", "YES"])
        defer { app.terminate() }

        guard any("home.heading").waitForExistence(timeout: 30) else {
            XCTFail("NOT TESTED: Home did not come up within 30 s")
            return
        }
        pause(1.2)
        guard isNarrowNonDuo(), bottomStockTabBarFrame() != nil else {
            throw XCTSkip("NOT TESTED: normal iPhone with bottom stock tab bar required (window \(app.windows.firstMatch.frame))")
        }
        assertFiveBottomTabsVisibleAndHittable(stop: "home-root")
        shot("stock-crosstab-1-home-root")

        // Open a chat on Home from "Pick up where you left off".
        let soilPredicate = NSPredicate(format: "label CONTAINS[c] 'Soil for the raised beds'")
        let windowEl = app.windows.firstMatch
        var homeRow = app.buttons.matching(soilPredicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        for _ in 0..<6 where homeRow == nil {
            windowEl.swipeUp(velocity: .slow)
            pause(0.4)
            homeRow = app.buttons.matching(soilPredicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        }
        guard let rowToTap = homeRow else {
            XCTFail("NOT TESTED: 'Soil for the raised beds' row did not appear on Home")
            return
        }
        rowToTap.tap()

        let soilPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Soil for the raised beds'"))
            .firstMatch
        guard soilPill.waitForExistence(timeout: 15), any("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: Home chat did not open")
            return
        }
        pause(1.0)
        assertNoTabsVisible(stop: "home-chat")
        shot("stock-crosstab-2-home-chat")

        // A deep link opens a different chat in Chats while Home's chat stays open.
        app.open(URL(string: "vory://chat/20261014_081500_sprout?profile=default")!)
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        guard packingPill.waitForExistence(timeout: 20), any("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: deep link did not open Packing list in Chats")
            return
        }
        pause(1.0)
        assertNoTabsVisible(stop: "chats-linked-chat")
        shot("stock-crosstab-3-chats-linked-chat")

        // Back from Chats' chat: five tabs must be in sight and hittable.
        let chatsBack = try XCTUnwrap(app.appBack(ids: ["BackButton"], timeout: 10), "BackButton missing on linked Chats conversation")
        chatsBack.tap()
        pause(1.2)
        assertFiveBottomTabsVisibleAndHittable(stop: "chats-after-back")
        shot("stock-crosstab-4-chats-after-back")

        // Tap the Home tab: Home's chat must still be open with no tabs in sight.
        let homeTab = try XCTUnwrap(app.appTab("dashboard", title: "Home", timeout: 10), "Home tab missing after Chats Back")
        homeTab.tap()
        XCTAssertTrue(soilPill.waitForExistence(timeout: 15), "Home's open chat did not stay open after switching to Home tab")
        XCTAssertTrue(any("chat.dock").waitForExistence(timeout: 10), "Home's open chat composer missing after switching to Home tab")
        pause(1.0)
        assertNoTabsVisible(stop: "home-chat-returned")
        shot("stock-crosstab-5-home-chat-returned")

        // Back from Home's chat: five tabs in sight and hittable again.
        let homeBack = try XCTUnwrap(app.appBack(ids: ["BackButton"], timeout: 10), "BackButton missing on Home's still-open chat")
        homeBack.tap()
        XCTAssertTrue(any("home.heading").waitForExistence(timeout: 15), "Back from Home's chat did not return to Home")
        pause(1.2)
        assertFiveBottomTabsVisibleAndHittable(stop: "home-after-back")
        shot("stock-crosstab-6-home-after-back")
    }

    // MARK: 9. Open Duo upright: Board Live label and Settings-type page last row clear Apple's tab bar

    /// The pose gate, read before anything is asserted about the tabs: NOT TESTED off the open Duo upright.
    private func requireOpenDuoUpright() throws {
        let win = app.windows.firstMatch.frame
        guard isOpenDuoWindow(), win.width >= 600, win.width < 700, win.height > win.width else {
            throw XCTSkip("NOT TESTED: open Duo upright window required (window \(win))")
        }
    }

    private func requireOpenDuoUprightTabBar() throws -> CGRect {
        let win = app.windows.firstMatch.frame
        return try XCTUnwrap(bottomStockTabBarFrame(), "Open Duo upright: Apple's bottom tab bar is not on screen with a hittable tab (window \(win))")
    }

    private func scrollToHittableRow(id: String, tag: String, maxSwipes: Int = 8) -> XCUIElement? {
        let row = any(id)
        if row.waitForExistence(timeout: 5), row.isHittable { return row }
        for step in 1...maxSwipes {
            if row.exists, row.isHittable { return row }
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "\(tag)-\(step)")
        }
        return (row.exists && row.isHittable) ? row : nil
    }

    func testOpenDuoUprightBoardLiveLabelClearsTabBar() throws {
        launch(tab: "settings", preferMock: true)
        defer { app.terminate() }

        try requireOpenDuoUpright()
        XCTAssertNotNil(app.appTab("settings", title: "More", timeout: 30), "More tab missing on open Duo upright")
        pause(1.2)
        let rootTabBar = try requireOpenDuoUprightTabBar()

        guard let boardRow = scrollToHittableRow(id: "settings.row.kanban", tag: "duo-upright-board-row") else {
            if mockEnv != nil {
                XCTFail("Open Duo upright: Board row (settings.row.kanban) missing in More with mock gateway")
                return
            }
            throw XCTSkip("NOT TESTED: Board row (settings.row.kanban) requires a live or mock gateway with Board enabled")
        }
        boardRow.tap()
        pause(1.5)
        shot("duo-upright-board-live")

        let tabBar = try XCTUnwrap(bottomStockTabBarFrame(), "Open Duo upright: Apple's bottom tab bar missing on Board (root was \(rootTabBar))")
        let live = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Live updates on'")).firstMatch
        let liveShown = live.exists || live.waitForExistence(timeout: 8)
        guard liveShown, !live.frame.isEmpty else {
            if mockEnv != nil {
                XCTFail("Open Duo upright: Board Live label ('Live updates on') did not appear with mock gateway")
                return
            }
            throw XCTSkip("NOT TESTED: Board Live label ('Live updates on') requires a live or mock gateway connection")
        }
        print("DUO_UPRIGHT_CLEAR board live=\(live.frame) hittable=\(live.isHittable) tabBar=\(tabBar)")
        XCTAssertLessThanOrEqual(
            live.frame.maxY, tabBar.minY + 1,
            "Open Duo upright: Board Live label overlaps Apple's tab bar (live \(live.frame) vs tabBar \(tabBar))"
        )
    }

    func testOpenDuoUprightSettingsLastRowClearsTabBar() throws {
        launch(tab: "settings")
        defer { app.terminate() }

        try requireOpenDuoUpright()
        XCTAssertNotNil(app.appTab("settings", title: "More", timeout: 30), "More tab missing on open Duo upright")
        pause(1.2)
        let rootTabBar = try requireOpenDuoUprightTabBar()

        let settingsRow = try XCTUnwrap(
            scrollToHittableRow(id: "more.row.settings", tag: "duo-upright-settings-row"),
            "Open Duo upright: Settings row (more.row.settings) missing in More"
        )
        settingsRow.tap()
        pause(0.8)

        let icloudRow = try XCTUnwrap(
            scrollToHittableRow(id: "settings.row.icloud", tag: "duo-upright-icloud-row"),
            "Open Duo upright: iCloud Sync row (settings.row.icloud) missing in Settings"
        )
        icloudRow.tap()
        XCTAssertTrue(app.switches["cloud.autoBackup"].firstMatch.waitForExistence(timeout: 10), "Open Duo upright: iCloud Sync did not open")

        // Scroll to the end of the Settings-type list using window drags (never app.swipeUp on open Duo).
        var stalledCount = 0
        for step in 1...8 {
            let drag = DuoTestHelpers.swipeWindow(app, up: true, tag: "duo-upright-icloud-end-\(step)")
            if !drag.moved {
                stalledCount += 1
                if step >= 3, stalledCount >= 2 { break }
            } else {
                stalledCount = 0
            }
        }
        pause(0.6)
        shot("duo-upright-settings-last-row")

        let tabBar = try XCTUnwrap(bottomStockTabBarFrame(), "Open Duo upright: Apple's bottom tab bar missing on iCloud Sync (root was \(rootTabBar))")

        // Read the last row and trailing footer without filtering by isHittable so anything sitting under Apple's tab bar fails.
        let lastRowText = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Their addresses, session tokens'")).firstMatch
        XCTAssertTrue(lastRowText.waitForExistence(timeout: 5), "Open Duo upright: last row ('Gateways' detail) missing on iCloud Sync")
        XCTAssertFalse(lastRowText.frame.isEmpty, "Open Duo upright: last row frame is empty")
        let lastRowCell = app.collectionViews.cells.containing(NSPredicate(format: "label CONTAINS 'Their addresses, session tokens'")).firstMatch
        let lastRowFrame = (lastRowCell.exists && !lastRowCell.frame.isEmpty) ? lastRowCell.frame : lastRowText.frame

        let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Stays on each device'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5), "Open Duo upright: trailing footer missing on iCloud Sync")
        XCTAssertFalse(footer.frame.isEmpty, "Open Duo upright: trailing footer frame is empty")

        print("DUO_UPRIGHT_CLEAR settings lastRow=\(lastRowFrame) textHittable=\(lastRowText.isHittable) footer=\(footer.frame) footerHittable=\(footer.isHittable) tabBar=\(tabBar)")
        XCTAssertLessThanOrEqual(
            lastRowFrame.maxY, tabBar.minY + 1,
            "Open Duo upright: Settings-type page last row sits under Apple's tab bar (lastRow \(lastRowFrame) vs tabBar \(tabBar))"
        )
        XCTAssertLessThanOrEqual(
            footer.frame.maxY, tabBar.minY + 1,
            "Open Duo upright: Settings-type page trailing footer sits under Apple's tab bar (footer \(footer.frame) vs tabBar \(tabBar))"
        )
    }
}
