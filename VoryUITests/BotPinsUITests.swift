import XCTest

/// The pinned bots and groups on top of the Bots tab: the faces, the rows that go and come back, and the sheet that puts them in order (#522).
///
/// Most run in the demo, which has five bots and one group and forgets its pins when the app ends. The seventh, the order after a start, a group
/// deleted elsewhere and a bot that waits need the mock (HERMES_E2E_URL / TOKEN / BUNDLE, r11d or newer, with --extra-bots 7). They leave groups at the mock.
/// Every test with the mock has a gateway id of its own, so no pin is left from the one before. HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class BotPinsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }

    override func setUp() { continueAfterFailure = false }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func say(_ words: String) { print("BOTPINS \(look) \(words)") }
    private func f(_ r: CGRect) -> String { String(format: "%.1f..%.1f x %.1f..%.1f", r.minX, r.maxX, r.minY, r.maxY) }
    /// Every screen: the open Duo's isn't the main one.
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "botpins-\(look)-\(name)", app: app, includeAllScreens: true) }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }

    private func mockAddress() throws -> (url: String, token: String, bundle: String) {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"], !url.isEmpty, !token.isEmpty, !bundle.isEmpty
        else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        return (url, token, bundle)
    }

    /// The Bots tab, in the demo or at the mock with the gateway id `gateway`.
    private func openTheTab(_ part: String, mock gateway: UUID? = nil, extra: [String] = []) throws {
        let args = ["-companionPromptShown", "YES", "-launchTab", "bots", "-restore.openChat", "none", "-colorSchemePreference", look] + extra
        if let gateway {
            let (url, token, bundle) = try mockAddress()
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-vory-demo-gateway-id", gateway.uuidString] + args
        } else {
            let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
            app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
            app.launchArguments = ["-vory-demo"] + args
        }
        app.launch()
        guard wait(40, until: { self.rows.firstMatch.exists || self.faces.firstMatch.exists }) else { throw XCTSkip("NOT TESTED: \(part): nobody in the list") }
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) window \(Int(w.width))x\(Int(w.height))")
        pause(2)
    }

    private var rows: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.row.' OR identifier BEGINSWITH 'bots.group.'")) }
    private var faces: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.pin.'")) }
    private func rowIDs() -> [String] { rows.allElementsBoundByIndex.filter(\.exists).map { ($0.identifier, $0.frame.minY) }.sorted { $0.1 < $1.1 }.map(\.0) }
    /// The faces as they're read: by rows, and in each from the left.
    private func faceIDs() -> [String] {
        let all: [(id: String, frame: CGRect)] = faces.allElementsBoundByIndex.filter(\.exists).map { ($0.identifier, $0.frame) }
        func isBefore(_ a: CGRect, _ b: CGRect) -> Bool {
            if abs(a.minY - b.minY) > 20 { return a.minY < b.minY }
            return a.minX < b.minX
        }
        return all.sorted { isBefore($0.frame, $1.frame) }.map(\.id)
    }
    /// "bots.row.gizmo" is the row of "bots.pin.bot.gizmo", "bots.group.<id>" that of "bots.pin.group.<id>".
    private func faceID(of row: String) -> String {
        row.hasPrefix("bots.group.") ? "bots.pin.group." + row.dropFirst("bots.group.".count) : "bots.pin.bot." + row.dropFirst("bots.row.".count)
    }

    private func choose(_ item: String, from e: XCUIElement, _ part: String) throws {
        e.press(forDuration: 1.2)
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), "\(part): the menu has no \(item)")
        button.tap()
        pause(1.5)
    }
    private func swipe(_ item: String, _ row: XCUIElement, _ part: String) throws {
        row.swipeRight()
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(part): the swipe has no \(item)")
        button.tap()
        pause(1.5)
    }
    private func pin(_ row: String, _ part: String) throws {
        let e = any(row)
        guard e.exists, e.isHittable else { throw XCTSkip("NOT TESTED: \(part): no \(row) in reach") }
        try choose("Pin", from: e, part)
        XCTAssertTrue(any(faceID(of: row)).waitForExistence(timeout: 5), "\(part): \(row) has no face after Pin")
    }
    private func backToTheList(_ part: String, _ e: XCUIElement) throws {
        // Beside the list, on the open Duo, the only page has no Back. There the list is in view, or Show Sidebar brings it.
        if [669, 951].contains(Int(app.windows.firstMatch.frame.width)) {
            let show = app.buttons["Show Sidebar"].firstMatch
            if !e.isHittable, show.waitForExistence(timeout: 5) { show.tap() }
        } else {
            try XCTUnwrap(app.appBack(ids: ["group.back", "BackButton", "chat.back", "page.back"]), "\(part): no Back").tap()
        }
        XCTAssertTrue(wait(10) { e.exists && e.isHittable }, "\(part): no way back to the list")
        pause(1)
    }

    // MARK: In the demo

    /// A bot by the menu, a bot and the group by the swipe: each gets its face and loses its row. A tap on a face opens what its row opened:
    /// the Bot Chat, the page of a bot without one, the group. Unpin brings each row back.
    func testAPinIsAFaceAndNoRow() throws {
        try openTheTab("pin")
        defer { app.terminate() }
        let before = rowIDs()
        guard let group = before.first(where: { $0.hasPrefix("bots.group.") }), before.contains("bots.row.gizmo"), before.contains("bots.row.default") else {
            throw XCTSkip("NOT TESTED: pin: the demo's rows are \(before)")
        }
        guard faceIDs().isEmpty else { throw XCTSkip("NOT TESTED: pin: something is pinned already") }
        try pin("bots.row.gizmo", "menu")
        try swipe("Pin", any("bots.row.default"), "swipe, a bot")
        try swipe("Pin", any(group), "swipe, a group")
        let pinned = ["bots.row.gizmo", "bots.row.default", group]
        XCTAssertEqual(faceIDs(), pinned.map(faceID), "the faces, in the order they were pinned")
        XCTAssertEqual(rowIDs(), before.filter { !pinned.contains($0) }, "the rows that are left")
        still("three")
        let gizmo = any(faceID(of: "bots.row.gizmo")), sprout = any(faceID(of: "bots.row.default")), friends = any(faceID(of: group))
        say("PIN faces | '\(gizmo.label)' '\(sprout.label)' '\(friends.label)'")
        XCTAssertEqual([gizmo.label, sprout.label, friends.label], ["Gizmo, pinned", "Sprout, pinned", "Weekend projects, group chat, pinned"])

        gizmo.tap()
        XCTAssertTrue(any("chat.titlePill").waitForExistence(timeout: 15), "the face doesn't open the Bot Chat")
        try backToTheList("the Bot Chat", gizmo)
        sprout.tap()
        XCTAssertTrue(app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 15), "the face of a bot without a Bot Chat doesn't open its page")
        try backToTheList("the bot's page", sprout)
        friends.tap()
        XCTAssertTrue(any("group.header").waitForExistence(timeout: 15), "the group's face doesn't open the group")
        try backToTheList("the group", friends)

        for id in pinned {
            // A long press on one face is that one's menu, not another's in the same row of the list.
            try choose("Unpin", from: any(faceID(of: id)), "unpin")
            XCTAssertTrue(any(id).waitForExistence(timeout: 5), "\(id) isn't back after Unpin")
            XCTAssertFalse(any(faceID(of: id)).exists, "\(id) still has its face")
        }
        XCTAssertEqual(Set(rowIDs()), Set(before))
        say("PIN DONE")
    }

    /// All six pinned: two rows of faces, no row under them, and the page doesn't say that there are no bots.
    func testEverybodyPinned() throws {
        try openTheTab("all")
        defer { app.terminate() }
        let before = rowIDs()
        guard before.count == 6 else { throw XCTSkip("NOT TESTED: all: \(before.count) in the demo, not six") }
        for row in before { try pin(row, "all") }
        still("all")
        XCTAssertEqual(rowIDs(), [])
        XCTAssertEqual(faceIDs(), before.map(faceID))
        XCTAssertFalse(app.staticTexts["No Bots"].exists, "the page says there are no bots")
        for face in faces.allElementsBoundByIndex { XCTAssertTrue(face.isHittable, "\(face.identifier) can't be tapped") }
        // The last way out: the faces still have their menu.
        try choose("Unpin", from: any(faceID(of: before[0])), "all")
        XCTAssertEqual(rowIDs(), [before[0]])
        say("ALL DONE | \(before.count) faces")
    }

    /// With none pinned, three and six: every face and row is clear of the open Duo's strip and of the window's edges, and no face stands on another one.
    /// On the closed Duo iOS runs a list's cells under the strip and moves only what's in them. There a row counts by what the picture shows of it: it
    /// ends no later than the search field.
    func testNothingReachesIntoTheStrip() throws {
        try openTheTab("strip")
        defer { app.terminate() }
        let before = rowIDs(), window = app.windows.firstMatch.frame, strip = app.sideStrip(), field = app.searchFields.firstMatch
        guard before.count == 6 else { throw XCTSkip("NOT TESTED: strip: \(before.count) in the demo, not six") }
        var free = (left: window.minX, right: window.maxX)
        if let strip, !strip.frame.isEmpty { if strip.edge == "leading" { free.left = strip.frame.maxX } else { free.right = strip.frame.minX } }
        say("STRIP \(strip.map { "\($0.edge) \(f($0.frame))" } ?? "none") free \(free.left)..\(free.right)")
        // The strip's glass begins two points before its buttons, so the picture is read up to four before them.
        let isClosed = window.width < 500 && window.height < window.width * 1.6, reach = free.right - 4
        if isClosed {
            guard strip?.edge == "trailing", field.exists, field.frame.width > 200, field.frame.maxX < reach else { throw XCTSkip("NOT TESTED: strip: the closed Duo without a strip or a search field to measure by") }
        }
        var measured = 0
        func check(_ count: Int) throws {
            let all = (faces.allElementsBoundByIndex + rows.allElementsBoundByIndex).filter(\.exists).map { ($0.identifier, $0.frame) }
            XCTAssertEqual(all.count, 6, "\(count) pinned: not everybody is there")
            let picture = try isClosed ? XCTUnwrap(app.screenshot().image.cgImage, "no picture of the screen") : nil
            for (id, frame) in all {
                if let picture, !id.hasPrefix("bots.pin.") {
                    let part = CGRect(x: window.minX + 2, y: frame.minY, width: reach - window.minX - 2, height: frame.height), limit = field.frame.maxX
                    let end = try XCTUnwrap(BotsListUITests.lastDrawn(in: part, of: picture, window), "\(count) pinned: nothing is drawn of \(id) in \(f(part))")
                    say("PLACE \(count) \(id) \(f(frame)), drawn up to \(end), field up to \(limit)")
                    XCTAssertLessThanOrEqual(end, limit + 0.5, "\(count) pinned: \(id) is drawn past the search field, towards the strip")
                    measured += 1
                } else {
                    say("PLACE \(count) \(id) \(f(frame))")
                    XCTAssertTrue(frame.minX >= free.left - 0.5 && frame.maxX <= free.right + 0.5, "\(count) pinned: \(id) \(f(frame)) reaches out of \(free)")
                }
            }
            for (i, a) in all.enumerated() { for b in all[(i + 1)...] {
                let both = a.1.intersection(b.1)
                XCTAssertTrue(both.isNull || both.width < 1 || both.height < 1, "\(count) pinned: \(a.0) and \(b.0) stand on each other")
            } }
            still("strip-\(count)")
        }
        try check(0)
        for (i, row) in before.enumerated() {
            try pin(row, "strip")
            if i == 2 || i == 5 { try check(i + 1) }
        }
        say("STRIP DONE by the \(strip == nil ? "window" : "strip"), \(measured) rows by the picture")
    }

    /// In a search a pinned bot is an ordinary row, and the faces come back after it.
    func testASearchFindsAPinnedBotAsARow() throws {
        try openTheTab("search")
        defer { app.terminate() }
        try pin("bots.row.gizmo", "search")
        let face = any(faceID(of: "bots.row.gizmo")), field = app.searchFields.firstMatch
        if !(field.exists && field.isHittable) { app.buttons["Search"].firstMatch.tap(); _ = field.waitForExistence(timeout: 5) }
        guard field.exists, field.isHittable else { throw XCTSkip("NOT TESTED: search: no search field") }
        field.tap()
        field.typeText("Giz")
        XCTAssertTrue(any("bots.row.gizmo").waitForExistence(timeout: 5), "the search doesn't find the pinned bot")
        XCTAssertFalse(face.exists, "the face stands beside its row")
        XCTAssertEqual(rowIDs(), ["bots.row.gizmo"])
        still("search")
        let end = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', 'close'}")).firstMatch
        guard end.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: search: no way out of the search") }
        end.tap()
        XCTAssertTrue(face.waitForExistence(timeout: 8), "the face isn't back after the search")
        XCTAssertFalse(any("bots.row.gizmo").exists, "the row stays after the search")
        say("SEARCH DONE")
    }

    /// At the largest text size there are no faces: the pinned ones are rows on top, in their order.
    func testAtTheLargestTextThePinnedOnesAreRowsOnTop() throws {
        try openTheTab("largest", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        defer { app.terminate() }
        let before = rowIDs()
        // The second in the list, so that being on top shows something.
        guard before.count > 1, any(before[1]).isHittable else { throw XCTSkip("NOT TESTED: largest: no second row in reach") }
        try choose("Pin", from: any(before[1]), "largest")
        XCTAssertEqual(faceIDs(), [], "a face at the largest text size")
        XCTAssertEqual(rowIDs().first, before[1], "the pinned one isn't on top")
        still("largest")
        say("LARGEST DONE | '\(any(before[1]).label)'")
    }

    /// The accessibility audit, every type, judged on four faces in the demo. What's let by is listed by kind and by element, each once; all else is
    /// red. "Partially unsupported" is let by only because the second half holds: at XXXL, the largest size with faces, each name is larger than at
    /// the usual size. At the accessibility sizes there are rows.
    func testTheFacesPassTheAudit() throws {
        try openTheTab("audit")
        defer { app.terminate() }
        continueAfterFailure = true
        let four = Array(rowIDs().prefix(4))
        guard four.count == 4 else { throw XCTSkip("NOT TESTED: audit: \(four.count) in the list") }
        let row = any(four[0]).frame.height
        for id in four { try pin(id, "audit") }
        let before = boxes("AUDIT before")
        guard before.count == 4 else { throw XCTSkip("NOT TESTED: audit: \(before.count) faces, not four") }
        let names = Set(faces.allElementsBoundByIndex.map { String($0.label.prefix { $0 != "," }) })
        still("audit")
        var issues: [(type: XCUIAccessibilityAuditType, words: String, id: String, label: String, box: CGRect)] = []
        try app.performAccessibilityAudit { issue in
            issues.append((issue.auditType, issue.compactDescription, issue.element?.identifier ?? "", issue.element?.label ?? "", issue.element?.frame ?? .zero))
            return true
        }
        guard !issues.isEmpty else { throw XCTSkip("NOT TESTED: audit: no finding at all, so nothing shows that it looked") }
        // The list can move by some points for the audit, so the boxes count that stand after it.
        let after = boxes("AUDIT after")
        // Contrast: a reading. The names are black on white in the picture; that the audit means the face's color isn't shown.
        var byDesign: Set<String> = ["contrast | Gizmo", "contrast | Weekend projects", "contrast | Quill",
                                     "grows partly | Gizmo", "grows partly | Weekend projects", "grows partly | Quill", "grows partly | Sprout",
                                     "clipped | Weekend projects"]
        // On the Duo it says the same of Sprout's face.
        if [466, 669, 951].contains(Int(app.windows.firstMatch.frame.width)) { byDesign.insert("contrast | Sprout") }
        let known: Set<String> = ["clipped | Search bots", "grows partly | Bots"]
        var seen: Set<String> = [], red: [String] = []
        for issue in issues {
            let kind = switch issue.type {
            case .contrast: "contrast"
            case .textClipped: "clipped"
            case .dynamicType where issue.words.contains("partially unsupported"): "grows partly"
            default: "'\(issue.words)'"
            }
            let isFace = issue.id.hasPrefix("bots.pin.") || names.contains(issue.label)
                || !issue.box.isEmpty && after.values.contains { $0.insetBy(dx: -4, dy: -4).contains(issue.box) }
            let key = "\(kind) | \(issue.label)", isFirst = seen.insert(key).inserted
            let verdict = isFirst && isFace && byDesign.contains(key) ? "BY DESIGN" : isFirst && !isFace && known.contains(key) ? "KNOWN, NOT ON A FACE" : isFace ? "FOUND" : "FOUND, NOT ON A FACE"
            let line = "\(key) | '\(issue.words)' id '\(issue.id)' \(f(issue.box))"
            say("AUDIT \(verdict) \(line)")
            if verdict.hasPrefix("FOUND") { red.append(line) }
        }
        for key in byDesign.union(known).subtracting(seen).sorted() { say("AUDIT not there this time | \(key)") }
        XCTAssertEqual(red, [], "the audit found more than what's let by")

        app.terminate()
        try openTheTab("audit at XXXL", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"])
        guard rowIDs().prefix(4).elementsEqual(four) else { throw XCTSkip("NOT TESTED: audit: other rows at XXXL") }
        let largeRow = any(four[0]).frame.height
        say("AUDIT the first row's height | \(row), at XXXL \(largeRow)")
        guard largeRow > row + 3 else { throw XCTSkip("NOT TESTED: audit: the rows don't grow either, so the size didn't take") }
        for id in four { try pin(id, "audit at XXXL") }
        let large = boxes("AUDIT at XXXL")
        still("audit-xxxl")
        XCTAssertEqual(Set(large.keys), Set(before.keys), "other faces at XXXL")
        // The picture keeps its size, so only the name can make the box taller.
        for (id, box) in large { XCTAssertGreaterThan(box.height, (before[id]?.height ?? .infinity) + 3, "\(id): the name isn't larger at XXXL") }
        say("AUDIT DONE | \(issues.count) findings, \(red.count) more than what's let by; \(large.count) names larger at XXXL")
    }
    private func boxes(_ part: String) -> [String: CGRect] {
        var all: [String: CGRect] = [:]
        for face in faces.allElementsBoundByIndex { all[face.identifier] = face.frame }
        for id in faceIDs() { say("\(part) | \(id) \(f(all[id] ?? .zero))") }
        return all
    }

    /// The audit of the sheet as it stands, then the button behind the minus: its word, its kind and its size, and a press takes its pin away. The
    /// audit doesn't see a swipe button that's out, it says nothing even about white on yellow. So nothing here speaks for the button's color.
    func testTheSheetPassesTheAuditAndItsMinusUnpins() throws {
        try openTheTab("sheet")
        defer { app.terminate() }
        let three = Array(rowIDs().prefix(3))
        guard three.count == 3 else { throw XCTSkip("NOT TESTED: sheet: \(three.count) in the list") }
        for id in three { try pin(id, "sheet") }
        try choose("Edit Pins…", from: any(faceID(of: three[0])), "sheet")
        guard any("pins.done").waitForExistence(timeout: 8) else { return XCTFail("Edit Pins… opens no sheet") }
        let listed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'pins.row.'"))
        var issues: [(words: String, id: String, label: String, box: CGRect)] = [], red: [String] = []
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .trait]) { issue in
            issues.append((issue.compactDescription, issue.element?.identifier ?? "", issue.element?.label ?? "", issue.element?.frame ?? .zero))
            return true
        }
        for issue in issues {
            // Apple's Done has the app's accent color on glass. Our blue is the same in light and dark, so it stands out less in dark (vory-dev/vory#1107).
            let isKnown = issue.id == "pins.done" && (issue.words == "Contrast nearly passed" || look == "dark" && issue.words == "Contrast failed")
            let line = "'\(issue.words)' label '\(issue.label)' id '\(issue.id)' \(f(issue.box))"
            say("SHEET AUDIT \(isKnown ? "KNOWN" : "FOUND") \(line)")
            if !isKnown { red.append(line) }
        }

        let (row, button) = try tapTheMinus("SHEET", in: listed)
        still("sheet-button")
        XCTAssertEqual(button.label, "Unpin", "the minus takes a pin away and deletes nothing")
        XCTAssertEqual(button.elementType, .button)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44, "too low for a finger")
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, "too narrow for a finger")
        button.tap()
        XCTAssertTrue(wait(5) { !self.any(row).exists }, "\(row) is still there after Unpin")
        XCTAssertEqual(Set(listed.allElementsBoundByIndex.map(\.identifier)).count, 2, "Unpin took more than its own pin")
        say("SHEET UNPINNED | \(row)")

        guard !issues.isEmpty else { throw XCTSkip("NOT TESTED: sheet: the audit found nothing at all, so nothing shows that it looked") }
        XCTAssertEqual(red, [], "the audit found something in Edit Pins")
        say("SHEET DONE | \(issues.count) findings, \(red.count) of them red")
    }

    // MARK: With the mock

    /// The seventh isn't pinned: the sheet says why and has the six. After one is unpinned there it can be.
    func testTheSeventhIsNotPinned() throws {
        try openTheTab("seventh", mock: UUID())
        defer { app.terminate() }
        for _ in 0..<6 {
            guard let next = rowIDs().first(where: { any($0).isHittable }) else { throw XCTSkip("NOT TESTED: seventh: fewer than seven in reach, so it needs --extra-bots") }
            try pin(next, "seventh")
        }
        let six = faceIDs()
        guard let seventh = rowIDs().first(where: { any($0).isHittable }) else { throw XCTSkip("NOT TESTED: seventh: no seventh in reach") }
        try swipe("Pin", any(seventh), "seventh")
        let words = any("pins.most")
        XCTAssertTrue(words.waitForExistence(timeout: 8), "the seventh opens no sheet with its words")
        XCTAssertEqual(words.label, "Six at most. Unpin one first.")
        let listed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'pins.row.'"))
        XCTAssertEqual(Set(listed.allElementsBoundByIndex.map(\.identifier)).count, 6)
        still("seventh")
        let (first, button) = try tapTheMinus("SEVENTH", in: listed), unpinned = first.replacingOccurrences(of: "pins.row.", with: "bots.pin.")
        still("seventh-button")
        XCTAssertEqual(button.label, "Unpin", "the minus takes a pin away and deletes nothing")
        button.tap()
        pause(1)
        any("pins.done").tap()
        pause(1.5)
        XCTAssertEqual(faceIDs(), six.filter { $0 != unpinned }, "\(unpinned) was unpinned in the sheet, and the others keep their order")
        XCTAssertEqual(faceIDs().count, 5)
        try pin(seventh, "after one went")
        XCTAssertEqual(faceIDs().last, faceID(of: seventh))
        say("SEVENTH DONE")
    }

    /// Taps the red minus of the sheet's first row, where the list draws it: the row's name and the button that the tap brings. What the tree has
    /// at that place is printed: a minus of its own, or only the row.
    private func tapTheMinus(_ part: String, in listed: XCUIElementQuery) throws -> (row: String, button: XCUIElement) {
        let first = listed.firstMatch, middle = CGPoint(x: first.frame.midX, y: first.frame.midY), tree = Self.flat(try app.snapshot())
        guard let cell = tree.last(where: { $0.elementType == .cell && $0.frame.contains(middle) })?.frame else { throw XCTSkip("NOT TESTED: \(part): no cell around \(first.identifier) \(f(first.frame))") }
        let circle = CGPoint(x: cell.minX + 32, y: cell.midY)
        for e in tree where e.frame.contains(circle) { say("\(part) at the minus | type \(e.elementType.rawValue) label '\(e.label)' id '\(e.identifier)' \(f(e.frame))") }
        let minus = tree.last { $0.frame.contains(circle) && $0.frame.width < 72 && !$0.frame.isEmpty }
        say(minus.map { "\(part) the minus | in the tree as '\($0.label)', type \($0.elementType.rawValue)" } ?? "\(part) the minus | nothing of its own in the tree, so VoiceOver has no minus there")
        let row = first.identifier, window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: circle.x - window.frame.minX, dy: circle.y - window.frame.minY)).tap()
        pause(1)
        let button = app.buttons.matching(NSPredicate(format: "label IN {'Delete', 'Unpin', 'Remove'}")).firstMatch
        guard button.waitForExistence(timeout: 5) else {
            still("\(part.lowercased())-no-button")
            throw XCTSkip("NOT TESTED: \(part): no button after a tap at \(Int(circle.x)), \(Int(circle.y)), the buttons are \(app.buttons.allElementsBoundByIndex.map(\.label))")
        }
        say("\(part) the button | '\(button.label)' \(f(button.frame))")
        return (row, button)
    }

    private static func flat(_ e: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] { [e] + e.children.flatMap { flat($0) } }

    /// The last of three goes to the front in the sheet, and stands there after a start.
    func testTheOrderStaysAfterAStart() throws {
        let gateway = UUID()
        try openTheTab("order", mock: gateway)
        for row in rowIDs().filter({ any($0).isHittable }).prefix(3) { try pin(row, "order") }
        let was = faceIDs()
        guard was.count == 3 else { throw XCTSkip("NOT TESTED: order: \(was.count) faces, not three") }
        try choose("Edit Pins…", from: any(was[0]), "order")
        guard any("pins.done").waitForExistence(timeout: 8) else { return XCTFail("Edit Pins… opens no sheet") }
        XCTAssertFalse(any("pins.most").exists, "words about six with three pinned")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Reorder'")).allElementsBoundByIndex.filter(\.isHittable).sorted { $0.frame.minY < $1.frame.minY }
        guard handles.count == 3 else { throw XCTSkip("NOT TESTED: order: \(handles.count) handles in the sheet") }
        handles[2].press(forDuration: 0.6, thenDragTo: handles[0], withVelocity: .slow, thenHoldForDuration: 0.6)
        pause(1)
        still("order-sheet")
        any("pins.done").tap()
        pause(1.5)
        let now = faceIDs()
        guard now != was else { throw XCTSkip("NOT TESTED: order: the drag moved nothing") }
        XCTAssertEqual(now, [was[2], was[0], was[1]])
        app.terminate()
        try openTheTab("order again", mock: gateway)
        defer { app.terminate() }
        XCTAssertTrue(faces.firstMatch.waitForExistence(timeout: 10), "no pins after a start")
        XCTAssertEqual(faceIDs(), now, "another order after a start")
        still("order-again")
        say("ORDER DONE | \(now)")
    }

    /// A pinned group that another device deletes: its face goes, the sheet names it as gone, and Unpin takes it out.
    func testAGroupDeletedElsewhereLosesItsFace() throws {
        let name = "Pinned \(UUID().uuidString.prefix(6))", base = try mockAddress().url
        guard try post("/api/_mock/rooms", ["name": name, "handles": ["default", "work"], "events": 2, "kilobytes": 0]) else { throw XCTSkip("NOT TESTED: gone: the mock made no group") }
        try openTheTab("gone", mock: UUID())
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
        guard row.waitForExistence(timeout: 20), row.isHittable else { throw XCTSkip("NOT TESTED: gone: the group isn't in reach") }
        let group = row.identifier
        try pin(group, "gone")
        try pin("bots.row.work", "gone")
        guard get(base + "/mock/disband-room?room=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) else { throw XCTSkip("NOT TESTED: gone: the mock deleted no group") }
        let face = any(faceID(of: group)), work = any(faceID(of: "bots.row.work"))
        XCTAssertTrue(face.waitForNonExistence(timeout: 20), "a deleted group keeps its face")
        XCTAssertTrue(work.exists, "the other face went with it")
        try choose("Edit Pins…", from: work, "gone")
        let line = any("pins.row.group." + group.dropFirst("bots.group.".count))
        XCTAssertTrue(line.waitForExistence(timeout: 8), "the sheet doesn't have the deleted group")
        XCTAssertTrue(line.label.contains("Not on this gateway"), "the sheet says '\(line.label)'")
        still("gone-sheet")
        try choose("Unpin", from: line, "gone")
        XCTAssertTrue(line.waitForNonExistence(timeout: 5), "Unpin leaves it in the sheet")
        any("pins.done").tap()
        XCTAssertTrue(wait(5) { work.exists && work.isHittable }, "the other pin went too")
        say("GONE DONE")
    }

    /// A pinned bot begins to wait: its face says so, and no face moves. The approval is the mock's own and asks for nothing real; it's settled at
    /// the mock, so nobody approves anything here. The words under the face are part of it for XCUITest: whether they're clear of the name is read
    /// from the still.
    func testAWaitingFaceSaysSoAndNoneMoves() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let base = try mockAddress().url, chat = "20260930_221000_work01", card = "pins-\(UUID().uuidString.prefix(8))"
        try openTheTab("waits", mock: UUID())
        defer { app.terminate() }
        guard let first = rowIDs().first(where: { $0 != "bots.row.work" && any($0).isHittable }) else { throw XCTSkip("NOT TESTED: waits: no second bot in reach") }
        try pin(first, "waits")
        try pin("bots.row.work", "waits")
        let work = any(faceID(of: "bots.row.work"))
        // Its chat is opened once, so the app hears of the approval at once.
        work.tap()
        guard any("chat.titlePill").waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: waits: the face opened no Bot Chat, so the mock's Hermes is too old") }
        pause(3)
        try backToTheList("waits", work)
        func places() -> [CGRect] { faceIDs().map { any($0).frame } }
        let ids = faceIDs(), before = places()
        guard get(base + "/mock/approval?session=\(chat)&id=\(card)&command=echo+made-up") else { throw XCTSkip("NOT TESTED: waits: the mock asked for no approval") }
        let asks = wait(30) { work.label.hasSuffix(", needs you") }
        let label = work.label, ids2 = faceIDs(), after = places()
        still("waits")
        let isSettled = get(base + "/mock/settle?id=\(card)")
        say("WAITS face | '\(label)' | \(before.map(f)) then \(after.map(f))")
        XCTAssertTrue(asks, "an approval waits, and the face says '\(label)'")
        XCTAssertEqual(ids2, ids, "the faces changed places")
        for (a, b) in zip(before, after) { XCTAssertTrue(abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5, "a face moved from \(f(a)) to \(f(b))") }
        guard isSettled else { throw XCTSkip("NOT TESTED: waits: the mock didn't settle its approval") }
        XCTAssertTrue(wait(30) { !work.label.contains("needs you") }, "the approval is over, and the face says '\(work.label)'")
        say("WAITS DONE")
    }

    // MARK: The mock's switches

    private final class Answer: @unchecked Sendable { var isOK = false }
    private func ask(_ request: URLRequest) -> Bool {
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            answer.isOK = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        return done.wait(timeout: .now() + 12) == .success && answer.isOK
    }
    private func get(_ address: String) -> Bool { URL(string: address).map { ask(URLRequest(url: $0, timeoutInterval: 10)) } ?? false }
    private func post(_ path: String, _ body: [String: Any]) throws -> Bool {
        guard let url = URL(string: try mockAddress().url + path) else { return false }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return ask(request)
    }
}
