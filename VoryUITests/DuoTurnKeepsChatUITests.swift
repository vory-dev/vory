import XCTest

/// #831: a chat stays open when the Chats page switches from one column (the stack) to two (the split view) under it.
/// #831's own case is the open Duo turned from upright onto its side; the simulator can't hold the open Duo upright
/// (it reads 951x669 with the bars on the side however it's reached), so that test VOIDs there by shape and is for a
/// real device. The same switch the simulator can make is the closed Duo opening onto its side: one Open press from
/// Device Hub, made by the test runner when the test prints its READY line, never by the test. Stills from an open
/// pose are black on this simulator, so nothing is judged from a still: only the app's readouts (`geometry.window`,
/// `debug.chatpath`) and the element tree. Each test asserts what #831 asks (one chat open, the same chat shown, no
/// "select a chat") and not which layout shows it. Light and dark through `HERMES_E2E_LOOK`.
@MainActor
final class DuoTurnKeepsChatUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func text(_ id: String) -> String {
        let e = byID(id)
        guard e.exists else { return "missing" }
        return e.label.isEmpty ? ((e.value as? String) ?? "") : e.label
    }
    private func void(_ reason: String) throws -> Never {
        print("DUO_TURN VOID: \(reason)")
        throw XCTSkip("VOID: \(reason)")
    }
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }

    private func launch(probes: Bool) {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                    "-colorSchemePreference", look, "-vory-strip-finder", "-vory-ax-oracle"]
        if probes { args += ["-vory-geometry-probe", "-vory-path-probe"] }
        app.launchArguments = args
        app.launch()
    }

    /// The window turned to `landscape` (wider than tall) or back. On its side, with the readout on, `wide` agrees.
    private func waitForShape(landscape: Bool, readout: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let f = app.windows.firstMatch.frame
            if (f.width > f.height) == landscape,
               !(landscape && readout) || text("geometry.window").contains("wide yes") { return true }
            pause(0.2)
        }
        return false
    }

    /// The open Duo upright: 600 to 699 pt wide, taller than wide. Anything else is VOID, never a pass.
    private func requireOpenUpright() throws {
        let f = app.windows.firstMatch.frame
        print("DUO_TURN POSE start-\(look) window \(Int(f.width))x\(Int(f.height)) geo '\(text("geometry.window"))'")
        guard f.width >= 600, f.width < 700, f.width < f.height else {
            try void("not the open Duo upright (\(Int(f.width))x\(Int(f.height)))")
        }
    }

    /// The closed Duo: under 500 pt wide and taller than wide. Anything else is VOID, never a pass, and no READY line
    /// is printed, so no Open press comes.
    private func requireClosed() throws {
        let f = app.windows.firstMatch.frame
        print("DUO_FOLD POSE start-\(look) window \(Int(f.width))x\(Int(f.height))")
        guard f.width < 500, f.width < f.height else {
            try void("not the closed Duo (\(Int(f.width))x\(Int(f.height)))")
        }
    }

    /// A chat on the closed Duo, on the Duo's own host: its way back is UIKit's BackButton (the chat's navigation bar
    /// shows only there). Without it, no READY line, so no Open press.
    private func requireStockBack() throws {
        guard app.buttons.matching(identifier: "BackButton").firstMatch.waitForExistence(timeout: 5) else {
            try void("closed: no stock BackButton with the chat open, so not the Duo's own host")
        }
    }

    /// The one line the runner's one Open press waits for. Printed once per run, only after the closed checks passed,
    /// and flushed, so the runner reads it while the test waits rather than when the test ends.
    private func cueOpen() { print("DUO_FOLD READY-\(look)"); fflush(nil) }

    private var packingRow: XCUIElement {
        let rows = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'"))
        return rows.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? rows.firstMatch
    }

    /// The probe's latest "shown" note, lowercased: the chat a branch showed last, and which branch.
    private func lastShown(_ probe: String) -> String {
        probe.split(separator: "\n").last(where: { $0.contains(" shown ") }).map { $0.lowercased() } ?? "none"
    }
    private func pathCount(_ probe: String) -> String {
        String(probe.split(separator: "\n").first ?? "missing")
    }
    /// The names in the probe's `page appear` notes, oldest first: one for each state the Chats page was made with.
    private func pageNames(_ probe: String) -> [String] {
        probe.split(separator: "\n").compactMap { line in
            line.range(of: "page appear ").map { String(line[$0.upperBound...]) }
        }
    }
    /// The side's first write that emptied a path holding a chat, after the first `body split` the closed lines didn't
    /// hold: its holder, and whether a reselect or the list's pop to the root came after the closed read and before it
    /// ("bump yes"). "none" when no such write came; "unknown" when the side holds no new `body split`.
    private func firstEmptying(_ side: String, after closed: String) -> String {
        let seen = Set(closed.split(separator: "\n").map(String.init))
        let lines = side.split(separator: "\n").map(String.init)
        guard let split = lines.firstIndex(where: { $0.hasSuffix(" body split") && !seen.contains($0) }) else { return "unknown" }
        let empties: (String) -> Bool = { $0.contains(" write ") && $0.contains("->0 ") && !$0.contains(" 0->0 ") }
        guard let at = lines[(split + 1)...].firstIndex(where: empties) else { return "none" }
        let asks: (String) -> Bool = { !seen.contains($0) && ($0.contains(" popToRoot ") || $0.contains(" reselect ")) }
        let bump = lines[..<at].contains(where: asks)
        let words = lines[at].split(separator: " ")
        return "\(words.count > 2 ? String(words[2]) : "?") bump \(bump ? "yes" : "no")"
    }
    /// After the Duo opened, from the side lines the closed read didn't hold: whether the detail stack let a write that
    /// emptied the path go ("drop"), was made again, and showed the Packing list ("split shown"). #831's fix.
    private func settleRead(_ side: String, after closed: String) -> (drop: Bool, again: Bool, shown: Bool) {
        let seen = Set(closed.split(separator: "\n").map(String.init))
        let fresh = side.split(separator: "\n").map(String.init).filter { !seen.contains($0) }
        return (fresh.contains { $0.contains(" detail drop ") },
                fresh.contains { $0.hasSuffix(" detail made again") },
                fresh.contains { $0.lowercased().contains(" shown split packing list") })
    }
    private func printPath(_ stage: String) -> String {
        let p = text("debug.chatpath")
        print("DUO_TURN PATH \(stage)-\(look) | \(p.replacingOccurrences(of: "\n", with: " | "))")
        print("DUO_TURN GEO \(stage)-\(look) | \(text("geometry.window")) | BackButton \(app.buttons.matching(identifier: "BackButton").firstMatch.exists)")
        return p
    }

    /// What #831 asks of each stage: one chat on the path, the Packing list the chat shown last, no "select a chat".
    private func assertChatKept(_ stage: String, _ p: String) {
        XCTAssertEqual(pathCount(p), "count 1", "\(stage)-\(look): the path isn't the one open chat (#831)")
        XCTAssertTrue(lastShown(p).contains("packing list"), "\(stage)-\(look): the chat shown last isn't the Packing list (\(lastShown(p)))")
        XCTAssertFalse(byID("chats.noChat").exists, "\(stage)-\(look): the chat closed and the detail asks to select a chat (#831)")
    }

    /// #831 as reported: the open Duo upright, turned onto its side and back. NOT TESTED on the simulator, where the open
    /// Duo can't be held upright and this VOIDs by shape (`requireOpenUpright`); for a real device.
    func testTheOpenChatStaysThroughATurnBothWays() throws {
        let found = XCUIDevice.shared.orientation
        launch(probes: true)
        defer { XCUIDevice.shared.orientation = found; app.terminate() }
        guard byID("geometry.window").waitForExistence(timeout: 30) else { try void("no geometry.window readout (-vory-geometry-probe)") }
        guard byID("debug.chatpath").waitForExistence(timeout: 5) else { try void("no debug.chatpath readout (-vory-path-probe)") }
        try requireOpenUpright()

        // Upright: open the Packing list, by whichever way upright opens a chat.
        guard packingRow.waitForExistence(timeout: 30) else { try void("no demo chat row") }
        pause(1.0)
        packingRow.tap()
        let opened = Date().addingTimeInterval(15)
        while Date() < opened, !lastShown(text("debug.chatpath")).contains("packing list") { pause(0.2) }
        pause(1.0)
        let upright = printPath("upright")
        guard lastShown(upright).contains("packing list") else { try void("the chat didn't open upright (\(lastShown(upright)))") }
        assertChatKept("upright", upright)

        // On its side: two columns, the same chat.
        XCUIDevice.shared.orientation = .landscapeLeft
        guard waitForShape(landscape: true, readout: true, timeout: 10) else {
            try void("the turn onto its side didn't take (\(text("geometry.window")))")
        }
        pause(1.5)
        let side = printPath("side")
        assertChatKept("side", side)
        XCTAssertTrue(text("geometry.window").contains("open yes"), "side-\(look): the Chats page reads no chat open")

        // Back upright: the same chat.
        XCUIDevice.shared.orientation = .portrait
        guard waitForShape(landscape: false, readout: true, timeout: 10) else {
            try void("the turn back upright didn't take (\(text("geometry.window")))")
        }
        pause(1.5)
        let again = printPath("upright-again")
        assertChatKept("upright-again", again)
        XCTAssertTrue(text("geometry.window").contains("open yes"), "upright-again-\(look): the Chats page reads no chat open")
    }

    /// #831's switch as the simulator makes it: a chat open on the closed Duo (one column, the stack) stays open when
    /// the Duo opens onto its side (two columns, the split view). The Open press is the runner's, one per run, made on
    /// this test's READY line; the test never turns or folds anything. The runner puts the Duo back closed after. It
    /// prints the page's state names before and after (`DUO_FOLD PAGE`): a new one means the page was made again.
    func testTheOpenChatStaysWhenTheClosedDuoOpens() throws {
        launch(probes: true)
        defer { app.terminate() }
        guard byID("geometry.window").waitForExistence(timeout: 30) else { try void("no geometry.window readout (-vory-geometry-probe)") }
        guard byID("debug.chatpath").waitForExistence(timeout: 5) else { try void("no debug.chatpath readout (-vory-path-probe)") }
        try requireClosed()

        // Closed: open the Packing list, pushed on the stack.
        guard packingRow.waitForExistence(timeout: 30) else { try void("no demo chat row") }
        pause(1.0)
        packingRow.tap()
        let opened = Date().addingTimeInterval(15)
        while Date() < opened, !lastShown(text("debug.chatpath")).contains("packing list") { pause(0.2) }
        pause(1.0)
        let closed = printPath("closed")
        guard lastShown(closed).contains("packing list") else { try void("the chat didn't open closed (\(lastShown(closed)))") }
        try requireStockBack()
        guard pathCount(closed) == "count 1", !byID("chats.noChat").exists else {
            try void("closed: the chat isn't the one open path before the press (\(pathCount(closed)))")
        }
        let closedNames = pageNames(closed)
        guard !closedNames.isEmpty else { try void("closed: no page appear note (-vory-path-probe)") }
        assertChatKept("closed", closed)

        // Open onto its side: the runner's one Open press comes on the READY line. Two columns, the same chat.
        cueOpen()
        guard waitForShape(landscape: true, readout: true, timeout: 60) else {
            try void("the Open press didn't come (\(text("geometry.window")))")
        }
        pause(1.5)
        let side = printPath("side")
        let sideNames = pageNames(side)
        let madeAgain = Set(sideNames).subtracting(closedNames).sorted()
        let newNames = sideNames.isEmpty ? "unknown" : (madeAgain.isEmpty ? "none" : madeAgain.joined(separator: ","))
        print("DUO_FOLD PAGE side-\(look) | closed \(closedNames.joined(separator: ",")) | new \(newNames)")
        print("DUO_FOLD WRITER side-\(look) | \(firstEmptying(side, after: closed))")
        let settle = settleRead(side, after: closed)
        print("DUO_FOLD SETTLE side-\(look) | drop \(settle.drop ? "yes" : "no") | made again \(settle.again ? "yes" : "no") | split shown \(settle.shown ? "yes" : "no")")
        assertChatKept("side", side)
        XCTAssertTrue(text("geometry.window").contains("open yes"), "side-\(look): the Chats page reads no chat open")
        XCTAssertTrue(settle.shown, "side-\(look): the split's detail never showed the Packing list (#831)")

        // Returning to the list right after opening: the list stands beside the chat (Hide Sidebar is hittable).
        // When hidden, there is no chat.back: the split's own Show Sidebar brings the list back beside the chat
        // while keeping the selected chat open on the detail path.
        print("DUO_FOLD BACK side-\(look) | before hiding: chat.back exists \(byID("chat.back").exists)")
        let hide = app.buttons["Hide Sidebar"].firstMatch
        let hideFound = hide.waitForExistence(timeout: 5)
        print("DUO_FOLD BACK side-\(look) | Hide Sidebar exists \(hideFound) hittable \(hideFound && hide.isHittable)")
        guard hideFound, hide.isHittable else {
            XCTFail("side-\(look): no hittable Hide Sidebar, so the list isn't beside the chat after opening (#831)")
            return
        }
        hide.tap()
        pause(1.0)
        let back = byID("chat.back")
        print("DUO_FOLD BACK side-\(look) | after hiding: chat.back exists \(back.exists)")
        XCTAssertFalse(back.exists, "side-\(look): chat.back with the list hidden; Show Sidebar is the split's way back")
        let show = app.buttons["Show Sidebar"].firstMatch
        let showFound = show.waitForExistence(timeout: 5)
        print("DUO_FOLD BACK side-\(look) | after hiding: Show Sidebar exists \(showFound) hittable \(showFound && show.isHittable)")
        guard showFound, show.isHittable else {
            XCTFail("side-\(look): no hittable Show Sidebar with the list hidden (#831)")
            return
        }
        let before = pathCount(text("debug.chatpath"))
        show.tap()
        let hideAgain = app.buttons["Hide Sidebar"].firstMatch
        let hideAgainFound = hideAgain.waitForExistence(timeout: 5)
        // Read hittability after the sidebar transition settles.
        pause(1.5)
        let listBack = hideAgainFound && hideAgain.isHittable
        let after = printPath("side-back")
        print("DUO_FOLD BACK side-\(look) | tapped Show Sidebar: before \(before) | after \(pathCount(after)) | list beside again \(listBack)")
        XCTAssertEqual(before, "count 1", "side-\(look): the chat wasn't the one open path when Show Sidebar was tapped (#831)")
        // Showing the list keeps the chat selected on the detail path.
        XCTAssertEqual(pathCount(after), "count 1", "side-\(look): Show Sidebar emptied the open chat's path (#831)")
        XCTAssertTrue(listBack, "side-\(look): Show Sidebar after opening didn't bring the list back beside the chat (#831)")
    }

    /// After the closed Duo opens onto its side with the chat open: each control standing in the side strip has a
    /// spoken label and is reached once in VoiceOver's order, and the accessibility audit finds nothing on those
    /// controls. One Open press, on the READY line, as in the fold test. Run without the geometry and path readouts, as
    /// the other audits are. Focus after opening has no hook: NOT TESTED. A VoiceOver stop counts as a strip item when
    /// it sits on the item's frame; a stop with the same label elsewhere is printed, never counted.
    func testTheSideStripAfterOpeningIsLabeledReachedOnceAndAudited() throws {
        launch(probes: false)
        defer { app.terminate() }
        guard byID("debug.stripitems").waitForExistence(timeout: 30) else { try void("no debug.stripitems readout (-vory-strip-finder)") }
        try requireClosed()
        guard packingRow.waitForExistence(timeout: 30) else { try void("no demo chat row") }
        pause(1.0)
        packingRow.tap()
        guard byID("chat.more").waitForExistence(timeout: 15) else { try void("the chat didn't open closed (no chat.more)") }
        try requireStockBack()
        pause(1.0)

        cueOpen()
        guard waitForShape(landscape: true, readout: false, timeout: 60) else { try void("the Open press didn't come") }
        pause(1.5)
        XCTAssertFalse(byID("chats.noChat").exists, "side-\(look): the chat closed (#831)")

        // "x,y,w,h" as a frame; nil when it doesn't read as four numbers.
        func frame(_ text: String) -> CGRect? {
            let n = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 4 else { return nil }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }

        // The strip's items, as `-vory-strip-finder` reports them: "label|id|x,y,w,h", "-" for none.
        let el = byID("debug.stripitems")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("DUO_TURN STRIP side-\(look) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        var items: [(label: String, id: String, frame: CGRect?)] = []
        if !(raw.hasPrefix("none") || raw == "missing") {
            for line in raw.split(separator: "\n") {
                let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3 else { continue }
                items.append((label: parts[0] == "-" ? "" : parts[0], id: parts[1] == "-" ? "" : parts[1], frame: frame(parts[2])))
            }
        }
        guard !items.isEmpty else { try void("no side-strip items after opening (\(raw))") }

        // VoiceOver's stops, as `-vory-ax-oracle` reports them: "label|x,y,w,h", each kept with its frame. The oracle
        // gives screen points as whole numbers and the strip finder window points in tenths; on the simulator the app's
        // window fills the screen, so the two are the same space and one frame reads against the other.
        let oracle = byID("debug.voiceover")
        guard oracle.waitForExistence(timeout: 5) else { try void("no VoiceOver oracle (-vory-ax-oracle)") }
        let stops = ((oracle.value as? String) ?? "").split(separator: "\n").compactMap { (line: Substring) -> (label: String, frame: CGRect?)? in
            guard let bar = line.lastIndex(of: "|") else { return nil }
            let label = String(line[..<bar])
            let rest = String(line[bar...].dropFirst())
            return (label: label, frame: frame(rest))
        }
        func show(_ f: CGRect?) -> String {
            guard let f else { return "unread" }
            return "\(Int(f.minX.rounded())),\(Int(f.minY.rounded())),\(Int(f.width.rounded())),\(Int(f.height.rounded()))"
        }
        // The split's sidebar toggle is a system control: its VoiceOver reach and audit findings are printed as named
        // NOT TESTED lines rather than asserted. Match it by label (trimmed, lowercased) or by frame within 4 pt.
        let toggle = app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar", "Hide Sidebar"])).firstMatch
        let toggleFrame: CGRect? = toggle.exists ? toggle.frame : nil
        func isToggle(_ label: String, _ f: CGRect?) -> Bool {
            let low = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if low == "show sidebar" || low == "hide sidebar" { return true }
            guard let tf = toggleFrame, let f, !f.isEmpty else { return false }
            let near = abs(f.minX - tf.minX) <= 4 && abs(f.minY - tf.minY) <= 4
                && abs(f.width - tf.width) <= 4 && abs(f.height - tf.height) <= 4
            return near || tf.insetBy(dx: -4, dy: -4).contains(f)
        }

        var checked = 0
        for item in items {
            // The finder's label, else the element's own (by its id).
            let label = (item.label.isEmpty && !item.id.isEmpty ? byID(item.id).label : item.label)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let toggleItem = isToggle(label, item.frame)
            if toggleItem && label.isEmpty {
                print("DUO_TURN AX-TOGGLE NOT TESTED side-\(look) | id '\(item.id)' label '' reached unread")
                continue
            }
            XCTAssertFalse(label.isEmpty, "side-\(look): strip item '\(item.id)' has no spoken label")
            if label.isEmpty { continue }
            if !toggleItem { checked += 1 }
            // A stop with the item's label is the item when its frame's center lies inside the item's frame, so a
            // second stop there still counts and still fails. When either frame doesn't read, the stop counts, so an
            // unread frame can't hide a double. A same-label stop elsewhere (the list column's own title, say) is
            // printed with its frame and named, never counted.
            var reached = 0
            var elsewhere = 0
            for stop in stops where stop.label == label {
                var inside = true
                if let s = stop.frame, let f = item.frame { inside = f.contains(CGPoint(x: s.midX, y: s.midY)) }
                if inside { reached += 1 } else { elsewhere += 1 }
                print("DUO_TURN AX-STOP side-\(look) | label '\(label)' stop \(show(stop.frame)) item \(show(item.frame)) \(inside ? "inside, counted" : "elsewhere, not counted")")
            }
            if elsewhere > 0 {
                print("DUO_TURN AX-ELSEWHERE side-\(look) | label '\(label)': \(elsewhere) same-label stop(s) outside the item's frame, not counted")
            }
            if toggleItem {
                print("DUO_TURN AX-TOGGLE NOT TESTED side-\(look) | id '\(item.id)' label '\(label)' reached \(reached)")
                continue
            }
            print("DUO_TURN AX side-\(look) | id '\(item.id)' label '\(label)' reached \(reached)")
            XCTAssertEqual(reached, 1, "side-\(look): strip item '\(label)' reached \(reached) times in VoiceOver's order")
        }
        guard checked > 0 else { try void("no labeled strip item to check") }

        // The audit: fails only on the strip's items and the chat's bar controls; every other issue is logged.
        let stripIDs = Set(items.map(\.id).filter { !$0.isEmpty })
        let touched: Set<String> = ["BackButton", "chat.back", "chat.more", "chat.context"]
        var total = 0
        var flagged: [String] = []
        try app.performAccessibilityAudit { issue in
            total += 1
            let id = issue.element?.identifier ?? ""
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(issue.element?.label ?? "")'"
            if isToggle(issue.element?.label ?? "", issue.element?.frame) {
                print("DUO_TURN AUDIT side-\(self.look) [TOGGLE] | \(line)")
                print("DUO_TURN AUDIT-TOGGLE NOT TESTED side-\(self.look) | \(line)")
                return true
            }
            let isTouched = stripIDs.contains(id) || touched.contains(id)
            print("DUO_TURN AUDIT side-\(self.look) [\(isTouched ? "TOUCHED" : "OTHER")] | \(line)")
            if isTouched { flagged.append(line) }
            return true
        }
        print("DUO_TURN AUDIT-DONE side-\(look) | total=\(total) touched=\(flagged.count)")
        XCTAssertTrue(flagged.isEmpty, "side-\(look): the audit flagged the strip or the chat's controls: \(flagged)")
    }
}
