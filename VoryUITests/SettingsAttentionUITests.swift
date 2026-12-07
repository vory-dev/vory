import CoreGraphics
import Foundation
import XCTest

/// #824: the top of Settings says why its tab's badge is lit. Against the mock started with `--companion 1.0.39` (an
/// older Companion on the gateway, its update served; HERMES_E2E_URL, HERMES_E2E_TOKEN, HERMES_E2E_BUNDLE): the
/// Companion page's own check finds the update, and back on Settings the "Companion update available" row shows at the
/// top. The test notes that the row was there, then runs the accessibility audit on Settings with it showing. A finding
/// on the row fails; every other finding is noted. The restart row needs a gateway that answers "Restart required",
/// which the mock does not serve, so its reasons are covered by SettingsAttentionTests only.
/// Notes are XCTContext activities (SETTINGS, AUDIT), so the log shows each event happened, not only that nothing failed.
@MainActor
final class SettingsAttentionUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private static func note(_ line: String) { XCTContext.runActivity(named: line) { _ in } }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let e = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return e }
            pause(0.3)
        }
        return nil
    }

    /// A list row below the fold does not exist to the test until it is scrolled to.
    private func scrolledTo(_ query: XCUIElementQuery, swipes: Int = 8, up: Bool = true) -> XCUIElement? {
        var found = hittable(query, timeout: 5)
        var n = 0
        while found == nil, n < swipes {
            if up { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
            n += 1
            found = hittable(query, timeout: 2)
        }
        return found
    }

    private var attentionRow: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "settings.attention.companionUpdate") }

    func testTheCompanionUpdateRowShowsAndPassesTheAudit() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("needs the mock started with --companion 1.0.39 (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-colorSchemePreference", "light"]
        app.launch()
        if hittable(app.buttons.matching(identifier: "settings.row.companion"), timeout: 5) == nil,
           let tab = hittable(app.buttons.matching(identifier: "tab.settings"), timeout: 20) {
            tab.tap()
        }
        Self.note("SETTINGS before the Companion page: the attention row \(attentionRow.firstMatch.exists ? "showed" : "did not show")")

        // The Companion page checks the gateway's Companion and sets the app's flag when its check lands; it must stay
        // open until then, since leaving it cancels the check. Its Software Update row then carries a "1 waiting" badge.
        guard let companion = scrolledTo(app.buttons.matching(identifier: "settings.row.companion")) else { return XCTFail("no Companion row in Settings") }
        companion.tap()
        let waiting = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'Software Update' AND label CONTAINS 'waiting'"))
        guard scrolledTo(waiting, swipes: 4) != nil else {
            return XCTFail("no update waiting on the Companion page: is the mock started with --companion 1.0.39?")
        }
        Self.note("SETTINGS the Companion page found the update")

        // Back to Settings. On a wide window the list may still be beside the page, with the row already showing.
        if hittable(attentionRow, timeout: 3) == nil {
            let back = app.descendants(matching: .any).matching(identifier: "page.back").firstMatch
            if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
            pause(1.5)
        }
        guard let row = scrolledTo(attentionRow, swipes: 6, up: false) else {
            return XCTFail("no \"Companion update available\" row at the top of Settings")
        }
        Self.note("SETTINGS the Companion row showed: '\(row.label)' at \(row.frame)")

        var issues = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            issues += 1
            let id = issue.element?.identifier ?? "", label = issue.element?.label ?? "", frame = issue.element?.frame ?? .zero
            if id.hasPrefix("settings.attention.") || label.contains("Companion update available") || label.contains("Open Software Update") {
                Self.note("AUDIT settings FAIL \(issue.auditType) '\(id)' '\(label)' \(frame) \(issue.compactDescription)")
                return false
            }
            Self.note("AUDIT settings noted \(issue.auditType) '\(id)' '\(label)' \(frame) \(issue.compactDescription)")
            return true
        }
        Self.note("AUDIT settings done, \(issues) findings")
    }
}
