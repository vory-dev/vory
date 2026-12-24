import XCTest

/// Settings, Sessions and API Keys & Environment: a row's Delete or Clear asks first, and a full swipe does neither by itself.
/// What became of the chat or the key is read from the mock's own list. Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class RowActionAsksUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = "", token = ""
    /// The mock's chat to delete.
    private static let chat = (id: "20260921_093355_d4e5f6", title: "Rewrite the nightly export job")
    /// A made-up key, set by the test itself.
    private static let key = "VORY_MADE_UP_KEY"

    final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func set(_ d: Data?) { lock.withLock { data = d } }
        func get() -> Data? { lock.withLock { data } }
    }

    private func connect() throws {
        continueAfterFailure = false
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock gateway")
        }
        (base, token) = (u, t)
    }

    private func launch() {
        let args = ["-companionPromptShown", "YES", "-launchTab", "settings", "-colorSchemePreference", "light"]
        if let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", base, token, "Workshop"] + args
        } else {
            app = XCUIApplication()
            app.launchArguments = args
        }
        app.launch()
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
        }
    }

    // MARK: The mock

    @discardableResult private func ask(_ path: String, put body: [String: String]? = nil) -> [String: Any]? {
        guard let u = URL(string: base + path) else { return nil }
        var request = URLRequest(url: u)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let done = expectation(description: path), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            answer.set(data)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return answer.get().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Whether the gateway has the chat. Nil: it didn't say.
    private func hasChat() -> Bool? {
        (ask("/api/sessions?archived=include&limit=100")?["sessions"] as? [[String: Any]])?.contains { $0["id"] as? String == Self.chat.id }
    }

    /// Whether the key is set on the gateway. Nil: it didn't say.
    private func hasKey() -> Bool? {
        guard let all = ask("/api/env"), all["OPENAI_API_KEY"] != nil else { return nil }
        return (all[Self.key] as? [String: Any])?["is_set"] as? Bool ?? false
    }

    // MARK: The pages

    /// One drag up the window's middle, held at its end so the list doesn't fling.
    private func scroll() {
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
    }

    /// Scrolled to where nothing at the window's lower edge would take a touch on it.
    private func reach(_ row: XCUIElement) -> Bool {
        let limit = app.windows.firstMatch.frame.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) { scroll() }
        return row.exists && row.isHittable && row.frame.maxY < limit
    }

    private func openPage(_ id: String) {
        XCTAssertTrue(app.waitForSettingsRoot(timeout: 20), "CASE NOT MADE: no Settings rows")
        XCTAssertTrue(app.goToPage(with: id), "CASE NOT MADE: no page with \(id) on it")
        // With five tabs the Gateways row is More's own, by another name.
        let row = id == "gateways" ? app.gatewaysRow() ?? any("settings.row.gateways") : any("settings.row.\(id)")
        XCTAssertTrue(reach(row), "CASE NOT MADE: no \(id) row")
        row.tap()
        pause(1.5)
    }

    /// One drag from the right end of the row's cell to the window's left edge. The cell and not `row`: a plain button ends where
    /// its text does. `control`: where a control at the cell's right end begins. It would take the touch, so the drag starts left
    /// of it.
    private func swipeAllTheWay(_ row: XCUIElement, _ tag: String, leftOf control: CGFloat = .infinity) {
        let w = app.windows.firstMatch, middle = CGPoint(x: row.frame.midX, y: row.frame.midY)
        let under = app.cells.allElementsBoundByIndex.filter { $0.exists && $0.frame.contains(middle) }
        guard let cell = under.first(where: \.isHittable) ?? under.first else { return XCTFail("CASE NOT MADE: no cell for the row on \(tag)") }
        let from = min(cell.frame.maxX - 12, control - 10), to = w.frame.minX + 4
        let part = (from - to) / cell.frame.width
        print(String(format: "ROWASK \(tag) swipe: %.0f of the cell's %.0f points, %.2f", from - to, cell.frame.width, part))
        guard part >= 0.6 else { return XCTFail(String(format: "CASE NOT MADE: the drag on \(tag) is only %.2f of its cell", part)) }
        let at = { (x: CGFloat) in w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - w.frame.minX, dy: middle.y - w.frame.minY)) }
        at(from).press(forDuration: 0.05, thenDragTo: at(to), withVelocity: .default, thenHoldForDuration: 0)
        pause(2)
    }

    /// The row's action behind a short swipe, tapped.
    private func tapAction(_ label: String, of row: XCUIElement) -> Bool {
        let action = app.buttons[label].firstMatch
        if !action.exists { row.swipeLeft(velocity: .slow) }
        guard action.waitForExistence(timeout: 5) else { return false }
        action.tap()
        return true
    }

    /// What both pages have to do. `there`: whether the gateway still has it.
    private func check(_ tag: String, _ label: String, of row: XCUIElement, title: String, words: String, there: @MainActor () -> Bool?) {
        let question = app.alerts[title].firstMatch
        XCTAssertEqual(there(), true, "CASE NOT MADE: the mock doesn't have it")

        swipeAllTheWay(row, tag)
        shot("\(tag)-after-full-swipe")
        XCTAssertEqual(there(), true, "a full swipe took it off the gateway and nothing asked")
        XCTAssertTrue(row.exists, "the row went, the gateway has it")
        XCTAssertFalse(question.exists, "a full swipe asks by itself")
        print("ROWASK \(tag) full swipe: still there")

        XCTAssertTrue(tapAction(label, of: row), "CASE NOT MADE: no \(label) behind the row")
        XCTAssertTrue(question.waitForExistence(timeout: 5), "\(label) didn't ask first")
        shot("\(tag)-question")
        XCTAssertTrue(question.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch.exists, "not the words for it")
        question.buttons["Cancel"].tap()
        pause(2)
        XCTAssertEqual(there(), true, "Cancel took it off the gateway")
        XCTAssertTrue(row.exists, "the row went with Cancel")
        print("ROWASK \(tag) cancel: still there")

        XCTAssertTrue(tapAction(label, of: row), "CASE NOT MADE: no \(label) behind the row, the second time")
        XCTAssertTrue(question.waitForExistence(timeout: 5), "\(label) didn't ask the second time")
        question.buttons[label].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "its row stayed")
        XCTAssertEqual(there(), false, "the gateway still has it")
        print("ROWASK \(tag) \(label): gone")
    }

    /// A page whose button asked already: a full swipe shows the button and asks nothing by itself. Answered with Cancel only.
    private func checkSwipe(_ tag: String, _ label: String, of row: XCUIElement, title: String, leftOf control: CGFloat) {
        let question = app.alerts[title].firstMatch
        XCTAssertFalse(app.buttons[label].firstMatch.exists, "CASE NOT MADE: a \(label) is there before the swipe")
        swipeAllTheWay(row, tag, leftOf: control)
        shot("\(tag)-after-full-swipe")
        XCTAssertFalse(question.exists, "a full swipe on \(tag) asks by itself")
        XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 3), "a full swipe on \(tag) shows no \(label)")
        app.buttons[label].firstMatch.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "\(label) on \(tag) didn't ask")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5), "Cancel left the question up")
        pause(1)
        XCTAssertTrue(row.exists, "the row on \(tag) went with Cancel")
        print("ROWASK \(tag) full swipe: the button only")
    }

    // MARK: Tests

    /// MCP Servers asked before, but a full swipe brought the question up by itself.
    func testAFullSwipeOnMCPServersOnlyShowsTheButton() throws {
        try connect()
        launch()
        openPage("mcp")
        let server = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'filesystem'")).firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 15), "CASE NOT MADE: the server isn't on the page")
        // The row reads as a switch as a whole; the one to press is inside it, where the system shows it apart.
        let knob = server.switches.firstMatch
        checkSwipe("mcp", "Remove", of: server, title: "Remove MCP server?", leftOf: knob.exists ? knob.frame.minX : server.frame.maxX - 90)
    }

    /// Gateways, the same.
    func testAFullSwipeOnGatewaysOnlyShowsTheButton() throws {
        try connect()
        launch()
        openPage("gateways")
        // Only this page has an Edit beside the gateway; the card that opens it begins with the gateway's name too.
        let edit = app.buttons["Edit Workshop"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 15) && edit.isHittable, "CASE NOT MADE: the Gateways page isn't in front")
        let gateway = try XCTUnwrap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Workshop' AND NOT (label BEGINSWITH 'Edit')")).allElementsBoundByIndex
            .first { $0.isHittable && abs($0.frame.midY - edit.frame.midY) < 20 }, "CASE NOT MADE: the gateway's row isn't beside its Edit")
        checkSwipe("gateways", "Delete", of: gateway, title: "Remove gateway?", leftOf: edit.frame.minX)
    }

    func testDeleteInSessionsAsksFirst() throws {
        try connect()
        launch()
        openPage("sessions")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.chat.title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "CASE NOT MADE: the chat isn't on the page")
        check("sessions", "Delete", of: row, title: "Delete chat?",
              words: "This removes the session and its transcript from the gateway.", there: hasChat)
    }

    /// The mock takes an added key off its list with Clear, so the row goes too.
    func testClearingAKeyAsksFirst() throws {
        try connect()
        XCTAssertEqual(hasKey(), false, "CASE NOT MADE: the made-up key is there before the test, or the mock didn't say")
        ask("/api/env", put: ["key": Self.key, "value": "made-up-value"])
        XCTAssertEqual(hasKey(), true, "CASE NOT MADE: the mock didn't take the key")
        launch()
        openPage("env")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.key)).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ANTHROPIC_API_KEY'")).firstMatch.waitForExistence(timeout: 15), "CASE NOT MADE: the page has no keys")
        XCTAssertTrue(reach(row), "CASE NOT MADE: the key isn't on the page")
        check("env", "Clear", of: row, title: "Clear \(Self.key)?", words: "This removes the key from the gateway. Vory can't bring it back.", there: hasKey)
    }
}
