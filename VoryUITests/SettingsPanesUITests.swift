import XCTest

/// Every row of Settings and of More one level down, on the in-app demo: each pane opened from its row, a still of it, its name
/// logged ("PANE <row> <title>"), and Back. A row the demo doesn't list (the Board without its plugin) is logged as absent. Taps
/// and drags only. Skips unless the demo's bundle is given.
@MainActor
final class SettingsPanesUITests: XCTestCase {
    private var app: XCUIApplication!

    /// The rows in the order the pages list them, Settings' and then More's.
    private let rows = ["gateways", "more", "model", "config", "env", "approvals", "notifications", "haptics", "security", "icloud", "bots",
                        "appearance", "home", "summaries", "voice", "siri", "companion", "troubleshooting", "about",
                        "projects", "cron", "kanban", "sessions", "files", "plugins", "tools", "skills", "mcp", "channels", "system"]

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    /// One drag along the window's middle, held at its end so the list doesn't fling.
    private func drag(up: Bool) {
        let w = app.windows.firstMatch
        let (from, to) = up ? (0.75, 0.3) : (0.3, 0.75)
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Back to Settings' root, by way of More from its pages; then the list's top.
    private func back() {
        app.backToSettings()
        toTop()
    }

    /// Up Settings' or More's list to its top, by drags only: nothing tapped.
    private func toTop() {
        for _ in 0..<12 where !((any("settings.row.gateways").exists && any("settings.row.gateways").isHittable) || (any("more.row.gateways").exists && any("more.row.gateways").isHittable)) { drag(up: false); pause(0.3) }
    }

    func testEverySettingsPaneOneLevelDown() throws {
        guard let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_BUNDLE not set") }
        continueAfterFailure = true
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "settings", "-restore.openChat", "none",
                               "-colorSchemePreference", "light"]
        app.launch()
        XCTAssertTrue(app.waitForSettingsRoot(timeout: 30), "no Settings rows")
        let limit = app.windows.firstMatch.frame.maxY - 150
        var absent: [String] = []
        for id in rows {
            XCTAssertTrue(app.goToPage(with: id), "no More page for \(id)")
            let row = any("settings.row.\(id)")
            // Down the list until the row is clear of the tab bar, or the list ends without it.
            for _ in 0..<14 where !(row.exists && row.isHittable && row.frame.maxY < limit) { drag(up: true); pause(0.4) }
            guard row.exists && row.isHittable else {
                print("PANE \(id) absent")
                absent.append(id)
                back()
                continue
            }
            let title = row.label
            row.tap(); pause(2)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "pane-\(id)"; shot.lifetime = .keepAlways; add(shot)
            print("PANE \(id) \(title)")
            back()
        }
        print("PANE done, \(rows.count - absent.count) of \(rows.count) opened")
        XCTAssertTrue(absent.allSatisfy { $0 == "kanban" }, "not listed: \(absent)")
    }
}
