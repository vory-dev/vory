import CoreGraphics
import Foundation
import XCTest

/// Closed iPhone Duo toolbar button check (one launch):
/// Opens every page that carries its own toolbar button (Gateways, API Keys, Files, Projects, Sessions,
/// Scheduled Tasks, and Board) from More or Settings, prints the strip's items and each button's
/// identifier, label, frame, hittable state, and `glyph=yes/no` (read from the button's own screenshot),
/// and takes a picture of each page.
///
/// Then taps `gateways.add` on Gateways to verify the gateway form opens and Cancel closes it.
/// Designed to run identically with five tabs with More and with four tabs with Settings: with four tabs with
/// Settings, Gateways' empty circle reports `glyph=no`, proving the check can fail.
@MainActor
final class DuoPageButtonsUITests: XCTestCase {
    private var app: XCUIApplication!

    private struct PageSpec {
        let name: String
        let underSettings: Bool
        let rowIDs: [String]
        let buttonIDs: [String]
        let required: Bool
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func readStripRaw() -> String {
        let el = byID("debug.stripitems")
        guard el.exists, let raw = el.value as? String else { return "-" }
        return raw.replacingOccurrences(of: "\n", with: " ; ")
    }

    private func dragList(by dy: CGFloat, tag: String) {
        let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        from.press(forDuration: 0.08, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.25)
        pause(0.35)
    }

    private func scrollToTop(anchorIDs: [String]) {
        for _ in 0..<10 {
            if anchorIDs.contains(where: { byID($0).exists && byID($0).isHittable }) { return }
            dragList(by: 240, tag: "top")
        }
    }

    private func findAndTapRow(ids: [String], topAnchors: [String], pageName: String) -> Bool {
        scrollToTop(anchorIDs: topAnchors)
        let win = app.windows.firstMatch.frame
        let top = win.minY + 110
        let bottom = win.maxY - 90
        let mid = (top + bottom) / 2
        var lastY = CGFloat.nan
        for _ in 0..<20 {
            if let id = ids.first(where: { byID($0).exists }) {
                let row = byID(id)
                let f = row.frame
                if f.minY >= top, (f.maxY <= bottom || abs(f.midY - lastY) < 2), row.isHittable {
                    row.tap()
                    pause(1.2)
                    return true
                }
                lastY = f.midY
                dragList(by: max(-220, min(220, mid - f.midY)), tag: "align-\(pageName)")
            } else {
                dragList(by: -220, tag: "find-\(pageName)")
            }
        }
        if let id = ids.first(where: { byID($0).exists && byID($0).isHittable }) {
            byID(id).tap()
            pause(1.2)
            return true
        }
        return false
    }

    private func tapBack(waitFor anyOf: [String], stage: String) -> Bool {
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        let own = byID("page.back")
        if back.waitForExistence(timeout: 8), back.isHittable {
            back.tap()
        } else if own.exists, own.isHittable {
            own.tap()
        } else {
            let navFirst = app.navigationBars.buttons.element(boundBy: 0)
            guard navFirst.exists, navFirst.isHittable else { return false }
            navFirst.tap()
        }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if anyOf.contains(where: { byID($0).exists }) {
                pause(0.5)
                return true
            }
            pause(0.3)
        }
        return false
    }

    /// What a button is called in the strip's own overflow menu, where it has no identifier.
    private static let names = ["gateways.add": "Add gateway", "projects.new": "Add project", "cron.add": "Add scheduled task",
                                "board.options": "Board options", "board.new": "Add task", "sessions.options": "Options",
                                "files.home": "Home", "files.hidden": "Show hidden files", "files.upload": "Upload",
                                "env.add": "Add variable"]

