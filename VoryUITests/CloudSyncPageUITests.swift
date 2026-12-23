import XCTest

/// Settings › iCloud Sync on a phone: the page's last footer clears the tab bar (it ended
/// under it), and the daily-backup switch is there. A screenshot of the page's end is kept.
@MainActor
final class CloudSyncPageUITests: XCTestCase {
    private var app: XCUIApplication!

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let e = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return e }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return nil
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hermes-chat-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
        print("CHAT-SHOT \(d.appendingPathComponent("\(name).png").path)")
    }

    func testTheICloudPageEndsAboveTheTabBar() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-launchTab", "settings"]
        app.launch()
        // The row is in the App section, below the fold on a phone: list rows under the fold
        // do not exist to the test until scrolled to.
        var row = hittable(app.buttons.matching(identifier: "settings.row.icloud"), timeout: 8)
        var swipes = 0
        _ = app.goToPage(with: "icloud")
        while row == nil, swipes < 6 {
            app.swipeUp(velocity: .slow)
            swipes += 1
            row = hittable(app.buttons.matching(identifier: "settings.row.icloud"), timeout: 3)
        }
        guard let row else { shot("settings-no-icloud-row"); return XCTFail("no iCloud Sync row") }
        row.tap()
        let toggle = app.switches["cloud.autoBackup"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no Back up automatically switch")
        // To the end of the page: the last footer must sit above the bar, not under it.
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("icloud-page-end")
        let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Stays on each device'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5), "the page's last footer is not there")
        // Apple's bars may hide the tab bar on a pushed page: then no bar is there for the footer to end under.
        guard let bar = app.appTab("settings", title: "Settings", timeout: 5) else {
            if app.hasStockBars {
                throw XCTSkip("NOT TESTED: Apple's tab bar is hidden on the pushed iCloud Sync page, so there is no bar for the footer to clear")
            }
            return XCTFail("the custom tab bar is gone from the pushed iCloud Sync page")
        }
        // The footer's bottom edge is above the bar's top edge when the bar sits at the bottom.
        guard bar.frame.minY > app.windows.firstMatch.frame.midY else {
            throw XCTSkip("NOT TESTED: tab bar is not at the bottom (bar \(bar.frame), window \(app.windows.firstMatch.frame))")
        }
        XCTAssertLessThanOrEqual(footer.frame.maxY, bar.frame.minY + 1, "the last footer ends under the tab bar (footer \(footer.frame), bar \(bar.frame))")
    }
}
