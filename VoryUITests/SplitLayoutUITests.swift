import XCTest

/// The Chats tab on a wide window (an iPad, the open iPhone Duo): the list stands beside the
/// open chat and the tab bar stays; the same view collapses to the pushed chat on a phone.
/// Run on an iPad simulator (regular width). Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN
/// are set (the mock gateway).
@MainActor
final class SplitLayoutUITests: XCTestCase {
    private var app: XCUIApplication!
    private lazy var shotDir: URL = {
        let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hermes-chat-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    override func setUp() async throws {
        continueAfterFailure = true
        let e = ProcessInfo.processInfo.environment
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        // The finder's readout says whether the device is a Duo (`onADuo`).
        var args = ["-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                    "-colorSchemePreference", "light", "-vory-strip-finder"]
        if let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty, bundle != nil {
            args = ["-vory-demo-gateway", url, token, "Workshop"] + args
        }
        app.launchArguments = args
        app.launch()
    }

    /// The app's own word for the device, or nil without the readout. A window's size can't say it: a narrow one on the
    /// iPad is as wide as the open Duo upright.
    private var onADuo: Bool? {
        let e = app.descendants(matching: .any).matching(identifier: "debug.striplayout").firstMatch
        guard e.waitForExistence(timeout: 5), let value = e.value as? String else { return nil }
        return value.split(separator: "\n").contains("device|duo")
    }

    private var flatShots: [String] = []

    private func shot(_ name: String) {
        let check = DuoTestHelpers.capturePicture(self, name: name, app: app)
        if check.flat { flatShots.append(name) }
        let s = app.windows.firstMatch.screenshot()
        try? s.pngRepresentation.write(to: shotDir.appendingPathComponent("\(name).png"))
        print("CHAT-SHOT \(shotDir.appendingPathComponent("\(name).png").path)")
    }

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    @discardableResult
    private func scrollUntilVisible(_ element: XCUIElement, swipes: Int = 6) -> Bool {
        for i in 0..<swipes {
            if element.exists && element.isHittable { return true }
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "split-scroll-\(i + 1)")
        }
        return element.exists
    }

    private func dismissKeyboard() {
        if app.keyboards.buttons["Return"].firstMatch.exists { app.keyboards.buttons["Return"].firstMatch.tap() }
        else if app.keyboards.buttons["return"].firstMatch.exists { app.keyboards.buttons["return"].firstMatch.tap() }
    }

    private func connectIfNeeded(url: String, token: String) {
        let start = app.buttons["onboarding.getStarted"].firstMatch
        let skip = app.buttons["onboarding.skip"].firstMatch
        let add = app.buttons["onboarding.addGateway"].firstMatch
        guard start.waitForExistence(timeout: 40) || skip.exists || add.exists else { return }
        if start.exists { start.tap() }
        if skip.waitForExistence(timeout: 10) { skip.tap() }
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let name = app.textFields["gateway.name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("Workshop")
        let urlField = app.textFields["gateway.url"].firstMatch
        urlField.tap(); urlField.typeText(url)
        let tokenField = app.secureTextFields["gateway.sessionToken"].firstMatch
        XCTAssertTrue(tokenField.waitForExistence(timeout: 5))
        tokenField.tap(); tokenField.typeText(token)
        dismissKeyboard()
        let test = app.buttons["gateway.test"].firstMatch
        XCTAssertTrue(scrollUntilVisible(test), "Test Connection button never came into view")
        test.tap()
        let wsResult = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'gateway.ready received'")).firstMatch
        let deadline = Date().addingTimeInterval(60)
        // On a tall window the whole form is in view and nothing scrolls; a swipe there could
        // land on a row, so only swipe while the button sits in the lower half.
        while !wsResult.exists, Date() < deadline {
            if test.exists, test.frame.midY > app.windows.firstMatch.frame.height * 0.5 {
                _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "split-connect")
            }
            _ = wsResult.waitForExistence(timeout: 2)
        }
        if !wsResult.exists { shot("split-0-connection-test") }
        XCTAssertTrue(wsResult.exists, "WebSocket leg did not pass")
        app.buttons["gateway.save"].firstMatch.tap()
    }

    private func becomesHittable(_ e: XCUIElement, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if e.exists, e.isHittable { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return e.exists && e.isHittable
    }

    /// The hittable list row for a chat title (Home carries the same title out of sight).
    private func row(_ title: String) -> XCUIElement? {
        // The list's own row cell, whether it holds a button or a combined element.
        let candidates = app.chatListRows(NSPredicate(format: "label CONTAINS[c] %@", title)).allElementsBoundByIndex
        return candidates.first(where: { $0.isHittable }) ?? candidates.min(by: { $0.frame.midY < $1.frame.midY })
    }

    /// The orientation a test starts in, read with the app open: one of the four as the device reports it, or, when the
    /// device reports unknown, face up or face down while the app's window is taller than wide, portrait.
    private func startOrientation() -> (orientation: UIDeviceOrientation, says: String) {
        let reported = XCUIDevice.shared.orientation
        let window = app.windows.firstMatch.frame
        if [.unknown, .faceUp, .faceDown].contains(reported), window.height > window.width {
            return (.portrait, "\(orientName(reported))(portrait window)")
        }
        return (reported, orientName(reported))
    }

    /// Restores the device orientation found at the start of a test when it was one of the four interface orientations
    /// and the test left it turned, then logs the start, requested, and final orientations.
    private func putBack(_ before: (orientation: UIDeviceOrientation, says: String), set: UIDeviceOrientation, test: String) {
        let four: [UIDeviceOrientation] = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]
        if four.contains(before.orientation), XCUIDevice.shared.orientation != before.orientation {
            XCUIDevice.shared.orientation = before.orientation
            sleep(2)
        }
        let after = XCUIDevice.shared.orientation
        print("SPLITLAYOUT ORIENT \(test) before \(before.says) set \(orientName(set)) after \(orientName(after))")
    }

    private func orientName(_ o: UIDeviceOrientation) -> String {
        switch o {
        case .portrait: return "portrait"
        case .portraitUpsideDown: return "portraitUpsideDown"
        case .landscapeLeft: return "landscapeLeft"
        case .landscapeRight: return "landscapeRight"
        case .faceUp: return "faceUp"
        case .faceDown: return "faceDown"
        case .unknown: return "unknown"
        @unknown default: return "raw\(o.rawValue)"
        }
    }

    /// The open Duo upright (669 pt; an iPad window as narrow has one column): a split view where
    /// the list stands over the chat as an overlay, goes away when a chat is chosen so the chat
    /// spans the window, comes back from Show Sidebar, and closes again on re-tapping the open
    /// chat's row or choosing another row. Skipped elsewhere.
    func testTheListStandsOverTheChatOnANarrowUprightWindow() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        let before = startOrientation()
        defer { putBack(before, set: .portrait, test: "testTheListStandsOverTheChatOnANarrowUprightWindow") }
        XCUIDevice.shared.orientation = .portrait
        connectIfNeeded(url: url, token: token)
        let frame = app.windows.firstMatch.frame
        guard frame.width < 700, frame.height > frame.width, frame.width >= 600 else {
            throw XCTSkip("NOT TESTED: not a narrow upright window (\(Int(frame.width))x\(Int(frame.height)))")
        }
        let duo = onADuo
        guard duo == true else {
            throw XCTSkip("NOT TESTED: \(duo == nil ? "no device readout" : "not a Duo: one column in this window")")
        }
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 40), "the chat list never showed the mock's chats")
        shot("narrow-upright-1-list")
        let other = "Rewrite the nightly export job"
        XCTAssertTrue(row(other)?.isHittable == true, "\(other) is not on screen in the list: the check after the chat opens would prove nothing")
        // The reply bar at rest is the pill: the field has its id only while it's being typed in.
        let composer = app.descendants(matching: .any).matching(identifier: "composer.pill").firstMatch
        XCTAssertFalse(composer.exists || app.textViews["composer.text"].firstMatch.exists, "the composer exists before a chat is chosen")

        if let r = row("Disk cleanup") { r.tap() } else { text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "the chat did not open")
        XCTAssertTrue(becomesHittable(composer, timeout: 10), "the composer is not hittable after selecting a chat")
        sleep(1)
        shot("narrow-upright-2-chat")
        XCTAssertFalse(row(other)?.isHittable == true, "the list is still over (or beside) the chat")
        XCTAssertTrue(composer.isHittable, "the composer is not hittable after the list went away")
        // The dock is the chat's width less 12 pt on each side (645 of 669); the pill is only a part of it.
        let windowWidth = app.windows.firstMatch.frame.width
        let dock = app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch
        XCTAssertTrue(dock.exists, "no chat.dock: the chat's width can't be read")
        XCTAssertGreaterThanOrEqual(dock.frame.width, windowWidth * 0.8, "the chat does not span the window: dock width \(Int(dock.frame.width)) of \(Int(windowWidth))")
        XCTAssertFalse(app.buttons.matching(identifier: "BackButton").firstMatch.exists, "stock BackButton exists: the chat was pushed instead of selected")
        XCTAssertFalse(app.buttons["chat.back"].firstMatch.exists, "chat.back exists: the chat was pushed instead of selected")

        let showSidebar = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(showSidebar.waitForExistence(timeout: 10), "Show Sidebar toggle is missing")
        XCTAssertTrue(becomesHittable(showSidebar, timeout: 5), "Show Sidebar toggle is not hittable")
        showSidebar.tap()
        sleep(1)
        let sidebarDeadline = Date().addingTimeInterval(6)
        while Date() < sidebarDeadline, row(other)?.isHittable != true {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        shot("narrow-upright-3-sidebar")
        XCTAssertTrue(row(other)?.isHittable == true, "\(other) is not hittable after tapping Show Sidebar")
        XCTAssertFalse(composer.isHittable, "the composer is still hittable under the dimmed list overlay")

        // Re-tapping the already-open chat's row closes the list overlay and keeps the same chat open.
        if let same = row("Disk cleanup") {
            same.tap()
        } else {
            XCTFail("Disk cleanup disappeared before re-tap")
        }
        XCTAssertTrue(becomesHittable(composer, timeout: 10), "the composer is not hittable after re-tapping Disk cleanup")
        sleep(1)
        XCTAssertFalse(row(other)?.isHittable == true, "the list overlay did not close on re-tapping Disk cleanup")

        // Open the sidebar again and select a different chat: replaces the detail chat and closes the overlay.
        XCTAssertTrue(becomesHittable(showSidebar, timeout: 5), "Show Sidebar toggle is not hittable after re-tap dismiss")
        showSidebar.tap()
        let secondSidebarDeadline = Date().addingTimeInterval(6)
        while Date() < secondSidebarDeadline, row(other)?.isHittable != true {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        if let r = row(other) { r.tap() } else { XCTFail("\(other) disappeared before it could be tapped") }
        let titlePill = app.descendants(matching: .any).matching(identifier: "chat.titlePill").firstMatch
        let probePill = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] %@", other)).firstMatch
        XCTAssertTrue(probePill.waitForExistence(timeout: 15), "the chat page is not \(other) (title pill: '\(titlePill.exists ? titlePill.label : "missing")')")
        XCTAssertTrue(becomesHittable(composer, timeout: 10), "the composer is not hittable after selecting \(other)")
        sleep(1)
        shot("narrow-upright-4-probe-chat")
        XCTAssertFalse(row(other)?.isHittable == true, "the list did not go away after tapping \(other)")
    }

    func testTheListStaysBesideTheOpenChatOnAWideWindow() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        let before = startOrientation()
        defer { putBack(before, set: .landscapeLeft, test: "testTheListStaysBesideTheOpenChatOnAWideWindow") }
        XCUIDevice.shared.orientation = .landscapeLeft
        connectIfNeeded(url: url, token: token)
        let wide = app.windows.firstMatch.frame.width >= 700
        guard wide else { throw XCTSkip("NOT TESTED: a narrow window: this is the wide layout's test") }
        let placeholder = app.staticTexts["No chat selected"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 40), "the detail column shows no placeholder before a chat is chosen")
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 40), "the chat list never showed the mock's chats")
        shot("split-1-list-and-placeholder")
        if let r = row("Disk cleanup") { r.tap() } else { text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        let back = app.buttons["chat.back"].firstMatch
        if !back.waitForExistence(timeout: 15) {
            shot("split-2-after-tap")
            print("AX-TREE-BEGIN\n\(app.debugDescription.prefix(6000))\nAX-TREE-END")
        }
        XCTAssertTrue(back.exists, "the chat did not open")
        let lastReply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] '4.2 GB freed'")).firstMatch
        XCTAssertTrue(lastReply.waitForExistence(timeout: 30), "the thread never showed the chat's history")
        sleep(2)
        shot("split-2-list-beside-chat")
        // The list is still there beside the chat, and the tab bar did not step aside.
        let otherRow = row("Rewrite the nightly export")
        XCTAssertTrue(otherRow?.isHittable == true, "the chat list is not beside the open chat")
        let compose = app.buttons["chats.new"].firstMatch
        XCTAssertTrue(becomesHittable(compose, timeout: 5), "the tab bar hid although the list is beside the chat")
        // The window's width split between the two: the chat does not cover the list.
        let windowWidth = app.windows.firstMatch.frame.width
        XCTAssertLessThan(back.frame.minX, windowWidth, "Back is off the window")
        XCTAssertGreaterThan(back.frame.minX, 250, "the chat's Back sits where the list should be: the chat covers the list")
        // Another row replaces the open chat; the first one is not stacked under it.
        otherRow?.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        sleep(1)
        shot("split-3-another-chat")
        // Rotated to portrait an iPad's window is still at least 700 pt wide: both columns stay
        // (on the open Duo upright, at 669 pt, the list stands over the chat:
        // `testTheListStandsOverTheChatOnANarrowUprightWindow`).
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertTrue(back.exists, "the open chat was lost on rotation")
        XCTAssertTrue(row("Disk cleanup")?.isHittable == true, "the list went away in portrait")
        shot("split-4-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        // A chat short enough to fit the column: its first bubble sits clear of the header pill.
        let short = try XCTUnwrap(row("Bot Chat"), "NOT TESTED: 'Bot Chat' row missing for short-chat bubble clearance check")
        short.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        sleep(3)
        shot("split-5-short-chat")
        let first = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'export is paused'")).firstMatch
        let pillFrame = app.buttons["chat.titlePill"].firstMatch.frame
        XCTAssertTrue(first.waitForExistence(timeout: 10), "NOT TESTED: 'export is paused' first bubble missing in short chat")
        XCTAssertFalse(pillFrame.isEmpty, "NOT TESTED: chat.titlePill frame empty in short chat")
        XCTAssertGreaterThan(first.frame.minY, pillFrame.maxY - 1, "the first bubble runs under the header pill: \(first.frame) vs \(pillFrame)")
    }
}
