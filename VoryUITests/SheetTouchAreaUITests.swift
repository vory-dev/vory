import XCTest

/// The New Message sheet's mic and Send take a tap in all of their 44 pt area, not only on their 28 pt circle.
///
/// The mic's is in the demo, where voice mode asks for no microphone. Send's needs the mock (HERMES_E2E_URL /
/// HERMES_E2E_TOKEN) and the demo copy (HERMES_E2E_BUNDLE), which takes the gateway by launch argument.
@MainActor
final class SheetTouchAreaUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws { continueAfterFailure = false }

    private var bundle: String? { ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } }

    private func launch(_ arguments: [String]) {
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = arguments + ["-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none"]
        app.launch()
    }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return nil
    }

    /// New Chat held: the sheet at once, or its row in the menu.
    private func openSheet() throws -> XCUIElement {
        let compose = try XCTUnwrap(hittable(app.buttons.matching(identifier: "chats.new"), timeout: 40), "no New Chat button")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: compose)], timeout: 60)
        compose.press(forDuration: 0.8)
        let options = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with options'")).firstMatch
        if options.waitForExistence(timeout: 2), options.isHittable { options.tap() }
        let to = app.textFields["Bot name"].firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 15), "the New Message sheet did not open")
        return to
    }

    /// With one bot chosen in the sheet and `words` in its message, a tap 17 pt above the middle of `button`: 3 pt off its
    /// 28 pt circle, inside its 44 pt touch area.
    private func tapAboveTheCircle(_ button: String, words: String) throws {
        // Return in the empty To: field takes the first bot listed.
        let to = try openSheet()
        to.tap()
        to.typeText("\n")
        let field = app.textViews["newchat.text"].firstMatch
        if !words.isEmpty { field.tap(); field.typeText(words) }
        let circle = app.buttons[button].firstMatch
        XCTAssertTrue(circle.waitForExistence(timeout: 5) && circle.isEnabled, "no \(button) to tap")
        var at = CGRect.null
        for _ in 0..<15 {
            let now = circle.frame
            if now == at { break }
            at = now
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        print("TOUCHAREA \(button) at \(at)")
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.midX, dy: at.midY - 17)).tap()
    }

    func testTheSheetsMicTakesATapAboveItsCircle() throws {
        launch(["-vory-demo"])
        try tapAboveTheCircle("newchat.voice", words: "")
        let end = app.buttons["End voice mode"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 20), "the tap above the mic did not start voice mode")
        end.tap()
    }

    func testTheSheetsSendTakesATapAboveItsCircle() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty, bundle != nil else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        launch(["-vory-demo-gateway", url, token, "Workshop"])
        try tapAboveTheCircle("newchat.send", words: "short link above")
        XCTAssertTrue(app.textFields["Bot name"].firstMatch.waitForNonExistence(timeout: 10), "the tap above Send did not send: the sheet is still up")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'short link above'")).firstMatch.waitForExistence(timeout: 20),
                      "the message is not in the chat")
    }
}
