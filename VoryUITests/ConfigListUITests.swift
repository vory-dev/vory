import XCTest

/// A setting that is a list, on the Config page over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE): typing in it and
/// pressing Return saved the whole list as one piece of text, and its rules stopped matching. What was saved is read back
/// from the mock (`/api/_mock/bot-faults`). A check whose starting point isn't there is skipped with "NOT TESTED".
@MainActor
final class ConfigListUITests: XCTestCase {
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
    /// The config each save so far carried.
    private func saves() throws -> [[String: Any]] {
        let all = try XCTUnwrap(mock()?["saves"] as? [[String: Any]], "the mock didn't give its saves")
        return all.map { ($0["body"] as? [String: Any])?["config"] as? [String: Any] ?? [:] }
    }

    /// Scrolls `row` clear of the tab bar, as far as the page goes: a row behind the bar reads as hittable, and the tap goes
    /// to the bar. Prints where it ends, and says whether it can be tapped and whether it is clear.
    private func bringClear(_ row: XCUIElement, _ name: String, in app: XCUIApplication) -> (hittable: Bool, clear: Bool) {
        let window = app.windows.firstMatch.frame, limit = window.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) {
            // One above the top of what shows comes back down.
            if row.exists, row.frame.midY < window.midY { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            pause(0.8)
        }
        guard row.exists else { print("CONFIG \(name) isn't on the page"); return (false, false) }
        let hittable = row.isHittable, end = row.frame.maxY
        print("CONFIG \(name) ends at \(end), the limit \(limit), \(hittable ? "hittable" : "NOT hittable")")
        return (hittable, hittable && end < limit)
    }

    func testTypingInAListSavesNothing() throws {
        continueAfterFailure = true
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        let config: [String: Any] = ["command_allowlist": ["git status", "docker ps"], "agent": ["reasoning_effort": "medium"], "model": "typed-here"]
        guard mock(["config": ["default": config]]) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take the config") }
        defer { mock([:]) }

        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings"]
        app.launch()
        let page = app.descendants(matching: .any).matching(identifier: "settings.row.config").firstMatch
        guard page.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: no Config row in Settings") }
        guard bringClear(page, "the Config row", in: app).clear else { throw XCTSkip("NOT TESTED: the Config row didn't come clear of the tab bar") }
        page.tap()

        // A setting that is text takes what is typed, so the mock does hear a save.
        let text = app.textFields.matching(NSPredicate(format: "value == 'typed-here'")).firstMatch
        guard text.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the Config page didn't show its model field") }
        guard bringClear(text, "the model field", in: app).hittable else { throw XCTSkip("NOT TESTED: the model field can't be tapped") }
        text.tap(); text.typeText("x\n"); pause(3)
        let first = try saves()
        print("CONFIG typed in a text setting: saves \(first)")
        guard first.count == 1, (first.first?["model"] as? String)?.contains("x") == true else { throw XCTSkip("NOT TESTED: typing in a text setting sent \(first)") }

        // The list, by its rules: in a field, or as plain text.
        let rules = NSPredicate(format: "value CONTAINS 'git status' OR label CONTAINS 'git status'")
        let shown = app.descendants(matching: .any).matching(rules).firstMatch
        guard shown.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: the list isn't on the page") }
        let field = app.textFields.matching(rules).firstMatch
        print("CONFIG the list is \(field.exists ? "a field" : "text to read")")
        let typed = field.exists, row = typed ? field : shown
        guard bringClear(row, "the list's row", in: app).hittable else { throw XCTSkip("NOT TESTED: the list's row can't be tapped") }
        if typed {
            // Too long to stand beside its name, the field is under it: a tap in the row's middle lands between the two.
            let focused = app.textFields.matching(rules).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
            var took: Double?
            for height in [0.75, 0.5] where took == nil {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: height)).tap()
                if focused.waitForExistence(timeout: 4) { took = height }
            }
            guard let took else { throw XCTSkip("NOT TESTED: the list's field didn't take the keyboard") }
            print("CONFIG the list's field took the keyboard from a tap at \(took) of its row's height")
            row.typeText("x\n")
        } else {
            row.tap()
            print("CONFIG the list's text was tapped")
        }
        pause(3)
        let more = Array(try saves().dropFirst(first.count))
        print("CONFIG typed in the list: saves \(more)")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "config-list"; a.lifetime = .keepAlways; add(a)
        XCTAssertFalse(field.exists, "the list can be typed in")
        XCTAssertEqual(more.count, 0, "the list was saved as \(more.map { $0["command_allowlist"] ?? "nothing" })")
        XCTAssertTrue(app.staticTexts["Change this in Settings › Approval rules."].exists, "the list doesn't say where it is changed")
    }
}
