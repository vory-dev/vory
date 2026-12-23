import UIKit
import XCTest

/// UI tests for the bar-mounted context usage ring (`chat.context`), composer fallback on iPad
/// (`composer.context`), and the rounded-card context usage panel (`context.panel`) across
/// closed Duo, open/sideways Duo, standard iPhone, and iPad in light and dark appearance.
@MainActor
final class ContextRingPanelUITests: XCTestCase {
    private var app: XCUIApplication!

    private var look: String {
        ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var stockChatBack: XCUIElement {
        app.buttons.matching(identifier: "BackButton").firstMatch
    }

    private func elementText(_ id: String) -> String? {
        let el = byID(id)
        guard el.exists else { return nil }
        if !el.label.isEmpty { return el.label }
        return el.value as? String
    }

    private func formatRect(_ r: CGRect) -> String {
        String(format: "(%.1f,%.1f,%.1f,%.1f)", r.minX, r.minY, r.width, r.height)
    }

    private func attachStill(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchDemo(
        look: String,
        geometryProbe: Bool = true,
        sizeCategory: String? = nil
    ) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-vory-strip-finder",
            "-vory-ax-oracle",
        ]
        if geometryProbe {
            args.append("-vory-geometry-probe")
        }
        if let sizeCategory {
            args += ["-UIPreferredContentSizeCategoryName", sizeCategory]
        }
        app.launchArguments = args
        app.launch()
    }

    private func parseStripRange(geometry: String, windowFrame: CGRect) -> (minX: CGFloat, maxX: CGFloat)? {
        let onTrailing = geometry.contains("bar trailing")
        let onLeading = geometry.contains("bar leading")
        guard onTrailing || onLeading else { return nil }
        var leftInset: CGFloat = 0
        var rightInset: CGFloat = 0
        for token in geometry.split(separator: " ") {
            if token.hasPrefix("l"), let v = Double(token.dropFirst()) { leftInset = CGFloat(v) }
            if token.hasPrefix("r"), let v = Double(token.dropFirst()) { rightInset = CGFloat(v) }
        }
        let stripWidth = onTrailing ? rightInset : leftInset
        guard stripWidth >= 60 else { return nil }
        return onTrailing ? (windowFrame.maxX - stripWidth, windowFrame.maxX) : (windowFrame.minX, windowFrame.minX + stripWidth)
    }

    private func voiceOverStops() -> [(label: String, frame: CGRect)]? {
        let oracle = byID("debug.voiceover")
        guard oracle.waitForExistence(timeout: 5) else { return nil }
        return ((oracle.value as? String) ?? "").split(separator: "\n").compactMap { line in
            guard let bar = line.lastIndex(of: "|") else { return nil }
            let n = line[line.index(after: bar)...].split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { return nil }
            return (String(line[..<bar]), CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
        }
    }

    /// #818's hidden key holders must never be a VoiceOver stop: no "Pin or Unpin Chat", and no "New Chat" without size.
    private func assertHiddenKeysAreNoStops(stage: String) {
        guard let stops = voiceOverStops() else {
            XCTFail("\(stage): no VoiceOver oracle (debug.voiceover)")
            return
        }
        let leaked = stops.filter { $0.label == "Pin or Unpin Chat" || ($0.label == "New Chat" && ($0.frame.width < 1 || $0.frame.height < 1)) }
        print("CONTEXT_RING HIDDEN-KEYS \(stage) | stops=\(stops.count) leaked=\(leaked.count)")
        XCTAssertFalse(stops.isEmpty, "\(stage): the VoiceOver oracle listed no stops")
        XCTAssertTrue(leaked.isEmpty, "\(stage): a hidden key holder is a VoiceOver stop: \(leaked)")
    }

    private func waitGone(_ el: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !el.exists { return true }
            pause(0.1)
        }
        return !el.exists
    }

