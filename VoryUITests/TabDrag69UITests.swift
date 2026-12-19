import XCTest

/// The tab bar while the lens is dragged. The demo opens on Chats, and the test presses the Chats tab, holds until the
/// lens lifts, drags it slowly to the Settings tab and holds it there for four seconds before the finger lifts. Just
/// before the press it writes "ready-<name>" into AT775_DIR, so a still of the screen can be taken from outside the test
/// while the finger is down; that still is the record of how the bar looks mid-drag. The test itself checks only that
/// the tabs are there and that the drag completes, and logs whether Settings opened once the finger lifted.
///
/// HERMES_E2E_BUNDLE names the demo copy to drive, as the other demo tests take it.
@MainActor
final class TabDrag69UITests: XCTestCase {
    func testDraggingTheLensAcrossTheBar() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_BUNDLE not set") }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-custom-bars", "-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none"]
        app.launch()
        let from = app.descendants(matching: .any).matching(identifier: "tab.chats").firstMatch
        let to = app.descendants(matching: .any).matching(identifier: "tab.settings").firstMatch
        XCTAssertTrue(from.waitForExistence(timeout: 30), "no Chats tab")
        XCTAssertTrue(to.waitForExistence(timeout: 5), "no Settings tab")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let name = env["AT775_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? "drag"
        if let dir = env["AT775_DIR"], !dir.isEmpty {
            try? Data().write(to: URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("ready-\(name)"))
        }
        print("DRAG69 from tab.chats \(from.frame) to tab.settings \(to.frame)")
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.5, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 150), thenHoldForDuration: 4.0)
        let opened = app.descendants(matching: .any).matching(identifier: "settings.row.gateways").firstMatch.waitForExistence(timeout: 5)
        print("DRAG69 released; Settings opened: \(opened)")
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "drag69-after"; a.lifetime = .keepAlways; add(a)
        XCTAssertTrue(opened, "Settings root did not open after dragging the tab lens from Chats to Settings")
    }
}
