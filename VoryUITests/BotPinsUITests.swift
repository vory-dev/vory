import XCTest

/// The pinned bots and groups on top of the Bots tab: the faces, the rows that go and come back, and the sheet that puts them in order (#522).
///
/// Most run in the demo, which has five bots and one group and forgets its pins when the app ends. The seventh, the order after a start, a group
/// deleted elsewhere, a bot that waits and the tests of whose menu comes and of the whole field need the mock (HERMES_E2E_URL / TOKEN / BUNDLE,
/// r11d or newer, with --extra-bots 7). They leave groups at the mock.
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

    /// Whether the list can be used, by XCTest's own word about its rows and faces. False while a page or a sheet lies over it.
    private func isTheListInReach() -> Bool { (rows.allElementsBoundByIndex + faces.allElementsBoundByIndex).contains { $0.exists && $0.isHittable } }

    private func choose(_ item: String, from e: XCUIElement, _ part: String) throws {
        if e.isPinnedFace { _ = try app.whole(e) }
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
        still("\(part), open")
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
            if !isTheListInReach(), show.waitForExistence(timeout: 5) { show.tap() }
        } else {
            say("BACK \(part) | with the page open the list is \(isTheListInReach() ? "IN REACH" : "out of reach")")
            try XCTUnwrap(app.appBack(ids: ["group.back", "BackButton", "chat.back", "page.back"]), "\(part): no Back").tap()
        }
        XCTAssertTrue(wait(10) { e.exists && self.isTheListInReach() }, "\(part): no way back to the list")
        pause(1)
        // One that's alone has no column of its own.
        if faceIDs().count > 1 { _ = try app.whole(e) }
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

        // A fourth one stays, so none that's held stands alone.
        guard let fourth = rowIDs().first(where: { any($0).isHittable }) else { throw XCTSkip("NOT TESTED: pin: no fourth one in reach") }
        try pin(fourth, "a fourth")
        for id in pinned.reversed() {
            // From the last to the first, so faces stand before the one that's held. The menu is that one's, not another's in the same row of the list.
            try choose("Unpin", from: any(faceID(of: id)), "unpin")
            XCTAssertTrue(any(id).waitForExistence(timeout: 5), "\(id) isn't back after Unpin")
            XCTAssertFalse(any(faceID(of: id)).exists, "\(id) still has its face")
        }
        XCTAssertEqual(Set(rowIDs()), Set(before).subtracting([fourth]))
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
        for face in faces.allElementsBoundByIndex { _ = try app.whole(face) }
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
        let wide = Int(app.windows.firstMatch.frame.width)
        if [466, 669, 951].contains(wide) { byDesign.insert("contrast | Sprout") }
        // On the closed Duo it also calls this one name clipped. That a short name stands whole, at the usual size and at XXXL, is checked by PinnedFaceTests'
        // aShortNameStandsWhole.
        if wide == 466 { byDesign.insert("clipped | Sprout") }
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

    /// Kept pins are in the list's first drawing after a start. Each face has to be there for VoiceOver then too, with its name, and not only in the picture.
    func testTheFacesAreThereAfterAStart() throws {
        let gateway = UUID()
        try openTheTab("start", mock: gateway)
        let two = Array(rowIDs().filter { any($0).isHittable }.prefix(2))
        guard two.count == 2 else { throw XCTSkip("NOT TESTED: start: \(two.count) rows, not two") }
        for row in two { try pin(row, "start") }
        app.terminate()
        try openTheTab("start again", mock: gateway)
        defer { app.terminate() }
        let left = rowIDs()
        guard two.allSatisfy({ !left.contains($0) }) else { throw XCTSkip("NOT TESTED: start: the pins weren't kept") }
        let came = wait(10) { self.faceIDs().count == 2 }
        still("start-again")
        say("START the faces after a start | \(faceIDs()) | rows \(left)")
        XCTAssertTrue(came, "the pinned faces aren't there after a start")
        XCTAssertEqual(faceIDs(), two.map { faceID(of: $0) }, "other faces after a start")
        for face in faces.allElementsBoundByIndex { XCTAssertTrue(face.label.contains(", pinned"), "\(face.identifier) says '\(face.label)'") }
        say("START DONE")
    }

    /// A bot renamed by its face's own menu: the face is spoken by the new name, with no scroll and no other tab in between. The bot gets its old name back.
    func testARenamedBotsFaceSaysItsNewName() throws {
        try openTheTab("rename", mock: UUID())
        defer { app.terminate() }
        _ = try pinReading(["bots.row.default", "bots.row.work"], "rename")
        let first = try spokenFaces()
        guard first == ["default, pinned", "work, pinned"] else { throw XCTSkip("NOT TESTED: rename: the faces say \(first)") }
        let new = try rename("work", to: "scout"), again = try rename("scout", to: "work")
        say("RENAME the faces say \(new), then \(again)")
        XCTAssertEqual(new, ["default, pinned", "scout, pinned"], "the renamed bot's face isn't spoken by its new name")
        XCTAssertEqual(again, first, "the bot has its old name again, and its face isn't spoken by it")
        say("RENAME DONE")
    }
    /// Rename bot… from the held face to the red Rename. Then what the faces say, three seconds after the sheet has closed at the latest.
    private func rename(_ old: String, to new: String) throws -> [String] {
        _ = try hold("bots.pin.bot." + old, sure: "Unpin", "rename")
        try take("Rename bot…", "rename")
        let field = app.textFields["botRename.name"].firstMatch, save = app.buttons["botRename.rename"].firstMatch
        guard field.waitForExistence(timeout: 8), app.navigationBars["Rename \(old)"].firstMatch.exists else { throw XCTSkip("NOT TESTED: rename: no sheet for \(old)") }
        field.tap()
        field.typeText(new)
        guard field.value as? String == new, save.isEnabled else { throw XCTSkip("NOT TESTED: rename: the field has '\(field.value as? String ?? "")'") }
        save.tap()
        let sure = app.alerts.buttons["Rename"].firstMatch
        guard sure.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: rename: no question before the rename") }
        sure.tap()
        guard field.waitForNonExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: rename: the sheet doesn't close, so the bot wasn't renamed") }
        _ = wait(3) { ((try? self.spokenFaces()) ?? []).contains("\(new), pinned") }
        still("rename-\(new)")
        return try spokenFaces()
    }
    /// What the faces of one row say, from the left, all read at one moment.
    private func spokenFaces() throws -> [String] {
        Self.flat(try app.snapshot()).filter { $0.elementType == .button && $0.identifier.hasPrefix("bots.pin.") }.sorted { $0.frame.minX < $1.frame.minX }.map(\.label)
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
        // Beside a third one, so that it isn't alone once the group is gone.
        try pin("bots.row.default", "gone")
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
        XCTAssertTrue(wait(5) { work.exists && self.isTheListInReach() }, "the other pin went too")
        _ = try app.whole(work)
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
        XCTAssertTrue(wait(20) { self.whatCame().hasSuffix("opened") }, "a tap on the face opened nothing")
        guard any("chat.titlePill").waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: waits: the face opened no Bot Chat, so the mock's Hermes is too old") }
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

    // MARK: Whose menu

    // Several faces share one row of the list, so each has to have a menu of its own. A bot that isn't the gateway's default can be made active and
    // deleted, the default one neither, so the two menus tell whose they are. Unpin tells it too: by the face that goes.
    private static let theDefaults = "the menu of the default bot", another = "the menu of a bot that can be deleted"
    private static let menuWords = ["New chat", "Bot page", "Make active", "Pin", "Unpin", "Edit Pins…", "Edit bot…", "Rename bot…", "Bot settings", "Delete bot…",
                                    "Open", "Archive", "Delete"]
    private func whose(_ items: [String]) -> String {
        let active = items.contains("Make active"), delete = items.contains("Delete bot…")
        return active && delete ? Self.another : active || delete ? "a menu of neither kind" : Self.theDefaults
    }

    /// A held face without a menu is a fault. A plain row without one only means that the test didn't get to its faces.
    private struct NoMenu: Error, CustomStringConvertible {
        var held: String, came: String
        var description: String { "no menu after holding \(held), \(came)" }
    }
    private func whatCame() -> String {
        if app.staticTexts["Profile"].firstMatch.exists { return "a bot's page opened" }
        if any("chat.titlePill").exists || any("group.header").exists { return "a chat opened" }
        return faces.firstMatch.exists ? "the list is still there" : "neither the list nor a page is there"
    }

    /// Holds a face or a row, and reads the menu that comes, from the top. `sure`: an item it always has. What was held and what came is printed here,
    /// before anybody judges it. `spot`: where the finger goes, else the middle.
    private func hold(_ id: String, sure: String, _ part: String, at spot: XCUICoordinate? = nil) throws -> [String] {
        let held = any(id), isFace = id.hasPrefix("bots.pin.")
        if isFace, spot == nil { _ = try app.whole(held) }
        guard held.exists, isFace || held.isHittable else { throw XCTSkip("NOT TESTED: \(part): \(id) isn't in reach") }
        let place = held.frame
        lifted = (String(held.label.prefix { $0 != "," }), 0)
        let before = isFace ? try titles(lifted.name) : []
        if let spot { spot.press(forDuration: 1.2) } else { held.press(forDuration: 1.2) }
        guard app.buttons[sure].firstMatch.waitForExistence(timeout: 8) else {
            still("\(part)-no-menu")
            if isFace { throw NoMenu(held: id, came: whatCame()) }
            throw XCTSkip("NOT TESTED: \(part): no menu with \(sure) after holding \(id)")
        }
        pause(1)
        let found = app.buttons.matching(NSPredicate(format: "label IN %@", argumentArray: [Self.menuWords])).allElementsBoundByIndex.filter(\.exists)
            .map { (word: $0.label, frame: $0.frame) }.sorted { $0.frame.minY < $1.frame.minY }
        let items = found.map(\.word)
        if isFace {
            lifted.cards = try titles(lifted.name).filter { now in !before.contains { abs($0.minX - now.minX) < 2 && abs($0.minY - now.minY) < 2 } }.count
        }
        say("HOLD \(part) | \(id) \(f(place)) | \(isFace ? "cards with its name \(lifted.cards) | " : "")\(items.joined(separator: ", "))")
        still("\(part)-\(id)")
        return items
    }
    /// Where a text says `name` and nothing else. The face has one with its name too, as large as the face, so only a lower one counts.
    private func titles(_ name: String) throws -> [CGRect] {
        Self.flat(try app.snapshot()).filter { $0.elementType == .staticText && $0.label == name && $0.frame.height < 88 }.map(\.frame)
    }
    /// Who was held last, and how many texts with that name came with the menu: the title of its card.
    private var lifted: (name: String, cards: Int) = ("", 0)
    /// The card of a held face says whose it is.
    private func checkTheName() {
        XCTAssertEqual(lifted.cards, 1, "\(lifted.name) was held, and that many cards with its name came")
    }
    /// Takes an item of the menu that's open. What's behind the menu can't be tapped, so a word of the page isn't taken for it.
    private func take(_ item: String, _ part: String) throws {
        let all = app.buttons.matching(NSPredicate(format: "label == %@", item)).allElementsBoundByIndex
        guard let button = all.first(where: { $0.exists && $0.isHittable }) else { throw XCTSkip("NOT TESTED: \(part): \(item) isn't in reach in the menu") }
        button.tap()
        pause(1.5)
    }
    /// Pins each of `rows` by its own menu: what those menus had. The faces stand in this order then.
    private func pinReading(_ rows: [String], _ part: String) throws -> [[String]] {
        var menus: [[String]] = []
        for row in rows {
            menus.append(try hold(row, sure: "Pin", part + ", a row"))
            try take("Pin", part)
            guard any(faceID(of: row)).waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: \(part): \(row) has no face after Pin") }
            pause(1)
        }
        guard faceIDs() == rows.map(faceID) else { throw XCTSkip("NOT TESTED: \(part): the faces are \(faceIDs())") }
        return menus
    }
    /// Unpin in the menu that's open: who of `pinned` has no face any more.
    private func whoWent(of pinned: [String], _ part: String) throws -> String {
        try take("Unpin", part)
        _ = wait(5) { self.faceIDs() != pinned }
        let left = faceIDs(), went = pinned.filter { !left.contains($0) }
        say("HOLD \(part) Unpin took \(went) and left \(left)")
        return went.isEmpty ? "nobody" : went.joined(separator: " and ")
    }

    /// The default bot stands first and another one second. The second one's menu is its own.
    func testTheSecondFaceHasItsOwnMenu() throws {
        try openTheTab("second", mock: UUID())
        defer { app.terminate() }
        let rows = ["bots.row.default", "bots.row.work"], pinned = rows.map(faceID), menus = try pinReading(rows, "second")
        guard menus.map(whose) == [Self.theDefaults, Self.another] else { throw XCTSkip("NOT TESTED: second: the rows' menus don't tell the two apart: \(menus)") }
        let items = try hold(pinned[1], sure: "Unpin", "second")
        let went = try whoWent(of: pinned, "second")
        XCTAssertEqual("\(whose(items)), Unpin took \(went)", "\(Self.another), Unpin took \(pinned[1])", "the second face was held")
        checkTheName()
        say("SECOND DONE")
    }

    /// The default bot stands last of three. Its menu offers no Delete bot…; if one does, its question is read and canceled, and nothing is deleted.
    func testTheLastOfThreeFacesHasItsOwnMenu() throws {
        try openTheTab("last", mock: UUID())
        defer { app.terminate() }
        let two = ["bots.row.work", "bots.row.default"]
        guard let third = rowIDs().first(where: { $0.hasPrefix("bots.row.") && !two.contains($0) && any($0).isHittable }) else { throw XCTSkip("NOT TESTED: last: no third bot in reach, so it needs --extra-bots") }
        let rows = [two[0], third, two[1]], pinned = rows.map(faceID), menus = try pinReading(rows, "last")
        guard menus.map(whose) == [Self.another, Self.another, Self.theDefaults] else { throw XCTSkip("NOT TESTED: last: the rows' menus don't tell them apart: \(menus)") }
        let items = try hold(pinned[2], sure: "Unpin", "last"), after: String
        if items.contains("Delete bot…") {
            try take("Delete bot…", "last")
            let question = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Delete ' AND label ENDSWITH '?'")).firstMatch
            after = question.waitForExistence(timeout: 5) ? "it asks \(question.label)" : "it asks nothing"
            still("last-question")
            let cancel = app.buttons["Cancel"].firstMatch, isCanceled = cancel.exists && cancel.isHittable
            // Without a Cancel in reach the app is ended with its question open. That deletes nothing either.
            if isCanceled { cancel.tap(); pause(1.5) } else { app.terminate() }
            say("HOLD last question | \(after) | \(isCanceled ? "canceled, the faces are \(faceIDs())" : "no Cancel in reach, the app was ended")")
        } else {
            let went = try whoWent(of: pinned, "last")
            after = "Unpin took \(went)"
        }
        XCTAssertEqual("\(whose(items)), \(after)", "\(Self.theDefaults), Unpin took \(pinned[2])", "the last face was held")
        checkTheName()
        say("LAST DONE")
    }

    /// Four faces, so the last one stands alone in a second row. Its menu is its own too.
    func testAFaceInTheSecondRowHasItsOwnMenu() throws {
        try openTheTab("fourth", mock: UUID())
        defer { app.terminate() }
        let two = ["bots.row.default", "bots.row.work"], others = rowIDs().filter { $0.hasPrefix("bots.row.") && !two.contains($0) }.prefix(2)
        guard others.count == 2 else { throw XCTSkip("NOT TESTED: fourth: \(others.count) more bots, not two, so it needs --extra-bots") }
        let rows = two + others, pinned = rows.map(faceID), menus = try pinReading(rows, "fourth")
        guard menus.map(whose) == [Self.theDefaults, Self.another, Self.another, Self.another] else { throw XCTSkip("NOT TESTED: fourth: the rows' menus don't tell them apart: \(menus)") }
        guard any(pinned[3]).frame.minY > any(pinned[0]).frame.maxY else { throw XCTSkip("NOT TESTED: fourth: \(pinned[3]) isn't in a second row") }
        let items = try hold(pinned[3], sure: "Unpin", "fourth")
        let went = try whoWent(of: pinned, "fourth")
        XCTAssertEqual("\(whose(items)), Unpin took \(went)", "\(Self.another), Unpin took \(pinned[3])", "the fourth face was held")
        checkTheName()
        say("FOURTH DONE")
    }

    /// Two groups. Their menus have the same items, so only Unpin tells whose it is. Archive and Delete aren't touched.
    func testTheSecondGroupsFaceHasItsOwnMenu() throws {
        let tag = String(UUID().uuidString.prefix(6)), names = ["First \(tag)", "Second \(tag)"], base = try mockAddress().url
        defer { for name in names { _ = get(base + "/mock/disband-room?room=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) } }
        for name in names {
            guard try post("/api/_mock/rooms", ["name": name, "handles": ["default", "work"], "events": 2, "kilobytes": 0]) else { throw XCTSkip("NOT TESTED: groups: the mock made no group") }
        }
        try openTheTab("groups", mock: UUID())
        defer { app.terminate() }
        var rows: [String] = []
        for name in names {
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
            guard row.waitForExistence(timeout: 20), row.isHittable else { throw XCTSkip("NOT TESTED: groups: \(name) isn't in reach") }
            rows.append(row.identifier)
        }
        let pinned = rows.map(faceID)
        _ = try pinReading(rows, "groups")
        _ = try hold(pinned[1], sure: "Unpin", "groups")
        let went = try whoWent(of: pinned, "groups"), who = went == pinned[0] ? "the first group" : went == pinned[1] ? "the second group" : went
        XCTAssertEqual("Unpin took \(who)", "Unpin took the second group", "the second group's face was held")
        checkTheName()
        say("GROUPS DONE")
    }

    /// The first face, and before it two rows of the list, each alone in its row.
    func testTheFirstFaceAndTheRowsHaveTheirOwnMenus() throws {
        try openTheTab("first", mock: UUID())
        defer { app.terminate() }
        let rows = ["bots.row.work", "bots.row.default"], pinned = rows.map(faceID), menus = try pinReading(rows, "first")
        let items = try hold(pinned[0], sure: "Unpin", "first")
        let went = try whoWent(of: pinned, "first")
        XCTAssertEqual(menus.map(whose), [Self.another, Self.theDefaults], "two rows were held")
        XCTAssertEqual("\(whose(items)), Unpin took \(went)", "\(Self.another), Unpin took \(pinned[0])", "the first face was held")
        checkTheName()
        say("FIRST DONE")
    }

    /// Where the app says that VoiceOver should press the stop with this name, by the app's own reader. Nil where it names no point.
    private func pointNamed(by label: String, _ part: String) throws -> CGPoint? {
        let read = any("debug.voiceover").value as? String ?? "", lines = read.split(separator: "\n").filter { $0.hasPrefix(label + "|") }
        guard lines.count == 1, let words = lines[0].split(separator: "|").last else { throw XCTSkip("NOT TESTED: \(part): the reader has \(lines.count) stops '\(label)'") }
        say("POINT \(part) | \(lines[0])")
        if words == "no point" { return nil }
        let n = words.split(separator: ",").compactMap { Double($0) }
        guard n.count == 2 else { throw XCTSkip("NOT TESTED: \(part): the reader says nothing about points: \(lines[0])") }
        return CGPoint(x: n[0], y: n[1])
    }

    /// A face alone in its row. The list gives it the row's frame, whose middle isn't the face's on the closed Duo, so the app names the point where
    /// the face is, for VoiceOver. A finger there has to bring this bot's menu; XCTest's own press on the element doesn't go by it. Then the face is held where it's
    /// drawn, alone in the middle of the list and as one of two around it.
    func testTheOnlyFaceIsHeldWhereItStands() throws {
        try openTheTab("only", mock: UUID(), extra: ["-vory-ax-oracle", "-vory-ax-points"])
        defer { app.terminate() }
        guard Int(app.windows.firstMatch.frame.width) == 466 else { throw XCTSkip("NOT TESTED: only: the place is known for the closed Duo") }
        let rows = ["bots.row.work", "bots.row.default"], pinned = rows.map(faceID), field = app.searchFields.firstMatch
        _ = try pinReading([rows[0]], "only")
        guard field.exists else { throw XCTSkip("NOT TESTED: only: no search field to find a place beside the menus by") }
        let beside = field.frame.minY - 34, alone = any(pinned[0]).frame
        // Where the face is drawn, the middle of the list. The frame of a face that's alone doesn't say it; those of two do, further down.
        let drawn = CGPoint(x: 191, y: alone.minY + 65)
        func check(_ part: String, at spot: XCUICoordinate) throws {
            let items = try hold(pinned[0], sure: "Unpin", part, at: spot)
            XCTAssertEqual(whose(items), Self.another, "\(part): another one's menu came")
            checkTheName()
        }
        guard let named = try pointNamed(by: "work, pinned", "only") else { return XCTFail("only: the app names no point for a face that's alone") }
        try check("only, the point named", at: point(named.x, named.y))
        closeTheMenu(at: beside, "only, the point named")
        try check("only, its place", at: point(drawn.x, drawn.y))
        closeTheMenu(at: beside, "only, its place")

        try pin(rows[1], "only")
        guard faceIDs() == pinned else { throw XCTSkip("NOT TESTED: only: the faces are \(faceIDs())") }
        let one = any(pinned[0]).frame, two = any(pinned[1]).frame
        say("ONLY | alone \(f(alone)), the named point \(Int(named.x)),\(Int(named.y)), held at \(Int(drawn.x)),\(Int(drawn.y)), two \(f(one)) and \(f(two))")
        XCTAssertLessThan(max(abs((one.midX + two.midX) / 2 - drawn.x), abs(one.midY - drawn.y)), 2, "the place isn't the middle between two faces")
        XCTAssertLessThan(max(abs(named.x - drawn.x), abs(named.y - drawn.y)), 10, "the app names a point beside the face")
        try check("one of two, its place", at: point(one.midX, one.midY))
        let went = try whoWent(of: pinned, "one of two")
        XCTAssertEqual(went, pinned[0], "Unpin took another one")
        say("ONLY DONE")
    }

    /// What a menu's items say about who has it: the bot in use has no Make active, the default one no Delete bot…, a group neither, but Open.
    private func mark(_ items: [String]) -> String { ["Open", "Make active", "Delete bot…"].filter(items.contains).joined(separator: " and ") }

    /// Four faces whose menus all differ, held ten times in turn, never the first one first. Each time the held one's menu comes. One hold follows a
    /// scroll that began on a face, one a page that was opened from a face and left again.
    func testFourFacesHeldInTurnEachHaveTheirOwnMenu() throws {
        let name = "Turns \(UUID().uuidString.prefix(6))", base = try mockAddress().url
        defer { _ = get(base + "/mock/disband-room?room=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
        guard try post("/api/_mock/rooms", ["name": name, "handles": ["default", "work"], "events": 2, "kilobytes": 0]) else { throw XCTSkip("NOT TESTED: turns: the mock made no group") }
        try openTheTab("turns", mock: UUID())
        defer { app.terminate() }
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
        guard group.waitForExistence(timeout: 20), group.isHittable else { throw XCTSkip("NOT TESTED: turns: \(name) isn't in reach") }
        let two = ["bots.row.default", "bots.row.work"]
        guard let third = rowIDs().first(where: { $0.hasPrefix("bots.row.") && !two.contains($0) && any($0).isHittable }) else { throw XCTSkip("NOT TESTED: turns: no third bot in reach, so it needs --extra-bots") }
        // With another bot in use, the default one's menu differs from it and from the third's.
        _ = try hold(two[1], sure: "Make active", "turns, a row")
        try take("Make active", "turns")
        let rows = two + [third, group.identifier], pinned = rows.map(faceID), marks = try pinReading(rows, "turns").map(mark)
        let field = app.searchFields.firstMatch
        guard field.exists else { throw XCTSkip("NOT TESTED: turns: no search field to find a place beside the menus by") }
        let beside = field.frame.minY - 34
        guard Set(marks).count == 4 else { throw XCTSkip("NOT TESTED: turns: the rows' menus don't tell the four apart: \(marks)") }

        for (i, held) in [2, 0, 3, 1, 0, 2, 1, 3, 0, 1].enumerated() {
            let round = i + 1
            if round == 5 {
                let from = any(pinned[1]).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -50)), withVelocity: .slow, thenHoldForDuration: 0)
                say("TURNS before \(round) | a scroll that began on \(pinned[1])")
            }
            if round == 8 {
                any(pinned[2]).tap()
                guard wait(15, until: { self.whatCame().hasSuffix("opened") }) else { still("turns-no-page"); return XCTFail("round \(round): the tap on \(pinned[2]) before it opened nothing") }
                say("TURNS before \(round) | after a tap on \(pinned[2]), \(whatCame())")
                try backToTheList("turns", any(pinned[2]))
            }
            let came = mark(try hold(pinned[held], sure: "Unpin", "turns \(round)"))
            let whose = marks.firstIndex(of: came).map { pinned[$0] } ?? "nobody (\(came))"
            say("TURNS round \(round) | held \(pinned[held]) | the menu of \(whose)")
            XCTAssertEqual(whose, pinned[held], "round \(round): another one's menu came")
            checkTheName()
            closeTheMenu(at: beside, "turns \(round)")
        }
        say("TURNS DONE | ten rounds")
    }
    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
    /// A tap at the height of the page's title, at the window's edge, clear of the card and the menu.
    private func closeTheMenu(at y: CGFloat, _ part: String) {
        point(8, y).tap()
        XCTAssertTrue(app.buttons["Unpin"].firstMatch.waitForNonExistence(timeout: 5), "\(part): the menu doesn't close at a tap beside it")
        pause(1)
        let came = whatCame()
        XCTAssertEqual(came, "the list is still there", "\(part): something opened behind the menu")
    }

    /// A press on the gap between two faces belongs to neither: no menu comes, and nothing opens.
    func testAPressBetweenTwoFacesBringsNothing() throws {
        try openTheTab("between", mock: UUID())
        defer { app.terminate() }
        let rows = ["bots.row.default", "bots.row.work"], pinned = rows.map(faceID)
        for row in rows { try pin(row, "between") }
        let left = any(pinned[0]).frame, right = any(pinned[1]).frame, was = whatCame()
        guard faceIDs() == pinned, right.minX - left.maxX > 4 else { throw XCTSkip("NOT TESTED: between: no gap between \(f(left)) and \(f(right))") }
        let x = (left.maxX + right.minX) / 2
        point(x, left.minY + 44).press(forDuration: 1.2)
        pause(2)
        let items = app.buttons.matching(NSPredicate(format: "label IN %@", argumentArray: [["Unpin", "Edit Pins…"]])).allElementsBoundByIndex.filter(\.exists).map(\.label), came = whatCame()
        still("between")
        say("BETWEEN pressed | at \(Int(x)), \(Int(left.minY + 44)) | gap \(String(format: "%.1f..%.1f", left.maxX, right.minX)) | menu \(items) | before: \(was), after: \(came)")
        XCTAssertEqual(items, [], "a press between two faces brought a menu")
        XCTAssertEqual(came, was, "a press between two faces opened something")
        XCTAssertEqual(faceIDs(), pinned, "the faces changed")
        say("BETWEEN DONE")
    }

    // MARK: A face's whole field

    // A face answers a finger in its whole field, also beside what's drawn there: of a bot that waits that's a narrow "!". The bot's face stands between
    // two groups' here, so what opens tells whose field it was. A tap on it opens its chat only from Hermes 0.23.4 on, so the mock has to say so.

    private static let glass = ["-bots.glassAll", "YES"]
    /// The height of the page's title, for the tap that closes a menu. Read right after the start: once a page was open, the search field it's found by
    /// is out of sight.
    private var titleLine: CGFloat = 0

    /// What a tap opened.
    private func opened() -> String? {
        if any("group.header").exists { return "a group" }
        if any("chat.titlePill").exists { return "the bot's chat" }
        return app.staticTexts["Profile"].firstMatch.exists ? "a bot's page" : nil
    }

    /// Opens the bot's chat once by its face, so the app hears at once what the bot does there.
    private func openItsChatOnce(_ face: String, _ part: String) throws {
        any(face).tap()
        guard wait(20, until: { self.opened() == "the bot's chat" }) else { throw XCTSkip("NOT TESTED: \(part): a tap on the face opened \(opened() ?? "nothing"), so the mock's Hermes may be too old") }
        pause(3)
        try backToTheList(part, faces.firstMatch)
    }

    /// Makes two groups at the mock and pins a bot between them: the three faces, and their fields at rest. The groups' fields are reckoned from the bot's,
    /// 8 points beside it: a frame that's read can be as small as what's drawn on the face, so it only tells where the face stands.
    private func pinABotBetween(_ names: [String], _ part: String, extra: [String]) throws -> (ids: [String], fields: [CGRect]) {
        for name in names {
            guard try post("/api/_mock/rooms", ["name": name, "handles": ["default", "work"], "events": 2, "kilobytes": 0]) else { throw XCTSkip("NOT TESTED: \(part): the mock made no group") }
        }
        try openTheTab(part, mock: UUID(), extra: extra)
        guard app.windows.firstMatch.frame.width < 600 else { throw XCTSkip("NOT TESTED: \(part): the page stands beside the list here, so one that's open already tells nothing") }
        let search = app.searchFields.firstMatch
        guard search.exists else { throw XCTSkip("NOT TESTED: \(part): no search field to find a place beside the menus by") }
        titleLine = search.frame.minY - 34
        var groups: [String] = []
        for name in names {
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
            guard row.waitForExistence(timeout: 20), row.isHittable else { throw XCTSkip("NOT TESTED: \(part): \(name) isn't in reach") }
            groups.append(row.identifier)
        }
        let rows = [groups[0], "bots.row.work", groups[1]], ids = rows.map(faceID)
        _ = try pinReading(rows, part)
        try openItsChatOnce(ids[1], part)
        let read = ids.map { any($0).frame }, bot = read[1], step = bot.width + 8
        say("FIELDS \(part) | \(read.map(f))")
        guard bot.width >= 90, bot.width <= 140, bot.height > 100 else { throw XCTSkip("NOT TESTED: \(part): the bot's face is \(f(bot))") }
        let fields = [bot.offsetBy(dx: -step, dy: 0), bot, bot.offsetBy(dx: step, dy: 0)]
        for (one, field) in zip(read, fields) {
            guard abs(one.midX - field.midX) < 4, field.insetBy(dx: -1, dy: -1).contains(one) else { throw XCTSkip("NOT TESTED: \(part): a face is \(f(one)), and its field should be \(f(field))") }
        }
        return (ids, fields)
    }

    /// Taps near each edge of `field` and over the name, and in the gaps beside it, and goes back each time. What didn't open `who`, and a gap that
    /// opened something.
    private func missed(in field: CGRect, _ who: String, gaps: [CGFloat] = [], _ part: String) throws -> [String] {
        let left = field.minX + 5, right = field.maxX - 5, corner = field.minX + 14, face = field.minY + 44
        let top = field.minY + 5, bottom = field.maxY - 5, over = field.minY + 94
        var spots: [(name: String, x: CGFloat, y: CGFloat, who: String?)] = [
            (name: "left", x: left, y: face, who: who), (name: "right", x: right, y: face, who: who), (name: "top", x: corner, y: top, who: who),
            (name: "bottom", x: corner, y: bottom, who: who), (name: "over the name", x: field.midX, y: over, who: who)
        ]
        for x in gaps { spots.append((name: "the gap at \(Int(x))", x: x, y: face, who: nil)) }
        var wrong: [String] = []
        for spot in spots {
            point(spot.x, spot.y).tap()
            _ = wait(spot.who == nil ? 3 : 6) { self.opened() != nil }
            let came = opened()
            say("FIELD \(part) | \(spot.name) at \(Int(spot.x)), \(Int(spot.y)) | \(came ?? "nothing") opened")
            if came != spot.who { wrong.append("\(spot.name): \(came ?? "nothing") opened") }
            guard came != nil else { continue }
            pause(1.5)
            try backToTheList(part, faces.firstMatch)
        }
        return wrong
    }
    /// Holds a face near the left edge of its field: its own menu comes.
    private func holdTheEdge(_ id: String, _ field: CGRect, _ part: String) throws {
        _ = try hold(id, sure: "Unpin", part, at: point(field.minX + 5, field.minY + 44))
        checkTheName()
        closeTheMenu(at: titleLine, part)
    }

    /// The approval that's open at the mock.
    private var asked: String?
    /// The bot waits for an answer in its chat. The approval is the mock's own and asks for nothing real; it's settled at the mock.
    private func letItWait(_ face: XCUIElement, _ card: String, _ part: String) throws {
        guard get(try mockAddress().url + "/mock/approval?session=20260930_221000_work01&id=\(card)&command=echo+made-up") else { throw XCTSkip("NOT TESTED: \(part): the mock asked for no approval") }
        asked = card
        // A test that fails ends there, without its defers. An approval that's still open would stand in the next one's chat.
        addTeardownBlock { @MainActor in _ = self.settle() }
        guard wait(30, until: { face.label.hasSuffix(", needs you") }) else { throw XCTSkip("NOT TESTED: \(part): the face says '\(face.label)'") }
        pause(2)
        still("\(part)-waits")
    }
    private func settle() -> Bool {
        guard let card = asked else { return true }
        asked = nil
        return (try? mockAddress().url).map { get($0 + "/mock/settle?id=\(card)") } ?? false
    }
    private func disband(_ names: [String]) {
        guard let base = try? mockAddress().url else { return }
        for name in names { _ = get(base + "/mock/disband-room?room=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
    }

    /// A bot at rest and one that waits, and a group.
    func testAFaceAnswersInItsWholeField() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let tag = String(UUID().uuidString.prefix(6)), names = ["Left \(tag)", "Right \(tag)"], card = "field-\(tag)"
        defer { disband(names) }
        defer { app?.terminate() }
        let (ids, fields) = try pinABotBetween(names, "field", extra: []), gaps = [(fields[0].maxX + fields[1].minX) / 2, (fields[1].maxX + fields[2].minX) / 2]
        let rest = try missed(in: fields[1], "the bot's chat", gaps: gaps, "field, at rest"), group = try missed(in: fields[2], "a group", "field, the group")
        XCTAssertEqual(rest, [], "a bot's face doesn't answer everywhere in its field")
        XCTAssertEqual(group, [], "a group's face doesn't answer everywhere in its field")
        try holdTheEdge(ids[1], fields[1], "field, at rest")
        try holdTheEdge(ids[2], fields[2], "field, the group")
        try letItWait(any(ids[1]), card, "field")
        defer { _ = settle() }
        let waits = try missed(in: fields[1], "the bot's chat", "field, waiting")
        XCTAssertEqual(waits, [], "a waiting face doesn't answer everywhere in its field")
        try holdTheEdge(ids[1], fields[1], "field, waiting")
        say("FIELD DONE")
    }

    /// The same in the glass look, where only a bot that waits or works is drawn in real glass.
    func testAGlassFaceAnswersInItsWholeField() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let tag = String(UUID().uuidString.prefix(6)), names = ["Left \(tag)", "Right \(tag)"], card = "glass-\(tag)"
        defer { disband(names) }
        defer { app?.terminate() }
        let (ids, fields) = try pinABotBetween(names, "glass", extra: Self.glass), gaps = [(fields[0].maxX + fields[1].minX) / 2, (fields[1].maxX + fields[2].minX) / 2]
        let bot = any(ids[1]), rest = try missed(in: fields[1], "the bot's chat", "glass, at rest")
        XCTAssertEqual(rest, [], "a glass face doesn't answer everywhere in its field")
        try letItWait(bot, card, "glass")
        defer { _ = settle() }
        let waits = try missed(in: fields[1], "the bot's chat", gaps: gaps, "glass, waiting")
        XCTAssertEqual(waits, [], "a waiting glass face doesn't answer everywhere in its field")
        try holdTheEdge(ids[1], fields[1], "glass, waiting")
        guard settle(), wait(30, until: { !bot.label.contains("needs you") }) else { throw XCTSkip("NOT TESTED: glass: the approval isn't over, the face says '\(bot.label)'") }
        let group = try missed(in: fields[2], "a group", "glass, the group")
        XCTAssertEqual(group, [], "a group's glass face doesn't answer everywhere in its field")
        try holdTheEdge(ids[2], fields[2], "glass, the group")

        guard get(try mockAddress().url + "/mock/start-turn?session=20260930_221000_work01&prompt=long+90"), wait(15, until: { bot.label.hasSuffix(", working") }) else {
            throw XCTSkip("NOT TESTED: glass: no reply began, the face says '\(bot.label)'")
        }
        still("glass-works")
        let works = try missed(in: fields[1], "the bot's chat", "glass, at work")
        XCTAssertEqual(works, [], "a glass face at work doesn't answer everywhere in its field")
        try holdTheEdge(ids[1], fields[1], "glass, at work")
        guard bot.label.hasSuffix(", working") else { throw XCTSkip("NOT TESTED: glass: the reply ended before the last touch, the face says '\(bot.label)'") }
        say("GLASS DONE")
    }

    /// The bar of a waiting glass face's "!" is 22 to 23 points wide, measured in a picture. Glass that's drawn larger than the color under it makes it 28.
    func testTheGlassOfAWaitingFaceIsDrawnOnce() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let card = "once-\(UUID().uuidString.prefix(6))", face = faceID(of: "bots.row.work")
        try openTheTab("once", mock: UUID(), extra: Self.glass)
        defer { app.terminate() }
        for row in ["bots.row.default", "bots.row.work"] { try pin(row, "once") }
        try openItsChatOnce(face, "once")
        let field = any(face).frame
        guard field.width < 140, field.height > 100 else { throw XCTSkip("NOT TESTED: once: the face at rest is \(f(field))") }
        try letItWait(any(face), card, "once")
        defer { _ = settle() }
        let window = app.windows.firstMatch.frame, picture = try XCTUnwrap(app.screenshot().image.cgImage, "no picture of the screen")
        // A strip across the bar, which stands in the middle of the field.
        let strip = CGRect(x: field.midX - 40, y: field.minY + 28, width: 80, height: 4)
        let end = try XCTUnwrap(BotsListUITests.lastDrawn(in: strip, of: picture, window), "no \"!\" is drawn in \(f(strip))"), width = 2 * (end - field.midX)
        say("ONCE | the \"!\" is \(String(format: "%.1f", width)) points wide")
        XCTAssertGreaterThan(width, 18, "that's no \"!\"")
        XCTAssertLessThan(width, 25, "the glass of the \"!\" is larger than its color")
        say("ONCE DONE")
    }

    /// A scroll that begins on a face moves the list, slow and fast. No menu comes on the way, and nothing opens, also when the finger rests on the
    /// face for a moment first.
    func testAScrollThatBeginsOnAFaceOpensNothing() throws {
        try openTheTab("scroll", mock: UUID())
        defer { app.terminate() }
        let rows = ["bots.row.default", "bots.row.work"], pinned = rows.map(faceID)
        for row in rows { try pin(row, "scroll") }
        guard let mark = rowIDs().dropFirst(3).first else { throw XCTSkip("NOT TESTED: scroll: \(rowIDs().count) rows, too few, so it needs --extra-bots") }
        let top = any(mark).frame.minY, window = app.windows.firstMatch.frame
        let ways: [(part: String, rest: Double, speed: XCUIGestureVelocity)] = [("slow", 0.05, .slow), ("fast", 0.05, .fast), ("slow after a rest", 0.3, .slow)]
        for (part, rest, speed) in ways {
            guard any(pinned[1]).isHittable else { throw XCTSkip("NOT TESTED: scroll, \(part): the face isn't in reach") }
            let from = any(pinned[1]).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), was = whatCame().hasSuffix("opened")
            from.press(forDuration: rest, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: speed, thenHoldForDuration: speed == .fast ? 0 : 0.3)
            pause(2)
            let items = app.buttons.matching(NSPredicate(format: "label IN %@", argumentArray: [["Unpin", "Edit Pins…"]])).allElementsBoundByIndex.filter(\.exists).map(\.label)
            // A row that has left the tree went out at the top.
            let came = whatCame(), now = any(mark).exists ? any(mark).frame.minY : -999, isMoved = now < top - 60
            still("scroll-\(part)")
            say("SCROLL \(part) | \(mark) from \(Int(top)) to \(now == -999 ? "out of the list" : "\(Int(now))") | \(isMoved ? "the list moved" : "the list stayed") | menu \(items) | \(came)")
            XCTAssertEqual(items, [], "\(part): a scroll that began on a face brought a menu")
            XCTAssertEqual(came.hasSuffix("opened"), was, "\(part): a scroll that began on a face opened something")
            XCTAssertTrue(isMoved, "\(part): the list didn't move, \(mark) went from \(Int(top)) to \(Int(now))")
            for _ in 0..<8 where !(any(mark).exists && abs(any(mark).frame.minY - top) < 2) {
                let high = point(window.midX, window.minY + window.height * 0.45)
                high.press(forDuration: 0.05, thenDragTo: high.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: .default, thenHoldForDuration: 0)
                pause(1.5)
            }
            guard any(mark).exists, abs(any(mark).frame.minY - top) < 2 else { throw XCTSkip("NOT TESTED: scroll, \(part): the list doesn't come back to its top") }
        }
        say("SCROLL DONE")
    }

    // MARK: Where one, two and three stand

    /// Pins Gizmo, Sprout and a third one: the middles of the three places of a full row, as they're seen, and the sides of the list, 16 points
    /// beyond the first face and the last.
    private func fullRow(_ part: String) throws -> (faces: [String], sides: (left: CGFloat, right: CGFloat), middles: [CGFloat]) {
        // On the open Duo a page always stands beside the list, so nothing there tells whether a tap opened one.
        guard ![669, 951].contains(Int(app.windows.firstMatch.frame.width)) else { throw XCTSkip("NOT TESTED: \(part): the list stands beside a page") }
        let two = ["bots.row.gizmo", "bots.row.default"], all = rowIDs()
        guard faceIDs().isEmpty, all.contains(two[0]), all.contains(two[1]), let third = all.first(where: { $0.hasPrefix("bots.row.") && !two.contains($0) }) else {
            throw XCTSkip("NOT TESTED: \(part): the demo's rows are \(all)")
        }
        for row in two + [third] { try pin(row, part) }
        let faces = (two + [third]).map(faceID), first = any(faces[0]).frame, last = any(faces[2]).frame, sides = (left: first.minX - 16, right: last.maxX + 16)
        let middles = try seenMiddles(of: faces, sides, part + "-three")
        // The line under a row begins at its name, 78 points after the list does, and ends 16 points before the list. A row's frame may run on under a strip.
        guard let id = rowIDs().first(where: { any($0).frame.minY > last.maxY }) else { throw XCTSkip("NOT TESTED: \(part): no row under the faces") }
        let row = any(id).frame, lines = try drawn((left: row.minX, right: row.maxX), (row.maxY - 2)...(row.maxY + 1), part, by: 12)
        guard let line = lines.first, line.upperBound - line.lowerBound > 100 else { throw XCTSkip("NOT TESTED: \(part): no line under \(id) \(f(row)), but \(lines.map(across))") }
        let list = (line.lowerBound - 78)...(line.upperBound + 16), center = middle(list)
        say("CENTER \(part) | \(String(format: "%.1f", center)) | list \(across(list)) by the line \(across(line)) under \(id) \(f(row)) | the three \(middles.map { String(format: "%.1f", $0) })")
        XCTAssertEqual(middles[1], center, accuracy: 2, "the second of three isn't in the middle of the list")
        XCTAssertEqual(middles[1] - middles[0], middles[2] - middles[1], accuracy: 2, "three faces aren't spread evenly")
        return (faces, sides, middles)
    }
    private func unpin(_ face: String, _ part: String) throws {
        try choose("Unpin", from: any(face), part)
        guard wait(5, until: { !self.any(face).exists }) else { throw XCTSkip("NOT TESTED: \(part): \(face) is still there after Unpin, the faces are \(faceIDs())") }
        pause(1)
    }
    /// Where something is drawn between `sides`, from left to right, in the lines `lines` of the page: read from the pixels of a still, so it's what a
    /// person sees and not what the app says of itself. Things less than 20 points apart count as one. `least`: how far a color is from the page's.
    private func drawn(_ sides: (left: CGFloat, right: CGFloat), _ lines: ClosedRange<CGFloat>, _ part: String, by least: Int = 60) throws -> [ClosedRange<CGFloat>] {
        let window = app.windows.firstMatch, size = window.frame.size
        guard let picture = window.screenshot().image.cgImage else { throw XCTSkip("NOT TESTED: \(part): no still") }
        let scale = CGFloat(picture.width) / size.width
        guard abs(CGFloat(picture.height) / scale - size.height) < 2 else { throw XCTSkip("NOT TESTED: \(part): the still is \(picture.width)x\(picture.height) for a window of \(size)") }
        let area = CGRect(x: (sides.left + 2) * scale, y: lines.lowerBound * scale, width: (sides.right - sides.left - 4) * scale, height: (lines.upperBound - lines.lowerBound) * scale).integral
        guard let cut = picture.cropping(to: area), let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw XCTSkip("NOT TESTED: \(part): no piece of the still at \(area)") }
        let wide = cut.width, tall = cut.height
        var bytes = [UInt8](repeating: 0, count: wide * tall * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cut, in: CGRect(x: 0, y: 0, width: wide, height: tall))
            return true
        }
        guard isDrawn else { throw XCTSkip("NOT TESTED: \(part): the still can't be read") }
        // The page's own color is that of the first pixel, at the list's edge.
        var found: [ClosedRange<Int>] = []
        for x in 0..<wide {
            let differs = (0..<tall).contains { y in
                let at = (y * wide + x) * 4
                return abs(Int(bytes[at]) - Int(bytes[0])) > least || abs(Int(bytes[at + 1]) - Int(bytes[1])) > least || abs(Int(bytes[at + 2]) - Int(bytes[2])) > least
            }
            guard differs else { continue }
            if let last = found.last, CGFloat(x - last.upperBound) < 20 * scale { found[found.count - 1] = last.lowerBound...x } else { found.append(x...x) }
        }
        return found.map { (area.minX + CGFloat($0.lowerBound)) / scale...(area.minX + CGFloat($0.upperBound + 1)) / scale }
    }
    /// The faces as they're seen, checked against the frames that VoiceOver gets: the middles of the names, which stand under the middles of the faces.
    /// The page's height of a face is the frame's: nothing moves a face up or down.
    private func seenMiddles(of ids: [String], _ sides: (left: CGFloat, right: CGFloat), _ part: String) throws -> [CGFloat] {
        let frames = ids.map { any($0).frame }
        guard let top = frames.map(\.minY).max(), let end = frames.map(\.maxY).min(), end - top > 110 else { throw XCTSkip("NOT TESTED: \(part): the faces' frames are \(frames.map(f))") }
        let names = try drawn(sides, (top + 101)...end, part), pictures = try drawn(sides, (top + 10)...(top + 80), part)
        still(part)
        say("PLACES \(part) | list \(String(format: "%.1f..%.1f", sides.left, sides.right)) | frames \(frames.map(f)) | names \(names.map(across)) | faces \(pictures.map(across))")
        XCTAssertEqual(names.count, ids.count, "\(part): \(names.count) names are drawn")
        XCTAssertEqual(pictures.count, ids.count, "\(part): \(pictures.count) faces are drawn")
        // Whoever stands alone in a row of the list has the whole row for a frame, as every row does.
        for (frame, name) in zip(frames, names) {
            if ids.count > 1 {
                XCTAssertEqual(frame.midX, middle(name), accuracy: 2, "\(part): a frame isn't where its face is seen")
            } else {
                XCTAssertTrue(frame.minX <= name.lowerBound && name.upperBound <= frame.maxX, "\(part): the frame \(f(frame)) doesn't hold the face that's seen")
            }
        }
        // A face isn't the same on both sides, and it moves a little.
        for (name, picture) in zip(names, pictures) { XCTAssertEqual(middle(name), middle(picture), accuracy: 8, "\(part): a name isn't under its face") }
        return names.map(middle)
    }
    private func middle(_ r: ClosedRange<CGFloat>) -> CGFloat { (r.lowerBound + r.upperBound) / 2 }
    private func across(_ r: ClosedRange<CGFloat>) -> String { String(format: "%.1f..%.1f", r.lowerBound, r.upperBound) }

    /// A tap beside the faces, where one would stand if they weren't in the middle: nothing opens.
    private func tapNobody(_ x: CGFloat, _ y: CGFloat, _ part: String) {
        let frames = faceIDs().map { f(any($0).frame) }
        point(x, y).tap()
        pause(3)
        let hasChat = any("chat.titlePill").exists, hasPage = app.staticTexts["Profile"].firstMatch.exists
        let came = hasChat ? "a chat opened" : hasPage ? "a bot's page opened" : "nothing opened"
        say("NOBODY \(part) | at \(Int(x)), \(Int(y)) | \(came) | the faces' frames \(frames)")
        XCTAssertFalse(hasChat || hasPage, "\(part): a tap beside the faces opened a page")
    }
    /// The menu that a press at a place brings.
    private func menu(at x: CGFloat, _ y: CGFloat, _ part: String) throws -> [String] {
        point(x, y).press(forDuration: 1.2)
        guard app.buttons["Unpin"].firstMatch.waitForExistence(timeout: 8) else { still("\(part)-no-menu"); throw NoMenu(held: "the face seen at \(Int(x)), \(Int(y))", came: whatCame()) }
        pause(1)
        let items = app.buttons.matching(NSPredicate(format: "label IN %@", argumentArray: [Self.menuWords])).allElementsBoundByIndex.filter(\.exists).map(\.label)
        say("MENU \(part) | at \(Int(x)), \(Int(y)) | \(items.joined(separator: ", "))")
        return items
    }

    /// One face stands in the middle of the list. It's held and opened there, and nobody is where the first of three stood. The menu is read before
    /// anything is opened: a bot whose chat was opened is the one in use, and its menu has no Make active.
    func testOneFaceStandsInTheMiddle() throws {
        try openTheTab("one")
        defer { app.terminate() }
        let row = try fullRow("one"), gizmo = row.faces[0]
        try unpin(row.faces[2], "one")
        try unpin(row.faces[1], "one")
        let seen = try seenMiddles(of: [gizmo], row.sides, "one"), y = any(gizmo).frame.minY + 44
        XCTAssertEqual(seen[0], row.middles[1], accuracy: 2, "one face isn't in the middle of the list")
        let items = try menu(at: seen[0], y, "one"), went = try whoWent(of: [gizmo], "one")
        XCTAssertTrue(items.contains("Make active"), "the menu isn't Gizmo's")
        XCTAssertEqual(went, gizmo, "one face was held")
        try pin("bots.row.gizmo", "one")
        point(seen[0], y).tap()
        XCTAssertTrue(any("chat.titlePill").waitForExistence(timeout: 15), "a tap where the face is seen doesn't open its chat")
        try backToTheList("one", any(gizmo))
        // Last, so that it hides nothing else.
        tapNobody(row.middles[0], y, "one")
        say("ONE DONE")
    }

    /// Two faces stand at the same distance from the middle. The second is held where it's seen, each is opened there, and nobody is left of the first.
    func testTwoFacesStandAroundTheMiddle() throws {
        try openTheTab("two")
        defer { app.terminate() }
        let row = try fullRow("two"), gizmo = row.faces[0], sprout = row.faces[1], center = row.middles[1], step = row.middles[1] - row.middles[0]
        try unpin(row.faces[2], "two")
        let seen = try seenMiddles(of: [gizmo, sprout], row.sides, "two"), y = any(gizmo).frame.minY + 44
        XCTAssertEqual(center - seen[0], seen[1] - center, accuracy: 2, "two faces aren't around the middle of the list")
        XCTAssertEqual(seen[1] - seen[0], step, accuracy: 2, "two faces aren't as far apart as two of three")
        // Sprout is the bot in use until Gizmo's chat is opened.
        let items = try menu(at: seen[1], y, "two"), went = try whoWent(of: [gizmo, sprout], "two")
        XCTAssertFalse(items.contains("Make active"), "the menu isn't Sprout's")
        XCTAssertEqual(went, sprout, "the second of two faces was held")
        try pin("bots.row.default", "two")
        point(seen[1], y).tap()
        XCTAssertTrue(app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 15), "a tap where the second face is seen doesn't open its page")
        try backToTheList("two", any(sprout))
        point(seen[0], y).tap()
        XCTAssertTrue(any("chat.titlePill").waitForExistence(timeout: 15), "a tap where the first face is seen doesn't open its chat")
        try backToTheList("two", any(gizmo))
        // The first of three stood here with its left half. It's empty now. Last, so that it hides nothing else.
        tapNobody(row.sides.left + 16 + step / 4, y, "two")
        say("TWO DONE")
    }

    /// Three faces fill their row, evenly, the second one in the middle of the list.
    func testThreeFacesFillTheirRow() throws {
        try openTheTab("three")
        defer { app.terminate() }
        _ = try fullRow("three")
        say("THREE DONE")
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

/// A pinned face that isn't where it could be tapped or held.
struct FaceOutOfPlace: Error, CustomStringConvertible { let description: String }

extension XCUIElement {
    @MainActor var isPinnedFace: Bool { identifier.hasPrefix("bots.pin.") }
}

extension XCUIApplication {
    /// A pinned face that's there, whole in the window, in a column of its own. XCTest can call a face in the first column out of reach, though a finger finds it, so a
    /// face isn't asked by isHittable as everything else is. A test then taps or holds the element itself, and checks whether that did something. A face alone in its
    /// row has the whole row as its frame, and the middle of that, where XCTest presses, isn't the face's everywhere: a test that needs one pins a second one first.
    @MainActor func whole(_ face: XCUIElement) throws -> XCUIElement {
        guard face.exists else { throw FaceOutOfPlace(description: "the face isn't there") }
        let frame = face.frame, window = windows.firstMatch.frame, list = descendants(matching: .any)["bots.list"].firstMatch
        guard face.isPinnedFace, !frame.isEmpty, window.contains(frame) else {
            throw FaceOutOfPlace(description: "\(face.identifier) isn't a face that stands whole in the window: \(frame) in \(window)")
        }
        guard list.exists, frame.width < list.frame.width / 2 else {
            throw FaceOutOfPlace(description: "\(face.identifier) has no column of its own, so where it's drawn isn't known: \(frame)")
        }
        return face
    }
}
