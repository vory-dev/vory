import XCTest

/// UI tests for the iPhone Duo's five-tab bar (Bots, Chats, Tasks, Home, More):
/// 1. Walks all five tabs on the closed Duo, checks that Tasks' `cron.add` button is visible and tappable
///    with no strip overflow, and opens every page of More once (including Gateways and Status, Settings,
///    and every Work, Abilities, and System row).
/// 2. Launches a Duo fresh, updated with the old four-tab default, updated with reordered old four, and
///    updated with custom picks, verifying the tabs in exact order on first launch.
@MainActor
final class DuoFiveTabsUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func any(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func launchDemo(extra: [String] = []) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        let look = env["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-vory-strip-finder",
        ] + extra
        app.launch()
    }

    private func requireClosedDuoStrip() throws -> SideStrip {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: demo chat row did not load")
        }
        pause(0.8)
        let win = app.windows.firstMatch.frame
        guard win.height > win.width, let strip = app.sideStrip() else {
            throw XCTSkip("NOT TESTED: requires closed iPhone Duo side strip (window \(Int(win.width))x\(Int(win.height)))")
        }
        print("DUO5TABS POSE closed window \(Int(win.width))x\(Int(win.height)) edge=\(strip.edge) tabs=\(strip.labels.joined(separator: ","))")
        return strip
    }

    private func readStripRaw() -> String {
        let el = any("debug.stripitems")
        guard el.exists, let raw = el.value as? String else { return "" }
        return raw
    }

    private func assertNoStripOverflow(stage: String) {
        let raw = readStripRaw()
        XCTAssertFalse(raw.contains("BottomOverflowBarButtonItem"), "\(stage): unexpected system strip overflow in \(raw)")
        XCTAssertTrue(any("chats.search").waitForExistence(timeout: 5), "\(stage): strip Search missing")
        XCTAssertTrue(any("chats.profile").exists, "\(stage): strip Bot picker missing")
        XCTAssertTrue(any("chats.new").exists, "\(stage): strip Compose missing")
    }

    private func dragMoreList(by dy: CGFloat) {
        let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        from.press(forDuration: 0.08, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(0.35)
    }

    private func scrollMoreToTop() {
        let top = any("more.row.gateways")
        for _ in 0..<12 where !(top.exists && top.isHittable) {
            dragMoreList(by: 240)
        }
    }

    private func openMoreRow(_ id: String) -> Bool {
        scrollMoreToTop()
        let row = any(id)
        let win = app.windows.firstMatch.frame
        let top = win.minY + 120
        let bottom = win.maxY - 90
        let mid = (top + bottom) / 2
        var last = CGFloat.nan
        for _ in 0..<24 {
            guard row.exists else {
                dragMoreList(by: -240)
                continue
            }
            let f = row.frame
            if f.minY >= top, f.maxY <= bottom || abs(f.midY - last) < 1, row.isHittable { break }
            last = f.midY
            dragMoreList(by: max(-240, min(240, mid - f.midY)))
        }
        guard row.exists && row.isHittable else { return false }
        row.tap()
        pause(1.0)
        return true
    }

    private func popBackToMore(stage: String, rowID: String) {
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10) && back.isHittable, "\(stage): BackButton missing on pushed page")
        back.tap()
        let deadline = Date().addingTimeInterval(10)
        var returned = false
        while Date() < deadline {
            if any(rowID).exists || any("more.row.gateways").exists {
                returned = true
                break
            }
            pause(0.3)
        }
        if !returned {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "duo5tabs-pop-\(stage)", app: app)
        }
        XCTAssertTrue(returned, "\(stage): Back did not return to More (neither '\(rowID)' nor 'more.row.gateways' appeared)")
        pause(0.5)
    }

    /// Walks Bots, Chats, Tasks (checking and tapping `cron.add`), Home, and More on the closed Duo,
    /// then opens every page of More once.
    func testClosedDuoWalkFiveTabsAndEveryPageOfMore() throws {
        launchDemo(extra: ["-tabLayout", "", "-tabLayout.duo", ""])
        defer { app.terminate() }

        let strip = try requireClosedDuoStrip()
        XCTAssertEqual(strip.labels, ["Bots", "Chats", "Tasks", "Home", "More"],
                       "Closed Duo default tabs must be Bots, Chats, Tasks, Home, More; got \(strip.labels)")
        assertNoStripOverflow(stage: "initial-chats")

        // 1. Bots
        let botsTab = try XCTUnwrap(app.appTab("bots", title: "Bots", timeout: 5), "Bots tab missing")
        botsTab.tap()
        let botCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.card.'")).firstMatch
        XCTAssertTrue(botCard.waitForExistence(timeout: 10), "Bots page did not open")
        assertNoStripOverflow(stage: "tab-bots")

        // 2. Chats
        let chatsTab = try XCTUnwrap(app.appTab("chats", title: "Chats", timeout: 5), "Chats tab missing")
        chatsTab.tap()
        XCTAssertTrue(any("chats.view").waitForExistence(timeout: 10), "Chats page did not open")
        assertNoStripOverflow(stage: "tab-chats")

        // 3. Tasks: strip keeps 3 items (no overflow), and cron.add is visible and tappable in the page bar.
        let tasksTab = try XCTUnwrap(app.appTab("cron", title: "Tasks", timeout: 5), "Tasks tab missing")
        tasksTab.tap()
        let cronAdd = any("cron.add")
        XCTAssertTrue(cronAdd.waitForExistence(timeout: 15), "Tasks tab missing cron.add on closed Duo")
        XCTAssertTrue(cronAdd.isHittable, "Tasks cron.add must be hittable on closed Duo")
        if strip.edge == "trailing" {
            XCTAssertLessThanOrEqual(cronAdd.frame.maxX, strip.frame.minX + 2, "Tasks cron.add must sit in the page's horizontal bar, clear of the trailing strip")
        } else {
            XCTAssertGreaterThanOrEqual(cronAdd.frame.minX, strip.frame.maxX - 2, "Tasks cron.add must sit in the page's horizontal bar, clear of the leading strip")
        }
        assertNoStripOverflow(stage: "tab-tasks")

        cronAdd.tap()
        let nameField = any("cron.new.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10), "Tapping cron.add did not open New Task sheet")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5) && cancel.isHittable, "New Task sheet Cancel button missing")
        cancel.tap()
        XCTAssertTrue(nameField.waitForNonExistence(timeout: 10), "New Task sheet did not dismiss")

        // 4. Home
        let homeTab = try XCTUnwrap(app.appTab("dashboard", title: "Home", timeout: 5), "Home tab missing")
        homeTab.tap()
        XCTAssertTrue(any("home.heading").waitForExistence(timeout: 10), "Home page did not open")
        assertNoStripOverflow(stage: "tab-home")

        // 5. More
        let moreTab = try XCTUnwrap(app.appTab("settings", title: "More", timeout: 5), "More tab missing")
        moreTab.tap()
        XCTAssertTrue(any("more.row.gateways").waitForExistence(timeout: 10), "More page gateway card missing")
        XCTAssertTrue(any("more.row.settings").waitForExistence(timeout: 10), "More page Settings row missing")
        assertNoStripOverflow(stage: "tab-more")

        // Open every page of More once: Gateway card, Settings, then every More section row.
        let pages: [(id: String, optional: Bool)] = [
            ("more.row.gateways", false),
            ("more.row.settings", false),
            ("settings.row.projects", false),
            ("settings.row.cron", false),
            ("settings.row.kanban", true),
            ("settings.row.sessions", false),
            ("settings.row.files", false),
            ("settings.row.plugins", false),
            ("settings.row.tools", false),
            ("settings.row.skills", false),
            ("settings.row.mcp", false),
            ("settings.row.channels", false),
            ("settings.row.system", false),
        ]

        var opened: [String] = []
        for entry in pages {
            guard openMoreRow(entry.id) else {
                if entry.optional {
                    print("DUO5TABS optional row absent: \(entry.id)")
                    continue
                }
                XCTFail("More row '\(entry.id)' could not be opened")
                continue
            }
            if entry.id == "more.row.settings" {
                XCTAssertTrue(any("settings.row.gateways").waitForExistence(timeout: 10), "Settings page missing gateway card")
                XCTAssertTrue(any("settings.row.approvals").waitForExistence(timeout: 5) || any("settings.row.model").exists,
                              "Settings page missing Hermes setup rows")
            }
            opened.append(entry.id)
            popBackToMore(stage: entry.id, rowID: entry.id)
        }
        print("DUO5TABS opened \(opened.count) More pages: \(opened.joined(separator: ", "))")
        XCTAssertGreaterThanOrEqual(opened.count, 12, "Expected at least 12 More pages opened, got \(opened.count)")
    }

    /// Launches a Duo fresh, updated with the old four-tab default, updated with reordered old four,
    /// and updated with custom picks, verifying the resolved tabs in exact order on first launch.
    func testDuoFreshAndUpdatedTabLayouts() throws {
        // 1. Fresh Duo (first launch ever: vory.duo.detected unset, tabLayout unset, tabLayout.duo unset).
        launchDemo(extra: [
            "-vory.duo.detected", "NO",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "NO",
        ])
        let freshStrip = try requireClosedDuoStrip()
        XCTAssertEqual(freshStrip.labels, ["Bots", "Chats", "Tasks", "Home", "More"],
                       "Fresh Duo must start with five tabs on first launch; got \(freshStrip.labels)")
        app.terminate()

        // 2. Updated Duo holding the exact old four-tab default in its old order -> gets the new five.
        launchDemo(extra: [
            "-tabLayout", "dashboard,chats,bots,settings",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
        ])
        let oldDefaultStrip = try requireClosedDuoStrip()
        XCTAssertEqual(oldDefaultStrip.labels, ["Bots", "Chats", "Tasks", "Home", "More"],
                       "Updated Duo with old default must get the new five; got \(oldDefaultStrip.labels)")
        app.terminate()

        // 3. Updated Duo with the same four in another order -> keeps the person's order with More in Settings' place.
        launchDemo(extra: [
            "-tabLayout", "chats,dashboard,bots,settings",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
        ])
        let reorderedStrip = try requireClosedDuoStrip()
        XCTAssertEqual(reorderedStrip.labels, ["Chats", "Home", "Bots", "More"],
                       "Updated Duo with reordered four must keep user order; got \(reorderedStrip.labels)")
        app.terminate()

        // 4. Updated Duo with custom picks -> keeps the person's picks with More in Settings' place.
        launchDemo(extra: [
            "-tabLayout", "chats,projects,settings,bots",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
        ])
        let customStrip = try requireClosedDuoStrip()
        XCTAssertEqual(customStrip.labels, ["Chats", "Projects", "More", "Bots"],
                       "Updated Duo with custom picks must keep user picks and order; got \(customStrip.labels)")
        app.terminate()
    }
}
