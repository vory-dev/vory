import XCTest

/// The accessibility audits of the Config and Approvals pages over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE), in
/// light and in dark: the gate's three types, on each state whose rows were changed. What the page shows is printed before
/// each audit, and a state that isn't there is skipped with "NOT TESTED". Every issue is printed ("PAGEAUDIT <look> <state>
/// CHANGED|KNOWN|other ..."), and a test fails only on an issue whose element is one of the changed rows' or inside one, read
/// before the audit (an audit changes the text size and back). An issue with no element is printed as other: it can't be
/// placed. Two names are let through, see `known`, and a test that lets one through says so instead of just passing.
@MainActor
final class ConfigApprovalsAuditUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look = ""
    private var flagged: [String] = []
    /// A setting goes by its key, which the audit doesn't take for words a person reads (#899). Each state lets that one kind
    /// of issue through on that one name, and the test fails if it isn't flagged there: then its exception should go.
    private static let known = ["config-group": "agent.reasoning_effort", "config-menu": "approvals.deny"]
    private static let unreadable = "Label not human-readable"
    private var letThrough: Set<String> = []
    private let gate: XCUIAccessibilityAuditType = [.sufficientElementDescription, .hitRegion, .elementDetection]
    private final class Answer: @unchecked Sendable { var json: [String: Any]? }

    // MARK: Helpers

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func labelled(_ format: String, _ args: CVarArg...) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: args))
    }
    private func notTested(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(look): \(why)") }

    /// The mock's switch.
    private func mock(_ body: [String: Any]) -> Bool {
        guard let base = ProcessInfo.processInfo.environment["HERMES_E2E_URL"], let url = URL(string: base + "/api/_mock/bot-faults") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.json != nil
    }

    /// The app on `tab` in the current look, with the mock set to `faults` first.
    private func launch(_ tab: String, _ faults: [String: Any]) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw notTested("needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        guard mock(faults) else { throw notTested("the mock didn't take its settings") }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", tab,
                               "-tabLayout", "chats,bots,approvals,settings", "-tabLayout.homeFirstApplied", "YES", "-colorSchemePreference", look]
        app.launch()
    }

    /// Runs `body` in light and in dark. What one look flagged still fails the test when the other is skipped.
    private func inBothLooks(_ body: () throws -> Void) throws {
        continueAfterFailure = true
        addTeardownBlock { @MainActor in _ = self.mock([:]) }
        var stopped: Error?
        for next in ["light", "dark"] {
            look = next
            do { try body() } catch { stopped = stopped ?? error }
        }
        XCTAssertTrue(flagged.isEmpty, "the audit flags the changed rows: \(flagged)")
        if let stopped { throw stopped }
        if !letThrough.isEmpty, testRun?.failureCount == 0 {
            print("PAGEAUDIT \(name) passed with \(letThrough.count) known exceptions (#899): \(letThrough.sorted().joined(separator: ", "))")
        }
    }

    /// Scrolls `row` clear of the tab bar, as far as the page goes: a row behind the bar reads as hittable. One that has to be
    /// `clear` and isn't is "NOT TESTED".
    private func bringClear(_ row: XCUIElement, _ name: String, clear: Bool = false) throws {
        let window = app.windows.firstMatch.frame, limit = window.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) {
            // One above the top of what shows comes back down.
            if row.exists, row.frame.midY < window.midY { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            pause(0.8)
        }
        guard row.exists, row.isHittable, !clear || row.frame.maxY < limit else { throw notTested("\(name) can't be brought on screen") }
        print("PAGEAUDIT \(look) on screen: \(name), '\(row.label.prefix(40))', \(row.frame), the limit \(limit)")
    }

    /// What a query finds, printed; nothing found is "NOT TESTED".
    private func find(_ name: String, _ query: XCUIElementQuery) throws -> [XCUIElement] {
        let there = query.allElementsBoundByIndex.filter(\.exists)
        guard !there.isEmpty else { throw notTested("the page doesn't show \(name)") }
        let words = there.map { e in
            "type \(e.elementType.rawValue) '\(e.label.prefix(60))' value '\("\(e.value ?? "")".prefix(40))' \(e.frame)\(e.isEnabled ? "" : " disabled")"
        }
        print("PAGEAUDIT \(look) found \(name): \(words.joined(separator: "; "))")
        return there
    }

    /// The captions and read-only values with these words, printed. They are words and not controls, but each still has to be
    /// there as text, which is what VoiceOver reads: one that isn't fails the test.
    private func asText(_ words: [String], each: Int = 1) -> [XCUIElement] {
        words.flatMap { word in
            let there = app.staticTexts.matching(NSPredicate(format: "label == %@", word)).allElementsBoundByIndex.filter(\.exists)
            let said = word.replacingOccurrences(of: "\n", with: " / ")
            print("PAGEAUDIT \(look) the text '\(said)' is there as text \(there.count) time(s), \(each) wanted: \(there.map { "\($0.frame)" }.joined(separator: "; "))")
            XCTAssertGreaterThanOrEqual(there.count, each, "\(look): '\(said)' isn't there as text")
            return there
        }
    }

    /// One element as the audit names it. A nested type isn't main-actor isolated with its class, so the init that reads the
    /// element is.
    private struct Key {
        let type: UInt, label: String, frame: CGRect
        @MainActor init(_ e: XCUIElement) { type = e.elementType.rawValue; label = e.label; frame = e.frame }
        /// The same type and words, wherever it has moved to; one without words goes by its place, within 2 points.
        func matches(_ o: Key) -> Bool {
            guard type == o.type, label == o.label else { return false }
            return !label.isEmpty || abs(frame.minX - o.frame.minX) <= 2 && abs(frame.minY - o.frame.minY) <= 2
                && abs(frame.maxX - o.frame.maxX) <= 2 && abs(frame.maxY - o.frame.maxY) <= 2
        }
    }

    /// Audits the screen as it stands; `changed` are the changed rows' elements, judged with what is inside them.
    private func audit(_ state: String, changed: [XCUIElement]) throws {
        let keys = changed.flatMap { [Key($0)] + $0.descendants(matching: .any).allElementsBoundByIndex.filter(\.exists).map(Key.init) }
        guard !keys.isEmpty else { throw notTested("\(state): nothing to judge") }
        let look = self.look, start = Date()
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "\(state)-\(look)"; a.lifetime = .keepAlways; add(a)
        let known = Self.known[state]
        var found: [String] = [], other = 0, isKnown = false
        try app.performAccessibilityAudit(for: gate) { issue in
            let el = issue.element
            let isChanged = el.map { e in let k = Key(e); return keys.contains { $0.matches(k) } } ?? false
            let line = "\(issue.auditType) '\(el?.identifier ?? "")' '\(el?.label ?? "")' \(el.map { "\($0.frame)" } ?? "-") \(issue.compactDescription)"
            if isChanged, let known, el?.label == known, issue.auditType == .sufficientElementDescription, issue.compactDescription == Self.unreadable {
                print("PAGEAUDIT \(look) \(state) KNOWN \(line)")
                isKnown = true
                return true
            }
            print("PAGEAUDIT \(look) \(state) \(isChanged ? "CHANGED" : "other") \(line)")
            if isChanged { found.append("\(look) \(state): \(line)") } else { other += 1 }
            return true
        }
        print("PAGEAUDIT \(look) \(state) audited in \(String(format: "%.1f", Date().timeIntervalSince(start))) s: \(changed.count) changed element(s), \(keys.count) with what is in them; issues \(found.count) on them, \(other) elsewhere")
        flagged += found
        guard let known else { return }
        if isKnown {
            letThrough.insert(known)
            print("PAGEAUDIT \(look) \(state) let through: '\(known)', \(Self.unreadable), a known exception (#899)")
        } else {
            XCTFail("\(look) \(state): '\(known)' isn't flagged any more, so its exception (#899) should go")
        }
    }

    // MARK: Config

    func testTheConfigPage() throws {
        try inBothLooks {
            // The level holds a group, which the gateway's own setting never should: the row a group gets.
            let config: [String: Any] = ["command_allowlist": ["git status", "docker ps"], "model": "typed-here", "approvals": ["mode": false],
                                         "agent": ["reasoning_effort": ["effort": "medium", "budget": 3]]]
            try launch("settings", ["config": ["default": config]])
            // The way to a page is worded by layout (SettingsPages.swift:48-51): More, then Settings, when More is the tab's root.
            let moreIsTheTab = any("more.row.settings").waitForExistence(timeout: 10)
            let approvalsWay = moreIsTheTab ? "More \u{203A} Settings \u{203A} Approval rules" : "Settings \u{203A} Approval rules"
            // Config is on Settings (SettingsPages.swift:62): one level in when More is the tab.
            guard app.goToPage(with: "config", timeout: 30) else { throw notTested("couldn't reach Settings from More") }
            let page = any("settings.row.config")
            guard page.waitForExistence(timeout: 30) else { throw notTested("no Config row in Settings") }
            try bringClear(page, "the Config row")
            page.tap()

            let rules = labelled("label CONTAINS 'git status' OR value CONTAINS 'git status'")
            guard rules.firstMatch.waitForExistence(timeout: 20) else { throw notTested("the Config page didn't show its list") }
            try bringClear(rules.firstMatch, "the list", clear: true)
            var rows = try find("the list", rules) + find("the list's name", labelled("label == 'command_allowlist'"))
            rows += asText(["git status\ndocker ps", "Change this in \(approvalsWay).", "Command Allowlist", "Max Live Sessions",
                            "Default model (e.g. anthropic/claude-sonnet-4.6)"])
            rows += try find("the text setting", app.textFields.matching(NSPredicate(format: "label == 'model' AND value == 'typed-here'")))
            try audit("config-list-and-text", changed: rows)

            let group = labelled("label == '2 settings'")
            // Further down than the page has drawn yet: it is there once it has been scrolled to.
            try bringClear(group.firstMatch, "the group", clear: true)
            rows = try find("the group", group) + find("the group's name", labelled("label == 'agent.reasoning_effort'"))
            rows += asText(["2 settings", "Change this in the bot's config file on the gateway.", "Agent \u{2192} Reasoning Effort"])
            try audit("config-group", changed: rows)

            // The list of denied commands stands right above the menu, with nothing in it.
            let deny = labelled("label == 'approvals.deny'").firstMatch
            try bringClear(deny, "the denied commands' row", clear: true)
            let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'approvals.mode'"))
            try bringClear(menu.firstMatch, "the menu", clear: true)
            guard deny.exists, deny.isHittable else { throw notTested("the denied commands' row isn't on screen with the menu") }
            rows = try find("the menu", menu)
            let off = rows.contains { $0.label.localizedCaseInsensitiveContains("off") || "\($0.value ?? "")".localizedCaseInsensitiveContains("off") }
            print("PAGEAUDIT \(look) the menu \(off ? "shows off" : "shows no choice")")
            guard off else { throw notTested("the menu doesn't show off") }
            rows += try find("the denied commands' name", labelled("label == 'approvals.deny'"))
            let none = asText(["(none)"]).filter { $0.frame.midY > deny.frame.maxY && $0.frame.midY < menu.firstMatch.frame.minY }
            XCTAssertEqual(none.count, 1, "\(look): the denied commands' value isn't there as text")
            rows += none + asText(["Change this in the bot's config file on the gateway.", "Approvals \u{2192} Deny", "Dangerous command approval mode"])
            try audit("config-menu", changed: rows)
        }
    }

    // MARK: The Bot picker

    /// The picker at the top of every page for one bot, in the order of Settings' rows and then of More's.
    func testEachPagesBotPicker() throws {
        try inBothLooks {
            try launch("settings", [:])
            guard app.waitForSettingsRoot(timeout: 30) else { throw notTested("Settings isn't open") }
            for page in ["model", "config", "env", "approvals", "sessions", "plugins", "tools", "skills", "mcp", "channels"] {
                guard app.goToPage(with: page) else { throw notTested("More isn't open for \(page)") }
                // One further down than the list has drawn yet is there once it has been scrolled to.
                let row = any("settings.row.\(page)")
                try bringClear(row, "the \(page) row", clear: true)
                row.tap()
                let picker = app.descendants(matching: .any).matching(identifier: "page.botPicker")
                guard picker.firstMatch.waitForExistence(timeout: 20) else { throw notTested("no Bot picker on \(page)") }
                pause(1.5)
                try audit("picker-\(page)", changed: find("the picker on \(page)", picker))
                app.backToSettings()
            }
        }
    }

    // MARK: Approvals

    private static let usual: [String: Any] = ["approvals": ["mode": "manual"], "command_allowlist": ["git status", "docker ps", "npm test"]]

    /// The default bot's page, its mode and its rules loaded: the changed rows' elements.
    private func openApprovals(bots: [String: Any] = [:]) throws -> [XCUIElement] {
        try launch("approvals", ["config": ["default": Self.usual], "bots": bots])
        guard app.staticTexts["git status"].firstMatch.waitForExistence(timeout: 30) else { throw notTested("the Approvals page didn't show its rules") }
        pause(1)
        return try find("the mode", app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mode' AND label CONTAINS 'Manual'")))
            + find("the timeout", labelled("label == 'Timeout (seconds)'"))
            + find("the rules", labelled("label IN {'git status', 'docker ps', 'npm test'}"))
            + asText(["Command pattern"], each: 3)
            + find("the rules' header", labelled("label BEGINSWITH[c] 'Always allowed'"))
    }
    /// Swipes a rule, for its Delete.
    private func swipe(_ rule: String) throws -> XCUIElement {
        let row = app.staticTexts[rule].firstMatch
        try bringClear(row, "the rule \(rule)")
        row.swipeLeft(); pause(1)
        let delete = app.buttons["Delete"].firstMatch
        guard delete.exists else { throw notTested("no Delete on the swiped rule \(rule)") }
        return delete
    }

    func testTheApprovalsPage() throws {
        try inBothLooks { try audit("approvals", changed: openApprovals()) }
    }

    func testARulesRemoveAction() throws {
        try inBothLooks {
            let rows = try openApprovals()
            let delete = try swipe("git status")
            let button = try find("the rule's Delete", app.buttons.matching(NSPredicate(format: "label == 'Delete'")))
            try audit("approvals-delete", changed: rows.filter(\.exists) + button)
            // Closed meanwhile, it may not have been there for all of the audit.
            guard delete.exists else { throw notTested("the swiped rule closed during the audit") }
        }
    }

    func testARowWaitingForItsSave() throws {
        try inBothLooks {
            // Saves go one after another and the mock holds each for 9 seconds: with two ahead of it, the mode's row stays
            // dim for longer than an audit takes.
            _ = try openApprovals(bots: ["default": ["seconds": 9, "routes": ["save"]]])
            for rule in ["git status", "docker ps"] { try swipe(rule).tap(); pause(0.7) }
            let mode = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mode'"))
            try bringClear(mode.firstMatch, "the mode")
            mode.firstMatch.tap(); pause(0.7)
            let off = app.buttons["Off"].firstMatch
            guard off.exists else { throw notTested("the mode's menu didn't open") }
            off.tap(); pause(0.7)
            let rows = try find("the mode, its save on its way", mode) + find("the rules", labelled("label IN {'git status', 'docker ps', 'npm test'}"))
                + asText(["Command pattern"], each: 3)
            guard !mode.firstMatch.isEnabled else { throw notTested("the mode's row isn't waiting for its save") }
            try audit("approvals-waiting", changed: rows)
            guard mode.firstMatch.exists, !mode.firstMatch.isEnabled else { throw notTested("the mode's save was answered before the audit ended") }
            // Every save answered before the app is closed: the mock names an error for one whose app has gone.
            let end = Date().addingTimeInterval(40)
            while !(mode.firstMatch.exists && mode.firstMatch.isEnabled), Date() < end { pause(1) }
            guard mode.firstMatch.exists, mode.firstMatch.isEnabled else { throw notTested("the saves weren't answered in 40 s") }
            pause(1)
            print("PAGEAUDIT \(look) every save answered")
        }
    }

    func testABotWhoseConfigCantBeRead() throws {
        try inBothLooks {
            // The page with its mode and rules first, then the bot whose config fails.
            _ = try openApprovals(bots: ["work": ["status": 500, "routes": ["config"]]])
            try XCTUnwrap(app.appTab("bots", title: "Bots"), "no Bots tab").tap()
            let work = any("bots.card.work")
            guard work.waitForExistence(timeout: 20) else { throw notTested("no work card on the Bots page") }
            pause(1.5)
            work.press(forDuration: 1.2); pause(1)
            let makeActive = app.buttons["Make active"].firstMatch
            guard makeActive.exists else { throw notTested("no Make active in the work bot's menu") }
            makeActive.tap(); pause(1.5)
            try XCTUnwrap(app.appTab("approvals", title: "Approvals"), "no Approvals tab").tap(); pause(3)
            // It may stand under the other bot's rules, the last thing on the page.
            let error = labelled("label CONTAINS 'failed on purpose'")
            try bringClear(error.firstMatch, "the error")
            let rows = try find("the error", error)
            print("PAGEAUDIT \(look) the other bot's rules are \(app.staticTexts["git status"].firstMatch.exists ? "SHOWN" : "gone")")
            try audit("approvals-unreadable", changed: rows)
        }
    }
}
