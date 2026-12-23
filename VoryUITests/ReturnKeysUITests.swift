import XCTest

/// #816: Return with Option and Return with Shift, pressed as keys in a chat's composer over the mock (HERMES_E2E_URL,
/// HERMES_E2E_TOKEN, HERMES_E2E_BUNDLE), on the iPhone and the iPad, with "Return key sends" off and on:
/// - Option-Return with a reply running: the message stands in the queue once, the field is empty, and nothing was sent
///   or steered;
/// - Option-Return with none running: the message is sent once, and nothing is queued;
/// - Shift-Return, with a reply running and with none: the field has the same words and one line break after them, and
///   nothing went.
/// The field has a meaning of its own for both keys, a line break, so the unit tests, which call the composer's key
/// commands themselves, can't tell whether a key reaches them. These press the key.
///
/// A key that changes nothing in the field may never have reached the app: that ends the test as NOT TESTED, a failure,
/// never a pass. Each check prints "RETURNKEYS <case> <the setting> PASS ..." once it has been seen to hold.
@MainActor
final class ReturnKeysUITests: XCTestCase {
    private var app: XCUIApplication!
    /// A chat in the mock's list with messages of its own.
    private static let chat = "Rewrite the nightly export job"

    private struct NotTested: Error {}

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ line: String) {
        print("RETURNKEYS \(line)")
        XCTContext.runActivity(named: "RETURNKEYS \(line)") { _ in }
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.2)
        }
        return condition()
    }

    // MARK: What the screen says

    /// The open chat's field.
    private var field: XCUIElement { app.textViews.matching(identifier: "composer.text").firstMatch }
    /// What it holds; nothing when it isn't there (the bar at rest).
    private var held: String { field.exists ? (field.value as? String) ?? "" : "" }
    /// A reply's Stop: there while one runs and the field is empty.
    private var stop: XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Stop'")).firstMatch }
    /// How many messages wait in the queue: each has its own Steer.
    private var queued: Int { app.buttons.matching(identifier: "queue.steer").count }
    private var steered: Int { app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Steered'")).count }
    /// The thread's own messages with `words` in them, never the queue's.
    private func sent(_ words: String) -> Int {
        app.descendants(matching: .any).matching(identifier: "thread.row.user").allElementsBoundByIndex
            .filter { $0.exists && $0.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).count > 0 }.count
    }

    // MARK: Steps

    /// The app on Chats over the mock with the setting as given, the chat opened, its field focused and empty, and no
    /// reply running (one that an earlier test left ends by itself).
    private func openChat(returnSends: Bool) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-chat.returnSends", returnSends ? "YES" : "NO"]
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", Self.chat))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 40), "no chat rows")
        pause(2)
        let row = try XCTUnwrap(rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable }, "no row to tap")
        row.tap()
        XCTAssertTrue(app.focusComposer(timeout: 20).waitForExistence(timeout: 10), "no message bar")
        field.tap()
        pause(0.5)
        XCTAssertEqual(held, "", "the field isn't empty")
        XCTAssertTrue(waitUntil(60) { !self.stop.exists }, "a reply from before was still running after 60 s")
        XCTAssertEqual(queued, 0, "messages wait in the queue already")
    }

    /// Types `words` and returns what the field then holds.
    private func type(_ words: String) -> String {
        field.typeText(words)
        let now = held
        XCTAssertFalse(now.isEmpty, "the field took nothing of '\(words)'")
        return now
    }

    /// A message no other test sends. It starts "short link", so the reply it gets is the mock's short one.
    private func message() -> String { "short link \(Int.random(in: 10000...99999))" }

    /// The mock's long reply, this test's own, running; stopped again in a teardown.
    private func startReply() {
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        let words = type("long 90")
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no Send")
        // Send where it stands once the keyboard has settled: the same frame twice.
        var at = CGRect.null
        for _ in 0..<15 {
            let f = send.frame
            if f == at { break }
            at = f
            pause(0.2)
        }
        send.tap()
        XCTAssertTrue(waitUntil(5) { self.held != words }, "the send of '\(words)' didn't take")
        XCTAssertTrue(waitUntil(20) { self.stop.exists }, "the long reply didn't start (no Stop)")
        XCTAssertEqual(queued, 0, "'\(words)' was queued behind another reply")
    }

    private func stopReply() {
        guard let app, app.state == .runningForeground else { return }
        if !held.isEmpty { clear() }
        if stop.exists { stop.tap() }
        say("teardown: the reply \(waitUntil(15) { !self.stop.exists } ? "stopped" : "still showed Stop after 15 s")")
        app.terminate()
    }

    private func clear() {
        for _ in 0..<6 {
            let n = held.count
            if n == 0 { return }
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n))
        }
        XCTAssertEqual(held, "", "the field did not empty")
    }

    /// The key, pressed once, and what the field holds after it. When nothing changes in 5 s the same key goes once more
    /// under its other spelling (a line feed); if that changes nothing either, there is nothing to judge.
    private func press(_ flags: XCUIElement.KeyModifierFlags, _ name: String, over words: String) throws -> String {
        for (spelling, key) in [("return", XCUIKeyboardKey.return.rawValue), ("line feed", "\n")] {
            field.typeKey(key, modifierFlags: flags)
            if waitUntil(5, { self.held != words }) {
                let now = held
                say("\(name) (\(spelling)): the field went from '\(words)' to '\(now.replacingOccurrences(of: "\n", with: "\\n"))'")
                return now
            }
            say("\(name) (\(spelling)): the field still holds '\(words)'")
        }
        XCTFail("NOT TESTED: \(name) changed nothing in the field, so the key may never have reached the app")
        throw NotTested()
    }

    // MARK: Option-Return

    private func optionReturnQueues(returnSends: Bool) throws {
        try openChat(returnSends: returnSends)
        startReply()
        let words = type(message())
        let steersBefore = steered
        let now = try press(.option, "Option-Return, a reply running", over: words)
        XCTAssertEqual(now, "", now == words + "\n" ? "Option-Return added a line instead of queueing" : "Option-Return left words in the field")
        XCTAssertTrue(waitUntil(10) { self.queued > 0 }, "the words left the field and nothing is queued")
        pause(2)
        XCTAssertTrue(stop.exists, "the reply had ended, so there was nothing to queue behind")
        XCTAssertEqual(queued, 1, "not queued once")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", words)).firstMatch.exists, "the queue doesn't show the words")
        XCTAssertEqual(sent(words), 0, "the message was sent as well")
        XCTAssertEqual(steered, steersBefore, "the words were steered into the reply")
        XCTAssertEqual(held, "", "something was left in the field")
        say("option-running \(returnSends ? "on" : "off") PASS: queued once, not sent, not steered, the field empty")
    }

    func testOptionReturnQueuesBehindAReplyWithReturnKeySendsOff() throws { try optionReturnQueues(returnSends: false) }
    func testOptionReturnQueuesBehindAReplyWithReturnKeySendsOn() throws { try optionReturnQueues(returnSends: true) }

    private func optionReturnSends(returnSends: Bool) throws {
        try openChat(returnSends: returnSends)
        let words = type(message())
        let now = try press(.option, "Option-Return, no reply running", over: words)
        XCTAssertEqual(now, "", now == words + "\n" ? "Option-Return added a line instead of sending" : "Option-Return left words in the field")
        XCTAssertTrue(waitUntil(10) { self.sent(words) > 0 }, "the words left the field and weren't sent")
        pause(3)
        XCTAssertEqual(sent(words), 1, "not sent once")
        XCTAssertEqual(queued, 0, "the message was queued as well")
        XCTAssertEqual(held, "", "something was left in the field")
        say("option-idle \(returnSends ? "on" : "off") PASS: sent once, nothing queued, the field empty")
        app.terminate()
    }

    func testOptionReturnSendsOnceWithNoReplyAndReturnKeySendsOff() throws { try optionReturnSends(returnSends: false) }
    func testOptionReturnSendsOnceWithNoReplyAndReturnKeySendsOn() throws { try optionReturnSends(returnSends: true) }

    // MARK: Shift-Return

    private func shiftReturnAddsALine(running: Bool, returnSends: Bool) throws {
        let words = type(message())
        let steersBefore = steered
        let now = try press(.shift, "Shift-Return, \(running ? "a" : "no") reply running", over: words)
        XCTAssertEqual(now, words + "\n", now.isEmpty ? "Shift-Return sent, queued or steered the words" : "Shift-Return didn't add one line")
        pause(2)
        XCTAssertEqual(held, words + "\n", "the field changed after the line was added")
        XCTAssertEqual(sent(words), 0, "the message was sent")
        XCTAssertEqual(queued, 0, "the message was queued")
        XCTAssertEqual(steered, steersBefore, "the words were steered into the reply")
        clear()
        if running { XCTAssertTrue(waitUntil(5) { self.stop.exists }, "the reply had ended, so this wasn't seen with one running") }
        say("shift-\(running ? "running" : "idle") \(returnSends ? "on" : "off") PASS: one line added, nothing sent, queued or steered")
    }

    private func shiftReturnBothWays(returnSends: Bool) throws {
        try openChat(returnSends: returnSends)
        try shiftReturnAddsALine(running: false, returnSends: returnSends)
        startReply()
        try shiftReturnAddsALine(running: true, returnSends: returnSends)
    }

    func testShiftReturnAddsALineWithReturnKeySendsOff() throws { try shiftReturnBothWays(returnSends: false) }
    func testShiftReturnAddsALineWithReturnKeySendsOn() throws { try shiftReturnBothWays(returnSends: true) }
}