    /// Opens the strip's overflow menu, reads whether `label` is in it, and closes it again.
    private func inOverflow(_ label: String) -> Bool {
        let more = byID("BottomOverflowBarButtonItem")
        guard more.exists, more.isHittable else { return false }
        let same = NSPredicate(format: "label == %@", label), before = app.buttons.matching(same).count
        more.tap(); pause(1)
        let found = app.buttons.matching(same).count > before
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.9)).tap(); pause(1)
        return found
    }

    /// Reports whether a button's frame lies in the closed Duo's vertical side strip or in the horizontal top bar,
    /// using the strip edge and frame captured once at the root.
    private func buttonPlace(_ frame: CGRect, stripEdge: String, stripFrame: CGRect) -> String {
        if stripEdge == "trailing" {
            return frame.midX >= stripFrame.minX - 6 ? "strip" : "topBar"
        }
        return frame.midX <= stripFrame.maxX + 6 ? "strip" : "topBar"
    }

    /// Polls `sideStrip()` briefly so a single unsteady layout read at launch does not trigger a false skip.
    private func pollSideStrip(timeout: TimeInterval = 5) -> SideStrip? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let strip = app.sideStrip() { return strip }
            pause(0.3)
        }
        return app.sideStrip()
    }

    /// Reports any failures already collected before skipping partway through the crawl.
    private func failCollectedThenSkip(_ failures: [String], checked: [String], reason: String) throws -> Never {
        if !failures.isEmpty {
            XCTFail("Closed Duo page toolbar buttons failed before skip (checked=\(checked.joined(separator: ","))): \(failures.joined(separator: "; "))")
        }
        throw XCTSkip(reason)
    }

    private func inspectPage(
        name: String,
        buttonIDs: [String],
        stripEdge: String,
        stripFrame: CGRect,
        failures: inout [String],
        failOnMissingGlyph: Bool,
        allowOverflow: Bool = false
    ) {
        pause(0.8)
        let stripRaw = readStripRaw()
        print("PAGEBTN STRIP \(name) | \(stripRaw)")
        _ = DuoTestHelpers.capturePicture(self, name: "pagebtn-\(name)", app: app, includeAllScreens: false)

        for id in buttonIDs {
            let btn = byID(id)
            let exists = btn.waitForExistence(timeout: 6)
            if !exists, let name2 = Self.names[id], inOverflow(name2) {
                let more = byID("BottomOverflowBarButtonItem")
                let morePlace = more.exists ? buttonPlace(more.frame, stripEdge: stripEdge, stripFrame: stripFrame) : "missing"
                print("PAGEBTN \(name) id=\(id) place=overflow overflow=yes overflowButton=\(morePlace) label='\(name2)'")
                if failOnMissingGlyph && !allowOverflow {
                    failures.append("\(name): button '\(id)' landed in overflow instead of strip")
                } else if failOnMissingGlyph && morePlace != "strip" {
                    failures.append("\(name): overflow button for '\(id)' stood in \(morePlace) instead of strip")
                }
                continue
            }
            guard exists else {
                print("PAGEBTN \(name) id=\(id) place=missing exists=no label='' frame=(0,0,0,0) hittable=no glyph=no spread=0")
                if failOnMissingGlyph {
                    failures.append("\(name): button '\(id)' missing")
                }
                continue
            }
            let f = btn.frame
            let hit = btn.isHittable
            let place = buttonPlace(f, stripEdge: stripEdge, stripFrame: stripFrame)
            let glyph = DuoTestHelpers.checkButtonGlyph(btn, test: self, name: "pagebtn-\(name)-\(id)")
            let frameStr = String(format: "(%.0f,%.0f,%.0f,%.0f)", Double(f.minX), Double(f.minY), Double(f.width), Double(f.height))
            print("PAGEBTN \(name) id=\(id) place=\(place) exists=yes label='\(btn.label)' frame=\(frameStr) hittable=\(hit ? "yes" : "no") glyph=\(glyph.hasGlyph ? "yes" : "no") spread=\(glyph.spread)")
            if failOnMissingGlyph && !glyph.hasGlyph {
                failures.append("\(name): button '\(id)' drew empty (glyph=no, spread=\(glyph.spread))")
            }
            if failOnMissingGlyph && place != "strip" {
                failures.append("\(name): button '\(id)' stood in \(place) instead of strip (frame=\(frameStr))")
            }
        }
    }

    func testClosedDuoPageToolbarButtons() throws {
        continueAfterFailure = true
        let e = ProcessInfo.processInfo.environment
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()

        let hasMock = !(e["HERMES_E2E_URL"] ?? "").isEmpty && !(e["HERMES_E2E_TOKEN"] ?? "").isEmpty
        var args: [String] = []
        if hasMock, let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"] {
            try DuoTestHelpers.countRequests(at: url)
            args += ["-vory-demo-gateway", url, token, "Workshop"]
        } else {
            args += ["-vory-demo"]
        }
        args += [
            "-companionPromptShown", "YES",
            "-launchTab", "settings",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-strip-finder",
        ]
        app.launchArguments = args
        app.launch()
        defer { app.terminate() }

        let rootLoaded = byID("more.row.gateways").waitForExistence(timeout: 30)
            || byID("settings.row.gateways").waitForExistence(timeout: 5)
        guard rootLoaded else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-no-root", app: app)
            throw XCTSkip("NOT TESTED: neither More nor Settings loaded")
        }
        pause(0.8)

        let win = app.windows.firstMatch.frame
        guard win.width > 0, win.width < 550, win.height > win.width, !byID("morph.bar").exists else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-wrong-pose", app: app)
            throw XCTSkip("NOT TESTED: requires closed iPhone Duo pose (got \(Int(win.width))x\(Int(win.height)))")
        }
        guard let strip = pollSideStrip(timeout: 5) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-no-strip", app: app)
            throw XCTSkip("NOT TESTED: closed Duo side strip could not be read within 5 s")
        }
        let stripEdge = strip.edge
        let stripFrame = strip.frame
        guard !stripFrame.isEmpty else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-empty-strip", app: app)
            throw XCTSkip("NOT TESTED: closed Duo side strip frame was empty at root")
        }
        let isMoreRoot = byID("more.row.gateways").exists
        print("PAGEBTN POSE closed window \(Int(win.width))x\(Int(win.height)) strip=\(strip.readout) stripFrame=\(stripFrame) mode=\(hasMock ? "mock" : "demo") root=\(isMoreRoot ? "more" : "settings")")

        var failures: [String] = []
        var checked: [String] = []

        // Top anchors for the last tab's root (More with five tabs, Settings with four).
        let rootAnchors = isMoreRoot ? ["more.row.gateways", "more.row.settings"] : ["settings.row.gateways", "settings.row.more"]

        // 1. Gateways and Status (required; also verify Add button opens form and Cancel closes it).
        let openedGateways = findAndTapRow(ids: ["more.row.gateways", "settings.row.gateways"], topAnchors: rootAnchors, pageName: "gateways")
        guard openedGateways else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-no-gateways", app: app)
            throw XCTSkip("NOT TESTED: Gateways row could not be opened")
        }
        inspectPage(name: "gateways", buttonIDs: ["gateways.add"], stripEdge: stripEdge, stripFrame: stripFrame, failures: &failures, failOnMissingGlyph: true)
        checked.append("gateways")

        let addGatewayBtn = byID("gateways.add")
        if addGatewayBtn.exists && addGatewayBtn.isHittable {
            addGatewayBtn.tap()
            let nameField = app.textFields["gateway.name"].firstMatch
            let openedForm = nameField.waitForExistence(timeout: 10)
            print("PAGEBTN gateways formOpened=\(openedForm ? "yes" : "no")")
            if !openedForm {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-gateways-form-missing", app: app)
                failures.append("gateways: tapping gateways.add did not open gateway form")
            } else {
                let cancel = app.buttons["Cancel"].firstMatch
                if cancel.waitForExistence(timeout: 5) && cancel.isHittable {
                    cancel.tap()
                    let closedForm = nameField.waitForNonExistence(timeout: 8)
                    print("PAGEBTN gateways formClosed=\(closedForm ? "yes" : "no")")
                    if !closedForm {
                        failures.append("gateways: Cancel did not dismiss gateway form")
                    }
                } else {
                    failures.append("gateways: Cancel button missing in gateway form")
                }
            }
        } else {
            failures.append("gateways: gateways.add not hittable for tap check")
        }
        guard tapBack(waitFor: rootAnchors, stage: "gateways") else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-back-gateways", app: app)
            try failCollectedThenSkip(failures, checked: checked, reason: "NOT TESTED: Back from Gateways did not return to root")
        }

        // 2. Pages directly on More (five tabs with More) or under Settings / More (four tabs with Settings):
        //    Projects, Scheduled Tasks, Board, Sessions, Files.
        let workPages: [PageSpec] = [
            PageSpec(name: "projects", underSettings: false, rowIDs: ["settings.row.projects"], buttonIDs: ["projects.new"], required: true),
            PageSpec(name: "cron", underSettings: false, rowIDs: ["settings.row.cron"], buttonIDs: ["cron.add"], required: true),
            PageSpec(name: "board", underSettings: false, rowIDs: ["settings.row.kanban"], buttonIDs: ["board.options", "board.new"], required: true),
            PageSpec(name: "sessions", underSettings: false, rowIDs: ["settings.row.sessions"], buttonIDs: ["sessions.options"], required: true),
            PageSpec(name: "files", underSettings: false, rowIDs: ["settings.row.files"], buttonIDs: ["files.home", "files.hidden", "files.upload"], required: true),
        ]

        // With four tabs with Settings (Settings root), work pages live under Settings › More if `settings.row.more` exists.
        var enteredMoreUnderSettings = false
        if !isMoreRoot && byID("settings.row.more").exists {
            if findAndTapRow(ids: ["settings.row.more"], topAnchors: rootAnchors, pageName: "more-under-settings") {
                enteredMoreUnderSettings = true
            }
        }
        let workAnchors = enteredMoreUnderSettings ? ["settings.row.projects", "settings.row.cron"] : rootAnchors

        var skippedRows: [String] = []
        for spec in workPages {
            if findAndTapRow(ids: spec.rowIDs, topAnchors: workAnchors, pageName: spec.name) {
                inspectPage(
                    name: spec.name,
                    buttonIDs: spec.buttonIDs,
                    stripEdge: stripEdge,
                    stripFrame: stripFrame,
                    failures: &failures,
                    failOnMissingGlyph: spec.required,
                    allowOverflow: spec.buttonIDs.count > 2
                )
                checked.append(spec.name)
                if !tapBack(waitFor: spec.rowIDs + workAnchors, stage: spec.name) {
                    DuoTestHelpers.captureFailureDiagnostics(self, tag: "pagebtn-back-\(spec.name)", app: app)
                    try failCollectedThenSkip(failures, checked: checked, reason: "NOT TESTED: Back from \(spec.name) failed")
                }
            } else {
                print("PAGEBTN \(spec.name) skipped (row not present)")
                skippedRows.append(spec.name)
            }
        }
        if enteredMoreUnderSettings {
            _ = tapBack(waitFor: rootAnchors, stage: "more-under-settings")
        }

        // 3. API Keys & Environment (under Settings; with five tabs with More, step into More › Settings first).
        //    In demo mode `env.add` is intentionally hidden (`!model.isInDemo`), so fail on missing glyph only with mock.
        var enteredSettings = false
        if isMoreRoot {
            if findAndTapRow(ids: ["more.row.settings"], topAnchors: rootAnchors, pageName: "settings") {
                enteredSettings = true
            } else {
                print("PAGEBTN settings skipped (more.row.settings not present)")
                skippedRows.append("settings")
            }
        }
        let settingsAnchors = ["settings.row.gateways", "settings.row.model", "settings.row.env"]
        if !isMoreRoot || enteredSettings {
            if findAndTapRow(ids: ["settings.row.env"], topAnchors: settingsAnchors, pageName: "env") {
                inspectPage(name: "env", buttonIDs: ["env.add"], stripEdge: stripEdge, stripFrame: stripFrame, failures: &failures, failOnMissingGlyph: hasMock)
                checked.append("env")
                _ = tapBack(waitFor: ["settings.row.env"] + settingsAnchors, stage: "env")
            } else {
                print("PAGEBTN env skipped (settings.row.env not present)")
                skippedRows.append("env")
            }
        }

        print("PAGEBTN DONE checked=\(checked.joined(separator: ",")) skipped=\(skippedRows.joined(separator: ",")) failures=\(failures.count)")
        XCTAssertTrue(failures.isEmpty, "Closed Duo page toolbar buttons failed: \(failures.joined(separator: "; "))")
        if !skippedRows.isEmpty {
            throw XCTSkip("NOT TESTED: skipped rows not present: \(skippedRows.joined(separator: ", "))")
        }
    }
}
