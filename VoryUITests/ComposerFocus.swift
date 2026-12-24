import XCTest

extension XCUIApplication {
    /// The composer's text field, ready for words. On the iPhone since 59 the bar at rest is the pill
    /// (`composer.pill`), and the field (`composer.text`) is there only after a tap on it; with the field already
    /// open (and on the Mac, which has no pill) it is there at once. Waits up to `timeout` for either, taps the pill
    /// if that is what shows, and returns the field. The caller still checks that the field exists, as before.
    @discardableResult
    func focusComposer(timeout: TimeInterval = 30) -> XCUIElement {
        let field = textViews.matching(identifier: "composer.text").firstMatch
        let pill = descendants(matching: .any).matching(identifier: "composer.pill").firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if field.exists { return field }
            if pill.exists {
                pill.tap()
                _ = field.waitForExistence(timeout: max(1, deadline.timeIntervalSinceNow))
                return field
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return field
    }

    /// Empties the composer's field wherever its caret stands. Delete only takes what is before the caret, so when a round
    /// takes nothing, Command-Down puts the caret at the end first. It goes round because a quick run of deletes can drop
    /// some once hardware keys have been sent. True once the field is empty.
    func emptyComposer(_ field: XCUIElement) -> Bool {
        func held() -> String { (field.value as? String) ?? "" }
        for _ in 0..<8 {
            let before = held()
            if before.isEmpty { return true }
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: before.count))
            guard held() == before else { continue }
            DraftCheck.say("EMPTYFIELD the caret wasn't at the end: '\(before)' was left; Command-Down")
            field.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)
        }
        return held().isEmpty
    }
}

/// A chat's draft outlives a test: the app keeps it on the device, and the tests of a class open the same chat one after the
/// other. Each starts with an empty field, and a draft it finds is judged by how the test before ended:
/// - with an empty field and nothing failed: the app kept a draft it shouldn't have, and that is a failure;
/// - with a failure, with words left, or not known (the test runner has just started): the words are emptied and the test
///   goes on.
/// Every line begins with "DRAFT".
@MainActor
enum DraftCheck {
    /// The last test to open the chat ended with its field empty and nothing failed. For as long as the test runner runs.
    private static var endedEmpty = false

    /// One line in the log, also when the words have line breaks.
    static func say(_ words: String) {
        let line = words.replacingOccurrences(of: "\n", with: "\\n")
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    /// For a test that has just opened the chat, with its field in focus.
    static func opened(_ field: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let known = endedEmpty
        // Until this test has ended, nothing is known.
        endedEmpty = false
        // HERMES_E2E_GROUP=DFT shows that the failure below fires: the digits stand for a draft the app kept. Digits, since a
        // keyboard may capitalize a word.
        if known, ProcessInfo.processInfo.environment["HERMES_E2E_GROUP"] == "DFT" {
            say("DRAFT planted: 12345")
            field.typeText("12345")
        }
        let found = (field.value as? String) ?? ""
        let before = known ? "the test before ended with an empty field" : "the test before failed, left words or isn't known"
        guard !found.isEmpty else { say("DRAFT on opening: none; \(before)"); return }
        say("DRAFT on opening: '\(found)'; \(before)")
        if known { XCTFail("the app kept a draft: '\(found)' is in the field, and the test before left it empty", file: file, line: line) }
        XCTAssertTrue(app.emptyComposer(field), "NOT TESTED: the draft '\(found)' could not be emptied", file: file, line: line)
    }

    /// At the end of a test, before the app is closed. Called again once the app is closed, it keeps what was read, unless
    /// something has failed since.
    static func ended(_ app: XCUIApplication?, in test: XCTestCase) {
        guard let run = test.testRun, run.totalFailureCount == 0 else {
            endedEmpty = false
            say("DRAFT at the end: not judged, the test failed")
            return
        }
        guard let app, app.state == .runningForeground else { return }
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        guard field.exists else {
            endedEmpty = false
            say("DRAFT at the end: not known, no field on screen")
            return
        }
        let left = (field.value as? String) ?? ""
        endedEmpty = left.isEmpty
        say(left.isEmpty ? "DRAFT at the end: the field is empty" : "DRAFT at the end: '\(left)' is left")
    }
}
