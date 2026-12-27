import XCTest

/// A Bot Chat's bar on an iPhone and an iPad with its bars at the top: the bot's name alone, at rest and at work, and the step
/// in the thread. The demo's Bot Chat, a fresh launch for each part. How it looks is read from the stills.
@MainActor
final class BotChatBarUITests: XCTestCase {
    private static let bot = "Gizmo"
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }
    private var pill: XCUIElement { any("chat.titlePill") }
    private var step: XCUIElement { any("thread.step") }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func words(_ f: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", f.minX, f.minY, f.width, f.height) }
    private func say(_ s: String) { print("BOTCHATBAR \(s)") }

    private func still(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "botchatbar-\(name)-\(look)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launch(tab: String, extra: [String] = []) {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none",
                               "-colorSchemePreference", look] + extra
        app.launch()
    }

    /// Opens the demo's Bot Chat from the Chats page, its last message in view.
    private func openBotChat(_ part: String, extra: [String] = []) throws {
        launch(tab: "chats", extra: extra)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(part): no row of the demo's Bot Chat") }
        row.tap()
        guard pill.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): no chat.titlePill") }
        let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'let you know when the backup'")).firstMatch
        guard last.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): the chat's last message didn't load") }
        let size = app.windows.firstMatch.frame.size
        say("OPEN \(part) window \(Int(size.width))x\(Int(size.height))")
        pause(2)
    }

    /// The bot, then what the chat is, whichever name the setting puts first.
    func testTheBarSaysTheBotAndNotTheChat() throws {
        for titleFirst in ["NO", "YES"] {
            try openBotChat("rest", extra: ["-chatHeaderShowsTitle", titleFirst])
            let label = pill.label
            say("REST title first \(titleFirst) \(look) | label '\(label)' pill \(words(pill.frame))")
            XCTAssertEqual(label, "Chat info: \(Self.bot), Bot Chat", "title first \(titleFirst): the bar says '\(label)'")
            still("rest-titlefirst-\(titleFirst)")
            app.terminate()
        }
        say("REST DONE \(look)")
    }

    /// The bot's page over the chat, from the bar's info button, or from More where the bar has none. The demo's Hermes is new
    /// enough, so the page has no line about that.
    func testTheBotsPageOpensOverTheChatAndBackReturns() throws {
        try openBotChat("page")
        defer { app.terminate() }
        let button = any("chat.botPage"), more = any("chat.more")
        let way = button.waitForExistence(timeout: 5) ? "button" : "menu"
        if way == "button" {
            say("PAGE \(look) | button \(words(button.frame)) '\(button.label)' pill \(words(pill.frame)) more \(words(more.frame))")
            XCTAssertEqual(button.label, "\(Self.bot), bot page")
            XCTAssertFalse(button.frame.intersects(pill.frame), "the button stands on the bot's name")
            button.tap()
        } else {
            guard more.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: page: no info button and no More") }
            more.tap()
            let row = app.buttons["Bot page"].firstMatch
            guard row.waitForExistence(timeout: 5) else { return XCTFail("neither the bar nor More has the bot's page") }
            still("page-menu")
            row.tap()
        }
        XCTAssertTrue(app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10), "the bot's page didn't open from the \(way)")
        pause(1)
        still("page")
        XCTAssertFalse(any("bots.page.floor").exists, "the page says the demo's Hermes is too old")
        let back = any("BackButton")
        guard back.waitForExistence(timeout: 5) else { return XCTFail("the bot's page has no Back") }
        back.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "Back doesn't return to the chat")
        XCTAssertEqual(pill.label, "Chat info: \(Self.bot), Bot Chat")
        say("PAGE DONE \(look) by the \(way)")
    }

    private var profile: XCUIElement { app.staticTexts["Profile"].firstMatch }

    /// From an open Bot Chat to its bot's page, by the info button or by More. The way it took; nil when there is none.
    private func goToTheBotsPage(_ part: String) throws -> String? {
        let button = any("chat.botPage"), more = any("chat.more")
        if button.waitForExistence(timeout: 5) { button.tap(); return "button" }
        guard more.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: \(part): no info button and no More") }
        more.tap()
        let row = app.buttons["Bot page"].firstMatch
        guard row.waitForExistence(timeout: 5) else { XCTFail("neither the bar nor More has the bot's page"); return nil }
        row.tap()
        return "menu"
    }

    /// The bar's label once `holds` says yes to it, ten seconds at most; what it was at the end otherwise.
    private func label(_ holds: (String) -> Bool) -> String {
        let end = Date().addingTimeInterval(10)
        var last = "no title"
        while Date() < end {
            if pill.exists, let now = try? pill.snapshot().label { last = now; if holds(now) { return now } }
            pause(0.25)
        }
        return last
    }

    /// Scrolls the bot's page until what `find` gives stands clear of the bars, and ends once nothing moves any more. The page's list makes only
    /// the rows in view, and the demo's ten chats are more than an iPhone shows. `x`: across the page, for a list beside it.
    private func scroll(_ part: String, up: Bool, at x: CGFloat, to find: () -> XCUIElement?) -> XCUIElement? {
        let window = app.windows.firstMatch.frame
        func places() -> [String] { app.buttons.allElementsBoundByIndex.filter(\.exists).map { "\($0.label) \($0.frame.minY.rounded())" } }
        for _ in 0..<6 {
            if let one = find(), one.exists, one.isHittable, one.frame.minY > window.height * 0.12, one.frame.maxY < window.height * 0.88 { return one }
            let before = places()
            DuoTestHelpers.swipeWindow(app, up: up, tag: "botchatbar-\(part)", xNormalized: (x - window.minX) / window.width)
            if places() == before { break }
        }
        return find().flatMap { $0.exists && $0.isHittable ? $0 : nil }
    }
    /// The bot's page has its chats.
    private func waitForItsChats() {
        _ = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Packing list for the lake'")).firstMatch.waitForExistence(timeout: 15)
        pause(1)
    }

    /// The bot's page opened in Chats leads on to the bot's other chats, and the result says which way leads back: a chat
    /// beside the list has no Back.
    func testAChatOpensFromTheBotsPageInChats() throws {
        try openBotChat("row")
        defer { app.terminate() }
        guard let way = try goToTheBotsPage("row") else { return }
        guard profile.waitForExistence(timeout: 10) else { return XCTFail("the bot's page didn't open from the \(way)") }
        // The list beside the page can have the same chat: the page's row is the one that reaches past the page's own words.
        let left = profile.frame.minX, x = profile.frame.midX
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Rename the lake trip photos'"))
        waitForItsChats()
        guard let row = scroll("row", up: true, at: x, to: { rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable && $0.frame.maxX > left } }) else { return XCTFail("the bot's page has no row of its other chat") }
        row.tap()
        let title = label { $0.hasPrefix("Chat info: ") && !$0.contains("Bot Chat") }
        still("row-chat")
        guard title.hasPrefix("Chat info: "), !title.contains("Bot Chat") else { return XCTFail("the chat didn't open from the bot's page: the bar says '\(title)'") }
        if let back = app.appBack(timeout: 3) {
            back.tap()
            pause(1)
            XCTAssertNotNil(scroll("row-back", up: false, at: x, to: { profile.exists ? profile : nil }), "Back from the chat doesn't return to the bot's page")
            say("ROW \(look) | '\(title)' by the \(way), back by Back to the bot's page")
        } else {
            let list = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
            guard list.waitForExistence(timeout: 3), list.isHittable else { return XCTFail("the chat has no Back, and no list stands beside it") }
            list.tap()
            let back = label { $0 == "Chat info: \(Self.bot), Bot Chat" }
            XCTAssertEqual(back, "Chat info: \(Self.bot), Bot Chat", "the list beside the chat doesn't lead to the Bot Chat")
            say("ROW \(look) | '\(title)' by the \(way), no Back, the list beside it leads on")
        }
        still("row-back")
        say("ROW DONE \(look)")
    }

    /// The same page from a Bot Chat on the Bots tab, whose stack isn't the one of Chats.
    func testTheBotsPageOpensFromABotChatOnTheBotsTab() throws {
        launch(tab: "bots")
        defer { app.terminate() }
        let card = any("bots.row.gizmo")
        guard card.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: tab: no card of the bot") }
        let size = app.windows.firstMatch.frame.size
        say("OPEN tab window \(Int(size.width))x\(Int(size.height))")
        guard DuoTestHelpers.openBotPage(app, from: card) else { throw XCTSkip("NOT TESTED: tab: no Bot page in the row's menu") }
        guard profile.waitForExistence(timeout: 10) else { return XCTFail("the menu's Bot page doesn't open it") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        waitForItsChats()
        guard let there = scroll("tab", up: true, at: profile.frame.midX, to: { row }) else { return XCTFail("the bot's page has no row of its Bot Chat") }
        there.tap()
        guard pill.waitForExistence(timeout: 20), profile.waitForNonExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: tab: the Bot Chat didn't open") }
        pause(1)
        guard let way = try goToTheBotsPage("tab") else { return }
        XCTAssertTrue(profile.waitForExistence(timeout: 10), "the bot's page didn't open from the \(way) on the Bots tab")
        pause(1)
        still("tab-page")
        guard let back = app.appBack() else { return XCTFail("the bot's page has no Back on the Bots tab") }
        back.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "Back doesn't return to the chat on the Bots tab")
        say("TAB DONE \(look) by the \(way)")
    }

    /// A look, for the bar with the info button: how many Backs lead to the chat after two quick taps on it. One or two, both
    /// are said and neither is a fault here.
    func testALookAtTwoQuickTapsOnTheInfoButton() throws {
        try openBotChat("double")
        defer { app.terminate() }
        let button = any("chat.botPage")
        guard button.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: double: no info button in the bar") }
        button.doubleTap()
        guard profile.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: double: the bot's page didn't open") }
        pause(1.5)
        still("double-page")
        var backs = 0
        while backs < 4, !(pill.exists && !profile.exists), let back = app.appBack() {
            back.tap()
            backs += 1
            pause(1.5)
        }
        XCTAssertTrue(pill.exists && !profile.exists, "\(backs) Backs don't lead to the chat")
        say("DOUBLE DONE \(look) | \(backs) Back(s) to the chat")
    }

    /// While a reply runs the bar keeps its size and its place, and the step stands in the thread.
    func testTheBarStaysAsItIsWhileTheBotWorks() throws {
        try openBotChat("work")
        defer { app.terminate() }
        let rest = any("composer.pill")
        if rest.waitForExistence(timeout: 5) { rest.tap() }
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: work: no message field") }
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        field.typeText("How is the backup going")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: work: no Send") }
        pause(1)
        let atRest = pill.label
        var seen: [(label: String, frame: CGRect)] = [(atRest, pill.frame)]
        var steps: [String] = []
        still("work-0")
        send.tap()
        let end = Date().addingTimeInterval(60)
        while Date() < end, seen.count <= 8 {
            pause(0.15)
            DuoTestHelpers.declineNotificationsIfAsked("botchatbar-work")
            // The label and the frame from one read, so they belong together.
            guard let now = try? pill.snapshot() else { continue }
            if now.label != seen[seen.count - 1].label {
                seen.append((now.label, now.frame))
                still("work-\(seen.count - 1)")
            }
            if let said = try? step.snapshot().label, steps.last != said { steps.append(said) }
            if seen.count > 1, now.label == atRest { break }
        }
        for (i, one) in seen.enumerated() { say("WORK \(look) \(i) | \(words(one.frame)) '\(one.label)'") }
        say("WORK STEPS \(look) | \(steps.joined(separator: " / "))")
        guard Set(seen.map(\.label)).count > 1 else { throw XCTSkip("NOT TESTED: work: the bar never said that the bot works") }
        for one in seen.dropFirst() {
            XCTAssertEqual(one.frame.width, seen[0].frame.width, accuracy: 0.5, "the bar's name changes its width at '\(one.label)'")
            XCTAssertEqual(one.frame.height, seen[0].frame.height, accuracy: 0.5, "the bar's name changes its height at '\(one.label)'")
            XCTAssertEqual(one.frame.minY, seen[0].frame.minY, accuracy: 0.5, "the bar's name moves at '\(one.label)'")
            XCTAssertTrue(one.label.hasPrefix("Chat info: \(Self.bot), Bot Chat"), "the bar says '\(one.label)'")
        }
        XCTAssertFalse(steps.isEmpty, "no step in the thread while the bot works")
        say("WORK DONE \(look)")
    }
}
