import XCTest

/// Compose stands last in the top bar of every tab that has a button of its own beside it: Bots and Tasks (their plus) and
/// Chats (its filter). Over the mock gateway, since the demo has no New bot. A fresh launch for each tab.
@MainActor
final class ComposeLastUITests: XCTestCase {
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }

    private func words(_ f: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", f.minX, f.minY, f.width, f.height) }

    func testComposeIsLastOnEveryTab() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HERMES_E2E_URL"], let token = env["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        let bundle = env["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        var read = 0
        for (tab, name, own) in [("bots", "Bots", "bots.newBot"), ("chats", "Chats", "chats.view"), ("cron", "Tasks", "cron.add")] {
            let app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", tab,
                                   "-restore.openChat", "none", "-colorSchemePreference", look]
            app.launch()
            defer { app.terminate() }

            let button = app.buttons.matching(identifier: own).firstMatch, compose = app.buttons.matching(identifier: "chats.new").firstMatch
            // Every launch is a cold start: Tasks' plus comes with its list, and may come after Compose.
            let composeCame = compose.waitForExistence(timeout: 40), ownCameLater = !button.exists
            guard button.waitForExistence(timeout: 40), composeCame else {
                XCTFail("NOT TESTED: \(name): \(own) there \(button.exists), Compose there \(compose.exists)")
                continue
            }
            print("COMPOSELAST ORDER \(name) \(look) | \(own) came after Compose \(ownCameLater ? "yes" : "no")")
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            let window = app.windows.firstMatch.frame, a = button.frame, c = compose.frame
            print("COMPOSELAST \(name) \(look) | window \(Int(window.width))x\(Int(window.height)) \(own) \(words(a)) compose \(words(c))")
            DuoTestHelpers.capturePicture(self, name: "composelast-\(tab)-\(look)", app: app)
            guard !a.isEmpty, !c.isEmpty, abs(a.midY - c.midY) < 22 else {
                XCTFail("NOT TESTED: \(name): the two buttons aren't in one row")
                continue
            }
            read += 1
            XCTAssertGreaterThan(c.midX, a.midX, "Compose isn't last on \(name)")
            guard tab == "cron" else { continue }

            // Away and back, with the list loaded; then the plus still opens its form.
            guard let chats = app.appTab("chats", title: "Chats"), let tasks = app.appTab("cron", title: "Tasks") else {
                XCTFail("NOT TESTED: no Chats or Tasks tab to go away and back")
                continue
            }
            chats.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            tasks.tap()
            guard button.waitForExistence(timeout: 15) else { XCTFail("Tasks' plus is gone after another tab"); continue }
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            print("COMPOSELAST AGAIN \(name) \(look) | \(own) \(words(button.frame)) compose \(words(compose.frame))")
            XCTAssertGreaterThan(compose.frame.midX, button.frame.midX, "Compose isn't last on \(name) after another tab")
            button.tap()
            XCTAssertTrue(app.textFields["cron.new.name"].firstMatch.waitForExistence(timeout: 10), "Tasks' plus doesn't open the new task form")
        }
        print("COMPOSELAST DONE \(look) tabs=\(read)")
        XCTAssertEqual(read, 3, "NOT TESTED: not every tab was read")
    }
}
