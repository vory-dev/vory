import XCTest

/// #783: a scheduled task that runs several times a day reads as words on Settings > Scheduled Tasks, and the list's
/// row shows the whole of it, on further lines, never cut. On the in-app demo: the task is made with the list's +, its
/// Custom cron line typed into the form. The list's accessibility audit then fails only on an issue lying on that row.
/// Skips unless the demo's bundle is given.
@MainActor
final class ScheduleRow783UITests: XCTestCase {
    private var app: XCUIApplication!

    /// Six times a day: long enough to need a second line on a phone's row.
    private let line = "0 6,9,12,15,18,21 * * *"
    private let words = "Daily at 6:00 AM, 9:00 AM, 12:00 PM, 3:00 PM, 6:00 PM and 9:00 PM"
    private let taskName = "Six checks a day"

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// Two frames that are the same element's, within a point.
    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func launch(_ look: String) throws {
        guard let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("HERMES_E2E_BUNDLE not set") }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "settings", "-restore.openChat", "none",
                               "-colorSchemePreference", look]
        app.launch()
    }

    /// One drag up the window's middle, held at its end so the list doesn't fling.
    private func drag(up: Bool) {
        let w = app.windows.firstMatch
        let (from, to) = up ? (0.75, 0.3) : (0.3, 0.75)
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Settings' or More's row `id`, scrolled to clear of the tab bar and opened.
    private func openSettingsRow(_ id: String) {
        let row = any("settings.row.\(id)")
        XCTAssertTrue(any("settings.row.gateways").waitForExistence(timeout: 20), "no Settings rows")
        XCTAssertTrue(app.goToPage(with: id), "no More page")
        let limit = app.windows.firstMatch.frame.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) { drag(up: true); pause(0.5) }
        XCTAssertTrue(row.exists && row.isHittable, "no \(id) row on Settings")
        row.tap(); pause(1.5)
    }

    /// A pushed page's own control: in the phone's bar by its id, else in the page's navigation bar by its label.
    private func control(_ id: String, _ label: String) -> XCUIElement {
        let inBar = any(id)
        return inBar.waitForExistence(timeout: 5) ? inBar : app.navigationBars.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func testASeveralTimesADayScheduleReadsWholeOnTheList() throws {
        continueAfterFailure = true
        for look in ["light", "dark"] {
            try launch(look)
            openSettingsRow("cron")
            let plus = control("cron.add", "Add scheduled task")
            XCTAssertTrue(plus.waitForExistence(timeout: 10) && plus.isHittable, "\(look): Scheduled Tasks has no +")
            plus.tap()
            XCTAssertTrue(app.navigationBars["New Task"].waitForExistence(timeout: 5), "\(look): the + did not open New Task")

            let field = any("cron.new.name")
            XCTAssertTrue(field.waitForExistence(timeout: 5), "\(look): no Name field")
            field.tap(); field.typeText(taskName)
            // Repeats: the form's own picker, its Custom cron choice.
            let repeats = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Repeats'")).firstMatch
            XCTAssertTrue(repeats.waitForExistence(timeout: 5), "\(look): no Repeats picker")
            repeats.tap(); pause(0.8)
            let custom = app.buttons["Custom cron"].firstMatch
            XCTAssertTrue(custom.waitForExistence(timeout: 5), "\(look): no Custom cron choice")
            custom.tap(); pause(0.8)
            let cron = app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", "min hour day month weekday", "min hour day month weekday")).firstMatch
            XCTAssertTrue(cron.waitForExistence(timeout: 5), "\(look): no cron line field")
            cron.tap(); cron.typeText(line)
            XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 5), "\(look): the form doesn't read the line as words")
            let prompt = any("cron.new.prompt")
            XCTAssertTrue(prompt.waitForExistence(timeout: 5), "\(look): no prompt")
            prompt.tap(); prompt.typeText("Check the disks.")
            let addButton = any("cron.new.add")
            XCTAssertTrue(addButton.isEnabled, "\(look): Add stays off with a schedule and a prompt")
            addButton.tap()

            // The list's row: its name, and the whole schedule in words, on more than one line.
            let title = app.staticTexts[taskName].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), "\(look): the new task is not in the list")
            pause(1)
            let schedule = app.staticTexts[words].firstMatch
            XCTAssertTrue(schedule.exists, "\(look): the row doesn't hold the schedule's words")
            // A caption line is about 16 pt high; cut to one line, the text's box stays there.
            print("ROW783 \(look) name \(title.frame) schedule \(schedule.frame)")
            XCTAssertGreaterThanOrEqual(schedule.frame.height, 28, "\(look): the schedule stands on one line (cut): \(schedule.frame)")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "schedule783-list-\(look)"; shot.lifetime = .keepAlways; add(shot)

            // The list's audit, every issue printed. It fails only on an issue whose element is one of the row's two texts,
            // the task's name or its schedule (each by its words, at its frame); both wrap now, never cut. The gate's three
            // types and clipped text are judged there; contrast is printed, not judged (the caption is the system's own
            // secondary style, a known "nearly passed").
            let judged: XCUIAccessibilityAuditType = [.sufficientElementDescription, .hitRegion, .elementDetection, .textClipped]
            let scheduleFrame = schedule.frame, titleFrame = title.frame, words = self.words, taskName = self.taskName
            var flagged: [String] = []
            try app.performAccessibilityAudit { issue in
                let el = issue.element
                let text = "\(issue.auditType) '\(issue.compactDescription)' id '\(el?.identifier ?? "")' label '\(el?.label ?? "")' frame \(el.map { "\($0.frame)" } ?? "-")"
                let isSchedule = el.map { $0.label == words && Self.same($0.frame, scheduleFrame) } ?? false
                let isName = el.map { $0.label == taskName && Self.same($0.frame, titleFrame) } ?? false
                print("AUDIT783 \(look) \(isSchedule ? "schedule" : isName ? "name" : "other") \(text)")
                if (isSchedule || isName) && !issue.auditType.intersection(judged).isEmpty { flagged.append(text) }
                return true
            }
            print("AUDIT783 \(look) done, \(flagged.count) on the row's texts")
            XCTAssertTrue(flagged.isEmpty, "\(look): the audit flags the row's name or schedule: \(flagged)")
            app.terminate()
        }
    }
}