    private func openDemoChat() throws {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: No demo chat row found")
        }
        row.tap()
        let titlePill = byID("chat.titlePill")
        XCTAssertTrue(titlePill.waitForExistence(timeout: 20), "Demo chat header did not appear")
        pause(1.0)
    }

    private func assertContextRingLabel(_ ring: XCUIElement, stage: String) {
        XCTAssertTrue(
            ring.label.hasPrefix("Context ") && ring.label.hasSuffix(" percent used"),
            "\(stage): expected label 'Context N percent used', got '\(ring.label)'"
        )
    }

    private func assertPanelLoadedAndControls(
        stage: String,
        expectPopover: Bool,
        winFrame: CGRect,
        stripWidth: CGFloat = 0,
        exerciseRefresh: Bool = true,
        stockBar: Bool = false
    ) {
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "\(stage): context.panel did not open")
        pause(0.8)

        let close = app.buttons["context.close"].firstMatch
        let refresh = app.buttons["context.refresh"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5) && close.isHittable, "\(stage): context.close missing or not hittable")
        XCTAssertTrue(refresh.exists && refresh.isHittable, "\(stage): context.refresh missing or not hittable")
        XCTAssertFalse(byID("context.info").exists, "\(stage): Info button must not exist in context panel")
        XCTAssertFalse(byID("context.infoCard").exists, "\(stage): How context works card must not exist in context panel")

        if stockBar {
            // The iPad's More sheet: the system's own toolbar items, at the size the system gives them.
            assertStockItems(stage: stage, panel: panel, close: close, refresh: refresh)
        } else {
            XCTAssertGreaterThanOrEqual(close.frame.width, 43.5, "\(stage): close width too small \(formatRect(close.frame))")
            XCTAssertGreaterThanOrEqual(close.frame.height, 43.5, "\(stage): close height too small \(formatRect(close.frame))")
            XCTAssertGreaterThanOrEqual(refresh.frame.width, 43.5, "\(stage): refresh width too small \(formatRect(refresh.frame))")
            XCTAssertGreaterThanOrEqual(refresh.frame.height, 43.5, "\(stage): refresh height too small \(formatRect(refresh.frame))")
        }
        XCTAssertLessThan(close.frame.maxX, refresh.frame.minX, "\(stage): close should lead refresh")
        XCTAssertLessThanOrEqual(abs(close.frame.midY - refresh.frame.midY), 8, "\(stage): close and refresh misaligned")

        if expectPopover {
            XCTAssertLessThan(panel.frame.width, winFrame.width - 100, "\(stage): expected floating popover, got \(formatRect(panel.frame)) in \(formatRect(winFrame))")
            XCTAssertLessThanOrEqual(panel.frame.width, 384, "\(stage): popover wider than expected \(formatRect(panel.frame))")
        } else {
            // Closed Duo insets sheet content clear of the 84 pt trailing status/strip column.
            let usableWidth = winFrame.width - stripWidth
            let minSheetWidth = winFrame.width < 550 ? usableWidth - 32 : min(usableWidth - 32, 500)
            XCTAssertGreaterThanOrEqual(panel.frame.width, minSheetWidth, "\(stage): expected fitted sheet, got \(formatRect(panel.frame)) in \(formatRect(winFrame)) (strip \(Int(stripWidth)))")
            if winFrame.width < 550 {
                XCTAssertGreaterThanOrEqual(panel.frame.maxY, winFrame.maxY - 24, "\(stage): expected bottom-anchored sheet, got \(formatRect(panel.frame)) in \(formatRect(winFrame))")
                XCTAssertLessThanOrEqual(panel.frame.minX, 24, "\(stage): expected full-width sheet leading edge, got \(formatRect(panel.frame)) in \(formatRect(winFrame))")
            }
        }

        let summary = byID("context.summaryCard")
        let categories = byID("context.categoriesCard")
        let session = byID("context.sessionCard")
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "\(stage): context.summaryCard missing")
        XCTAssertTrue(categories.waitForExistence(timeout: 10), "\(stage): context.categoriesCard missing")
        XCTAssertTrue(session.exists, "\(stage): context.sessionCard missing")
        XCTAssertTrue(
            summary.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'tokens'")).firstMatch.exists,
            "\(stage): summary card missing token count"
        )
        XCTAssertTrue(
            categories.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'What fills it' OR label CONTAINS 'System prompt'")).firstMatch.exists,
            "\(stage): categories card missing breakdown content"
        )

        if exerciseRefresh {
            refresh.tap()
            pause(0.6)
            XCTAssertTrue(summary.exists && categories.exists, "\(stage): cards missing after refresh")
        }
    }

    private func closePanel(stage: String) {
        let close = app.buttons["context.close"].firstMatch
        XCTAssertTrue(close.exists && close.isHittable, "\(stage): context.close not hittable to dismiss")
        close.tap()
        XCTAssertTrue(waitGone(byID("context.panel"), timeout: 6), "\(stage): context.panel did not dismiss")
        pause(0.4)
    }

    private func openContextFromMoreMenu(stage: String) {
        let more = byID("chat.more")
        XCTAssertTrue(more.waitForExistence(timeout: 8) && more.isHittable, "\(stage): chat.more not hittable")
        more.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Context usage'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 6), "\(stage): Context usage missing from More menu")
        item.tap()
    }

    private static let sheetChromeTapSide: CGFloat = 48

    /// How far the stock bar's two items may differ in size: one point (two pixels on the iPad's 2x screen).
    private static let stockItemSlack: CGFloat = 1

    /// The iPad's More sheet: close and refresh are items of the panel's own navigation bar (the stock bar), the same
    /// size as each other within `stockItemSlack`. The size is the system's: printed, never fixed in the test.
    private func assertStockItems(stage: String, panel: XCUIElement, close: XCUIElement, refresh: XCUIElement) {
        let bar = panel.navigationBars.firstMatch
        XCTAssertTrue(bar.buttons["context.close"].exists, "\(stage): close isn't an item of the panel's stock bar")
        XCTAssertTrue(bar.buttons["context.refresh"].exists, "\(stage): refresh isn't an item of the panel's stock bar")
        let c = close.exists ? close.frame : .zero
        let r = refresh.exists ? refresh.frame : .zero
        print("CONTEXT_STOCK_SIZE \(stage) close \(String(format: "%.1fx%.1f", c.width, c.height)) refresh \(String(format: "%.1fx%.1f", r.width, r.height))")
        XCTAssertGreaterThan(c.width, 0, "\(stage): close has no size")
        XCTAssertGreaterThan(r.width, 0, "\(stage): refresh has no size")
        XCTAssertEqual(c.width, r.width, accuracy: Self.stockItemSlack, "\(stage): close and refresh widths differ (close \(formatRect(c)), refresh \(formatRect(r)))")
        XCTAssertEqual(c.height, r.height, accuracy: Self.stockItemSlack, "\(stage): close and refresh heights differ (close \(formatRect(c)), refresh \(formatRect(r)))")
    }

    private struct ScaledPanelBounds: Sendable {
        let panelFrame: CGRect
        let scale: CGFloat

        nonisolated func containsWithScaleSlack(_ frame: CGRect) -> Bool {
            let dx = frame.minX - panelFrame.minX
            let dy = frame.minY - panelFrame.minY
            let distance = (dx * dx + dy * dy).squareRoot()
            let slack = (1 - scale) * distance + 2
            return panelFrame.insetBy(dx: -slack, dy: -slack).contains(frame)
        }
    }

    private func measuredPanelScale(
        panelFrame: CGRect,
        winFrame: CGRect,
        closeFrame: CGRect,
        chromeSide: CGFloat = ContextRingPanelUITests.sheetChromeTapSide
    ) -> CGFloat? {
        let panelNarrower = winFrame.width > 0 && panelFrame.width > 0 && (winFrame.width - panelFrame.width) >= 12
        guard panelNarrower, closeFrame.width > 0, closeFrame.height > 0 else { return nil }
        let scale = closeFrame.width / chromeSide
        let heightScale = closeFrame.height / chromeSide
        guard scale > 0, scale < 0.99, heightScale < 0.99 else { return nil }
        return scale
    }

    private func auditElements(
        stage: String,
        ignoredScaledPanel: ScaledPanelBounds? = nil,
        panelBottomEdge: CGFloat? = nil,
        framelessContrastTouched: Bool = false,
        stockItemIDs: Set<String> = [],
        predicate: @escaping (XCUIElement?, String, String, CGRect?) -> Bool
    ) throws {
        var flagged: [String] = []
        var stockHitRegion: [String] = []
        // Frames of text inside a scaled sheet and the panel's own frame disagree by the scale,
        // growing with distance from the panel's origin. Ignore only .textClipped inside that
        // scale-derived margin; every other issue type, element, and unscaled presentation fails.
        try app.performAccessibilityAudit { issue in
            let el = issue.element
            let id = el?.identifier ?? ""
            let label = el?.label ?? ""
            let f = el?.frame
            // The stock bar's items, at the system's size: a hit-region line on either is its own failure.
            if issue.auditType == .hitRegion, stockItemIDs.contains(id) {
                let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' frame \(f.map { self.formatRect($0) } ?? "-")"
                print("CONTEXT_AUDIT \(stage) [STOCK-HIT] | \(line)")
                stockHitRegion.append(line)
                return true
            }
            if let scaledPanel = ignoredScaledPanel,
               issue.auditType == .textClipped,
               let frame = f,
               !frame.isEmpty,
               scaledPanel.containsWithScaleSlack(frame) {
                print("CONTEXT_AUDIT \(stage) [IGNORED-SCALE] | \(issue.auditType) '\(issue.compactDescription)' label '\(label)' frame \(self.formatRect(frame))")
                return true
            }
            // A row cut by the sheet's bottom edge sits under the system scroll edge effect, so its
            // contrast reads low until it is scrolled into view. Only .contrast on a row that crosses
            // that edge is skipped; rows wholly inside the panel are still checked.
            if let bottom = panelBottomEdge,
               issue.auditType == .contrast,
               let frame = f,
               !frame.isEmpty,
               frame.minY < bottom,
               frame.maxY > bottom {
                print("CONTEXT_AUDIT \(stage) [EDGE] | \(issue.auditType) '\(issue.compactDescription)' label '\(label)' frame \(self.formatRect(frame))")
                return true
            }
            // On the stock bar's sheet a contrast issue with no frame can't be placed, and could be the title: touched.
            if framelessContrastTouched, issue.auditType == .contrast, f.map({ $0.isEmpty }) ?? true {
                let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' frame -"
                print("CONTEXT_AUDIT \(stage) [TOUCHED] | \(line) (frameless contrast on the stock bar's sheet)")
                flagged.append(line)
                return true
            }
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' frame \(f.map { self.formatRect($0) } ?? "-")"
            let touched = predicate(el, id, label, f)
            print("CONTEXT_AUDIT \(stage) [\(touched ? "TOUCHED" : "OTHER")] | \(line)")
            if touched { flagged.append(line) }
            return true
        }
        XCTAssertTrue(flagged.isEmpty, "\(stage): accessibility audit flagged touched elements: \(flagged)")
        if !stockItemIDs.isEmpty {
            XCTAssertTrue(stockHitRegion.isEmpty, "\(stage): the stock bar's items drew hit-region lines: \(stockHitRegion)")
        }
    }

    /// `stockBar`: the panel is the iPad's regular-width More sheet, drawn under the system's inline title and toolbar
    /// items (at the system's own size); everywhere else it has the custom 48 pt header.
    private func auditPanel(stage: String, panel: XCUIElement, winFrame: CGRect, stockBar: Bool = false) throws {
        let panelFrame = panel.frame
        XCTAssertTrue(panel.exists && !panelFrame.isEmpty, "\(stage): context.panel missing or empty")
        let close = app.buttons["context.close"].firstMatch
        let closeFrame = close.exists ? close.frame : .zero
        let refresh = app.buttons["context.refresh"].firstMatch
        let refreshFrame = refresh.exists ? refresh.frame : .zero
        // The stock bar as a child of context.panel; on the custom paths there is none.
        let bar = panel.navigationBars.firstMatch
        XCTAssertEqual(bar.exists, stockBar, "\(stage): the panel's stock navigation bar \(bar.exists ? "is there" : "is missing"); expected \(stockBar ? "the stock bar" : "the custom header")")
        if stockBar {
            let title = bar.staticTexts["Context"].firstMatch
            XCTAssertTrue(title.exists, "\(stage): the stock title 'Context' isn't in the panel's navigation bar")
            XCTAssertTrue(panelFrame.insetBy(dx: -2, dy: -2).contains(title.frame), "\(stage): the stock title \(formatRect(title.frame)) is outside the panel \(formatRect(panelFrame))")
        }
        // On the stock bar the system sizes its own toolbar items, so close is no measure of a scale there.
        let scale = stockBar ? nil : measuredPanelScale(
            panelFrame: panelFrame,
            winFrame: winFrame,
            closeFrame: closeFrame
        )
        if stockBar {
            XCTAssertFalse(close.label.isEmpty, "\(stage): the stock close has no label")
            assertStockItems(stage: stage, panel: panel, close: close, refresh: refresh)
        }
        let scaleText = stockBar ? "-" : String(format: "%.4f", scale ?? (closeFrame.width > 0 ? closeFrame.width / Self.sheetChromeTapSide : 0))
        print("CONTEXT_FRAMES \(stage) panel \(formatRect(panelFrame)) close \(formatRect(closeFrame)) refresh \(formatRect(refreshFrame)) scale \(scaleText)")
        let scaledPanel = scale.map { ScaledPanelBounds(panelFrame: panelFrame, scale: $0) }
        let panelBounds = panelFrame.insetBy(dx: -2, dy: -2)
        try auditElements(
            stage: stage,
            ignoredScaledPanel: stockBar ? nil : scaledPanel,
            panelBottomEdge: panelFrame.maxY,
            framelessContrastTouched: stockBar,
            stockItemIDs: stockBar ? ["context.close", "context.refresh"] : []
        ) { _, id, label, frame in
            if id.hasPrefix("context.") { return true }
            if label == "Context" { return true }
            if let f = frame, !f.isEmpty, panelBounds.intersects(f) { return true }
            return false
        }
    }

    // MARK: - 1. Closed iPhone Duo side strip

    func testClosedDuoStripRingAndPanel() throws {
        let currentLook = look
        launchDemo(look: currentLook, geometryProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: No geometry.window readout")
        }
        XCTAssertFalse(byID("chat.context").exists, "Closed Duo Chats list must not show chat.context")
        try openDemoChat()

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            throw XCTSkip("NOT TESTED: Not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }
        let stripWidth = strip.maxX - strip.minX

        let back = stockChatBack
        let ring = byID("chat.context")
        let more = byID("chat.more")
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Closed Duo missing stock BackButton")
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "Closed Duo missing chat.context in strip")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "Closed Duo missing chat.more in strip")
        XCTAssertGreaterThanOrEqual(ring.frame.midX, strip.minX - 2, "chat.context must stand in side strip")
        XCTAssertGreaterThanOrEqual(more.frame.midX, strip.minX - 2, "chat.more must stand in side strip")
        XCTAssertLessThanOrEqual(back.frame.maxY, ring.frame.minY + 1, "Back must stand above chat.context")
        XCTAssertLessThanOrEqual(ring.frame.maxY, more.frame.minY + 1, "chat.context must stand above chat.more")
        assertContextRingLabel(ring, stage: "closed-duo-\(currentLook)")

        // Focusing the composer must not produce a duplicate composer.context ring on closed Duo.
        _ = app.focusComposer(timeout: 15)
        pause(0.5)
        XCTAssertFalse(byID("composer.context").exists, "Closed Duo must not show composer.context in message bar")
        attachStill("context-closed-duo-strip-\(currentLook)")

        // VoiceOver order: Back before Context ring before More.
        if let stops = voiceOverStops() {
            let bIdx = stops.firstIndex { $0.frame.midX >= strip.minX - 2 && ($0.label == "Back" || $0.label == "Chats") }
            let cIdx = stops.firstIndex { ($0.label.hasPrefix("Context ") && $0.label.hasSuffix(" percent used")) || $0.label == "Context not known yet" }
            let mIdx = stops.firstIndex { $0.label == "Chat options" }
            XCTAssertNotNil(bIdx, "closed-duo-\(currentLook): VoiceOver stops have no Back in the strip")
            XCTAssertNotNil(cIdx, "closed-duo-\(currentLook): VoiceOver stops have no Context ring")
            XCTAssertNotNil(mIdx, "closed-duo-\(currentLook): VoiceOver stops have no Chat options")
            if let bIdx, let cIdx, let mIdx {
                XCTAssertLessThan(bIdx, cIdx, "VoiceOver must read Back before Context ring")
                XCTAssertLessThan(cIdx, mIdx, "VoiceOver must read Context ring before Chat options")
            }
        } else {
            XCTFail("closed-duo-\(currentLook): no VoiceOver oracle (debug.voiceover)")
        }

        // Tap the strip ring -> fitted bottom sheet.
        XCTAssertTrue(ring.isHittable, "chat.context must be hittable in closed Duo strip")
        ring.tap()
        assertPanelLoadedAndControls(stage: "closed-duo-ring-\(currentLook)", expectPopover: false, winFrame: winFrame, stripWidth: stripWidth)
        attachStill("context-closed-duo-panel-\(currentLook)")
        closePanel(stage: "closed-duo-ring-\(currentLook)")

        // More > Context usage -> same panel as a sheet.
        openContextFromMoreMenu(stage: "closed-duo-menu-\(currentLook)")
        assertPanelLoadedAndControls(stage: "closed-duo-menu-\(currentLook)", expectPopover: false, winFrame: winFrame, stripWidth: stripWidth, exerciseRefresh: false)
        closePanel(stage: "closed-duo-menu-\(currentLook)")
        assertHiddenKeysAreNoStops(stage: "closed-duo-\(currentLook)")

        // More > New Chat switches cleanly to the new chat (DemoGateway returns 9% usage on
        // session.create/session.usage; nil-usage ring hiding is covered in unit tests).
        more.tap()
        // The More menu's New Chat, never the strip's compose (chats.new) or a hidden key holder (keys.*, #818).
        let newChatItem = app.buttons.matching(NSPredicate(format: "label == 'New Chat' AND identifier != 'chats.new' AND NOT (identifier BEGINSWITH 'keys.')")).firstMatch
        XCTAssertTrue(newChatItem.waitForExistence(timeout: 5), "Closed Duo More menu missing New Chat")
        XCTAssertGreaterThan(newChatItem.frame.width, 1, "Closed Duo: the New Chat picked has no size: \(formatRect(newChatItem.frame))")
        newChatItem.tap()
        let newChatTitle = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'New chat'")).firstMatch
        XCTAssertTrue(newChatTitle.waitForExistence(timeout: 10), "Closed Duo did not switch to New chat")
        XCTAssertTrue(byID("chat.more").exists, "chat.more must remain in strip after New Chat")
    }

    // MARK: - 2. Open Duo upright and sideways/book

    /// Runs in whatever pose the simulator starts in (the test cannot pose the simulator itself)
    /// and skips with a plain reason whenever the window is not in an open or sideways Duo pose.
    func testOpenAndSidewaysDuoRingAndPanel() throws {
        let currentLook = look
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("NOT TESTED: Simulator is not an iPhone Duo in an open or sideways pose (non-phone idiom)")
        }
        launchDemo(look: currentLook, geometryProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: No geometry.window readout; cannot verify open or sideways Duo pose")
        }
        pause(0.5)
        let win = app.windows.firstMatch
        guard win.exists else {
            throw XCTSkip("NOT TESTED: No application window available; cannot verify open or sideways Duo pose")
        }
        let winFrame = win.frame
        guard winFrame.width > 0, winFrame.height > 0 else {
            throw XCTSkip("NOT TESTED: Window frame did not settle (\(Int(winFrame.width))x\(Int(winFrame.height))); cannot verify open or sideways Duo pose")
        }
        let geoText = elementText("geometry.window") ?? ""
        let strip = parseStripRange(geometry: geoText, windowFrame: winFrame)
        let isClosedDuo = strip != nil && winFrame.width < 550 && winFrame.height > winFrame.width
        let isSidewaysDuo = strip != nil && winFrame.width > winFrame.height
        let isOpenUprightDuo = strip == nil && winFrame.width >= 600 && winFrame.width < 720 && winFrame.height > winFrame.width
        print("CONTEXT_RING POSE open-or-sideways-\(currentLook) | window=\(Int(winFrame.width))x\(Int(winFrame.height)) geometry='\(geoText)'")
        guard isSidewaysDuo || isOpenUprightDuo else {
            if isClosedDuo {
                throw XCTSkip("NOT TESTED: Simulator is in closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height))), not an open or sideways Duo pose")
            }
            throw XCTSkip("NOT TESTED: Simulator is not in an open or sideways Duo pose (got \(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        try openDemoChat()
        let ring = byID("chat.context")
        let more = byID("chat.more")
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "Open/sideways Duo missing chat.context")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "Open/sideways Duo missing chat.more")
        assertContextRingLabel(ring, stage: isSidewaysDuo ? "side-duo-\(currentLook)" : "open-duo-\(currentLook)")

        if let strip, isSidewaysDuo {
            XCTAssertGreaterThanOrEqual(ring.frame.midX, strip.minX - 2, "Sideways Duo chat.context must sit in vertical strip")
            XCTAssertLessThanOrEqual(ring.frame.maxY, more.frame.minY + 1, "Sideways Duo chat.context must sit above chat.more")
        } else {
            XCTAssertLessThan(ring.frame.minY, 150, "Open Duo upright chat.context must sit in top bar")
            XCTAssertLessThanOrEqual(ring.frame.maxX, more.frame.minX + 4, "Open Duo upright chat.context must sit left of chat.more")
            XCTAssertLessThanOrEqual(abs(ring.frame.midY - more.frame.midY), 6, "Open Duo upright ring and More must align")
        }

        _ = app.focusComposer(timeout: 15)
        pause(0.5)
        XCTAssertFalse(byID("composer.context").exists, "Open/sideways Duo must not show composer.context")
        attachStill("context-\(isSidewaysDuo ? "side" : "open")-duo-bar-\(currentLook)")

        ring.tap()
        assertPanelLoadedAndControls(
            stage: "\(isSidewaysDuo ? "side" : "open")-duo-ring-\(currentLook)",
            expectPopover: true,
            winFrame: winFrame
        )
        attachStill("context-\(isSidewaysDuo ? "side" : "open")-duo-panel-\(currentLook)")
        closePanel(stage: "\(isSidewaysDuo ? "side" : "open")-duo-ring-\(currentLook)")

        openContextFromMoreMenu(stage: "\(isSidewaysDuo ? "side" : "open")-duo-menu-\(currentLook)")
        assertPanelLoadedAndControls(
            stage: "\(isSidewaysDuo ? "side" : "open")-duo-menu-\(currentLook)",
            expectPopover: false,
            winFrame: winFrame,
            stripWidth: strip.map { $0.maxX - $0.minX } ?? 0,
            exerciseRefresh: false
        )
        closePanel(stage: "\(isSidewaysDuo ? "side" : "open")-duo-menu-\(currentLook)")
    }

    // MARK: - 3. Standard iPhone (17 Pro) top bar

    func testStandardPhoneTopBarRingAndPanel() throws {
        let currentLook = look
        launchDemo(look: currentLook, geometryProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: No geometry.window readout")
        }
        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        guard geoText.contains("bar bottom"), winFrame.width < 550 else {
            throw XCTSkip("NOT TESTED: Not standard iPhone pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        XCTAssertFalse(byID("chat.context").exists, "17 Pro Chats list must not show chat.context")
        try openDemoChat()

        let back = try XCTUnwrap(app.appBack(timeout: 10), "17 Pro missing Back button")
        let titlePill = byID("chat.titlePill")
        let ring = byID("chat.context")
        let more = byID("chat.more")
        XCTAssertTrue(back.exists, "17 Pro missing Back button")
        XCTAssertTrue(titlePill.waitForExistence(timeout: 10), "17 Pro missing chat.titlePill")
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "17 Pro missing chat.context in top bar")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "17 Pro missing chat.more in top bar")
        XCTAssertLessThan(ring.frame.minY, 150, "17 Pro chat.context must sit in top bar")
        XCTAssertGreaterThanOrEqual(ring.frame.width, 43.5, "17 Pro chat.context tap width must be >= 44 pt")
        XCTAssertGreaterThanOrEqual(ring.frame.height, 43.5, "17 Pro chat.context tap height must be >= 44 pt")
        XCTAssertLessThanOrEqual(ring.frame.maxX, more.frame.minX + 2, "17 Pro chat.context must sit left of chat.more in shared capsule")
        XCTAssertLessThanOrEqual(abs(ring.frame.midY - more.frame.midY), 4, "17 Pro chat.context and chat.more must share top row")
        let titleCenterOffset = abs(titlePill.frame.midX - winFrame.midX)
        print("CONTEXT_RING TITLE_CENTER 17pro-\(currentLook) | pill=\(formatRect(titlePill.frame)) winMidX=\(String(format: "%.1f", winFrame.midX)) offset=\(String(format: "%.2f", titleCenterOffset))")
        if app.hasStockBars {
            XCTAssertLessThan(titlePill.frame.minY, 150, "17 Pro stock chat.titlePill must sit in top bar (\(formatRect(titlePill.frame)))")
            XCTAssertGreaterThanOrEqual(titlePill.frame.width, 60, "17 Pro stock chat.titlePill collapsed (\(formatRect(titlePill.frame)))")
            XCTAssertLessThanOrEqual(back.frame.maxX, titlePill.frame.minX + 2, "17 Pro stock Back overlaps chat.titlePill (\(formatRect(back.frame)) vs \(formatRect(titlePill.frame)))")
            XCTAssertLessThanOrEqual(titlePill.frame.maxX, ring.frame.minX + 2, "17 Pro stock chat.titlePill overlaps chat.context (\(formatRect(titlePill.frame)) vs \(formatRect(ring.frame)))")
            XCTAssertLessThanOrEqual(abs(titlePill.frame.midY - more.frame.midY), 6, "17 Pro stock chat.titlePill and chat.more must share top row")
        } else {
            XCTAssertLessThanOrEqual(
                titleCenterOffset,
                1.0,
                "17 Pro chat.titlePill center offset \(String(format: "%.2f", titleCenterOffset)) pt exceeds 1 pt (\(formatRect(titlePill.frame)) in \(formatRect(winFrame)))"
            )
        }
        assertContextRingLabel(ring, stage: "17pro-\(currentLook)")

        // Focusing composer must not show composer.context on standard iPhone.
        _ = app.focusComposer(timeout: 15)
        pause(0.5)
        XCTAssertFalse(byID("composer.context").exists, "17 Pro must not show composer.context in message bar")
        attachStill("context-17pro-bar-\(currentLook)")

        ring.tap()
        assertPanelLoadedAndControls(stage: "17pro-ring-\(currentLook)", expectPopover: false, winFrame: winFrame)
        attachStill("context-17pro-panel-\(currentLook)")
        closePanel(stage: "17pro-ring-\(currentLook)")

        openContextFromMoreMenu(stage: "17pro-menu-\(currentLook)")
        assertPanelLoadedAndControls(stage: "17pro-menu-\(currentLook)", expectPopover: false, winFrame: winFrame, exerciseRefresh: false)
        closePanel(stage: "17pro-menu-\(currentLook)")
        assertHiddenKeysAreNoStops(stage: "17pro-\(currentLook)")

        // More > New Chat updates the morph bar to the new chat (DemoGateway returns 9% usage on
        // session.create/session.usage; nil-usage ring hiding is covered in unit tests).
        more.tap()
        // The More menu's New Chat, never the strip's compose (chats.new) or a hidden key holder (keys.*, #818).
        let newChatItem = app.buttons.matching(NSPredicate(format: "label == 'New Chat' AND identifier != 'chats.new' AND NOT (identifier BEGINSWITH 'keys.')")).firstMatch
        XCTAssertTrue(newChatItem.waitForExistence(timeout: 5), "17 Pro More menu missing New Chat")
        XCTAssertGreaterThan(newChatItem.frame.width, 1, "17 Pro: the New Chat picked has no size: \(formatRect(newChatItem.frame))")
        newChatItem.tap()
        let newChatTitle = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'New chat'")).firstMatch
        XCTAssertTrue(newChatTitle.waitForExistence(timeout: 10), "17 Pro morph bar did not switch to New chat")
        pause(0.5)
        let newChatCenterOffset = abs(newChatTitle.frame.midX - winFrame.midX)
        print("CONTEXT_RING TITLE_CENTER 17pro-newchat-\(currentLook) | pill=\(formatRect(newChatTitle.frame)) winMidX=\(String(format: "%.1f", winFrame.midX)) offset=\(String(format: "%.2f", newChatCenterOffset))")
        if app.hasStockBars {
            let newMore = byID("chat.more")
            let newRing = byID("chat.context")
            // The demo gives a new chat 9% usage, so its ring is there: no falling back to chat.more for the trailing edge.
            XCTAssertTrue(newMore.waitForExistence(timeout: 5), "17 Pro New chat missing chat.more in top bar")
            XCTAssertTrue(newRing.waitForExistence(timeout: 5) && !newRing.frame.isEmpty, "17 Pro New chat missing chat.context in top bar")
            let newBack = try XCTUnwrap(app.appBack(timeout: 5), "17 Pro New chat missing stock Back button")
            XCTAssertLessThan(newChatTitle.frame.minY, 150, "17 Pro New chat stock titlePill must sit in top bar (\(formatRect(newChatTitle.frame)))")
            XCTAssertGreaterThanOrEqual(newChatTitle.frame.width, 60, "17 Pro New chat stock titlePill collapsed (\(formatRect(newChatTitle.frame)))")
            XCTAssertLessThanOrEqual(newBack.frame.maxX, newChatTitle.frame.minX + 2, "17 Pro New chat stock Back overlaps titlePill")
            XCTAssertLessThanOrEqual(newChatTitle.frame.maxX, newRing.frame.minX + 2, "17 Pro New chat stock titlePill overlaps chat.context (\(formatRect(newChatTitle.frame)) vs \(formatRect(newRing.frame)))")
            XCTAssertLessThanOrEqual(abs(newChatTitle.frame.midY - newMore.frame.midY), 6, "17 Pro New chat stock titlePill and chat.more must share top row")
            XCTAssertLessThanOrEqual(abs(newRing.frame.midY - newMore.frame.midY), 4, "17 Pro New chat chat.context and chat.more must share top row")
        } else {
            XCTAssertLessThanOrEqual(
                newChatCenterOffset,
                1.0,
                "17 Pro New chat titlePill center offset \(String(format: "%.2f", newChatCenterOffset)) pt exceeds 1 pt (\(formatRect(newChatTitle.frame)) in \(formatRect(winFrame)))"
            )
        }
        XCTAssertTrue(byID("chat.more").exists, "17 Pro chat.more must remain after New Chat")
    }

    // MARK: - 4. iPad keeps ring in message bar and opens floating popover

    func testIPadComposerRingPopoverAndNoCollapse() throws {
        let currentLook = look
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("NOT TESTED: iPad-only test")
        }
        launchDemo(look: currentLook, geometryProbe: true)
        defer { app.terminate() }

        try openDemoChat()
        let winFrame = app.windows.firstMatch.frame
        let composer = app.focusComposer(timeout: 20)
        XCTAssertTrue(composer.exists, "iPad composer did not focus")
        pause(0.6)

        let ring = app.buttons["composer.context"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 15), "iPad must keep composer.context in message bar")
        XCTAssertFalse(byID("chat.context").exists, "iPad must not move ring to chat.context")
        assertContextRingLabel(ring, stage: "ipad-\(currentLook)")

        ring.tap()
        assertPanelLoadedAndControls(stage: "ipad-ring-\(currentLook)", expectPopover: true, winFrame: winFrame)
        XCTAssertFalse(byID("composer.pill").exists, "iPad composer must not collapse to pill under open context popover")
        attachStill("context-ipad-panel-\(currentLook)")
        closePanel(stage: "ipad-ring-\(currentLook)")

        openContextFromMoreMenu(stage: "ipad-menu-\(currentLook)")
        assertPanelLoadedAndControls(stage: "ipad-menu-\(currentLook)", expectPopover: false, winFrame: winFrame, stockBar: true)
        closePanel(stage: "ipad-menu-\(currentLook)")
    }

    /// A note the runner reads from xcodebuild's log (an XCTContext activity), so the log shows each step happened.
    private static func note(_ line: String) { XCTContext.runActivity(named: line) { _ in } }

    private func fieldValue(_ field: XCUIElement) -> String { (field.value as? String) ?? "" }

    /// iPad: the composer's hardware keys reach the field while the ring's popover is open, and the composer never
    /// collapses under it. The keys go to the app, not the field, so no tap on the field closes the popover first.
    /// Up then a typed letter must land before the end of a message that wraps onto several lines (the caret moved). A
    /// hardware Return is pressed and what it did is noted; the simulator has not been seen to deliver one, so the runner
    /// judges that note.
    func testIPadComposerKeysWorkWithTheContextPopoverOpen() throws {
        let currentLook = look
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            XCTFail("iPad-only test run on another device")
            return
        }
        launchDemo(look: currentLook, geometryProbe: false)
        defer { app.terminate() }

        try openDemoChat()
        let field = app.focusComposer(timeout: 20)
        XCTAssertTrue(field.exists, "iPad composer did not focus")
        // About 270 characters with no new line in it: several lines in the composer on any iPad, and nothing typed
        // here can send it.
        let emptyHeight = field.frame.height
        field.typeText(String(repeating: "the export job reads every row twice before it writes ", count: 5))
        let typed = fieldValue(field)
        XCTAssertGreaterThan(typed.count, 200, "the field took too little of the message: '\(typed)'")
        XCTAssertGreaterThan(field.frame.height, emptyHeight + 20, "the message didn't wrap onto more lines")

        let ring = app.buttons["composer.context"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 15), "iPad must keep composer.context in message bar")
        ring.tap()
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "the context popover did not open")
        pause(0.6)
        Self.note("KEYS popover open over the composer, field holds \(typed.count) characters")

        app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        pause(0.4)
        app.typeText("Q")
        pause(0.4)
        let afterUp = fieldValue(field)
        XCTAssertEqual(afterUp.count, typed.count + 1, "Up then Q with the popover open: '\(afterUp)'")
        XCTAssertFalse(afterUp.hasSuffix("Q"), "Up didn't move the caret with the popover open: Q went at the end")
        XCTAssertFalse(byID("composer.pill").exists, "the composer collapsed to its pill under the popover")
        Self.note("KEYS arrows with the popover open: Q landed before the end, popover \(panel.exists ? "still open" : "closed")")

        let before = fieldValue(field)
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        pause(1.5)
        let after = fieldValue(field)
        if after.isEmpty {
            Self.note("KEYS return delivered: the message was sent")
        } else if after.count == before.count + 1 {
            Self.note("KEYS return delivered: a new line in the field")
        } else if after == before {
            Self.note("KEYS return not delivered: the field is unchanged")
        } else {
            XCTFail("a hardware Return changed the field unexpectedly: '\(before)' to '\(after)'")
        }
        XCTAssertFalse(byID("composer.pill").exists, "the composer collapsed to its pill after Return")
        Self.note("KEYS done in \(currentLook)")
    }

    /// The Duo, in whatever pose the runner set (closed on the strip, or open upright): Return in the composer does
    /// what the composer says it does (sends, or a new line), and the composer's own ring never shows while the field
    /// is focused or typed into. Not a Duo pose fails, never skips.
    func testDuoComposerSurfaceKeepsReturnWithoutTheComposerRing() throws {
        let currentLook = look
        launchDemo(look: currentLook, geometryProbe: true)
        defer { app.terminate() }

        XCTAssertTrue(byID("geometry.window").waitForExistence(timeout: 30), "no geometry.window readout")
        try openDemoChat()
        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        let closed = winFrame.width < 550 && parseStripRange(geometry: geoText, windowFrame: winFrame) != nil
        let upright = abs(winFrame.width - 669) < 2 && abs(winFrame.height - 951) < 2
        guard closed || upright else {
            XCTFail("not a Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
            return
        }
        let pose = closed ? "closed" : "upright"

        let field = app.focusComposer(timeout: 20)
        XCTAssertTrue(field.exists, "the Duo composer did not focus")
        pause(0.5)
        XCTAssertFalse(byID("composer.context").exists, "\(pose) Duo shows composer.context with the field focused")
        field.typeText("a quick check")
        pause(0.3)
        XCTAssertFalse(byID("composer.context").exists, "\(pose) Duo shows composer.context while typing")
        let before = fieldValue(field)
        XCTAssertEqual(before, "a quick check", "the field took the words as '\(before)'")

        let replies = app.descendants(matching: .any).matching(identifier: "thread.row.user")
        let rowsBefore = replies.count
        field.typeText("\n")
        pause(1.5)
        let after = fieldValue(field)
        if after.isEmpty {
            XCTAssertGreaterThan(replies.count, rowsBefore, "Return emptied the field but no message row came")
            Self.note("DUOKEYS \(pose) return sent the message")
        } else {
            XCTAssertEqual(after, before + "\n", "Return neither sent nor added a new line: '\(after)'")
            Self.note("DUOKEYS \(pose) return added a new line")
        }
        XCTAssertFalse(byID("composer.context").exists, "\(pose) Duo shows composer.context after Return")
        Self.note("DUOKEYS done \(pose) in \(currentLook)")
    }

    // MARK: - 5. Accessibility audit of touched screens (light & dark, no geometry probe)

    func testContextAccessibilityAudit() throws {
        let currentLook = look
        launchDemo(look: currentLook, geometryProbe: false)
        defer { app.terminate() }

        try openDemoChat()
        let winFrame = app.windows.firstMatch.frame
        XCTAssertFalse(byID("geometry.window").exists, "DEBUG geometry.window must be absent during audit")
        XCTAssertFalse(byID("geometry.regions").exists, "DEBUG geometry.regions must be absent during audit")

        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let ring: XCUIElement
        if isPad {
            _ = app.focusComposer(timeout: 20)
            pause(0.5)
            ring = app.buttons["composer.context"].firstMatch
        } else {
            ring = byID("chat.context")
        }
        XCTAssertTrue(ring.waitForExistence(timeout: 15), "Context ring missing before audit")

        let touchedBarIDs: Set<String> = ["BackButton", "chat.back", "chat.context", "chat.more", "composer.context"]
        let ringFrame = ring.frame
        try auditElements(stage: "chat-\(currentLook)") { _, id, label, frame in
            if touchedBarIDs.contains(id) { return true }
            if label.hasPrefix("Context ") && label.hasSuffix(" percent used") { return true }
            if label == "Context not known yet" { return true }
            if let f = frame, !f.isEmpty, ringFrame.insetBy(dx: -2, dy: -2).contains(f) { return true }
            return false
        }

        ring.tap()
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Context panel did not open for audit")
        pause(0.8)
        attachStill("context-audit-panel-\(currentLook)")

        try auditPanel(stage: "panel-ring-\(currentLook)", panel: panel, winFrame: winFrame)
        closePanel(stage: "audit-ring-\(currentLook)")

        openContextFromMoreMenu(stage: "audit-menu-\(currentLook)")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Context sheet from More menu did not open for audit")
        pause(0.8)
        try auditPanel(stage: "panel-menu-\(currentLook)", panel: panel, winFrame: winFrame, stockBar: isPad)
        closePanel(stage: "audit-menu-\(currentLook)")
    }

    // MARK: - 6. Accessibility XXXL Dynamic Type

    func testContextPanelAtAccessibilityXXXL() throws {
        launchDemo(look: "light", geometryProbe: false, sizeCategory: "UICTContentSizeCategoryAccessibilityXXXL")
        defer { app.terminate() }

        try openDemoChat()
        let winFrame = app.windows.firstMatch.frame
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let ring: XCUIElement
        if isPad {
            _ = app.focusComposer(timeout: 20)
            pause(0.5)
            ring = app.buttons["composer.context"].firstMatch
        } else {
            ring = byID("chat.context")
        }
        XCTAssertTrue(ring.waitForExistence(timeout: 15) && ring.isHittable, "Context ring not reachable at Accessibility XXXL")

        ring.tap()
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Context panel did not open at Accessibility XXXL")
        pause(0.8)
        attachStill("context-panel-ax5")

        let close = app.buttons["context.close"].firstMatch
        let refresh = app.buttons["context.refresh"].firstMatch
        XCTAssertTrue(close.exists && close.isHittable, "context.close missing at Accessibility XXXL")
        XCTAssertTrue(refresh.exists && refresh.isHittable, "context.refresh missing at Accessibility XXXL")
        XCTAssertFalse(byID("context.info").exists, "Info button must not exist at Accessibility XXXL")
        XCTAssertGreaterThanOrEqual(close.frame.width, 43.5, "close width too small at Accessibility XXXL")
        XCTAssertGreaterThanOrEqual(close.frame.height, 43.5, "close height too small at Accessibility XXXL")
        XCTAssertGreaterThanOrEqual(refresh.frame.width, 43.5, "refresh width too small at Accessibility XXXL")
        XCTAssertGreaterThanOrEqual(refresh.frame.height, 43.5, "refresh height too small at Accessibility XXXL")
        XCTAssertFalse(close.frame.intersects(refresh.frame), "close and refresh overlap at Accessibility XXXL")
        XCTAssertLessThanOrEqual(panel.frame.maxX, winFrame.maxX + 2, "context.panel overflows window at Accessibility XXXL")

        try auditPanel(stage: "panel-ax5", panel: panel, winFrame: winFrame)
        closePanel(stage: "panel-ax5")

        // The iPad's More sheet carries the stock bar: its title and items at Accessibility XXXL too.
        if isPad {
            openContextFromMoreMenu(stage: "panel-menu-ax5")
            XCTAssertTrue(panel.waitForExistence(timeout: 10), "Context sheet from More did not open at Accessibility XXXL")
            pause(0.8)
            assertPanelLoadedAndControls(stage: "panel-menu-ax5", expectPopover: false, winFrame: winFrame, exerciseRefresh: false, stockBar: true)
            try auditPanel(stage: "panel-menu-ax5", panel: panel, winFrame: winFrame, stockBar: true)
            closePanel(stage: "panel-menu-ax5")
        }
    }

    // MARK: - 7. Against the mock gateway: the ring before the first turn, on a resumed chat

    /// What the runner started the mock with, and the one label the ring must then read. The runner passes these
    /// through `TEST_RUNNER_`; with no gateway the cell skips, which the runner counts as NOT TESTED, never a pass.
    private struct MockContext {
        let url: String
        let token: String
        /// `breakdown-only`, `none` or `usage`, as `VORY_E2E_CONTEXT_MODE` says.
        let mode: String
        let breakdownPercent: Int
        let usagePercent: Int

        var expectedLabel: String {
            switch mode {
            case "breakdown-only": return "Context about \(breakdownPercent) percent used"
            case "usage": return "Context \(usagePercent) percent used"
            default: return "Context not known yet"
            }
        }
    }

    private enum MockPose: String {
        case closedDuo = "closed-duo"
        case sidewaysDuo = "side-duo"
        case uprightDuo = "upright-duo"
        case standardPhone = "17pro"
        case iPad = "ipad"

        var isDuo: Bool { self == .closedDuo || self == .sidewaysDuo || self == .uprightDuo }
    }

    /// The mock's first stored chat: opened from the list, it is a resumed chat.
    private static let mockChatTitle = "Disk cleanup on the log host"

    private func mockContext() throws -> MockContext {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: no mock gateway (HERMES_E2E_URL and HERMES_E2E_TOKEN unset)")
        }
        let mode = e["VORY_E2E_CONTEXT_MODE"] ?? ""
        guard ["breakdown-only", "none", "usage"].contains(mode) else {
            throw XCTSkip("NOT TESTED: VORY_E2E_CONTEXT_MODE must be breakdown-only, none or usage (got '\(mode)')")
        }
        return MockContext(url: url, token: token, mode: mode,
                           breakdownPercent: Int(e["MOCK_BREAKDOWN_PERCENT"] ?? "") ?? 37,
                           usagePercent: Int(e["MOCK_USAGE_PERCENT"] ?? "") ?? 23)
    }

    /// `launchDemo`'s arguments, pointed at the mock gateway in place of the built in demo.
    private func launchMock(_ mock: MockContext, look: String, geometryProbe: Bool, extra: [String] = []) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo-gateway", mock.url, mock.token, "Workshop",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-vory-strip-finder",
            "-vory-ax-oracle",
        ]
        if geometryProbe {
            args.append("-vory-geometry-probe")
        }
        args += extra
        app.launchArguments = args
        app.launch()
    }

    /// The pose, proven by the app's own readout before the chat opens; any other pose skips with the readout it got,
    /// reported as NOT TESTED.
    private func provePose(_ pose: MockPose) throws -> (winFrame: CGRect, strip: (minX: CGFloat, maxX: CGFloat)?) {
        let idiom = UIDevice.current.userInterfaceIdiom
        guard pose == .iPad ? idiom == .pad : idiom == .phone else {
            throw XCTSkip("NOT TESTED: \(pose.rawValue) needs \(pose == .iPad ? "an iPad" : "an iPhone") simulator")
        }
        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: no geometry.window readout for \(pose.rawValue)")
        }
        pause(0.5)
        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        let strip = parseStripRange(geometry: geoText, windowFrame: winFrame)
        let readout = "\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText)"
        print("CONTEXT_MOCK POSE \(pose.rawValue) | \(readout)")
        let matches: Bool
        switch pose {
        case .closedDuo:
            matches = strip != nil && winFrame.width < 550 && winFrame.height > winFrame.width
        case .sidewaysDuo:
            matches = strip != nil && winFrame.width > winFrame.height
        case .uprightDuo:
            matches = strip == nil && Int(winFrame.width.rounded()) == 669 && Int(winFrame.height.rounded()) == 951
        case .standardPhone:
            matches = strip == nil && geoText.contains("bar bottom") && winFrame.width < 550
        case .iPad:
            matches = true
        }
        guard matches else {
            throw XCTSkip("NOT TESTED: not the \(pose.rawValue) pose (got \(readout))")
        }
        return (winFrame, strip)
    }

    /// Reads the trailing items as early as it can after the push. A chat not open yet has no chat at frame 0: if that
    /// state is caught, the ring must already be there, disabled, with More beside it. On the vertical strip (the Duo
    /// closed, or open on its side) the ring joins only after the push settles, so there the cold state is caught only
    /// if the chat is still unresolved at the settle. Not catching it isn't a pass.
    private func checkColdFrame(stage: String) {
        let ring = byID("chat.context")
        let more = byID("chat.more")
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            if ring.exists {
                if !ring.isEnabled {
                    print("CONTEXT_MOCK COLD \(stage) | caught: chat.context disabled, chat.more \(more.exists ? "present" : "missing")")
                    XCTAssertTrue(more.exists, "\(stage): the cold frame shows chat.context without chat.more")
                    return
                }
                break
            }
            pause(0.05)
        }
        print("CONTEXT_MOCK COLD \(stage) | cold frame not caught")
    }

    private func openMockChat(stage: String, coldFrameCheck: Bool, title: String = ContextRingPanelUITests.mockChatTitle) throws {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", title)).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: \(stage): the mock's chat '\(title)' isn't in the list")
        }
        row.tap()
        if coldFrameCheck { checkColdFrame(stage: stage) }
        XCTAssertTrue(byID("chat.titlePill").waitForExistence(timeout: 20), "\(stage): the chat's header did not appear")
        pause(1.0)
    }

    /// Waits for the ring to read `expected` and to stay there. Logs an unknown label seen on the way (the breakdown
    /// not landed yet); that isn't required.
    private func waitForRingLabel(_ ring: XCUIElement, expected: String, stage: String) {
        var sawUnknown = false
        let deadline = Date().addingTimeInterval(20)
        while ring.label != expected && Date() < deadline {
            if ring.label == "Context not known yet" { sawUnknown = true }
            pause(0.25)
        }
        if sawUnknown && expected != "Context not known yet" {
            print("CONTEXT_MOCK EARLY \(stage) | read 'Context not known yet' before the figure landed")
        }
        pause(2.0)
        print("CONTEXT_MOCK LABEL \(stage) | '\(ring.label)'")
        XCTAssertEqual(ring.label, expected, "\(stage): the ring's label")
    }

    /// The Back on screen, by its element: UIKit's stock Back (`BackButton`) first, else the wide bar's own
    /// (`chat.back`). The first of them that exists and is hittable, or nil when the layout shows no Back.
    private func backElementOnScreen() -> (id: String, frame: CGRect)? {
        for id in ["BackButton", "chat.back"] {
            let all = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            if let element = all.first(where: { element in element.exists && element.isHittable }) {
                return (id, element.frame)
            }
        }
        return nil
    }

    private func runMockCell(_ pose: MockPose) throws {
        let mock = try mockContext()
        let currentLook = look
        launchMock(mock, look: currentLook, geometryProbe: true)
        defer { app.terminate() }
        let stage = "mock-\(mock.mode)-\(pose.rawValue)-\(currentLook)"
        let (winFrame, _) = try provePose(pose)
        try openMockChat(stage: stage, coldFrameCheck: pose.isDuo)

        let isBar = pose != .iPad
        let ringID = isBar ? "chat.context" : "composer.context"
        let otherID = isBar ? "composer.context" : "chat.context"
        let ring = byID(ringID)
        if !isBar && !ring.waitForExistence(timeout: 8) {
            // The iPad's composer may start as its pill: the ring shows once the composer opens.
            _ = app.focusComposer(timeout: 20)
            pause(0.6)
        }
        guard ring.waitForExistence(timeout: 15) else {
            XCTFail("\(stage): \(ringID) missing")
            return
        }
        waitForRingLabel(ring, expected: mock.expectedLabel, stage: stage)

        // A still of the bare composer, before the ring is tapped: it shows the text drawn beside the ring.
        if pose == .iPad {
            attachStill("context-mock-\(mock.mode)-ipad-composer-\(currentLook)")
        }

        // Exactly one ring on screen, with the composer open so a stray message bar ring would show too.
        if isBar {
            _ = app.focusComposer(timeout: 15)
            pause(0.5)
        }
        let ringCount = app.descendants(matching: .any).matching(identifier: ringID).count
        let otherCount = app.descendants(matching: .any).matching(identifier: otherID).count
        print("CONTEXT_MOCK COUNT \(stage) | \(ringID)=\(ringCount) \(otherID)=\(otherCount)")
        XCTAssertEqual(ringCount, 1, "\(stage): expected exactly one \(ringID)")
        XCTAssertEqual(otherCount, 0, "\(stage): expected no \(otherID)")

        // VoiceOver: every stop must be found before its order is checked; a missing one fails the cell.
        let stops = try XCTUnwrap(voiceOverStops(), "\(stage): no VoiceOver oracle (debug.voiceover)")
        let stopLabels = stops.map { stop in stop.label }
        let cIdx = stops.firstIndex { stop in stop.label == mock.expectedLabel }
        XCTAssertNotNil(cIdx, "\(stage): the ring's VoiceOver stop is missing from \(stopLabels)")
        if isBar {
            // Back is found by its element, never by its label: the stock Back reads "Chats" over the list. Its stop is
            // the one centered on it. A wide layout with the list beside has no Back, and then only the ring before
            // Chat options is required.
            let back = backElementOnScreen()
            let bIdx: Int? = back.flatMap { back in
                stops.firstIndex { stop in
                    hypot(stop.frame.midX - back.frame.midX, stop.frame.midY - back.frame.midY) <= 4
                }
            }
            let mIdx = stops.firstIndex { stop in stop.label == "Chat options" }
            print("CONTEXT_MOCK STOPS \(stage) | back \(back?.id ?? "none") | stops \(stopLabels)")
            XCTAssertNotNil(mIdx, "\(stage): the Chat options stop is missing from \(stopLabels)")
            if let back {
                XCTAssertNotNil(bIdx, "\(stage): no VoiceOver stop is centered on \(back.id) in \(stopLabels)")
                if let bIdx, let cIdx {
                    XCTAssertLessThan(bIdx, cIdx, "\(stage): VoiceOver must read Back before the ring")
                }
            }
            if let cIdx, let mIdx {
                XCTAssertLessThan(cIdx, mIdx, "\(stage): VoiceOver must read the ring before Chat options")
            }
        }

        // The panel the ring opens.
        XCTAssertTrue(ring.isHittable, "\(stage): \(ringID) must be hittable")
        ring.tap()
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "\(stage): context.panel did not open")
        let summary = byID("context.summaryCard")
        switch mock.mode {
        case "breakdown-only":
            XCTAssertTrue(summary.waitForExistence(timeout: 10), "\(stage): context.summaryCard missing")
            let percent = summary.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "\(mock.breakdownPercent)% used")).firstMatch
            XCTAssertTrue(percent.waitForExistence(timeout: 5), "\(stage): the summary doesn't read \(mock.breakdownPercent)% used")
            let note = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Token counts are estimated.")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5), "\(stage): the panel doesn't say the counts are estimated")
        case "none":
            XCTAssertTrue(byID("context.unavailable").waitForExistence(timeout: 10), "\(stage): context.unavailable missing")
            pause(1.0)
            XCTAssertFalse(byID("context.errorCard").exists, "\(stage): no error card expected")
            XCTAssertFalse(summary.exists, "\(stage): no summary expected with no figure")
        default:
            XCTAssertTrue(summary.waitForExistence(timeout: 10), "\(stage): context.summaryCard missing")
            let percent = summary.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "\(mock.usagePercent)% used")).firstMatch
            XCTAssertTrue(percent.waitForExistence(timeout: 5), "\(stage): the summary doesn't read \(mock.usagePercent)% used")
        }
        print("CONTEXT_MOCK PANEL \(stage) | window \(formatRect(winFrame)) panel \(formatRect(panel.frame))")
        closePanel(stage: stage)
    }

    func testMockContextRingClosedDuo() throws { try runMockCell(.closedDuo) }

    func testMockContextRingSidewaysDuo() throws { try runMockCell(.sidewaysDuo) }

    func testMockContextRingUprightDuo() throws { try runMockCell(.uprightDuo) }

    func testMockContextRingStandardPhone() throws { try runMockCell(.standardPhone) }

    func testMockContextRingIPad() throws { try runMockCell(.iPad) }

    /// The audit on the chat screen with the ring known (breakdown-only) or unknown (none), in whatever device and
    /// pose the run is on; and in the unknown state on a narrow phone (the closed Duo and the 17 Pro), the panel it
    /// opens with its unavailable card.
    func testMockContextRingAudit() throws {
        let mock = try mockContext()
        guard mock.mode != "usage" else {
            throw XCTSkip("NOT TESTED: by design: the audit runs on the known and unknown states only")
        }
        let currentLook = look
        launchMock(mock, look: currentLook, geometryProbe: false)
        defer { app.terminate() }
        let stage = "mock-audit-\(mock.mode)-\(currentLook)"
        try openMockChat(stage: stage, coldFrameCheck: false)
        let winFrame = app.windows.firstMatch.frame
        print("CONTEXT_MOCK POSE \(stage) | window \(Int(winFrame.width))x\(Int(winFrame.height))")
        XCTAssertFalse(byID("geometry.window").exists, "DEBUG geometry.window must be absent during audit")

        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let ring: XCUIElement
        if isPad {
            _ = app.focusComposer(timeout: 20)
            pause(0.5)
            ring = app.buttons["composer.context"].firstMatch
        } else {
            ring = byID("chat.context")
        }
        guard ring.waitForExistence(timeout: 15) else {
            XCTFail("\(stage): context ring missing before audit")
            return
        }
        waitForRingLabel(ring, expected: mock.expectedLabel, stage: stage)

        let touchedBarIDs: Set<String> = ["BackButton", "chat.back", "chat.context", "chat.more", "composer.context"]
        let ringFrame = ring.frame
        try auditElements(stage: "\(stage)-chat") { _, id, label, frame in
            if touchedBarIDs.contains(id) { return true }
            if label.hasPrefix("Context ") && label.hasSuffix(" percent used") { return true }
            if label == "Context not known yet" { return true }
            if let f = frame, !f.isEmpty, ringFrame.insetBy(dx: -2, dy: -2).contains(f) { return true }
            return false
        }

        let narrowPhone = !isPad && winFrame.width < 550 && winFrame.height > winFrame.width
        guard mock.mode == "none", narrowPhone else {
            print("CONTEXT_MOCK \(stage)-panel NOT TESTED: panel audit runs only for mode=none on narrow phones")
            return
        }
        ring.tap()
        let panel = byID("context.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "\(stage): context.panel did not open for audit")
        XCTAssertTrue(byID("context.unavailable").waitForExistence(timeout: 10), "\(stage): context.unavailable missing")
        pause(0.8)
        try auditPanel(stage: "\(stage)-panel", panel: panel, winFrame: winFrame)
        closePanel(stage: "\(stage)-panel")
    }

    // MARK: - 8. Against the mock gateway: the figure a chat was last seen with

    /// The mock's scheduled chat, never opened in the install before this test reaches it: no figure to remember.
    private static let neverSeenChatTitle = "Weekly dependency audit"

    /// What the mock answered to a context mode switch.
    private final class MockModeAnswer: @unchecked Sendable {
        var mode: String?
    }

    /// Sets the mock's context mode for the reads that follow (`GET /mock/context`), from the test process. Whether the
    /// mock answered with that mode.
    private func setMockContextMode(_ mock: MockContext, mode: String) -> Bool {
        guard var parts = URLComponents(string: mock.url) else { return false }
        if parts.scheme == "ws" { parts.scheme = "http" } else if parts.scheme == "wss" { parts.scheme = "https" }
        parts.path = "/mock/context"
        parts.queryItems = [URLQueryItem(name: "mode", value: mode)]
        guard let url = parts.url else { return false }
        let answer = MockModeAnswer()
        let done = expectation(description: "mock context mode \(mode)")
        URLSession.shared.dataTask(with: url) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                answer.mode = object["mode"] as? String
            }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return answer.mode == mode
    }

    /// The ring the chat shows: the bar's, or on the iPad the composer's, which shows once the composer opens.
    private func mockRing(isPad: Bool) -> XCUIElement {
        guard isPad else { return byID("chat.context") }
        _ = app.focusComposer(timeout: 20)
        pause(0.5)
        return app.buttons["composer.context"].firstMatch
    }

    /// The ring's label at the first frame it is there and enabled. The cold frame, before the chat resolves, is
    /// disabled and not read. Nil if no such frame came.
    private func firstEnabledLabel(_ ring: XCUIElement, timeout: TimeInterval = 20) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ring.exists && ring.isEnabled { return ring.label }
            pause(0.05)
        }
        return nil
    }

    /// Opens the mock's chat and reads its ring's label as early as it can: on the bars, the first enabled frame after
    /// the tap; on the iPad, once the composer has opened.
    private func openAndReadFirstLabel(title: String, isPad: Bool, stage: String) throws -> (ring: XCUIElement, label: String?) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", title)).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: \(stage): the mock's chat '\(title)' isn't in the list")
        }
        row.tap()
        if isPad {
            XCTAssertTrue(byID("chat.titlePill").waitForExistence(timeout: 20), "\(stage): the chat's header did not appear")
        }
        let ring = mockRing(isPad: isPad)
        return (ring, firstEnabledLabel(ring))
    }

    /// Back to the list, when the layout shows a Back. Whether there was one.
    private func tapBackIfShown() -> Bool {
        guard let back = backElementOnScreen() else { return false }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: back.frame.midX, dy: back.frame.midY)).tap()
        pause(1.0)
        return true
    }

    /// A chat seen with a figure draws "about" that figure when it opens again, from its first enabled frame, in the same
    /// launch and after a relaunch, while the gateway gives no figure; a chat never seen draws "not known yet". Against
    /// the mock started in usage mode, in whatever device and pose the run is on.
    func testMockContextRingRemembered() throws {
        let mock = try mockContext()
        guard mock.mode == "usage" else {
            throw XCTSkip("NOT TESTED: by design: the remembered figure is first read in the mock's usage mode")
        }
        let currentLook = look
        // A new gateway id for this run, kept across the relaunch: the folder step 4 reads can hold only what this
        // run saved, never a figure from an earlier run.
        let gatewayID = UUID().uuidString
        let extra = ["-chats.scheduled.open", "YES", "-vory-demo-gateway-id", gatewayID]
        let stage = "mock-remembered-\(currentLook)"
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let measured = "Context \(mock.usagePercent) percent used"
        let remembered = "Context about \(mock.usagePercent) percent used"

        // 1. The figure, read live.
        launchMock(mock, look: currentLook, geometryProbe: false, extra: extra)
        defer { app.terminate() }
        try openMockChat(stage: "\(stage)-first", coldFrameCheck: false)
        var ring = mockRing(isPad: isPad)
        guard ring.waitForExistence(timeout: 15) else {
            XCTFail("\(stage)-first: context ring missing")
            return
        }
        waitForRingLabel(ring, expected: measured, stage: "\(stage)-first")
        print("RINGLAG first figure \(ring.label)")

        // 2. Back, and from now on the gateway gives no figure.
        let hadBack = tapBackIfShown()
        XCTAssertTrue(setMockContextMode(mock, mode: "none"), "\(stage): the mock did not switch to mode none")
        defer { XCTAssertTrue(setMockContextMode(mock, mode: "usage"), "\(stage): the mock did not switch back to mode usage") }
        print("RINGLAG mode none")

        // 3. Opened again in the same launch: the chat kept open here still holds its live figure, read nothing again.
        if hadBack {
            let reopened = try openAndReadFirstLabel(title: Self.mockChatTitle, isPad: isPad, stage: "\(stage)-reopen")
            XCTAssertEqual(reopened.label, measured, "\(stage)-reopen: the ring's label at its first enabled frame")
            print("RINGLAG reopen \(reopened.label ?? "none")")
            _ = tapBackIfShown()
        } else {
            print("RINGLAG reopen not exercised: no Back, the list stands beside the chat")
        }

        // 4. Relaunched, the mock still giving no figure: only this device's copy can draw it.
        app.terminate()
        launchMock(mock, look: currentLook, geometryProbe: false, extra: extra)
        let relaunched = try openAndReadFirstLabel(title: Self.mockChatTitle, isPad: isPad, stage: "\(stage)-relaunch")
        ring = relaunched.ring
        XCTAssertEqual(relaunched.label, remembered, "\(stage)-relaunch: the ring's label at its first enabled frame")
        // The attach's reads carry no window, so the figure stays.
        pause(3.0)
        XCTAssertEqual(ring.label, remembered, "\(stage)-relaunch: the ring's label after the attach's reads")
        print("RINGLAG relaunch \(ring.label)")

        // 5. A chat never seen in this install.
        _ = tapBackIfShown()
        try openMockChat(stage: "\(stage)-never-seen", coldFrameCheck: false, title: Self.neverSeenChatTitle)
        ring = mockRing(isPad: isPad)
        guard ring.waitForExistence(timeout: 15) else {
            XCTFail("\(stage)-never-seen: context ring missing")
            return
        }
        waitForRingLabel(ring, expected: "Context not known yet", stage: "\(stage)-never-seen")
        print("RINGLAG never seen \(ring.label)")
    }
}
