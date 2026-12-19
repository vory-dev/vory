import XCTest

/// The tab bar's large content viewer at an accessibility text size. The demo opens on Chats at the largest
/// accessibility text size, and the test presses and holds the Settings tab for six seconds. Just before the press it
/// writes "ready-<name>" into AT775_DIR, so a still of the screen can be taken from outside the test while the finger is
/// down; that still is the record of whether the viewer shows. The test itself checks only that the tab is there and
/// that the press completes, and logs whether Settings opened once the finger lifted.
///
/// HERMES_E2E_BUNDLE names the demo copy to drive, as the other demo tests take it.
@MainActor
final class TabLargeContent775UITests: XCTestCase {
    func testAPressAndHoldOnATabShowsItEnlarged() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_BUNDLE not set") }
        guard let dir = env["AT775_DIR"], !dir.isEmpty else {
            throw XCTSkip("NOT TESTED: AT775_DIR not set; Large Content Viewer requires external screen capture during press")
        }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let tab = try XCTUnwrap(app.appTab("settings", title: "Settings", timeout: 30), "no Settings tab")
        XCTAssertTrue(tab.isHittable, "More/Settings tab is not hittable before press-and-hold")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let name = env["AT775_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? "lcv"
        do {
            try Data().write(to: URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("ready-\(name)"))
        } catch {
            XCTFail("NOT TESTED: could not write ready-\(name) into AT775_DIR: \(error)")
            return
        }
        print("LCV775 pressing tab.settings \(tab.frame)")
        tab.press(forDuration: 6.0)
        let opened = app.waitForSettingsRoot(timeout: 5)
        print("LCV775 released; Settings opened: \(opened)")
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "lcv775-after"; a.lifetime = .keepAlways; add(a)
        XCTAssertTrue(opened, "More/Settings root did not open after tab press-and-hold")
    }
}
