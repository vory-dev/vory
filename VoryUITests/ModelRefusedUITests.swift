import XCTest

/// A model picked on the Model page that the gateway refuses: the page says so and keeps the model that is set. The mock gateway
/// (HERMES_E2E_URL / TOKEN / BUNDLE) has no route for a pick and answers 404, as a Hermes without it does. The test asks the mock
/// itself first. One that takes a pick can't show this, and the test is skipped with "NOT TESTED". Over one that refuses, a page
/// that says nothing fails.
@MainActor
final class ModelRefusedUITests: XCTestCase {
    private var app: XCUIApplication!

    private final class Answer: @unchecked Sendable { var status = 0 }
    /// What the gateway answers to a pick of `model`, asked past the app.
    private func answer(to model: String, at base: String, _ token: String) -> Int {
        guard let url = URL(string: base + "/api/model/set") else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.timeoutInterval = 10
        request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["scope": "main", "provider": "anthropic", "model": model])
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            answer.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.status
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func testARefusedPickIsSaidOnThePage() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        try DuoTestHelpers.countRequests(at: url)
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-tabLayout", "chats,bots,settings", "-tabLayout.homeFirstApplied", "YES"]
        app.launch()
        let row = any("settings.row.model"), limit = app.windows.firstMatch.frame.maxY - 150
        guard app.waitForSettingsRoot(timeout: 30), app.goToPage(with: "model") else { throw XCTSkip("NOT TESTED: no Settings rows") }
        for _ in 0..<10 where !(row.exists && row.isHittable && row.frame.maxY < limit) { app.swipeUp(velocity: .slow); pause(0.8) }
        guard row.exists, row.isHittable else { throw XCTSkip("NOT TESTED: the Model row can't be tapped") }
        row.tap()

        let change = app.buttons["Change default model"].firstMatch, picked = "anthropic/claude-haiku-4.5"
        let refusal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'HTTP 404'")).firstMatch
        /// What the Current line says, its name and its value read as one or as two.
        func sets(_ model: String) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", model, model)).firstMatch.exists
        }
        guard change.waitForExistence(timeout: 20), change.isEnabled else { throw XCTSkip("NOT TESTED: the page has no model to change") }
        let set = "anthropic/claude-sonnet-4.6"
        guard sets(set), !sets(picked), !refusal.exists else { throw XCTSkip("NOT TESTED: the page doesn't start with \(set) and no refusal") }
        // With the model that is set, so that a gateway that takes it changes nothing.
        let status = answer(to: set, at: url, token)
        print("MODEL the gateway answers a pick with \(status)")
        guard status == 404 else { throw XCTSkip("NOT TESTED: the gateway answers a pick with \(status), not 404") }
        change.tap(); pause(1)
        let choice = app.buttons[picked].firstMatch
        for _ in 0..<4 where !(choice.exists && choice.isHittable) { app.swipeUp(velocity: .slow); pause(0.6) }
        guard choice.exists, choice.isHittable else { throw XCTSkip("NOT TESTED: the menu doesn't offer \(picked)") }
        choice.tap()

        let said = refusal.waitForExistence(timeout: 10)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "model-refused"; a.lifetime = .keepAlways; add(a)
        print("MODEL after the pick the page says '\(said ? refusal.label : "nothing")'; it shows \(sets(set) ? set : "another model")")
        XCTAssertTrue(said, "the page doesn't say that the gateway refused the pick")
        XCTAssertTrue(sets(set) && !sets(picked), "the page shows the refused model as the one that is set")
    }
}
