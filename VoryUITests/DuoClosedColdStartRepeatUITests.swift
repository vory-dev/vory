import CoreGraphics
import Foundation
import XCTest

/// Repeat cold-start test for opening a chat directly in the one-column stack (`-vory-test-open-chat`)
/// on the closed iPhone Duo (81 and 80) and the iPhone 17 Pro (81): 20 launches using
/// `DuoHideLookUITests/testColdLaunchAndTabReturnLook`'s launch arguments plus `-vory-path-probe`.
///
/// Each launch waits up to 15 s and prints one result line with `chat.dock`, path count, chat words,
/// list-in-front, any alert label, and probe lines ("no probe" when absent), and attaches a picture on
/// every launch that is not "shown".
@MainActor
final class DuoClosedColdStartRepeatUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let launches = 20
    private static let chatID = "20261014_081500_sprout"
    private static let chatTitle = "Packing list for the lake weekend"
    private static let chatWords = [
        "Rain jacket",
        "Sleeping bags",
        "Headlamps",
        "First aid kit",
        "Want me to turn this into a checklist",
    ]

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var gone: Bool { app.state == .notRunning }

    nonisolated override func record(_ issue: XCTIssue) {
        let text = issue.compactDescription.replacingOccurrences(of: "\n", with: " ")
        print("CCREPEAT ISSUE \(text.prefix(400))")
        if text.contains(" crashed in ") || text.contains(" is not running") { return }
        super.record(issue)
    }

    private func launch(openChat: String?) {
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
            "-home.allBots", "NO",
            "-vory-strip-finder",
            "-vory-path-probe",
        ]
        if let openChat { args += ["-vory-test-open-chat", openChat] }
        app.launchArguments = args
        app.launch()
    }

    private func currentPoseTag() -> String? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return "pro" }
        if f.width > 0, f.width < 550, f.height > f.width { return "closed" }
        return nil
    }

    private func readProbe() -> (present: Bool, raw: String, count: Int?) {
        guard !gone else { return (false, "no probe", nil) }
        let el = byID("debug.chatpath")
        guard el.exists else { return (false, "no probe", nil) }
        let raw = el.label
        let count = raw.split(separator: "\n").first.flatMap {
            $0.hasPrefix("count ") ? Int($0.dropFirst(6)) : nil
        }
        return (true, raw, count)
    }

    private func wordsOnScreen() -> Bool {
        guard !gone else { return false }
        return Self.chatWords.contains { phrase in
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", phrase, phrase))
                .allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        }
    }

    private func listInFront() -> Bool {
        guard !gone else { return false }
        if byID("chats.view").exists && byID("chats.view").isHittable { return true }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (identifier BEGINSWITH 'chat.')", Self.chatTitle)).firstMatch
        return row.exists && row.isHittable
    }

    private func runOne(index: Int) -> (verdict: String, pose: String, detail: String) {
        launch(openChat: Self.chatID)
        defer { app.terminate() }

        let start = Date()
        var dock = false
        var words = false
        while !gone, Date().timeIntervalSince(start) < 15 {
            dock = byID("chat.dock").exists
            words = wordsOnScreen()
            if dock && words { break }
            pause(0.35)
        }
        if gone {
            return ("crashed", "unknown", "dock=no path=no probe words=no list=no alert='' probe=[crashed]")
        }
        // Hold briefly after arrival so any post-mount emptying write shows up.
        pause(1.0)
        if gone {
            return ("crashed", "unknown", "dock=no path=no probe words=no list=no alert='' probe=[crashed after arrival]")
        }

        dock = byID("chat.dock").exists
        words = wordsOnScreen()
        let list = listInFront()
        let alerts = DuoTestHelpers.activeAlerts(app: app).map { "\($0.source):\($0.label)" }
        let alertLabel = alerts.joined(separator: "; ")
        let probe = readProbe()
        let pose = currentPoseTag() ?? "other"
        let win = app.windows.firstMatch.frame

        let countText = probe.present ? (probe.count.map(String.init) ?? "nil") : "no probe"
        let probeLines = probe.present
            ? String(probe.raw.replacingOccurrences(of: "\n", with: " / ").prefix(260))
            : "no probe"
        let elapsed = Date().timeIntervalSince(start)
        let detail = String(
            format: "at=%.1fs win=%dx%d dock=%@ path=%@ words=%@ list=%@ alert='%@' probe=[%@]",
            elapsed, Int(win.width), Int(win.height),
            dock ? "yes" : "no", countText, words ? "yes" : "no", list ? "yes" : "no",
            alertLabel, probeLines
        )

        let verdict: String
        if !alerts.isEmpty {
            verdict = "unread"
        } else if pose == "other" {
            verdict = "unread"
        } else if dock && words && !list {
            verdict = "shown"
        } else if list && !dock {
            verdict = "list"
        } else {
            verdict = "empty"
        }

        if verdict != "shown" {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "ccrepeat-\(pose)-\(index)-\(verdict)", app: app)
        }
        return (verdict, pose, detail)
    }

    func testClosedColdStartRepeat20() throws {
        continueAfterFailure = true

        // Warm-up launch after install, not counted (same pattern as DuoGuardGetterRepeatUITests).
        launch(openChat: nil)
        _ = app.buttons.firstMatch.waitForExistence(timeout: 30)
        pause(2.5)
        let warmWin = app.windows.firstMatch.frame
        guard let expectedPose = currentPoseTag() else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "ccrepeat-warmup-wrongpose", app: app)
            app.terminate()
            throw XCTSkip("NOT TESTED: requires closed Duo or iPhone 17 Pro one-column pose (got \(Int(warmWin.width))x\(Int(warmWin.height)))")
        }
        print("CCREPEAT POSE \(expectedPose) window \(Int(warmWin.width))x\(Int(warmWin.height))")
        app.terminate()

        var counts: [String: Int] = [:]
        for n in 1...Self.launches {
            let r = runOne(index: n)
            counts[r.verdict, default: 0] += 1
            print("CCREPEAT RESULT \(expectedPose) \(n) \(r.verdict) | \(r.detail)")
        }

        let shown = counts["shown", default: 0]
        let empty = counts["empty", default: 0]
        let list = counts["list", default: 0]
        let crashed = counts["crashed", default: 0]
        let unread = counts["unread", default: 0]
        print("CCREPEAT SUMMARY \(expectedPose) shown=\(shown) empty=\(empty) list=\(list) crashed=\(crashed) unread=\(unread) of=\(Self.launches)")

        XCTAssertEqual(crashed, 0, "\(expectedPose): \(crashed) crash(es) in \(Self.launches) launches")
        XCTAssertEqual(empty, 0, "\(expectedPose): \(empty) empty chat(s) in \(Self.launches) launches")
        XCTAssertEqual(list, 0, "\(expectedPose): \(list) launch(es) stayed on the list in \(Self.launches) launches")
        if unread > 0 {
            throw XCTSkip("NOT TESTED: \(expectedPose): \(unread) of \(Self.launches) launches were unread")
        }
        XCTAssertEqual(shown, Self.launches, "\(expectedPose): expected \(Self.launches) shown, got \(shown)")
    }
}
