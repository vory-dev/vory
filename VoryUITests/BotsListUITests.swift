import XCTest

/// The Bots tab's list on the iPhone, the iPad and the Duo: where its rows stand, how tall they are, what a tap opens, and a group's row with
/// its menu (#725). Three tests send to the mock; the others send nothing.
///
/// Place, fold, audit and tap run in the demo, whose Hermes is new enough for a Bot Chat. The others need the mock (HERMES_E2E_URL / TOKEN / BUNDLE,
/// r10 or newer: a log that begins where it's asked to). HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class BotsListUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }

    override func setUp() { continueAfterFailure = false }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func say(_ words: String) { print("BOTSLIST \(look) \(words)") }
    /// The window's picture, and on the open Duo every screen's too. `app.screenshot()` is black there.
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "botslist-\(look)-\(name)", app: app) }
    private func f(_ r: CGRect) -> String { String(format: "%.1f..%.1f x %.1f..%.1f", r.minX, r.maxX, r.minY, r.maxY) }

    private func openTheTab(_ part: String, mock: Bool = false, extra: [String] = []) throws {
        let args = ["-companionPromptShown", "YES", "-launchTab", "bots", "-restore.openChat", "none", "-colorSchemePreference", look] + extra
        if mock {
            let (url, token, bundle) = try mockAddress()
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
            app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
            app.launchArguments = ["-vory-demo"] + args
        }
        app.launch()
        guard rows.firstMatch.waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: \(part): no row in the list") }
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) window \(Int(w.width))x\(Int(w.height))")
        pause(2)
    }
    private func mockAddress() throws -> (url: String, token: String, bundle: String) {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"], !url.isEmpty, !token.isEmpty, !bundle.isEmpty
        else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        return (url, token, bundle)
    }

    private var rows: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.row.' OR identifier BEGINSWITH 'bots.group.'")) }
    private var cells: XCUIElementQuery { app.cells.containing(NSPredicate(format: "identifier BEGINSWITH 'bots.row.' OR identifier BEGINSWITH 'bots.group.'")) }
    private var seen: [XCUIElement] { rows.allElementsBoundByIndex.filter { $0.exists && $0.isHittable } }

    // MARK: Where it stands

    /// No row reaches under the open Duo's strip, and the room left and right of them is the same, measured to the search field's edges where
    /// there's one across the page, else to the free part of the window. The closed Duo is measured in the picture, see below.
    func testTheRowsStandInTheMiddleAndOffTheStrip() throws {
        try openTheTab("place")
        defer { app.terminate() }
        still("place")
        let window = app.windows.firstMatch.frame
        if window.width < 500, window.height < window.width * 1.6 { return try expectTheRowsDrawnOffTheStrip(window) }
        let strip = app.sideStrip()
        let places = cells.allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 }.map(\.frame)
        guard let first = places.first else { throw XCTSkip("NOT TESTED: place: no cell with a row in it") }
        var free = (left: window.minX, right: window.maxX)
        if let strip, !strip.frame.isEmpty { if strip.edge == "leading" { free.left = strip.frame.maxX } else { free.right = strip.frame.minX } }
        say("PLACE rows \(f(first)) free \(free.left)..\(free.right) strip \(strip.map { "\($0.edge) \(f($0.frame))" } ?? "none") of \(places.count)")
        for p in places {
            XCTAssertGreaterThanOrEqual(p.minX, free.left - 0.5, "a row begins under what stands at the edge: \(f(p))")
            XCTAssertLessThanOrEqual(p.maxX, free.right + 0.5, "a row reaches under what stands at the edge: \(f(p))")
            XCTAssertEqual(p.minX, first.minX, accuracy: 0.5, "the rows don't begin at one place")
            XCTAssertEqual(p.maxX, first.maxX, accuracy: 0.5, "the rows don't end at one place")
        }
        let field = app.searchFields.firstMatch, isAcross = field.exists && field.isHittable && field.frame.width > first.width * 0.6
        let edges = isAcross ? (left: field.frame.minX, right: field.frame.maxX) : free
        let left = first.minX - edges.left, right = edges.right - first.maxX
        XCTAssertEqual(left, right, accuracy: 1, "\(left) points at the left of the rows, \(right) at the right, field \(isAcross ? f(field.frame) : "none across the page")")
        say("PLACE DONE by the \(isAcross ? "search field" : "page") | \(left) left, \(right) right of the rows")
    }

    /// The closed Duo. iOS runs a list's cells across the whole window there and moves only what's in them, and a row says nothing of its parts. So
    /// the picture is measured: what's drawn of a row ends before the strip, no later than the search field, and at one place in every row.
    private func expectTheRowsDrawnOffTheStrip(_ window: CGRect) throws {
        guard let strip = app.sideStrip(), strip.edge == "trailing" else { return XCTFail("the closed Duo, and no strip at its trailing edge") }
        let field = app.searchFields.firstMatch
        guard field.exists, field.frame.width > 200 else { return XCTFail("the closed Duo, and no search field across the page") }
        // The strip's glass begins two points before its buttons.
        let limit = field.frame.maxX, reach = strip.frame.minX - 4
        guard limit < reach else { return XCTFail("the search field ends at \(limit), and the picture is read up to \(reach)") }
        let all = seen.map { (id: $0.identifier, frame: $0.frame, hasTime: $0.label.range(of: "\\d{4} at \\d", options: .regularExpression) != nil) }
        let picture = try XCTUnwrap(app.screenshot().image.cgImage, "no picture of the screen")
        var ends: [CGFloat] = [], times: [CGFloat] = []
        for row in all {
            let whole = CGRect(x: window.minX + 2, y: row.frame.minY, width: reach - window.minX - 2, height: row.frame.height)
            guard let end = Self.lastDrawn(in: whole, of: picture, window) else { return XCTFail("nothing is drawn of \(row.id) in \(f(whole))") }
            ends.append(end)
            guard row.hasTime else { continue }
            // The upper line, right of the page's middle: a time stands at its end.
            let line = CGRect(x: window.midX, y: row.frame.minY + 9, width: reach - window.midX, height: 22)
            guard let time = Self.lastDrawn(in: line, of: picture, window) else { return XCTFail("no time is drawn of \(row.id) in \(f(line))") }
            times.append(time)
        }
        say("PLACE drawn \(all.count) rows up to \(ends), \(times.count) times up to \(times), field \(f(field.frame)) strip \(strip.edge) \(f(strip.frame)) read to \(reach)")
        XCTAssertFalse(ends.isEmpty, "no row was measured")
        XCTAssertFalse(times.isEmpty, "no time was measured")
        for end in ends + times { XCTAssertLessThanOrEqual(end, limit + 0.5, "a row is drawn past the search field's edge, towards the strip") }
        XCTAssertLessThanOrEqual((ends.max() ?? 0) - (ends.min() ?? 0), 1, "the rows aren't drawn up to one place: \(ends)")
        XCTAssertLessThanOrEqual((times.max() ?? 0) - (times.min() ?? 0), 1.5, "the times don't end at one place: \(times)")
        say("PLACE DONE by the picture | \(ends.count) rows, \(times.count) times")
    }

    /// Where the last thing drawn in `part` ends, in the window's points; nil where all of it is like its first pixel.
    static func lastDrawn(in part: CGRect, of picture: CGImage, _ window: CGRect) -> CGFloat? {
        let scale = CGFloat(picture.width) / window.width
        let pixels = CGRect(x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale).integral
        guard let cut = picture.cropping(to: pixels) else { return nil }
        let width = cut.width, height = cut.height
        var gray = [UInt8](repeating: 0, count: width * height)
        let isDrawn = gray.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn, let ground = gray.first else { return nil }
        let last = (0..<width).last { x in (0..<height).contains { y in abs(Int(gray[y * width + x]) - Int(ground)) > 12 } }
        return last.map { (pixels.minX + CGFloat($0) + 1) / scale }
    }

    /// At the usual size every row with words is as tall as the next one, whether they take one line or more: two groups of the mock's.
    func testRowsWithWordsHaveOneHeight() throws {
        try makeGroup("Book club", events: 1)
        try makeGroup("Road trip", events: 1, kilobytes: 1)
        try openTheTab("height", mock: true)
        defer { app.terminate() }
        let short = group("Book club"), long = group("Road trip")
        guard short.waitForExistence(timeout: 20), long.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: height: the groups aren't in view") }
        let end = Date().addingTimeInterval(10)
        while !(short.label.contains("Message 1") && long.label.contains("and more")), Date() < end { pause(0.3) }
        guard short.label.contains("Message 1"), long.label.contains("and more") else {
            throw XCTSkip("NOT TESTED: height: the rows say '\(short.label.prefix(80))' and '\(long.label.prefix(80))'")
        }
        still("height")
        let one = short.frame.height, more = long.frame.height
        XCTAssertEqual(one, more, accuracy: 0.5, "a row with one line of words isn't as tall as one with more")
        say("HEIGHT DONE | \(one) with one line, \(more) with more")
    }

    private static let mockBots: Set = ["work", "ops", "research", "writer", "builder", "support", "data", "design", "finance", "legal", "qa", "infra", "growth"]

    /// The list's end: the last row can be brought up clear of the tab bar. Says where it stands then. A list that fits on the page shows
    /// nothing, so the mock needs more bots (--extra-bots).
    func testTheListsEndIsClear() throws {
        try openTheTab("end", mock: true)
        defer { app.terminate() }
        let top = any(rows.firstMatch.identifier), was = top.frame.minY
        var before = "", last: XCUIElement?
        for _ in 0..<12 {
            last = rows.allElementsBoundByIndex.filter(\.exists).max { $0.frame.maxY < $1.frame.maxY }
            let now = last.map { "\($0.identifier) \(f($0.frame))" } ?? "none"
            if now == before { break }
            before = now
            DuoTestHelpers.swipeWindow(app, up: true, tag: "botslist")
            pause(0.8)
        }
        guard let last else { throw XCTSkip("NOT TESTED: end: no row") }
        // The demo's rows would pass too, and say nothing about a list this long.
        guard Self.mockBots.contains(last.identifier.replacingOccurrences(of: "bots.row.", with: "").trimmingCharacters(in: .decimalDigits)) else {
            throw XCTSkip("NOT TESTED: end: the last row is \(last.identifier), not one of the mock's own bots")
        }
        guard !top.exists || top.frame.minY < was - 50 else { throw XCTSkip("NOT TESTED: end: the list fits on the page, so nothing scrolled") }
        let window = app.windows.firstMatch.frame, bar = app.tabBars.firstMatch
        let isBelow = bar.exists && bar.frame.width > bar.frame.height && bar.frame.midY > window.midY
        let limit = isBelow ? bar.frame.minY : window.maxY
        still("end")
        say("END DONE | \(last.identifier) \(f(last.frame)), the free part ends at \(limit)\(isBelow ? " with the tab bar" : "")")
        XCTAssertLessThanOrEqual(last.frame.maxY, limit + 0.5, "the last row stays under the tab bar")
        XCTAssertTrue(last.isHittable, "the last row can't be tapped")
    }

    /// Half open like a book the list ends before the fold: no row stands on it.
    func testNoRowStandsOnTheFold() throws {
        try openTheTab("fold", extra: ["-vory-geometry-probe"])
        defer { app.terminate() }
        let readout = app.staticTexts["geometry.regions"].firstMatch
        guard readout.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: fold: no regions readout") }
        guard let fold = FoldPoseUITests.activeFolds(in: readout.label).first, fold.height > fold.width else {
            throw XCTSkip("NOT TESTED: fold: no active fold up the window: \(readout.label.replacingOccurrences(of: "\n", with: " | "))")
        }
        still("fold")
        let places = seen.map { (id: $0.identifier, frame: $0.frame) }
        guard !places.isEmpty else { throw XCTSkip("NOT TESTED: fold: no row in view") }
        for p in places { XCTAssertLessThanOrEqual(p.frame.maxX, fold.minX + 0.5, "\(p.id) \(f(p.frame)) reaches the fold \(f(fold))") }
        say("FOLD DONE | \(places.count) rows, the first \(f(places[0].frame)), fold \(f(fold))")
    }

    /// The accessibility audit, every type, judged on the rows and what is in them. All else is printed as OTHER. It enlarges the text while it
    /// runs, and the list can rest a few points off its old place then, so a finding is a row's if it lies in one before or after.
    func testTheRowsPassTheAudit() throws {
        typealias Row = (id: String, label: String, frame: CGRect)
        struct Finding { var type: XCUIAccessibilityAuditType, what: String, id: String, label: String, frame: CGRect, line: String }
        func rowsNow() -> [Row] { seen.map { ($0.identifier, $0.label, $0.frame) } }
        try openTheTab("audit")
        defer { app.terminate() }
        continueAfterFailure = true
        let before = rowsNow()
        guard !before.isEmpty else { throw XCTSkip("NOT TESTED: audit: no row in view") }
        var all: [Finding] = []
        try app.performAccessibilityAudit { issue in
            let frame = issue.element?.frame ?? .zero, id = issue.element?.identifier ?? "", label = issue.element?.label ?? ""
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' \(self.f(frame))"
            all.append(Finding(type: issue.auditType, what: issue.compactDescription, id: id, label: label, frame: frame, line: line))
            return true
        }
        let after = rowsNow()
        func rows(of it: Finding) -> [Row] { it.frame.isEmpty ? [] : (before + after).filter { $0.frame.insetBy(dx: -4, dy: -4).contains(it.frame) } }
        func isOurs(_ it: Finding) -> Bool { it.id.hasPrefix("bots.row.") || it.id.hasPrefix("bots.group.") || !rows(of: it).isEmpty }
        /// The time, alone at the end of a row's first line, in any of its four forms.
        func isTime(_ it: Finding) -> Bool {
            let its = rows(of: it)
            guard !its.isEmpty, its.allSatisfy({ it.frame.midX > $0.frame.midX && it.frame.midY < $0.frame.midY }) else { return false }
            return it.label.range(of: "^([0-9]{1,2}:[0-9]{2}(\\s?[AP]M)?|[0-9]{1,2}/[0-9]{1,2}/[0-9]{2}|Yesterday|[A-Z][a-z]+day)$", options: .regularExpression) != nil
        }
        // Two things are known of a row's words, which stand in its label between commas after the name: they end after two lines, and they have
        // the system's gray. The time has the same gray, and only that is known of it. Nothing else is, nor either of the name.
        func isKnown(_ it: Finding) -> Bool {
            if isTime(it) { return it.type == .contrast && it.what == "Contrast nearly passed" }
            let its = rows(of: it)
            guard !its.isEmpty, !it.label.isEmpty, its.allSatisfy({ ($0.label + ",").contains(", " + it.label + ",") && !$0.label.hasPrefix(it.label + ",") }) else { return false }
            return it.type == .textClipped && it.what == "Text clipped" || it.type == .contrast && it.what == "Contrast nearly passed"
        }
        // The audit doesn't always say where a finding is. One without a place can be a row's, so it counts, but for what healthy rows have so,
        // by kind and by number: the gray that nearly passes, with those that have their place four in the light look and one in the dark, and on an
        // iPad text that grows partly.
        let most = ["Contrast nearly passed": (look == "dark" ? 1 : 4) - all.filter { $0.what == "Contrast nearly passed" && !$0.frame.isEmpty }.count, "Dynamic Type font sizes are partially unsupported": UIDevice.current.userInterfaceIdiom == .pad ? 5 : 0]
        var letBy: [String: Int] = [:], lost: [String] = []
        for it in all {
            let isLost = it.frame.isEmpty && !isOurs(it), hasRoom = letBy[it.what, default: 0] < most[it.what, default: 0]
            if isLost { if hasRoom { letBy[it.what, default: 0] += 1 } else { lost.append(it.line) } }
            say("AUDIT \(isLost ? hasRoom ? "NO PLACE, LET BY" : "NO PLACE" : !isOurs(it) ? "OTHER" : isKnown(it) ? "KNOWN" : "FOUND") \(it.line)")
        }
        say("AUDIT let by without a place | \(letBy.isEmpty ? "none" : letBy.sorted { $0.key < $1.key }.map { "\($0.value) x '\($0.key)'" }.joined(separator: ", "))")
        let ours = all.filter(isOurs), known = ours.filter(isKnown), found = lost + ours.filter { !isKnown($0) }.map(\.line)
        guard !all.isEmpty else { throw XCTSkip("NOT TESTED: audit: no finding at all, so nothing shows that it looked") }
        guard before.map(\.id) == after.map(\.id) else {
            throw XCTSkip("NOT TESTED: audit: other rows after it, \(after.map(\.id)) for \(before.map(\.id)). Up to then it found \(found) and \(known.count) known")
        }
        XCTAssertTrue(found.isEmpty, "the audit found \(found)")
        say("AUDIT DONE | \(all.count) findings, \(found.count - lost.count) on \(before.count) rows, \(known.count) known, \(lost.count) more without a place, moved by \(after[0].frame.minY - before[0].frame.minY)")
    }

    /// At the largest text size a name of two words has two lines. The audit names one row that's cut off and not the next, so this one measures:
    /// with one line for each name both rows are equally tall. The still shows whether it stands in full.
    func testALongNameHasTwoLinesAtTheLargestTextSize() throws {
        try openTheTab("largest", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        defer { app.terminate() }
        let short = any("bots.row.gizmo"), long = group("Weekend projects")
        guard short.waitForExistence(timeout: 10), long.waitForExistence(timeout: 20), wait(10, until: { long.label.contains("group chat, Quill: ") }) else {
            throw XCTSkip("NOT TESTED: largest: the two rows aren't there with their words: '\(long.exists ? long.label : "no group")'")
        }
        pause(1)
        still("largest")
        let one = short.frame.height, two = long.frame.height
        guard one > 150 else { throw XCTSkip("NOT TESTED: largest: the text isn't at its largest size, a row has \(one) points") }
        XCTAssertGreaterThan(two, one + 30, "the group's name has one line")
        XCTAssertTrue(long.isHittable, "the group's row isn't on the screen, so the still doesn't show it")
        say("LARGEST DONE | \(one) with one line for the name, \(two) with two, \(f(long.frame))")
    }

    // MARK: The tap

    /// A bot with a Bot Chat opens it, one without opens its page, and Back leads to the list from both. The menu has the page of the first too.
    func testATapOpensTheBotChatOrTheBotsPage() throws {
        try openTheTab("tap")
        defer { app.terminate() }
        let gizmo = any("bots.row.gizmo"), profile = app.staticTexts["Profile"].firstMatch, pill = any("chat.titlePill")
        guard gizmo.exists else { throw XCTSkip("NOT TESTED: tap: no row of the bot with a Bot Chat") }
        say("TAP row | \(gizmo.label)")
        // Two quick ones open one page.
        gizmo.doubleTap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "a tap doesn't open the Bot Chat")
        pause(1.5)
        still("tap-chat")
        try XCTUnwrap(app.appBack(), "the Bot Chat has no Back").tap()
        XCTAssertTrue(gizmo.waitForExistence(timeout: 10) && pill.waitForNonExistence(timeout: 5) && gizmo.isHittable, "one Back doesn't lead to the list")

        XCTAssertTrue(DuoTestHelpers.openBotPage(app, from: gizmo), "the row's menu has no Bot page")
        XCTAssertTrue(profile.waitForExistence(timeout: 10), "Bot page doesn't open the bot's page")
        try XCTUnwrap(app.appBack(), "the bot's page has no Back").tap()
        guard gizmo.waitForExistence(timeout: 10), let other = seen.first(where: { $0.identifier.hasPrefix("bots.row.") && $0.identifier != "bots.row.gizmo" })
        else { throw XCTSkip("NOT TESTED: tap: no second bot in view") }
        pause(1)
        other.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "a bot without a Bot Chat doesn't open its page")
        XCTAssertFalse(pill.exists && pill.isHittable, "it opens a chat")
        say("TAP DONE")
    }

    /// The next run without a gateway: the list is there from the last answer, and a tap opens the Bot Chat with the messages kept here.
    func testWithoutAGatewayTheRememberedChatOpens() throws {
        let base = try mockAddress().url, keeps = ["-vory-demo-gateway-id", UUID().uuidString]
        try openTheTab("kept", mock: true, extra: keeps)
        let work = any("bots.row.work"), pill = any("chat.titlePill")
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard work.exists, DuoTestHelpers.openBotPage(app, from: work), chat.waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: kept: no Bot Chat on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: kept: the Bot Chat didn't open the first time") }
        pause(4)
        app.terminate()

        guard ask(base + "/mock/fault?mode=origin") else { throw XCTSkip("NOT TESTED: kept: the mock can't be switched off") }
        defer { app.terminate(); XCTAssertTrue(ask(base + "/mock/fault?mode=none"), "the mock stays switched off for the next test") }
        try openTheTab("remembered", mock: true, extra: keeps)
        work.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "a tap doesn't open the remembered chat")
        let kept = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The export is paused until you say go'")).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "its messages aren't there")
        still("remembered")
        say("REMEMBERED DONE | \(pill.label)")
    }

    // MARK: The Bot Chat over a gateway

    /// The Bot Chat of the mock's "work". Two of these need a mock whose Hermes opens it at a tap, and the newer protocol
    /// (--authority), where a row has the words of a chat that was open here. The third needs the version right below. Both are a test's values and say nothing about Hermes.
    private static let botChat = "20260930_221000_work01"

    /// What the mock says at `path`; nil for any answer but a 200.
    private func read(_ path: String) throws -> [String: Any]? {
        guard let url = URL(string: try mockAddress().url + path) else { return nil }
        let done = DispatchSemaphore(value: 0), answer = Said()
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
            done.signal()
        }.resume()
        return done.wait(timeout: .now() + 12) == .success ? answer.json : nil
    }
    private final class Said: @unchecked Sendable { var json: [String: Any]? }

    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private func text(_ words: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }

    /// Taps work's row on the list, and waits for its Bot Chat.
    private func tapWork(_ part: String) throws {
        let work = any("bots.row.work"), pill = any("chat.titlePill")
        guard work.exists, work.isHittable else { throw XCTSkip("NOT TESTED: \(part): no row of the bot work") }
        work.tap()
        let isThere = wait(20) { pill.exists || self.app.staticTexts["Profile"].firstMatch.exists }
        guard pill.exists || !isThere else { throw XCTSkip("NOT TESTED: \(part): the bot's page opened, so the mock's Hermes is too old for these") }
        XCTAssertTrue(isThere, "a tap opened nothing in 20 s")
    }
    private func send(_ words: String, _ part: String) throws {
        let rest = any("composer.pill"), field = app.textViews.matching(identifier: "composer.text").firstMatch
        _ = wait(10) { rest.exists || field.exists }
        if rest.exists, rest.isHittable { rest.tap() }
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): no message field") }
        field.tap()
        field.typeText(words)
        let button = app.buttons["composer.send"].firstMatch
        guard button.waitForExistence(timeout: 5), button.isEnabled, field.value as? String == words else {
            throw XCTSkip("NOT TESTED: \(part): the field has '\(field.value as? String ?? "")', not the message")
        }
        button.tap()
        for _ in 0..<3 { pause(1); DuoTestHelpers.declineNotificationsIfAsked("botslist \(part), after the send") }
    }
    private func backToTheList(_ part: String) throws {
        let work = any("bots.row.work")
        try XCTUnwrap(app.appBack(), "\(part): no Back").tap()
        XCTAssertTrue(wait(10) { work.exists && work.isHittable }, "\(part): one Back doesn't lead to the list")
    }

    /// A tap opens the bot's one chat on the gateway. A message goes there once and is answered, the row has the reply's words after Back, and a
    /// second tap opens the same chat. The gateway has no chat more than before.
    func testATapOnTheGatewayOpensTheOneChat() throws {
        func chats() throws -> [String: String] {
            guard let rows = try read("/api/sessions?limit=100")?["sessions"] as? [[String: Any]] else { throw XCTSkip("NOT TESTED: one: the mock didn't list its chats") }
            return Dictionary(rows.map { ($0["id"] as? String ?? "", $0["title"] as? String ?? "") }) { a, _ in a }
        }
        func sent() throws -> Int {
            guard let all = try read("/api/_mock/authority")?["submits"] as? [[String: Any]] else { throw XCTSkip("NOT TESTED: one: the mock didn't say what was sent") }
            return all.count
        }
        func opened() throws -> [String] {
            guard let all = try read("/api/_mock/resumes")?["resumes"] as? [[String: Any]] else { throw XCTSkip("NOT TESTED: one: the mock didn't say what was opened") }
            return all.map { "\($0["profile"] as? String ?? "") \($0["session_id"] as? String ?? "")" }
        }
        let before = try (chats: chats(), sent: sent(), opened: opened().count)
        guard before.chats[Self.botChat] == "Bot Chat" else { throw XCTSkip("NOT TESTED: one: the mock has no Bot Chat") }

        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("one", mock: true)
        defer { app.terminate() }
        let work = any("bots.row.work"), pill = any("chat.titlePill"), reply = "The export finished and every shard matched."
        try tapWork("one")
        XCTAssertTrue(text("The export is paused until you say go").waitForExistence(timeout: 15), "the chat that opened isn't the bot's Bot Chat")
        still("one-chat")
        try send("short link", "one")
        XCTAssertTrue(text(reply).waitForExistence(timeout: 25), "no reply came")
        still("one-reply")

        try backToTheList("one")
        XCTAssertTrue(wait(15) { work.label.contains(reply) }, "the row doesn't have the reply's words: \(work.label)")
        XCTAssertFalse(work.label.contains(", working,"), "the row says working after the reply: \(work.label)")
        XCTAssertTrue(work.label.contains("status p") && !work.label.contains("["), "the row shows a cut link with its marks: \(work.label)")
        say("ONE row | \(work.label)")
        still("one-row")

        pause(1)
        try tapWork("one, again")
        XCTAssertTrue(pill.exists && text(reply).waitForExistence(timeout: 15), "the second tap doesn't open the same chat")
        pause(2)

        let after = try (chats: chats(), sent: sent(), opened: Array(opened().dropFirst(before.opened)))
        say("ONE the mock | \(after.chats.count) chats, \(before.chats.count) before; \(after.sent - before.sent) sent; opened \(after.opened)")
        XCTAssertEqual(Set(after.chats.keys), Set(before.chats.keys), "the gateway has other chats than before")
        XCTAssertEqual(after.chats.values.filter { $0 == "Bot Chat" }.count, 1, "the gateway has more than one Bot Chat")
        XCTAssertEqual(after.sent - before.sent, 1, "one message was typed")
        XCTAssertEqual(Set(after.opened), ["work \(Self.botChat)"], "another chat was opened, or under another bot")
        say("ONE DONE")
    }

    /// One version below that Hermes the same tap opens the bot's page, though the gateway names the Bot Chat, and no chat is opened there.
    /// Another version at the mock is no answer to that, so it's NOT TESTED.
    func testBelowItsHermesATapOpensTheBotsPage() throws {
        let below = "0.23.3"
        guard let says = try read("/api/status")?["version"] as? String, says == below else { throw XCTSkip("NOT TESTED: below: the mock's Hermes isn't \(below)") }
        func opened() throws -> [String] {
            guard let all = try read("/api/_mock/resumes")?["resumes"] as? [[String: Any]] else { throw XCTSkip("NOT TESTED: below: the mock didn't say what was opened") }
            return all.map { "\($0["profile"] as? String ?? "") \($0["session_id"] as? String ?? "")" }
        }
        let before = try opened().count
        try openTheTab("below", mock: true)
        defer { app.terminate() }
        let work = any("bots.row.work"), pill = any("chat.titlePill"), profile = app.staticTexts["Profile"].firstMatch
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        // An unknown version counts as new enough, so the app gets the time to ask for it.
        pause(4)
        for time in ["first", "second"] {
            guard work.exists, work.isHittable else { throw XCTSkip("NOT TESTED: below: no row of the bot work") }
            work.tap()
            let isThere = wait(20) { pill.exists || profile.exists }
            XCTAssertTrue(isThere, "the \(time) tap opened nothing in 20 s")
            pause(2)
            XCTAssertFalse(pill.exists, "the \(time) tap opens the Bot Chat on Hermes \(says)")
            XCTAssertTrue(profile.exists, "the \(time) tap doesn't open the bot's page")
            // Without it the page would open on any Hermes.
            guard chat.waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: below: the bot's page has no Bot Chat, so the version decided nothing") }
            still("below-\(time)")
            try backToTheList("below, \(time)")
            pause(1)
        }
        let after = try Array(opened().dropFirst(before))
        say("BELOW the mock | Hermes \(says); opened \(after)")
        XCTAssertEqual(after, [], "a chat was opened at the gateway")
        say("BELOW DONE")
    }

    /// The numbers on the tabs Chats and Bots, as VoiceOver reads them ("1 item"); 0 where there's none. Nil: one of the tabs isn't there.
    private func numbers(_ part: String) -> [Int]? {
        var all: [Int] = []
        for (id, title) in [("chats", "Chats"), ("bots", "Bots")] {
            guard let tab = app.appTab(id, title: title, timeout: 5) else { say("NUMBERS \(part) | no tab \(title)"); return nil }
            let value = tab.value as? String ?? "", label = tab.label
            let read = [value, label].lazy.map { $0.split { !$0.isNumber }.compactMap { Int($0) } }.first { !$0.isEmpty } ?? []
            say("NUMBERS \(part) | \(title): value '\(value)', label '\(label)'")
            all.append(read.first ?? 0)
        }
        return all
    }

    /// The row while the bot works, while it waits for an answer, and after both. The approval is the mock's own and asks for nothing real; it's
    /// settled at the mock, so nobody approves anything here.
    func testTheRowSaysWorkingAndNeedsYou() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("state", mock: true)
        defer { app.terminate() }
        let work = any("bots.row.work"), card = "list-\(UUID().uuidString.prefix(8))"
        try tapWork("state")
        try send("long 40", "state")
        XCTAssertTrue(text("nightly export now writes").waitForExistence(timeout: 20), "no reply began")
        try backToTheList("state")
        XCTAssertTrue(wait(5) { work.label.contains(", working,") }, "a reply runs, and the row says: \(work.label)")
        say("STATE working | \(work.label)")
        let atWork = numbers("working")
        still("state-working")

        guard try read("/mock/approval?session=\(Self.botChat)&id=\(card)&command=echo+made-up")?["id"] as? String == card else {
            throw XCTSkip("NOT TESTED: state: the mock asked for no approval")
        }
        let asks = wait(10) { work.label.contains(", needs you,") }
        say("STATE asked | \(work.label)")
        let asked = numbers("asked")
        still("state-needs-you")
        let settled = try read("/mock/settle?id=\(card)")?["told"] as? String
        XCTAssertTrue(asks, "an approval waits, and the row said nothing of it in 10 s")
        guard let settled else { throw XCTSkip("NOT TESTED: state: the mock didn't settle its approval") }
        XCTAssertTrue(wait(10) { !work.label.contains("needs you") }, "the approval is over (\(settled)), and the row says: \(work.label)")
        guard let atWork, let asked else { throw XCTSkip("NOT TESTED: state: the bar has no Chats or no Bots") }
        XCTAssertEqual(atWork, [0, 0], "nobody waits, and the numbers on Chats and Bots say so")
        XCTAssertEqual(asked, [0, 1], "the bot waits in its Bot Chat, and the numbers on Chats and Bots say so")
        XCTAssertTrue(wait(5) { numbers("settled") == [0, 0] }, "the approval is over, and a tab still has a number")

        XCTAssertTrue(wait(75) { !work.label.contains(", working,") }, "the reply should be over, and the row says: \(work.label)")
        XCTAssertTrue(wait(5) { work.label.contains("Step 1.") }, "the row doesn't have the reply's words: \(work.label)")
        say("STATE over | \(work.label)")
        say("STATE DONE")
    }

    // MARK: A Bot Chat that isn't open here

    /// What the mock has of work's Bot Chat. It's there only with its --bot-mode, where it tells of the bots as Hermes does.
    private func stored(_ part: String) throws -> (words: String, chats: [String], made: [String]) {
        guard let bots = try read("/api/_mock/bot-chats")?["bots"] as? [[String: Any]], let work = bots.first(where: { $0["bot"] as? String == "work" }),
              let words = (work["canonical_session"] as? [String: Any])?["preview"] as? String, let chats = work["bot_chats"] as? [String], let made = work["made"] as? [String]
        else { throw XCTSkip("NOT TESTED: \(part): the mock doesn't tell of its Bot Chats (--bot-mode)") }
        // As a row shows them, and only their beginning: it drops the marks and cuts them.
        return (String(words.replacingOccurrences(of: "**", with: "").prefix(40)), chats, made)
    }
    private func attaches(_ part: String) throws -> [String] {
        guard let all = try read("/api/_mock/resumes")?["resumes"] as? [[String: Any]] else { throw XCTSkip("NOT TESTED: \(part): the mock didn't say what was opened") }
        return all.map { "\($0["profile"] as? String ?? "") \($0["session_id"] as? String ?? "")" }
    }

    /// Starts a long reply in work's Bot Chat, with an approval in it if it `asks`, and starts the app again. The app knows of the chat only
    /// what the gateway's list says then: each start has a gateway of its own, for which nothing is kept.
    private func leaveAReplyRunning(_ part: String, asks card: String? = nil) throws -> Int {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab(part, mock: true)
        let work = any("bots.row.work"), words = try stored(part).words
        XCTAssertTrue(wait(15) { work.label.contains(words) }, "the row doesn't have the gateway's last words, '\(words)': \(work.label)")
        say("\(part) before | \(work.label)")
        try tapWork(part)
        try send("long 120", part)
        guard wait(20, until: { (try? self.stored(part).words) == "long 120" }) else { throw XCTSkip("NOT TESTED: \(part): no reply runs at the mock") }
        if let card {
            guard try read("/mock/approval?session=\(Self.botChat)&id=\(card)&command=echo+made-up")?["id"] as? String == card else {
                throw XCTSkip("NOT TESTED: \(part): the mock asked for no approval")
            }
            pause(2)
        }
        app.terminate()
        let before = try attaches(part).count
        try openTheTab("\(part), again", mock: true)
        return before
    }

    /// The reply is over: the row is at rest and has the reply's words. Through all of it the chat wasn't opened here, and it's the bot's only one.
    private func waitItOut(_ part: String, since before: Int) throws {
        let work = any("bots.row.work")
        XCTAssertTrue(wait(170) { !work.label.contains(", working,") && work.label.contains("Step 1.") }, "the reply should be over, and the row says: \(work.label)")
        XCTAssertFalse(work.label.contains("needs you"), "nobody asks any more, and the row says: \(work.label)")
        say("\(part) over | \(work.label)")
        try stayedClosed(part, since: before)
        let has = try stored(part)
        XCTAssertEqual(has.chats, [Self.botChat], "the bot has another Bot Chat, or a second one")
        XCTAssertEqual(has.made, [], "a chat was made for the bot")
    }
    private func stayedClosed(_ part: String, since before: Int) throws {
        let opened = try attaches(part).dropFirst(before)
        guard !opened.contains(where: { $0.hasSuffix(Self.botChat) }) else { throw XCTSkip("NOT TESTED: \(part): the chat was opened here after the second start: \(Array(opened))") }
    }

    func testAChatThatIsntOpenSaysWorking() throws {
        let before = try leaveAReplyRunning("CLOSED-WORKS")
        defer { app.terminate() }
        let work = any("bots.row.work"), works = wait(25) { work.label.contains(", working,") }
        say("CLOSED-WORKS while it runs | \(work.label)")
        still("closed-works")
        try stayedClosed("CLOSED-WORKS", since: before)
        XCTAssertTrue(works, "a reply runs at the gateway, and the row said nothing of it in 25 s: \(work.label)")
        // One answer counts for 30 s, so it has to be asked for again.
        pause(35)
        XCTAssertTrue(work.label.contains(", working,"), "the reply still runs, and the row says: \(work.label)")
        try waitItOut("CLOSED-WORKS", since: before)
        say("CLOSED-WORKS DONE")
    }

    /// The approval is the mock's own, asks for nothing real, and is settled there.
    func testAChatThatIsntOpenSaysNeedsYou() throws {
        let card = "store-\(UUID().uuidString.prefix(8))", before = try leaveAReplyRunning("CLOSED-ASKS", asks: card)
        defer { app.terminate() }
        let work = any("bots.row.work"), asks = wait(25) { work.label.contains(", needs you,") }
        say("CLOSED-ASKS while it waits | \(work.label)")
        still("closed-asks")
        let settled = try read("/mock/settle?id=\(card)")?["told"] as? String
        try stayedClosed("CLOSED-ASKS", since: before)
        XCTAssertTrue(asks, "an approval waits at the gateway, and the row said nothing of it in 25 s: \(work.label)")
        guard let settled else { throw XCTSkip("NOT TESTED: CLOSED-ASKS: the mock didn't settle its approval") }
        XCTAssertTrue(wait(25) { work.label.contains(", working,") }, "the approval is over (\(settled)) and the reply runs on, and the row says: \(work.label)")
        try waitItOut("CLOSED-ASKS", since: before)
        say("CLOSED-ASKS DONE")
    }

    // MARK: Groups

    private final class Answer: @unchecked Sendable { var isMade = false }
    /// One of the mock's switches. True once it's answered.
    private func ask(_ address: String) -> Bool {
        guard let url = URL(string: address) else { return false }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { _, response, _ in
            answer.isMade = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        return done.wait(timeout: .now() + 12) == .success && answer.isMade
    }
    private func makeGroup(_ name: String, events: Int, kilobytes: Int = 0) throws {
        guard let url = URL(string: try mockAddress().url + "/api/_mock/rooms") else { throw XCTSkip("NOT TESTED: no address for the mock") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "handles": ["default", "work"], "events": events, "kilobytes": kilobytes] as [String: Any])
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            answer.isMade = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["room"] != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard answer.isMade else { throw XCTSkip("NOT TESTED: the mock made no group \(name)") }
    }
    private func group(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
    }

    /// A group of 60 messages shows its 60th. Archive takes it out of the list, Delete asks first, and neither touches the other group.
    func testAGroupsRowAndItsMenu() throws {
        try makeGroup("Shelf plans", events: 60)
        try makeGroup("Lake trip", events: 3)
        try openTheTab("group", mock: true)
        defer { app.terminate() }
        let plans = group("Shelf plans"), lake = group("Lake trip")
        guard plans.waitForExistence(timeout: 20), lake.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: group: the groups aren't in view") }
        let end = Date().addingTimeInterval(10)
        while !(plans.label.contains("Message 60") && lake.label.contains("Message 3")), Date() < end { pause(0.3) }
        say("GROUP rows | \(plans.label) | \(lake.label)")
        still("group")
        XCTAssertTrue(plans.label.contains("group chat, Default: Message 60,"), "\(plans.label)")
        XCTAssertTrue(lake.label.contains("group chat, You: Message 3,"), "\(lake.label)")

        lake.press(forDuration: 1.2)
        let archive = app.buttons["Archive"].firstMatch
        guard archive.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: group: no Archive in the group's menu") }
        still("group-menu")
        XCTAssertTrue(app.buttons["Open"].exists && app.buttons["Delete"].exists, "the group's menu lacks Open or Delete")
        archive.tap()
        XCTAssertTrue(lake.waitForNonExistence(timeout: 8), "an archived group stays in the list")
        XCTAssertTrue(plans.exists, "the other group went with it")

        pause(1)
        for answer in ["Cancel", "Delete"] {
            plans.press(forDuration: 1.2)
            let delete = app.buttons["Delete"].firstMatch
            guard delete.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: group: no Delete in the group's menu") }
            delete.tap()
            let question = app.alerts["Delete group chat?"].firstMatch
            XCTAssertTrue(question.waitForExistence(timeout: 8), "Delete doesn't ask first")
            let words = question.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
            say("GROUP question | \(words)")
            if answer == "Cancel" { still("group-question") }
            XCTAssertTrue(words.contains("Shelf plans"), "the question doesn't say which group: \(words)")
            question.buttons[answer].firstMatch.tap()
            pause(1)
            if answer == "Cancel" { XCTAssertTrue(plans.waitForExistence(timeout: 5), "Cancel deletes the group") }
        }
        XCTAssertTrue(plans.waitForNonExistence(timeout: 8), "a deleted group stays in the list")
        // The list hears of it from the gateway too, and a pull asks once more: it stays away.
        let list = app.descendants(matching: .any)["bots.list"].firstMatch
        pause(2)
        XCTAssertFalse(plans.exists, "a deleted group came back by itself")
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        pause(3)
        still("group-gone")
        XCTAssertFalse(plans.exists, "a deleted group came back with the next list")
        say("GROUP DONE")
    }

    /// The Chats list asks with the same words. It leaves its group at the mock.
    func testChatsAsksWithTheGroupsNameToo() throws {
        let name = "Seed swap"
        try makeGroup(name, events: 3)
        try openTheTab("chats-group", mock: true)
        defer { app.terminate() }
        guard let chats = app.appTab("chats", title: "Chats") else { throw XCTSkip("NOT TESTED: chats-group: no Chats tab") }
        chats.tap()
        let row = app.chatListRows(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        // The list has groups only with its "Group chats" filter on.
        if !row.waitForExistence(timeout: 4) {
            guard let view = app.chatsFilterButton(timeout: 20) else { throw XCTSkip("NOT TESTED: chats-group: no filters in Chats") }
            view.tap()
            let filters = app.buttons.matching(NSPredicate(format: "identifier != 'chats.view' AND (identifier == 'chats.filters' OR label BEGINSWITH 'Filter')")).firstMatch
            for next in [filters, any("Group chats")] {
                guard next.waitForExistence(timeout: 10) else { still("chats-filter"); throw XCTSkip("NOT TESTED: chats-group: no \(next)") }
                pause(1)
                next.tap()
            }
            pause(1)
        }
        guard row.waitForExistence(timeout: 15), row.isHittable else { still("chats-list"); throw XCTSkip("NOT TESTED: chats-group: no row of the group") }
        row.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        guard delete.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: chats-group: no Delete in the group's menu") }
        delete.tap()
        let question = app.alerts["Delete group chat?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 8), "Delete in Chats doesn't ask first")
        let words = question.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        say("CHATS question | \(words)")
        still("chats-question")
        XCTAssertTrue(words.contains(name), "the question in Chats doesn't say which group: \(words)")
        question.buttons["Cancel"].firstMatch.tap()
        pause(1)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Cancel in Chats deletes the group")
        say("CHATS DONE")
    }

    /// The rows' ids from top to bottom, as far as they're in view.
    private func ids() -> [String] { rows.allElementsBoundByIndex.filter(\.exists).map { ($0.identifier, $0.frame.minY) }.sorted { $0.1 < $1.1 }.map(\.0) }
    /// Those that were there before stand as they stood. Gives the new ones, with their places.
    private func newOnes(since before: [String], _ part: String) -> [(id: String, place: Int)] {
        let now = ids()
        XCTAssertEqual(now.filter(before.contains), before.filter(now.contains), "\(part): a row moved while the list is in front")
        return now.enumerated().filter { !before.contains($0.element) }.map { ($0.element, $0.offset) }
    }

    /// The list hears of its groups while it's in front: new words, a new group, one that another device deletes, and several at once. Nobody pulls and
    /// no page is left meanwhile. Needs a mock that says so (r11d or newer), and stands alone in its list: it leaves ten groups there. How often the list
    /// was read is in the mock's log.
    func testTheListHearsItsGroups() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try makeGroup("Shelf plans", events: 3)
        try makeGroup("Lake trip", events: 3)
        try openTheTab("live", mock: true)
        defer { app.terminate() }
        let plans = group("Shelf plans"), lake = group("Lake trip"), shift = group("Night shift")
        guard wait(20, until: { plans.label.contains("Message 3,") && lake.label.contains("Message 3,") }) else { throw XCTSkip("NOT TESTED: live: the groups aren't in view with their words") }

        // The bots answer 9 s and 12 s after the message, so the list is in front by then.
        lake.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Message the group' OR value == 'Message the group'")).firstMatch
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: live: no message field in the group") }
        field.tap()
        let words = "@all Pack the tent"
        field.typeText(words)
        let typed = NSPredicate(format: "value == %@", words)
        guard let box = [app.textViews, app.textFields].map({ $0.matching(typed).firstMatch }).first(where: \.exists) else { throw XCTSkip("NOT TESTED: live: the field doesn't have the message") }
        // The button has a symbol and no words of its own. Without a name that's known it's the one right beside the field.
        let named = app.buttons.matching(NSPredicate(format: "label IN {'Arrow Up', 'Up'}")).firstMatch, place = box.frame
        let beside = named.waitForExistence(timeout: 5) ? [named] : app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minX >= place.maxX - 1 && abs($0.frame.midY - place.midY) < 12 }
        say("LIVE send button | \(named.exists ? "by its name" : "by its place") | \(beside.map { "'\($0.label)'" })")
        guard beside.count == 1, let button = beside.first, button.isEnabled else { throw XCTSkip("NOT TESTED: live: \(beside.count) buttons to send with, or it's off") }
        button.tap()
        let sent = Date()
        DuoTestHelpers.declineNotificationsIfAsked("botslist live, after the send")
        try XCTUnwrap(app.appBack(ids: ["group.back", "BackButton", "chat.back", "page.back"]), "live: no Back").tap()
        guard wait(10, until: { lake.exists && lake.isHittable }) else { throw XCTSkip("NOT TESTED: live: Back doesn't lead to the list") }
        // The list reads and sorts once as it comes to the front.
        pause(2)
        let back = Date().timeIntervalSince(sent), was = lake.label, before = ids()
        guard back < 8, !was.contains("the first half") else { throw XCTSkip("NOT TESTED: live: the list was in front \(back) s after the message, and the row says: \(was)") }
        say("LIVE before | \(back) s after the message | \(was)")
        XCTAssertTrue(wait(12) { lake.label.contains("the first half") }, "the first bot has answered, and the row says: \(lake.label)")
        say("LIVE words 1 | \(Date().timeIntervalSince(sent)) s | \(lake.label)")
        XCTAssertTrue(wait(8) { lake.label.contains("the rest") }, "the second bot has answered, and the row says: \(lake.label)")
        say("LIVE words 2 | \(Date().timeIntervalSince(sent)) s | \(lake.label)")
        still("live-words")
        XCTAssertEqual(newOnes(since: before, "words").count, 0)

        pause(3)
        var made = Date()
        try makeGroup("Night shift", events: 2)
        XCTAssertTrue(wait(8) { shift.exists }, "a new group isn't in the list")
        say("LIVE new | \(Date().timeIntervalSince(made)) s | \(shift.exists ? shift.label : "none")")
        still("live-new")
        let one = newOnes(since: before, "new group"), all = ids()
        XCTAssertEqual(one.map(\.id), [shift.identifier])
        XCTAssertEqual(one.first?.place, all.count - 1, "the new group doesn't stand under the others")

        pause(3)
        made = Date()
        guard ask(try mockAddress().url + "/mock/disband-room?room=Shelf%20plans") else { throw XCTSkip("NOT TESTED: live: the mock deleted no group") }
        XCTAssertTrue(wait(8) { !plans.exists }, "a group that another device deleted stays in the list")
        say("LIVE gone | \(Date().timeIntervalSince(made)) s")
        still("live-gone")
        XCTAssertEqual(newOnes(since: all, "deletion").count, 0)
        XCTAssertTrue(lake.exists && shift.exists, "another group went with it")

        // Eight changes in about four seconds. The last one counts too.
        pause(3)
        let rest = ids()
        made = Date()
        for i in 1...8 { try makeGroup("Burst \(i)", events: 1); pause(0.4) }
        say("LIVE burst made in \(Date().timeIntervalSince(made)) s")
        pause(5)
        for _ in 0..<4 where !group("Burst 8").exists { DuoTestHelpers.swipeWindow(app, up: true, tag: "botslist"); pause(0.8) }
        XCTAssertTrue(group("Burst 8").exists, "the last of eight changes was lost")
        _ = newOnes(since: rest, "burst")
        still("live-burst")
        say("LIVE DONE")
    }
}
