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
    private func openChat(returnSends: Bool, _ extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-chat.returnSends", returnSends ? "YES" : "NO"] + extra
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", Self.chat))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 40), "no chat rows")
        pause(2)
        let row = try XCTUnwrap(rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable }, "no row to tap")
        row.tap()
        XCTAssertTrue(app.focusComposer(timeout: 20).waitForExistence(timeout: 10), "no message bar")
        field.tap()
        pause(0.5)
        DraftCheck.opened(field, in: app)
        noteTheEnd()
        XCTAssertEqual(held, "", "the field isn't empty")
        XCTAssertTrue(waitUntil(60) { !self.stop.exists }, "a reply from before was still running after 60 s")
        XCTAssertEqual(queued, 0, "messages wait in the queue already")
    }

    /// What the field holds at the end, for the next test (`DraftCheck`). The last teardown added runs first, so a test whose
    /// teardown closes the app asks again after adding that one, and the field is read while the app still runs.
    private func noteTheEnd() {
        addTeardownBlock { @MainActor [weak self] in
            guard let self else { return }
            DraftCheck.ended(self.app, in: self)
        }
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
        noteTheEnd()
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
        // Past the half second in which Stop ignores a tap (`SecondTapRule`).
        pause(0.6)
    }

    private func stopReply() {
        guard let app, app.state == .runningForeground else { return }
        if !held.isEmpty { clear() }
        // More than once: soon after Send a tap on Stop does nothing.
        for _ in 0..<4 where stop.exists { stop.tap(); _ = waitUntil(4) { !self.stop.exists } }
        say("teardown: the reply \(waitUntil(15) { !self.stop.exists } ? "stopped" : "still showed Stop after 15 s")")
        app.terminate()
    }

    private func clear() {
        XCTAssertTrue(app.emptyComposer(field), "the field did not empty: '\(held)'")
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
        DraftCheck.ended(app, in: self)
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

    // MARK: The touch area of Stop and Send: 44 pt round a 28 pt circle

    /// A tap `dx`, `dy` from the middle of a button that stands still (the same frame twice). Returns where it stood.
    /// 17 pt from the middle is 3 pt off the circle.
    private func tap(_ button: XCUIElement, dx: Double, dy: Double) -> CGRect {
        var at = CGRect.null
        for _ in 0..<15 {
            let now = button.frame
            if now == at { break }
            at = now
            pause(0.2)
        }
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: at.midX + dx, dy: at.midY + dy)).tap()
        return at
    }

    private func tapStop(_ place: String, dx: Double, dy: Double) {
        let at = tap(stop, dx: dx, dy: dy)
        XCTAssertTrue(waitUntil(5) { !self.stop.exists }, "\(place): the tap didn't stop the reply; Stop at \(at)")
        say("stop, \(place) PASS: the reply stopped; Stop was at \(at)")
    }

    /// Above Stop's circle on the card. The tap on its middle first shows that Stop works here.
    func testStopOnTheCardTakesATapBesideItsCircle() throws {
        try openChat(returnSends: false)
        startReply()
        tapStop("card, its middle", dx: 0, dy: 0)
        startReply()
        tapStop("card, above it", dx: 0, dy: -17)
    }

    /// Beside Stop's circle, towards the mic, on the bar at rest.
    func testStopOnTheBarTakesATapBesideItsCircle() throws {
        try openChat(returnSends: false)
        startReply()
        // A tap in the blank beside a message of your own puts the keyboard away, and the bar is at rest.
        let row = app.descendants(matching: .any).matching(identifier: "thread.row.user").allElementsBoundByIndex.last { $0.exists && $0.isHittable }
        try XCTUnwrap(row, "NOT TESTED: no message of your own on screen").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 8, dy: 0)).tap()
        let pill = app.descendants(matching: .any).matching(identifier: "composer.pill").firstMatch
        guard waitUntil(5, { pill.exists }), stop.exists else { XCTFail("NOT TESTED: no bar at rest with Stop on it"); throw NotTested() }
        tapStop("bar, towards the mic", dx: -17, dy: 0)
    }

    /// Above Send's circle on the card: the message goes, once.
    func testSendTakesATapBesideItsCircle() throws {
        try openChat(returnSends: false)
        let words = type(message())
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no Send")
        let at = tap(send, dx: 0, dy: -17)
        XCTAssertTrue(waitUntil(10) { self.sent(words) > 0 }, "card, above it: the tap didn't send; Send at \(at)")
        pause(2)
        XCTAssertEqual(sent(words), 1, "not sent once")
        say("send, card, above it PASS: sent once; Send was at \(at)")
        app.terminate()
    }

    // MARK: A quick second tap on Send

    /// How many taps the app held back; nil in a build that doesn't count them.
    private var heldTaps: String? {
        let e = app.descendants(matching: .any).matching(identifier: "debug.heldTaps").firstMatch
        return e.exists ? e.value as? String : nil
    }

    private func requireHeld(_ n: String, _ what: String) throws {
        guard heldTaps == n else {
            XCTFail("NOT TESTED: \(what): the app counts \(heldTaps ?? "no") held taps, not \(n)")
            throw NotTested()
        }
    }

    /// The app's half second is 12 s here, so a test's own taps fall inside it. After Return, Stop works at once. After a
    /// tap on Send it ignores a tap, and the first one past the 12 s ends the reply.
    func testStopIgnoresATapSoonAfterSend() throws {
        try openChat(returnSends: true, ["-vory-second-tap-moment", "12"])
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        _ = type("long 90")
        field.typeText("\n")
        XCTAssertTrue(waitUntil(20) { self.stop.exists }, "NOT TESTED: Return didn't start the long reply (no Stop)")
        stop.tap()
        XCTAssertTrue(waitUntil(5) { !self.stop.exists }, "after Return: the tap on Stop didn't end the reply")
        say("stop, after Return PASS: the first tap ended the reply")

        let before = Date()
        startReply()
        guard Date().timeIntervalSince(before) < 10 else { XCTFail("NOT TESTED: the reply took too long to start"); throw NotTested() }
        let started = Date()
        stop.tap()
        XCTAssertFalse(waitUntil(4) { !self.stop.exists }, "soon after Send: the tap on Stop ended the reply")
        try requireHeld("1", "the tap soon after Send")
        XCTAssertTrue(stop.isEnabled, "Stop is dimmed")
        say("stop, soon after Send PASS: the reply runs on")

        pause(max(0, 12.5 - Date().timeIntervalSince(started)))
        XCTAssertTrue(stop.exists, "NOT TESTED: the reply ended by itself")
        stop.tap()
        XCTAssertTrue(waitUntil(5) { !self.stop.exists }, "past the moment: the tap on Stop didn't end the reply")
        try requireHeld("1", "the tap past the moment")
        say("stop, past the moment PASS: the tap ended the reply")
    }

    // MARK: Stop in Send's place, with no tap on Send

    /// Asks the mock for `path`. False when it refuses.
    private func mock(_ path: String) -> Bool {
        final class Answer: @unchecked Sendable { var ok = false }
        guard let url = URL(string: (ProcessInfo.processInfo.environment["HERMES_E2E_URL"] ?? "") + path) else { return false }
        let answer = Answer(), done = expectation(description: path)
        URLSession.shared.dataTask(with: url) { _, response, _ in
            answer.ok = (response as? HTTPURLResponse)?.statusCode == 200
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return answer.ok
    }

    private func notTested(_ why: String) -> NotTested { XCTFail("NOT TESTED: \(why)"); return NotTested() }

    /// The mock answers one kind of call 15 s late until the test ends: `slow-upload` or `slow-resume`.
    private func slow(_ mode: String) throws {
        addTeardownBlock { @MainActor [weak self] in _ = self?.mock("/mock/fault?mode=none") }
        guard mock("/mock/fault?mode=\(mode)&count=15") else { throw notTested("the mock doesn't know \(mode)") }
    }

    /// Send has just been tapped and is gray until the mock's 15 s are over; then Stop stands there. The 12 s that count from
    /// the tap are over by then too, so only Stop's coming can hold the next tap back.
    private func stopWaitsAfterAGraySend(_ what: String, tapped: Date) throws {
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        guard waitUntil(5, { send.exists && !send.isEnabled }) else { throw notTested("\(what): Send isn't gray") }
        let came = waitUntil(30) { self.stop.exists }, now = Date(), after = now.timeIntervalSince(tapped)
        guard came, after > 13 else { throw notTested("\(what): Stop \(came ? "came" : "wasn't there") \(after) s after the tap on Send") }
        try stopWaits(what, since: now)
    }

    /// Stop has just come, at `came`. In the 12 s after that a tap does nothing; the first one past them ends the reply.
    private func stopWaits(_ what: String, since came: Date) throws {
        stop.tap()
        XCTAssertFalse(waitUntil(4) { !self.stop.exists }, "\(what): the tap on Stop ended the reply")
        let took = Date().timeIntervalSince(came)
        guard took < 11 else { throw notTested("\(what): the tap came too late, \(took) s with the 4 s after it") }
        try requireHeld("1", what)
        pause(max(0, 12.5 - Date().timeIntervalSince(came)))
        guard stop.exists else { throw notTested("\(what): the reply ended by itself") }
        stop.tap()
        XCTAssertTrue(waitUntil(5) { !self.stop.exists }, "\(what), past the moment: the tap on Stop didn't end the reply")
        try requireHeld("1", "\(what), the tap past the moment")
        say("stop, \(what) PASS: one tap held back, the next ended the reply")
    }

    /// A file stands in the bar and nothing is written, so Send is there. A turn begins on another device, and Stop takes its
    /// place: a tap that was meant for Send leaves that reply running.
    func testStopIgnoresATapSoonAfterATurnElsewhere() throws {
        try openChat(returnSends: false, ["-vory-second-tap-moment", "12", "-vory-test-stage", "notes.pdf"])
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        guard send.waitForExistence(timeout: 10), send.isEnabled, held.isEmpty, !stop.exists else {
            throw notTested("no Send to tap with a file in the bar and nothing written")
        }
        guard mock("/mock/start-turn?session=nightly+export&prompt=long+90"), waitUntil(10, { self.stop.exists }) else {
            throw notTested("no turn began elsewhere")
        }
        try stopWaits("after a turn elsewhere", since: Date())
    }

    /// A message's own file goes up for 15 s.
    func testStopIgnoresATapSoonAfterAnUpload() throws {
        try openChat(returnSends: false, ["-vory-second-tap-moment", "12", "-vory-test-stage", "notes.pdf"])
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        try slow("slow-upload")
        _ = type("long 90")
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no Send")
        send.tap()
        try stopWaitsAfterAGraySend("after an upload", tapped: Date())
    }

    /// An edit's answer takes 15 s. Its words stay in the field until then.
    func testStopIgnoresATapSoonAfterAnEdit() throws {
        try openChat(returnSends: false, ["-vory-second-tap-moment", "12"])
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        let words = type(message()), send = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no Send")
        send.tap()
        guard waitUntil(10, { self.sent(words) > 0 }) else { throw notTested("the message to edit wasn't sent") }
        pause(2)
        guard waitUntil(60, { !self.stop.exists }) else { throw notTested("the reply to the message to edit never ended") }
        let bubble = app.staticTexts.matching(NSPredicate(format: "label == %@", words)).allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(bubble, "NOT TESTED: the message to edit isn't on screen").press(forDuration: 1.2)
        let edit = app.buttons["Edit & resend"].firstMatch
        guard edit.waitForExistence(timeout: 5) else { throw notTested("the message offers no Edit & resend") }
        edit.tap()
        guard waitUntil(5, { self.held == words }) else { throw notTested("the field holds '\(held)', not the message to edit") }
        field.tap()
        clear()
        _ = type("long 90")
        guard send.label == "Send edited message", send.isEnabled else { throw notTested("no Send for the edit, but '\(send.label)'") }
        try slow("slow-resume")
        send.tap()
        try stopWaitsAfterAGraySend("after an edit", tapped: Date())
    }

    /// Two taps on Send in one gesture, with the app's real half second.
    func testADoubleTapOnSendLeavesTheReplyRunning() throws {
        try openChat(returnSends: false, ["-vory-held-taps"])
        addTeardownBlock { @MainActor [weak self] in self?.stopReply() }
        let words = type("long 90 \(Int.random(in: 10000...99999))")
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no Send")
        var at = CGRect.null
        for _ in 0..<15 {
            let now = send.frame
            if now == at { break }
            at = now
            pause(0.2)
        }
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: at.midX, dy: at.midY)).doubleTap()
        XCTAssertTrue(waitUntil(10) { self.sent(words) > 0 }, "NOT TESTED: the double tap didn't send")
        XCTAssertEqual(sent(words), 1, "not sent once")
        XCTAssertEqual(queued, 0, "sent a second time, into the queue")
        _ = waitUntil(10) { self.stop.exists }
        pause(3)
        XCTAssertTrue(stop.exists, "the second tap stopped the reply (or it never started)")
        try requireHeld("1", "the second tap")
        say("double tap on Send PASS: sent once, one tap held back, the reply runs")
        stop.tap()
        XCTAssertTrue(waitUntil(5) { !self.stop.exists }, "the tap on Stop didn't end the reply")
    }
}
