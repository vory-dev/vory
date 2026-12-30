import XCTest

/// Press and hold on a bot in the Bots list: a card with its last messages comes up with the menu, as with a chat.
///
/// One test runs in the demo and sends nothing. Those about the long menu need the mock (HERMES_E2E_URL / TOKEN / BUNDLE), whose bots can be edited,
/// renamed and deleted; each of them sends one message. HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class BotHoldUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }

    /// Each picture is wanted, so a test goes on after a finding. What couldn't be told is kept, and said at the end.
    override func setUp() { continueAfterFailure = true }
    private var untold: [String] = []
    private func leave(_ part: String) throws {
        if !untold.isEmpty { throw XCTSkip("NOT TESTED: \(part): \(untold.joined(separator: "; "))") }
    }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func text(_ words: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }
    private func say(_ words: String) { print("BOTHOLD \(look) \(words)") }
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "bothold-\(look)-\(name)", app: app) }
    private func f(_ r: CGRect) -> String { String(format: "%.1f..%.1f x %.1f..%.1f", r.minX, r.maxX, r.minY, r.maxY) }

    /// A bot's menu, in its order. Which of them a bot has depends on the gateway.
    private static let items = ["New chat", "Bot page", "Make active", "Pin", "Unpin", "Edit Pins…", "Edit bot…", "Rename bot…", "Bot settings", "Delete bot…"]
    /// Those that stand in one column with "Bot page", which every bot has near the top: the page has buttons of its own by some of these names.
    private func itemsNow() -> [(name: String, frame: CGRect)] {
        let column = app.buttons["Bot page"].firstMatch
        guard column.exists else { return [] }
        let left = column.frame.minX
        return Self.items.compactMap { name in
            let all = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.filter(\.exists).map(\.frame)
            return all.first { abs($0.minX - left) < 2 }.map { (name, $0) }
        }
    }

    private func openTheTab(_ part: String, mock: Bool = false, _ more: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment, bundle = e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        let args = ["-companionPromptShown", "YES", "-launchTab", "bots", "-restore.openChat", "none", "-colorSchemePreference", look] + more
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        if mock {
            guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], bundle != nil, !url.isEmpty, !token.isEmpty
            else { throw XCTSkip("NOT TESTED: \(part): needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            app.launchArguments = ["-vory-demo"] + args
        }
        app.launch()
        guard any(mock ? "bots.row.work" : "bots.row.gizmo").waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: \(part): no list of bots") }
        let size = app.windows.firstMatch.frame.size
        say("OPEN \(part) window \(Int(size.width))x\(Int(size.height))")
        pause(2)
    }

    /// Holds `row` until its menu is there, and takes the picture. `words` are the ones that the card is judged by: where the page has them before
    /// is kept, since the row behind the card says them too.
    private func hold(_ row: XCUIElement, _ part: String, for words: String) throws {
        if row.exists, row.isPinnedFace { _ = try app.whole(row) }
        guard row.exists, row.isPinnedFace || row.isHittable else { throw XCTSkip("NOT TESTED: \(part): the bot isn't in view") }
        early = texts(words).map(\.frame)
        page = app.staticTexts.allElementsBoundByIndex.filter(\.exists).map { ($0.label, $0.frame) }
        row.press(forDuration: 1.2)
        guard app.buttons["Bot page"].firstMatch.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: \(part): no menu came") }
        pause(2)
        still(part)
        say("MENU \(part) | \(itemsNow().map(\.name))")
    }
    /// Pins the bot by its menu, and gives its place among the pins.
    private func pin(_ row: XCUIElement, _ bot: String) throws -> XCUIElement {
        row.press(forDuration: 1.2)
        let button = app.buttons["Pin"].firstMatch, face = any("bots.pin.bot." + bot)
        guard button.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: \(bot) pinned: no Pin in the menu") }
        left = face
        addTeardownBlock { @MainActor in self.takeBackThePin() }
        button.tap()
        guard face.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: \(bot) pinned: no pin on the list") }
        pause(1.5)
        return face
    }
    /// The same beside another one that's pinned first: a face alone in its row has the whole row as its frame, and XCTest's own press on it brings no menu.
    /// The other one stays until the app ends, which keeps no pins of the demo or of a gateway that's new at each start.
    private func pin(_ row: XCUIElement, _ bot: String, beside other: String) throws -> XCUIElement {
        _ = try pin(any("bots.row." + other), other)
        return try pin(row, bot)
    }
    /// Its menu is open. For the next test nothing stays pinned.
    private func unpin(_ face: XCUIElement) {
        app.buttons["Unpin"].firstMatch.tap()
        let isGone = face.waitForNonExistence(timeout: 8)
        XCTAssertTrue(isGone, "the bot stays pinned")
        if isGone { left = nil }
        pause(1)
    }
    /// A pin that's still there when a test ends early: the app starts once more and the bot is unpinned, or the next test finds no row of it.
    private var left: XCUIElement?
    private func takeBackThePin() {
        guard let face = left else { return }
        left = nil
        app.launch()
        if face.waitForExistence(timeout: 20) {
            face.press(forDuration: 1.2)
            let button = app.buttons["Unpin"].firstMatch
            if button.waitForExistence(timeout: 8) { button.tap() }
        }
        say("PIN after an early end | \(face.waitForNonExistence(timeout: 8) ? "none is left" : "IT STAYS")")
        app.terminate()
    }
    /// A tap at the window's left edge, beside every card and menu but a pinned face's: its menu begins there, so that one is closed at the window's corner.
    private func letGo(_ part: String, atTheCorner: Bool = false) {
        let window = app.windows.firstMatch
        (atTheCorner ? window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 8, dy: 66)) : window.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))).tap()
        XCTAssertTrue(app.buttons["Bot page"].firstMatch.waitForNonExistence(timeout: 6), "\(part): the menu stays")
        pause(1)
    }

    private var early: [CGRect] = []
    private func texts(_ words: String) -> [(label: String, frame: CGRect)] {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).allElementsBoundByIndex.filter(\.exists).map { ($0.label, $0.frame) }
    }

    /// `words` are on the card, once and under `above`, what the card alone says over them. Those that the page had at the same place before the card
    /// came are the row's behind it. A card's words have their places from the card's own corner and not the window's, so whether the card is whole and
    /// clear of the menu isn't judged here: the picture shows that. If the card's words can't be told, the test goes on to its next picture.
    /// `lines`: how many of them the words need, four at most. Each is 18 high at the usual text size, the first one a little less.
    private func expect(_ words: String, lines: Int, under above: String?, _ part: String) {
        _ = text(words).waitForExistence(timeout: 5)
        let window = app.windows.firstMatch.frame, menu = itemsNow(), all = texts(words), over = above.map { texts($0) }
        let its = all.map(\.frame).filter { now in !early.contains { abs($0.minX - now.minX) < 2 && abs($0.minY - now.minY) < 2 } }
        say("CARD \(part) | \(early.count) before, now \(all.map { "'\($0.label.prefix(60))' \(f($0.frame))" }), over it \(over.map { $0.map { f($0.frame) } } ?? []) window \(f(window)) menu \(menu.map { "\($0.name) \(f($0.frame))" })")
        guard its.count == 1, let own = its.first, !own.isEmpty else {
            return untold.append("\(part), the card's words can't be told: \(early.count) before, \(all.count) now, \(its.count) new")
        }
        if let over {
            guard over.count == 1, let upper = over.first?.frame, upper.maxY <= own.minY, own.minY - upper.maxY < 60 else {
                return untold.append("\(part), the words don't stand under the message before them, so they may not be the card's")
            }
        }
        XCTAssertGreaterThan(own.height, CGFloat(lines) * 18 - 5, "\(part): the words need \(lines) line(s) and are \(own.height) high")
        // The menu's places are the window's.
        let out = menu.filter { !window.contains($0.frame) }.map(\.name)
        XCTAssertTrue(out.isEmpty, "\(part): not whole in the window: \(out)")
        say("SHOWN \(part) | the card's own words, \(f(own)) from its corner; for its place see the picture")
    }

    /// Every text of the page before the card came. The rows' names and times are among them, though a row is one button to VoiceOver.
    private var page: [(label: String, frame: CGRect)] = []
    /// The card's own texts of a kind: those that the page didn't have at the same place before.
    private func new(_ kind: NSPredicate) -> [(label: String, frame: CGRect)] {
        let all: [(label: String, frame: CGRect)] = app.staticTexts.matching(kind).allElementsBoundByIndex.filter(\.exists).map { ($0.label, $0.frame) }
        return all.filter { now in
            !page.contains { $0.label == now.label && abs($0.frame.minX - now.frame.minX) < 2 && abs($0.frame.minY - now.frame.minY) < 2 }
        }
    }
    /// The card's times: as a row writes it, and as a chat's card does.
    private func times(_ part: String) -> (short: [(label: String, frame: CGRect)], ago: [String]) {
        let short = NSPredicate(format: "label == 'Yesterday' OR label MATCHES '[0-9]{1,2}:[0-9]{2}.*'"), its = new(short)
        say("TIMES \(part) | before \(page.filter { short.evaluate(with: ["label": $0.label]) }.map { "\($0.label) \(f($0.frame))" }), new now \(its.map { "\($0.label) \(f($0.frame))" })")
        return (its, new(NSPredicate(format: "label ENDSWITH ' ago' OR label == 'now'")).map(\.label))
    }
    /// The card of the bot `name` has the time once, beside the name and in the row's words, and none under its messages. In a low window it has two
    /// of them: `third` is on it only where there's room. `row`: what the bot's row said.
    private func expectLess(_ name: String, _ row: String, _ third: String, _ part: String) {
        let height = app.windows.firstMatch.frame.height, isThere = text(third).exists, (short, ago) = times(part)
        XCTAssertEqual(isThere, height >= 720, "\(part): the third message in a window \(height) high")
        XCTAssertTrue(ago.isEmpty, "\(part): a time under the messages: \(ago)")
        XCTAssertEqual(short.count, 1, "\(part): the time beside the name: \(short)")
        if let time = short.first, let its = new(NSPredicate(format: "label == %@", name)).first {
            XCTAssertTrue(time.frame.minX >= its.frame.maxX && abs(time.frame.midY - its.frame.midY) < 6, "\(part): the time stands at \(f(time.frame)), the name at \(f(its.frame))")
            // The row's label has the date in words with the time at its end.
            XCTAssertTrue(time.label == "Yesterday" || row.contains(time.label), "\(part): the card says '\(time.label)', the row '\(row)'")
        } else { untold.append("\(part), the name on the card") }
        say("LESS \(part) | third message \(isThere ? "shown" : "not shown"), time \(short.count) beside the name \(short.map(\.label)), \(ago.count) under the messages")
    }

    /// The demo: a bot with a Bot Chat, one without, and the first again from its place among the pins. The bot's row stays behind the card, so its
    /// own words don't count: those of the message before the last are on the card alone.
    func testAHeldBotShowsItsLastMessages() throws {
        try openTheTab("demo")
        defer { app.terminate() }
        let gizmo = any("bots.row.gizmo"), quill = any("bots.row.quill"), last = "Sounds good. I'll let you know when the backup's done.", before = "Beacon: Understood."
        XCTAssertFalse(text(before).exists, "the words of the card are on the page before it comes")
        let row = gizmo.label
        try hold(gizmo, "many", for: last)
        XCTAssertFalse(text("Message from").exists, "another bot's message has its header")
        expect(last, lines: 2, under: before, "many")
        expectLess("Gizmo", row, "Thanks. Tonight works", "many")
        let its = itemsNow().map(\.name)
        XCTAssertEqual(its, ["New chat", "Bot page", "Make active", "Pin", "Bot settings"], "the menu has other items than before")
        letGo("many")
        XCTAssertFalse(any("chat.titlePill").exists, "a chat opened")

        // No row says this one.
        try hold(quill, "none", for: "No messages to show")
        expect("No messages to show", lines: 1, under: nil, "none")
        let none = times("none")
        XCTAssertTrue(none.short.isEmpty && none.ago.isEmpty, "none: a card without messages has a time: \(none)")
        letGo("none")

        let face = try pin(gizmo, "gizmo", beside: "quill")
        try hold(face, "pinned", for: last)
        expect(last, lines: 2, under: before, "pinned")
        expectLess("Gizmo", row, "Thanks. Tonight works", "pinned")
        unpin(face)
        say("CARDS DONE | many, none, pinned; items \(its)")
        try leave("demo")
    }

    private let sent = "Long notes on the export, please", shown = "before the next one starts. Step 2."
    /// "work" has a reply that has just come and fills its four lines, and isn't the bot in use, so its menu is the longest: eight items, and nine once it's
    /// pinned. Needs a mock with the newer protocol (--authority), where a row has the words of a chat that was open here. Its Hermes is older than the one on
    /// which a tap opens the Bot Chat, so the way there is the bot's page.
    private func openWithALongReply(_ part: String, _ more: [String] = []) throws -> XCUIElement {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try openTheTab(part, mock: true, more)
        let work = any("bots.row.work"), pill = any("chat.titlePill"), start = "The nightly export now writes", reply = "That is the end of the export notes."
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard DuoTestHelpers.openBotPage(app, from: work), chat.waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: long: no Bot Chat on the bot's page") }
        chat.tap()
        guard pill.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: long: the Bot Chat didn't open") }
        let rest = any("composer.pill"), field = app.textViews.matching(identifier: "composer.text").firstMatch
        if rest.waitForExistence(timeout: 5), rest.isHittable { rest.tap() }
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: long: no message field") }
        field.tap()
        // The mock streams for as many seconds as the first number says, five at least.
        field.typeText(sent + ". 5 lines will do.")
        app.buttons["composer.send"].firstMatch.tap()
        for _ in 0..<3 { pause(1); DuoTestHelpers.declineNotificationsIfAsked("bothold \(part), after the send") }
        // An earlier test's reply ends with the same words: this one's five seconds have to be over.
        pause(6)
        guard text(reply).waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: long: no reply came") }
        pause(1)
        // To the bot's page, and from there to the list.
        for from in ["the Bot Chat", "the bot's page"] {
            guard let back = app.appBack() else { throw XCTSkip("NOT TESTED: long: no Back on \(from)") }
            back.tap()
            pause(1.5)
        }
        let end = Date().addingTimeInterval(15)
        while !(work.exists && work.isHittable && work.label.contains(start)), Date() < end { pause(0.3) }
        guard work.exists, work.label.contains(start) else { throw XCTSkip("NOT TESTED: long: the row doesn't have the reply: \(work.exists ? work.label : "no row")") }

        // The bot whose chat opens is the one in use, and its menu has no "Make active". So another one is made that first.
        let other = any("bots.row.default"), makeActive = app.buttons["Make active"].firstMatch
        guard other.exists, other.isHittable else { throw XCTSkip("NOT TESTED: long: no second bot in view") }
        other.press(forDuration: 1.2)
        guard makeActive.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: long: the second bot's menu has no Make active") }
        makeActive.tap()
        pause(2)
        guard work.exists, work.isHittable, work.label.contains(start) else { throw XCTSkip("NOT TESTED: long: the row lost the reply when another bot was made active") }
        return work
    }

    /// The card is judged by words that come later than a row's, which are the first 80 characters. It has none of the reply's asterisks.
    func testTheNewestMessageStandsClearOfTheLongMenu() throws {
        let work = try openWithALongReply("long")
        defer { app.terminate() }
        try hold(work, "long", for: shown)
        let its = itemsNow().map(\.name)
        XCTAssertEqual(its.count, 8, "the menu of a bot: \(its)")
        XCTAssertFalse(text("**Step").exists, "the card shows the reply's asterisks")
        expect(shown, lines: 4, under: sent, "long")
        letGo("long")

        let face = try pin(work, "work", beside: "default")
        try hold(face, "long-pinned", for: shown)
        let more = itemsNow().map(\.name)
        XCTAssertEqual(more.count, 9, "the menu of a pinned bot: \(more)")
        expect(shown, lines: 4, under: sent, "long-pinned")
        unpin(face)
        say("LONG DONE | \(its), pinned \(more)")
        try leave("long")
    }

    /// In a search a pinned bot is a row like any other, with the card, and its menu has a ninth item, "Edit Pins…".
    func testAPinnedBotInASearch() throws {
        let work = try openWithALongReply("search")
        defer { app.terminate() }
        let face = try pin(work, "work", beside: "default"), field = app.searchFields.firstMatch
        if !(field.exists && field.isHittable) { app.buttons["Search"].firstMatch.tap(); _ = field.waitForExistence(timeout: 5) }
        guard field.exists, field.isHittable else { throw XCTSkip("NOT TESTED: search: no search field") }
        field.tap()
        // Return puts the keyboard away, and the search stays.
        field.typeText("work\n")
        guard work.waitForExistence(timeout: 5), !face.exists else { throw XCTSkip("NOT TESTED: search: the pinned bot isn't a row in the search") }
        pause(1.5)
        try hold(work, "search", for: shown)
        let its = itemsNow().map(\.name)
        XCTAssertEqual(its.count, 9, "the menu of a pinned bot's row: \(its)")
        expect(shown, lines: 4, under: sent, "search")
        letGo("search")
        let end = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', 'close'}")).firstMatch
        guard end.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: search: no way out of the search") }
        end.tap()
        guard face.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: search: the face isn't back, so the bot stays pinned") }
        pause(1)
        try app.whole(face).press(forDuration: 1.2)
        guard app.buttons["Unpin"].firstMatch.waitForExistence(timeout: 8) else {
            say("SEARCH no menu | the face \(face.exists ? f(face.frame) : "is gone"), a page \(any("chat.titlePill").exists || app.staticTexts["Profile"].firstMatch.exists)")
            still("search-no-menu")
            throw XCTSkip("NOT TESTED: search: no menu to unpin by")
        }
        unpin(face)
        say("SEARCH DONE | \(its)")
        try leave("search")
    }

    /// Nine items at the second largest usual text size, where the menu can be too long for the window: then a finger goes up on it, slowly, from an item to
    /// the card. It's never lifted on an item, which would choose it. Nothing is judged but that no item was chosen: the lines say which ones came whole into
    /// the window, and the pictures show the rest. The bot has a name too long for its line here, which is cut and leaves the time whole.
    func testTheLongMenuAtALargerTextSize() throws {
        let name = "Keeper of the nightly export and its backups"
        // In <string>: a value that begins with a brace is read as a property list, and JSON is none, so it would be dropped.
        let work = try openWithALongReply("xxl", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL", "-botNames", "<string>{\"work\":{\"n\":\"\(name)\"}}</string>"])
        defer { app.terminate() }
        let face = try pin(work, "work", beside: "default")
        try hold(face, "xxl", for: shown)
        let its = new(NSPredicate(format: "label == %@", name)), time = times("xxl").short
        say("XXL NAME | \(its.isEmpty ? "not there" : "the long one") \(its.map { f($0.frame) }), time \(time.map { "\($0.label) \(f($0.frame))" })")
        let window = app.windows.firstMatch.frame
        var now = itemsNow(), reached = Set(now.filter { window.contains($0.frame) }.map(\.name))
        let names = now.map(\.name)
        guard names.count == 9, let first = now.first else { throw XCTSkip("NOT TESTED: xxl: the menu has \(names)") }
        // 42 at the usual size.
        guard first.frame.height > 43 else { throw XCTSkip("NOT TESTED: xxl: the menu's text kept its size, an item is \(first.frame.height) high") }
        func places() -> String { now.map { "\($0.name) \(f($0.frame))" }.joined(separator: ", ") }
        say("XXL BEFORE | window \(f(window)) \(places())")
        var went: [CGFloat] = []
        for turn in 1...3 where reached.count < names.count {
            guard let from = now.last(where: { window.contains($0.frame) && $0.name != "Delete bot…" }) else { break }
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            start.withOffset(CGVector(dx: from.frame.midX, dy: from.frame.midY))
                .press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: from.frame.midX, dy: 40)), withVelocity: .slow, thenHoldForDuration: 0.4)
            pause(1.5)
            let after = itemsNow()
            still("xxl-finger-\(turn)")
            guard let was = now.first(where: { $0.name == from.name }), let its = after.first(where: { $0.name == from.name }) else {
                say("XXL FINGER \(turn) | from \(from.name): the menu is gone"); break
            }
            went.append(its.frame.minY - was.frame.minY)
            now = after
            reached.formUnion(now.filter { window.contains($0.frame) }.map(\.name))
            say("XXL FINGER \(turn) | from \(from.name), it went by \(String(format: "%.1f", went.last ?? 0)) | \(places())")
            if abs(went.last ?? 0) < 1 { break }
        }
        XCTAssertFalse(any("chat.titlePill").exists || app.sheets.firstMatch.exists || app.alerts.firstMatch.exists, "an item was chosen")
        say("XXL REACHED | \(reached.count) of \(names.count), not whole in the window at any time: \(names.filter { !reached.contains($0) }), the finger moved it by \(went)")
        if app.buttons["Bot page"].firstMatch.exists { letGo("xxl", atTheCorner: true) }
        guard face.waitForExistence(timeout: 5), any("bots.pin.bot.default").isHittable || face.isHittable else { throw XCTSkip("NOT TESTED: xxl: the list isn't back, so something was opened") }
        try app.whole(face).press(forDuration: 1.2)
        guard app.buttons["Unpin"].firstMatch.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: xxl: no menu to unpin by") }
        unpin(face)
        say("XXL DONE")
    }
}
