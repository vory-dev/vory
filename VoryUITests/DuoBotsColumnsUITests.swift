import XCTest

/// The Bots tab in two columns on the open Duo: the list beside the page that's open, or over it with the Duo held upright (#725).
///
/// Most run in the demo: its Gizmo has a Bot Chat, its other bots open their page. The groups, New Bot, the remembered list and the streaming reply
/// need the mock (HERMES_E2E_URL / TOKEN / BUNDLE), the last with many bots (--extra-bots). The runner presses for `SPLIT81 CUE <n>
/// <open|closed|rotate>`, counted through the whole run. HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class DuoBotsColumnsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }
    private enum Pose: String { case closed, upright = "open-upright", side = "open-side", other }
    private static var cues = 0

    override func setUp() { continueAfterFailure = false }

    // MARK: Reading

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ words: String) { print("BOTSCOLUMNS \(look) \(words)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private func f(_ r: CGRect) -> String { String(format: "%.1f..%.1f x %.1f..%.1f", r.minX, r.maxX, r.minY, r.maxY) }
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "botscolumns-\(look)-\(name)", app: app) }

    private var pose: Pose {
        let s = app.windows.firstMatch.frame.size
        if min(s.width, s.height) < 550 { return .closed }
        if s.width >= 600, s.width < 700, s.height > 900 { return .upright }
        return s.width > 900 && s.height >= 600 && s.height < 700 ? .side : .other
    }

    private static let isRow = NSPredicate(format: "identifier BEGINSWITH 'bots.row.' OR identifier BEGINSWITH 'bots.group.'")
    private var rows: XCUIElementQuery { app.buttons.matching(Self.isRow) }
    private var cells: [CGRect] { app.cells.containing(Self.isRow).allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 }.map(\.frame) }
    private var gizmo: XCUIElement { any("bots.row.gizmo") }
    private var quill: XCUIElement { any("bots.row.quill") }
    private var group: XCUIElement { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH 'Weekend projects,'")).firstMatch }
    private var noChat: XCUIElement { any("bots.noChat") }
    private var pill: XCUIElement { any("chat.titlePill") }
    /// The bot's page is what's open.
    private var profile: XCUIElement { app.staticTexts["Profile"].firstMatch }
    private var groupField: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Message the group' OR value == 'Message the group'")).firstMatch
    }
    /// Its first row can be tapped, so nothing lies over the list.
    private var listShows: Bool { rows.allElementsBoundByIndex.contains { $0.exists && $0.isHittable } }
    private var chosen: [String] { rows.allElementsBoundByIndex.filter { $0.exists && $0.isSelected }.map(\.identifier) }
    /// Each row in view, with where it begins.
    private func places() -> [String: CGFloat] {
        Dictionary(rows.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }.map { ($0.identifier, $0.frame.minY) }) { a, _ in a }
    }
    /// Every row that's in both stands where it stood.
    private func assertNoneMoved(since before: [String: CGFloat], _ part: String) {
        let now = places(), both = Set(now.keys).intersection(before.keys)
        XCTAssertGreaterThan(both.count, 1, "\(part): the rows of before aren't in view")
        for id in both { XCTAssertEqual(now[id]!, before[id]!, accuracy: 1, "\(part): \(id) moved") }
    }
    private func hasNoBack(_ part: String) { XCTAssertNil(app.appBack(timeout: 1.5), "\(part): the only page beside the list has a Back") }

    // MARK: Doing

    private func openTheTab(_ part: String, _ want: Pose?, mock: Bool = false, tab: String = "bots", extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment, bundle = e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        let args = ["-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none", "-colorSchemePreference", look] + extra
        app.launchArguments = (mock ? ["-vory-demo-gateway", try address(), e["HERMES_E2E_TOKEN"] ?? "", "Workshop"] : ["-vory-demo"]) + args
        func start() throws {
            app.launch()
            if tab == "bots" { guard rows.firstMatch.waitForExistence(timeout: 40) else { throw nothing("\(part): no row in the list") } }
            else { guard app.collectionViews.cells.firstMatch.waitForExistence(timeout: 40) else { throw nothing("\(part): no row in Chats") } }
            pause(2)
        }
        try start()
        if let want, Self.cues > 0, pose != want {
            // The test before this one left the Duo closed or turned. The app starts anew once it's put right.
            if pose == .closed { cue("open"); _ = wait(50) { pose != .closed } }
            try turn(until: want, part)
            app.terminate()
            try start()
        }
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) \(pose.rawValue) window \(Int(w.width))x\(Int(w.height))")
        guard want.map({ $0 == pose }) ?? [.side, .upright].contains(pose) else { throw nothing("\(part): needs the Duo \(want?.rawValue ?? "open")") }
    }
    private func address() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], !url.isEmpty, e["HERMES_E2E_TOKEN"]?.isEmpty == false else { throw nothing("needs the mock (HERMES_E2E_URL / TOKEN)") }
        return url
    }
    private final class Answer: @unchecked Sendable { var isGood = false }
    private func ask(_ address: String) -> Bool {
        guard let url = URL(string: address) else { return false }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { _, response, _ in
            answer.isGood = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        return done.wait(timeout: .now() + 12) == .success && answer.isGood
    }
    /// The runner presses the button this names.
    private func cue(_ button: String) { Self.cues += 1; print("SPLIT81 CUE \(Self.cues) \(button)"); fflush(nil) }
    private func press(_ button: String, until want: Pose, _ part: String) throws {
        cue(button)
        pause(8)
        guard wait(50, until: { pose == want }) else { throw nothing("\(part): the Duo isn't \(want.rawValue) after \(button)") }
        pause(2)
    }
    private func turn(until want: Pose, _ part: String) throws {
        for _ in 0..<3 where pose != want {
            cue("rotate")
            _ = wait(40) { pose == want }
        }
        guard pose == want else { throw nothing("\(part): the Duo didn't turn to \(want.rawValue)") }
        pause(2)
    }
    private func enter(_ words: String, _ part: String) throws {
        let field = app.focusComposer(timeout: 10)
        guard field.exists else { throw nothing("\(part): no message field") }
        guard app.emptyComposer(field) else { throw nothing("\(part): the field isn't empty") }
        field.tap()
        field.typeText(words)
        guard field.value as? String == words else { throw nothing("\(part): the field has '\(field.value as? String ?? "")'") }
    }
    /// What the chat's field holds now, at rest or in use.
    private func typed() -> String {
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        if field.exists { return field.value as? String ?? "" }
        let rest = any("composer.pill")
        return rest.exists ? "\(rest.label) \(rest.value as? String ?? "")" : ""
    }
    private func tapSend(_ part: String) throws {
        let button = app.buttons["composer.send"].firstMatch
        guard button.waitForExistence(timeout: 5), button.isEnabled else { throw nothing("\(part): nothing to send with") }
        button.tap()
        for _ in 0..<3 { pause(1); DuoTestHelpers.declineNotificationsIfAsked("botscolumns \(part), after the send") }
    }
    /// New Message from this tab, sent, with the chat it opens in front. `byKey` for Command-N: on its side a group that's open leaves no button for it.
    private func newMessage(_ text: String, _ part: String, byKey: Bool = false) throws {
        let compose = any("chats.new"), words = app.textViews.matching(identifier: "newchat.text").firstMatch, send = any("newchat.send")
        guard byKey || wait(8, until: { compose.exists && compose.isHittable }) else { throw nothing("\(part): New Message can't be tapped") }
        if byKey { app.typeKey("n", modifierFlags: .command) } else { compose.tap() }
        guard words.waitForExistence(timeout: 10) else { throw nothing("\(part): New Message didn't open") }
        words.tap()
        words.typeText(text)
        guard wait(5, until: { send.exists && send.isEnabled && send.isHittable }) else { throw nothing("\(part): New Message can't be sent") }
        send.tap()
        for _ in 0..<3 { pause(1); DuoTestHelpers.declineNotificationsIfAsked("botscolumns \(part), after New Message") }
        XCTAssertTrue(wait(15) { pill.exists && !noChat.exists }, "New Message opens no chat on this tab")
        pause(1.5)
    }
    private func bots(_ part: String) throws -> XCUIElement { try tab("Bots", part) }
    /// A tab in the bar, or in the strip at the side, whose buttons are in no tab bar.
    private func tab(_ title: String, _ part: String) throws -> XCUIElement {
        let inBar = app.tabBars.buttons.matching(XCUIApplication.stockTab(title)).firstMatch, edge = app.windows.firstMatch.frame.maxX - 120
        func find() -> XCUIElement? {
            if inBar.exists, inBar.isHittable { return inBar }
            return app.buttons.matching(NSPredicate(format: "identifier == '' AND label BEGINSWITH %@", title)).allElementsBoundByIndex.first {
                $0.exists && $0.isHittable && $0.frame.midX >= edge && TabTitles.exactOrBadgedID(forLabel: $0.label) != nil
            }
        }
        var found: XCUIElement?
        guard wait(8, until: { found = find(); return found != nil }), let found else { throw nothing("\(part): the \(title) tab can't be tapped") }
        return found
    }
    /// The keyboard lies over the tabs. It's up after typing, and by itself where the simulator has the Mac's keyboard: a chat opened then may
    /// take the cursor while it loads.
    private func putTheKeyboardAway(_ part: String) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists, !keyboard.frame.isEmpty else { return }
        say("KEYBOARD \(part) | up over the tabs, swiped away")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.9)))
        pause(1.5)
    }

    // MARK: Where things stand

    /// Nothing chosen, on its side: the list in its column, and beside it the page that says so.
    func testOnItsSideTheListStandsBesideAnEmptyPage() throws {
        try openTheTab("empty-side", .side)
        defer { app.terminate() }
        still("empty-side")
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "there's no empty page beside the list")
        let row = try XCTUnwrap(cells.first), window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(row.width, 456, "the list isn't in a column: \(f(row))")
        XCTAssertGreaterThan(noChat.frame.midX, row.maxX, "the empty page isn't beside the list: \(f(noChat.frame))")
        XCTAssertTrue(listShows, "the list can't be tapped")
        XCTAssertEqual(chosen, [], "a row is chosen, and nothing is open")
        say("EMPTY SIDE DONE | row \(f(row)), empty page \(f(noChat.frame)), window \(f(window))")
    }

    /// The same upright, where the list stands over that page.
    func testUprightTheListStandsOverAnEmptyPage() throws {
        try openTheTab("empty-upright", .upright)
        defer { app.terminate() }
        still("empty-upright")
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "there's no empty page behind the list")
        let row = try XCTUnwrap(cells.first)
        XCTAssertLessThanOrEqual(row.width, 345, "the list isn't in a column: \(f(row))")
        XCTAssertTrue(listShows, "the list can't be tapped")
        say("EMPTY UPRIGHT DONE | row \(f(row))")
    }

    /// Once the app has been started on Bots upright, the split view puts the list away by itself at each later first visit (#1145). By a tap from
    /// Home and with no page open, the list is there all the same.
    func testUprightBotsFromHomeHasItsList() throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        defer { app.terminate() }
        let start = ["-vory-demo", "-companionPromptShown", "YES", "-restore.openChat", "none", "-colorSchemePreference", look, "-launchTab"]
        for n in 1...3 {
            app.launchArguments = start + ["bots"]
            app.launch()
            guard wait(40, until: { listShows }) else { throw nothing("from-home: no list on Bots to begin with, start \(n)") }
            guard pose == .upright else { throw nothing("from-home: needs the Duo open-upright") }
            pause(2)
            app.launchArguments = start + ["dashboard"]
            app.launch()
            guard any("home.heading").waitForExistence(timeout: 40) else { throw nothing("from-home: Home didn't come up, start \(n)") }
            pause(2)
            try bots("from-home").tap()
            guard noChat.waitForExistence(timeout: 10) else { throw nothing("from-home: no empty page on Bots, start \(n)") }
            pause(4)
            XCTAssertTrue(listShows, "Bots came without its list from Home, start \(n)")
        }
        say("FROM HOME DONE")
    }

    /// At the largest text size the rows still stand in the middle of their column, below the field, and none reaches past it.
    func testTheRowsKeepTheirPlaceAtTheLargestTextSize() throws {
        try openTheTab("largest", .side, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        defer { app.terminate() }
        still("largest")
        let field = app.searchFields.firstMatch, all = cells
        guard field.exists, field.frame.width > 0 else { throw nothing("largest: no search field to measure to") }
        guard let first = all.first, first.height > 150 else { throw nothing("largest: the text isn't at its largest size") }
        XCTAssertLessThanOrEqual(first.width, 456, "the list isn't in a column: \(f(first))")
        for c in all {
            let left = c.minX - field.frame.minX, right = field.frame.maxX - c.maxX
            XCTAssertEqual(left, right, accuracy: 1, "\(left) points at the left of a row, \(right) at the right")
        }
        say("LARGEST DONE | \(all.count) rows, the first \(f(first)), field \(f(field.frame))")
    }

    // MARK: What a tap opens

    /// A bot's page stands beside the list without a Back. A chat opened out of it has one, and it leads to that page.
    func testABotsPageStandsBesideTheList() throws {
        try openTheTab("page", .side)
        defer { app.terminate() }
        guard quill.exists, quill.isHittable else { throw nothing("page: no row of a bot without a Bot Chat") }
        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the tap doesn't open the bot's page")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone after the tap")
        XCTAssertEqual(chosen, ["bots.row.quill"])
        hasNoBack("the bot's page")
        still("page")
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Newsletter intro' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')")).firstMatch
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("page: no chat of the bot's on its page") }
        chat.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the bot's chat doesn't open")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone behind the chat")
        try XCTUnwrap(app.appBack(), "a chat over the bot's page has no Back").tap()
        XCTAssertTrue(wait(8) { profile.exists && !pill.exists }, "Back doesn't lead to the bot's page")
        XCTAssertFalse(noChat.exists, "Back closed the bot's page too")
        say("PAGE DONE")
    }

    /// A Bot Chat, another bot's page, a group: each takes the place of the one before, its row is the only one chosen, and no row moves.
    func testEachChoiceTakesTheLastOnesPlace() throws {
        try openTheTab("replace", .side)
        defer { app.terminate() }
        guard gizmo.exists, quill.exists, group.waitForExistence(timeout: 10) else { throw nothing("replace: the three rows aren't in view") }
        let before = places()
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the first tap doesn't open the Bot Chat")
        pause(2)
        XCTAssertTrue(listShows, "the list is gone after the first tap")
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        hasNoBack("the Bot Chat")
        assertNoneMoved(since: before, "after the first tap")
        still("replace-chat")

        // The chat, the page and the settings of one bot are three pages.
        XCTAssertTrue(DuoTestHelpers.openBotPage(app, from: gizmo), "the row's menu has no Bot page")
        XCTAssertTrue(wait(15) { profile.exists && !pill.exists }, "the same bot's page doesn't take its chat's place")
        pause(1.5)
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        gizmo.tap()
        XCTAssertTrue(wait(15) { pill.exists && !profile.exists }, "its chat doesn't take the page's place again")
        pause(1.5)

        quill.tap()
        XCTAssertTrue(wait(15) { profile.exists && !pill.exists }, "the second bot's page doesn't take the chat's place")
        pause(1.5)
        XCTAssertEqual(chosen, ["bots.row.quill"])
        hasNoBack("the second bot's page")
        assertNoneMoved(since: before, "after the second tap")

        let its = group.identifier
        group.tap()
        XCTAssertTrue(wait(15) { groupField.exists && !profile.exists }, "the group doesn't take the page's place")
        pause(1.5)
        XCTAssertEqual(chosen, [its])
        hasNoBack("the group")
        assertNoneMoved(since: before, "after the third tap")
        still("replace-group")
        say("REPLACE DONE | \(before.count) rows")
    }

    /// The Bots tab tapped again closes what's open, and the list stays.
    func testTheTabTappedAgainClosesThePage() throws {
        try openTheTab("again", .side)
        defer { app.terminate() }
        let before = places()
        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the tap doesn't open the bot's page")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone after the tap")
        try bots("again").tap()
        XCTAssertTrue(wait(8) { noChat.exists && !profile.exists }, "the page stays open")
        pause(1)
        XCTAssertEqual(chosen, [], "a row stays chosen")
        assertNoneMoved(since: before, "after the tab")
        say("AGAIN DONE")

        // Where the page's name stands with the list there and with it put away. Only said, nothing is asked of it.
        quill.tap()
        guard profile.waitForExistence(timeout: 15) else { return say("PAGE NAME none, the page didn't open again") }
        pause(1.5)
        func name(_ part: String) {
            let all = app.staticTexts.matching(NSPredicate(format: "label == 'Quill'")).allElementsBoundByIndex.filter { $0.exists && $0.frame.minY < 80 }
            say("PAGE NAME \(part) | \(all.map { f($0.frame) }) list \(listShows ? "there" : "away") rows to \(cells.map(\.maxX).max() ?? 0)")
            still("page-name-\(part)")
        }
        name("list-there")
        let hide = app.buttons["Hide Sidebar"].firstMatch
        if hide.exists, hide.isHittable { hide.tap(); pause(2) }
        name("list-away")
    }

    // MARK: Back to the page underneath

    private var backs: [XCUIElement] { app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.filter { $0.exists && $0.isHittable } }
    /// A bot's page as the only one, and a chat of the bot's over it.
    private func openAChatOverABotsPage(_ part: String) throws {
        quill.tap()
        guard profile.waitForExistence(timeout: 15) else { throw nothing("\(part): the tap doesn't open the bot's page") }
        pause(1.5)
        hasNoBack("\(part): the bot's page")
        try openItsChat("Newsletter intro", part)
    }
    /// A chat's row on the bot's page.
    private func itsRow(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')", title)).firstMatch
    }
    /// A chat by its row on the bot's page that's open.
    private func openItsChat(_ title: String, _ part: String) throws {
        let chat = itsRow(title)
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("\(part): no chat '\(title)' on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 15) else { throw nothing("\(part): the bot's chat doesn't open") }
        pause(1.5)
    }
    /// "Bot page" in the More of the Bot Chat that's open.
    private func openItsBotsPage(_ part: String) throws {
        let more = any("chat.more"), page = app.buttons["Bot page"].firstMatch
        guard wait(5, until: { more.exists && more.isHittable }) else { throw nothing("\(part): no More in the Bot Chat") }
        more.tap()
        guard page.waitForExistence(timeout: 8) else { throw nothing("\(part): no Bot page in More") }
        page.tap()
        guard wait(15, until: { profile.exists && !pill.exists }) else { throw nothing("\(part): Bot page doesn't open it") }
        pause(1.5)
    }
    /// Back, with the time for the film: whether a Back stands on the page underneath while it comes in, only the film shows.
    private func goBack(_ part: String, until isThere: () -> Bool) throws {
        let back = try XCTUnwrap(app.appBack(), "\(part): no Back")
        say("BACK \(part) | tap at \(String(format: "%.3f", Date().timeIntervalSince1970))")
        back.tap()
        XCTAssertTrue(wait(8, until: isThere), "\(part): Back doesn't lead to the page underneath")
        pause(1.5)
        XCTAssertFalse(noChat.exists, "\(part): Back closed the page underneath too")
    }

    /// For the film: the first page comes in without a Back, a bot's, a group's and a chat's. The chat keeps its title's width.
    func testTheFirstPageComesBackWithoutABack() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("first", nil)
        defer { app.terminate() }
        let isUpright = pose == .upright
        try openAChatOverABotsPage("first-bot")
        try goBack("first-bot") { profile.exists && !pill.exists }
        hasNoBack("the bot's page after the chat")

        if isUpright { try showTheList() }
        guard group.waitForExistence(timeout: 10), group.isHittable else { throw nothing("first-group: no row of the group") }
        group.tap()
        guard wait(15, until: { groupField.exists && !profile.exists }) else { throw nothing("first-group: the group doesn't open") }
        pause(1.5)
        if isUpright { try showTheList() }
        try newMessage("A note over the group", "first-group", byKey: !isUpright)
        try goBack("first-group") { groupField.exists && !pill.exists }
        hasNoBack("the group after the chat")

        if isUpright { try showTheList() }
        gizmo.tap()
        guard pill.waitForExistence(timeout: 15) else { throw nothing("first-chat: the Bot Chat doesn't open") }
        pause(1.5)
        let before = pill.frame
        try openItsBotsPage("first-chat")
        try goBack("first-chat") { pill.exists && !profile.exists }
        say("TITLE first-chat | \(f(before)) then \(f(pill.frame))")
        XCTAssertEqual(pill.frame.width, before.width, accuracy: 1, "the title has another width after Back")
        hasNoBack("the chat after its bot's page")
        say("FIRST DONE")
    }

    /// A Bot Chat, its bot's page, and the same Bot Chat from there: the upper one has its Back, and it leads all the way down.
    func testTheSamePageTwiceKeepsItsBack() throws {
        try openTheTab("twice", nil)
        defer { app.terminate() }
        gizmo.tap()
        guard pill.waitForExistence(timeout: 15) else { throw nothing("twice: the Bot Chat doesn't open") }
        pause(1.5)
        let title = pill.label
        guard title.contains("Bot Chat") else { throw nothing("twice: this isn't the Bot Chat: '\(title)'") }
        hasNoBack("the Bot Chat")
        try openItsBotsPage("twice")
        XCTAssertNotNil(app.appBack(), "the bot's page over its chat has no Back")
        try openItsChat("Bot Chat", "twice")
        guard pill.label == title else { throw nothing("twice: this is another chat: '\(pill.label)'") }
        still("twice")
        // On its side the page is scrolled down to that row, and "Profile" at its top is out of the list.
        let row = itsRow("Bot Chat")
        try goBack("twice-chat") { (profile.exists || row.exists) && !pill.exists }
        try goBack("twice-page") { pill.exists && !profile.exists }
        hasNoBack("the Bot Chat at the bottom")
        say("TWICE DONE")
    }

    /// `/new` opens over the chat it was typed in, and New Message over nothing. The next row takes the place of either.
    func testNewChatsOpenBesideTheList() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("new", .side)
        defer { app.terminate() }
        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the tap doesn't open the bot's page")
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Newsletter intro' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')")).firstMatch
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("new: no chat of the bot's on its page") }
        chat.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the bot's chat doesn't open")
        pause(1.5)
        let from = pill.label
        try enter("/new", "new")
        try tapSend("new")
        XCTAssertTrue(wait(12) { pill.exists && pill.label.contains("New chat") }, "/new opens no new chat: '\(pill.exists ? pill.label : "none")'")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone after /new")
        XCTAssertEqual(chosen, [], "a new chat over a bot's chat is marked as somebody's row")
        try XCTUnwrap(app.appBack(), "the new chat has no Back to the one it came from").tap()
        XCTAssertTrue(wait(8) { pill.exists && pill.label == from }, "Back doesn't lead to the chat it came from: '\(pill.exists ? pill.label : "none")'")
        XCTAssertTrue(wait(3) { chosen == ["bots.row.quill"] }, "back in the bot's chat its row isn't marked: \(chosen)")
        gizmo.tap()
        XCTAssertTrue(wait(15) { pill.exists && pill.label.contains("Bot Chat") }, "a row doesn't take the chat's place")
        pause(1)
        hasNoBack("the row after /new")

        try bots("new").tap()
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "the tab doesn't close the page")
        try newMessage("A note from Bots", "new")
        XCTAssertTrue(listShows, "the list is gone after New Message")
        XCTAssertEqual(chosen, [], "a chat from New Message is marked as somebody's row")
        hasNoBack("the new chat")
        still("new")
        quill.tap()
        XCTAssertTrue(wait(15) { profile.exists && !pill.exists }, "a row doesn't take its place")
        say("NEW DONE")
    }

    /// `/new` in a Bot Chat, which goes on for good: no other page opens, and its row stays marked.
    func testNewInABotChatOpensNothing() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("bot-new", .side)
        defer { app.terminate() }
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the tap doesn't open the Bot Chat")
        pause(1.5)
        let title = pill.label
        guard title.contains("Bot Chat") else { throw nothing("bot-new: this isn't the Bot Chat: '\(title)'") }
        try enter("/new", "bot-new")
        try tapSend("bot-new")
        guard wait(8, until: { !typed().contains("/new") }) else { throw nothing("bot-new: the field still has it, so nothing was sent") }
        pause(3)
        still("bot-new")
        XCTAssertTrue(pill.exists && pill.label == title, "another chat is open: '\(pill.exists ? pill.label : "none")'")
        hasNoBack("the Bot Chat after /new")
        XCTAssertTrue(listShows, "the list is gone after /new")
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        say("BOT NEW DONE")
    }

    /// Upright a choice puts the list away. Show Sidebar brings it back, and the row that's open already puts it away again.
    func testUprightAChoicePutsTheListAway() throws {
        try openTheTab("away", .upright)
        defer { app.terminate() }
        let show = app.buttons["Show Sidebar"].firstMatch
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the tap doesn't open the Bot Chat")
        // The split view answers its first columns a moment after it's made.
        pause(4)
        XCTAssertTrue(show.exists && show.isHittable, "there's no Show Sidebar button")
        XCTAssertFalse(listShows, "the list stays over the chat")
        still("away-chat")
        show.tap()
        XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list back")
        pause(1.5)
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        still("away-list")
        let title = pill.label
        gizmo.tap()
        XCTAssertTrue(wait(8) { !listShows }, "the open row doesn't put the list away")
        pause(1)
        XCTAssertTrue(pill.exists && pill.label == title, "another chat is open: '\(pill.exists ? pill.label : "none")'")
        try bots("away").tap()
        XCTAssertTrue(wait(8) { noChat.exists && listShows }, "the tab tapped again doesn't lead to the list")
        say("AWAY DONE")
    }

    /// A tap on the row that's open already leaves the thread where it is, at its end and scrolled up. In large text, so the thread is longer than the page.
    func testATapOnTheOpenRowLeavesTheThread() throws {
        try openTheTab("thread", .side, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        defer { app.terminate() }
        func thread() -> [String: CGFloat] {
            let all = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'thread.row.'")).allElementsBoundByIndex
            return Dictionary(all.filter { $0.exists && $0.isHittable }.map { ($0.identifier, $0.frame.minY) }) { a, _ in a }
        }
        gizmo.tap()
        guard pill.waitForExistence(timeout: 15), wait(10, until: { thread().count > 1 }) else { throw nothing("thread: the Bot Chat isn't open with its messages") }
        pause(2)
        XCTAssertTrue(listShows, "the list is gone after the tap")
        let atEnd = thread()
        for part in ["at its end", "scrolled up"] {
            if part == "scrolled up" { DuoTestHelpers.swipeWindow(app, up: false, tag: "botscolumns", xNormalized: 0.75, pauseSeconds: 2) }
            let before = thread()
            if part == "scrolled up" { guard before != atEnd else { throw nothing("thread: it didn't scroll, so only its end was looked at") } }
            gizmo.tap()
            for _ in 0..<4 {
                pause(0.7)
                let now = thread()
                XCTAssertEqual(Set(now.keys), Set(before.keys), "\(part): other messages are in view after the tap")
                for (id, y) in before { XCTAssertEqual(now[id] ?? -1, y, accuracy: 1, "\(part): \(id) moved") }
            }
        }
        say("THREAD DONE | \(atEnd.count) messages in view")
    }

    /// The group that's open has a newer message than when it opened, so its row holds a changed group. A tap on it leaves the thread where it is.
    func testATapOnTheOpenGroupLeavesItsThread() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let row = try openGroup("Garden plans", words: "The beans are in", "group-thread", events: 60)
        defer { app.terminate() }
        func thread() -> [String: CGFloat] {
            let all = app.staticTexts.matching(NSPredicate(format: "label MATCHES 'Message [0-9]+'")).allElementsBoundByIndex
            return Dictionary(all.filter { $0.exists && $0.isHittable }.map { ($0.label, $0.frame.minY) }) { a, _ in a }
        }
        let field = groupField.exists ? groupField : typedInTheGroup("The beans are in")
        let button = app.buttons.allElementsBoundByIndex.first { $0.exists && $0.isEnabled && $0.isHittable && $0.frame.minX >= field.frame.maxX - 1 && abs($0.frame.midY - field.frame.midY) < 12 }
        guard let button else { throw nothing("group-thread: no send button beside the field") }
        button.tap()
        for _ in 0..<3 { pause(1); DuoTestHelpers.declineNotificationsIfAsked("botscolumns group-thread, after the send") }
        // The bot's answer comes four seconds after the message, and then the row has it.
        guard wait(20, until: { row.label.contains("Got it") }) else { throw nothing("group-thread: the row has no newer message: \(row.label)") }
        pause(3)
        let atEnd = thread()
        DuoTestHelpers.swipeWindow(app, up: false, tag: "botscolumns", xNormalized: 0.75, pauseSeconds: 2)
        let before = thread()
        guard before.count > 1, before != atEnd else { throw nothing("group-thread: it didn't scroll up, \(before.count) messages in view") }
        still("group-thread-before")
        row.tap()
        for _ in 0..<5 {
            pause(0.7)
            let now = thread()
            XCTAssertEqual(Set(now.keys), Set(before.keys), "other messages are in view after the tap")
            for (id, y) in before { XCTAssertEqual(now[id] ?? -1, y, accuracy: 1, "\(id) moved") }
        }
        XCTAssertEqual(chosen, [row.identifier])
        still("group-thread-after")
        say("GROUP THREAD DONE | \(before.count) messages in view, row '\(row.label)'")
    }

    /// With the list put away the title begins 10 to 16 points right of the list button's glass, for a Bot Chat, for another chat and for a
    /// group, which has no Back of its own there. **Green only with the title's commit under it.** Runs on its side and upright.
    func testTheTitleStandsBesideTheListButton() throws {
        try openTheTab("title", nil)
        defer { app.terminate() }
        let want = pose, show = app.buttons["Show Sidebar"].firstMatch, hide = app.buttons["Hide Sidebar"].firstMatch
        func putAway() throws {
            if want == .side { guard wait(5, until: { hide.exists && hide.isHittable }) else { throw nothing("title: no button puts the list away") }; hide.tap() }
            XCTAssertTrue(wait(8) { !listShows }, "the list stays")
            pause(1.5)
        }
        func look(_ what: String, _ title: XCUIElement) {
            XCTAssertTrue(title.exists, "\(what): no title")
            XCTAssertTrue(show.exists && show.isHittable, "\(what): no list button")
            // From the end of the button's glass, 4 points past its frame.
            let gap = title.frame.minX - (show.frame.maxX + 4)
            say("TITLE \(what) | button \(f(show.frame)), title \(f(title.frame)), gap \(gap)")
            still("title-\(want.rawValue)-\(what)")
            XCTAssertTrue((10...16).contains(gap), "\(what): the title begins \(gap) points right of the list button's glass")
        }
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the tap doesn't open the Bot Chat")
        pause(4)
        try putAway()
        look("bot-chat", pill)
        show.tap()
        XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list back")

        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the tap doesn't open the bot's page")
        pause(1.5)
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Newsletter intro' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')")).firstMatch
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("title: no chat of the bot's on its page") }
        chat.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the bot's chat doesn't open")
        pause(2)
        if want == .side { try putAway() }
        // Over the bot's page there's a Back too, so the title begins behind the last button of the two.
        let back = try XCTUnwrap(app.appBack(), "a chat over the bot's page has no Back")
        let end = max(show.exists ? show.frame.maxX : 0, back.frame.minX < pill.frame.minX ? back.frame.maxX : 0)
        say("TITLE chat | button \(show.exists ? f(show.frame) : "none"), Back \(f(back.frame)), title \(f(pill.frame))")
        still("title-\(want.rawValue)-chat")
        XCTAssertGreaterThanOrEqual(pill.frame.minX, end, "the title lies over a button")
        show.tap()
        XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list back")

        group.tap()
        XCTAssertTrue(wait(15) { groupField.exists }, "the group doesn't open")
        pause(2)
        if want == .side { try putAway() }
        XCTAssertNil(app.appBack(ids: ["group.back", "BackButton", "chat.back", "page.back"], timeout: 1), "the only page beside the list has a Back")
        look("group", any("group.header"))
        say("TITLE DONE")
    }

    /// Puts the list away on the open Duo on its side, by the system's own button.
    private func hideTheList(_ part: String) throws {
        let hide = app.buttons["Hide Sidebar"].firstMatch
        guard wait(5, until: { hide.exists && hide.isHittable }) else { throw nothing("\(part): no button puts the list away") }
        hide.tap()
        guard wait(8, until: { !listShows }) else { throw nothing("\(part): the list doesn't go") }
        pause(1.5)
    }

    /// The list put away beside a group: from the group there's a way to it, and once the group is closed, from the empty page too.
    func testAListThatsPutAwayCanBeBroughtBack() throws {
        try openTheTab("hidden", .side)
        defer { app.terminate() }
        let show = app.buttons["Show Sidebar"].firstMatch
        guard group.waitForExistence(timeout: 10), group.isHittable else { throw nothing("hidden: no row of the group") }
        group.tap()
        XCTAssertTrue(groupField.waitForExistence(timeout: 15), "the tap doesn't open the group")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone after the tap")
        try hideTheList("hidden")
        XCTAssertTrue(show.exists && show.isHittable, "the group has no way to the list")
        still("hidden-group")
        try bots("hidden").tap()
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "the tab doesn't close the group")
        pause(1.5)
        say("HIDDEN empty page: the list \(listShows ? "there" : "away"), Show Sidebar \(show.exists && show.isHittable ? "there" : "missing")")
        still("hidden-empty")
        if !listShows {
            XCTAssertTrue(show.exists && show.isHittable, "the empty page has no way to the list")
            show.tap()
            XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list")
        }
        say("HIDDEN DONE")
    }

    /// Search in the side strip brings a list that was put away, with its field in use.
    func testSearchInTheStripBringsTheList() throws {
        try openTheTab("search", .side)
        defer { app.terminate() }
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "there's no empty page beside the list")
        try hideTheList("search")
        let search = any("chats.search")
        guard wait(5, until: { search.exists && search.isHittable }) else { throw nothing("search: no Search in the strip") }
        search.tap()
        XCTAssertTrue(wait(8) { listShows }, "Search doesn't bring the list")
        let field = app.searchFields.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the search field isn't in use")
        still("search")
        say("SEARCH DONE")
    }

    /// Upright, the list asked for over a chat: after a trip to the Home Screen both stand as they stood.
    func testTheListOverAPageIsThereAfterTheHomeScreen() throws {
        try openTheTab("home", .upright)
        defer { app.terminate() }
        let show = app.buttons["Show Sidebar"].firstMatch
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the tap doesn't open the Bot Chat")
        // The split view answers its first columns a moment after it's made.
        pause(4)
        XCTAssertTrue(show.exists && show.isHittable, "there's no Show Sidebar button")
        show.tap()
        XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list")
        pause(1.5)
        let title = pill.label, before = places()
        XCUIDevice.shared.press(.home)
        guard wait(10, until: { app.state != .runningForeground }) else { throw nothing("home: the app didn't go away") }
        pause(4)
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 15) else { throw nothing("home: the app didn't come back") }
        pause(2.5)
        still("home")
        XCTAssertTrue(listShows, "the list went while the app was away")
        XCTAssertTrue(pill.exists && pill.label == title, "another page is open: '\(pill.exists ? pill.label : "none")'")
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        assertNoneMoved(since: before, "after the Home Screen")
        say("HOME DONE")
    }

    /// Three pinned faces stand in one row inside the column, and the open one is marked like a row.
    func testPinnedFacesStandInTheColumn() throws {
        try openTheTab("faces", .side)
        defer { app.terminate() }
        guard gizmo.exists, quill.exists, group.waitForExistence(timeout: 10) else { throw nothing("faces: the three rows aren't in view") }
        let its = group.identifier.replacingOccurrences(of: "bots.group.", with: "")
        for row in [gizmo, quill, group] {
            row.press(forDuration: 1.2)
            let pin = app.buttons["Pin"].firstMatch
            guard pin.waitForExistence(timeout: 8) else { throw nothing("faces: no Pin in the menu") }
            pin.tap()
            pause(1)
        }
        let faces = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.pin.'"))
        guard wait(8, until: { faces.count == 3 }) else { throw nothing("faces: \(faces.count) faces for three pins") }
        still("faces")
        let frames = faces.allElementsBoundByIndex.map(\.frame), field = app.searchFields.firstMatch.frame, column = cells.first ?? .zero
        for r in frames {
            XCTAssertEqual(r.minY, frames[0].minY, accuracy: 1, "the three don't stand in one row: \(frames.map(f))")
            XCTAssertTrue(r.minX >= max(column.minX, field.minX - 4.5) && r.maxX <= min(column.maxX, field.maxX + 4.5), "a face reaches past the column: \(f(r)), column \(f(column)), field \(f(field))")
        }
        XCTAssertLessThanOrEqual(field.width, 456, "the list isn't in a column: \(f(field))")
        let face = any("bots.pin.bot.gizmo")
        face.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "a face doesn't open the Bot Chat")
        pause(1.5)
        XCTAssertTrue(face.isSelected, "the open face isn't marked")
        XCTAssertEqual(faces.allElementsBoundByIndex.filter(\.isSelected).count, 1, "another face is marked too")
        still("faces-chosen")
        say("FACES DONE | \(frames.map(f)), group \(its)")
    }

    // MARK: A group that's deleted while its page is open

    private func makeGroup(_ name: String, events: Int) throws {
        guard let url = URL(string: try address() + "/api/_mock/rooms") else { throw nothing("no address for the mock") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "handles": ["default", "work"], "events": events] as [String: Any])
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            answer.isGood = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["room"] != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard answer.isGood else { throw nothing("the mock made no group \(name)") }
    }
    private func groupRow(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
    }
    /// The group `name` made and open beside the list, with `words` in its field.
    private func openGroup(_ name: String, words: String?, _ part: String, events: Int = 2, extra: [String] = []) throws -> XCUIElement {
        try makeGroup(name, events: events)
        try openTheTab(part, .side, mock: true, extra: extra)
        let row = groupRow(name)
        guard row.waitForExistence(timeout: 20) else { throw nothing("\(part): the group isn't in view") }
        row.tap()
        XCTAssertTrue(groupField.waitForExistence(timeout: 15), "the tap doesn't open the group")
        pause(1.5)
        XCTAssertTrue(listShows, "the list is gone after the tap")
        XCTAssertTrue(row.isSelected, "the group's row isn't marked")
        if let words {
            groupField.tap()
            groupField.typeText(words)
            guard wait(5, until: { typedInTheGroup(words).exists }) else { throw nothing("\(part): the field doesn't have the words") }
        }
        return row
    }
    private func typedInTheGroup(_ words: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", words)).firstMatch }

    /// From its row here: the page closes, words in its field or not.
    func testAGroupDeletedHereClosesItsPage() throws {
        let words = "Not sent yet"
        let row = try openGroup("Attic plans", words: words, "deleted-here")
        defer { app.terminate() }
        row.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        guard delete.waitForExistence(timeout: 8) else { throw nothing("deleted-here: no Delete in the group's menu") }
        delete.tap()
        let question = app.alerts["Delete group chat?"].firstMatch
        guard question.waitForExistence(timeout: 8) else { throw nothing("deleted-here: no question before the delete") }
        question.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(wait(10) { !row.exists }, "the group stays in the list")
        XCTAssertTrue(wait(5) { noChat.exists && !typedInTheGroup(words).exists }, "the deleted group's page stays open")
        XCTAssertEqual(chosen, [])
        say("DELETED HERE DONE")
    }

    /// From the Chats list, while its page is open on Bots: that page closes too.
    func testAGroupDeletedInChatsClosesItsPageOnBots() throws {
        let name = "Porch plans"
        _ = try openGroup(name, words: nil, "deleted-chats")
        defer { app.terminate() }
        let chats = try tab("Chats", "deleted-chats")
        chats.tap()
        let row = app.chatListRows(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        // The Chats list has groups only with its "Group chats" filter on.
        if !row.waitForExistence(timeout: 3) {
            guard let view = app.chatsFilterButton(timeout: 20) else { throw nothing("deleted-chats: no filters in Chats") }
            view.tap()
            let filters = app.buttons.matching(NSPredicate(format: "identifier != 'chats.view' AND (identifier == 'chats.filters' OR label BEGINSWITH 'Filter')")).firstMatch
            for next in [filters, any("Group chats")] {
                guard next.waitForExistence(timeout: 10) else { still("deleted-chats-filter"); throw nothing("deleted-chats: no \(next)") }
                pause(1)
                next.tap()
            }
            pause(1)
        }
        guard row.waitForExistence(timeout: 15), row.isHittable else { still("deleted-chats-list"); throw nothing("deleted-chats: no row of the group in Chats") }
        row.press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        guard delete.waitForExistence(timeout: 8) else { throw nothing("deleted-chats: no Delete in the group's menu") }
        delete.tap()
        let question = app.alerts["Delete group chat?"].firstMatch
        guard question.waitForExistence(timeout: 8) else { throw nothing("deleted-chats: no question before the delete") }
        question.buttons["Delete"].firstMatch.tap()
        guard wait(10, until: { !row.exists }) else { return XCTFail("the group stays in Chats") }
        try bots("deleted-chats").tap()
        XCTAssertTrue(wait(10) { listShows && noChat.exists && !groupField.exists }, "the deleted group's page stays open on Bots")
        XCTAssertEqual(chosen, [])
        say("DELETED CHATS DONE")
    }

    /// What puts the keyboard away in a group: a swipe down in its thread, a tap there, and the swipe in one that's long enough to scroll.
    /// It says what happened and judges nothing.
    func testWhatPutsTheKeyboardAwayInAGroup() throws {
        let words = "Not sent yet", short = "Short plans", long = "Long plans"
        try makeGroup(long, events: 40)
        _ = try openGroup(short, words: nil, "group-keyboard")
        defer { app.terminate() }
        let keyboard = app.keyboards.firstMatch, window = app.windows.firstMatch
        func isUp() -> Bool { keyboard.exists && !keyboard.frame.isEmpty && keyboard.frame.minY < window.frame.maxY }
        func type(_ part: String) throws {
            groupField.tap()
            groupField.typeText(words)
            guard wait(5, until: { typedInTheGroup(words).exists }) else { throw nothing("group-keyboard \(part): the field doesn't have the words") }
            guard isUp() else { throw nothing("group-keyboard \(part): no keyboard on the screen") }
            pause(1)
            still("group-keyboard-\(part)-up")
        }
        func swipe() {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.2))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.9)))
        }
        func tell(_ part: String) {
            pause(2)
            say("KEYBOARD IN A GROUP \(part) | there: \(isUp() ? "yes" : "no") \(keyboard.exists ? f(keyboard.frame) : "-") words kept \(typedInTheGroup(words).exists)")
            still("group-keyboard-\(part)")
        }
        try type("short")
        swipe()
        tell("short-swipe")
        if !isUp() { groupField.tap(); pause(1.5) }
        guard isUp() else { throw nothing("group-keyboard: it doesn't come back for the tap") }
        // In the thread, right over the field: a group of two messages has nothing there.
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: groupField.frame.midX, dy: groupField.frame.minY - 30)).tap()
        tell("short-tap")
        let row = groupRow(long)
        guard wait(5, until: { row.exists && row.isHittable }) else { throw nothing("group-keyboard: the long group's row can't be tapped") }
        row.tap()
        guard wait(15, until: { row.isSelected && groupField.exists }) else { throw nothing("group-keyboard: the long group doesn't open") }
        pause(2)
        try type("long")
        swipe()
        tell("long-swipe")
        say("KEYBOARD IN A GROUP DONE")
    }

    /// On another device, with nothing typed: the page closes too.
    func testAGroupDeletedElsewhereClosesItsPage() throws {
        let row = try openGroup("Cellar plans", words: nil, "deleted-there")
        defer { app.terminate() }
        guard ask(try address() + "/mock/disband-room?room=Cellar%20plans") else { throw nothing("deleted-there: the mock deleted no group") }
        XCTAssertTrue(wait(10) { !row.exists }, "the group stays in the list")
        XCTAssertTrue(wait(5) { noChat.exists && !groupField.exists }, "the deleted group's page stays open")
        XCTAssertEqual(chosen, [])
        say("DELETED THERE DONE")
    }

    /// The same with words in the field: they stay, and so does the page. No row is marked.
    func testAGroupDeletedElsewhereKeepsUnsentWords() throws {
        let words = "Not sent yet"
        let row = try openGroup("Roof plans", words: words, "deleted-words")
        defer { app.terminate() }
        guard ask(try address() + "/mock/disband-room?room=Roof%20plans") else { throw nothing("deleted-words: the mock deleted no group") }
        guard wait(10, until: { !row.exists }) else { return XCTFail("the group stays in the list") }
        for _ in 0..<4 {
            pause(1)
            XCTAssertTrue(typedInTheGroup(words).exists, "the words went with the group")
        }
        XCTAssertFalse(noChat.exists, "the page closed over unsent words")
        XCTAssertEqual(chosen, [])
        say("DELETED WORDS DONE")
    }

    /// Upright, a group open and a chat from New Message over it. The list, which has New Message there, goes as the chat opens.
    private func openAChatOverTheGroup(_ name: String, _ part: String) throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try makeGroup(name, events: 2)
        try openTheTab(part, .upright, mock: true)
        let row = groupRow(name)
        guard row.waitForExistence(timeout: 20), row.isHittable else { throw nothing("\(part): the group isn't in view") }
        row.tap()
        XCTAssertTrue(groupField.waitForExistence(timeout: 15), "the tap doesn't open the group")
        pause(4)
        try showTheList()
        try newMessage("A note over the group", part)
        XCTAssertTrue(wait(8) { !listShows }, "the list stays over the new chat")
    }
    private func showTheList() throws {
        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(wait(5) { show.exists && show.isHittable }, "there's no Show Sidebar button")
        show.tap()
        XCTAssertTrue(wait(8) { listShows }, "Show Sidebar doesn't bring the list")
        pause(1)
    }

    /// On another device, while a chat from New Message stands over it. The list has read it before the Back: that closes the group with the chat, and
    /// the next tap opens its page.
    func testBackToAGroupDeletedElsewhereClosesIt() throws {
        defer { app?.terminate() }
        try openAChatOverTheGroup("Shed plans", "deleted-under")
        let row = groupRow("Shed plans")
        guard ask(try address() + "/mock/disband-room?room=Shed%20plans") else { throw nothing("deleted-under: the mock deleted no group") }
        // Only a list that's shown reads the groups.
        try showTheList()
        guard wait(15, until: { !row.exists }) else { throw nothing("deleted-under: the list still has the group") }
        XCTAssertTrue(pill.exists, "the new chat went with the group under it")
        // A tap beside the list puts it away.
        let window = app.windows.firstMatch.frame, end = app.searchFields.firstMatch.frame.maxX + 20
        guard window.maxX - end > 40 else { throw nothing("deleted-under: nothing beside the list, \(f(window)), list to \(end)") }
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: (end + window.maxX) / 2, dy: window.midY)).tap()
        guard wait(8, until: { !listShows }) else { throw nothing("deleted-under: the list doesn't go") }
        pause(1.5)
        XCTAssertTrue(pill.exists, "the new chat went with the list")
        try XCTUnwrap(app.appBack(), "the new chat has no Back").tap()
        XCTAssertTrue(wait(8) { noChat.exists && !pill.exists && !groupField.exists }, "the deleted group's page stays open")
        XCTAssertTrue(wait(5) { listShows }, "the list isn't there")
        still("deleted-under")
        XCTAssertFalse(row.exists, "the group is in the list again")
        XCTAssertEqual(chosen, [], "a row is marked and no page is open")
        any("bots.row.work").tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the next tap opens nothing")
        say("DELETED UNDER DONE")
    }

    /// The same with the list away all the time. Nobody reads the groups then, so Back leads to the deleted group's page (#1084). It closes once the
    /// list is shown.
    func testADeletedGroupClosesOnceTheListIsShown() throws {
        defer { app?.terminate() }
        try openAChatOverTheGroup("Yard plans", "deleted-away")
        guard ask(try address() + "/mock/disband-room?room=Yard%20plans") else { throw nothing("deleted-away: the mock deleted no group") }
        pause(4)
        try XCTUnwrap(app.appBack(), "the new chat has no Back").tap()
        XCTAssertTrue(wait(8) { !pill.exists }, "Back doesn't leave the new chat")
        pause(3)
        let stays = groupField.exists
        say("AWAY after Back: the deleted group's page \(stays ? "there" : "closed")")
        still("deleted-away-back")
        if stays { try showTheList() }
        XCTAssertTrue(wait(15) { noChat.exists && !groupField.exists }, "the deleted group's page stays open beside the list")
        XCTAssertTrue(listShows, "the list isn't there")
        XCTAssertFalse(groupRow("Yard plans").exists, "the group is in the list")
        still("deleted-away")
        say("DELETED AWAY DONE")
    }

    // MARK: Fold and turn

    /// Closed and open again, twice: the page that's there stays each time. A stack that's made anew may lose it now and then, so once says little.
    private func foldTwice(_ part: String, _ isThere: () -> Bool) throws {
        for time in 1...2 {
            for (button, want) in [("closed", Pose.closed), ("open", .side)] {
                try press(button, until: want, part)
                let stays = wait(8, until: isThere)
                still("\(part)-\(want.rawValue)-\(time)")
                sayStack("\(part) \(want.rawValue) \(time)")
                XCTAssertTrue(stays, "\(part), \(want.rawValue), fold \(time): the page is gone\(listShows ? ", the list stands there" : "")")
            }
        }
    }
    /// What the stacks did, by the app's own notes (`-vory-path-probe`): made, a write let go, made again.
    private func sayStack(_ part: String, _ last: Int = 10) { say("STACK \(part) | \(stackNotes.suffix(last).joined(separator: " | "))") }
    private var stackNotes: [String] {
        let notes = any("debug.chatpath")
        return notes.exists ? notes.label.split(separator: "\n").map(String.init).filter { $0.contains("folded") || $0.contains("detail") || $0.contains("place") } : []
    }
    private static let probe = ["-vory-path-probe"]
    /// A chat on the closed Duo has the strip to itself: whether the tabs stand in it all the same.
    private var tabsStandInTheChat: Bool {
        let edge = app.windows.firstMatch.frame.maxX - 80
        return app.buttons.matching(NSPredicate(format: "label IN {'Tasks', 'Home'}")).allElementsBoundByIndex.contains { $0.exists && $0.isHittable && $0.frame.minX >= edge }
    }
    private func sayTabs(_ part: String) { say("TABS in the chat \(tabsStandInTheChat ? "yes" : "no") | \(part)") }
    /// The tabs stand in the chat: does Home lead to its page and Bots back to the chat with its Back, and what do they lie over with the
    /// keyboard up?
    private func useTheTabs(_ part: String) throws {
        let keys = app.keyboards.firstMatch
        try tab("Home", part).tap()
        pause(2)
        let left = !pill.exists
        still("\(part)-home")
        try bots(part).tap()
        let isBack = wait(8) { pill.exists }
        pause(2)
        say("TABS USED \(part) | Home in front \(left), the chat there again \(isBack), its Back \(app.appBack(timeout: 1) != nil), tabs after it \(tabsStandInTheChat ? "yes" : "no")")
        still("\(part)-back")
        XCTAssertTrue(left && isBack, "\(part): a tab that stands in the chat leads nowhere")
        app.focusComposer(timeout: 5).tap()
        pause(2)
        say("TABS USED \(part) | keyboard \(keys.exists ? "\(keys.frame)" : "none"), tabs with it \(tabsStandInTheChat ? "yes" : "no")")
        still("\(part)-keyboard")
        putTheKeyboardAway(part)
    }

    private func openTheGroup(_ words: String, _ part: String) throws {
        guard group.waitForExistence(timeout: 10), group.isHittable else { throw nothing("\(part): no row of the group") }
        group.tap()
        XCTAssertTrue(groupField.waitForExistence(timeout: 15), "the tap doesn't open the group")
        pause(1.5)
        try typeInTheGroup(words, part)
    }
    private func typeInTheGroup(_ words: String, _ part: String) throws {
        groupField.tap()
        groupField.typeText(words)
        guard wait(5, until: { typedInTheGroup(words).exists }) else { throw nothing("\(part): the field doesn't have the words") }
    }
    private func openQuillsPage(_ part: String) {
        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "\(part): the tap doesn't open the bot's page")
        pause(1.5)
    }
    /// The chat of the demo that's open in Chats.
    private static let trip = "Packing list for the lake weekend"
    private var tripRow: XCUIElement { app.chatListRows(NSPredicate(format: "label CONTAINS %@", Self.trip)).firstMatch }
    private func openTheTrip(_ part: String) throws {
        guard tripRow.waitForExistence(timeout: 10), tripRow.isHittable else { throw nothing("\(part): no row of the chat") }
        tripRow.tap()
        guard wait(15, until: { pill.exists && pill.label.contains(Self.trip) }) else { throw nothing("\(part): the chat isn't open") }
        pause(1.5)
    }

    /// Closed and opened again the same chat is there with the words typed in it, and beside the list when open. Closed, Back leads to the list.
    func testAFoldKeepsTheChatAndItsWords() throws {
        try openTheTab("fold", .side, extra: Self.probe)
        defer { app.terminate() }
        let words = "Words kept through a fold"
        gizmo.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the tap doesn't open the Bot Chat")
        pause(1.5)
        try enter(words, "fold")
        let title = pill.label
        try foldTwice("fold") { pill.exists && pill.label == title && typed().contains(words) }
        XCTAssertTrue(listShows, "the list isn't beside the chat after the fold")
        XCTAssertEqual(chosen, ["bots.row.gizmo"])
        // The fold took the cursor.
        let field = app.focusComposer(timeout: 10)
        field.tap()
        XCTAssertTrue(field.exists && app.emptyComposer(field), "the words can't be taken out, so they stay for the next test")
        try press("closed", until: .closed, "fold")
        XCTAssertTrue(wait(8) { pill.exists && pill.label == title }, "the chat is gone after the last fold")
        sayStack("fold closed 3")
        try XCTUnwrap(app.appBack(), "closed, the chat has no Back").tap()
        XCTAssertTrue(wait(8) { listShows && !pill.exists }, "closed, Back doesn't lead to the list")
        say("FOLD DONE")
    }

    /// The same with a group.
    func testAFoldKeepsAGroupsWords() throws {
        try openTheTab("group-fold", .side, extra: Self.probe)
        defer { app.terminate() }
        let words = "Group words kept through a fold"
        try openTheGroup(words, "group-fold")
        let its = group.identifier
        try foldTwice("group-fold") { typedInTheGroup(words).exists }
        XCTAssertTrue(listShows, "the list isn't beside the group after the fold")
        XCTAssertEqual(chosen, [its])
        say("GROUP FOLD DONE")
    }

    /// A bot's page, then one of its chats over it. Out of that, Back leads to the page.
    func testAFoldKeepsABotsPageAndTheChatOverIt() throws {
        try openTheTab("page-fold", .side, extra: Self.probe)
        defer { app.terminate() }
        openQuillsPage("page-fold")
        try foldTwice("page-fold") { profile.exists }
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Newsletter intro' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')")).firstMatch
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("page-fold: no chat of the bot's on its page") }
        chat.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the bot's chat doesn't open")
        pause(1.5)
        try foldTwice("page-chat-fold") { pill.exists }
        try XCTUnwrap(app.appBack(), "the chat over the page has no Back").tap()
        XCTAssertTrue(wait(8) { profile.exists && !pill.exists }, "Back doesn't lead to the bot's page")
        say("PAGE FOLD DONE")
    }

    /// Chats changes its shape in the same way: a chat.
    func testAFoldKeepsTheChatInChats() throws {
        try openTheTab("chats-fold", .side, tab: "chats", extra: Self.probe)
        defer { app.terminate() }
        let words = "Chats words kept through a fold"
        try openTheTrip("chats-fold")
        try enter(words, "chats-fold")
        try foldTwice("chats-fold") { pill.exists && pill.label.contains(Self.trip) && typed().contains(words) }
        let field = app.focusComposer(timeout: 10)
        field.tap()
        XCTAssertTrue(field.exists && app.emptyComposer(field), "the words can't be taken out, so they stay for the next test")
        say("CHATS FOLD DONE")
    }

    /// And a group, for which the list needs its "Group chats" filter.
    func testAFoldKeepsTheGroupInChats() throws {
        try openTheTab("chats-group-fold", .side, tab: "chats", extra: Self.probe)
        defer { app.terminate() }
        let words = "Chats group words kept", row = app.chatListRows(NSPredicate(format: "label CONTAINS 'Weekend projects'")).firstMatch
        if !row.waitForExistence(timeout: 3) {
            guard let view = app.chatsFilterButton(timeout: 20) else { throw nothing("chats-group-fold: no filters in Chats") }
            view.tap()
            let filters = app.buttons.matching(NSPredicate(format: "identifier != 'chats.view' AND (identifier == 'chats.filters' OR label BEGINSWITH 'Filter')")).firstMatch
            for next in [filters, any("Group chats")] {
                guard next.waitForExistence(timeout: 10) else { throw nothing("chats-group-fold: no \(next)") }
                pause(1)
                next.tap()
            }
            pause(1)
        }
        guard row.waitForExistence(timeout: 15), row.isHittable else { throw nothing("chats-group-fold: no row of the group in Chats") }
        row.tap()
        guard groupField.waitForExistence(timeout: 15) else { throw nothing("chats-group-fold: the group doesn't open") }
        pause(1.5)
        try typeInTheGroup(words, "chats-group-fold")
        try foldTwice("chats-group-fold") { typedInTheGroup(words).exists }
        say("CHATS GROUP FOLD DONE")
    }

    /// Closes the Duo and gives the moment of the closed pose, without a pause after it.
    private func closeAndWait(_ part: String, _ isThere: () -> Bool) throws -> Date {
        cue("closed")
        guard wait(50, until: { pose == .closed }) else { throw nothing("\(part): the Duo isn't closed") }
        let closed = Date()
        // Right after the pose the window is given a third of its size, and what stands in it with it.
        guard wait(2, until: { (440..<500).contains(app.windows.firstMatch.frame.width) }) else { throw nothing("\(part): the closed window doesn't come") }
        XCTAssertTrue(wait(8, until: isThere), "\(part): the page is gone after the fold")
        return closed
    }
    /// A tap in the very turn of the Duo can be lost, so it is tapped until 2.5 s after the pose, once at a time.
    private func tapUntilItGoes(_ part: String, since closed: Date, _ isThere: () -> Bool, _ tap: () throws -> Void) rethrows {
        func since() -> Double { Date().timeIntervalSince(closed) }
        var taps: [String] = []
        while isThere(), since() < 2.5 {
            taps.append(String(format: "%.2f", since()))
            try tap()
            _ = wait(0.6) { !isThere() }
        }
        say("SOON OUT \(part) | tapped from \(taps.joined(separator: ", ")) s after the pose on | page there \(isThere())")
    }

    /// A person's Back right after the fold closes the page, and it stays closed, also over the next fold. Bots with a group, Chats with a chat.
    func testBackRightAfterAFoldClosesThePage() throws {
        for tab in ["bots", "chats"] {
            let part = "back-\(tab)"
            try openTheTab(part, .side, tab: tab, extra: Self.probe)
            func isThere() -> Bool { tab == "bots" ? groupField.exists : pill.exists }
            func isTheList() -> Bool { !isThere() && (tab == "bots" ? listShows : tripRow.exists && tripRow.isHittable) }
            if tab == "bots" {
                guard group.waitForExistence(timeout: 10), group.isHittable else { throw nothing("\(part): no row of the group") }
                group.tap()
                XCTAssertTrue(groupField.waitForExistence(timeout: 15), "the tap doesn't open the group")
                pause(1.5)
            } else { try openTheTrip(part) }
            let stood = try closeAndWait(part, isThere)
            try tapUntilItGoes(part, since: stood, isThere) { try XCTUnwrap(app.appBack(), "\(part): no Back").tap() }
            XCTAssertTrue(wait(8, until: isTheList), "\(part): Back right after the fold doesn't lead to the list")
            pause(3)
            XCTAssertTrue(isTheList(), "\(part): the page came back by itself")
            sayStack(part)
            try press("open", until: .side, part)
            XCTAssertFalse(isThere(), "\(part): opened again, the page that was closed is there")
            still("\(part)-open")
            app.terminate()
        }
        say("BACK DONE")
    }

    /// The tab tapped a second time right after the fold does the same. With a bot's page, which leaves the tabs in view.
    func testTheTabRightAfterAFoldClosesThePage() throws {
        try openTheTab("tab-fold", .side, extra: Self.probe)
        defer { app.terminate() }
        openQuillsPage("tab-fold")
        let stood = try closeAndWait("tab-fold") { profile.exists }
        try tapUntilItGoes("tab-fold", since: stood, { profile.exists }) { try bots("tab-fold").tap() }
        XCTAssertTrue(wait(8) { listShows && !profile.exists }, "the second tap right after the fold doesn't lead to the list")
        pause(3)
        XCTAssertTrue(listShows && !profile.exists, "the page came back by itself")
        sayStack("tab-fold")
        say("TAB DONE")
    }

    /// The fold comes while another tab is in front, so the page isn't shown for a while. Back on Bots it's there, and its Back works.
    func testAFoldBehindAnotherTabKeepsThePage() throws {
        try openTheTab("behind", .side, extra: Self.probe)
        defer { app.terminate() }
        openQuillsPage("behind")
        for (time, button, want) in [(1, "closed", Pose.closed), (2, "open", .side), (3, "closed", .closed)] {
            try tab("Chats", "behind").tap()
            guard wait(10, until: { !profile.exists }) else { throw nothing("behind: Chats isn't in front") }
            try press(button, until: want, "behind")
            pause(5)
            try bots("behind").tap()
            let stays = wait(10) { profile.exists }
            sayStack("behind \(want.rawValue) \(time)")
            still("behind-\(want.rawValue)-\(time)")
            XCTAssertTrue(stays, "\(want.rawValue), fold \(time): the page is gone after a fold behind another tab")
        }
        try XCTUnwrap(app.appBack(), "the page has no Back").tap()
        XCTAssertTrue(wait(8) { listShows && !profile.exists }, "Back doesn't lead to the list")
        say("BEHIND DONE")
    }

    /// The same with Chats behind Bots.
    func testAFoldBehindBotsKeepsTheChat() throws {
        try openTheTab("behind-chats", .side, tab: "chats", extra: Self.probe)
        defer { app.terminate() }
        func isThere() -> Bool { pill.exists && pill.label.contains(Self.trip) }
        try openTheTrip("behind-chats")
        try tab("Bots", "behind-chats").tap()
        guard wait(10, until: { !isThere() }) else { throw nothing("behind-chats: Bots isn't in front") }
        try press("closed", until: .closed, "behind-chats")
        pause(3)
        try tab("Chats", "behind-chats").tap()
        let stays = wait(10, until: isThere)
        pause(1.5)
        sayStack("behind-chats")
        still("behind-chats")
        XCTAssertTrue(stays, "the chat is gone after a fold behind another tab")
        try XCTUnwrap(app.appBack(), "the chat has no Back").tap()
        XCTAssertTrue(wait(8) { !pill.exists && tripRow.exists && tripRow.isHittable }, "Back doesn't lead to the list")
        say("BEHIND CHATS DONE")
    }

    /// Closed with another app in front, then this one opened again: the page is there and has its Back. The Duo's simulator keeps an app in front at Home.
    func testAFoldWithTheAppAwayKeepsThePage() throws {
        let other = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        try openTheTab("away", .side, extra: Self.probe)
        defer { app.terminate() }
        openQuillsPage("away")
        other.activate()
        guard wait(10, until: { app.state != .runningForeground }) else { throw nothing("away: the app didn't go away") }
        pause(3)
        cue("closed")
        guard wait(58, until: { let s = other.windows.firstMatch.frame.size; return s.width > 0 && min(s.width, s.height) < 550 }) else { throw nothing("away: the Duo isn't closed") }
        pause(4)
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 15), wait(5, until: { pose == .closed }) else { throw nothing("away: the app didn't come back closed") }
        let stays = wait(8) { profile.exists }
        pause(1.5)
        sayStack("away")
        still("away")
        XCTAssertTrue(stays, "the page is gone after a fold with the app away")
        try XCTUnwrap(app.appBack(), "the page has no Back").tap()
        XCTAssertTrue(wait(8) { listShows && !profile.exists }, "Back doesn't lead to the list")
        say("AWAY FOLD DONE")
    }

    /// Back over a bot's page takes a tap within 2.5 s of the fold, each time. Its place is tapped, since a search for the button takes time.
    func testBackOverABotsPageSoonAfterAFold() throws {
        try openTheTab("soon", .side, extra: Self.probe)
        defer { app.terminate() }
        for time in 1...3 {
            openQuillsPage("soon \(time)")
            cue("closed")
            let end = Date().addingTimeInterval(58)
            while pose != .closed { if Date() > end { throw nothing("soon \(time): the Duo isn't closed") }; pause(0.05) }
            let closed = Date(), window = app.windows.firstMatch, button = app.buttons["BackButton"].firstMatch
            // Right after the pose the window is given a third of its size, so the place waits for the whole one.
            guard wait(2, until: { (440..<500).contains(window.frame.width) }) else { throw nothing("soon \(time): the window stays \(window.frame)") }
            XCTAssertTrue(button.exists, "closing \(time): the page has no Back")
            let x = button.exists ? button.frame.midX : window.frame.width - 48, y = button.exists ? button.frame.midY : 194
            guard x > 390 else { throw nothing("soon \(time): Back isn't in the strip") }
            let place = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            XCTAssertTrue(profile.exists, "soon \(time): the page is gone after the fold")
            var last = 0.0, landed = 0.0, first = 0.0, taps = 0
            while profile.exists, Date().timeIntervalSince(closed) < 2.5 {
                (last, taps) = (Date().timeIntervalSince(closed), taps + 1)
                place.tap()
                // XCTest can wait a minute before the touch; the tap comes back about 0.65 s after it.
                landed = Date().timeIntervalSince(closed) - 0.65; if taps == 1 { first = landed }
            }
            let isOut = wait(3) { listShows && !profile.exists }
            guard first <= 2.5 else { throw nothing(String(format: "soon \(time): the first touch came only %.1f s after the fold", first)) }
            say(String(format: "SOON \(time) | \(isOut ? "OUT" : "DEAD") after \(taps) taps at \(Int(x)),\(Int(y)), the first landed at about %.2f s, the last called at %.2f s, landed at about %.2f s", first, last, landed))
            sayStack("soon \(time)")
            XCTAssertTrue(isOut && landed <= 2.5, "closing \(time): no tap on Back takes within 2.5 s")
            if time < 3 { try press("open", until: .side, "soon \(time)") }
        }
        say("SOON DONE")
    }

    /// Deleted on another device as the Duo closes: the page or the list, never an empty one, and the stack is made again once at most.
    func testAGroupDeletedAsTheDuoCloses() throws {
        _ = try openGroup("Shed plans", words: nil, "deleted-fold", extra: Self.probe)
        defer { app.terminate() }
        let base = try address(), end = Date().addingTimeInterval(58)
        cue("closed")
        let cued = Date()
        // The press comes some seconds after the cue. Deleted before it, the group would close beside the list.
        while pose == .side { if Date() > end { throw nothing("deleted-fold: the Duo doesn't close") }; pause(0.1) }
        let moved = Date()
        guard ask(base + "/mock/disband-room?room=Shed%20plans") else { throw nothing("deleted-fold: the mock deleted no group") }
        say(String(format: "DELETED FOLD left its side %.1f s after the cue, deleted %.1f s after it", moved.timeIntervalSince(cued), Date().timeIntervalSince(cued)))
        guard wait(50, until: { pose == .closed }) else { throw nothing("deleted-fold: the Duo isn't closed") }
        for look in 1...4 {
            pause(3)
            say("DELETED FOLD \(look) | page \(groupField.exists), list \(listShows)")
            XCTAssertTrue(groupField.exists || listShows, "look \(look): neither the group's page nor the list")
        }
        still("deleted-fold")
        sayStack("deleted-fold")
        guard stackNotes.contains(where: { $0.contains("folded appear") }) else { throw nothing("deleted-fold: the group was gone before the stack was made") }
        if groupField.exists {
            try XCTUnwrap(app.appBack(), "the deleted group's page has no Back").tap()
            XCTAssertTrue(wait(8) { listShows && !groupField.exists }, "Back doesn't lead out of the deleted group's page")
        }
        XCTAssertLessThanOrEqual(stackNotes.filter { $0.contains("folded made again") }.count, 1, "the stack was made again and again")
        say("DELETED FOLD DONE")
    }

    /// On an iPhone or an iPad, whose Chats has the same stack: the chat that was open is there after a start, and Back leads to the list. The demo
    /// keeps no record of an open chat (#494), so the start is told which one it was and opens it the same way (`AppRestore.reopenIfDue`).
    func testARememberedChatOpensAndGoesBack() throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-colorSchemePreference", look, "-vory-path-probe",
                               "-restore.openChat", "none", "-vory-test-open-chat", "20261014_081500_sprout"]
        app.launch()
        guard pill.waitForExistence(timeout: 20), pill.label.contains(Self.trip) else { still("remembered-start"); throw nothing("remembered-start: the chat wasn't opened again by the start") }
        sayStack("remembered-start")
        let w = app.windows.firstMatch.frame.size
        // Only a stack made by a fold is made once more, and only that one says so.
        guard any("debug.chatpath").exists else { throw nothing("remembered-start: the app's notes can't be read") }
        let folded = stackNotes.filter { $0.contains("folded appear") || $0.contains("folded made again") || $0.contains("folded drop") }
        say("REMEMBERED START notes of a fold: \(folded.count)")
        XCTAssertEqual(folded, [], "a plain start is taken for a fold")
        say("REMEMBERED START window \(Int(w.width))x\(Int(w.height)) Back \(app.appBack(timeout: 2) != nil)")
        if let back = app.appBack(timeout: 2) {
            back.tap()
            XCTAssertTrue(wait(8) { !pill.exists && tripRow.exists && tripRow.isHittable }, "Back doesn't lead to the list")
        } else {
            XCTAssertTrue(tripRow.exists && tripRow.isHittable, "neither a Back nor the list beside the chat")
        }
        say("REMEMBERED START DONE")
    }

    /// On its side, upright and back: a bot's page stays, and one Back out of the chat above it leads there.
    func testATurnKeepsTheBotsPageAndItsBack() throws {
        try openTheTab("turn", .side)
        defer { app.terminate() }
        quill.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 15), "the tap doesn't open the bot's page")
        pause(1.5)
        XCTAssertTrue(listShows, "the list isn't beside the page")
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Newsletter intro' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.')")).firstMatch
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.75) }
        guard chat.exists, chat.isHittable else { throw nothing("turn: no chat of the bot's on its page") }
        chat.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "the bot's chat doesn't open")
        try turn(until: .upright, "turn")
        XCTAssertTrue(pill.exists, "upright: the chat is gone")
        XCTAssertFalse(listShows, "upright: the list came over the chat by itself")
        still("turn-upright")
        try XCTUnwrap(app.appBack(), "upright: the chat has no Back").tap()
        XCTAssertTrue(wait(8) { profile.exists && !pill.exists }, "upright: the first Back doesn't lead to the bot's page")
        try turn(until: .side, "turn")
        XCTAssertTrue(profile.exists, "on its side again: the bot's page is gone")
        XCTAssertTrue(listShows, "on its side again: the list isn't there")
        XCTAssertEqual(chosen, ["bots.row.quill"])
        still("turn-side")
        say("TURN DONE")
    }

    /// The name typed in New Bot is there after a fold. Green before the columns too: the copy with the sheet inside the shapes shows it can fail.
    func testAFoldKeepsTheNameOfANewBot() throws {
        try openTheTab("name", .side, mock: true)
        defer { app.terminate() }
        let add = any("bots.newBot"), name = any("botSheet.name"), words = "Night owl"
        guard wait(8, until: { add.exists && add.isHittable }) else { throw nothing("name: New Bot can't be tapped") }
        add.tap()
        // On its side the sheet is low: the name stands under the bot's picture.
        for _ in 0..<3 where !(name.waitForExistence(timeout: 4) && name.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.5) }
        guard name.exists, name.isHittable else { still("name-sheet"); throw nothing("name: no field for the name in New Bot") }
        name.tap()
        name.typeText(words)
        guard name.value as? String == words else { throw nothing("name: the field has '\(name.value as? String ?? "")'") }
        for (button, want) in [("closed", Pose.closed), ("open", .side), ("closed", .closed), ("open", .side)] {
            try press(button, until: want, "name")
            XCTAssertTrue(wait(8) { name.exists && name.value as? String == words }, "\(want.rawValue): the name is gone")
        }
        // The sheet's bar has its buttons once it's scrolled to its top.
        let cancel = app.buttons["Cancel"].firstMatch
        for _ in 0..<3 where !(cancel.exists && cancel.isHittable) { DuoTestHelpers.swipeWindow(app, up: false, tag: "botscolumns", xNormalized: 0.5) }
        cancel.tap()
        say("NAME DONE")
    }

    // MARK: Beside Chats, and over a gateway

    /// A chat opened on Bots leaves Chats' chosen row alone. Green before the columns too: the copy without `inChats` shows it can fail.
    func testChatsKeepsItsChosenRow() throws {
        try openTheTab("chats", .side, tab: "chats")
        defer { app.terminate() }
        let title = "Packing list for the lake weekend", row = app.chatListRows(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        func isChosen() -> Bool { row.exists && (row.isSelected || row.buttons.allElementsBoundByIndex.contains { $0.isSelected }) }
        guard row.waitForExistence(timeout: 10), row.isHittable else { throw nothing("chats: no row of the chat") }
        row.tap()
        guard wait(15, until: { pill.exists && pill.label.contains(title) && isChosen() }) else { throw nothing("chats: the chat isn't open with its row chosen") }
        try bots("chats").tap()
        guard wait(10, until: { gizmo.exists && gizmo.isHittable }) else { throw nothing("chats: no list on Bots") }
        gizmo.tap()
        guard wait(15, until: { pill.exists && !pill.label.contains(title) }) else { throw nothing("chats: the Bot Chat didn't open") }
        pause(2)
        putTheKeyboardAway("chats")
        let chats = try tab("Chats", "chats")
        chats.tap()
        XCTAssertTrue(wait(10) { pill.exists && pill.label.contains(title) }, "Chats shows another chat")
        pause(1)
        XCTAssertTrue(isChosen(), "Chats' open chat isn't the chosen row any more")
        say("CHATS DONE")
    }

    /// Without a gateway the remembered list stands beside the empty page, and a tap opens the remembered chat beside it.
    func testWithoutAGatewayTheRememberedChatOpensBesideTheList() throws {
        let base = try address(), keeps = ["-vory-demo-gateway-id", UUID().uuidString]
        try openTheTab("kept", .side, mock: true, extra: keeps)
        let work = any("bots.row.work")
        guard work.exists, DuoTestHelpers.openBotPage(app, from: work) else { throw nothing("kept: no page of the bot") }
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard chat.waitForExistence(timeout: 15) else { throw nothing("kept: no Bot Chat on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 20) else { throw nothing("kept: the Bot Chat didn't open the first time") }
        pause(4)
        app.terminate()
        guard ask(base + "/mock/fault?mode=origin") else { throw nothing("kept: the mock can't be switched off") }
        defer { app.terminate(); XCTAssertTrue(ask(base + "/mock/fault?mode=none"), "the mock stays switched off for the next test") }
        try openTheTab("remembered", .side, mock: true, extra: keeps)
        XCTAssertTrue(noChat.waitForExistence(timeout: 8), "there's no empty page beside the remembered list")
        any("bots.row.work").tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "a tap doesn't open the remembered chat")
        let kept = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The export is paused until you say go'")).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "its messages aren't there")
        XCTAssertTrue(listShows, "the list is gone after the tap")
        still("remembered")
        say("REMEMBERED DONE")
    }

    /// The headings of the mock's long report that are in view, topmost first.
    private func headings() -> [(name: String, y: CGFloat)] {
        guard let snapshot = try? app.snapshot() else { return [] }
        let window = app.windows.firstMatch.frame
        var found: [(name: String, y: CGFloat)] = []
        func walk(_ s: XCUIElementSnapshot) {
            if s.label.range(of: "^Shard [0-9]{3}$", options: .regularExpression) != nil, s.frame.minY > 70, s.frame.maxY < window.height - 100,
               !found.contains(where: { $0.name == s.label }) { found.append((s.label, s.frame.minY)) }
            for child in s.children { walk(child) }
        }
        walk(snapshot)
        return found.sorted { $0.y < $1.y }
    }
    /// The mock's long report at the end of the open chat, read from a place well up in it, then the Duo closed twice: what was read is
    /// still in view each time.
    private func foldsUpTheThread(_ part: String, reopen: () throws -> Void) throws {
        try enter("marathon 48", part)
        try tapSend(part)
        let end = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Everything else looked healthy'"))
        guard wait(90, until: { end.firstMatch.exists }) else { throw nothing("\(part): the long report didn't come") }
        pause(2)
        putTheKeyboardAway(part)
        var stayed = 0, lost: [String] = []
        for time in 1...3 where stayed < 2 {
            for _ in 0..<3 { DuoTestHelpers.swipeWindow(app, up: false, tag: "botscolumns", xNormalized: 0.7, pauseSeconds: 1.5) }
            let before = headings()
            guard before.count > 1, app.buttons["Jump to latest"].firstMatch.exists else { throw nothing("\(part): the thread isn't up from its end") }
            let words = before.map { "\($0.name) at \(Int($0.y))" }.joined(separator: ", ")
            try press("closed", until: .closed, part)
            pause(3)
            let stays = pill.exists
            if stays {
                stayed += 1
                let after = headings(), seen = after.map(\.name), isKept = before.contains { seen.contains($0.name) }
                say("PLACE \(part) \(time) | \(isKept ? "KEPT" : "LOST") | before \(words) | after \(after.map { "\($0.name) at \(Int($0.y))" }.joined(separator: ", ")) | Jump to latest \(app.buttons["Jump to latest"].firstMatch.exists)")
                if !isKept { lost.append("closing \(time)") }
            } else {
                say("PLACE \(part) \(time) | the page is GONE")
            }
            if stays { sayTabs("\(part) \(time) 3s"); pause(4); sayTabs("\(part) \(time) 8s") }
            sayStack("\(part) closed \(time)", 32)
            still("\(part)-closed-\(time)")
            if stayed == 2 { break }
            try press("open", until: .side, part)
            if !pill.exists { try reopen(); pause(3) }
        }
        guard stayed > 0 else { throw nothing("\(part): the page was gone each time") }
        XCTAssertEqual(lost, [], "\(part): nothing of what was read is in view")
        say("PLACE DONE \(part)")
    }

    /// A chat read far up keeps its place as the Duo closes, though the page is made twice.
    func testAFoldKeepsThePlaceInAChatInChats() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("place-chats", .side, mock: true, tab: "chats", extra: Self.probe)
        defer { app.terminate() }
        let row = app.chatListRows(NSPredicate(format: "label CONTAINS 'Disk cleanup'")).firstMatch
        func open() throws {
            guard row.waitForExistence(timeout: 15), row.isHittable else { throw nothing("place-chats: no row of the chat") }
            row.tap()
            guard pill.waitForExistence(timeout: 20) else { throw nothing("place-chats: the chat didn't open") }
            pause(1.5)
        }
        try open()
        try foldsUpTheThread("place-chats", reopen: open)
    }
    /// The same in Bots, over the bot's page.
    func testAFoldKeepsThePlaceInAChatInBots() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("place-bots", .side, mock: true, extra: Self.probe)
        defer { app.terminate() }
        try openWorksChat("place-bots")
        try foldsUpTheThread("place-bots") { try openWorksChat("place-bots") }
    }

    /// The mock's Hermes opens no Bot Chat at a tap, so the chat comes out of the bot's page.
    private func openWorksChat(_ part: String) throws {
        let work = any("bots.row.work")
        guard work.exists, work.isHittable else { throw nothing("\(part): no row of the bot work") }
        work.tap()
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard chat.waitForExistence(timeout: 15) else { throw nothing("\(part): no Bot Chat on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 20) else { throw nothing("\(part): the Bot Chat didn't open") }
        pause(1.5)
    }

    /// New Bot over a bot's page as the Duo closes: the sheet stays with its name, and under it the page has its Back.
    func testAFoldLeavesASheetOverAPage() throws {
        try openTheTab("sheet", .side, mock: true, extra: Self.probe)
        defer { app.terminate() }
        let work = any("bots.row.work"), add = any("bots.newBot"), name = any("botSheet.name"), words = "Night owl"
        guard work.exists, work.isHittable else { throw nothing("sheet: no row of the bot work") }
        work.tap()
        guard profile.waitForExistence(timeout: 15) else { throw nothing("sheet: the bot's page didn't open") }
        pause(1.5)
        guard wait(8, until: { add.exists && add.isHittable }) else { still("sheet-none"); throw nothing("sheet: New Bot can't be tapped beside the page") }
        add.tap()
        for _ in 0..<3 where !(name.waitForExistence(timeout: 4) && name.isHittable) { DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.5) }
        guard name.exists, name.isHittable else { throw nothing("sheet: no field for the name in New Bot") }
        name.tap()
        name.typeText(words)
        try press("closed", until: .closed, "sheet")
        let stays = wait(8) { name.exists && name.value as? String == words }
        say("SHEET closed | \(stays ? "STAYS" : "GONE")")
        sayStack("sheet closed")
        still("sheet-closed")
        XCTAssertTrue(stays, "the sheet or its name is gone")
        let cancel = app.buttons["Cancel"].firstMatch
        say("SHEET closed | Cancel \(cancel.exists), Create \(app.buttons["Create"].firstMatch.exists), under it Back \(app.buttons["BackButton"].firstMatch.exists)")
        if !cancel.exists { // Scrolled to its top a sheet's bar has all it has.
            for _ in 0..<3 where !cancel.exists { DuoTestHelpers.swipeWindow(app, up: false, tag: "botscolumns", xNormalized: 0.4) }
            still("sheet-top")
            say("SHEET scrolled up | Cancel \(cancel.exists)")
        }
        let isMissing = !cancel.exists
        if isMissing {
            try press("open", until: .side, "sheet")
            say("SHEET opened again | Cancel \(cancel.exists)")
            guard cancel.exists else { throw nothing("sheet: no Cancel in New Bot, open or closed") }
            cancel.tap()
            guard wait(8, until: { !name.exists }) else { throw nothing("sheet: Cancel doesn't close it") }
            try press("closed", until: .closed, "sheet")
        } else {
            cancel.tap()
            guard wait(8, until: { !name.exists }) else { throw nothing("sheet: Cancel doesn't close it") }
        }
        pause(1.5)
        still("sheet-page")
        XCTAssertTrue(profile.exists, "the page under the sheet is gone")
        try XCTUnwrap(app.appBack(timeout: 3), "the page under the sheet has no Back").tap()
        XCTAssertTrue(wait(8) { listShows && !profile.exists }, "Back over the page doesn't lead to the list")
        say("SHEET DONE")
    }

    /// Closed while the keyboard is up: the words are there. Whether the keyboard is, is said and not judged.
    func testAFoldWithTheKeyboardUpKeepsTheWords() throws {
        try openTheTab("keyboard", .side, extra: Self.probe)
        defer { app.terminate() }
        let words = "Words under the keyboard", keys = app.keyboards.firstMatch
        func isUp() -> Bool { keys.exists && keys.frame.minY < app.windows.firstMatch.frame.height - 20 }
        gizmo.tap()
        guard pill.waitForExistence(timeout: 15) else { throw nothing("keyboard: the tap doesn't open the Bot Chat") }
        pause(1.5)
        try enter(words, "keyboard")
        guard isUp() else { throw nothing("keyboard: it isn't up before the fold") }
        try press("closed", until: .closed, "keyboard")
        pause(2)
        say("KEYBOARD closed | up \(isUp()) | field '\(typed())'")
        sayTabs("keyboard 4s")
        sayStack("keyboard closed", 32)
        still("keyboard-closed")
        XCTAssertTrue(pill.exists, "the chat is gone")
        XCTAssertTrue(typed().contains(words), "the words are gone")
        let field = app.focusComposer(timeout: 10)
        field.tap()
        XCTAssertTrue(field.exists && app.emptyComposer(field), "the words can't be taken out, so they stay for the next test")
        say("KEYBOARD DONE")
    }

    /// A reply that's being written as the Duo closes goes on in the page, once, and Stop ends it. Last in its list: what Stop leaves at the
    /// mock ends with it.
    func testAReplyGoesOnThroughAFold() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("reply", .side, mock: true, extra: Self.probe)
        defer { app.terminate() }
        try openWorksChat("reply")
        let stop = app.buttons["Stop"].firstMatch
        /// The highest step of the reply that's written, and how often its first one stands there.
        func steps() -> (last: Int, firsts: Int) {
            guard let snapshot = try? app.snapshot() else { return (0, 0) }
            var last = 0, firsts = 0
            func walk(_ s: XCUIElementSnapshot) {
                if s.elementType == .staticText, s.label.contains("The nightly export now writes") {
                    if s.label.contains("Step 1.") { firsts += 1 }
                    for piece in s.label.components(separatedBy: "Step ").dropFirst() { last = max(last, Int(piece.prefix { $0.isNumber }) ?? 0) }
                }
                for child in s.children { walk(child) }
            }
            walk(snapshot)
            return (last, firsts)
        }
        try enter("long 200", "reply")
        try tapSend("reply")
        guard stop.waitForExistence(timeout: 15) else { throw nothing("reply: no reply runs") }
        pause(2)
        var withTabs: [String] = []
        for time in 1...3 {
            let before = steps()
            try press("closed", until: .closed, "reply")
            guard pill.exists else { still("reply-gone-\(time)"); XCTFail("closing \(time): the chat is gone"); return }
            guard stop.exists else { throw nothing("reply: it was over before the look was") }
            let first = steps(), at3 = tabsStandInTheChat
            pause(5)
            let second = steps(), at8 = tabsStandInTheChat
            say("REPLY \(time) | steps before \(before.last), closed \(first.last), 5 s later \(second.last) | first step seen \(first.firsts) and \(second.firsts) times | TABS in the chat at 3 s \(at3 ? "yes" : "no"), at 8 s \(at8 ? "yes" : "no")")
            if at8 { withTabs.append("closing \(time)") }
            sayStack("reply closed \(time)", 32)
            still("reply-closed-\(time)")
            if at8, withTabs.count == 1 { try useTheTabs("reply-tabs") }
            XCTAssertGreaterThan(second.last, first.last, "the reply doesn't go on")
            XCTAssertLessThanOrEqual(max(first.firsts, second.firsts), 1, "the reply stands there twice")
            if time < 3 { try press("open", until: .side, "reply") }
        }
        stop.tap()
        XCTAssertTrue(wait(10) { !stop.exists }, "Stop doesn't end the reply")
        let stopped = steps()
        pause(4)
        XCTAssertEqual(steps().last, stopped.last, "the reply goes on after Stop")
        XCTAssertEqual(withTabs, [], "the tabs stand in the chat")
        say("REPLY DONE")
    }

    /// While a reply streams beside it the list stays where it was scrolled: not back at the top, and no row moves. Alone in its list: the
    /// reply runs on at the mock for about 40 s. The mock's Hermes opens no Bot Chat at a tap, so the chat comes out of the bot's page.
    func testAStreamingReplyLeavesTheListWhereItIs() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab("stream", .side, mock: true)
        defer { app.terminate() }
        let work = any("bots.row.work"), stop = app.buttons["Stop"].firstMatch
        guard work.exists, work.isHittable else { throw nothing("stream: no row of the bot work") }
        work.tap()
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard chat.waitForExistence(timeout: 15) else { throw nothing("stream: no Bot Chat on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 20) else { throw nothing("stream: the Bot Chat didn't open") }
        pause(1.5)
        XCTAssertTrue(listShows, "the list isn't beside the chat")
        try enter("long 80", "stream")
        try tapSend("stream")
        guard stop.waitForExistence(timeout: 15) else { throw nothing("stream: no reply runs") }
        // It stays up after the send, and the swipe below would begin on it.
        putTheKeyboardAway("stream")
        let top = places().min { $0.value < $1.value }?.key ?? ""
        DuoTestHelpers.swipeWindow(app, up: true, tag: "botscolumns", xNormalized: 0.2, pauseSeconds: 1.5)
        let scrolled = places()
        guard scrolled.count > 1, scrolled[top] == nil else { throw nothing("stream: the list didn't scroll, so it needs more bots") }
        for second in 1...8 {
            pause(1)
            assertNoneMoved(since: scrolled, "\(second) s into the reply")
        }
        guard stop.exists else { throw nothing("stream: the reply was over before the look was") }
        XCTAssertNil(places()[top], "the list went back to the top")
        still("stream")
        say("STREAM DONE | \(scrolled.count) rows in view")
    }
}
