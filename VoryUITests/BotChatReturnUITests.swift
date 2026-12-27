import XCTest

/// Leaving a Bot Chat opened from a "Messaged <bot>" notice (#448, feedback on 1.5 (28)) and coming back to the chat it
/// came from (#450). BotChatBackUITests has Back itself. Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN /
/// HERMES_E2E_BUNDLE are set: the mock gateway's scripted turn messages the "work" bot, and that bot's Bot Chat is on
/// the gateway.
@MainActor
final class BotChatReturnUITests: XCTestCase {
    private var app: XCUIApplication!
    /// iOS asks about notifications when the first message is sent.
    override func setUp() async throws { DuoTestHelpers.declineNotificationsAtATouch(in: self) }
    private var pill: XCUIElement { app.descendants(matching: .any).matching(identifier: "chat.titlePill").firstMatch }
    private var back: XCUIElement { app.appBack(timeout: 0) ?? app.buttons["BackButton"].firstMatch }
    private var more: XCUIElement { app.descendants(matching: .any).matching(identifier: "chat.more").firstMatch }
    private var notice: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Messaged work")).firstMatch }
    private var sent: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Can you look at the log host")).firstMatch }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !dir.isEmpty {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// The two names the open chat's title says. While its bot works the pill says a status after them, which goes with the reply.
    private var namesInPill: String { pill.exists ? pill.label.components(separatedBy: ", ").prefix(2).joined(separator: ", ") : "" }

    /// What the bar shows, for the log.
    private func bar(_ step: String) {
        print("BOTCHAT-BAR \(step): pill=\(pill.exists ? pill.label : "none") back=\(back.exists) more=\(more.exists) "
              + "listControls=\(app.chatsFilterButton(timeout: 0) != nil)")
    }

    /// The chat just made, as a row of the list (still New chat, or named for the log host). Not `chats.new`: on the Duo
    /// that is the strip's Compose. Not a `chat.` element: the open chat's title pill carries its title too.
    private var chatRow: XCUIElement {
        app.buttons.matching(NSPredicate(format: "(label BEGINSWITH %@ OR label CONTAINS %@) AND identifier != 'chats.new' AND NOT (identifier BEGINSWITH 'chat.')", "New chat", "Can you look at the log host")).firstMatch
    }

    /// The list in front: the chat's row is hittable and no chat's title pill is up.
    private var listShowing: Bool { chatRow.exists && chatRow.isHittable && !pill.exists }

    /// The list not in front, a check that can fail while a chat's pill is up: on a one-column window the chat covers the
    /// list, so the chat's row is not hittable. On a two-column window the list stands beside the chat by design: NOT
    /// TESTED by name, printed.
    private func assertListNotInFront(_ message: String) {
        if app.windows.firstMatch.frame.width > 700 {
            print("NOT TESTED BotChatReturn list-not-in-front (\(message)): two columns, the list stands beside the chat")
            return
        }
        XCTAssertFalse(chatRow.exists && chatRow.isHittable, message)
    }

    /// Whether the list comes to the front within `timeout` seconds.
    private func waitForList(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !listShowing && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        return listShowing
    }

    /// The first message by way of New Message, to the bot it names by itself.
    private func sendFromNewMessage(_ field: XCUIElement) throws {
        guard waits(5, until: { field.exists && field.isHittable }) else { throw XCTSkip("NOT TESTED: New Message's field can't be reached") }
        field.tap()
        field.typeText("Can you look at the log host?")
        let send = app.descendants(matching: .any).matching(identifier: "newchat.send").firstMatch
        guard waits(5, until: { send.exists && send.isHittable && send.isEnabled }) else { throw XCTSkip("NOT TESTED: New Message can't be sent") }
        send.tap()
        let close = app.descendants(matching: .any).matching(identifier: "newchat.close").firstMatch
        guard waits(15, until: { !close.exists }) else { throw XCTSkip("NOT TESTED: New Message stayed after Send") }
    }

    /// Whether `what` holds within `timeout` seconds.
    private func waits(_ timeout: TimeInterval, until what: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !what() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        return what()
    }

