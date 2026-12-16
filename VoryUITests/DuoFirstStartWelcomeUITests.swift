import XCTest

/// First launch on a closed iPhone Duo with no saved gateway: walks through the welcome tour
/// screens, enters the built-in demo from the final screen, and verifies all five default tabs
/// (Bots, Chats, Tasks, Home, More) stand in the side strip immediately with no overflow.
@MainActor
final class DuoFirstStartWelcomeUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testClosedDuoFirstStartWelcomeIntoDemoShowsFiveTabs() throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        let look = env["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        // No -vory-demo and no -vory-demo-gateway: opens on the first-run welcome screens.
        app.launchArguments = [
            "-companionPromptShown", "YES",
            "-colorSchemePreference", look,
            "-vory.duo.detected", "NO",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "NO",
            "-vory-strip-finder",
        ]
        app.launch()
        defer { app.terminate() }

        let getStarted = app.buttons["onboarding.getStarted"].firstMatch
        guard getStarted.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: welcome screen (onboarding.getStarted) did not appear")
        }
        let win = app.windows.firstMatch.frame
        guard win.width < 550, win.height > win.width else {
            throw XCTSkip("NOT TESTED: requires closed iPhone Duo window (got \(Int(win.width))x\(Int(win.height)))")
        }
        print("DUOWELCOME POSE closed window \(Int(win.width))x\(Int(win.height))")

        // Walk through the welcome beats: Get Started -> Continue across every tour beat -> Try a demo.
        XCTAssertTrue(getStarted.isHittable, "onboarding.getStarted not hittable")
        getStarted.tap()
        pause(1.2)

        var beatsWalked = 1
        let tryDemo = app.buttons["onboarding.tryDemo"].firstMatch
        let continueBtn = app.buttons["onboarding.continue"].firstMatch
        for _ in 0..<8 {
            if tryDemo.exists && tryDemo.isHittable { break }
            guard continueBtn.waitForExistence(timeout: 8), continueBtn.isHittable else {
                break
            }
            continueBtn.tap()
            beatsWalked += 1
            pause(1.0)
        }

        guard tryDemo.waitForExistence(timeout: 10), tryDemo.isHittable else {
            XCTFail("Try a demo (onboarding.tryDemo) did not appear after walking \(beatsWalked) welcome beats")
            return
        }
        tryDemo.tap()

        // Wait for the main app to enter demo mode and present the closed Duo side strip.
        let deadline = Date().addingTimeInterval(35)
        var foundStrip: SideStrip?
        while Date() < deadline {
            if let s = app.sideStrip() {
                foundStrip = s
                break
            }
            pause(0.4)
        }
        guard let strip = foundStrip else {
            XCTFail("Closed Duo side strip did not appear after entering demo from welcome")
            return
        }

        XCTAssertEqual(
            strip.labels,
            ["Bots", "Chats", "Tasks", "Home", "More"],
            "First start through welcome into demo must show five tabs in order; got \(strip.labels)"
        )
        let raw = (byID("debug.stripitems").value as? String) ?? ""
        XCTAssertTrue(raw.contains("|"), "debug.stripitems lists no item, so an overflow couldn't be seen: '\(raw)'")
        XCTAssertFalse(raw.contains("BottomOverflowBarButtonItem"), "Unexpected strip overflow after welcome: \(raw)")
        XCTAssertTrue(byID("chats.search").waitForExistence(timeout: 5), "Strip Search missing after welcome")
        XCTAssertTrue(byID("chats.profile").exists, "Strip Bot picker missing after welcome")
        XCTAssertTrue(byID("chats.new").exists, "Strip Compose missing after welcome")

        print("DUOWELCOME DONE beats=\(beatsWalked) tabs=\(strip.labels.joined(separator: ","))")
    }
}
