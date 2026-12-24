import XCTest

/// #900: a settings page left open while another gateway is picked went on showing the first one's values, and saved to the
/// second. Over two mock gateways, each its own process (HERMES_E2E_URL and HERMES_E2E_URL2), with the second added through
/// the form as a person adds it. Each has keys and settings of its own, made up here, and what was saved is read back from
/// both. The Companion's update is here as well (#901), since its restart has to reach the gateway on the page: those tests
/// need an older Companion on the mocks. A check whose starting point isn't there is skipped with "NOT TESTED".
@MainActor
final class GatewaySwitchUITests: XCTestCase {
    private static let first = "Workshop", second = "Cabin"
    /// One key only the first gateway has, one only the second has, and one both list and neither has set.
    private static let firstKey = "WORKSHOP_TEST_KEY", secondKey = "CABIN_TEST_KEY", emptyKey = "MADE_UP_TEST_KEY"
    /// A setting in words and one in a number, side by side on the Config page. A switch of gateways is told by the words; a
    /// switch of bots by both, since a number's field kept its old text while the page stayed (#891).
    private static let text = "model", number = "model_context_length"
    private var app: XCUIApplication!
    private var one = "", two = ""

    private final class Answer: @unchecked Sendable { var json: Any? }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// Waits for `done`, and says whether it came.
    private func wait(_ seconds: Double, for done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; pause(0.5) }
        return true
    }

    // MARK: The mocks

    @discardableResult private func ask(_ base: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) -> Any? {
        guard let url = URL(string: base + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.json
    }
    /// Sets a key on a mock; an empty value lists the key as not set.
    private func setKey(_ base: String, _ key: String, _ value: String) -> Bool {
        ask(base, "PUT", "/api/env", ["key": key, "value": value]) != nil
    }
    /// Whether a mock has a value for this key; nil when it didn't say.
    private func hasKey(_ base: String, _ key: String) -> Bool? {
        ((ask(base, "GET", "/api/env") as? [String: Any])?[key] as? [String: Any])?["is_set"] as? Bool
    }
    private func setConfig(_ base: String, _ config: [String: Any]) -> Bool {
        ask(base, "POST", "/api/_mock/bot-faults", ["config": config]) != nil
    }
    /// How often the app has asked a mock for its chats or its config since that mock took its config.
    private func heard(_ base: String) -> Int {
        let seen = (ask(base, "GET", "/api/_mock/bot-faults") as? [String: Any])?["seen"] as? [String: [String: [String: Any]]]
        return (seen ?? [:]).values.flatMap(\.values).compactMap { ($0["asked"] as? NSNumber)?.intValue }.reduce(0, +)
    }
    /// Drops a mock's open connections, and says how many there were.
    private func dropSockets(_ base: String) -> Int {
        ((ask(base, "GET", "/mock/drop-sockets") as? [String: Any])?["dropped"] as? NSNumber)?.intValue ?? 0
    }

    // MARK: The app

    /// The app on the first mock, at Settings, with the made-up keys and settings in place on both mocks.
    private func launch(_ more: [String] = [], tabs: String = "chats,bots,settings", look: String = "light") throws {
        let e = ProcessInfo.processInfo.environment
        guard let a = e["HERMES_E2E_URL"], let b = e["HERMES_E2E_URL2"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !a.isEmpty, !b.isEmpty, a != b, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs two mocks (HERMES_E2E_URL / URL2 / TOKEN / BUNDLE)")
        }
        (one, two) = (a, b)
        // The mock's two keys of its own get made-up values too, so that no key on the page looks like a real one.
        let keys = [(one, Self.firstKey), (two, Self.secondKey), (one, "ANTHROPIC_API_KEY"), (two, "ANTHROPIC_API_KEY"),
                    (one, "TAVILY_API_KEY"), (two, "TAVILY_API_KEY")].allSatisfy { setKey($0.0, $0.1, "made-up") }
            && setKey(one, Self.emptyKey, "") && setKey(two, Self.emptyKey, "")
        let settings = setConfig(one, ["default": [Self.text: "workshop-model", Self.number: 4242], "work": [Self.text: "workshop-work-model", Self.number: 6363]])
            && setConfig(two, ["default": [Self.text: "cabin-model", Self.number: 5151]])
        guard keys, settings else { throw XCTSkip("NOT TESTED: a mock didn't take its keys or its settings") }
        guard hasKey(one, Self.secondKey) == nil, hasKey(two, Self.firstKey) == nil else { throw XCTSkip("NOT TESTED: the two mocks aren't apart") }
        addTeardownBlock { @MainActor in for base in [a, b] { self.ask(base, "POST", "/api/_mock/bot-faults", [:]) } }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", one, token, Self.first, "-vory-demo-bot", "default", "-companionPromptShown", "YES",
                               "-launchTab", "settings", "-tabLayout", tabs, "-tabLayout.homeFirstApplied", "YES",
                               "-colorSchemePreference", look] + more
        app.launch()
        guard app.waitForSettingsRoot(timeout: 30) else { throw XCTSkip("NOT TESTED: no Gateways row in Settings") }
    }

    private func tapTab(_ id: String, title: String) throws {
        try XCTUnwrap(app.appTab(id, title: title, timeout: 10), "no \(title) tab").tap()
    }

    /// Adds the second gateway through the form, which makes it the one in use, then picks the first again: both have been
    /// used once and have the same bot, as two gateways of a person's own have.
    private func addTheSecond() throws {
        let token = ProcessInfo.processInfo.environment["HERMES_E2E_TOKEN"] ?? ""
        try open("settings.row.gateways")
        let add = any("settings.addGateway")
        guard add.waitForExistence(timeout: 10), bringClear(add, "Add Gateway") else { throw XCTSkip("NOT TESTED: no Add Gateway to tap") }
        add.tap()
        let name = app.textFields["gateway.name"].firstMatch
        guard name.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: the gateway form didn't open") }
        name.tap(); name.typeText(Self.second)
        let address = app.textFields["gateway.url"].firstMatch
        address.tap(); address.typeText(two)
        let secret = app.secureTextFields["gateway.sessionToken"].firstMatch
        guard uncovered(secret) else { throw XCTSkip("NOT TESTED: the form's token field can't be reached") }
        secret.tap(); secret.typeText(token)
        let test = app.buttons["gateway.test"].firstMatch
        guard uncovered(test) else { throw XCTSkip("NOT TESTED: the form's Test Connection can't be reached") }
        test.tap()
        let save = app.buttons["gateway.save"].firstMatch
        guard wait(40, for: { save.exists && save.isEnabled }) else { throw XCTSkip("NOT TESTED: the second gateway's test didn't pass") }
        save.tap()
        // Saving makes the new gateway the one in use, with the Gateways page under the form.
        guard wait(20, for: { !name.exists }) else { throw XCTSkip("NOT TESTED: the gateway form didn't close") }
        pause(3)
        XCTAssertTrue(any("settings.addGateway").exists, "the Gateways page went away while its gateway changed")
        try pick(Self.first)
        try tapTab("settings", title: "Settings"); pause(1)
        try back()
    }

    /// Scrolls the form until `element` is clear of the keyboard.
    private func uncovered(_ element: XCUIElement) -> Bool {
        for _ in 0..<8 {
            let keyboard = app.keyboards.firstMatch, floor = keyboard.exists ? keyboard.frame.minY : app.windows.firstMatch.frame.maxY
            if element.exists, element.isHittable, element.frame.maxY < floor { return true }
            app.swipeUp(velocity: .slow); pause(0.6)
        }
        return false
    }

    /// Opens the Chats menu, whose "Switch gateway" names every gateway but the one in use.
    private func openTheMenu() throws {
        let chip = any("chats.profile")
        guard chip.waitForExistence(timeout: 15), wait(10, for: { chip.isHittable }) else { throw XCTSkip("NOT TESTED: no Chats menu") }
        chip.tap(); pause(1)
    }
    /// Closes it with a tap well away from it.
    private func closeTheMenu() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8)).tap(); pause(1) }
    /// What the open menu says of the connection: each row with one of its words.
    private func connectionInTheMenu() -> [String] {
        let words = NSPredicate(format: "label IN {'Connected', 'Offline', 'Reconnect', 'Connection failed', 'Sign in required'} OR label BEGINSWITH 'Connecting' OR label BEGINSWITH 'Reconnecting' OR label BEGINSWITH 'The gateway is'")
        return Array(Set(app.descendants(matching: .any).matching(words).allElementsBoundByIndex.filter(\.exists).map(\.label))).sorted()
    }
    /// Picks a gateway in the Chats menu. That it is the one in use then shows twice: its mock hears the app again, where it
    /// had gone quiet, and the menu offers the other one. What the menu says of the connection is printed, and read in a menu
    /// opened anew when it isn't "Connected": an open one may keep the word it opened with.
    private func pick(_ name: String) throws {
        let other = name == Self.first ? Self.second : Self.first, base = name == Self.first ? one : two
        try tapTab("chats", title: "Chats"); pause(1)
        try openTheMenu()
        let choice = app.buttons[name].firstMatch
        guard choice.waitForExistence(timeout: 5), choice.isHittable else { throw XCTSkip("NOT TESTED: \(name) isn't in the Chats menu") }
        let before = heard(base), start = Date()
        choice.tap()
        let hears = wait(20) { self.heard(base) > before }, after = Date().timeIntervalSince(start)
        pause(3)
        try openTheMenu()
        let changed = app.buttons[other].firstMatch.waitForExistence(timeout: 5)
        var says = connectionInTheMenu()
        print("GATEWAY picked \(name): its mock \(hears ? "hears" : "doesn't hear") the app after \(String(format: "%.1f", after)) s, the menu offers \(other) \(changed) and says \(says)")
        closeTheMenu()
        if says != ["Connected"] {
            try openTheMenu()
            says = connectionInTheMenu()
            print("GATEWAY the menu opened again says \(says), \(String(format: "%.1f", Date().timeIntervalSince(start))) s after the pick")
            closeTheMenu()
        }
        guard changed, hears else { throw XCTSkip("NOT TESTED: \(name) didn't become the gateway in use") }
    }

    private func back() throws {
        guard let back = app.appBack(ids: ["page.back", "BackButton"], timeout: 10) else { throw XCTSkip("NOT TESTED: no Back on the page") }
        back.tap(); pause(1.5)
    }
    /// Opens a page from Settings, by way of More where its row is there. A row further down is there only once the list has been
    /// scrolled to it, and the list stands where the last page left it, so the row can be further up as well.
    private func open(_ id: String) throws {
        if id == "settings.row.gateways" {
            guard let gw = app.gatewaysRow(timeout: 10), bringClear(gw, id, orFurtherUp: true) else { throw XCTSkip("NOT TESTED: \(id) can't be tapped") }
            gw.tap(); pause(2)
            return
        }
        guard app.goToPage(with: id) else { throw XCTSkip("NOT TESTED: no More page with \(id)") }
        let row = any(id)
        _ = row.waitForExistence(timeout: 5)
        guard bringClear(row, id, orFurtherUp: true) else { throw XCTSkip("NOT TESTED: \(id) can't be tapped") }
        row.tap(); pause(2)
    }
    /// Scrolls `row` clear of the tab bar: to the page's end, and then back up where `orFurtherUp` says so. That's for Settings
    /// itself alone. Every other page here is opened anew or stands above the row, and a pull from its top would load it again.
    /// Back up goes by short drags that come to rest before the finger lifts, so the list never runs on past the row.
    private func bringClear(_ row: XCUIElement, _ name: String, orFurtherUp: Bool = false) -> Bool {
        let limit = app.windows.firstMatch.frame.maxY - 150
        func isClear() -> Bool { row.exists && row.isHittable && row.frame.maxY < limit }
        var down = 0, up = 0
        while !isClear(), down < 12 { app.swipeUp(velocity: .slow); pause(0.8); down += 1 }
        while orFurtherUp, !isClear(), up < 30 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 140)), withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.4); up += 1
        }
        let clear = isClear()
        print("GATEWAY \(name) \(clear ? "is clear" : "ISN'T clear"), ends at \(row.exists ? row.frame.maxY : -1), the limit \(limit), scrolled \(down) down and \(up) up")
        return clear
    }

    // MARK: API Keys

    private func keyRow(_ key: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", key)).firstMatch }
    /// The gateways whose own key the page lists, read from where it stands to its end.
    private func gatewaysOnTheKeysPage() -> [String] {
        var seen: Set<String> = []
        for _ in 0..<6 {
            if keyRow(Self.firstKey).exists { seen.insert(Self.first) }
            if keyRow(Self.secondKey).exists { seen.insert(Self.second) }
            if !seen.isEmpty { break }
            app.swipeUp(velocity: .slow); pause(0.8)
        }
        return seen.sorted()
    }
    /// API Keys open on the first gateway, then the second picked in Chats, and Settings again. `look` is done on the page
    /// before the switch.
    private func keysPageAcrossASwitch(look: () throws -> Void = {}) throws -> [String] {
        try launch()
        try addTheSecond()
        try open("settings.row.env")
        let before = gatewaysOnTheKeysPage()
        guard before == [Self.first] else { throw XCTSkip("NOT TESTED: API Keys started with the keys of \(before)") }
        try look()
        try pick(Self.second)
        try tapTab("settings", title: "Settings"); pause(4)
        let after = gatewaysOnTheKeysPage()
        print("GATEWAY API Keys, opened on \(Self.first), shows the keys of \(after) with \(Self.second) in use")
        return after
    }
    /// Types in the open alert's field, and gives how many characters it then holds.
    private func typed(_ text: String, into field: XCUIElement) -> Int {
        field.typeText(text); pause(0.5)
        return (field.value as? String)?.count ?? 0
    }
    /// Taps the open alert's Save once it has stood still for 2 s. Typing from a test puts the keyboard away for about a second,
    /// the alert moves as it comes back, and a press at that moment is lost.
    private func tapSave() throws {
        let save = app.alerts.buttons["Save"].firstMatch
        var place = CGRect.null, since = Date()
        guard wait(15, for: {
            if save.frame != place { place = save.frame; since = Date() }
            return Date().timeIntervalSince(since) >= 2
        }) else { throw XCTSkip("NOT TESTED: the key's alert didn't come to rest") }
        save.tap()
        guard wait(5, for: { !save.exists }) else { throw XCTSkip("NOT TESTED: the tap on Save didn't close the key's alert") }
    }

    func testTheKeysPageShowsTheGatewayInUse() throws {
        let shown = try keysPageAcrossASwitch()
        XCTAssertEqual(shown, [Self.second], "API Keys doesn't show the keys of the gateway in use")
    }

    /// The page's + is in the top bar and not on the page: it has to come back with a page that was made anew behind Chats, and
    /// its tap has to reach that page.
    func testTheKeysPageKeepsItsAddButton() throws {
        let shown = try keysPageAcrossASwitch {
            guard self.oneAddKeyInTheBar() else { throw XCTSkip("NOT TESTED: API Keys has \(self.addKeysInTheBar.count) + in the top bar and \(self.addKeys.count) in all before the switch, not one") }
        }
        guard shown == [Self.second] else { throw XCTSkip("NOT TESTED: API Keys shows the keys of \(shown), so it wasn't made anew") }
        let there = oneAddKeyInTheBar(), count = addKeysInTheBar.count, all = addKeys.count
        print("GATEWAY API Keys has \(count) + in the top bar and \(all) in all with \(Self.second) in use")
        XCTAssertTrue(there, "API Keys doesn't have exactly one +, in the top bar, after a gateway switch: \(count) there, \(all) in all")
        guard there else { return }
        addKeysInTheBar.firstMatch.tap()
        XCTAssertTrue(app.alerts["Add variable"].waitForExistence(timeout: 5), "the + on API Keys doesn't open its form after a gateway switch")
    }
    private var addKeys: XCUIElementQuery { app.buttons.matching(identifier: "env.add") }
    private var addKeysInTheBar: XCUIElementQuery {
        any("morph.bar").exists ? any("morph.bar").buttons.matching(identifier: "env.add") : app.navigationBars.buttons.matching(identifier: "env.add")
    }
    /// One + for the page in the whole app, and that one in the top bar.
    private func oneAddKeyInTheBar() -> Bool {
        wait(10) { self.addKeysInTheBar.count == 1 && self.addKeys.count == 1 && self.addKeysInTheBar.firstMatch.isHittable }
    }

    func testAKeyGoesToTheGatewayOnThePage() throws {
        let shown = try keysPageAcrossASwitch()
        guard shown.count == 1 else { throw XCTSkip("NOT TESTED: API Keys shows the keys of \(shown)") }
        let row = keyRow(Self.emptyKey)
        guard bringClear(row, "the key that isn't set") else { throw XCTSkip("NOT TESTED: the key that isn't set can't be tapped") }
        row.tap()
        let field = app.alerts.secureTextFields.firstMatch
        guard field.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: the key's alert didn't open") }
        guard typed("made-up", into: field) == 7 else { throw XCTSkip("NOT TESTED: the key didn't go in") }
        try tapSave()
        guard wait(15, for: { self.hasKey(self.one, Self.emptyKey) == true || self.hasKey(self.two, Self.emptyKey) == true }) else {
            return XCTFail("the key reached neither gateway")
        }
        pause(2)
        let got = [(one, Self.first), (two, Self.second)].filter { hasKey($0.0, Self.emptyKey) == true }.map(\.1)
        print("GATEWAY the page showed \(shown), the key was saved on \(got)")
        XCTAssertEqual(got, shown, "the key went to a gateway the page wasn't showing")
        XCTAssertEqual(got, [Self.second], "the key didn't go to the gateway in use, and to it alone")
    }

    /// The connection lost twice and back each time, with half a key typed: the second loss finds a connection to drop only
    /// because the app had made one again.
    func testAReconnectKeepsAHalfTypedKey() throws {
        try launch()
        try open("settings.row.env")
        let row = keyRow(Self.emptyKey)
        guard bringClear(row, "the key that isn't set") else { throw XCTSkip("NOT TESTED: the key that isn't set can't be tapped") }
        row.tap()
        let field = app.alerts.secureTextFields.firstMatch
        guard field.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: the key's alert didn't open") }
        guard typed("made", into: field) == 4 else { throw XCTSkip("NOT TESTED: the half key didn't go in") }
        let lost = dropSockets(one)
        guard lost > 0 else { throw XCTSkip("NOT TESTED: the mock had no connection to drop") }
        var again = 0
        guard wait(40, for: { again = self.dropSockets(self.one); return again > 0 }) else { throw XCTSkip("NOT TESTED: the app didn't connect again") }
        pause(8)
        let kept = field.exists ? (field.value as? String)?.count ?? 0 : -1
        print("GATEWAY dropped \(lost) connection(s), then \(again) more once the app was back: the alert's field holds \(kept) character(s)")
        XCTAssertEqual(kept, 4, "the half-typed key isn't there after a reconnect")
        guard kept == 4 else { return }
        // The same alert still takes the rest and saves it.
        XCTAssertEqual(typed("-up", into: field), 7, "the key can't be typed on after a reconnect")
        try tapSave()
        XCTAssertTrue(wait(20, for: { self.hasKey(self.one, Self.emptyKey) == true }), "the key typed across a reconnect wasn't saved")
    }

    // MARK: Config

    private func configField(_ key: String) -> XCUIElement { app.textFields.matching(NSPredicate(format: "label == %@", key)).firstMatch }
    /// The model's name on the Config page, once its field is there. The number beside it is printed.
    private func shownModel() -> String {
        let field = configField(Self.text), number = configField(Self.number)
        guard field.waitForExistence(timeout: 15) else { return "no field" }
        let shown = field.value as? String ?? ""
        print("GATEWAY Config shows \(shown), and the number \(number.exists ? number.value as? String ?? "" : "isn't on screen")")
        return shown
    }

    func testTheConfigPageShowsTheGatewayInUse() throws {
        try launch()
        try addTheSecond()
        try open("settings.row.config")
        let before = shownModel()
        guard before == "workshop-model" else { throw XCTSkip("NOT TESTED: Config started with '\(before)', not the first gateway's model") }
        try pick(Self.second)
        try tapTab("settings", title: "Settings"); pause(4)
        let after = shownModel()
        print("GATEWAY Config, opened on \(Self.first) with \(before), shows \(after) with \(Self.second) in use")
        XCTAssertEqual(after, "cabin-model", "Config doesn't show the model of the gateway in use")
    }

    func testAnotherBotsConfigStillShows() throws {
        try launch()
        try open("settings.row.config")
        let before = shownModel()
        guard before == "workshop-model" else { throw XCTSkip("NOT TESTED: Config started with '\(before)', not the first bot's model") }
        let number = configField(Self.number)
        guard number.exists, number.value as? String == "4242" else { throw XCTSkip("NOT TESTED: Config didn't start with the first bot's number") }
        try tapTab("bots", title: "Bots")
        let work = any("bots.card.work")
        guard work.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no work card on the Bots page") }
        pause(1.5)
        work.press(forDuration: 1.2); pause(1)
        let makeActive = app.buttons["Make active"].firstMatch
        guard makeActive.exists else { throw XCTSkip("NOT TESTED: no Make active in the work bot's menu") }
        makeActive.tap(); pause(1.5)
        try tapTab("settings", title: "Settings"); pause(4)
        let after = shownModel()
        print("GATEWAY Config shows \(after) with the work bot in use on the same gateway")
        XCTAssertEqual(after, "workshop-work-model", "Config doesn't show the model of the bot in use")
        guard number.exists else { throw XCTSkip("NOT TESTED: the number's field isn't on screen after the switch") }
        XCTAssertEqual(number.value as? String, "6363", "Config doesn't show the number of the bot in use")
    }

    // MARK: Scheduled Tasks

    func testATasksPageLeavesWithItsGateway() throws {
        try launch()
        let task = try openTheFirstsTask()
        guard app.appTab("chats", title: "Chats", timeout: 2)?.isHittable == true else { throw XCTSkip("NOT TESTED: no tab bar on a task's page, so no switch from it") }
        try pick(Self.second)
        try tapTab("settings", title: "Settings"); pause(4)
        theTaskLeft(task)
    }

    /// The same with the second gateway picked from outside, the task's page in front all along.
    func testATasksPageLeavesOnASwitchFromOutside() throws {
        try launch(["-vory-demo-switch-on-return", Self.second])
        let task = try openTheFirstsTask()
        try switchFromOutside()
        theTaskLeft(task)
    }

    /// A task on each mock, and the first gateway's open.
    private func openTheFirstsTask() throws -> XCUIElement {
        let made = [(one, "Workshop chores"), (two, "Cabin chores")].allSatisfy {
            ask($0.0, "POST", "/api/cron/jobs", ["name": $0.1, "schedule": "0 6 * * *", "prompt": "Sweep the floor."]) != nil
        }
        guard made else { throw XCTSkip("NOT TESTED: a mock didn't take its task") }
        try addTheSecond()
        try open("settings.row.cron")
        let task = keyRow("Workshop chores")
        guard bringClear(task, "the first gateway's task") else { throw XCTSkip("NOT TESTED: the first gateway's task can't be tapped") }
        task.tap()
        let name = app.textFields.matching(NSPredicate(format: "value == 'Workshop chores'")).firstMatch
        guard name.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: the first gateway's task didn't open") }
        return name
    }
    private func theTaskLeft(_ name: XCUIElement) {
        let still = name.exists
        var list = false
        for _ in 0..<4 where !still && !list { list = keyRow("Cabin chores").exists; if !list { app.swipeUp(velocity: .slow); pause(0.8) } }
        print("GATEWAY with \(Self.second) in use the first gateway's task is \(still ? "still open" : "gone"), the second's list \(list ? "shows" : "doesn't show")")
        XCTAssertFalse(still, "the first gateway's task is still open")
        XCTAssertTrue(list, "the second gateway's tasks don't show")
    }

    /// Picks the second gateway with no tap in the app: it goes to the background, and coming back makes that gateway the one in
    /// use (`-vory-demo-switch-on-return`). A connection of the app's at the second mock, where there was none, shows it did.
    private func switchFromOutside() throws {
        guard wait(20, for: { self.dropSockets(self.two) == 0 }) else { throw XCTSkip("NOT TESTED: the app was still connected to \(Self.second)") }
        XCUIDevice.shared.press(.home); pause(3)
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 15), wait(30, for: { self.dropSockets(self.two) > 0 }) else {
            throw XCTSkip("NOT TESTED: \(Self.second) didn't become the gateway in use")
        }
        print("GATEWAY \(Self.second) is in use, picked from outside")
        pause(5)
    }

    /// Scheduled Tasks open under Settings and as a tab of its own. The tab's + opens one form, and with that one closed there is
    /// no other: not on the tab, and not on the page under Settings. The first form has a name typed in, so that it isn't taken
    /// for another one if it is still open.
    func testOnlyTheTasksTabAnswersItsAddButton() throws {
        try launch(tabs: "chats,cron,settings")
        try open("settings.row.cron")
        let add = any("cron.add"), form = app.navigationBars["New Task"].firstMatch, name = app.textFields["cron.new.name"].firstMatch
        guard app.appBack(ids: ["page.back", "BackButton"], timeout: 2) != nil, wait(15, for: { add.exists && add.isHittable }) else { throw XCTSkip("NOT TESTED: Scheduled Tasks isn't open under Settings with its +") }
        guard let cronTab = app.appTab("cron", title: "Tasks", timeout: 5) else { throw XCTSkip("NOT TESTED: no Scheduled Tasks tab") }
        cronTab.tap(); pause(2)
        guard app.appBack(ids: ["page.back", "BackButton"], timeout: 0.5) == nil, wait(15, for: { add.exists && add.isHittable }) else { throw XCTSkip("NOT TESTED: the Scheduled Tasks tab has no + to tap") }
        add.tap()
        guard form.waitForExistence(timeout: 5) else { return XCTFail("the tab's + doesn't open the form for a new task") }
        pause(1)
        guard name.exists, name.isHittable else { throw XCTSkip("NOT TESTED: the form has no name to type in") }
        name.tap(); name.typeText("made up"); pause(0.5)
        let cancel = form.buttons["Cancel"].firstMatch
        guard (name.value as? String) == "made up", cancel.exists, cancel.isHittable else { throw XCTSkip("NOT TESTED: the form didn't take the name, or has no Cancel to tap") }
        cancel.tap()
        // A form that had to wait for this one comes up after it.
        pause(4)
        let onTheTab = form.exists
        if onTheTab, (name.value as? String) == "made up" { throw XCTSkip("NOT TESTED: the tap on Cancel didn't close the form") }
        var underSettings = false
        if !onTheTab {
            try tapTab("settings", title: "Settings"); pause(4)
            underSettings = form.exists
            guard underSettings || app.appBack(ids: ["page.back", "BackButton"], timeout: 1) != nil else { throw XCTSkip("NOT TESTED: Scheduled Tasks isn't open under Settings any more") }
        }
        print("GATEWAY with the tab's form closed, another is up on the tab \(onTheTab), under Settings \(underSettings)")
        XCTAssertFalse(onTheTab || underSettings, "the tab's + put up a second form for a new task")
    }

    // MARK: Files

    private static let folder = "/home/hermes/shared", upload = "made-up-note.txt"
    /// What a mock holds at `path`; nil when it holds no such file or didn't say.
    private func held(_ base: String, _ path: String) -> String? {
        ((ask(base, "GET", "/api/_mock/files") as? [String: Any])?["files"] as? [String: String])?[path]
    }

    /// Both gateways have the same folder with a file of the same name, and the second can't list its own. So a page left open
    /// on the first one's folder is the case in which a file of the second would be written over.
    func testAnUploadGoesToTheGatewayOnThePage() throws {
        let file = Self.folder + "/" + Self.upload
        try launch(["-vory-demo-upload", Self.upload], tabs: "chats,files,settings")
        // An empty list gives the mocks their own files back, for the tests after this one.
        addTeardownBlock { @MainActor [one, two] in for base in [one, two] { self.ask(base, "POST", "/api/_mock/files", [:]) } }
        let ready = ask(one, "POST", "/api/_mock/files", ["files": [file: "the first one's", Self.folder + "/workshop-only.md": "made up"]]) != nil
            && ask(two, "POST", "/api/_mock/files", ["files": [file: "the second one's", "/home/hermes/cabin-only.md": "made up"], "unlistable": [Self.folder]]) != nil
        guard ready, held(one, file) == "the first one's", held(two, file) == "the second one's" else { throw XCTSkip("NOT TESTED: a mock didn't take its files") }
        try addTheSecond()
        try tapTab("files", title: "Files")
        let shared = app.buttons["shared"].firstMatch
        guard shared.waitForExistence(timeout: 15), bringClear(shared, "shared") else { throw XCTSkip("NOT TESTED: Files doesn't list the shared folder") }
        shared.tap()
        let firsts = keyRow("workshop-only.md"), seconds = keyRow("cabin-only.md")
        guard firsts.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: the first gateway's folder didn't open") }
        try pick(Self.second)
        try tapTab("files", title: "Files"); pause(4)
        let shows = (first: firsts.exists, second: seconds.exists)
        let button = any("files.upload")
        guard button.waitForExistence(timeout: 5), button.isHittable else { throw XCTSkip("NOT TESTED: no Upload to tap") }
        button.tap()
        let sent = "made up for a test", home = "/home/hermes/" + Self.upload
        guard wait(15, for: { [self.held(self.one, file), self.held(self.two, file), self.held(self.one, home), self.held(self.two, home)].contains(sent) }) else {
            throw XCTSkip("NOT TESTED: no mock got the upload")
        }
        print("GATEWAY Files, with \(Self.second) in use, shows the first one's folder \(shows.first), the second one's \(shows.second); in the shared folder "
            + "the first holds '\(held(one, file) ?? "")', the second '\(held(two, file) ?? "")'; in its home the second holds '\(held(two, home) ?? "")'")
        XCTAssertEqual(held(two, file), "the second one's", "the upload wrote over a file of a gateway the page wasn't showing")
        XCTAssertEqual(held(one, file), "the first one's", "the upload went to the gateway left behind")
        XCTAssertTrue(shows.second && !shows.first, "Files doesn't show the gateway in use")
        XCTAssertEqual(held(two, home), sent, "the upload didn't go to the folder on the page")
    }

    // MARK: Bots

    private func bots(_ base: String) -> [String] {
        (((ask(base, "GET", "/api/profiles") as? [String: Any])?["profiles"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    }

    /// The question before a bot is deleted names a bot of the first gateway. The second has one of that name too.
    func testAQuestionToDeleteABotLeavesWithItsGateway() throws {
        try launch(["-vory-demo-switch-on-return", Self.second])
        guard bots(one).contains("work"), bots(two).contains("work") else { throw XCTSkip("NOT TESTED: the mocks don't both have the work bot") }
        try addTheSecond()
        try tapTab("bots", title: "Bots"); pause(2)
        let card = any("bots.card.work")
        guard card.waitForExistence(timeout: 15), bringClear(card, "the work bot") else { throw XCTSkip("NOT TESTED: the work bot can't be reached") }
        // Its menu, whose Delete bot… asks first.
        card.press(forDuration: 1.2); pause(1.5)
        let delete = app.buttons["Delete bot…"].firstMatch
        guard delete.waitForExistence(timeout: 5), delete.isHittable else { throw XCTSkip("NOT TESTED: no Delete bot… in the bot's menu") }
        delete.tap()
        let yes = app.buttons.matching(NSPredicate(format: "label == 'Delete bot'")).firstMatch
        guard yes.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: Delete bot… didn't ask") }
        let about = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Delete ' AND label CONTAINS[c] 'work'")).firstMatch
        guard about.exists else { throw XCTSkip("NOT TESTED: the question isn't about the work bot") }
        try switchFromOutside()
        let still = yes.exists
        if still { yes.tap(); pause(5) }
        let left = [(one, Self.first), (two, Self.second)].filter { bots($0.0).contains("work") }.map(\.1)
        print("GATEWAY after the switch the question \(still ? "is still there, and was answered with Delete bot" : "is gone"); the work bot is on \(left)")
        XCTAssertEqual(left, [Self.first, Self.second], "a bot was deleted on a gateway the question wasn't about")
        XCTAssertFalse(still, "the question about the first gateway's bot is still there")
    }

    // MARK: Chats

    /// A chat both mocks have, under one id: what one gateway's list asks about can be done on the other.
    private static let chat = (title: "Rewrite the nightly export job", id: "20260921_093355_d4e5f6")

    /// Whether a mock still has the chat; nil when it didn't say.
    private func hasTheChat(_ base: String) -> Bool? {
        ((ask(base, "GET", "/api/sessions?limit=100") as? [String: Any])?["sessions"] as? [[String: Any]])?.contains { $0["id"] as? String == Self.chat.id }
    }
    /// The menu of the chat's row on Chats, and one of its items tapped.
    private func inTheChatsMenu(_ item: String) throws {
        try tapTab("chats", title: "Chats"); pause(2)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", Self.chat.title)).firstMatch
        guard row.waitForExistence(timeout: 20), bringClear(row, "the chat") else { throw XCTSkip("NOT TESTED: the chat's row can't be reached") }
        row.press(forDuration: 1.2); pause(1.5)
        let button = app.buttons.matching(NSPredicate(format: "label == %@", item)).firstMatch
        guard button.waitForExistence(timeout: 5), button.isHittable else { throw XCTSkip("NOT TESTED: no \(item) in the row's menu") }
        button.tap(); pause(1.5)
    }

    /// The question before a chat is deleted is about one of the first gateway's. The second has a chat with that id too (#1006).
    func testAQuestionToDeleteAChatLeavesWithItsGateway() throws {
        try launch(["-vory-demo-switch-on-return", Self.second])
        guard hasTheChat(one) == true, hasTheChat(two) == true else { throw XCTSkip("NOT TESTED: the mocks don't both have the chat") }
        try addTheSecond()
        try inTheChatsMenu("Delete")
        let question = app.alerts["Delete chat?"].firstMatch
        guard question.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: Delete didn't ask") }
        try switchFromOutside()
        let still = question.exists
        if still { question.buttons["Delete"].firstMatch.tap(); pause(5) }
        guard let first = hasTheChat(one), let second = hasTheChat(two) else { throw XCTSkip("NOT TESTED: a mock didn't list its chats") }
        print("GATEWAY after the switch the chat's question \(still ? "is still there, and was answered with Delete" : "is gone"); the chat is on \(Self.first) \(first), on \(Self.second) \(second)")
        continueAfterFailure = true
        XCTAssertTrue(first && second, "a chat was deleted on a gateway the question wasn't about")
        XCTAssertFalse(still, "the question about the first gateway's chat is still there")
    }

    /// Chats chosen on the first gateway aren't chosen on the second, where Select's actions would take the chats of their ids.
    func testTheChosenChatsLeaveWithTheirGateway() throws {
        try launch(["-vory-demo-switch-on-return", Self.second])
        try addTheSecond()
        try inTheChatsMenu("Select")
        let done = app.buttons["chats.select.done"].firstMatch
        let count = app.descendants(matching: .any).matching(NSPredicate(format: "label == '1 Selected' OR identifier == '1 Selected'")).firstMatch
        guard done.waitForExistence(timeout: 5), count.exists else { throw XCTSkip("NOT TESTED: the chat wasn't chosen and counted") }
        try switchFromOutside()
        let selecting = done.exists, counted = count.exists
        print("GATEWAY after the switch Select is \(selecting ? "still on" : "off"), the first gateway's chat \(counted ? "still counted" : "not counted")")
        XCTAssertFalse(selecting || counted, "what was chosen on the first gateway is still chosen on the second")
    }

    /// Chats chosen from one bot's list aren't chosen on another's, where they can't be seen. The other bot is picked by a tap on
    /// it on Home: with Select on, the list's own bar has no bot to pick, and a chat opened by a link leaves the list as it is.
    func testTheChosenChatsLeaveWithTheirBot() throws {
        try launch(["-chats.allBots", "<false/>"], tabs: "dashboard,chats,bots,settings")
        // Without this the mock gives every bot the same chats, and the list couldn't show whose it is.
        guard ask(one, "POST", "/api/_mock/bot-faults", ["own": true]) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take its settings") }
        // Opened under the work bot, this chat is that bot's from here on: the one row on its list.
        app.open(try XCTUnwrap(URL(string: "vory://chat/20260921_154212_a1b2c3?profile=work"))); pause(6)
        let pill = any("chat.titlePill"), list = any("chats.profile")
        guard pill.waitForExistence(timeout: 10), pill.label.contains("Disk cleanup") else { throw XCTSkip("NOT TESTED: the link didn't open its chat") }
        // On an iPad the list stands beside the chat.
        if !list.exists || !list.isHittable { try back() }

        try inTheChatsMenu("Select")
        let done = app.buttons["chats.select.done"].firstMatch
        let count = app.descendants(matching: .any).matching(NSPredicate(format: "label == '1 Selected' OR identifier == '1 Selected'")).firstMatch
        guard done.waitForExistence(timeout: 5), count.exists else { throw XCTSkip("NOT TESTED: the chat wasn't chosen and counted") }
        let home = try XCTUnwrap(URL(string: "vory://home"))
        // The control: leaving for Home and coming back by the tab leaves Select on, so it's the other bot that ends it.
        app.open(home)
        guard any("home.heading").waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: the link didn't lead to Home") }
        try tapTab("chats", title: "Chats"); pause(2)
        guard done.exists, count.exists else { throw XCTSkip("NOT TESTED: Select ended with the way to Home and back: Done there \(done.exists), counted \(count.exists)") }
        app.open(home); pause(2)
        let bot = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'work, ' OR label BEGINSWITH[c] 'work: '")).firstMatch
        guard bot.waitForExistence(timeout: 15), bringClear(bot, "the work bot on Home") else { throw XCTSkip("NOT TESTED: the work bot can't be tapped on Home") }
        bot.tap()
        // Its list has the chat opened under it, and not the chosen one. A row's words begin with its chat's title. An open chat's
        // own title begins with the bot.
        func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", title)).firstMatch }
        let theirs = row("Disk cleanup on the log host"), chosen = row(Self.chat.title)
        guard wait(15, for: { theirs.exists && theirs.isHittable && !chosen.exists }) else {
            throw XCTSkip("NOT TESTED: the list didn't come to the work bot's chats: its own there \(theirs.exists), the other bot's there \(chosen.exists)")
        }
        let selecting = done.exists, counted = count.exists
        let was = "Select was \(selecting ? "still on" : "off"), the other bot's chat \(counted ? "still counted" : "not counted")"
        // The list's bar names its bot only once Select is off.
        if selecting { done.tap(); pause(2) }
        guard list.waitForExistence(timeout: 10), list.label.lowercased().hasSuffix(": work") else {
            throw XCTSkip("NOT TESTED: the work bot isn't the one in use (\(list.exists ? list.label : "no bot shown")). \(was)")
        }
        print("GATEWAY with the bot in use '\(list.label)', \(was)")
        XCTAssertFalse(selecting || counted, "what was chosen from one bot's chats is still chosen on another bot's list")
    }

    // MARK: The Companion

    /// The Companion's page, once it has read the gateway.
    private func openTheCompanion() throws {
        try open("settings.row.companion")
        try companionRead()
    }
    private func companionRead() throws {
        let read = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Running' OR label == 'Not running'")).firstMatch
        let checking = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Checking'")).firstMatch
        guard wait(30, for: { read.exists && !checking.exists }) else { throw XCTSkip("NOT TESTED: the Companion's page didn't read its gateway") }
    }

    /// Gives a mock an older Companion to update, whatever an earlier test installed on it: a mock keeps its files for good.
    /// Whether it did is read back, from the files and from what the mock says it runs.
    private func makeItsCompanionOld(_ base: String) -> Bool {
        let home = "/home/hermes/.hermes/", manifest = home + "plugins/vory-push/plugin.yaml"
        for (path, text) in [(manifest, "name: vory-push\nversion: \"1.0.11\"\n"), (home + "plugins/vory-push/hermes_push.py", "# an older build, made up for a test\n")] {
            ask(base, "POST", "/api/files/upload", ["path": path, "overwrite": true, "data_url": "data:text/plain;base64," + Data(text.utf8).base64EncodedString()])
        }
        let installed = fileText(base, manifest).contains("1.0.11"), runs = fileText(base, home + "push/status.json").contains("\"version\": \"1.0.11\"")
        print("GATEWAY an older Companion on the mock: its files \(installed), what it runs \(runs)")
        return installed && runs
    }
    private func fileText(_ base: String, _ path: String) -> String {
        let url = (ask(base, "GET", "/api/files/read?path=" + path) as? [String: Any])?["data_url"] as? String ?? ""
        return url.split(separator: ",").last.flatMap { Data(base64Encoded: String($0)) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    /// Installs the Companion's update on the first gateway, up to the 90-second countdown to its restart, and gives its start.
    private func startTheCountdown() throws -> Date {
        guard makeItsCompanionOld(one) else { throw XCTSkip("NOT TESTED: the mock didn't take an older Companion") }
        try openTheCompanion()
        try openSoftwareUpdate()
        let install = app.buttons["Install Now"].firstMatch
        guard install.waitForExistence(timeout: 20), bringClear(install, "Install Now") else { throw XCTSkip("NOT TESTED: no update to install") }
        install.tap()
        guard wait(60, for: { self.app.buttons["Restart now"].firstMatch.exists }) else { throw XCTSkip("NOT TESTED: no countdown after the install") }
        guard !restarting(one), !restarting(two) else { throw XCTSkip("NOT TESTED: a mock was restarting before the countdown's end") }
        return Date()
    }
    /// Puts the countdown's restart off with Later, which leaves "Restart Gateway now" and "Check now" on the card.
    private func putTheRestartOff() throws {
        let later = app.buttons["Later"].firstMatch
        guard bringClear(later, "Later") else { throw XCTSkip("NOT TESTED: Later can't be tapped") }
        later.tap()
        guard wait(10, for: { self.app.buttons["Restart Gateway now"].firstMatch.exists && self.app.buttons["Check now"].firstMatch.exists }) else {
            throw XCTSkip("NOT TESTED: Later didn't put the restart off")
        }
    }
    private func openSoftwareUpdate() throws {
        let update = keyRow("Software Update")
        guard bringClear(update, "Software Update") else { throw XCTSkip("NOT TESTED: no Software Update to tap") }
        update.tap()
    }
    /// Whether a mock was asked to restart in the last 4 seconds, as its action's status says.
    private func restarting(_ base: String) -> Bool {
        (ask(base, "GET", "/api/actions/gateway-restart/status") as? [String: Any])?["running"] as? Bool == true
    }
    /// The gateways asked to restart over the next `seconds`, both mocks read twice a second.
    private func restarted(over seconds: Double) -> [String] {
        var asked: Set<String> = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            for (base, name) in [(one, Self.first), (two, Self.second)] where restarting(base) { asked.insert(name) }
            pause(0.5)
        }
        return asked.sorted()
    }

    func testTheCompanionsAddressIsTheGatewayInUses() throws {
        try launch(["-vory-setup-address"])
        try addTheSecond()
        try openTheCompanion()
        try pick(Self.second)
        try tapTab("settings", title: "Settings"); pause(4)
        try companionRead()
        let configure = keyRow("Configure")
        guard bringClear(configure, "Configure") else { throw XCTSkip("NOT TESTED: no Configure to tap") }
        configure.tap()
        let address = app.textFields.matching(NSPredicate(format: "value BEGINSWITH 'http'")).firstMatch
        guard address.waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: the setup didn't show an address") }
        pause(2)
        let shown = address.value as? String ?? ""
        let whose = [(one, Self.first), (two, Self.second)].filter { shown.hasPrefix($0.0) }.map(\.1)
        print("GATEWAY the Companion's setup, opened on \(Self.first), has the address of \(whose) with \(Self.second) in use")
        XCTAssertEqual(whose, [Self.second], "the Companion's address isn't the one of the gateway in use")
    }

    // MARK: The restart countdown

    /// The gateways asked to restart from now until 20 seconds past the countdown's end.
    private func restartedByTheCountdown(from start: Date) throws -> [String] {
        let left = 110 - Date().timeIntervalSince(start)
        guard left > 35 else { throw XCTSkip("NOT TESTED: the countdown was nearly over before the watch began") }
        let asked = restarted(over: left)
        print("GATEWAY asked to restart by the countdown: \(asked), both mocks watched for \(Int(left)) s")
        return asked
    }

    /// The restart that the countdown left behind is still due on the first gateway, and goes to it alone.
    func testACountdownStopsWithItsGateway() throws {
        try launch()
        try addTheSecond()
        let start = try startTheCountdown()
        try pick(Self.second)
        try tapTab("settings", title: "Settings")
        let asked = try restartedByTheCountdown(from: start)
        XCTAssertEqual(asked, [], "a gateway was restarted by the countdown of the one left behind")
        guard asked.isEmpty else { return }
        try pick(Self.first)
        try tapTab("settings", title: "Settings"); pause(2)
        // Settings stands wherever the switches left it.
        for _ in 0..<4 where !any("settings.row.companion").exists { try back() }
        try openTheCompanion()
        XCTAssertTrue(companionWords.exists, "back on the first gateway, the Companion's page doesn't say that a restart is due")
        try openSoftwareUpdate()
        guard wait(45, for: { self.upToDate.exists || self.restartNow.exists }) else { throw XCTSkip("NOT TESTED: Software Update said nothing about the gateway") }
        guard restartNow.exists, !app.buttons["Later"].firstMatch.exists else { return XCTFail("back on the first gateway, the restart that's due isn't offered") }
        guard bringClear(restartNow, "Restart now") else { throw XCTSkip("NOT TESTED: Restart now can't be tapped") }
        restartNow.tap()
        let after = restarted(over: 8)
        print("GATEWAY asked to restart by the button, back on \(Self.first): \(after)")
        XCTAssertEqual(after, [Self.first], "the restart didn't go to the gateway on the page, and to it alone")
    }

    func testACountdownRestartsItsOwnGateway() throws {
        try launch()
        let start = try startTheCountdown()
        let asked = try restartedByTheCountdown(from: start)
        XCTAssertEqual(asked, [Self.first], "the countdown didn't restart its own gateway, and it alone")
    }

    // MARK: An update that still needs its restart (#901)

    private var upToDate: XCUIElement { app.staticTexts["Your gateway is up to date."].firstMatch }
    private var restartNow: XCUIElement { app.buttons["Restart now"].firstMatch }
    /// The words for it on the Companion's page.
    private var companionWords: XCUIElement { any("companion.restart") }
    private var olderCode: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Running older code'")).firstMatch }

    /// Leaves Software Update for the Companion's page and opens it again, then reads what both say.
    private func comeBack() throws -> (words: Bool, older: Bool, upToDate: Bool, offered: Bool) {
        try back()
        pause(2)
        try companionRead()
        let words = companionWords.exists, older = olderCode.exists
        try openSoftwareUpdate()
        guard wait(45, for: { self.upToDate.exists || self.restartNow.exists }) else { throw XCTSkip("NOT TESTED: Software Update said nothing about the gateway") }
        // A countdown still running would offer "Restart now" too, with "Later" beside it.
        let offered = restartNow.exists && !app.buttons["Later"].firstMatch.exists
        print("GATEWAY back after an update without its restart: the Companion's page \(words ? "says" : "doesn't say") so and \(older ? "shows" : "doesn't show") older code; "
            + "Software Update says up to date \(upToDate.exists), offers the restart \(offered)")
        return (words, older, upToDate.exists, offered)
    }

    func testARestartLeftInItsCountdownIsStillOffered() throws {
        try launch()
        try addTheSecond()
        _ = try startTheCountdown()
        let shown = try comeBack()
        XCTAssertFalse(shown.upToDate, "Software Update says up to date while a restart is due")
        XCTAssertTrue(shown.words && shown.older, "the Companion's page doesn't say that a restart is due")
        guard shown.offered else { return XCTFail("the restart that's due isn't offered") }
        guard !restarting(one), !restarting(two), bringClear(restartNow, "Restart now") else { throw XCTSkip("NOT TESTED: Restart now can't be tapped") }
        restartNow.tap()
        let asked = restarted(over: 8)
        print("GATEWAY asked to restart: \(asked)")
        XCTAssertEqual(asked, [Self.first], "the restart didn't go to the gateway on the page, and to it alone")
        XCTAssertTrue(wait(90, for: { self.upToDate.exists }), "the update didn't finish after its restart")
        try back()
        pause(2)
        try companionRead()
        XCTAssertFalse(companionWords.exists || olderCode.exists, "the Companion's page still asks for a restart after it")
    }

    func testARestartPutOffIsStillOffered() throws {
        try launch()
        _ = try startTheCountdown()
        try putTheRestartOff()
        let shown = try comeBack()
        XCTAssertFalse(shown.upToDate, "Software Update says up to date while a restart is due")
        XCTAssertTrue(shown.offered, "the restart that's due isn't offered")
        XCTAssertEqual(restarted(over: 4), [], "a gateway was restarted without a tap")
    }

    /// After Later, "Restart Gateway now" and "Check now" share the update card: a tap on the second only looks.
    func testCheckNowRestartsNothing() throws {
        try launch()
        _ = try startTheCountdown()
        try putTheRestartOff()
        let check = app.buttons["Check now"].firstMatch
        guard bringClear(check, "Check now") else { throw XCTSkip("NOT TESTED: Check now can't be tapped") }
        check.tap()
        let asked = restarted(over: 8)
        // Its answer on the page shows that the tap reached it.
        let answered = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Not back yet'")).firstMatch.exists
        print("GATEWAY after Check now: asked to restart \(asked), Check now answered \(answered)")
        XCTAssertEqual(asked, [], "Check now restarted a gateway")
        guard asked.isEmpty else { return }
        guard answered else { throw XCTSkip("NOT TESTED: Check now gave no answer, so the tap may have missed it") }
    }

    /// The gate's three audit types on the card after Later, and on both pages with a restart due, each in light and in dark.
    /// An issue fails the test when its element is one of those this adds or changes, or lies inside one; every other one is
    /// printed.
    func testThePagesOfARestartThatsDueAudit() throws {
        continueAfterFailure = true
        for look in ["light", "dark"] {
            try launch(look: look)
            _ = try startTheCountdown()
            try putTheRestartOff()
            let restart = app.buttons["Restart Gateway now"].firstMatch, check = app.buttons["Check now"].firstMatch
            guard bringClear(check, "Check now") else { throw XCTSkip("NOT TESTED: \(look): Check now can't be reached after Later") }
            try audit("the card after Later, \(look)", [restart, check])
            app.terminate()
            try launch(look: look)
            try openTheCompanion()
            try audit("the Companion's page, \(look)", [companionWords, olderCode, keyRow("Software Update")])
            try openSoftwareUpdate()
            guard wait(45, for: { self.restartNow.exists }), bringClear(restartNow, "Restart now") else { throw XCTSkip("NOT TESTED: \(look): no Restart now on Software Update") }
            let advice = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'The gateway is running an older companion'")).firstMatch
            try audit("Software Update, \(look)", [restartNow, advice, app.staticTexts["Running turns pause for a few seconds."].firstMatch])
            app.terminate()
        }
    }
    private func audit(_ page: String, _ added: [XCUIElement]) throws {
        for element in added { guard element.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: \(page): \(element) isn't there to audit") } }
        let names = added.map { ($0.elementType, $0.label) }, frames = added.map(\.frame)
        print("GATEWAY AUDIT \(page): \(names.map { "\($0.0.rawValue) '\($0.1)'" }.joined(separator: "; "))")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = page; shot.lifetime = .keepAlways; add(shot)
        var flagged: [String] = [], others = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let element = issue.element, line = "\(issue.auditType) '\(element?.label ?? "")' \(issue.compactDescription)"
            var isOurs = false
            if let element {
                let name = (element.elementType, element.label), frame = element.frame
                isOurs = names.contains { $0 == name } || (!frame.isEmpty && frames.contains { $0.contains(frame) })
            }
            print("GATEWAY AUDIT \(page) \(isOurs ? "ADDED" : "other") \(line)")
            if isOurs { flagged.append(line) } else { others += 1 }
            return true
        }
        print("GATEWAY AUDIT \(page) done: \(flagged.count) on what is added, \(others) elsewhere")
        XCTAssertEqual(flagged, [], "\(page): the audit flags what is added")
    }

    // MARK: The sign-in form

    func testTheSignInFormKeepsToItsGateway() throws {
        try launch(["-vory-demo-switch-on-return", Self.second])
        try addTheSecond()
        try open("settings.row.gateways")
        let signIn = keyRow("Sign-in")
        guard bringClear(signIn, "Sign-in") else { throw XCTSkip("NOT TESTED: no Sign-in to tap") }
        signIn.tap()
        let address = app.textFields["gateway.url"].firstMatch
        guard address.waitForExistence(timeout: 10), (address.value as? String)?.hasPrefix(one) == true else { throw XCTSkip("NOT TESTED: the form didn't open with the first gateway's address") }
        try switchFromOutside()
        guard address.exists else { throw XCTSkip("NOT TESTED: the form is gone after the switch") }
        let shown = address.value as? String ?? ""
        let test = app.buttons["gateway.test"].firstMatch
        guard uncovered(test) else { throw XCTSkip("NOT TESTED: the form's Test Connection can't be reached") }
        test.tap()
        let save = app.buttons["gateway.save"].firstMatch
        guard wait(40, for: { save.exists && save.isEnabled }) else { throw XCTSkip("NOT TESTED: the form's test didn't pass") }
        save.tap()
        guard wait(20, for: { !address.exists }) else { throw XCTSkip("NOT TESTED: the form didn't close") }
        pause(4)
        try back()
        try open("settings.row.gateways")
        // The gateways' own rows, which are buttons: Status under them can name an address too.
        let saved = [(one, Self.first), (two, Self.second)].filter { gateway in
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label BEGINSWITH 'Sign-in')", gateway.0)).firstMatch.waitForExistence(timeout: 5)
        }.map(\.1)
        print("GATEWAY the form showed \(shown == one ? "the first" : shown == two ? "the second" : "another") address; the addresses saved now are those of \(saved)")
        XCTAssertEqual(saved, [Self.first, Self.second], "one gateway's address was saved over the other's")
        XCTAssertTrue(shown.hasPrefix(two), "the form doesn't show the address of the gateway in use")
    }
}
