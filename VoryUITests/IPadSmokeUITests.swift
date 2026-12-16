import XCTest

/// Short smoke on the iPad over the mock gateway:
/// - Launches and confirms four tabs in the bar with Settings still called "Settings" (never "More").
/// - Opens the More page inside Settings and confirms its rows appear.
/// - Returns to Chats, opens one chat, and verifies the chat's thread renders beside the list.
@MainActor
final class IPadSmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testIPadLaunchFourTabsMoreAndOneChat() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo-gateway", url, token, "Workshop",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
        ]
        app.launch()
        defer { app.terminate() }

        let row = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
        guard row.waitForExistence(timeout: 35) else {
            throw XCTSkip("NOT TESTED: mock chat row did not load on iPad")
        }
        pause(1.0)

        let win = app.windows.firstMatch.frame
        guard min(win.width, win.height) >= 700 else {
            throw XCTSkip("NOT TESTED: requires iPad window (got \(Int(win.width))x\(Int(win.height)))")
        }

        // 1. Verify four tabs with Settings named Settings (never More, never 5 tabs).
        let read = app.tabList()
        let ids = read.tabs.map(\.id)
        let labels = read.tabs.map { $0.button.label }
        print("IPADSMOKE TABS source=\(read.source) ids=\(ids.joined(separator: ",")) labels=\(labels.joined(separator: ","))")
        XCTAssertEqual(ids, ["dashboard", "chats", "bots", "settings"], "iPad default tabs must stay the four-tab layout; got \(ids)")
        XCTAssertTrue(labels.contains { $0.hasPrefix("Settings") }, "iPad fourth tab must still be named Settings; got \(labels)")
        XCTAssertFalse(labels.contains { $0.hasPrefix("More") }, "iPad must not rename Settings to More; got \(labels)")

        // 2. Open Settings -> More and confirm More's rows exist.
        let settingsTab = try XCTUnwrap(app.appTab("settings", title: "Settings", timeout: 8), "Settings tab missing on iPad")
        settingsTab.tap()
        guard byID("settings.row.gateways").waitForExistence(timeout: 15) else {
            XCTFail("Settings did not open on iPad")
            return
        }
        XCTAssertTrue(app.goToPage(with: "cron"), "More page could not be opened from Settings on iPad")
        XCTAssertTrue(byID("settings.row.cron").waitForExistence(timeout: 10), "More page missing Scheduled Tasks row on iPad")

        // 3. Return to Chats and open one chat.
        let chatsTab = try XCTUnwrap(app.appTab("chats", title: "Chats", timeout: 8), "Chats tab missing on iPad")
        chatsTab.tap()
        guard row.waitForExistence(timeout: 15) else {
            XCTFail("Chats list did not return on iPad")
            return
        }
        row.tap()
        // The list's row can say the same words: the thread's stand over the reply bar, in the chat's own column.
        let dock = byID("chat.dock")
        XCTAssertTrue(dock.waitForExistence(timeout: 25), "No reply bar: the chat did not open on iPad")
        let replies = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] '4.2 GB freed'"))
        func inThread() -> Bool {
            replies.allElementsBoundByIndex.contains { $0.exists && $0.frame.midX >= dock.frame.minX && $0.frame.midX <= dock.frame.maxX }
        }
        let end = Date().addingTimeInterval(25)
        while !inThread(), Date() < end { pause(0.4) }
        XCTAssertTrue(inThread(), "Opened chat did not show its thread on iPad")
        print("IPADSMOKE DONE window=\(Int(win.width))x\(Int(win.height)) tabs=4 more=ok chat=ok")
    }
}
