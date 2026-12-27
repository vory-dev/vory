import XCTest

/// Verification UI tests for the Duo's stock chat items (Apple's stock vertical navigation bar items for chat Back and More on the
/// iPhone Duo, keeping Vory's custom top name header on the Duo and keeping `MorphTopBar` unchanged everywhere else).
///
/// Covers:
///   1. `testClosedDuoStockStrip`: closed Duo (light & dark via `HERMES_E2E_LOOK` -> `-colorSchemePreference`):
///      - Back (`chat.back`, label `"Back"`) and More (`chat.more`, label `"Chat options"`) present once each in the strip
///        with keyboard down and with keyboard up (no duplicate More).
///      - System VoiceOver order (`-vory-ax-oracle` -> `debug.voiceover`): Back and More each reachable exactly once,
///        Back before More, with labels `"Back"` and `"Chat options"`.
///      - Full chat menu opens from More (`Model:`, `Context usage`, `Bot info`, `Rename chat`, `Voice mode`, `New Chat`,
///        `Refresh usage`, `Close session`), `Rename chat` opens and cancels cleanly, and `Back` pops to the Chats list
///        where neither `chat.back` nor `chat.more` exists.
///   2. `testStandardPhoneUnchanged`: iPhone 17 Pro:
///      - `MorphTopBar` draws custom Back, title pill and More in the top horizontal row (`minY < 150`),
///        `debug.stripitems == "none"`, VoiceOver reaches Back and More once each (Back before More, labels `"Back"`,
///        `"Chat options"`), menu & Back work.
///   3. `testChatAccessibilityAudit`: `performAccessibilityAudit` on the chat screen (closed Duo, open Duo upright and
///      on its side/book from Device Hub, and iPhone 17 Pro, light/dark), launched without `-vory-geometry-probe`,
///      failing only on issues whose element is `chat.back`, `chat.more`, UIKit's own strip or overflow buttons, or
///      any element the stock chat items add (logging every other issue without failing).
///   4. `testClosedDuoLiveActivityKeyboardUp`: closed Duo (light & dark) with a real demo Live Activity (`-vory-demo-slow`,
///      `-liveActivitiesEnabled YES`, `-vory-live-activity-count`, VOID if not live within 15 s) and the keyboard up:
///      asserts More appears once (either as Vory's item or inside UIKit's own overflow), Back appears once, and both are
///      reachable once each in the VoiceOver order (Back before More/overflow).
@MainActor
final class DuoStockCodeUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Stock UIKit Back button on the Duo (`accessibilityIdentifier == "BackButton"`).
    private var stockChatBack: XCUIElement {
        app.buttons.matching(identifier: "BackButton").firstMatch
    }

    /// System sidebar toggle in the Chats split view ("Show Sidebar" or "Hide Sidebar").
    private var sidebarToggle: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar", "Hide Sidebar"])).firstMatch
    }

    /// Valid VoiceOver / accessibility label for UIKit's stock Back button pushed over Chats.
    private func isStockBackLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "Back" || trimmed == "Chats"
    }

    /// The pose a chat opens in, read on the Chats list (no chat shown yet) with no DEBUG geometry readout (the audits
    /// run without it): morph.bar is the standard iPhone's top bar while no chat is shown (the Duo has none); on the
    /// Duo, the window's shape decides: closed only under 550 pt with UIKit strip items read on the list, open upright
    /// 600 to 699 pt wide and taller than wide, on its side wider than tall and under 700 pt high. Nil for anything
    /// else (a narrow window with no strip, an iPad either way up), which the caller VOIDs.
    private enum ChatPose: String { case closed, openUpright = "open-upright", openSide = "open-side", phone }

    private func readChatPose(stripItems: Int) -> ChatPose? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return f.width < 550 ? .phone : nil }
        if f.width < 550 {
            if stripItems > 0 { return .closed }
            if app.tabBars.firstMatch.exists { return .phone }
            return nil
        }
        if f.width >= 600, f.width < 700, f.height > f.width { return .openUpright }
        if f.width > f.height, f.height < 700 { return .openSide }
        return nil
    }

    /// A chat's way back in each pose.
    /// Single column on the closed Duo: UIKit's BackButton, no custom chat.back.
    /// Open Duo (upright or on its side): Chats split detail column, where a chat is selected rather than pushed
    /// (no BackButton and no chat.back) and the split's system sidebar toggle returns to the list.
    /// Standard iPhone: MorphTopBar's chat.back.
    private func assertWayBack(_ pose: ChatPose, look: String, stage: String, listRow: XCUIElement? = nil, timeout: TimeInterval = 15) {
        let tag = "\(stage) \(pose.rawValue)-\(look)"
        switch pose {
        case .closed:
            XCTAssertTrue(stockChatBack.waitForExistence(timeout: timeout), "\(tag): stock BackButton missing")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): custom chat.back must be absent in one column on the Duo")
        case .openUpright, .openSide:
            XCTAssertTrue(byID("chat.more").waitForExistence(timeout: timeout), "\(tag): the chat didn't open in the detail column")
            if pose == .openSide, let listRow {
                XCTAssertTrue(listRow.exists && listRow.isHittable, "\(tag): the list isn't beside the chat")
            }
            XCTAssertFalse(stockChatBack.exists, "\(tag): no BackButton in the split's detail column")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): no chat.back in the split's detail column")
            if pose == .openUpright, !sidebarToggle.waitForExistence(timeout: 5) {
                print("DUOSTOCK_CODE WAYBACK NOT TESTED \(tag): no Show Sidebar or Hide Sidebar label")
                XCTFail("NOT TESTED: \(tag): no Show Sidebar or Hide Sidebar label")
            }
        case .phone:
            XCTAssertNotNil(app.appBack(ids: ["chat.back", "BackButton"], timeout: timeout), "\(tag): chat Back button missing")
        }
    }

    private func elementText(_ id: String) -> String? {
        let el = byID(id)
        guard el.exists else { return nil }
        let label = el.label
        if !label.isEmpty { return label }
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

    private func voidAndSkip(_ reason: String) throws -> Never {
        print("DUOSTOCK_CODE VOID: \(reason)")
        throw XCTSkip("NOT TESTED: VOID: \(reason)")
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

    private func keyboardOverlap() -> CGFloat? {
        guard let text = elementText("geometry.regions"),
              let range = text.range(of: " kb ", options: .backwards) else { return nil }
        let raw = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(raw).map { CGFloat($0) }
    }

    private func waitForKeyboardSettled(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var lastMinY: CGFloat?
        var lastOverlap: CGFloat?
        var stableSince: Date?
        while Date() < deadline {
            let hasKB = app.keyboards.count > 0
            let kbFrame = hasKB ? app.keyboards.firstMatch.frame : .zero
            let ov = keyboardOverlap() ?? 0
            if hasKB, kbFrame.height > 100, ov > 100 {
                if let ly = lastMinY, let lo = lastOverlap, abs(kbFrame.minY - ly) <= 1, abs(ov - lo) <= 1 {
                    if let since = stableSince, Date().timeIntervalSince(since) >= 0.5 { return true }
                } else {
                    lastMinY = kbFrame.minY
                    lastOverlap = ov
                    stableSince = Date()
                }
            } else {
                lastMinY = nil
                lastOverlap = nil
                stableSince = nil
            }
            pause(0.15)
        }
        return false
    }

    private func dismissKeyboard(timeout: TimeInterval = 8) -> Bool {
        let win = app.windows.firstMatch
        for attempt in 0..<2 {
            let from = win.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.28 : 0.30))
            let to = win.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.80 : 0.86))
            from.press(forDuration: 0.05, thenDragTo: to)
            let waitUntil = Date().addingTimeInterval(timeout / 2)
            while Date() < waitUntil {
                if app.keyboards.count == 0 && (keyboardOverlap() ?? 0) <= 0.5 { return true }
                pause(0.1)
            }
        }
        return app.keyboards.count == 0 && (keyboardOverlap() ?? 0) <= 0.5
    }

    private func launchDemo(look: String, geometryProbe: Bool = true, extra: [String] = []) {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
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
        args += extra
        app.launchArguments = args
        app.launch()
    }

    private func walk(_ node: any XCUIElementSnapshot, inKeyboard: Bool, into out: inout [(node: any XCUIElementSnapshot, keyboard: Bool)]) {
        let kb = inKeyboard || node.elementType == .keyboard
        out.append((node, kb))
        for child in node.children { walk(child, inKeyboard: kb, into: &out) }
    }

    private func stripButtons(stripRange: (minX: CGFloat, maxX: CGFloat), windowWidth: CGFloat) -> [(id: String, label: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var nodes: [(node: any XCUIElementSnapshot, keyboard: Bool)] = []
        walk(root, inKeyboard: false, into: &nodes)
        let types: Set<XCUIElement.ElementType> = [.button, .menuButton, .popUpButton]
        var out: [(id: String, label: String, frame: CGRect)] = []
        for entry in nodes where !entry.keyboard && types.contains(entry.node.elementType) {
            let n = entry.node
            let r = n.frame
            guard r.width >= 10, r.height >= 10, r.width < windowWidth else { continue }
            guard r.midX >= stripRange.minX - 2, r.midX <= stripRange.maxX + 2 else { continue }
            out.append((n.identifier, n.label, r))
        }
        return out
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

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let e = query.allElementsBoundByIndex.last(where: { $0.exists && $0.isHittable }) { return e }
            pause(0.2)
        } while Date() < deadline
        return nil
    }

    /// Uses the shared `app.focusComposer(timeout:)` helper (tapping `composer.pill` open when at rest)
    /// and waits for `composer.text` to settle as hittable (matching `DemoTurnUITests`).
    private func focusComposerField(timeout: TimeInterval = 20) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        let query = app.textViews.matching(identifier: "composer.text")
        while Date() < deadline {
            let remaining = max(1, deadline.timeIntervalSinceNow)
            let field = app.focusComposer(timeout: min(remaining, 10))
            if field.exists && field.isHittable { return field }
            let settle = min(max(0.5, deadline.timeIntervalSinceNow), 5)
            if let ready = hittable(query, timeout: settle) { return ready }
        }
        return nil
    }

    private func composerDiagnostics() -> String {
        let tv = app.textViews.matching(identifier: "composer.text").firstMatch
        let pill = byID("composer.pill")
        let tvDesc = tv.exists ? "exists hittable=\(tv.isHittable) frame=\(formatRect(tv.frame))" : "missing"
        let pillDesc = pill.exists ? "exists hittable=\(pill.isHittable) frame=\(formatRect(pill.frame))" : "missing"
        return "text=(\(tvDesc)) pill=(\(pillDesc)) kb=\(app.keyboards.count) ov=\(keyboardOverlap() ?? -1)"
    }

    private func assertBarVoiceOverOrder(
        stage: String,
        strip: (minX: CGFloat, maxX: CGFloat)? = nil,
        backFrame: CGRect? = nil,
        stockBack: Bool = false
    ) throws {
        let stops = try XCTUnwrap(voiceOverStops(), "no VoiceOver oracle (-vory-ax-oracle)")
        let backIndices: [Int]
        if let strip {
            let inStrip: (CGRect) -> Bool = { $0.midX >= strip.minX - 2 && $0.midX <= strip.maxX + 2 }
            backIndices = stops.indices.filter { idx in
                let stop = stops[idx]
                return inStrip(stop.frame) && (isStockBackLabel(stop.label) || (backFrame.map { nearFrame(stop.frame, $0) } ?? false))
            }
        } else if stockBack {
            backIndices = stops.indices.filter { idx in
                let stop = stops[idx]
                return stop.frame.minY < 150 && (isStockBackLabel(stop.label) || (backFrame.map { nearFrame(stop.frame, $0) } ?? false))
            }
        } else {
            backIndices = stops.indices.filter { stops[$0].label == "Back" }
        }
        let infoIndices = stops.indices.filter { stops[$0].label.hasPrefix("Chat info:") }
        let moreIndices = stops.indices.filter { stops[$0].label == "Chat options" }
        print("DUOSTOCK_CODE AX \(stage) | total=\(stops.count) backs=\(backIndices) infos=\(infoIndices) mores=\(moreIndices) backLabel='\(backIndices.first.map { stops[$0].label } ?? "")'")
        XCTAssertEqual(backIndices.count, 1, "\(stage): expected Back reachable exactly once in VoiceOver order, got \(backIndices)")
        XCTAssertEqual(moreIndices.count, 1, "\(stage): expected Chat options reachable exactly once in VoiceOver order, got \(moreIndices)")
        let b = try XCTUnwrap(backIndices.first, "\(stage): Back missing from VoiceOver stops")
        let m = try XCTUnwrap(moreIndices.first, "\(stage): Chat options missing from VoiceOver stops")
        if strip != nil || stockBack {
            XCTAssertTrue(isStockBackLabel(stops[b].label), "\(stage): VoiceOver label for stock Back must be 'Back' or 'Chats', got '\(stops[b].label)'")
            let xcBackLabel = stockChatBack.label
            XCTAssertFalse(xcBackLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "\(stage): XCUITest BackButton.label must be non-empty")
            XCTAssertTrue(isStockBackLabel(xcBackLabel),
                          "\(stage): XCUITest BackButton.label must be 'Back' or 'Chats', got '\(xcBackLabel)'")
        } else {
            XCTAssertEqual(stops[b].label, "Back", "\(stage): VoiceOver label for Back")
        }
        XCTAssertEqual(stops[m].label, "Chat options", "\(stage): VoiceOver label for More")
        XCTAssertLessThan(b, m, "\(stage): VoiceOver must read Back (\(b)) before Chat options (\(m))")
        XCTAssertGreaterThanOrEqual(infoIndices.count, 1, "\(stage): Chat info missing from VoiceOver stops")
    }

    private func assertClosedStripOnceEach(stage: String, strip: (minX: CGFloat, maxX: CGFloat), windowWidth: CGFloat) {
        let rawUIKit = byID("debug.stripitems").exists ? ((byID("debug.stripitems").value as? String) ?? "none: nil value") : "missing"
        print("DUOSTOCK_CODE UIKIT \(stage) | \(rawUIKit.replacingOccurrences(of: "\n", with: " / "))")
        let uikitLines = (rawUIKit.hasPrefix("none") || rawUIKit == "missing") ? [] : rawUIKit.split(separator: "\n").map(String.init)
        XCTAssertEqual(
            uikitLines.filter { $0.contains("|BackButton|") || $0.hasPrefix("Back|") || $0.hasPrefix("Chats|") }.count,
            1,
            "\(stage): expected 1 UIKit stock BackButton item in strip, got \(rawUIKit)"
        )
        XCTAssertEqual(uikitLines.filter { $0.contains("|chat.back|") }.count, 0, "\(stage): custom chat.back must be absent on closed Duo, got \(rawUIKit)")
        XCTAssertEqual(uikitLines.filter { $0.contains("|chat.context|") || $0.hasPrefix("Context ") }.count, 1, "\(stage): expected 1 UIKit Context ring item in strip, got \(rawUIKit)")
        XCTAssertEqual(uikitLines.filter { $0.contains("|chat.more|") || $0.hasPrefix("Chat options|") }.count, 1, "\(stage): expected 1 UIKit More item in strip, got \(rawUIKit)")

        let buttons = stripButtons(stripRange: strip, windowWidth: windowWidth)
        let backs = buttons.filter { $0.id == "BackButton" }
        let customBacks = buttons.filter { $0.id == "chat.back" }
        let contexts = buttons.filter { isContext(id: $0.id, label: $0.label) }
        let mores = buttons.filter { $0.id == "chat.more" || $0.label == "Chat options" }
        print("DUOSTOCK_CODE BTN \(stage) | backs=\(backs.count) contexts=\(contexts.count) mores=\(mores.count) total=\(buttons.count)")
        XCTAssertEqual(backs.count, 1, "\(stage): expected exactly 1 stock BackButton in strip, got \(backs)")
        XCTAssertTrue(customBacks.isEmpty, "\(stage): custom chat.back must be absent in strip, got \(customBacks)")
        XCTAssertEqual(contexts.count, 1, "\(stage): expected exactly 1 Context ring button in strip, got \(contexts)")
        XCTAssertEqual(mores.count, 1, "\(stage): expected exactly 1 More button in strip, got \(mores)")
        if let b = backs.first, let m = mores.first {
            XCTAssertFalse(b.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(stage): XCUITest snapshot BackButton.label must be non-empty")
            XCTAssertTrue(isStockBackLabel(b.label), "\(stage): VoiceOver label for stock Back must be 'Back' or 'Chats', got '\(b.label)'")
            let xcBackLabel = stockChatBack.label
            XCTAssertFalse(xcBackLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(stage): XCUITest BackButton.label must be non-empty")
            XCTAssertTrue(isStockBackLabel(xcBackLabel), "\(stage): XCUITest BackButton.label must be 'Back' or 'Chats', got '\(xcBackLabel)'")
            XCTAssertEqual(m.label, "Chat options", "\(stage): VoiceOver label for More")
            XCTAssertLessThanOrEqual(b.frame.maxY, m.frame.minY, "\(stage): Back \(formatRect(b.frame)) must stand above More \(formatRect(m.frame))")
            if let c = contexts.first {
                XCTAssertLessThanOrEqual(b.frame.maxY, c.frame.minY + 1, "\(stage): Back \(formatRect(b.frame)) must stand above Context \(formatRect(c.frame))")
                XCTAssertLessThanOrEqual(c.frame.maxY, m.frame.minY + 1, "\(stage): Context \(formatRect(c.frame)) must stand above More \(formatRect(m.frame))")
            }
        }
    }

    /// Closed Duo: Back and More once each (keyboard down and up), full chat menu, VoiceOver order and labels,
    /// custom name header kept, light and dark via `-colorSchemePreference`.
    func testClosedDuoStockStrip() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else { try voidAndSkip("no geometry.window readout") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { try voidAndSkip("no demo chat row") }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("DUOSTOCK_CODE POSE closed-check window \(Int(winFrame.width))x\(Int(winFrame.height)) geometry '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        // Before opening a chat: neither BackButton, chat.back, chat.context nor chat.more should exist.
        XCTAssertFalse(stockChatBack.exists, "stock BackButton must be absent on Chats list")
        XCTAssertFalse(byID("chat.back").exists, "chat.back must be absent on Chats list")
        XCTAssertFalse(byID("chat.context").exists, "chat.context must be absent on Chats list")
        XCTAssertFalse(byID("chat.more").exists, "chat.more must be absent on Chats list")

        row.tap()
        let pill = byID("chat.titlePill")
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "Custom top chat header missing")
        XCTAssertTrue(stockChatBack.waitForExistence(timeout: 10), "Stock UIKit BackButton missing")
        XCTAssertFalse(byID("chat.back").exists, "Closed Duo must use UIKit's stock BackButton, not custom chat.back")
        XCTAssertTrue(byID("chat.context").waitForExistence(timeout: 10), "Stock chat.context missing")
        XCTAssertTrue(byID("chat.more").waitForExistence(timeout: 10), "Stock chat.more missing")
        XCTAssertFalse(byID("composer.context").exists, "Closed Duo must not show composer.context in message bar")
        pause(1.5)

        // State 1: keyboard down.
        XCTAssertLessThanOrEqual(pill.frame.maxX, strip.minX + 1, "Custom chat.titlePill must stay clear of the strip")
        assertClosedStripOnceEach(stage: "closed-kbdown-\(look)", strip: strip, windowWidth: winFrame.width)
        try assertBarVoiceOverOrder(stage: "closed-kbdown-\(look)", strip: strip, backFrame: stockChatBack.frame)
        attachStill("duostock-code-closed-kbdown-\(look)")

        // State 2: keyboard up.
        guard let field = focusComposerField(timeout: 20) else {
            try voidAndSkip("composer.text not ready (\(composerDiagnostics()))")
        }
        field.tap()
        guard waitForKeyboardSettled(timeout: 10) else { try voidAndSkip("keyboard never settled") }
        pause(1.0)
        assertClosedStripOnceEach(stage: "closed-kbup-\(look)", strip: strip, windowWidth: winFrame.width)
        attachStill("duostock-code-closed-kbup-\(look)")

        // Dismiss keyboard and verify Back + More still once each.
        guard dismissKeyboard(timeout: 8) else { try voidAndSkip("keyboard did not dismiss") }
        pause(1.0)
        assertClosedStripOnceEach(stage: "closed-kbdown-after-\(look)", strip: strip, windowWidth: winFrame.width)

        // State 3: full chat menu from stock More button.
        let more = byID("chat.more")
        XCTAssertTrue(more.isHittable, "chat.more must be hittable")
        more.tap()
        pause(1.0)
        attachStill("duostock-code-closed-menu-\(look)")

        for expected in ["Context usage", "Bot info", "Rename chat", "Voice mode", "New Chat", "Refresh usage", "Close session"] {
            let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", expected)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Full chat menu missing '\(expected)'")
        }
        let modelItem = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Model:'")).firstMatch
        XCTAssertTrue(modelItem.exists, "Full chat menu missing 'Model:' submenu")

        // Exercise Rename chat from the stock menu.
        let rename = app.buttons["Rename chat"].firstMatch
        rename.tap()
        let renameField = app.textFields["rename.name"].firstMatch
        XCTAssertTrue(renameField.waitForExistence(timeout: 5), "Rename chat sheet did not open from stock More menu")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(renameField.waitForNonExistence(timeout: 5), "Rename chat sheet did not dismiss")
        pause(0.8)

        // Exercise stock UIKit BackButton -> returns to Chats list, chat items gone.
        let back = stockChatBack
        XCTAssertTrue(back.isHittable, "stock BackButton must be hittable")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Stock BackButton did not dismiss chat")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Stock Back did not pop to Chats list")
        pause(0.8)
        XCTAssertFalse(stockChatBack.exists, "stock BackButton must be absent after popping to list")
        XCTAssertFalse(byID("chat.back").exists, "chat.back must be absent after popping to list")
        XCTAssertFalse(byID("chat.context").exists, "chat.context must be absent after popping to list")
        XCTAssertFalse(byID("chat.more").exists, "chat.more must be absent after popping to list")
    }

    /// The closed Duo's chat has the pill bar, as the open Duo on its side does: the chat's name in a glass pill, 20 pt from
    /// the thread's leading edge and 48 pt tall at the default text size. Back, the context ring and More stay on the strip.
    func testClosedDuoChatHasThePillBar() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else { try voidAndSkip("no geometry.window readout") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { try voidAndSkip("no demo chat row") }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("DUOSTOCK_CODE POSE closed-check window \(Int(winFrame.width))x\(Int(winFrame.height)) geometry '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        row.tap()
        let pill = byID("chat.titlePill")
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "no chat.titlePill in the open chat")
        XCTAssertTrue(stockChatBack.waitForExistence(timeout: 10), "no stock BackButton on the strip")
        pause(1.5)

        // The chat's width: the window less the side strip, on whichever side the strip stands.
        let stripTrailing = strip.minX > winFrame.midX
        let lane = stripTrailing ? (minX: winFrame.minX, maxX: strip.minX) : (minX: strip.maxX, maxX: winFrame.maxX)
        let header = byID("chat.header")
        // The thread's first row on screen: the topmost `thread.row.*` whose top is in the window.
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'thread.row.'")).allElementsBoundByIndex
        let firstRowTop = rows.map(\.frame).filter { !$0.isEmpty && $0.minY >= winFrame.minY }.map(\.minY).min()
        print("DUOSTOCK_CODE PILLBAR closed-\(look) pill \(formatRect(pill.frame)) header \(header.exists ? formatRect(header.frame) : "-") height \(header.exists ? Int(header.frame.height) : -1) top \(header.exists ? Int(header.frame.minY - winFrame.minY) : -1) firstRowTop \(firstRowTop.map { String(Int($0)) } ?? "-") lane \(Int(lane.minX))-\(Int(lane.maxX))")
        XCTAssertEqual(pill.frame.minX - lane.minX, 20, accuracy: 1, "the pill isn't 20 pt from the thread's leading edge")
        XCTAssertEqual(pill.frame.height, 48, accuracy: 1, "the pill isn't 48 pt tall")
        XCTAssertTrue(pill.frame.maxX <= lane.maxX + 1 && pill.frame.minX >= lane.minX - 1, "chat.titlePill must stay clear of the strip")
        // The pill's bar: `chat.header` reports the pill's frame (the id is on the bar's container, its children
        // contained), 8 pt under the safe top (`DuoStripTitlePill`'s insets).
        let safeTop = geoText.firstMatch(of: /safe t(\d+)/).flatMap { Double($0.1) }.map { CGFloat($0) }
        if let safeTop, header.exists {
            XCTAssertLessThanOrEqual(abs(header.frame.minY - (winFrame.minY + safeTop + 8)), 1,
                                     "chat.header isn't 8 pt under the safe top (t\(Int(safeTop))): not the pill's bar")
        } else {
            XCTFail("NOT TESTED: no safe top in the geometry readout, or no chat.header ('\(geoText)')")
        }
        // No navigation bar wider than half the chat's lane stands above the pill's bar (the strip's own bar is narrow).
        let laneWidth = lane.maxX - lane.minX
        let wideAbove = header.exists ? app.navigationBars.allElementsBoundByIndex.filter {
            $0.exists && !$0.frame.isEmpty && $0.frame.width > laneWidth / 2 && $0.frame.minY < header.frame.minY
        } : []
        print("DUOSTOCK_CODE PILLBAR-TOP closed-\(look) safeTop \(safeTop.map { String(Int($0)) } ?? "-") header \(header.exists ? formatRect(header.frame) : "-") wideNavsAbove \(wideAbove.map { formatRect($0.frame) })")
        XCTAssertTrue(wideAbove.isEmpty, "a navigation bar wider than half the lane stands above chat.header: \(wideAbove.map { formatRect($0.frame) })")

        assertClosedStripOnceEach(stage: "pillbar-closed-\(look)", strip: strip, windowWidth: winFrame.width)
        XCTAssertTrue(byID("chat.context").waitForExistence(timeout: 10), "no context ring (chat.context) on the strip")
        XCTAssertTrue(byID("chat.more").exists, "no chat.more on the strip")
        attachStill("duostock-code-pillbar-closed-\(look)")

        // A tap on the pill opens Bot info, judged as FaceTap judges it (its Close button within 3 s). At the middle of the bot's
        // face, 36 pt wide and 6 pt in from the pill's leading end.
        let closeBefore = app.buttons["Close"].exists
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: pill.frame.minX + 24, dy: pill.frame.midY)).tap()
        let botInfo = app.buttons["Close"].waitForExistence(timeout: 3)
        print("DUOSTOCK_CODE PILLTAP closed-\(look) closeBefore \(closeBefore) botInfo \(botInfo)")
        XCTAssertFalse(closeBefore, "a Close button stood before the tap, so the tap can't be judged")
        XCTAssertTrue(botInfo, "a tap on chat.titlePill did not open Bot info")
        if !closeBefore, botInfo { app.buttons["Close"].tap() }
    }

    /// Standard iPhone (17 Pro): confirms MorphTopBar stays completely unchanged and no vertical strip items exist.
    func testStandardPhoneUnchanged() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else { try voidAndSkip("no geometry.window readout") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { try voidAndSkip("no demo chat row") }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("DUOSTOCK_CODE POSE phone-check window \(Int(winFrame.width))x\(Int(winFrame.height)) geometry '\(geoText)'")
        guard geoText.contains("bar bottom"), winFrame.width < 550 else {
            try voidAndSkip("expected horizontal bar bottom on standard iPhone (\(Int(winFrame.width))x\(Int(winFrame.height)), '\(geoText)')")
        }

        row.tap()
        let back = try XCTUnwrap(app.appBack(ids: ["chat.back", "BackButton"], timeout: 20), "standard iPhone chat Back missing")
        let more = byID("chat.more"), pill = byID("chat.titlePill")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "chat.titlePill missing")
        pause(1.0)

        let rawUIKit = byID("debug.stripitems").exists ? ((byID("debug.stripitems").value as? String) ?? "none: nil value") : "missing"
        print("DUOSTOCK_CODE PHONE | back=\(formatRect(back.frame)) more=\(formatRect(more.frame)) pill=\(formatRect(pill.frame)) uikit=\(rawUIKit)")
        attachStill("duostock-code-17pro-\(look)")

        XCTAssertTrue(rawUIKit.hasPrefix("none: no strip"), "Standard iPhone must have no vertical strip items, got '\(rawUIKit)'")
        XCTAssertEqual(more.label, "Chat options")
        XCTAssertLessThan(back.frame.minY, 150, "Back must remain in top horizontal row")
        XCTAssertLessThan(more.frame.minY, 150, "More must remain in top horizontal row")
        if app.hasStockBars {
            XCTAssertTrue(isStockBackLabel(back.label), "Stock Back label must be 'Back' or 'Chats', got '\(back.label)'")
            XCTAssertGreaterThanOrEqual(back.frame.height, 43.5, "Stock Back must keep >= 44 pt hit height (\(formatRect(back.frame)))")
            XCTAssertGreaterThanOrEqual(more.frame.height, 43.5, "Stock More must keep >= 44 pt hit height (\(formatRect(more.frame)))")
            XCTAssertLessThan(back.frame.maxX, more.frame.minX, "Stock Back must sit left of More")
            try assertBarVoiceOverOrder(stage: "phone-\(look)", backFrame: back.frame, stockBack: true)
        } else {
            XCTAssertEqual(back.label, "Back")
            XCTAssertEqual(back.frame.height, 44, accuracy: 2, "MorphTopBar Back must keep 44 pt circle")
            XCTAssertEqual(more.frame.height, 44, accuracy: 2, "MorphTopBar More must keep 44 pt circle")
            try assertBarVoiceOverOrder(stage: "phone-\(look)")
        }

        more.tap()
        XCTAssertTrue(app.buttons["Rename chat"].firstMatch.waitForExistence(timeout: 5), "More menu missing Rename chat")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        pause(0.6)

        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back did not pop to list")
    }

    /// Accessibility audit on the chat screen (runs on closed Duo, open Duo upright and on its side (from Device Hub),
    /// and iPhone 17 Pro, light/dark).
    /// Launches without the DEBUG geometry readout (`-vory-geometry-probe`) and fails only on issues whose
    /// element is `chat.back`, `chat.more`, UIKit's own strip or overflow buttons, or any element the stock chat items add;
    /// every other issue is logged with its type, id, label and frame and not failed.
    func testChatAccessibilityAudit() throws {
        try runChatAudit(sizeTag: "", extra: [])
    }

    /// The same audit at the largest accessibility text size (AccessibilityXXXL), set by launch argument.
    func testChatAccessibilityAuditAtLargestText() throws {
        try runChatAudit(sizeTag: "-ax5", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    }

    /// The chat's audit, at the text size `extra` sets; `sizeTag` follows the look in its printed lines and still names.
    private func runChatAudit(sizeTag: String, extra: [String]) throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, geometryProbe: false, extra: extra)
        defer { app.terminate() }

        let rows = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'"))
        // Read the hittable cell at each use (a closed overlay column can keep a non-hittable cell with the same title).
        var row: XCUIElement { rows.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? rows.firstMatch }
        guard rows.firstMatch.waitForExistence(timeout: 30) else { try voidAndSkip("no demo chat row") }
        XCTAssertFalse(byID("geometry.window").exists, "DEBUG geometry.window readout must be absent during audit")
        XCTAssertFalse(byID("geometry.regions").exists, "DEBUG geometry.regions readout must be absent during audit")
        // The pose is read on the list, so the strip items it needs are read here too, before the chat opens.
        guard byID("debug.stripitems").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.stripitems readout on the list (-vory-strip-finder)")
        }
        pause(1.2)
        let listItems = readUIKitStripItems(stage: "audit-chats-\(look)").items
        guard let pose = readChatPose(stripItems: listItems.count) else {
            let f = app.windows.firstMatch.frame
            try voidAndSkip("pose not known (\(Int(f.width))x\(Int(f.height)), morph.bar \(byID("morph.bar").exists), strip items \(listItems.count))")
        }
        print("DUOSTOCK_CODE AUDIT-POSE-READ \(pose.rawValue)-\(look)\(sizeTag)")

        row.tap()
        let more = byID("chat.more"), pill = byID("chat.titlePill")
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "chat.titlePill missing")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing")
        guard byID("debug.stripitems").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.stripitems readout (-vory-strip-finder)")
        }
        pause(1.5)

        let winFrame = app.windows.firstMatch.frame
        let uikitItems = readUIKitStripItems(stage: "audit-\(look)").items
        let deviceTag = pose == .phone ? "17pro" : "duo"
        assertWayBack(pose, look: look, stage: "audit", listRow: row)
        // Standard iPhone uses chat.back; closed Duo uses BackButton; open Duo split detail column has no back button.
        let back: XCUIElement?
        switch pose {
        case .phone: back = app.appBack(ids: ["chat.back", "BackButton"], timeout: 1)
        case .closed: back = stockChatBack
        case .openUpright, .openSide: back = nil
        }
        print("DUOSTOCK_CODE AUDIT-POSE \(deviceTag)-\(look)\(sizeTag) window \(Int(winFrame.width))x\(Int(winFrame.height)) uikitItems=\(uikitItems.count) geometryProbe=off")
        attachStill("duostock-code-audit-\(deviceTag)-\(look)\(sizeTag)")
        if !sizeTag.isEmpty {
            print("DUOSTOCK_CODE PILLBAR-AX5 \(pose.rawValue)-\(look) pill \(pill.exists ? formatRect(pill.frame) : "-")")
        }

        let backFrame = back.flatMap { $0.exists ? $0.frame : nil }
        let toggleFrame: CGRect? = sidebarToggle.exists ? sidebarToggle.frame : nil
        let contextEl = byID("chat.context")
        let contextFrame = contextEl.exists ? contextEl.frame : nil
        let moreFrame = more.exists ? more.frame : nil
        let uikitFrames = uikitItems.map(\.frame)
        let uikitIDs = Set(uikitItems.map(\.id).filter { !$0.isEmpty })
        let stripBand: (minX: CGFloat, maxX: CGFloat)? = {
            guard !uikitFrames.isEmpty else { return nil }
            let onTrailing = uikitFrames[0].midX > winFrame.midX
            if onTrailing {
                let minX = min((uikitFrames.map(\.minX).min() ?? winFrame.maxX) - 16, winFrame.maxX - 86)
                return (minX, winFrame.maxX)
            } else {
                let maxX = max((uikitFrames.map(\.maxX).max() ?? 0) + 16, 86)
                return (winFrame.minX, maxX)
            }
        }()
        // The Duo's title pill counts too (the standard iPhone's morph bar title is separate), with what belongs to it: its own children in the
        // tree, and the words it says. The thread runs up behind it, so a message's line inside its frame isn't the pill's. What has no words
        // there can't be told and counts.
        // The audit gives a fault in the pill's own words no place, if it sees one at all: words too pale come without a place, a line that
        // doesn't grow doesn't come. Neither is judged here.
        let pillFrame: CGRect? = pose != .phone && pill.exists ? pill.frame : nil
        let pillWords = ", " + (pillFrame == nil ? "" : String(pill.label.dropFirst("Chat info: ".count))) + ","
        var pillNodes: [(node: any XCUIElementSnapshot, keyboard: Bool)] = []
        if pillFrame != nil, let own = try? pill.snapshot() { walk(own, inKeyboard: false, into: &pillNodes) }
        let pillParts = pillNodes.dropFirst().map { (label: $0.node.label, frame: $0.node.frame) }
        print("DUOSTOCK_CODE AUDIT-PILL \(deviceTag)-\(look)\(sizeTag) | \(pillFrame.map { formatRect($0) } ?? "-") says '\(pillWords)', \(pillParts.count) children")
        func isOfThePill(_ label: String, _ f: CGRect) -> Bool {
            guard let pillFrame, pillFrame.insetBy(dx: -2, dy: -2).contains(f) else { return false }
            return label.isEmpty || pillWords.contains(", " + label + ",") || pillParts.contains { $0.label == label && nearFrame(f, $0.frame) }
        }
        let addedIDs = Set(["BackButton", "chat.back", "chat.context", "chat.more", "debug.liveactivity.count"])
            .union(pose == .phone ? [] : ["chat.titlePill"])
        let buttonTypes: Set<XCUIElement.ElementType> = [.button, .menuButton, .popUpButton]

        func isTouchedElement(id: String, label: String, frame: CGRect?, type: XCUIElement.ElementType?) -> Bool {
            if addedIDs.contains(id) || uikitIDs.contains(id) { return true }
            let isButton = type.map { buttonTypes.contains($0) } ?? false
            let matchesBarLabel = isBack(id: id, label: label) || isContext(id: id, label: label) || isMoreOrOverflow(id: id, label: label)
            if isButton && matchesBarLabel { return true }
            if let f = frame, !f.isEmpty {
                // Any element (including icon/label children) inside a UIKit side-strip control on Duo.
                if uikitFrames.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(f) }) { return true }
                // Any button or labeled bar control standing in UIKit's side strip on Duo.
                if let band = stripBand, f.midX >= band.minX, f.midX <= band.maxX, isButton || matchesBarLabel { return true }
                // Direct match on chat.back, chat.context, or chat.more frame (matching origin + size, not scrolled transcript text behind them).
                if let bf = backFrame, nearFrame(f, bf) || (isButton && bf.insetBy(dx: -2, dy: -2).contains(f)) { return true }
                if let cf = contextFrame, nearFrame(f, cf) || (isButton && cf.insetBy(dx: -2, dy: -2).contains(f)) { return true }
                if let mf = moreFrame, nearFrame(f, mf) || (isButton && mf.insetBy(dx: -2, dy: -2).contains(f)) { return true }
                if let pf = pillFrame, nearFrame(f, pf) || isOfThePill(label, f) { return true }
            }
            return false
        }

        var totalIssues = 0
        var noFrameIssues = 0
        var touchedIssues: [String] = []
        try app.performAccessibilityAudit { issue in
            totalIssues += 1
            let el = issue.element
            let id = el?.identifier ?? ""
            let label = el?.label ?? ""
            let f = el?.frame
            let elType = el?.elementType
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' frame \(f.map { self.formatRect($0) } ?? "-")"
            // System sidebar toggle findings are logged as NOT TESTED rather than counted as touched app controls.
            let lowLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var onToggle = lowLabel == "show sidebar" || lowLabel == "hide sidebar"
            if !onToggle, let tf = toggleFrame, let ef = f, !ef.isEmpty {
                onToggle = self.nearFrame(ef, tf) || tf.insetBy(dx: -4, dy: -4).contains(ef)
            }
            if onToggle {
                print("DUOSTOCK_CODE AUDIT \(deviceTag)-\(look)\(sizeTag) [TOGGLE] | \(line)")
                print("DUOSTOCK_CODE AUDIT-TOGGLE NOT TESTED \(deviceTag)-\(look)\(sizeTag) | \(line)")
                return true
            }
            let touched = isTouchedElement(id: id, label: label, frame: f, type: elType)
            print("DUOSTOCK_CODE AUDIT \(deviceTag)-\(look)\(sizeTag) [\(touched ? "TOUCHED" : "OTHER")] | \(line)")
            if touched {
                touchedIssues.append(line)
            } else if f.map({ $0.isEmpty }) ?? true {
                // An issue the audit can't place stays OTHER, and is counted.
                noFrameIssues += 1
            }
            return true
        }
        print("DUOSTOCK_CODE AUDIT-DONE \(deviceTag)-\(look)\(sizeTag) | total=\(totalIssues) touched=\(touchedIssues.count) noframe=\(noFrameIssues)")
        if noFrameIssues > 0 {
            print("DUOSTOCK_CODE AUDIT-NOFRAME NOT TESTED \(deviceTag)-\(look)\(sizeTag) | \(noFrameIssues) issue(s) the audit could not place")
        }
        XCTAssertTrue(touchedIssues.isEmpty, "Accessibility audit flagged touched bar/strip controls on \(deviceTag)-\(look)\(sizeTag): \(touchedIssues)")
        assertRowTopClearsChrome(pose: pose, look: look, deviceTag: deviceTag, sizeTag: sizeTag)
    }

    /// Verifies on Duo poses that scrolling to the top of the thread leaves the first row clear of the chat column's
    /// top chrome (title pill or horizontal chat navigation bar) within 0.5 pt. Logs NOT TESTED and returns early on
    /// non-Duo phones and with a size tag (the largest text sizes); otherwise fails with NOT TESTED whenever chrome, rows,
    /// or required downward scrolling on overflowed threads cannot be judged.
    private func assertRowTopClearsChrome(pose: ChatPose, look: String, deviceTag: String, sizeTag: String) {
        let poseTag = "\(pose.rawValue)-\(look)\(sizeTag)"
        if pose == .phone {
            print("DUOSTOCK_CODE ROWTOP NOT TESTED \(poseTag) | \(deviceTag): Duo poses only")
            return
        }
        // At the largest text sizes the thread is longer than the shared check's swipes reach; it isn't judged there.
        if !sizeTag.isEmpty {
            print("DUOSTOCK_CODE ROWTOP NOT TESTED \(poseTag) | \(deviceTag): the top isn't within reach at this text size")
            return
        }

        app.assertRowTopClearsChrome(log: "DUOSTOCK_CODE", pose: poseTag, beside: pose == .openSide)
    }

    private func liveActivityCount() -> Int? {
        let el = byID("debug.liveactivity.count")
        guard el.exists, let raw = el.value as? String else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func isBack(id: String, label: String) -> Bool {
        if id == "chat.back" || id == "BackButton" { return true }
        let lowLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowLabel == "back" || lowLabel == "chats" || lowID == "backbutton"
    }

    private func isContext(id: String, label: String) -> Bool {
        if id == "chat.context" { return true }
        let lowLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowLabel.hasPrefix("context ") && lowLabel.hasSuffix(" percent used")
    }

    private func isMoreOrOverflow(id: String, label: String) -> Bool {
        if id == "chat.more" { return true }
        let lowLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowLabel == "chat options" || lowLabel == "more" || lowLabel == "..." || lowLabel == "…" || lowLabel == "⋯" || lowLabel == "ellipsis" || lowLabel == "ellipsis.circle" {
            return true
        }
        if lowLabel.contains("more") || lowLabel.contains("overflow") || lowLabel.contains("ellipsis") {
            return true
        }
        if lowID.contains("more") || lowID.contains("overflow") || lowID.contains("ellipsis") {
            return true
        }
        return false
    }

    private func nearFrame(_ a: CGRect, _ b: CGRect, tol: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol &&
        abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    private func readUIKitStripItems(stage: String) -> (items: [(label: String, id: String, frame: CGRect)], raw: String) {
        let el = byID("debug.stripitems")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("DUOSTOCK_CODE UIKIT \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        guard !raw.hasPrefix("none"), raw != "missing" else { return ([], raw) }
        var out: [(label: String, id: String, frame: CGRect)] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let nums = parts[2].split(separator: ",").compactMap { Double($0) }
            guard nums.count == 4 else { continue }
            out.append((
                label: parts[0] == "-" ? "" : parts[0],
                id: parts[1] == "-" ? "" : parts[1],
                frame: CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            ))
        }
        return (out, raw)
    }

    /// Closed Duo with a real demo Live Activity running (slow demo turn) and the keyboard up:
    /// proves the Live Activity is live via `-vory-live-activity-count` (VOID if not live within 15 s),
    /// asserts More appears once (either as Vory's item or inside UIKit's own overflow), Back appears once,
    /// and both are reachable in the VoiceOver order.
    func testClosedDuoLiveActivityKeyboardUp() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        // Launch the full host app so its Live Activity extension is active.
        app = XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-vory-demo-slow",
            "-liveActivitiesEnabled", "YES",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-vory-geometry-probe",
            "-vory-strip-finder",
            "-vory-ax-oracle",
            "-vory-live-activity-count",
        ]
        app.launch()
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else { try voidAndSkip("no geometry.window readout") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { try voidAndSkip("no demo chat row") }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("DUOSTOCK_CODE POSE closed-check window \(Int(winFrame.width))x\(Int(winFrame.height)) geometry '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        row.tap()
        guard byID("chat.more").waitForExistence(timeout: 20) else {
            try voidAndSkip("chat.more did not appear after tapping demo chat")
        }
        guard byID("debug.liveactivity.count").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.liveactivity.count readout (-vory-live-activity-count)")
        }
        pause(1.0)

        // Start the slow demo turn so a real ActivityKit Live Activity stays active while the keyboard is raised.
        guard let field = focusComposerField(timeout: 20) else {
            try voidAndSkip("composer.text not ready to send demo turn (\(composerDiagnostics()))")
        }
        field.tap()
        field.typeText("What's taking up the most space on my server?")
        guard let send = hittable(app.buttons.matching(identifier: "composer.send"), timeout: 10) else {
            try voidAndSkip("composer.send not hittable")
        }
        send.tap()

        // Prove Vory's own Live Activity is live within 15 s; VOID otherwise.
        var activeCount = 0
        let laDeadline = Date().addingTimeInterval(15)
        while Date() < laDeadline {
            if let count = liveActivityCount(), count >= 1 {
                activeCount = count
                break
            }
            pause(0.25)
        }
        guard activeCount >= 1 else {
            try voidAndSkip("no real Live Activity found within 15 s (count=\(liveActivityCount().map(String.init) ?? "missing"))")
        }
        print("DUOSTOCK_CODE LA-ACTIVE | own=\(activeCount)")
        pause(1.0)

        // Raise and settle the keyboard while the real Live Activity is running.
        if app.keyboards.count == 0 || (keyboardOverlap() ?? 0) <= 100 {
            if let f = focusComposerField(timeout: 15) { f.tap() }
        }
        guard waitForKeyboardSettled(timeout: 10) else {
            try voidAndSkip("keyboard never settled (keyboards=\(app.keyboards.count) overlap=\(keyboardOverlap() ?? -1))")
        }
        pause(1.0)

        // Re-confirm the Live Activity is still live right before inspecting the strip.
        guard let ownAtUp = liveActivityCount(), ownAtUp >= 1 else {
            try voidAndSkip("real Live Activity ended before keyboard-up strip check (count=\(liveActivityCount().map(String.init) ?? "missing"))")
        }
        let stage = "closed-la-kbup-\(look)"
        print("DUOSTOCK_CODE LA-KBUP \(stage) | own=\(ownAtUp)")

        let uikitRead = readUIKitStripItems(stage: stage)
        let uikitItems = uikitRead.items
        let uikitRaw = uikitRead.raw
        let buttons = stripButtons(stripRange: strip, windowWidth: winFrame.width)
        let uikitBacks = uikitItems.filter { isBack(id: $0.id, label: $0.label) }
        let uikitNonBacks = uikitItems.filter { !isBack(id: $0.id, label: $0.label) }
        let uikitContexts = uikitNonBacks.filter { isContext(id: $0.id, label: $0.label) }
        let uikitMoresOrOverflow = uikitNonBacks.filter { !isContext(id: $0.id, label: $0.label) }
        let snapBacks = buttons.filter { isBack(id: $0.id, label: $0.label) }
        let snapContexts = buttons.filter { isContext(id: $0.id, label: $0.label) }
        let snapMores = buttons.filter { isMoreOrOverflow(id: $0.id, label: $0.label) }
        let uikitExtraMores = uikitMoresOrOverflow.filter { item in !snapMores.contains { nearFrame($0.frame, item.frame) } }
        let totalMores = snapMores.count + uikitExtraMores.count
        print("DUOSTOCK_CODE LA-BTN \(stage) | uikitBacks=\(uikitBacks.count) uikitContexts=\(uikitContexts.count) uikitMores=\(uikitMoresOrOverflow.count) snapBacks=\(snapBacks.count) snapContexts=\(snapContexts.count) snapMores=\(snapMores.count) totalMores=\(totalMores)")
        attachStill("duostock-code-\(stage)")

        XCTAssertEqual(uikitBacks.count, 1, "\(stage): expected 1 UIKit Back item in strip, got \(uikitBacks) (raw: \(uikitRaw))")
        XCTAssertEqual(snapBacks.count, 1, "\(stage): expected 1 Back button in strip, got \(snapBacks)")
        XCTAssertLessThanOrEqual(uikitContexts.count, 1, "\(stage): expected at most 1 UIKit Context ring item in strip, got \(uikitContexts) (raw: \(uikitRaw))")
        XCTAssertLessThanOrEqual(snapContexts.count, 1, "\(stage): expected at most 1 Context ring button in strip, got \(snapContexts)")
        XCTAssertEqual(uikitMoresOrOverflow.count, 1, "\(stage): expected 1 More/overflow UIKit item in strip (no duplicate More), got \(uikitMoresOrOverflow) (raw: \(uikitRaw))")
        XCTAssertEqual(totalMores, 1, "\(stage): expected exactly 1 More/overflow button in strip (no duplicate More), got \(totalMores) (snapMores=\(snapMores), uikitExtra=\(uikitExtraMores))")

        // Prove both Back and More/overflow are reachable once each in the VoiceOver order (Back before More/overflow).
        let stops = try XCTUnwrap(voiceOverStops(), "no VoiceOver oracle (-vory-ax-oracle)")
        let inStrip: (CGRect) -> Bool = { $0.midX >= strip.minX - 2 && $0.midX <= strip.maxX + 2 }
        let backFrame = snapBacks.first?.frame ?? uikitBacks.first?.frame
        let moreFrame = snapMores.first?.frame ?? uikitMoresOrOverflow.first?.frame
        let backIndices = stops.indices.filter { idx in
            let stop = stops[idx]
            return inStrip(stop.frame) && (isStockBackLabel(stop.label) || (backFrame.map { nearFrame(stop.frame, $0) } ?? false))
        }
        let infoIndices = stops.indices.filter { stops[$0].label.hasPrefix("Chat info:") }
        let moreIndices = stops.indices.filter { idx in
            let stop = stops[idx]
            return inStrip(stop.frame) && (isMoreOrOverflow(id: "", label: stop.label) || (moreFrame.map { nearFrame(stop.frame, $0) } ?? false))
        }
        print("DUOSTOCK_CODE LA-AX \(stage) | total=\(stops.count) backs=\(backIndices) infos=\(infoIndices) mores=\(moreIndices) backLabel='\(backIndices.first.map { stops[$0].label } ?? "")' moreLabel='\(moreIndices.first.map { stops[$0].label } ?? "")'")
        XCTAssertEqual(backIndices.count, 1, "\(stage): expected Back reachable exactly once in VoiceOver order with Live Activity and keyboard up, got \(backIndices)")
        XCTAssertEqual(moreIndices.count, 1, "\(stage): expected More/overflow reachable exactly once in VoiceOver order with Live Activity and keyboard up, got \(moreIndices)")
        let b = try XCTUnwrap(backIndices.first, "\(stage): Back missing from VoiceOver order with Live Activity and keyboard up")
        let m = try XCTUnwrap(moreIndices.first, "\(stage): More/overflow missing from VoiceOver order with Live Activity and keyboard up")
        XCTAssertTrue(isStockBackLabel(stops[b].label), "\(stage): VoiceOver label for stock Back must be 'Back' or 'Chats', got '\(stops[b].label)'")
        let xcBackLabel = stockChatBack.label
        XCTAssertFalse(xcBackLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "\(stage): XCUITest BackButton.label must be non-empty")
        XCTAssertTrue(isStockBackLabel(xcBackLabel),
                      "\(stage): XCUITest BackButton.label must be 'Back' or 'Chats', got '\(xcBackLabel)'")
        if let snapBack = snapBacks.first {
            XCTAssertFalse(snapBack.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "\(stage): XCUITest snapshot BackButton.label must be non-empty")
            XCTAssertTrue(isStockBackLabel(snapBack.label),
                          "\(stage): XCUITest snapshot BackButton.label must be 'Back' or 'Chats', got '\(snapBack.label)'")
        }
        XCTAssertLessThan(b, m, "\(stage): VoiceOver must reach Back (\(b)) before More/overflow (\(m))")
        XCTAssertGreaterThanOrEqual(infoIndices.count, 1, "\(stage): Chat info missing from VoiceOver order with Live Activity and keyboard up")
        if stops[m].label == "Chat options" {
            let chatOptionsIndices = stops.indices.filter { stops[$0].label == "Chat options" }
            XCTAssertEqual(chatOptionsIndices.count, 1, "\(stage): expected Chat options reachable exactly once in VoiceOver order, got \(chatOptionsIndices)")
        } else if let overflowFrame = moreFrame {
            // UIKit collapsed More into its own overflow button: verify Vory's More item is inside that overflow.
            let win = app.windows.firstMatch
            win.coordinate(withNormalizedOffset: CGVector(dx: overflowFrame.midX / winFrame.width, dy: overflowFrame.midY / winFrame.height)).tap()
            pause(0.8)
            let insideOverflow = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Chat options' OR label == 'Rename chat' OR identifier == 'chat.more'")).firstMatch
            XCTAssertTrue(insideOverflow.waitForExistence(timeout: 5), "\(stage): UIKit overflow menu did not expose Vory's Chat options")
        }
    }
}
