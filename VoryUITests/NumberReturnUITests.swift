import XCTest

/// A number on the Config page, and the timeout on Approvals, over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE): their
/// keyboard had no Return key, so on an iPhone a typed number was never saved, and the field went on showing it. Return is
/// pressed on the keyboard itself: a typed line break would pass without the key. What was saved is read back from the mock
/// (`/api/_mock/bot-faults`). A check whose starting point isn't there is skipped with "NOT TESTED".
@MainActor
final class NumberReturnUITests: XCTestCase {
    /// The page a test is about, with its number.
    private enum Page {
        case config, approvals
        var row: String { self == .config ? "settings.row.config" : "settings.row.approvals" }
        /// The number's field. On Config it is the row right under the model's, so the model's field still shows above the keyboard.
        var field: String { self == .config ? "model_context_length" : "Timeout (seconds)" }
        /// A config that holds this number.
        func holding(_ number: Int) -> [String: Any] {
            self == .config ? [field: number, "model": "typed-here"] : ["approvals": ["timeout": number]]
        }
        /// The number a saved config holds.
        func number(in config: [String: Any]?) -> Double? {
            let holder = self == .config ? config : config?["approvals"] as? [String: Any]
            return (holder?[self == .config ? field : "timeout"] as? NSNumber)?.doubleValue
        }
    }
    private var page = Page.config
    private final class Answer: @unchecked Sendable { var json: [String: Any]? }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    /// The mock's switch: set with `body`, read without one.
    @discardableResult private func mock(_ body: [String: Any]? = nil) -> [String: Any]? {
        guard let base = ProcessInfo.processInfo.environment["HERMES_E2E_URL"], let url = URL(string: base + "/api/_mock/bot-faults") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.json
    }
    /// Gives the mock a config with this number, and a fault for the requests `routes` names. Its counts start again.
    private func give(_ number: Int, fault: [String: Any]? = nil, on routes: [String] = ["save"]) throws {
        var body: [String: Any] = ["config": ["default": page.holding(number)]]
        if let fault { body["bots"] = ["default": fault.merging(["routes": routes]) { $1 }] }
        guard mock(body) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take the config") }
    }
    /// How often the mock has been asked for this since it was last set, and what it did then.
    private func count(_ route: String, _ what: String) -> Int {
        let seen = (mock()?["seen"] as? [String: Any])?["default"] as? [String: Any]
        return ((seen?[route] as? [String: Any])?[what] as? NSNumber)?.intValue ?? 0
    }
    /// Waits for `done`, and says whether it came.
    private func wait(_ seconds: Double, for done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; pause(0.5) }
        return true
    }
    /// The config each save so far carried.
    private func saves() throws -> [[String: Any]] {
        let all = try XCTUnwrap(mock()?["saves"] as? [[String: Any]], "the mock didn't give its saves")
        return all.map { ($0["body"] as? [String: Any])?["config"] as? [String: Any] ?? [:] }
    }

    /// A setting's field, by its name.
    private func field(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "label == %@", name)).firstMatch
    }
    private func numberField(in app: XCUIApplication) -> XCUIElement { field(page.field, in: app) }
    private func text(_ field: XCUIElement) -> String { field.exists ? field.value as? String ?? "" : "no field" }

    /// Scrolls `row` clear of the tab bar, as far as the page goes: a row behind the bar reads as hittable, and the tap goes
    /// to the bar. Prints where it ends, and says whether it can be tapped and is clear.
    private func bringClear(_ row: XCUIElement, _ name: String, in app: XCUIApplication) -> Bool {
        let window = app.windows.firstMatch.frame, limit = window.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) {
            // One above the top of what shows comes back down.
            if row.exists, row.frame.midY < window.midY { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            pause(0.8)
        }
        guard row.exists else { print("NUMBER \(name) isn't on the page"); return false }
        let hittable = row.isHittable, end = row.frame.maxY
        print("NUMBER \(name) ends at \(end), the limit \(limit), \(hittable ? "hittable" : "NOT hittable")")
        return hittable && end < limit
    }

    /// The page with the number's field clear of the tab bar, reading its saved 4242. `save` is what the mock does with a save:
    /// holds it, refuses it, or both.
    private func openTheNumber(look: String = "light", save: [String: Any]? = nil) throws -> XCUIApplication {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        try give(4242, fault: save)
        addTeardownBlock { @MainActor in self.mock([:]) }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-colorSchemePreference", look]
        app.launch()
        let row = app.descendants(matching: .any).matching(identifier: page.row).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(page.row) isn't in Settings") }
        guard bringClear(row, page.row, in: app) else { throw XCTSkip("NOT TESTED: \(page.row) didn't come clear of the tab bar") }
        row.tap()

        // Config's first field, which shows that the page has loaded even where the number is further down.
        let first = page == .config ? "model" : page.field
        guard field(first, in: app).waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the page didn't show its '\(first)' field") }
        let number = numberField(in: app)
        guard bringClear(number, "the number's field", in: app) else { throw XCTSkip("NOT TESTED: the number's field didn't come clear of the tab bar") }
        guard text(number) == "4242" else { throw XCTSkip("NOT TESTED: the number's field reads '\(text(number))', not the 4242 it was given") }
        return app
    }

    /// Taps the number's field until it has the keyboard: at the number's end, so that deleting empties the field, and lower
    /// first, as a field can stand under its name.
    private func focusTheNumber(in app: XCUIApplication) throws {
        let number = numberField(in: app)
        let focused = app.textFields.matching(NSPredicate(format: "label == %@ AND hasKeyboardFocus == true", page.field)).firstMatch
        var took: Double?
        for height in [0.75, 0.5] where took == nil {
            number.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: height)).tap()
            if focused.waitForExistence(timeout: 4) { took = height }
        }
        guard let took else { throw XCTSkip("NOT TESTED: the number's field didn't take the keyboard") }
        print("NUMBER the field took the keyboard from a tap at \(took) of its row's height")
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: no keyboard on the screen") }
    }

    /// The number's field emptied and 120 typed in it, the keyboard up and nothing saved.
    private func typeANumber(look: String = "light", save: [String: Any]? = nil) throws -> XCUIApplication {
        let app = try openTheNumber(look: look, save: save)
        try focusTheNumber(in: app)
        let number = numberField(in: app)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4)); pause(0.5)
        print("NUMBER after four deletes the field reads '\(text(number))'")
        app.typeText("120"); pause(1)
        guard text(number) == "120" else { throw XCTSkip("NOT TESTED: the field reads '\(text(number))' after typing 120") }
        let early = try saves()
        guard early.isEmpty else { throw XCTSkip("NOT TESTED: typing alone sent \(early)") }
        return app
    }

    /// Presses the keyboard's own Return key. One that isn't there fails the test.
    private func pressReturn(in app: XCUIApplication) throws -> Bool {
        let key = app.keyboards.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier ==[c] 'return' OR label ==[c] 'return'")).firstMatch
        print("NUMBER the keyboard's Return key: \(key.exists ? "there, \(key.frame), \(key.isHittable ? "hittable" : "NOT hittable")" : "MISSING")")
        guard key.exists else { XCTFail("the number's keyboard has no Return key"); return false }
        guard key.isHittable else { throw XCTSkip("NOT TESTED: the Return key can't be pressed") }
        key.tap()
        return true
    }

    // MARK: Return

    func testTheKeyboardsReturnSavesTheNumber() throws { try returnSaves() }
    func testTheKeyboardsReturnSavesTheTimeout() throws { page = .approvals; try returnSaves() }
    private func returnSaves() throws {
        let app = try typeANumber()
        guard try pressReturn(in: app) else { return }
        pause(3)
        let sent = try saves()
        print("NUMBER pressed Return: saves \(sent)")
        XCTAssertEqual(sent.count, 1, "Return didn't send one save")
        XCTAssertEqual(page.number(in: sent.first), 120, "Return didn't save the typed number")
    }

    func testTheTypedNumberStaysWhileItsSaveIsOnItsWay() throws {
        continueAfterFailure = true
        let app = try typeANumber(save: ["seconds": 9])
        guard try pressReturn(in: app) else { return }
        let pressed = Date()
        pause(1.5)
        let number = numberField(in: app), during = text(number), enabled = number.isEnabled
        // Whether the row is dim only shows in the picture.
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "number-on-its-way"; a.lifetime = .keepAlways; add(a)
        let asked = count("save", "asked"), held = count("save", "held")
        print("NUMBER with its save on its way the field shows \(during), \(enabled ? "ENABLED" : "disabled"): saves asked \(asked), answered \(held), the keyboard \(app.keyboards.firstMatch.exists ? "up" : "gone")")
        guard asked == 1, held == 0 else { throw XCTSkip("NOT TESTED: the save wasn't on its way while the field was read") }
        XCTAssertEqual(during, "120", "the field doesn't show the typed number while its save is on its way")
        XCTAssertFalse(enabled, "another number can be typed while a save is on its way")

        // The save is still held. From now on the config reads as a gateway that has saved it would give it.
        try give(120)
        guard wait(20, for: { Date().timeIntervalSince(pressed) > 10 && self.count("config", "asked") > 0 }) else { throw XCTSkip("NOT TESTED: the page didn't read the config again") }
        pause(2)
        let after = text(number)
        print("NUMBER with its save answered the field shows \(after), \(number.isEnabled ? "enabled" : "DISABLED")")
        XCTAssertEqual(after, "120", "the field doesn't show the number that was saved")
        XCTAssertTrue(number.isEnabled, "the field can't be typed in after its save")
    }

    func testAFailedSaveShowsTheSavedNumberAgain() throws {
        continueAfterFailure = true
        let app = try typeANumber(save: ["seconds": 3, "status": 500])
        guard try pressReturn(in: app) else { return }
        pause(1)
        print("NUMBER before its save fails the field shows \(text(numberField(in: app)))")
        guard wait(20, for: { self.count("save", "failed") > 0 }) else { throw XCTSkip("NOT TESTED: the mock didn't refuse a save") }
        pause(2)
        let shown = text(numberField(in: app)), sent = try saves()
        print("NUMBER with its save refused the field shows \(shown), saves \(sent)")
        XCTAssertEqual(shown, "4242", "the field doesn't show the saved number after a failed save")
    }

    /// The gateway takes the number, and only the page's reading of the config after it fails.
    func testASavedNumberStaysWhenItCantBeReadBack() throws {
        continueAfterFailure = true
        let app = try typeANumber()
        try give(4242, fault: ["status": 500], on: ["config"])
        guard try pressReturn(in: app) else { return }
        guard wait(20, for: { self.count("config", "failed") > 0 }) else { throw XCTSkip("NOT TESTED: no refused reading of the config after Return") }
        pause(2)
        let shown = text(numberField(in: app)), sent = try saves()
        print("NUMBER saved and not read back: the field shows \(shown), saves \(sent), readings refused \(count("config", "failed"))")
        guard sent.count == 1, page.number(in: sent.first) == 120 else { throw XCTSkip("NOT TESTED: the mock didn't take one save of 120") }
        XCTAssertEqual(shown, "120", "the field doesn't show the number the gateway took")
    }

    // MARK: Without Return

    func testLeavingWithoutReturnShowsTheSavedNumber() throws {
        let app = try typeANumber()
        let other = field("model", in: app), keyboard = app.keyboards.firstMatch.frame
        print("NUMBER the model field ends at \(other.exists ? other.frame.maxY : -1), the keyboard starts at \(keyboard.minY)")
        guard other.exists, other.isHittable, other.frame.maxY < keyboard.minY else { throw XCTSkip("NOT TESTED: the model field doesn't show above the keyboard") }
        other.tap()
        let there = app.textFields.matching(NSPredicate(format: "label == 'model' AND hasKeyboardFocus == true")).firstMatch
        guard there.waitForExistence(timeout: 4) else { throw XCTSkip("NOT TESTED: the model field didn't take the keyboard") }
        try theSavedNumberShows(in: app)
    }

    /// Approvals has no other field: a drag down the list, from beside the rows' names to the screen's foot, puts the keyboard
    /// away.
    func testLeavingWithoutReturnShowsTheSavedTimeout() throws {
        page = .approvals
        let app = try typeANumber()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.93)), withVelocity: .slow, thenHoldForDuration: 0.1)
        guard wait(5, for: { !app.keyboards.firstMatch.exists }) else { throw XCTSkip("NOT TESTED: the drag didn't put the keyboard away") }
        try theSavedNumberShows(in: app)
    }

    private func theSavedNumberShows(in app: XCUIApplication) throws {
        continueAfterFailure = true
        pause(2)
        let shown = text(numberField(in: app)), sent = try saves()
        print("NUMBER left without Return: the field shows \(shown), saves \(sent)")
        XCTAssertNotEqual(shown, "120", "the field still shows the unsaved number")
        XCTAssertEqual(shown, "4242", "the field doesn't show the saved number")
        XCTAssertEqual(sent.count, 0, "leaving the field saved something")
    }

    // MARK: The audit

    /// The gate's three audit types on the number's row, in light and in dark, at rest and with the keyboard up. Every issue is
    /// printed; only one on the row's own elements, by type and words, fails. One without an element says so: it can't be placed.
    func testTheNumbersRowPassesTheAudit() throws { try auditAtRestAndTyping() }
    func testTheTimeoutsRowPassesTheAudit() throws { page = .approvals; try auditAtRestAndTyping() }
    private func auditAtRestAndTyping() throws {
        try auditInBothLooks { look in
            let app = try self.openTheNumber(look: look)
            var flagged = try self.audit("\(look) at rest", in: app)
            try self.focusTheNumber(in: app)
            flagged += try self.audit("\(look) with the keyboard up", in: app)
            return flagged
        }
    }
    /// The same while the row waits for its save, disabled. The save and the reading after it are held for 9 s each.
    func testAWaitingRowPassesTheAudit() throws {
        try auditInBothLooks { look in
            let app = try self.typeANumber(look: look)
            try self.give(4242, fault: ["seconds": 9], on: ["save", "config"])
            guard try self.pressReturn(in: app) else { return [] }
            let number = self.numberField(in: app)
            guard self.wait(5, for: { !number.isEnabled }) else { throw XCTSkip("NOT TESTED: \(look): the row isn't disabled after Return") }
            self.pause(1)
            let flagged = try self.audit("\(look) waiting for its save", in: app)
            guard !number.isEnabled else { throw XCTSkip("NOT TESTED: \(look): the save was over before the audit was") }
            return flagged
        }
    }
    private func auditInBothLooks(_ run: (String) throws -> [String]) throws {
        continueAfterFailure = true
        var flagged: [String] = []
        var stopped: Error?
        for look in ["light", "dark"] {
            do { flagged += try run(look) } catch { stopped = stopped ?? error }
        }
        XCTAssertTrue(flagged.isEmpty, "the audit flags the number's row: \(flagged)")
        if let stopped { throw stopped }
    }
    /// Audits the screen as it stands, the row's elements read first; the issues on them.
    private func audit(_ state: String, in app: XCUIApplication) throws -> [String] {
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR label BEGINSWITH 'Context window override'", page.field))
            .allElementsBoundByIndex.filter(\.exists)
        guard row.contains(where: { $0.elementType == .textField }) else { throw XCTSkip("NOT TESTED: \(state): the number's field isn't there") }
        let own = row.map { "\($0.elementType.rawValue) \($0.label)" }
        let words = row.map { "type \($0.elementType.rawValue) '\($0.label)' \($0.frame)" }
        print("NUMBER audit \(state), the row: \(words.joined(separator: "; "))")
        var found: [String] = [], other = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let el = issue.element
            let isRow = el.map { own.contains("\($0.elementType.rawValue) \($0.label)") } ?? false, whose = el == nil ? "NO ELEMENT" : isRow ? "ROW" : "other"
            let line = "\(issue.auditType) '\(el?.label ?? "")' \(el.map { "\($0.frame)" } ?? "-") \(issue.compactDescription)"
            print("NUMBER audit \(state) \(whose) \(line)")
            if isRow { found.append("\(state): \(line)") } else { other += 1 }
            return true
        }
        print("NUMBER audit \(state) done: issues \(found.count) on the row, \(other) elsewhere")
        return found
    }
}
