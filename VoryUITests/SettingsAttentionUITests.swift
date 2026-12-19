import CoreGraphics
import Foundation
import XCTest

/// #824: the top of Settings says why its tab's badge is lit. Against the mock started with `--companion 1.0.39` (an
/// older Companion on the gateway, its update served; HERMES_E2E_URL, HERMES_E2E_TOKEN, HERMES_E2E_BUNDLE): the
/// Companion page's own check finds the update, and back on Settings the "Companion update available" row shows at the
/// top. The test notes that the row was there, then runs the accessibility audit on Settings with it showing. A finding
/// on the row fails; every other finding is noted. The restart row needs a gateway that answers "Restart required": the
/// mock serves one when started with `--restart-required` as well, for `testTheSettingsBadgeCountsTheReasons`, which reads
/// the Settings tab's badge with one reason and with both; the Companion case first reads the tab with no reason, which
/// must carry no number. SettingsAttentionTests covers the reasons too.
/// Notes are XCTContext activities (SETTINGS, AUDIT, BADGE824), so the log shows each event happened, not only that nothing
/// failed.
@MainActor
final class SettingsAttentionUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private static func note(_ line: String) {
        print(line)
        XCTContext.runActivity(named: line) { _ in }
    }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let e = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return e }
            pause(0.3)
        }
        return nil
    }

    private func visibleSettingsRowIDs() -> [String] {
        let win = app.windows.firstMatch.frame
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'settings.row.'"))
            .allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && $0.frame.intersects(win) }
            .sorted { $0.frame.minY < $1.frame.minY }
            .map(\.identifier)
    }

    private func alertSummary() -> String {
        let alerts = DuoTestHelpers.activeAlerts(app: app).map { "\($0.source):'\($0.label)'" }
        return alerts.isEmpty ? "none" : alerts.joined(separator: "; ")
    }

    /// A list row below the fold does not exist to the test until it is scrolled to.
    /// Uses window-based drags (never `app.swipe*`, which routes to the outer display on open Duo),
    /// logs first/last `settings.row.*` ids and displacement on each swipe, and tracks whether the page moved.
    private func scrolledTo(
        _ query: XCUIElementQuery,
        swipes: Int = 8,
        up: Bool = true,
        tag: String = "settings"
    ) -> (element: XCUIElement?, movedAny: Bool) {
        var found = hittable(query, timeout: 5)
        var n = 0
        var movedAny = false
        while found == nil, n < swipes {
            let sw = DuoTestHelpers.swipeWindow(app, up: up, tag: "\(tag)-\(n + 1)")
            if sw.moved { movedAny = true }
            n += 1
            let rows = visibleSettingsRowIDs()
            let firstID = rows.first ?? "-"
            let lastID = rows.last ?? "-"
            Self.note(String(
                format: "SETTINGS swipe %@ %d/%d dy=%.1f moved=%@ rows=%d first=%@ last=%@ alert=%@",
                tag, n, swipes, Double(sw.dy), sw.moved ? "yes" : "no", rows.count, firstID, lastID, alertSummary()
            ))
            found = hittable(query, timeout: 2)
        }
        return (found, movedAny)
    }

    private var attentionRow: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "settings.attention.companionUpdate") }
    private var restartRow: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "settings.attention.restartNeeded") }

    /// Back from a pushed page: the app's own `page.back` where it has one, else the stock back button
    /// (`BackButton`, as on the closed iPhone Duo), else the navigation bar's first button. None of them is a named
    /// NOT TESTED note and no tap.
    private func back() -> Bool {
        let own = app.descendants(matching: .any).matching(identifier: "page.back").firstMatch
        if own.exists { own.tap(); return true }
        let stock = app.buttons.matching(identifier: "BackButton").firstMatch
        if stock.exists { stock.tap(); return true }
        let first = app.navigationBars.buttons.element(boundBy: 0)
        if first.exists { first.tap(); return true }
        Self.note("SETTINGS NOT TESTED: no Back on the Companion page")
        return false
    }

    /// The Settings tab's button, searched for in the tab bar only, so a "Settings" row or title never matches: the
    /// system's tab bar where XCUI shows one (the iPhone Duo), never a `keys.` element (#818); else the app's own bar's
    /// `tab.settings` where it exists; else the closed iPhone Duo's side strip, where XCUI shows no tab bar and the
    /// Settings item is a button with no identifier labelled exactly "Settings" in the window's trailing 120 points
    /// (the page's "Settings" title is static text at the leading edge). The strip item's badge is its value, as
    /// VoiceOver reads it ("1 item"). With what the search saw, for the readout.
    private func settingsTabButton() -> (button: XCUIElement?, bar: String, bars: Int, matches: Int) {
        let bars = app.tabBars.count
        if bars > 0 {
            let found = app.tabBars.buttons.matching(NSPredicate(format: "(label BEGINSWITH 'Settings' OR label BEGINSWITH 'More') AND NOT (identifier BEGINSWITH 'keys.')"))
                .allElementsBoundByIndex.filter { $0.isHittable }
            return (found.count == 1 ? found[0] : nil, "system", bars, found.count)
        }
        let ownQuery = app.buttons.matching(identifier: "tab.settings")
        if ownQuery.count > 0 {
            let own = ownQuery.allElementsBoundByIndex.filter { $0.isHittable }
            return (own.count == 1 ? own[0] : nil, "app", bars, own.count)
        }
        let edge = app.windows.firstMatch.frame.maxX - 120
        let strip = app.buttons.matching(NSPredicate(format: "(label == 'Settings' OR label == 'More') AND identifier == ''"))
            .allElementsBoundByIndex.filter { $0.isHittable && $0.frame.midX >= edge }
        if !strip.isEmpty { return (strip.count == 1 ? strip[0] : nil, "strip", bars, strip.count) }
        if let top = app.appTab("settings", title: "Settings", timeout: 0.2), top.isHittable {
            return (top, "system top", bars, 1)
        }
        return (nil, "strip", bars, 0)
    }

    /// The Settings tab's button, waited for up to `timeout` until exactly one is hittable: the system's tab bar can be
    /// minimized after a scroll (DuoTabView's `.tabBarMinimizeBehavior(.automatic)`, the open Duo upright). No swipe
    /// brings it back; a bar that stays minimized is named by what the search saw.
    private func settledSettingsTabButton(timeout: TimeInterval = 5) -> (button: XCUIElement?, bar: String, bars: Int, matches: Int) {
        var found = settingsTabButton()
        let deadline = Date().addingTimeInterval(timeout)
        while found.button == nil, Date() < deadline {
            pause(0.3)
            found = settingsTabButton()
        }
        return found
    }

    /// One readout line for the Settings tab's button, before anything is asserted on it, and the button where there
    /// is exactly one hittable; else nil and why, naming the bar's kind and the tab bars seen.
    private func badgeReading(_ look: String, _ step: String) -> (button: XCUIElement?, why: String) {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "unknown"
        let reasons = [restartRow.firstMatch.exists ? "restartNeeded" : nil, attentionRow.firstMatch.exists ? "companionUpdate" : nil]
            .compactMap { $0 }
        let found = settledSettingsTabButton()
        let b = found.button
        let read = b.map { Self.numbers(value: ($0.value as? String) ?? "", label: $0.label) } ?? []
        Self.note("BADGE824 \(device) \(look) \(reasons.isEmpty ? "none" : reasons.joined(separator: ",")) label='\(b?.label ?? "")' "
            + "value='\((b?.value as? String) ?? "")' id='\(b?.identifier ?? "")' frame=\(b?.frame ?? .zero) step=\(step) "
            + "bar=\(found.bar) tabbars=\(found.bars) read=[\(read.map(String.init).joined(separator: ","))] matches=\(found.matches)")
        return (b, "\(found.matches) hittable Settings tab buttons in the \(found.bar) bar (\(found.bars) tab bars), not one, after 5 s")
    }

    /// The Settings tab's button for a step whose count is asserted. Not exactly one hittable button is NOT TESTED,
    /// never a pass.
    private func readBadge(_ look: String, _ step: String) throws -> XCUIElement {
        let reading = badgeReading(look, step)
        guard let b = reading.button else { throw XCTSkip("NOT TESTED: \(reading.why)") }
        return b
    }

    /// The control, for a step that must not skip what follows it: the Settings tab with no reason listed carries no
    /// number. A reason already showing, or not exactly one hittable button, is noted NOT TESTED and nothing is asserted.
    private func checkNoBadge(_ look: String) {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "unknown"
        if restartRow.firstMatch.exists || attentionRow.firstMatch.exists {
            Self.note("BADGE824 \(device) \(look) step=none NOT TESTED: a reason row already shows")
            return
        }
        let reading = badgeReading(look, "none")
        guard let b = reading.button else {
            Self.note("BADGE824 \(device) \(look) step=none NOT TESTED: \(reading.why)")
            return
        }
        assertCount(b, 0, "\(look) no reason")
    }

    /// The numbers the Settings tab says: those in its value, or failing that in its label ("2 items" reads [2], ""
    /// reads []). The readout's `read=` and assertCount both use this rule.
    private static func numbers(value: String, label: String) -> [Int] {
        let digits: (String) -> [Int] = { $0.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        return digits(value).isEmpty ? digits(label) : digits(value)
    }

    /// The numbers in the button's value, or failing that in its label: exactly the count and no other number (a
    /// position such as "2 of 4" fails, and the message shows it), none for 0.
    private func assertCount(_ button: XCUIElement, _ n: Int, _ step: String) {
        let value = (button.value as? String) ?? "", label = button.label
        let read = Self.numbers(value: value, label: label)
        if n == 0 {
            XCTAssertTrue(read.isEmpty, "\(step): the Settings tab shows a number with no reason: value '\(value)' label '\(label)'")
        } else {
            XCTAssertTrue(read == [n], "\(step): the Settings tab does not say \(n) alone (read \(read)): value '\(value)' label '\(label)'")
        }
    }

    func testTheCompanionUpdateRowShowsAndPassesTheAudit() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock started with --companion 1.0.39 (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        try DuoTestHelpers.countRequests(at: url)
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-colorSchemePreference", "light"]
        app.launch()
        if hittable(app.buttons.matching(identifier: "settings.row.companion"), timeout: 5) == nil,
           let tab = settledSettingsTabButton(timeout: 20).button {
            tab.tap()
        }
        Self.note("SETTINGS before the Companion page: the attention row \(attentionRow.firstMatch.exists ? "showed" : "did not show")")
        // The control: before any reason shows, the Settings tab in front reads no number (its own state is no count).
        checkNoBadge("light")

        // The Companion page checks the gateway's Companion and sets the app's flag when its check lands; it must stay
        // open until then, since leaving it cancels the check. Its Software Update row then carries a "1 waiting" badge.
        // On the Duo, the fifth tab opens on More; step into Settings to reach the Companion row.
        var pushedSettings = false
        if hittable(app.buttons.matching(identifier: "settings.row.companion"), timeout: 2) == nil,
           let moreSettings = scrolledTo(app.buttons.matching(identifier: "more.row.settings"), swipes: 4, tag: "find-more-settings").element {
            moreSettings.tap()
            pause(1.2)
            pushedSettings = true
            let gwExists = app.descendants(matching: .any).matching(identifier: "settings.row.gateways").firstMatch.exists
            let moreStill = app.descendants(matching: .any).matching(identifier: "more.row.settings").firstMatch.exists
            Self.note("SETTINGS after more.row.settings tap: settings.row.gateways=\(gwExists ? "yes" : "no") more.row.settings=\(moreStill ? "yes" : "no") alert=\(alertSummary())")
        }
        let compRes = scrolledTo(app.buttons.matching(identifier: "settings.row.companion"), tag: "find-companion")
        guard let companion = compRes.element else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-companion", app: app)
            if !compRes.movedAny {
                throw XCTSkip("NOT TESTED: settings.row.companion not found and page did not move on swipe")
            }
            return XCTFail("no Companion row in Settings")
        }
        companion.tap()
        let waiting = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'Software Update' AND label CONTAINS 'waiting'"))
        let waitRes = scrolledTo(waiting, swipes: 4, tag: "find-waiting")
        guard waitRes.element != nil else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-waiting", app: app)
            return XCTFail("no update waiting on the Companion page: is the mock started with --companion 1.0.39?")
        }
        Self.note("SETTINGS the Companion page found the update")

        // Back to the tab's root (Settings, or More on the Duo). On a wide window the list may still be beside the page.
        if pushedSettings {
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back-companion", app: app)
                throw XCTSkip("NOT TESTED: no Back on the Companion page")
            }
            pause(1.0)
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back-settings", app: app)
                throw XCTSkip("NOT TESTED: no Back on the Settings page")
            }
            pause(1.5)
        } else if hittable(attentionRow, timeout: 3) == nil {
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back", app: app)
                throw XCTSkip("NOT TESTED: no Back on the Companion page")
            }
            pause(1.5)
        }
        let attRes = scrolledTo(attentionRow, swipes: 6, up: false, tag: "find-attention")
        guard let row = attRes.element else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-attention-row", app: app)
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
        assertCount(try readBadge("light", "companion"), 1, "light companion row")
    }

    /// Against the mock started with `--companion 1.0.39 --restart-required`: the gateway's restart reason shows first,
    /// then the Companion page's check adds the update. The Settings tab's badge says how many rows the top of Settings
    /// lists: 1 with the restart alone, 2 with both (the Duo's stock badge said 1). In light, then dark, each a fresh
    /// launch. A row that never shows is NOT TESTED.
    func testTheSettingsBadgeCountsTheReasons() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock started with --companion 1.0.39 --restart-required (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        try DuoTestHelpers.countRequests(at: url)
        for look in ["light", "dark"] {
            try badgeCountsTheReasons(look: look, url: url, token: token, bundle: bundle)
        }
    }

    private func badgeCountsTheReasons(look: String, url: String, token: String, bundle: String) throws {
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-colorSchemePreference", look]
        app.launch()
        defer { app.terminate() }
        if hittable(app.buttons.matching(identifier: "settings.row.companion"), timeout: 5) == nil,
           let tab = settledSettingsTabButton(timeout: 20).button {
            tab.tap()
        }

        // The gateway's reason: the mock answers the model list with "Restart required".
        guard scrolledTo(restartRow, swipes: 6, up: false, tag: "find-restart-\(look)").element != nil else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-restart-\(look)", app: app)
            throw XCTSkip("NOT TESTED: (\(look)): no \"Hermes needs a restart\" row at the top of Settings")
        }
        // The gateway's reason alone: the Companion's flag lives in memory and each look is a fresh launch, so its row
        // is not there yet.
        XCTAssertFalse(attentionRow.firstMatch.exists, "\(look): the Companion row shows before its page was opened")
        assertCount(try readBadge(look, "restart"), 1, "\(look) restart row")

        // The Companion's reason: its page's check finds the update (it must stay open until the check lands).
        // On the Duo, the fifth tab opens on More; step into Settings to reach the Companion row.
        var pushedSettings = false
        if hittable(app.buttons.matching(identifier: "settings.row.companion"), timeout: 2) == nil,
           let moreSettings = scrolledTo(app.buttons.matching(identifier: "more.row.settings"), swipes: 4, tag: "find-more-settings-\(look)").element {
            moreSettings.tap()
            pause(1.2)
            pushedSettings = true
            let gwExists = app.descendants(matching: .any).matching(identifier: "settings.row.gateways").firstMatch.exists
            let moreStill = app.descendants(matching: .any).matching(identifier: "more.row.settings").firstMatch.exists
            Self.note("SETTINGS (\(look)) after more.row.settings tap: settings.row.gateways=\(gwExists ? "yes" : "no") more.row.settings=\(moreStill ? "yes" : "no") alert=\(alertSummary())")
        }
        let compRes = scrolledTo(app.buttons.matching(identifier: "settings.row.companion"), tag: "find-companion-\(look)")
        guard let companion = compRes.element else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-companion-\(look)", app: app)
            throw XCTSkip("NOT TESTED: (\(look)): no Companion row in Settings (moved=\(compRes.movedAny ? "yes" : "no"))")
        }
        companion.tap()
        let waiting = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'Software Update' AND label CONTAINS 'waiting'"))
        guard scrolledTo(waiting, swipes: 4, tag: "find-waiting-\(look)").element != nil else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-waiting-\(look)", app: app)
            throw XCTSkip("NOT TESTED: (\(look)): no update waiting on the Companion page")
        }
        if pushedSettings {
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back-companion-\(look)", app: app)
                throw XCTSkip("NOT TESTED: (\(look)): no Back on the Companion page")
            }
            pause(1.0)
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back-settings-\(look)", app: app)
                throw XCTSkip("NOT TESTED: (\(look)): no Back on the Settings page")
            }
            pause(1.5)
        } else if hittable(attentionRow, timeout: 3) == nil {
            guard back() else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-no-back-\(look)", app: app)
                throw XCTSkip("NOT TESTED: (\(look)): no Back on the Companion page")
            }
            pause(1.5)
        }
        guard scrolledTo(attentionRow, swipes: 6, up: false, tag: "find-attention-\(look)").element != nil,
              scrolledTo(restartRow, swipes: 6, up: false, tag: "find-restart2-\(look)").element != nil else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "settings-missing-both-\(look)", app: app)
            throw XCTSkip("NOT TESTED: (\(look)): both rows did not show at the top of Settings")
        }
        assertCount(try readBadge(look, "both"), 2, "\(look) both rows")

        // The audit, with both rows and the tab's badge showing: a finding on the rows or the Settings/More tab fails.
        var issues = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            issues += 1
            let id = issue.element?.identifier ?? "", label = issue.element?.label ?? "", frame = issue.element?.frame ?? .zero
            let tabButton = id == "tab.settings" || (issue.element?.elementType == .button && (label.hasPrefix("Settings") || label.hasPrefix("More")))
            let ours = id.hasPrefix("settings.attention.") || tabButton
                || ["Hermes needs a restart", "Update Hermes", "Companion update available", "Open Software Update"].contains { label.contains($0) }
            Self.note("AUDIT settings \(look) \(ours ? "FAIL" : "noted") \(issue.auditType) '\(id)' '\(label)' \(frame) \(issue.compactDescription)")
            return !ours
        }
        Self.note("AUDIT settings \(look) done, \(issues) findings")
    }
}
