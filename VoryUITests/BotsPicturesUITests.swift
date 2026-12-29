import XCTest

/// Pictures of the Bots tab, in the demo, light. Nothing is judged. An iPhone and the closed Duo: the list with pins. The Duo open on its side: a
/// chat beside that list. Upright: the list over the chat. One picture for the pose it finds.
@MainActor
final class BotsPicturesUITests: XCTestCase {
    private var app: XCUIApplication!
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func testAPictureOfTheBotsTab() throws {
        continueAfterFailure = false
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "bots", "-restore.openChat", "none", "-colorSchemePreference", "light",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        defer { app.terminate() }
        guard any("bots.row.gizmo").waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: no list") }
        pause(2)
        let size = app.windows.firstMatch.frame.size, short = min(size.width, size.height), long = max(size.width, size.height)
        let pose = short < 550 ? (long < 750 ? "duo-closed" : "iphone") : size.width > size.height ? "duo-side" : "duo-upright"
        for id in ["bots.row.gizmo", "bots.row.default", "bots.row.quill"] {
            any(id).press(forDuration: 1.2)
            let pin = app.buttons["Pin"].firstMatch
            guard pin.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: \(pose): no Pin in the menu") }
            pin.tap()
            pause(1.5)
        }
        if short >= 550 {
            any("bots.pin.bot.gizmo").tap()
            guard any("chat.titlePill").waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: \(pose): the chat didn't open") }
            pause(3)
            if pose == "duo-upright" {
                let show = app.buttons["Show Sidebar"].firstMatch
                guard show.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: \(pose): no button for the list") }
                show.tap()
            }
        }
        pause(2.5)
        DuoTestHelpers.capturePicture(self, name: "bots-\(pose)", app: app, includeAllScreens: true)
        print("BOTSPICTURE DONE \(pose) window \(Int(size.width))x\(Int(size.height))")
    }
}
