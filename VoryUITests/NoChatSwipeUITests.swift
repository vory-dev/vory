import XCTest

/// "No chat selected" with the chat list hidden, on a wide iPad window (#972): a swipe to the right brings the list back, and
/// with the list shown the same swipe changes nothing. Apple's split view first: no code of Vory's is behind the swipe this
/// test makes. Then the accessibility audit, for the gate's three types, on the placeholder with the list hidden.
///
/// The swipes are drags of the test's own inside the app's window, from 10 points in from its leading edge and then across
/// the placeholder: never a press on the system's screen edge, and no simulator setting changes. Each step prints
/// "NOCHATSWIPE <step> …"; one whose state isn't there fails NOT TESTED, never passes.
@MainActor
final class NoChatSwipeUITests: XCTestCase {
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
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", e["HERMES_E2E_LOOK"] ?? "light"]
        app.launch()
    }

    private var placeholder: XCUIElement { app.descendants(matching: .any).matching(identifier: "chats.noChat").firstMatch }

    /// A demo chat's row that can be touched: the list is shown.
    private func listShown() -> Bool {
        app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list' OR label CONTAINS[c] 'Disk cleanup'"))
            .allElementsBoundByIndex.contains { $0.exists && $0.isHittable && !$0.frame.isEmpty }
    }

    /// Waits up to `seconds` for the list to be shown, or hidden.
    private func list(shown: Bool, within seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if listShown() == shown { return true }
            pause(0.3)
        } while Date() < end
        return listShown() == shown
    }

    /// A drag to the right from `x` (window points) at the window's middle height, 320 points long.
    private func dragRight(from x: CGFloat) {
        let w = app.windows.firstMatch
        let frame = w.frame
        let start = w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - frame.minX, dy: frame.height / 2))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 320, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.2)
    }

    /// Ends the test as a failure: its state wasn't there.
    private struct Stop: Error {}

    private func hide() throws {
        let hide = app.buttons["Hide Sidebar"].firstMatch
        guard hide.waitForExistence(timeout: 10) else { XCTFail("NOCHATSWIPE hide NOT TESTED: no Hide Sidebar"); throw Stop() }
        hide.tap()
        guard list(shown: false, within: 6), placeholder.exists else {
            XCTFail("NOCHATSWIPE hide NOT TESTED: the list didn't go, or the placeholder went (list shown \(listShown()), placeholder \(placeholder.exists))")
            throw Stop()
        }
        print("NOCHATSWIPE hide list hidden, placeholder at \(placeholder.frame)")
    }

    func testASwipeOnNoChatSelectedBringsTheHiddenListBack() throws {
        launch()
        defer { app.terminate() }
        let win = app.windows.firstMatch.frame
        guard UIDevice.current.userInterfaceIdiom == .pad, win.width >= 700 else {
            throw XCTSkip("NOT TESTED: a wide iPad window is this test's (idiom \(UIDevice.current.userInterfaceIdiom.rawValue), window \(win))")
        }
        XCTAssertTrue(placeholder.waitForExistence(timeout: 40), "NOCHATSWIPE start NOT TESTED: no \"No chat selected\" beside the list")
        XCTAssertTrue(list(shown: true, within: 40), "NOCHATSWIPE start NOT TESTED: the demo's chats never showed in the list")
        guard placeholder.exists, listShown() else { return }
        print("NOCHATSWIPE start list shown, placeholder at \(placeholder.frame), window \(win)")

        try hide()
        try audit()

        // From 10 points in from the window's leading edge, then across the placeholder.
        dragRight(from: win.minX + 10)
        let byEdge = list(shown: true, within: 3)
        print("NOCHATSWIPE edge revealed=\(byEdge)")
        var byContent = false
        if !byEdge {
            dragRight(from: win.minX + win.width * 0.3)
            byContent = list(shown: true, within: 3)
            print("NOCHATSWIPE content revealed=\(byContent)")
        }
        XCTAssertTrue(byEdge || byContent, "Neither swipe brought the hidden list back on \"No chat selected\"")
        guard byEdge || byContent else { return }

        // With the list shown, the same swipe on the placeholder changes nothing.
        let shownAt = placeholder.frame
        dragRight(from: shownAt.minX + 10)
        let stays = listShown() && placeholder.exists
        print("NOCHATSWIPE shown-swipe list shown=\(listShown()) placeholder=\(placeholder.exists)")
        XCTAssertTrue(stays, "With the list shown, a swipe changed what's on screen")
    }

    // MARK: The audit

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

    /// The placeholder with the list hidden. An issue fails the test only on the placeholder or inside it, the screen this
    /// issue is about; every other one is printed as "old".
    private func audit() throws {
        let judged = (try? placeholder.snapshot()).map { Self.tree($0).map { Key($0) } } ?? []
        guard !judged.isEmpty else { XCTFail("NOCHATSWIPE audit NOT TESTED: the placeholder went before the audit"); return }
        for k in judged { print("NOCHATSWIPE audit judged \(k.line)") }
        var flagged: [String] = [], issues = 0, gone = 0
        try app.performAccessibilityAudit(for: gate) { issue in
            issues += 1
            guard let el = issue.element else {
                print("NOCHATSWIPE audit unplaced \(issue.auditType.rawValue) \(issue.compactDescription)")
                return true
            }
            guard let now = try? el.snapshot() else {
                gone += 1
                print("NOCHATSWIPE audit gone \(issue.auditType.rawValue) \(issue.compactDescription)")
                return true
            }
            let key = Key(now), new = judged.contains { $0.matches(key) }
            let line = "\(issue.auditType.rawValue) \(key.line) \(issue.compactDescription)"
            print("NOCHATSWIPE audit \(new ? "NEW" : "old") \(line)")
            if new { flagged.append(line) }
            return true
        }
        print("NOCHATSWIPE audit issues=\(issues) on-placeholder=\(flagged.count) gone=\(gone)")
        XCTAssertTrue(flagged.isEmpty, "The accessibility audit flags \"No chat selected\": \(flagged)")
        if flagged.isEmpty, gone > 0 { XCTFail("NOCHATSWIPE audit NOT TESTED: \(gone) issues name an element that had gone, maybe the placeholder") }
        if flagged.isEmpty, gone == 0, listShown() || !placeholder.exists {
            XCTFail("NOCHATSWIPE audit NOT TESTED: the list came back, or the placeholder went, while the audit ran")
        }
    }
}
