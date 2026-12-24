import CoreGraphics
import Foundation
import UIKit
import XCTest

/// #818: the iPad's hardware keys in a chat, against the mock (HERMES_E2E_URL, HERMES_E2E_TOKEN, HERMES_E2E_BUNDLE), on an
/// iPad in its default window, which is wide: the Chats list beside the open chat. Skipped on any other device.
/// - Up and Down in a field holding a message typed, not recalled, that wraps onto several lines: the caret moves a line
///   (a letter typed after Up lands before the end, one typed after Down lands after it) and history does not replace the
///   words. An empty field still recalls the last message sent, and Down past it empties the field.
/// - A hardware Return while a turn runs steers the words into it. XCUITest's return key changes nothing in the
///   simulator (the arrows and Tab arrive), so when the field never reads empty, keeps the words and shows no banner, the
///   Return goes once more as a line feed, which the app takes as the hardware key. If that changes nothing either, the
///   test is skipped by name, never passed; a banner (a failed steer) fails it. Steer now, which shares the steer with the
///   Return, is checked in its own test. Both note what the field and the banner showed when the words stayed.
/// - Cmd-N opens a fresh chat. Cmd-Shift-P pins the open chat and a second press unpins it (the row's swipe says which).
/// - The accessibility audit on the root (the list, no chat open) and on the composer (words in it, then a turn running
///   with Steer now showing). A finding on what #818 touched fails: the field, Send, Steer now, and the root's hidden
///   shortcut buttons, which must not reach the audit at all. Every other finding is noted, and the two the composer's
///   own audit knows (#482's reasoning hit region, the 0x0 "Potentially inaccessible text") are noted as known.
/// Each test that starts the mock's long turn waits until no turn runs first and stops its own turn in a teardown.
/// Each test notes what it saw once its checks have passed (ARROWS, STEER, CMDN, PIN, AUDIT, TEARDOWN), so the log
/// shows each event happened, not only that nothing failed. Notes are XCTContext activities, so they reach xcodebuild's
/// log.
@MainActor
final class IPadHardwareKeysUITests: XCTestCase {
    private var app: XCUIApplication!
    /// A chat in the mock's list with messages of its own, not pinned there.
    private static let chat = "Rewrite the nightly export job"
    /// About 270 characters: several lines in the chat's column on any iPad.
    private static let wrapped = String(repeating: "the export job reads every row twice before it writes ", count: 5)

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private static func note(_ line: String) { XCTContext.runActivity(named: line) { _ in } }
    private func value(_ field: XCUIElement) -> String { (field.value as? String) ?? "" }

    // MARK: Setup

