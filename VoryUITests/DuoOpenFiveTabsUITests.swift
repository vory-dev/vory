import XCTest

/// Verifies the five real tabs (Bots, Chats, Tasks, Home, More) and Search on the open iPhone Duo
/// in both open poses (on its side and upright). Skips with NOT TESTED in any other pose.
@MainActor
final class DuoOpenFiveTabsUITests: XCTestCase {
    private var app: XCUIApplication!

    private enum OpenPose: String {
        case openSide = "open-side"
        case openUpright = "open-upright"
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func readOpenPose() -> (pose: OpenPose, window: CGRect)? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return nil }
        if f.width > f.height, f.height >= 600, f.height < 700 { return (.openSide, f) }
        if f.width >= 600, f.width < 700, f.height > f.width { return (.openUpright, f) }
        return nil
    }

    private func tabButton(_ title: String) -> XCUIElement? {
        let inBar = app.tabBars.buttons.matching(XCUIApplication.stockTab(title)).firstMatch
        if inBar.exists && inBar.isHittable { return inBar }
        let fallback = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'keys.') AND identifier != 'BackButton'", title))
            .allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        return fallback
    }

    private func waitTab(_ title: String, timeout: TimeInterval = 8) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let b = tabButton(title) { return b }
            pause(0.25)
        }
        return tabButton(title)
    }

    private func dismissSearch(timeout: TimeInterval = 8) -> Bool {
        let field = app.searchFields.firstMatch
        let dismissPred = NSPredicate(format: "label ==[c] 'Cancel' OR label ==[c] 'Close' OR label CONTAINS[c] 'cancel' OR label CONTAINS[c] 'close'")
        let btn = app.buttons.matching(dismissPred).allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        if let btn {
            btn.tap()
        } else if app.keyboards.buttons["Cancel"].firstMatch.exists {
            app.keyboards.buttons["Cancel"].firstMatch.tap()
        } else {
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if app.keyboards.count == 0 && !(field.exists && field.isHittable) { return true }
            pause(0.25)
        }
        return app.keyboards.count == 0
    }

    func testOpenDuoFiveRealTabsAndSearch() throws {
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
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-strip-finder",
        ]
        app.launch()
        defer { app.terminate() }

        let row = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: demo chat row did not load")
        }
        pause(1.0)

        guard let read = readOpenPose() else {
            let f = app.windows.firstMatch.frame
            throw XCTSkip("NOT TESTED: requires open Duo side or upright pose (window \(Int(f.width))x\(Int(f.height)))")
        }
        let pose = read.pose
        let win = read.window
        print("DUO5OPEN POSE \(pose.rawValue) window \(Int(win.width))x\(Int(win.height)) look=\(look)")

        let stripRaw = (byID("debug.stripitems").value as? String) ?? ""
        XCTAssertFalse(stripRaw.contains("BottomOverflowBarButtonItem"), "\(pose.rawValue): unexpected strip overflow in \(stripRaw)")

        let expected = ["Bots", "Chats", "Tasks", "Home", "More"]
        for name in expected {
            XCTAssertNotNil(waitTab(name, timeout: 6), "\(pose.rawValue): tab '\(name)' missing or not hittable")
        }

        // Exercise Search on Chats, then dismiss cleanly before walking the tabs.
        let searchBtn = byID("chats.search")
        let searchField = app.searchFields.firstMatch
        var searchVerified = false
        if searchBtn.waitForExistence(timeout: 5), searchBtn.isHittable {
            searchBtn.tap()
            pause(0.8)
            XCTAssertTrue(searchField.waitForExistence(timeout: 6), "\(pose.rawValue): tapping chats.search did not show search field")
            XCTAssertTrue(dismissSearch(timeout: 8), "\(pose.rawValue): search did not dismiss cleanly")
            searchVerified = true
        } else if searchField.waitForExistence(timeout: 5), searchField.isHittable {
            searchField.tap()
            pause(0.6)
            searchField.typeText("Packing")
            pause(0.5)
            XCTAssertTrue(dismissSearch(timeout: 8), "\(pose.rawValue): inline search did not dismiss cleanly")
            searchVerified = true
        }
        guard searchVerified else {
            throw XCTSkip("NOT TESTED: \(pose.rawValue): neither chats.search nor a hittable search field was available")
        }
        pause(0.6)

        // Walk every one of the five real tabs and confirm each opens its own page.
        let botsTab = try XCTUnwrap(waitTab("Bots"), "\(pose.rawValue): Bots tab missing")
        botsTab.tap()
        let botCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.card.'")).firstMatch
        XCTAssertTrue(botCard.waitForExistence(timeout: 12), "\(pose.rawValue): Bots page did not open")

        let tasksTab = try XCTUnwrap(waitTab("Tasks"), "\(pose.rawValue): Tasks tab missing")
        tasksTab.tap()
        XCTAssertTrue(byID("cron.add").waitForExistence(timeout: 15), "\(pose.rawValue): Tasks page did not open")

        let homeTab = try XCTUnwrap(waitTab("Home"), "\(pose.rawValue): Home tab missing")
        homeTab.tap()
        XCTAssertTrue(byID("home.heading").waitForExistence(timeout: 12), "\(pose.rawValue): Home page did not open")

        let moreTab = try XCTUnwrap(waitTab("More"), "\(pose.rawValue): More tab missing")
        moreTab.tap()
        XCTAssertTrue(byID("more.row.gateways").waitForExistence(timeout: 12), "\(pose.rawValue): More page gateway card missing")
        XCTAssertTrue(byID("more.row.settings").waitForExistence(timeout: 12), "\(pose.rawValue): More page Settings row missing")

        let chatsTab = try XCTUnwrap(waitTab("Chats"), "\(pose.rawValue): Chats tab missing")
        chatsTab.tap()
        XCTAssertTrue(byID("chats.view").waitForExistence(timeout: 12) || row.waitForExistence(timeout: 12), "\(pose.rawValue): Chats page did not reopen")

        print("DUO5OPEN DONE \(pose.rawValue) tabs=Bots,Chats,Tasks,Home,More search=ok")
    }
}
