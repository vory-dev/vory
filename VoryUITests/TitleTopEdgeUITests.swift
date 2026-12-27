import XCTest

/// How far down the system's own tap at the window's top edge, which scrolls a thread to its start, reaches into a chat's title on the closed Duo.
/// Printed and not judged. It needs nothing of the other test files, so it runs on older code too.
@MainActor
final class TitleTopEdgeUITests: XCTestCase {
    private static let heights: [CGFloat] = [12, 16, 20, 24, 28]

    /// Taps the title at `x`, at each height once, with the thread at its end each time. A tap opens `sheet`, or the thread's `last` message moves
    /// away. True when all five were tapped from the end.
    static func tapDown(_ app: XCUIApplication, x: CGFloat, sheet: XCUIElement, close: XCUIElement, last: XCUIElement, say: (String) -> Void) -> Bool {
        func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        let window = app.windows.firstMatch, size = window.frame.size, rest = last.frame.minY
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        func moved() -> CGFloat { last.exists ? abs(last.frame.minY - rest) : .infinity }
        for y in heights {
            at(x, y).tap()
            let opens = sheet.waitForExistence(timeout: 4)
            if opens {
                close.tap()
                guard sheet.waitForNonExistence(timeout: 8) else { say("EDGE \(Int(y)) | opens, and then it doesn't close"); return false }
            }
            pause(1.5)
            let away = moved()
            say("EDGE \(Int(y)) | \(opens ? "opens" : away > 60 ? "scrolled to the start" : "nothing") last message away by \(away)")
            // Back to the end, by a finger's quick strokes.
            for _ in 0..<12 where moved() > 60 {
                at(size.width / 2, size.height * 0.7).press(forDuration: 0.05, thenDragTo: at(size.width / 2, size.height * 0.25), withVelocity: .fast, thenHoldForDuration: 0)
                pause(1.2)
            }
            guard moved() <= 60 else { say("EDGE \(Int(y)) | the thread didn't come back to its end"); return false }
        }
        return true
    }

    /// A single chat's title, in the demo.
    func testTheTopEdgeOverASingleChatsTitle() throws {
        func say(_ s: String) { print("TITLEEDGE \(s)") }
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        let app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: edge: no demo chat row") }
        let window = app.windows.firstMatch.frame
        say("POSE window \(Int(window.width))x\(Int(window.height))")
        guard min(window.width, window.height) < 550, window.width > 450 else { throw XCTSkip("NOT TESTED: edge: not the closed Duo") }
        row.tap()
        let pill = app.descendants(matching: .any).matching(identifier: "chat.titlePill").firstMatch
        let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Have a great trip'")).firstMatch, close = app.buttons["Close"].firstMatch
        guard pill.waitForExistence(timeout: 20), last.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: edge: the chat didn't open at its end") }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        guard !close.exists else { throw XCTSkip("NOT TESTED: edge: a Close button stood before the taps") }
        let title = pill.frame
        say("CHAT | title \(title.minX)..\(title.maxX) x \(title.minY)..\(title.maxY)")
        guard Self.tapDown(app, x: title.midX, sheet: close, close: close, last: last, say: { say("CHAT \($0)") }) else { throw XCTSkip("NOT TESTED: edge: not every height was tapped from the end") }
        say("CHAT DONE")
    }
}
