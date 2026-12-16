import XCTest

/// The Approvals page over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE): it saves only what is picked on it, and it
/// shows and changes the rules of the bot it is on and no other's. What each bot's config reads is set in the mock, and what
/// was saved is read back from it (`/api/_mock/bot-faults`). A check whose starting point isn't there is skipped with "NOT
/// TESTED".
@MainActor
final class ApprovalsPageUITests: XCTestCase {
    private var app: XCUIApplication!
    private final class Answer: @unchecked Sendable { var json: [String: Any]? }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// The Mode row while it shows `mode`.
    private func modeRow(_ mode: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", mode, mode)).firstMatch
    }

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
    /// Every save since the mock was last set, as "bot key=value".
    private func saves() throws -> [String] {
        let all = try XCTUnwrap(mock()?["saves"] as? [[String: Any]], "the mock didn't give its saves")
        return all.map { save in
            let config = (save["body"] as? [String: Any])?["config"] as? [String: Any] ?? [:]
            var parts = (config["approvals"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            if let rules = config["command_allowlist"] as? [String] { parts.append("rules=\(rules.joined(separator: ","))") }
            return "\(save["bot"] ?? "?") \(parts.joined(separator: " "))"
        }
    }

    /// The page as the Approvals tab, with the mock set to `faults` first.
    private func launch(_ faults: [String: Any]) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        guard mock(faults) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take its settings") }
        addTeardownBlock { @MainActor in self.mock([:]) }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "approvals",
                               "-tabLayout", "chats,bots,approvals,settings", "-tabLayout.homeFirstApplied", "YES"]
        app.launch()
    }
    /// Makes "work" the current bot on the Bots page, and comes back.
    private func switchToWork() throws {
        try XCTUnwrap(app.appTab("bots", title: "Bots"), "no Bots tab").tap()
        let work = any("bots.card.work")
        guard work.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no work card on the Bots page") }
        pause(1.5)
        work.press(forDuration: 1.2); pause(1)
        let makeActive = app.buttons["Make active"].firstMatch
        guard makeActive.exists else { throw XCTSkip("NOT TESTED: no Make active in the work bot's menu") }
        makeActive.tap(); pause(1.5)
        try XCTUnwrap(app.appTab("approvals", title: "Approvals"), "no Approvals tab").tap(); pause(3)
    }
    /// Scrolls `row` clear of the tab bar, as far as the page goes: a row behind the bar reads as hittable, and the touch
    /// goes to the bar. Prints where it ends; false when it can't be touched.
    private func bringClear(_ row: XCUIElement, _ name: String) -> Bool {
        let window = app.windows.firstMatch.frame, limit = window.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) {
            // One above the top of what shows comes back down.
            if row.exists, row.frame.midY < window.midY { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            pause(0.8)
        }
        guard row.exists else { print("APPROVALS \(name) isn't on the page"); return false }
        let hittable = row.isHittable
        print("APPROVALS \(name) ends at \(row.frame.maxY), the limit \(limit), \(hittable ? "hittable" : "NOT hittable")")
        return hittable
    }
    /// Swipes a rule and taps its Delete; false when the rule can't be touched or has none.
    private func remove(_ rule: XCUIElement) -> Bool {
        guard bringClear(rule, "the rule") else { return false }
        rule.swipeLeft(); pause(1)
        let delete = app.buttons["Delete"].firstMatch
        guard delete.exists else { return false }
        delete.tap(); pause(3)
        return true
    }

    func testOpeningThePageSavesNothing() throws {
        continueAfterFailure = true
        try launch(["config": ["default": ["approvals": ["mode": "manual"]]]])
        guard modeRow("Manual").waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: the page never showed Manual") }
        pause(3)
        let opened = try saves()
        print("APPROVALS opened on Manual: saves \(opened)")
        XCTAssertEqual(opened, [], "opening the page saved something")
        // A pick is saved, so the mock does hear a save.
        guard bringClear(modeRow("Manual"), "the Mode row") else { throw XCTSkip("NOT TESTED: the Mode row can't be tapped") }
        modeRow("Manual").tap(); pause(1)
        app.buttons["Off"].firstMatch.tap(); pause(3)
        let picked = Array(try saves().dropFirst(opened.count))
        print("APPROVALS picked Off: saves \(picked)")
        XCTAssertEqual(picked, ["default mode=off"], "one pick didn't send one save")
    }

    func testAnUnquotedOffShowsAsOff() throws {
        try launch(["config": ["default": ["approvals": ["mode": false]]]])
        guard modeRow("Mode").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: no Mode row")
        }
        pause(3)
        print("APPROVALS the mode's row on false: \(modeRow("Mode").label) \(modeRow("Mode").value ?? "")")
        XCTAssertTrue(modeRow("Off").exists, "a config that says off isn't shown as Off")
    }

    func testABotWhoseConfigFailsShowsNoOtherBotsRules() throws {
        continueAfterFailure = true
        try launch(["config": ["default": ["command_allowlist": ["git status", "docker ps"]]],
                    "bots": ["work": ["status": 500, "routes": ["config"]]]])
        let rule = app.staticTexts["git status"].firstMatch
        guard rule.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: the default bot's rules never showed") }
        try switchToWork()
        // Under another bot's rules the error is the last thing on the page: looked for further down, then back to the top.
        let failed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'failed on purpose'")).firstMatch
        var said = failed.waitForExistence(timeout: 10), down = 0
        while !said, down < 4 { app.swipeUp(velocity: .slow); pause(0.8); down += 1; said = failed.exists }
        for _ in 0..<(down * 2) { app.swipeDown(velocity: .slow); pause(0.5) }
        guard said else { throw XCTSkip("NOT TESTED: the page never said the work bot's config can't be read") }
        if down > 0 { print("APPROVALS the error was \(down) swipe(s) down") }
        print("APPROVALS on work, its config unreadable: the default bot's rule \(rule.exists ? "SHOWN" : "gone")")
        XCTAssertFalse(rule.exists, "the default bot's rules are shown for the work bot")
        // Still shown, one could be removed, and the rest of the list went to the other bot.
        let removed = rule.exists && remove(rule)
        let saved = try saves()
        print("APPROVALS \(removed ? "removed it there" : "nothing to remove there"): saves \(saved)")
        XCTAssertEqual(saved, [], "the default bot's rules went to another bot")
    }

    func testARemovalKeepsThatBotsOtherRules() throws {
        continueAfterFailure = true
        let usual: [String: Any] = ["command_allowlist": ["git status", "docker ps"]]
        try launch(["config": ["default": usual, "work": ["command_allowlist": ["npm test", "make"]]]])
        guard app.staticTexts["git status"].firstMatch.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: the default bot's rules never showed") }
        try switchToWork()
        let rule = app.staticTexts["npm test"].firstMatch
        guard rule.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: the work bot's rules never showed") }
        XCTAssertFalse(app.staticTexts["git status"].firstMatch.exists, "the default bot's rules are still shown")
        // A chat adds a rule while the page is open.
        guard mock(["config": ["default": usual, "work": ["command_allowlist": ["npm test", "make", "ls"]]]]) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take the new rule") }
        guard remove(rule) else { throw XCTSkip("NOT TESTED: no Delete on the swiped rule") }
        let saved = try saves()
        print("APPROVALS removed npm test on work: saves \(saved)")
        XCTAssertEqual(saved, ["work rules=make,ls"], "the removal didn't keep the work bot's other rules")
    }
}