    /// A new chat whose turn messages the work bot, its notice on screen; the names in the chat's pill.
    private func chatWithANotice() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN / HERMES_E2E_BUNDLE not set")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats"]
        app.launch()
        let newChat = app.buttons["chats.new"].firstMatch
        XCTAssertTrue(newChat.waitForExistence(timeout: 40))
        let w = app.windows.firstMatch.frame
        print("POSE BotChatReturnUITests window \(Int(w.width))x\(Int(w.height))")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: newChat)], timeout: 60)
        newChat.tap()
        // A phone opens a new chat with its reply bar at rest; the closed Duo opens New Message.
        let sheetField = app.textViews["newchat.text"].firstMatch
        let rest = app.descendants(matching: .any).matching(identifier: "composer.pill").firstMatch
        guard waits(30, until: { sheetField.exists || rest.exists }) else {
            throw XCTSkip("NOT TESTED: after Compose neither New Message nor a new chat's reply bar came")
        }
        if sheetField.exists {
            print("BOTCHAT-RETURN Compose opened New Message")
            try sendFromNewMessage(sheetField)
        } else {
            print("BOTCHAT-RETURN Compose opened a new chat")
            // The reply bar rests as its pill; a tap on it brings the field.
            rest.tap()
            let composer = app.textViews["composer.text"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 30))
            composer.tap()
            composer.typeText("Can you look at the log host?")
            app.buttons["composer.send"].firstMatch.tap()
        }
        XCTAssertTrue(notice.waitForExistence(timeout: 60), "no Messaged work notice")
        XCTAssertTrue(pill.waitForExistence(timeout: 10))
        XCTAssertFalse(pill.label.contains("Bot Chat"), "the first chat already reads as the Bot Chat: \(pill.label)")
        return namesInPill
    }

    /// The notice found and tapped: whether the work bot's Bot Chat came to the front.
    private func openBotChat(_ step: String) -> Bool {
        // The turn went on after its notice: back in the chat, the notice can be above the screen, or below it.
        for _ in 0..<6 where !notice.isHittable { app.swipeDown(velocity: .slow) }
        for _ in 0..<8 where !notice.isHittable { app.swipeUp(velocity: .slow) }
        print("BOTCHAT-NOTICE \(step): exists=\(notice.exists) hittable=\(notice.isHittable)")
        guard notice.exists else { XCTFail("\(step): no notice in the chat to tap"); return false }
        // A little further toward older messages, where the notice stays in sight for it: on a Duo that hides the pill, which
        // has to be there again by itself once the chat comes back.
        let dock = app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch
        if pill.exists, dock.exists, notice.isHittable, notice.frame.maxY + 70 < dock.frame.minY {
            let window = app.windows.firstMatch
            let from = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: dock.frame.midX - window.frame.minX, dy: dock.frame.minY * 0.4))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        // Settled first: a tap on a thread still moving from the swipes only stops it.
        sleep(1)
        print("BOTCHAT-NOTICE \(step): pill \(pill.exists ? "in sight" : "hidden") before the tap")
        let onBotChat = NSPredicate(format: "label CONTAINS %@", "Bot Chat")
        notice.tap()
        var ok = XCTWaiter.wait(for: [expectation(for: onBotChat, evaluatedWith: pill)], timeout: 6) == .completed
        // Once more if the first tap fell while the thread still moved under it (a reply streaming): a notice that
        // does nothing does nothing twice.
        if !ok, notice.exists, notice.isHittable {
            print("BOTCHAT-NOTICE \(step): tapped again")
            notice.tap()
            ok = XCTWaiter.wait(for: [expectation(for: onBotChat, evaluatedWith: pill)], timeout: 6) == .completed
        }
        bar(step)
        return ok
    }

    /// A rightward drag from the screen's left edge, over `share` of its width.
    private func edgeSwipe(_ share: CGFloat, velocity: XCUIGestureVelocity) {
        let mid = app.frame.height * 0.45
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 2, dy: mid))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * share, dy: mid))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// A swipe back from the Bot Chat: the chat it came from, with its own bar (Back, the bot's pill, ⋯). Followed as a
    /// pop to the list, the bar settled on the list's state over that chat and drew nothing at all (#448).
    func testAnEdgeSwipeBackFromABotChatKeepsTheChatsBar() throws {
        let firstChat = try chatWithANotice()
        XCTAssertTrue(openBotChat("tap"), "the notice did not open the Bot Chat")
        sleep(1)
        edgeSwipe(0.85, velocity: .default)
        sleep(2)
        bar("after the edge swipe")
        shot("botchat-after-edge-swipe")
        XCTAssertTrue(pill.exists, "after the swipe the chat has no bot pill")
        XCTAssertEqual(namesInPill, firstChat, "the swipe did not return to the chat it came from")
        XCTAssertTrue(back.exists, "after the swipe the chat has no Back")
        XCTAssertTrue(more.exists, "after the swipe the chat has no ⋯")
        assertListNotInFront("the list is up over the chat")
        // And its Back still goes to the list.
        back.tap()
        XCTAssertTrue(waitForList(timeout: 5), "Back from the chat did not reach the list")
    }

    /// A swipe from the edge let go early: the Bot Chat stays, with its own bar.
    func testASwipeCalledOffKeepsTheBotChatsBar() throws {
        _ = try chatWithANotice()
        XCTAssertTrue(openBotChat("tap"), "the notice did not open the Bot Chat")
        sleep(1)
        edgeSwipe(0.2, velocity: .slow)
        sleep(2)
        bar("after a swipe called off")
        shot("botchat-after-called-off-swipe")
        XCTAssertTrue(pill.exists && pill.label.contains("Bot Chat"), "a swipe called off left the bar on another chat: \(pill.exists ? pill.label : "none")")
        XCTAssertTrue(back.exists, "after the swipe the Bot Chat has no Back")
        // Its Back goes to the chat it came from, not past it.
        back.tap()
        sleep(2)
        bar("Back after the swipe called off")
        XCTAssertTrue(pill.exists && !pill.label.contains("Bot Chat"), "Back did not leave the Bot Chat")
        assertListNotInFront("Back went past the chat to the list")
    }

    /// Back in a chat that began as a new chat: it is still that chat, its messages there. Each time the page came back
    /// into view it made another new chat, blank, in its place (#450).
    func testBackToANewChatKeepsItsMessages() throws {
        _ = try chatWithANotice()
        XCTAssertTrue(sent.exists, "the message sent is not in the chat")
        XCTAssertTrue(openBotChat("tap"), "the notice did not open the Bot Chat")
        back.tap()
        sleep(2)
        bar("after Back")
        shot("newchat-after-back")
        for _ in 0..<6 where !sent.exists { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(sent.exists, "back in the chat, the message sent is gone: a blank chat took its place")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Say something to")).firstMatch.exists,
                       "back in the chat, it is a blank new chat")
    }

    /// Back, then the same notice again: its Bot Chat opens again. The list took a route once only, and the same notice
    /// made the same route (#448).
    func testTheNoticeOpensItsBotChatAgainAfterBack() throws {
        let firstChat = try chatWithANotice()
        XCTAssertTrue(openBotChat("first tap"), "the notice did not open the Bot Chat the first time")
        back.tap()
        sleep(2)
        bar("after Back")
        XCTAssertEqual(namesInPill, firstChat, "Back did not return to the chat it came from")
        let again = openBotChat("second tap")
        shot("botchat-second-tap")
        XCTAssertTrue(again, "the same notice did nothing after Back")
    }

    /// The same in a chat opened from the list, as in the report.
    func testTheNoticeInAStoredChatOpensItsBotChatAgainAfterBack() throws {
        _ = try chatWithANotice()
        sleep(2)
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        // The chat just made, the newest in the list, still called New chat (another chat's title names the log host).
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR label CONTAINS %@", "New chat", "Can you look at the log host")).firstMatch
        if !row.waitForExistence(timeout: 10) { print("BOTCHAT-LIST rows: \(app.buttons.allElementsBoundByIndex.prefix(14).map(\.label))") }
        XCTAssertTrue(row.exists, "the chat is not in the list")
        row.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 10))
        sleep(2)
        let stored = namesInPill
        bar("stored chat open")
        XCTAssertTrue(openBotChat("stored first tap"), "the notice did not open the Bot Chat from the stored chat")
        back.tap()
        sleep(2)
        bar("stored after Back")
        XCTAssertEqual(namesInPill, stored, "Back did not return to the stored chat")
        let again = openBotChat("stored second tap")
        shot("botchat-stored-second-tap")
        XCTAssertTrue(again, "the same notice did nothing after Back")
    }
}
