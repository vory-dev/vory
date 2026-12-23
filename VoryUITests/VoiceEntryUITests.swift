import XCTest

/// Voice mode from the Chats page's mic circle (#237): a fresh chat opens with the voice screen
/// over it, the stand-in microphone speaks and its words show in the transcript, the bot's reply
/// shows in full (#235), and End leaves the person in that chat. Then the New Message sheet's
/// + panel offers Voice mode and its mic button (#236). Skipped unless HERMES_E2E_URL /
/// HERMES_E2E_TOKEN are set (the mock gateway) on a simulator that has allowed the microphone.
@MainActor
final class VoiceEntryUITests: XCTestCase {
    private var app: XCUIApplication!
    private lazy var shotDir: URL = {
        let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hermes-chat-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    override func setUp() async throws {
        continueAfterFailure = false
        // The mic circle is a setting now (Settings › Appearance › Voice button): pinned on.
        let args = ["-launchTab", "chats", "-vory-voice-fake-input", "-tabBar.showVoice", "YES"]
        // With a demo copy named and the mock's address, start the copy on the mock as the other tests do;
        // otherwise the app under test, as before.
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"] ?? ""
        if !bundle.isEmpty, let mock = env {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", mock.0, mock.1, "Workshop", "-companionPromptShown", "YES"] + args
        } else {
            app = XCUIApplication()
            app.launchArguments = args
        }
        app.launch()
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        try? s.pngRepresentation.write(to: shotDir.appendingPathComponent("\(name).png"))
        print("CHAT-SHOT \(shotDir.appendingPathComponent("\(name).png").path)")
    }

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    /// The hittable one among duplicates (every tab page is mounted; only the front one can be tapped).
    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let e = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return e }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return nil
    }

    /// Holds New Chat to open the New Message sheet directly (custom bars) or through the compose menu
    /// ("New chat with options…") under stock bars.
    private func openNewMessageSheet(timeout: TimeInterval = 15) -> XCUIElement? {
        guard let compose = hittable(app.buttons.matching(identifier: "chats.new"), timeout: timeout) else { return nil }
        compose.press(forDuration: 0.8)
        let options = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with options'")).firstMatch
        if options.waitForExistence(timeout: 2), options.isHittable { options.tap() }
        let to = app.textFields["Bot name"].firstMatch
        return to.waitForExistence(timeout: 10) ? to : nil
    }

    func testMicCircleStartsAVoiceChatWithATranscriptAndTheSheetOffersVoice() throws {
        guard env != nil else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        shot("voice-entry-bar")
        guard app.openVoiceFromComposeMenu(timeout: 30) else { return XCTFail("could not start Voice mode from Chats bar") }

        // The voice screen is over the new chat.
        let end = app.buttons["End voice mode"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 20), "the voice screen did not open")
        // The stand-in mic says its line; the words land in the transcript as the person's (on
        // a simulator the device's transcriber has no model, so they are the mock's transcript).
        shot("voice-entry-screen")
        let heard = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'You said:'")).firstMatch
        if !heard.waitForExistence(timeout: 40) {
            shot("voice-entry-missing")
            print("VOICE-LABELS " + app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | "))
            XCTFail("the person's words are not in the transcript")
        }
        // The bot's reply, in full, as its own line.
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Bot said:'")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 60), "the bot's words are not in the transcript")
        shot("voice-entry-transcript")
        end.tap()

        // Ending leaves the person in the chat, not on the list: its header, and at the bottom its
        // composer or, when the bot's turn has come to a question (the mock's scripted turn ends
        // at an approval), the card that takes the composer's place.
        XCTAssertTrue(leftInTheChat(), "not left in the chat")
        shot("voice-entry-chat-after")
        let back = try XCTUnwrap(app.appBack(timeout: 5), "no Back button")
        back.tap()

        // The New Message sheet (the compose button held): the + panel and the mic.
        let to = try XCTUnwrap(openNewMessageSheet(timeout: 15), "the New Message sheet did not open")
        // Return in the empty To: field takes the first bot listed.
        to.tap()
        to.typeText("\n")
        let attach = app.buttons["newchat.attach"].firstMatch
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        XCTAssertTrue(attach.isEnabled, "no bot was chosen, so the + button stayed off")
        XCTAssertTrue(app.buttons["newchat.voice"].firstMatch.exists, "no mic in the empty message")
        attach.tap()
        XCTAssertTrue(app.buttons["attach.voice-mode"].firstMatch.waitForExistence(timeout: 5), "no Voice mode row in the + panel")
        XCTAssertFalse(app.buttons["attach.message-history"].firstMatch.isEnabled, "Message History should be greyed before a chat exists")
        shot("voice-entry-sheet-panel")
    }

    /// The New Message composer's one slot (#27, 2026-10-13): the mic while nothing is
    /// written, the send arrow once there are words, the mic again when they are cleared; the mic
    /// starts voice mode with the bot chosen.
    func testNewMessageMicBecomesSendAndBack() throws {
        guard env != nil else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        let to = try XCTUnwrap(openNewMessageSheet(timeout: 30), "the New Message sheet did not open")
        // Return in the empty To: field takes the first bot listed.
        to.tap()
        to.typeText("\n")
        let mic = app.buttons["newchat.voice"].firstMatch
        let send = app.buttons["newchat.send"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 5), "no mic in the empty message")
        XCTAssertFalse(send.exists, "a send arrow with nothing written")
        let field = app.textViews["newchat.text"].firstMatch
        field.tap()
        field.typeText("hello")
        XCTAssertTrue(send.waitForExistence(timeout: 3), "no send arrow once there are words")
        XCTAssertFalse(mic.exists, "the mic stayed beside the words")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        XCTAssertTrue(mic.waitForExistence(timeout: 3), "the mic did not come back when the words were cleared")
        XCTAssertFalse(send.exists, "the send arrow stayed with nothing written")
        shot("newmessage-mic")
        mic.tap()
        let end = app.buttons["End voice mode"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 20), "the mic did not start voice mode")
        end.tap()
    }

    /// In a chat: its Back button on screen, and its composer or a waiting card at the bottom.
    private func leftInTheChat(timeout: TimeInterval = 15) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let back = app.appBack(timeout: 0) != nil
            let composer = app.descendants(matching: .any).matching(identifier: "composer.text").firstMatch.exists
            let card = app.staticTexts["Approval needed"].exists || app.buttons["Deny"].exists
            if back && (composer || card) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return false
    }
}
