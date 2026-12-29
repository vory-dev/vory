import XCTest

/// A typed /title in a Bot Chat can wait for the gateway, and its bar has no second line to say so: "Checking this chat…" stands
/// under the newest message, where it's in sight at once, also for somebody who had scrolled up. Then the banner says how it ended.
///
/// Over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE), whose work bot has the Bot Chat. Before the command the mock gives that
/// chat its next id and says the chats changed, so the app has to ask for the list again, and that answer comes 6 seconds late.
/// Every step up to the command is there to be judged from: one that doesn't come about is skipped with "NOT TESTED".
@MainActor
final class BotChatWaitingLineUITests: XCTestCase {
    private static let line = "Checking this chat…", kept = "A Bot Chat keeps its name.", late = 6
    private var app: XCUIApplication!
    private var base = ""
    private var pill: XCUIElement { any("chat.titlePill") }
    private var field: XCUIElement { app.textViews.matching(identifier: "composer.text").firstMatch }
    private var arrow: XCUIElement { app.buttons["Jump to latest"].firstMatch }

    private final class Answer: @unchecked Sendable { var ok = false }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func untested(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(why)") }
    private func say(_ s: String) { print("BOTCHATLINE \(s)") }
    private func words(_ f: CGRect) -> String { String(format: "%.0f to %.0f", f.minY, f.maxY) }

    /// Whether the mock answered with a 200.
    @discardableResult private func ask(_ path: String) -> Bool {
        guard let url = URL(string: base + path) else { return false }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { _, response, _ in
            answer.ok = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.ok
    }

    private func still(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "botchatline-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The Bot Chat, with a reply in it that fills more than a screen and is over.
    private func openALongBotChat() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw untested("needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        base = url
        continueAfterFailure = true
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        addTeardownBlock { @MainActor in self.ask("/mock/bot-chats") }
        guard ask("/mock/bot-chats") else { throw untested("the mock has no Bot Chat settings") }
        app = XCUIApplication(bundleIdentifier: bundle)
        // `<true/>`: the app reads All bots as a Bool, and "YES" is a String.
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-chats.allBots", "<true/>"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30), row.isHittable else { throw untested("no row of the Bot Chat in view") }
        row.tap()
        guard pill.waitForExistence(timeout: 20) else { throw untested("the chat has no title") }
        try type("tools for the export")
        try send()
        let stop = app.buttons["Stop"].firstMatch
        guard stop.waitForExistence(timeout: 15) else { throw untested("the bot didn't start on the long reply") }
        DuoTestHelpers.declineNotificationsIfAsked("botchatline")
        guard stop.waitForNonExistence(timeout: 150) else { throw untested("the long reply wasn't over after 150 s") }
        pause(2)
        guard pill.label.contains("Bot Chat") else { throw untested("another chat is open: '\(pill.label)'") }
    }

    private func type(_ text: String) throws {
        let rest = any("composer.pill")
        if rest.waitForExistence(timeout: 2) { rest.tap() }
        guard field.waitForExistence(timeout: 10) else { throw untested("no message field") }
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        field.typeText(text)
        guard (field.value as? String) == text else { throw untested("the field has '\(field.value as? String ?? "nothing")'") }
    }

    private func send() throws {
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10), send.isHittable else { throw untested("no Send") }
        send.tap()
    }

    /// Sends the command that's in the field, and reads where the line and the thread stand until the banner comes.
    private func sendAndRead(_ part: String) throws {
        guard ask("/mock/bot-chats?seconds=\(Self.late)"), ask("/mock/bot-chat?bot=work&to=shortened&changed=1") else { throw untested("the mock didn't take its settings") }
        // The app has to have the word that the chats changed.
        pause(1)
        let banner = app.staticTexts.matching(identifier: "chat.banner").firstMatch
        guard !banner.exists else { throw untested("a banner stood before the command: '\(banner.label)'") }
        try send()
        let sent = Date()
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'thread.step' AND label == %@", Self.line)).firstMatch
        let came = line.waitForExistence(timeout: 4)
        let after = Date().timeIntervalSince(sent)
        // Let the thread come to rest before it's read.
        pause(0.8)
        let frame = came && line.exists ? line.frame : .null, bar = pill.frame, box = (field.exists ? field : any("composer.pill")).frame, away = arrow.exists && arrow.isHittable
        still(part)
        let ended = banner.waitForExistence(timeout: 14), whole = Date().timeIntervalSince(sent)
        say("\(part) | the line \(came ? String(format: "after %.1f s, ", after) + words(frame) : "never came"), the bar \(words(bar)), the box \(words(box)), the arrow \(away ? "shows: the thread is up" : "doesn't show: the thread is at its end") | the banner \(ended ? String(format: "after %.1f s: '%@'", whole, banner.label) : "never came")")
        guard ended else { return XCTFail("\(part): 18 s after the command nothing says how it ended") }
        guard whole > 3 else { throw untested("\(part): the answer came after \(String(format: "%.1f", whole)) s, too soon for the line") }
        XCTAssertEqual(banner.label, Self.kept)
        XCTAssertFalse(away, "\(part): the thread isn't at its end after the command")
        guard came, !frame.isNull else { return XCTFail("\(part): the command waited \(String(format: "%.1f", whole)) s and the thread never said '\(Self.line)'") }
        XCTAssertGreaterThanOrEqual(frame.minY, bar.maxY, "\(part): the line is behind the bar")
        XCTAssertLessThanOrEqual(frame.maxY, box.minY, "\(part): the line is behind the message box")
        XCTAssertFalse(line.exists, "\(part): the line still stands after the answer")
    }

    func testTheWaitIsInSightFromTheBottom() throws {
        try openALongBotChat()
        defer { app.terminate() }
        try type("/title Weekend")
        guard !arrow.exists || !arrow.isHittable else { throw untested("bottom: the thread wasn't at its end before the command") }
        try sendAndRead("bottom")
    }

    func testTheWaitIsInSightFromFurtherUp() throws {
        try openALongBotChat()
        defer { app.terminate() }
        // Typed first: the keyboard coming up can take the thread to its end by itself. Send stays while the box has words.
        try type("/title Weekend")
        let window = app.windows.firstMatch
        for _ in 0..<3 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46)))
            pause(0.8)
        }
        pause(1)
        guard arrow.exists, arrow.isHittable else { throw untested("further up: the thread isn't up from its end before Send") }
        guard (field.value as? String) == "/title Weekend" else { throw untested("further up: the command isn't in the box any more") }
        still("further-up-before")
        try sendAndRead("further up")
    }
}
