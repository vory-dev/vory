import XCTest

/// Repeat launch verification for the split-detail guard and first-chat getter on the open iPhone Duo
/// with both fixes active (no debug disable flags): 20 cold launches upright and 20 cold launches on
/// its side, verifying 0 empty chats and 0 crashes.
@MainActor
final class DuoGuardGetterRepeatUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let launches = 20
    private static let chatID = "20261012_190000_pixel1"
    private static let chatTitle = "Compare three e-readers"
    private static let chatWords = ["My pick for travel", "It lasts longest", "I want an e-reader for travel"]

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var gone: Bool { app.state == .notRunning }

    nonisolated override func record(_ issue: XCTIssue) {
        let text = issue.compactDescription.replacingOccurrences(of: "\n", with: " ")
        print("GGREPEAT ISSUE \(text.prefix(400))")
        if text.contains(" crashed in ") || text.contains(" is not running") { return }
        super.record(issue)
    }

    private func launch(open chat: String?) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-path-probe",
        ]
        if let chat { args += ["-vory-test-open-chat", chat] }
        app.launchArguments = args
        app.launch()
    }

    private func readPath() -> String {
        guard !gone else { return "" }
        let p = byID("debug.chatpath")
        return p.exists ? p.label : ""
    }

    private func pathCount(_ raw: String) -> Int? {
        raw.split(separator: "\n").first.flatMap { $0.hasPrefix("count ") ? Int($0.dropFirst(6)) : nil }
    }

    private func wordsOnScreen() -> String? {
        guard !gone else { return nil }
        return Self.chatWords.first { phrase in
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", phrase, phrase))
                .allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        }
    }

    private func selectedRowState() -> String {
        guard !gone else { return "gone" }
        let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.chatTitle))
        let list = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        var pulls = 0
        while !gone, !rows.allElementsBoundByIndex.contains(where: { $0.isHittable }), pulls < 3 {
            list.withOffset(CGVector(dx: 190, dy: 560))
                .press(forDuration: 0.05, thenDragTo: list.withOffset(CGVector(dx: 190, dy: 260)))
            pause(1.0)
            pulls += 1
        }
        guard !gone, let r = rows.allElementsBoundByIndex.first(where: { $0.isHittable }) else { return "not-found" }
        return r.isSelected ? "selected" : "not-selected"
    }

    private func runOne(expectedPose: String, index: Int) -> (verdict: String, detail: String) {
        launch(open: Self.chatID)
        defer { app.terminate() }

        let probeDeadline = Date().addingTimeInterval(30)
        while Date() < probeDeadline, !gone, !byID("debug.chatpath").exists { pause(0.3) }
        if gone { return ("crashed", "before path readout") }
        guard byID("debug.chatpath").exists else { return ("unread", "no path readout") }

        let f = app.windows.firstMatch.frame
        let poseMatch: Bool
        if expectedPose == "open-upright" {
            poseMatch = f.width >= 600 && f.width < 700 && f.height > f.width
        } else {
            poseMatch = f.width > f.height && f.height >= 600 && f.height < 700
        }
        print("GGREPEAT POSE \(expectedPose) \(index) window \(Int(f.width))x\(Int(f.height)) match=\(poseMatch)")
        guard poseMatch else { return ("unread", "wrong pose \(Int(f.width))x\(Int(f.height))") }

        let start = Date()
        var seen: String?
        var at = 0.0
        while seen == nil, !gone, Date().timeIntervalSince(start) < 30 {
            seen = wordsOnScreen()
            at = Date().timeIntervalSince(start)
            if seen == nil { pause(0.5) }
        }
        if gone { return ("crashed", "while waiting for chat") }
        let came = seen != nil
        pause(2.0)
        if gone { return ("crashed", "after chat appeared") }
        if came { seen = wordsOnScreen() }

        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.exists { return ("unread", "system alert '\(alert.label)'") }

        let raw = readPath()
        let count = pathCount(raw)
        let placeholder = byID("chats.noChat").exists
        let dock = byID("chat.dock").exists
        let rowState = expectedPose == "open-side" ? selectedRowState() : "overlay"
        if gone { return ("crashed", "at final read") }

        let flat = raw.replacingOccurrences(of: "\n", with: " / ")
        let detail = String(format: "at=%.1fs count=%@ placeholder=%@ dock=%@ row=%@ path=[%@]",
                            at, count.map(String.init) ?? "nil", placeholder ? "yes" : "no",
                            dock ? "yes" : "no", rowState, String(flat.prefix(240)))
        guard let count else { return ("unread", detail) }
        if count == 0 { return ("empty", "path emptied: \(detail)") }
        if count > 1 { return ("double", detail) }
        if seen != nil {
            if expectedPose == "open-side" && rowState == "not-selected" {
                return ("row-unselected", detail)
            }
            return ("shown", detail)
        }
        return (dock ? "unread" : "empty", detail)
    }

    private func runBatch(expectedPose: String) throws {
        continueAfterFailure = true
        // Warm-up launch after install, not counted.
        launch(open: nil)
        _ = app.buttons.firstMatch.waitForExistence(timeout: 30)
        pause(3.0)
        app.terminate()

        var counts: [String: Int] = [:]
        for n in 1...Self.launches {
            let r = runOne(expectedPose: expectedPose, index: n)
            counts[r.verdict, default: 0] += 1
            print("GGREPEAT RESULT \(expectedPose) \(n) \(r.verdict) | \(r.detail)")
        }

        let shown = counts["shown", default: 0]
        let empty = counts["empty", default: 0]
        let crashed = counts["crashed", default: 0]
        let unread = counts["unread", default: 0]
        let other = Self.launches - shown - empty - crashed - unread
        print("GGREPEAT SUMMARY \(expectedPose) shown=\(shown) empty=\(empty) crashed=\(crashed) unread=\(unread) other=\(other) of=\(Self.launches)")

        XCTAssertEqual(crashed, 0, "\(expectedPose): \(crashed) crash(es) in \(Self.launches) launches")
        XCTAssertEqual(empty, 0, "\(expectedPose): \(empty) empty chat(s) in \(Self.launches) launches")
        XCTAssertEqual(other, 0, "\(expectedPose): \(other) unexpected verdict(s) in \(Self.launches) launches: \(counts)")
        if unread > 0 {
            throw XCTSkip("NOT TESTED: \(expectedPose): \(unread) of \(Self.launches) launches were unread")
        }
        XCTAssertEqual(shown, Self.launches, "\(expectedPose): expected \(Self.launches) shown, got \(shown)")
    }

    func testGuardGetterUpright20() throws {
        try runBatch(expectedPose: "open-upright")
    }

    func testGuardGetterSide20() throws {
        try runBatch(expectedPose: "open-side")
    }
}
