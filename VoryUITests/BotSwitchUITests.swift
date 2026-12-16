import XCTest

/// #893: a settings page left open while another bot is picked kept the first bot's values until the next one's came, and for
/// good when they couldn't be read. What was changed or tapped on it meanwhile went to the next bot. Over the mock gateway
/// (HERMES_E2E_URL / TOKEN / BUNDLE), where the work bot's answer is refused or held for 9 s. Where a save went, and under which
/// bot a chat was opened, is read back from the mock. One chat each for the tests that tap one, since opening a chat under
/// another bot moves it there for good. A check whose starting point isn't there is skipped with "NOT TESTED".
@MainActor
final class BotSwitchUITests: XCTestCase {
    private static let text = "model", number = "model_context_length"
    private static let config: [String: [String: Any]] = ["default": [text: "first-model", number: 4242], "work": [text: "work-model", number: 6363]]
    private var app: XCUIApplication!
    private var base = ""

    private final class Answer: @unchecked Sendable { var json: [String: Any]? }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// Waits for `done`, and says whether it came.
    private func wait(_ seconds: Double, for done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; pause(0.3) }
        return true
    }

    // MARK: The mock

    /// What the mock answers; nil for any answer but a 200.
    @discardableResult private func ask(_ path: String, _ body: [String: Any]? = nil) -> [String: Any]? {
        guard let url = URL(string: base + path) else { return nil }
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
    /// Gives the two bots their configs, and the work bot a fault. Each bot then lists its own chats only, and the mock counts anew.
    private func give(_ fault: [String: Any]? = nil) throws {
        var body: [String: Any] = ["config": Self.config, "own": true]
        if let fault { body["bots"] = ["work": fault] }
        guard ask("/api/_mock/bot-faults", body) != nil else { throw XCTSkip("NOT TESTED: the mock didn't take its settings") }
    }
    /// How often the work bot has been asked for `route` since then, and how many answers have gone out. nil when the mock doesn't say.
    private func count(_ route: String) -> (asked: Int, sent: Int)? {
        let work = (ask("/api/_mock/bot-faults")?["seen"] as? [String: Any])?["work"] as? [String: Any], seen = work?[route] as? [String: Any]
        guard let asked = seen?["asked"] as? NSNumber, let sent = seen?["sent"] as? [Any] else { return nil }
        return (asked.intValue, sent.count)
    }
    /// The saves since then, as "bot number".
    private func saves() throws -> [String] {
        let all = try XCTUnwrap(ask("/api/_mock/bot-faults")?["saves"] as? [[String: Any]], "the mock didn't give its saves")
        return all.map { save in
            let config = (save["body"] as? [String: Any])?["config"] as? [String: Any]
            return "\(save["bot"] as? String ?? "?") \((config?[Self.number] as? NSNumber)?.stringValue ?? "?")"
        }
    }
    /// The bots a chat has been opened under since the mock started, in order.
    private func openedUnder(_ chat: String) throws -> [String] {
        let all = try XCTUnwrap(ask("/api/_mock/resumes")?["resumes"] as? [[String: Any]], "the mock didn't say which chats were opened")
        return all.filter { $0["session_id"] as? String == chat }.map { $0["profile"] as? String ?? "" }
    }
    /// Whether a chat is this bot's.
    private func has(_ bot: String, _ chat: String) -> Bool { ask("/api/sessions/\(chat)?profile=\(bot)") != nil }

    // MARK: The app

    /// The app at Settings with the first bot in use, and the page of `row` open.
    private func open(_ row: String) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        base = url
        try give()
        addTeardownBlock { @MainActor in self.ask("/api/_mock/bot-faults", [:]) }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-vory-demo-bot", "default", "-companionPromptShown", "YES",
                               "-launchTab", "settings", "-tabLayout", "chats,bots,settings", "-tabLayout.homeFirstApplied", "YES"]
        app.launch()
        let link = any(row)
        guard app.waitForSettingsRoot(timeout: 30), app.goToPage(with: row) else { throw XCTSkip("NOT TESTED: no page with \(row)") }
        guard link.waitForExistence(timeout: 30), bringClear(link) else { throw XCTSkip("NOT TESTED: \(row) can't be tapped") }
        link.tap(); pause(2)
    }
    /// Scrolls down until `element` is clear of the tab bar.
    private func bringClear(_ element: XCUIElement) -> Bool {
        let limit = app.windows.firstMatch.frame.maxY - 150
        func isClear() -> Bool { element.exists && element.isHittable && element.frame.maxY < limit }
        for _ in 0..<12 where !isClear() { app.swipeUp(velocity: .slow); pause(0.8) }
        return isClear()
    }
    /// Makes the work bot the one in use, from its card on the Bots page, with `fault` set just before, and goes back to the page.
    private func switchToWork(_ fault: [String: Any]) throws {
        try XCTUnwrap(app.appTab("bots", title: "Bots"), "no Bots tab").tap()
        let work = any("bots.card.work")
        guard work.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no work card on the Bots page") }
        pause(1.5)
        work.press(forDuration: 1.2); pause(1)
        let makeActive = app.buttons["Make active"].firstMatch
        guard makeActive.exists else { throw XCTSkip("NOT TESTED: no Make active in the work bot's menu") }
        try give(fault)
        makeActive.tap(); pause(0.5)
        try XCTUnwrap(app.appTab("settings", title: "Settings"), "no Settings tab").tap()
    }
    /// The refusal the page itself got, in its own red line.
    private var refusal: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'failed on purpose'")).firstMatch }

    // MARK: Config

    private func field(_ key: String) -> XCUIElement { app.textFields.matching(NSPredicate(format: "label == %@", key)).firstMatch }
    private func shown(_ key: String) -> String { field(key).exists ? field(key).value as? String ?? "" : "no field" }
    /// Config open on the first bot, with its model and its number on the page.
    private func openConfig() throws {
        try open("settings.row.config")
        guard field(Self.text).waitForExistence(timeout: 20), shown(Self.text) == "first-model", shown(Self.number) == "4242" else {
            throw XCTSkip("NOT TESTED: Config started with \(shown(Self.text)) and \(shown(Self.number)), not the first bot's")
        }
    }
    /// Types `new` over the number on the page, and Return. The tap is at the number's end, so that deleting empties the field, and
    /// lower first, as a field can stand under its name.
    private func save(_ new: String) throws {
        guard bringClear(field(Self.number)) else { throw XCTSkip("NOT TESTED: the number is on the page and can't be tapped") }
        let typing = app.textFields.matching(NSPredicate(format: "label == %@ AND hasKeyboardFocus == true", Self.number)).firstMatch
        for height in [0.75, 0.5] where !typing.exists {
            field(Self.number).coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: height)).tap()
            _ = typing.waitForExistence(timeout: 4)
        }
        guard typing.exists else { throw XCTSkip("NOT TESTED: the number's field didn't take the keyboard") }
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4)); pause(0.5)
        app.typeText(new); pause(1)
        guard shown(Self.number) == new else { throw XCTSkip("NOT TESTED: the field reads '\(shown(Self.number))' after typing \(new)") }
        app.typeText("\n"); pause(3)
    }

    /// The work bot's config can't be read. A number typed on what is still the first bot's page must not become the work bot's.
    func testNothingOfTheFirstBotsConfigIsSavedToTheNext() throws {
        continueAfterFailure = true
        try openConfig()
        try switchToWork(["status": 500, "routes": ["config"]])
        guard refusal.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the page doesn't say that the work bot's config was refused") }
        pause(1)
        let model = shown(Self.text), number = shown(Self.number)
        if number != "no field" { try save("7777") }
        let sent = try saves()
        print("BOTS with the work bot's config refused the page shows \(model) and \(number); saves \(sent)")
        XCTAssertEqual(sent, [], "a number typed on the first bot's page was saved to another bot")
        XCTAssertEqual(model, "no field", "Config still shows the first bot's model")
        XCTAssertEqual(number, "no field", "Config still shows the first bot's number")
    }

    /// The work bot's config takes 9 seconds. Nothing shows as its own before that, and then its values do. A number saved there is
    /// the work bot's.
    func testConfigWaitsForTheNextBotsValues() throws {
        continueAfterFailure = true
        try openConfig()
        try switchToWork(["seconds": 9, "routes": ["config"]])
        guard wait(8, for: { (self.count("config")?.asked ?? 0) > 0 }) else { throw XCTSkip("NOT TESTED: the work bot's config wasn't asked for") }
        pause(0.5)
        let model = shown(Self.text), number = shown(Self.number), there = app.appBack(timeout: 1) != nil
        guard let answers = count("config")?.sent else { throw XCTSkip("NOT TESTED: the mock didn't say what it sent") }
        print("BOTS before the work bot's config is there the page shows \(model) and \(number), \(answers) answer(s) sent")
        guard there, answers == 0 else { throw XCTSkip("NOT TESTED: Config wasn't on screen while the work bot's values were on their way") }
        XCTAssertEqual(model, "no field", "Config shows the first bot's model while the next one's is on its way")
        XCTAssertEqual(number, "no field", "Config shows the first bot's number while the next one's is on its way")

        guard wait(30, for: { self.shown(Self.text) != "first-model" && self.shown(Self.text) != "no field" }) else { return XCTFail("the work bot's values didn't come") }
        pause(1)
        XCTAssertEqual(shown(Self.text), "work-model", "Config doesn't show the model of the bot in use")
        XCTAssertEqual(shown(Self.number), "6363", "Config doesn't show the number of the bot in use")
        try save("7777")
        let sent = try saves()
        print("BOTS a number saved on the work bot's page: saves \(sent)")
        XCTAssertEqual(sent, ["work 7777"], "the number wasn't saved to the bot on the page")
    }

    // MARK: The page's own picker

    private var picker: XCUIElement { any("page.botPicker") }
    /// Picks `bot` on the page, by its name in the picker's menu.
    private func pick(_ bot: String) throws {
        for _ in 0..<8 where !(picker.exists && picker.isHittable) { app.swipeDown(velocity: .slow); pause(0.8) }
        guard picker.exists, picker.isHittable else { throw XCTSkip("NOT TESTED: the page's Bot picker can't be tapped") }
        picker.tap(); pause(0.7)
        let name = app.buttons.matching(NSPredicate(format: "label ==[c] %@ AND identifier != 'page.botPicker'", bot)).firstMatch
        guard name.waitForExistence(timeout: 5), name.isHittable else { throw XCTSkip("NOT TESTED: the picker's menu doesn't offer \(bot)") }
        name.tap()
    }
    private func shows(_ model: String, _ number: String) -> Bool { shown(Self.text) == model && shown(Self.number) == number }

    /// Two picks, there and back: each time the page shows the picked bot's values, and a number goes to the bot on the page. The
    /// bot in use stays, which a page of another group still shows.
    func testAPickShowsThatBotsConfigAndSoDoesThePickBack() throws {
        continueAfterFailure = true
        try openConfig()
        try pick("work")
        XCTAssertTrue(wait(20) { self.shows("work-model", "6363") }, "after the pick Config shows \(shown(Self.text)) and \(shown(Self.number))")
        try save("7777")
        XCTAssertEqual(try saves(), ["work 7777"], "the number wasn't saved to the bot picked on the page")
        app.swipeDown(velocity: .slow); pause(1)
        try pick("default")
        XCTAssertTrue(wait(20) { self.shows("first-model", "4242") }, "after the pick back Config shows \(shown(Self.text)) and \(shown(Self.number))")
        try pick("work")
        XCTAssertTrue(wait(20) { self.shows("work-model", "6363") }, "after the third pick Config shows \(shown(Self.text)) and \(shown(Self.number))")
        XCTAssertEqual(try saves(), ["work 7777"], "a pick saved something")

        try XCTUnwrap(app.appBack(), "no Back button").tap(); pause(1.5)
        let tools = any("settings.row.tools")
        guard app.goToPage(with: "tools"), bringClear(tools) else { throw XCTSkip("NOT TESTED: the Tools row can't be tapped") }
        tools.tap()
        guard picker.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no Bot picker on Tools") }
        let says = "\(picker.label) \(picker.value ?? "")"
        print("BOTS with work picked on Config, the picker on Tools says '\(says)'")
        XCTAssertTrue(says.localizedCaseInsensitiveContains("default"), "a pick on Config changed the bot on Tools, or the one in use")
    }

    /// The work bot is picked and takes 9 seconds, and the first bot is picked again meanwhile. The late answer shows nowhere.
    func testAnAnswerOnItsWayAtAPickShowsNowhere() throws {
        continueAfterFailure = true
        try openConfig()
        try give(["seconds": 9, "routes": ["config"]])
        try pick("work")
        guard wait(5, for: { (self.count("config")?.asked ?? 0) > 0 }) else { throw XCTSkip("NOT TESTED: the work bot's config wasn't asked for") }
        XCTAssertEqual(shown(Self.text), "no field", "Config shows a value before the picked bot's has come")
        try pick("default")
        XCTAssertTrue(wait(6) { self.shows("first-model", "4242") }, "after the pick back Config shows \(shown(Self.text)) and \(shown(Self.number))")
        guard let before = count("config")?.sent else { throw XCTSkip("NOT TESTED: the mock didn't say what it sent") }
        guard before == 0 else { throw XCTSkip("NOT TESTED: the late answer came before the pick back") }
        var seen = Set<String>()
        let sent = wait(15) { seen.insert(self.shown(Self.text)); return (self.count("config")?.sent ?? 0) > 0 }
        for _ in 0..<6 { pause(0.5); seen.insert(shown(Self.text)) }
        print("BOTS around the late answer Config showed \(seen.sorted()); the mock \(sent ? "sent it" : "DIDN'T send it")")
        guard sent else { throw XCTSkip("NOT TESTED: the late answer never left the mock") }
        XCTAssertEqual(seen, ["first-model"], "the late answer showed on the page")
    }

    // MARK: Sessions

    private func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch }
    private func openSessions(with title: String, _ chat: String) throws {
        try open("settings.row.sessions")
        guard row(title).waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: Sessions doesn't list '\(title)'") }
        guard has("default", chat), !has("work", chat), try openedUnder(chat).isEmpty else { throw XCTSkip("NOT TESTED: '\(title)' isn't the first bot's alone, or was opened before") }
    }
    /// Taps a chat where the page still lists it. `left` is whether it did.
    private func theFirstBotsChatStays(_ title: String, _ chat: String, left: Bool) throws {
        if left {
            guard bringClear(row(title)) else { throw XCTSkip("NOT TESTED: '\(title)' is still there and can't be tapped") }
            row(title).tap()
            // One that was opened shows up among the mock's within moments.
            _ = wait(10) { (try? self.openedUnder(chat).isEmpty) == false }
        }
        let under = try openedUnder(chat), stays = has("default", chat)
        print("BOTS with the work bot in use Sessions \(left ? "still lists" : "doesn't list") '\(title)'; opened under \(under), the first bot \(stays ? "still has" : "NO LONGER has") it")
        XCTAssertFalse(under.contains("work"), "a chat of the first bot's list was opened under another bot")
        XCTAssertTrue(stays, "the chat was moved to another bot")
        XCTAssertFalse(left, "Sessions still lists the first bot's chats")
    }

    /// The work bot's chats can't be read. No row of the first bot's is left to tap, or to delete.
    func testNoChatOfTheFirstBotOpensUnderTheNext() throws {
        continueAfterFailure = true
        let title = "Rewrite the nightly export job", chat = "20260921_093355_d4e5f6"
        try openSessions(with: title, chat)
        try switchToWork(["status": 500, "routes": ["sessions"]])
        guard refusal.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the page doesn't say that the work bot's chats were refused") }
        pause(1)
        try theFirstBotsChatStays(title, chat, left: row(title).exists)
    }

    /// The work bot's chats take 9 seconds. Then its own are there, and one opens under it.
    func testSessionsWaitsForTheNextBotsChats() throws {
        continueAfterFailure = true
        let title = "Disk cleanup on the log host", chat = "20260921_154212_a1b2c3", theirs = "20260930_221000_work01"
        try openSessions(with: title, chat)
        try switchToWork(["seconds": 9, "routes": ["sessions"]])
        guard wait(8, for: { (self.count("sessions")?.asked ?? 0) > 0 }) else { throw XCTSkip("NOT TESTED: the work bot's chats weren't asked for") }
        pause(0.5)
        let left = row(title).exists, there = app.appBack(timeout: 1) != nil
        guard let answers = count("sessions")?.sent else { throw XCTSkip("NOT TESTED: the mock didn't say what it sent") }
        guard there, answers == 0 else { throw XCTSkip("NOT TESTED: Sessions wasn't on screen while the work bot's chats were on their way") }
        try theFirstBotsChatStays(title, chat, left: left)
        guard !left else { return }

        let own = row("Bot Chat")
        guard own.waitForExistence(timeout: 30), bringClear(own) else { return XCTFail("the work bot's chats didn't come") }
        XCTAssertFalse(row(title).exists, "Sessions lists another bot's chat")
        let before = try openedUnder(theirs).count
        own.tap()
        guard wait(15, for: { ((try? self.openedUnder(theirs).count) ?? 0) > before }) else { throw XCTSkip("NOT TESTED: the mock saw no chat opened") }
        let under = try openedUnder(theirs).dropFirst(before)
        print("BOTS the work bot's own chat opened under \(Array(under))")
        XCTAssertEqual(Set(under), ["work"], "a chat wasn't opened under the bot whose list it was on")
    }
}
