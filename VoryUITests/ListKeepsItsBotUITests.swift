import XCTest

/// The chat list stays on the bot picked in its bar. With a default bot chosen, leaving a chat put the default bot back in use, and
/// the list went with it: its face in the bar and its chats were another bot's than the one picked. Over the mock gateway
/// (HERMES_E2E_URL / TOKEN / BUNDLE), started with `--extra-bots 1` or more, where each bot lists its own chats only. The default bot
/// is "default", and the list is put on "ops". Whose chats the list asks for is read from the mock's own count.
///
/// Every step up to Back is there to be judged from: one that doesn't come about is skipped with "NOT TESTED".
@MainActor
final class ListKeepsItsBotUITests: XCTestCase {
    private static let first = "default", picked = "ops"
    /// A chat only the first bot has, and one only the picked bot has.
    private static let firstsChat = "Disk cleanup on the log host", pickedsChat = "Trim the CI cache"
    private var app: XCUIApplication!
    private var base = ""

    private final class Answer: @unchecked Sendable { var json: [String: Any]? }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func untested(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(why)") }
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
    /// Each bot lists its own chats only, and the mock counts from nothing.
    private func countAnew() throws {
        guard ask("/api/_mock/bot-faults", ["own": true]) != nil else { throw untested("the mock didn't take its settings") }
    }
    /// How often each bot's chats have been asked for since then.
    private func asked() throws -> [String: Int] {
        guard let seen = ask("/api/_mock/bot-faults")?["seen"] as? [String: Any] else { throw untested("the mock didn't say what it was asked") }
        return seen.compactMapValues { (($0 as? [String: Any])?["sessions"] as? [String: Any])?["asked"] as? Int }
    }
    /// How many chats have been opened under the picked bot since the mock started.
    private func opened() throws -> Int {
        guard let all = ask("/api/_mock/resumes")?["resumes"] as? [[String: Any]] else { throw untested("the mock didn't say which chats were opened") }
        return all.filter { $0["profile"] as? String == Self.picked }.count
    }

    // MARK: The list

    /// The bot's button in the bar, the one that can be tapped: "Profile: name", or "Bot: name" where the bar names it so.
    private func face(within seconds: Double = 10) -> XCUIElement? {
        let named = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Profile: ' OR label BEGINSWITH 'Bot: '"))
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let e = named.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            pause(0.3)
        } while Date() < end
        return nil
    }
    /// The bot it names; nil when there is no such button.
    private func faceSays(within seconds: Double = 10) -> String? {
        guard let label = face(within: seconds)?.label, let colon = label.range(of: ": ") else { return nil }
        return String(label[colon.upperBound...])
    }
    private func row(_ title: String) -> XCUIElement? {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (identifier BEGINSWITH 'chat.')", title))
            .allElementsBoundByIndex.first { $0.exists && $0.isHittable }
    }
    /// Whether the list is this bot's: its chat is there and the other's isn't.
    private func lists(_ bot: String) -> Bool {
        let firsts = row(Self.firstsChat) != nil, pickeds = row(Self.pickedsChat) != nil
        return bot == Self.picked ? pickeds && !firsts : firsts && !pickeds
    }

    /// The app with the first bot as its default, the list put on the other one in the bar's menu, one of its chats opened, and Back.
    private func pickOpenAndLeave() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw untested("needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        base = url
        continueAfterFailure = true
        try countAnew()
        addTeardownBlock { @MainActor in self.ask("/api/_mock/bot-faults", [:]) }
        app = XCUIApplication(bundleIdentifier: bundle)
        // None of the list's own settings are among these: it starts as it was left, and what it shows is checked below.
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-vory-demo-bot", Self.first, "-bots.defaultProfile", Self.first,
                               "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-tabLayout", "chats,bots,settings", "-tabLayout.homeFirstApplied", "YES"]
        app.launch()
        guard wait(40, for: { self.lists(Self.first) }), faceSays() == Self.first else {
            throw untested("the list didn't start on \(Self.first)'s chats alone; the bar says \(faceSays(within: 1) ?? "nothing")")
        }
        // The window's size, which on an iPhone Duo says which way it's held.
        let window = app.windows.firstMatch.frame
        print("LISTBOT POSE window \(Int(window.width.rounded()))x\(Int(window.height.rounded()))")

        guard let button = face() else { throw untested("no bot's button in the bar") }
        button.tap(); pause(0.8)
        let name = app.buttons.matching(NSPredicate(format: "label ==[c] %@", Self.picked)).firstMatch
        guard name.waitForExistence(timeout: 5), name.isHittable else { throw untested("the bar's menu doesn't offer \(Self.picked)") }
        name.tap()
        guard wait(20, for: { self.lists(Self.picked) }), faceSays() == Self.picked else {
            throw untested("the list didn't go to \(Self.picked)'s chats; the bar says \(faceSays(within: 1) ?? "nothing")")
        }

        let before = try opened()
        guard let chat = row(Self.pickedsChat) else { throw untested("'\(Self.pickedsChat)' can't be tapped") }
        chat.tap()
        guard wait(20, for: { ((try? self.opened()) ?? 0) > before }) else { throw untested("the mock saw no chat of \(Self.picked)'s opened") }
        pause(1.5)
        guard let back = app.appBack() else { throw untested("no Back button in the chat") }
        back.tap()
        guard app.waitForAppBackGone(), face() != nil else { throw untested("Back didn't lead to the list") }
        pause(3)
    }

    func testTheBarStillShowsThePickedBotAfterAChat() throws {
        try pickOpenAndLeave()
        guard let says = faceSays() else { throw untested("no bot's button in the bar after Back") }
        print("LISTBOT after a chat the bar says \(says)")
        XCTAssertEqual(says, Self.picked, "leaving a chat put the bar on another bot than the one picked")
    }

    func testTheListStillAsksForThePickedBotsChatsAfterAChat() throws {
        try pickOpenAndLeave()
        // Counted from here on, and the list pulled down, so that it asks now and nothing asked before is counted. The app also asks
        // for the last chats of the bot in use, for its widgets, so the other bot's count alone says nothing. The list asks a bot
        // twice, for its chats and for its scheduled ones: a bot asked once shows no pull.
        try countAnew()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .slow, thenHoldForDuration: 0.1)
        guard wait(15, for: { ((try? self.asked()) ?? [:]).values.contains { $0 >= 2 } }) else { throw untested("the pull asked for no bot's chats") }
        pause(3)
        let count = try asked()
        print("LISTBOT after a chat the list asked for", count.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        XCTAssertGreaterThan(count[Self.picked] ?? 0, 0, "after a chat the list no longer asks for the picked bot's chats")
        XCTAssertTrue(lists(Self.picked), "after a chat the list doesn't show the picked bot's chats alone")
    }
}
