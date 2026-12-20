import XCTest

/// The Chats search field says whose chats a search looks through (#874): with All bots on, how many bots. In the demo,
/// whose bots are all listed once they've loaded. Then the accessibility audit, for the gate's three types, on the Chats
/// page with the field shown.
///
/// Each step prints "SEARCHPROMPT <step> …". An audit issue fails the test only when its element is the field or inside it,
/// what this change touched; every other issue is printed as "old". A step whose state isn't there fails NOT TESTED.
@MainActor
final class SearchPromptUITests: XCTestCase {
    private var app: XCUIApplication!
    private let gate: XCUIAccessibilityAuditType = [.sufficientElementDescription, .hitRegion, .elementDetection]

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func launch() {
        let e = ProcessInfo.processInfo.environment
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
        } else {
            app = XCUIApplication()
        }
        // `<true/>`: the app reads All bots as a Bool, and "YES" is a String.
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", e["HERMES_E2E_LOOK"] ?? "light", "-chats.allBots", "<true/>"]
        app.launch()
    }

    /// The search field, shown: pulled down from under the title when it's tucked there. Not touched, so no keyboard.
    private func shownField() -> XCUIElement? {
        func field() -> XCUIElement? { app.searchFields.allElementsBoundByIndex.first { $0.exists && $0.isHittable && !$0.frame.isEmpty } }
        let end = Date().addingTimeInterval(30)
        repeat {
            if let f = field() { return f }
            let w = app.windows.firstMatch
            w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)), withVelocity: .slow, thenHoldForDuration: 0.2)
            pause(1.5)
        } while Date() < end
        return field()
    }

    /// One element as the audit names it: the same type and words wherever it is, else the same identifier, else the same
    /// place within 2 points.
    private struct Key {
        let type: UInt, id: String, words: String, frame: CGRect
        @MainActor init(_ s: any XCUIElementSnapshot) { type = s.elementType.rawValue; id = s.identifier; words = s.label; frame = s.frame }
        var line: String { "type \(type) '\(id)' '\(words)' \(frame)" }
        func matches(_ o: Key) -> Bool {
            guard type == o.type, words == o.words else { return false }
            if !words.isEmpty { return true }
            if !id.isEmpty || !o.id.isEmpty { return id == o.id }
            return abs(frame.minX - o.frame.minX) <= 2 && abs(frame.minY - o.frame.minY) <= 2
                && abs(frame.maxX - o.frame.maxX) <= 2 && abs(frame.maxY - o.frame.maxY) <= 2
        }
    }
    private static func tree(_ s: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var all: [any XCUIElementSnapshot] = [s]
        for child in s.children { all += tree(child) }
        return all
    }

    func testTheFieldSaysHowManyBotsAndPassesTheAudit() throws {
        launch()
        defer { app.terminate() }

        let field = try XCTUnwrap(shownField(), "SEARCHPROMPT field NOT TESTED: no search field on the Chats page")
        print("SEARCHPROMPT field shown at \(field.frame)")

        // The words come once the demo's bots are in: before that the list knows only the selected one.
        var prompt = "", value = "", count = 0
        let end = Date().addingTimeInterval(20)
        repeat {
            prompt = field.placeholderValue ?? ""
            value = field.value.map { "\($0)" } ?? ""
            if let match = prompt.wholeMatch(of: #/Search (\d+) bots' chats/#), let n = Int(match.1) { count = n }
            if count >= 2 { break }
            pause(0.5)
        } while Date() < end
        print("SEARCHPROMPT read placeholder='\(prompt)' value='\(value)' bots=\(count)")
        XCTAssertGreaterThanOrEqual(count, 2, "With All bots on, the search field doesn't say how many bots it searches: it reads '\(prompt)'")

        let changed = (try? field.snapshot()).map { Self.tree($0).map { Key($0) } } ?? []
        guard !changed.isEmpty else { XCTFail("SEARCHPROMPT audit NOT TESTED: the field went before the audit"); return }
        for k in changed { print("SEARCHPROMPT audit changed \(k.line)") }
        var flagged: [String] = [], issues = 0, gone = 0
        try app.performAccessibilityAudit(for: gate) { issue in
            issues += 1
            guard let el = issue.element else {
                print("SEARCHPROMPT audit unplaced \(issue.auditType.rawValue) \(issue.compactDescription)")
                return true
            }
            guard let now = try? el.snapshot() else {
                gone += 1
                print("SEARCHPROMPT audit gone \(issue.auditType.rawValue) \(issue.compactDescription)")
                return true
            }
            let key = Key(now), new = changed.contains { $0.matches(key) }
            let line = "\(issue.auditType.rawValue) \(key.line) \(issue.compactDescription)"
            print("SEARCHPROMPT audit \(new ? "NEW" : "old") \(line)")
            if new { flagged.append(line) }
            return true
        }
        print("SEARCHPROMPT audit issues=\(issues) new=\(flagged.count) gone=\(gone)")
        XCTAssertTrue(flagged.isEmpty, "The accessibility audit flags the search field: \(flagged)")
        if flagged.isEmpty, gone > 0 { XCTFail("SEARCHPROMPT audit NOT TESTED: \(gone) issues name an element that had gone, maybe the field") }
        if flagged.isEmpty, gone == 0, !field.exists { XCTFail("SEARCHPROMPT audit NOT TESTED: the field went while the audit ran") }
    }
}
