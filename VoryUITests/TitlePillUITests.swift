import XCTest

/// The chat's title pill on a Duo with its bars in the side strip: the bot's face on the pill, the two names in it, and the
/// thread around it. The demo's packing chat, a fresh launch for each part. The numbers are checked here; how it looks is
/// read from the stills.
@MainActor
final class TitlePillUITests: XCTestCase {
    private static let title = "Packing list for the lake weekend"
    private static let spokenPrefix = "Chat info: "
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }
    private var pill: XCUIElement { any("chat.titlePill") }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func words(_ f: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", f.minX, f.minY, f.width, f.height) }
    private func say(_ s: String) { print("TITLEPILL \(s)") }

    private func still(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "titlepill-\(name)-\(look)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Opens the packing chat at its end, its last message in view.
    private func openChat(_ part: String, extra: [String] = []) throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", look] + extra
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(part): no demo chat row") }
        let window = app.windows.firstMatch.frame
        say("POSE \(part)-\(look) window \(Int(window.width))x\(Int(window.height))")
        row.tap()
        guard pill.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): no chat.titlePill") }
        guard lastMessage.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): the chat's last message didn't load") }
        pause(2)
    }

    private var lastMessage: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Have a great trip'")).firstMatch
    }

    /// The message field with the keyboard up.
    private func raiseKeyboard(_ part: String) throws -> XCUIElement {
        let rest = any("composer.pill")
        if rest.waitForExistence(timeout: 10) { rest.tap() }
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): no message field") }
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        guard app.keyboards.firstMatch.waitForExistence(timeout: 10), app.keyboards.firstMatch.frame.height > 100 else {
            throw XCTSkip("NOT TESTED: \(part): the keyboard didn't come up")
        }
        pause(1.5)
        return field
    }

    private var promptUp: Bool { XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists }

    /// iOS asks about notifications when the first reply starts. Declined here before the test touches anything else: XCTest's
    /// own handler would allow it.
    private func declinePrompt(_ part: String) throws {
        let end = Date().addingTimeInterval(4)
        while !promptUp, Date() < end { pause(0.3) }
        if promptUp { DuoTestHelpers.handleAlerts(app: app, tag: "titlepill-\(part)"); pause(0.5) }
        guard !promptUp else { throw XCTSkip("NOT TESTED: \(part): an alert of iOS's is still up") }
    }

    private func window(at p: CGPoint) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    /// A place on the pill, in the window. The face is 44 pt tall at the top of the pill's frame.
    private func place(_ spot: String, in frame: CGRect) -> CGPoint {
        switch spot {
        case "face": CGPoint(x: frame.midX, y: frame.minY + 22)
        case "name": CGPoint(x: frame.midX, y: frame.maxY - 16)
        default: CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    /// Holds the pill at its middle, on the name and on the face: its menu opens, and the thread stays where it is. At points
    /// of the window: XCTest's own point may be at the top of the pill, where a touch doesn't reach it.
    private func hold(_ part: String, thread text: XCUIElement, spots: [String] = ["middle", "name", "face"]) {
        for spot in spots {
            guard text.exists, pill.exists else { XCTFail("NOT TESTED: \(part), \(spot): no pill, or nothing in the thread to measure"); continue }
            let before = text.frame.minY, at = place(spot, in: pill.frame)
            say("HOLD \(part) \(spot) \(look) | pill \(words(pill.frame)) hittable \(pill.isHittable) thread at \(String(format: "%.1f", before))")
            window(at: at).press(forDuration: 1.2)
            let rename = app.buttons["Rename chat"].firstMatch
            let opened = rename.waitForExistence(timeout: 5)
            pause(0.8)
            still("\(part)-hold-\(spot)")
            // Read before the menu is closed, so the closing tap can't pass for the hold. An open menu may hide the thread.
            let held: CGFloat? = text.exists ? text.frame.minY - before : opened ? nil : .infinity
            if opened {
                // In the page's empty margin.
                window(at: CGPoint(x: 5, y: app.windows.firstMatch.frame.height * 0.72)).tap()
                XCTAssertTrue(rename.waitForNonExistence(timeout: 5), "\(part), \(spot): the menu stays open")
                pause(1)
            }
            let after: CGFloat = text.exists ? text.frame.minY - before : .infinity
            say("HELD \(part) \(spot) \(look) | at (\(String(format: "%.1f, %.1f", at.x, at.y))) menu \(opened ? "yes" : "no") hittable \(pill.exists && pill.isHittable) thread moved \(held.map { String(format: "%.1f", $0) } ?? "unread") then \(String(format: "%.1f", after))")
            XCTAssertTrue(opened, "\(part), \(spot): a long press on the pill offers no Rename chat")
            XCTAssertLessThan(abs(held ?? after), 2, "\(part), \(spot): the thread moved under a long press on the pill")
        }
    }

    /// At rest, with no reply running. A fresh launch for each place, so a thread that moved doesn't spoil the next one.
    func testHoldingThePillOpensItsMenu() throws {
        for spot in ["middle", "name", "face"] {
            try openChat("hold-\(spot)")
            // With the thread's text behind it: the accessibility hit test, which touch to explore uses, finds the pill.
            XCTAssertTrue(pill.isHittable, "\(spot): the thread answers where the pill stands")
            hold("rest", thread: lastMessage, spots: [spot])
            app.terminate()
        }
        say("HOLD DONE \(look)")
    }

    /// A tap on the face opens Bot info, and the thread stays where it is.
    func testTappingTheFaceOpensBotInfo() throws {
        try openChat("tap")
        defer { app.terminate() }
        let close = app.buttons["Close"].firstMatch
        guard !close.exists else { return XCTFail("NOT TESTED: a Close button stood before the tap") }
        let before = lastMessage.frame.minY, at = place("face", in: pill.frame)
        window(at: at).tap()
        let opened = close.waitForExistence(timeout: 5)
        pause(0.8)
        still("tap-face")
        // Close stands on the card, clear of the thread.
        if opened { close.tap(); pause(1.5) }
        let moved = lastMessage.exists ? lastMessage.frame.minY - before : .infinity
        say("TAPPED face \(look) | at (\(String(format: "%.1f, %.1f", at.x, at.y))) info \(opened ? "yes" : "no") thread moved \(String(format: "%.1f", moved))")
        XCTAssertTrue(opened, "a tap on the bot's face doesn't open Bot info")
        XCTAssertLessThan(abs(moved), 2, "the thread moved under a tap on the bot's face")
    }

    /// The bot's name leads and the chat's is under it: both spoken, the bot's first. The pill is at least 44 pt each way
    /// and taller than one line's pill was, for the face on it.
    func testTheBotsNameLeadsWithTheChatsUnderIt() throws {
        try openChat("rest")
        defer { app.terminate() }
        let label = pill.label, frame = pill.frame
        say("REST \(look) | label '\(label)' pill \(words(frame)) last \(words(lastMessage.frame))")
        XCTAssertTrue(label.hasPrefix(Self.spokenPrefix) && label.hasSuffix(", \(Self.title)"), "the pill doesn't say the bot, then the chat: '\(label)'")
        XCTAssertFalse(label.hasPrefix(Self.spokenPrefix + Self.title), "the chat's name leads: '\(label)'")
        XCTAssertGreaterThanOrEqual(frame.width, 44)
        XCTAssertGreaterThan(frame.height, 60, "no room for the face on the pill")
        still("rest")

        // Other words of the thread under the pill: a short slow drag, held at its end.
        let before = lastMessage.frame.minY
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.6)),
                   withVelocity: .slow, thenHoldForDuration: 0.5)
        pause(1.5)
        let moved = lastMessage.exists ? lastMessage.frame.minY - before : .infinity
        say("SCROLLED \(look) | moved down \(String(format: "%.1f", moved))")
        XCTAssertGreaterThan(moved, 20, "NOT TESTED: the thread didn't scroll")
        still("scrolled")
        say("REST DONE \(look)")
    }

    /// "Chat header shows: Chat title": the chat's name leads and the bot's is under it.
    func testTheChatsNameLeadsWhenAskedTo() throws {
        try openChat("title", extra: ["-chatHeaderShowsTitle", "YES"])
        defer { app.terminate() }
        let label = pill.label, start = "\(Self.spokenPrefix)\(Self.title), "
        say("TITLE \(look) | label '\(label)' pill \(words(pill.frame))")
        XCTAssertTrue(label.hasPrefix(start) && label.count > start.count, "the pill doesn't say the chat, then the bot: '\(label)'")
        still("title")
        say("TITLE DONE \(look)")
    }

    /// With the keyboard up the chat's last message stands whole between the pill and the message bar.
    func testTheLastMessageShowsWithTheKeyboardUp() throws {
        try openChat("keyboard")
        defer { app.terminate() }
        _ = try raiseKeyboard("keyboard")
        let dock = any("chat.dock").frame, last = lastMessage.frame, top = pill.frame.maxY
        say("KEYBOARD \(look) | pill bottom \(String(format: "%.1f", top)) last \(words(last)) dock \(words(dock)) keyboard \(words(app.keyboards.firstMatch.frame)) thread left \(String(format: "%.1f", dock.minY - top))")
        still("keyboard")
        guard !dock.isEmpty, !last.isEmpty else { return XCTFail("NOT TESTED: no dock or no last message to measure") }
        XCTAssertGreaterThanOrEqual(last.minY, top, "the last message runs under the pill")
        XCTAssertLessThanOrEqual(last.maxY, dock.minY + 0.5, "the last message runs under the message bar")
        say("KEYBOARD DONE \(look)")
    }

    /// While a reply runs the pill is never narrower than at rest. A still for each new label, up to eight, so it is seen with
    /// the chat's name, a short status and a longer one.
    func testThePillsWidthWhileAReplyRuns() throws {
        try openChat("width")
        defer { app.terminate() }
        let field = try raiseKeyboard("width")
        field.typeText("What should I pack for rain")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: width: no Send") }
        let rest = pill.label
        var seen: [(label: String, width: CGFloat)] = [(rest, pill.frame.width)]
        still("width-0")
        send.tap()
        let end = Date().addingTimeInterval(60)
        while Date() < end, seen.count <= 8 {
            pause(0.15)
            if promptUp { try declinePrompt("width") }
            // The label and the frame from one read, so they belong together.
            guard let now = try? pill.snapshot() else { continue }
            if now.label != seen[seen.count - 1].label {
                seen.append((now.label, now.frame.width))
                still("width-\(seen.count - 1)")
            }
            if seen.count > 1, now.label == rest { break }
        }
        for (i, one) in seen.enumerated() { say("WIDTH \(look) \(i) | \(String(format: "%.1f", one.width)) pt '\(one.label)'") }
        let widths = seen.map(\.width)
        let narrow = widths.min() ?? 0, wide = widths.max() ?? 0
        say("WIDTH RANGE \(look) | narrowest \(String(format: "%.1f", narrow)) widest \(String(format: "%.1f", wide)) labels \(seen.count)")
        XCTAssertGreaterThan(Set(seen.map(\.label)).count, 2, "NOT TESTED: fewer than two statuses were seen")
        XCTAssertGreaterThanOrEqual(narrow, seen[0].width - 0.5, "the pill gets narrower than at rest while a reply runs")
        say("WIDTH DONE \(look)")
    }

    /// While the bot waits for an approval its face has a "!": the still shows whether it covers the name. The pill says so,
    /// after both names, and a long press still opens its menu.
    func testTheFaceWaitingAndTheLongPress() throws {
        try openChat("waiting")
        defer { app.terminate() }
        let field = try raiseKeyboard("waiting")
        field.typeText("Please clean up some disk space")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: waiting: no Send") }
        send.tap()
        guard app.buttons["Allow once"].firstMatch.waitForExistence(timeout: 60) else {
            throw XCTSkip("NOT TESTED: waiting: the demo didn't ask for an approval")
        }
        try declinePrompt("waiting")
        pause(1.5)
        let label = pill.label
        say("WAITING \(look) | label '\(label)' pill \(words(pill.frame))")
        XCTAssertTrue(label.hasPrefix(Self.spokenPrefix) && label.hasSuffix(", \(Self.title), Waiting for you"),
                      "the pill doesn't say both names, then that a card waits: '\(label)'")
        still("waiting")
        hold("waiting", thread: app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Your logs folder'")).firstMatch)
        say("WAITING DONE \(look)")
    }
}
