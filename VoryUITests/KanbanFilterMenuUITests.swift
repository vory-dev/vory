import XCTest

/// The Chats filter menu's "Kanban chats" switch (#838): the menu passes the accessibility audit with it in, and a flip
/// shows in the menu the next time it opens. In the demo: what the list asks for with the switch off is KanbanChatsTests'.
///
/// The switch's state is read from the menu as it stands, never set at launch: a launch argument under its key would
/// stand over the switch's own write, and the list would take the old value back.
@MainActor
final class KanbanFilterMenuUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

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

    private func hittable(_ query: XCUIElementQuery) -> XCUIElement? {
        query.allElementsBoundByIndex.first { $0.exists && $0.isHittable && !$0.frame.isEmpty }
    }

    /// The bar's button that opens the filters: the View menu with Apple's bars (its Filter row opens the filters), else
    /// the filter menu itself. Nil when neither comes in `timeout`.
    private func filterButton(timeout: TimeInterval) -> (button: XCUIElement, id: String)? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for id in ["chats.view", "chats.filters"] {
                if let b = hittable(app.buttons.matching(identifier: id)) { return (b, id) }
            }
            pause(0.25)
        } while Date() < end
        return nil
    }

    /// "Kanban chats" in the open menu, once it's there: the menu's item itself (a button, else a switch), whose state is
    /// read, before any text inside it.
    private func kanbanItem(timeout: TimeInterval) -> XCUIElement? {
        let label = NSPredicate(format: "label == 'Kanban chats'")
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for query in [app.buttons.matching(label), app.switches.matching(label), app.descendants(matching: .any).matching(label)] {
                if let item = hittable(query) { return item }
            }
            pause(0.25)
        } while Date() < end
        return nil
    }

    /// Opens the filters and gives back their "Kanban chats" item, or fails NOT TESTED naming the step that didn't come.
    private func openKanbanItem(step: String) throws -> XCUIElement {
        let (button, id) = try XCTUnwrap(filterButton(timeout: 30), "NOT TESTED: \(step): no Chats filter button (chats.view or chats.filters)")
        button.tap()
        print("KANBAN_MENU \(step): opened \(id)")
        if id == "chats.view" {
            // With Apple's bars the filters are the View menu's Filter row, a menu of its own.
            // Not the bar's own button, which is called "Filter" too.
            let named = NSPredicate(format: "identifier == 'chats.filters' OR (label == 'Filter' AND identifier != 'chats.view')")
            let end = Date().addingTimeInterval(10)
            var filterRow: XCUIElement?
            repeat {
                filterRow = hittable(app.buttons.matching(named)) ?? hittable(app.descendants(matching: .any).matching(named))
                if filterRow == nil { pause(0.25) }
            } while filterRow == nil && Date() < end
            let found = try XCTUnwrap(filterRow, "NOT TESTED: \(step): the View menu has no Filter row")
            found.tap()
            print("KANBAN_MENU \(step): opened the Filter row")
        }
        let item = try XCTUnwrap(kanbanItem(timeout: 10), "NOT TESTED: \(step): no \"Kanban chats\" in the filters")
        print("KANBAN_MENU \(step): found \"Kanban chats\" at \(item.frame)")
        return item
    }

    /// Whether the menu shows the switch on: its checkmark is the selected trait, or a value that says so.
    private func shownOn(_ item: XCUIElement, step: String) -> Bool {
        let value = item.value.map { "\($0)" } ?? "nil"
        let on = item.isSelected || ["1", "on", "true", "checked", "selected"].contains(value.lowercased())
        print("KANBAN_STATE \(step): on=\(on) selected=\(item.isSelected) value=\(value)")
        return on
    }

    func testKanbanChatsSwitchPassesTheAuditAndShowsAFlip() throws {
        launch()
        defer { app.terminate() }

        let item = try openKanbanItem(step: "first")
        let before = shownOn(item, step: "before")

        // The gate's three types; any issue fails, on the menu or behind it.
        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let el = issue.element
            issues.append("'\(issue.compactDescription)' type=\(issue.auditType.rawValue) id='\(el?.identifier ?? "")' label='\(el?.label ?? "")' frame=\(el.map { "\($0.frame)" } ?? "none")")
            return true
        }
        for issue in issues { print("KANBAN_AUDIT_ISSUE \(issue)") }
        print("KANBAN_AUDIT issues=\(issues.count)")
        XCTAssertTrue(issues.isEmpty, "The accessibility audit flagged the open filter menu: \(issues)")

        item.tap()
        pause(1.0)
        let afterFlip = try openKanbanItem(step: "after the flip")
        let flipped = shownOn(afterFlip, step: "after the flip")
        XCTAssertNotEqual(flipped, before, "The menu doesn't show the flip: \"Kanban chats\" reads on=\(flipped), as before it")
        print("KANBAN_FLIP shown=\(flipped != before) from on=\(before) to on=\(flipped)")

        // Back as it was, from the menu the read above left open (the bar's button is under it), and read once more.
        print("KANBAN_MENU put back: \"Kanban chats\" in the menu that's open, at \(afterFlip.frame)")
        afterFlip.tap()
        pause(1.0)
        let back = shownOn(try openKanbanItem(step: "after putting back"), step: "after putting back")
        XCTAssertEqual(back, before, "\"Kanban chats\" didn't go back: reads on=\(back), was on=\(before)")
        print("KANBAN_BACK restored=\(back == before) on=\(back)")
    }
}