    /// The app on Chats with the mock, no chat restored.
    private func launch() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only: the hardware keys of #818") }
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light"]
        app.launch()
        XCTAssertTrue(row(Self.chat).waitForExistence(timeout: 40), "no chat rows")
        pause(2)
    }

    private func row(_ title: String) -> XCUIElement {
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", title))
        return rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable } ?? rows.firstMatch
    }

    /// Opens the chat from the list and returns its field, focused and empty (`DraftCheck`). The list must still be on screen
    /// beside the chat: the default iPad window is wide, and every key below is pressed with both columns showing.
    @discardableResult private func openChat() -> XCUIElement {
        row(Self.chat).tap()
        let field = app.focusComposer(timeout: 20)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no composer")
        XCTAssertTrue(row(Self.chat).exists && row(Self.chat).isHittable,
                      "the list isn't beside the open chat: the window isn't wide (\(app.windows.firstMatch.frame))")
        field.tap()
        pause(0.5)
        DraftCheck.opened(field, in: app)
        // Runs after the teardown that stops a turn and empties the field: the last one added runs first.
        addTeardownBlock { @MainActor [weak self] in
            guard let self else { return }
            DraftCheck.ended(self.app, in: self)
        }
        return field
    }

    private func clear(_ field: XCUIElement) {
        XCTAssertTrue(app.emptyComposer(field), "the field did not empty: '\(value(field))'")
    }

    /// Types `words`, taps Send, and waits for the field to empty. Returns the words as the field held them. The button
    /// must say Send: while a turn runs it keeps its id but queues ("Queue message").
    @discardableResult private func send(_ words: String, from field: XCUIElement) -> String {
        field.typeText(words)
        let held = value(field)
        XCTAssertFalse(held.isEmpty, "the field took nothing of '\(words)'")
        let sendButton = app.buttons.matching(identifier: "composer.send").firstMatch
        XCTAssertTrue(sendButton.waitForExistence(timeout: 5), "no Send")
        XCTAssertEqual(sendButton.label, "Send", "a turn is running: '\(held)' would be queued, not sent")
        sendButton.tap()
        let left = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", held), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [left], timeout: 5), .completed, "the send of '\(held)' didn't take")
        return held
    }

    /// The thread's user rows (the open chat's own messages).
    private var userRows: Int { app.descendants(matching: .any).matching(identifier: "thread.row.user").count }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.25)
        }
        return condition()
    }

    /// After an input that should steer, the field read as often as the runner can for `timeout`: whether it read empty
    /// at any read (the composer empties it before the steer goes out, and puts the words back when the steer fails),
    /// what it holds at the end, and the chat's banner if one shows (a failed steer is said there). A clear shorter than
    /// one read can still be missed, so "never read empty" is what was seen, not proof the input didn't land.
    private func watchField(_ field: XCUIElement, for timeout: TimeInterval = 3) -> (emptied: Bool, now: String, banner: String) {
        var emptied = false
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if value(field).isEmpty { emptied = true }
            pause(0.05)
        } while Date() < end
        let now = value(field)
        let banner = app.staticTexts.matching(identifier: "chat.banner").firstMatch
        return (emptied || now.isEmpty, now, banner.exists ? banner.label : "")
    }

    private static func said(_ seen: (emptied: Bool, now: String, banner: String)) -> String {
        "the field \(seen.emptied ? "read empty, then" : "never read empty and") holds '\(seen.now)'; banner '\(seen.banner)'"
    }

    /// The reply's Stop: shown while a turn runs and the field is empty.
    private var stopButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Stop'")).firstMatch }

    /// The mock's long turn (about 30 s of streaming), this test's own. The mock runs each turn as its own task and
    /// hands a running one back when the chat is opened again, so a turn an earlier test left can still be running
    /// here: first wait (40 s at most) until none runs. The send must not queue, and Stop must then show. A teardown
    /// stops the turn, so it doesn't run on into the next test. The field must be empty.
    private func startLongTurn(from field: XCUIElement) {
        XCTAssertEqual(value(field), "", "the field isn't empty before the long turn")
        XCTAssertTrue(waitUntil(40) { !self.stopButton.exists }, "a turn from before was still running after 40 s")
        addTeardownBlock { @MainActor [weak self] in self?.stopTurn() }
        send("long 30", from: field)
        pause(1)
        XCTAssertFalse(app.buttons.matching(identifier: "queue.steer").firstMatch.exists, "'long 30' was queued behind another turn")
        XCTAssertTrue(stopButton.waitForExistence(timeout: 20), "the long turn didn't start (no Stop)")
    }

    /// Teardown: the field emptied, then Stop (the mock takes it as an interrupt), and its going waited for.
    private func stopTurn() {
        guard let app, app.state == .runningForeground else { return }
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        if field.exists { field.tap(); clear(field) }
        let tapped = stopButton.exists
        if tapped { stopButton.tap() }
        let gone = waitUntil(10) { !self.stopButton.exists }
        Self.note("TEARDOWN \(tapped ? "Stop tapped" : "no Stop showing"); the long turn \(gone ? "stopped" : "still showed Stop after 10 s")")
    }

    /// The row's leading swipe: its actions, as labels, then closed again by a tap on the row.
    private func swipeActions(_ title: String) -> [String] {
        row(title).swipeRight()
        XCTAssertTrue(app.buttons["Archive"].firstMatch.waitForExistence(timeout: 5), "the swipe did not open")
        let found = ["Pin", "Unpin", "Archive"].filter { app.buttons[$0].firstMatch.exists }
        row(title).tap()
        pause(1)
        return found
    }

    /// A steer row with `words` in the thread, and the words back in history: Up on the empty field recalls them.
    private func assertSteered(_ words: String, field: XCUIElement) {
        let steered = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Steered'")).firstMatch
        XCTAssertTrue(steered.waitForExistence(timeout: 5), "no steer row")
        XCTAssertTrue(app.staticTexts.allElementsBoundByIndex.contains { $0.exists && $0.label == words }, "the steer row lacks its words")
        XCTAssertFalse(app.buttons.matching(identifier: "queue.steer").firstMatch.exists, "the words were queued as well")
        field.tap()
        field.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil(3) { self.value(field) == words }, "Up didn't recall the steered words: '\(value(field))'")
        Self.note("STEER steered '\(words)': a steer row, nothing queued, and Up recalled it")
        clear(field)
    }

    // MARK: Arrows

    func testArrowsMoveTheCaretInATypedMessageAndRecallInAnEmptyField() throws {
        try launch()
        let field = openChat()
        let emptyHeight = field.frame.height
        // The short turn: seen running (Stop) or answered (a new reply row) first, then ended. Stop being absent alone
        // also holds before the app has marked the turn running.
        let replies = app.descendants(matching: .any).matching(identifier: "thread.row.reply")
        let repliesBefore = replies.count
        let sent = send("short link one", from: field)
        XCTAssertTrue(waitUntil(10) { self.stopButton.exists || replies.count > repliesBefore }, "the short turn never showed")
        XCTAssertTrue(waitUntil(30) { !self.stopButton.exists }, "the short turn didn't end")
        field.tap()

        field.typeText(Self.wrapped)
        let typed = value(field)
        Self.note("ARROWS typed \(typed.count) characters, field \(field.frame) (empty \(emptyHeight) pt high)")
        XCTAssertGreaterThan(field.frame.height, emptyHeight + 20, "the message didn't wrap onto more lines")

        // Up: the caret goes up a line; history keeps out of a message the person typed.
        field.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        pause(0.5)
        XCTAssertEqual(value(field), typed, "Up replaced the typed message")
        field.typeText("Q")
        let afterUp = value(field)
        XCTAssertEqual(afterUp.count, typed.count + 1, "Up then Q: '\(afterUp)'")
        XCTAssertFalse(afterUp.hasSuffix("Q"), "Up didn't move the caret: Q went at the end")
        let qAt = try XCTUnwrap(afterUp.firstIndex(of: "Q"))
        let q = afterUp.distance(from: afterUp.startIndex, to: qAt)

        // Down: back down a line, after where Q went.
        field.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        pause(0.5)
        field.typeText("Z")
        let afterDown = value(field)
        let zAt = try XCTUnwrap(afterDown.firstIndex(of: "Z"))
        let z = afterDown.distance(from: afterDown.startIndex, to: zAt)
        Self.note("ARROWS Q at \(q), Z at \(z) of \(afterDown.count)")
        XCTAssertGreaterThan(z, q + 1, "Down didn't move the caret down a line")

        // An empty field still recalls, and Down past the newest entry empties it. Up first, so that the field is emptied with
        // the caret in the middle of the words on any iPad (EMPTYFIELD in the log).
        field.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        pause(0.5)
        XCTAssertEqual(value(field), afterDown, "Up replaced the typed message")
        clear(field)
        field.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil(3) { self.value(field) == sent }, "Up in an empty field didn't recall '\(sent)': '\(value(field))'")
        field.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(waitUntil(3) { self.value(field).isEmpty }, "Down past the newest entry didn't empty the field")
        Self.note("ARROWS recall: Up in the empty field gave '\(sent)', Down past it emptied the field")
    }

    // MARK: Steer

    func testHardwareReturnSteersWhileATurnRuns() throws {
        try launch()
        let field = openChat()
        startLongTurn(from: field)
        let words = "steer by return"
        field.tap()
        field.typeText(words)
        let held = value(field)
        XCTAssertTrue(app.buttons["Steer now"].waitForExistence(timeout: 5), "no Steer now: the turn isn't running")
        var seen = (emptied: false, now: held, banner: "")
        // Only a field that never read empty, still holds the words and shows no banner is untouched: a steer that failed
        // says so in the banner, and that is a failure, not a skip.
        var untouched: Bool { !seen.emptied && seen.now == held && seen.banner.isEmpty }
        for (spelling, key) in [("return", XCUIKeyboardKey.return.rawValue), ("line feed", "\n")] where untouched {
            field.typeKey(key, modifierFlags: [])
            seen = watchField(field)
            Self.note("STEER the hardware Return (\(spelling)): \(Self.said(seen))")
        }
        if untouched {
            Self.note("STEER the hardware Return changed nothing: not covered by this run")
            throw XCTSkip("after the hardware Return \(Self.said(seen)): the Return may not have reached the app")
        }
        XCTAssertEqual(seen.now, "", "a hardware Return during a turn didn't steer: \(Self.said(seen))")
        assertSteered(held, field: field)
    }

    func testSteerNowSteersWhileATurnRuns() throws {
        try launch()
        let field = openChat()
        startLongTurn(from: field)
        field.tap()
        field.typeText("steer by button")
        let held = value(field)
        let steerNow = app.buttons["Steer now"]
        XCTAssertTrue(steerNow.waitForExistence(timeout: 5), "no Steer now: the turn isn't running")
        Self.note("STEER Steer now at \(steerNow.frame)")
        steerNow.tap()
        let seen = watchField(field)
        if !seen.now.isEmpty { Self.note("STEER Steer now left words: \(Self.said(seen))") }
        XCTAssertTrue(seen.now.isEmpty, "Steer now left the words in the field: \(Self.said(seen))")
        assertSteered(held, field: field)
    }

    // MARK: Shortcuts

    func testCommandNOpensAFreshChat() throws {
        try launch()
        let field = openChat()
        XCTAssertTrue(waitUntil(10) { self.userRows > 0 }, "the chat showed none of its messages")
        let before = userRows
        field.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(waitUntil(10) { self.userRows == 0 }, "Cmd-N didn't open a fresh chat (\(userRows) messages still shown)")
        let fresh = app.focusComposer(timeout: 10)
        XCTAssertTrue(fresh.exists, "no composer in the fresh chat")
        XCTAssertEqual(value(fresh), "", "the fresh chat's field isn't empty")
        XCTAssertTrue(row(Self.chat).exists, "the list went with Cmd-N")
        Self.note("CMDN a fresh chat: \(before) messages before Cmd-N, \(userRows) after, its field empty, the list still there")
    }

    func testCommandShiftPPinsAndUnpinsTheOpenChat() throws {
        try launch()
        XCTAssertTrue(swipeActions(Self.chat).contains("Pin"), "the chat is pinned already")
        let field = openChat()
        field.typeKey("p", modifierFlags: [.command, .shift])
        pause(3)
        let pinned = swipeActions(Self.chat)
        Self.note("PIN after the first Cmd-Shift-P: \(pinned)")
        XCTAssertTrue(pinned.contains("Unpin"), "Cmd-Shift-P didn't pin the open chat: \(pinned)")
        field.tap()
        pause(0.5)
        field.typeKey("p", modifierFlags: [.command, .shift])
        pause(3)
        let unpinned = swipeActions(Self.chat)
        Self.note("PIN after the second Cmd-Shift-P: \(unpinned)")
        XCTAssertTrue(unpinned.contains("Pin"), "a second Cmd-Shift-P didn't unpin it: \(unpinned)")
    }

    // MARK: Audit

    /// The audit, with a finding on `own` failing and every other noted. Returns how many findings there were.
    @discardableResult private func audit(_ when: String, own: @escaping (String, String, CGRect) -> Bool) throws -> Int {
        var issues = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            issues += 1
            let id = issue.element?.identifier ?? "", label = issue.element?.label ?? "", frame = issue.element?.frame ?? .zero
            if own(id, label, frame) {
                Self.note("AUDIT \(when) FAIL \(issue.auditType) '\(id)' '\(label)' \(frame) \(issue.compactDescription)")
                return false
            }
            let known = (issue.auditType == .hitRegion && ["Show reasoning", "Hide reasoning"].contains(label))
                || (issue.compactDescription == "Potentially inaccessible text" && frame == .zero && label.isEmpty)
            Self.note("AUDIT \(when) \(known ? "known" : "noted") \(issue.auditType) '\(id)' '\(label)' \(frame) \(issue.compactDescription)")
            return true
        }
        Self.note("AUDIT \(when) done, \(issues) findings")
        return issues
    }

    func testTheRootPassesTheAudit() throws {
        try launch()
        // The hidden shortcut buttons are zero-sized and hidden from accessibility: any finding naming them fails, as
        // does a "New Chat" with no size (the hidden one leaking out).
        try audit("root") { _, label, frame in
            label == "Pin or Unpin Chat" || (label == "New Chat" && (frame.width < 1 || frame.height < 1))
        }
    }

    func testTheComposerPassesTheAudit() throws {
        try launch()
        let field = openChat()
        let own: (String, String, CGRect) -> Bool = { id, label, _ in
            ["composer.text", "composer.send"].contains(id) || label == "Steer now"
        }
        field.typeText("audit words")
        pause(1)
        try audit("composer with words", own: own)
        clear(field)
        startLongTurn(from: field)
        field.tap()
        field.typeText("audit steer words")
        XCTAssertTrue(app.buttons["Steer now"].waitForExistence(timeout: 5), "no Steer now: the turn isn't running")
        pause(1)
        try audit("composer during a turn", own: own)
    }
}
