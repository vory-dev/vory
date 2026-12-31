import XCTest

/// Where a hold has to open nothing (#1123): a chat in the list while chats are being selected, and a card while Home is being edited. An empty menu could
/// still come up and take the next tap, so each part ends with one tap that has to do its own work. It runs in the demo and sends nothing.
@MainActor
final class HeldMenuUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ words: String) { print("HELDMENU \(words)") }
    private func open(_ tab: String) {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none"]
        app.launch()
    }
    private func chat(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch }
    /// The bar's "2 Selected", as a number.
    private var selected: Int? {
        app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' Selected'")).allElementsBoundByIndex.lazy
            .filter(\.exists).compactMap { Int($0.label.prefix { $0.isNumber }) }.first
    }

    func testAHeldChatOpensNothingWhileSelecting() throws {
        open("chats")
        defer { app.terminate() }
        let first = chat("Packing list for the lake weekend"), second = chat("Why is the NAS slow tonight?")
        guard first.waitForExistence(timeout: 40), first.isHittable, second.exists, second.isHittable else { throw XCTSkip("NOT TESTED: the two chats aren't in view") }
        pause(1.5)
        first.press(forDuration: 1.2)
        let select = app.buttons["Select"].firstMatch
        guard select.waitForExistence(timeout: 8) else { throw XCTSkip("NOT TESTED: no Select in a chat's menu") }
        DuoTestHelpers.capturePicture(self, name: "heldmenu-chat", app: app)
        select.tap()
        pause(1.5)
        guard selected != nil else { throw XCTSkip("NOT TESTED: the bar doesn't say how many are selected") }

        second.press(forDuration: 1.2)
        pause(1.5)
        DuoTestHelpers.capturePicture(self, name: "heldmenu-selecting", app: app)
        let menu = app.buttons["Archive"].firstMatch.exists && app.buttons["Open"].firstMatch.exists, before = selected
        // Before the next tap, which an open menu would keep from its row.
        XCTAssertFalse(menu, "a hold opens the chat's menu while selecting")
        second.tap()
        pause(1)
        say("SELECTING | a menu \(menu) | selected \(before ?? -1), after one tap \(selected ?? -1)")
        XCTAssertNotNil(before, "the bar's count is gone after the hold")
        XCTAssertNotEqual(selected, before, "the tap after the hold didn't reach the chat, so something was open over it")
        say("SELECTING DONE")
    }

    func testAHeldCardOpensNothingWhileHomeIsEdited() throws {
        open("dashboard")
        defer { app.terminate() }
        let edit = app.buttons["Edit Home"].firstMatch, done = app.buttons["Done"].firstMatch
        guard edit.waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: no Edit Home") }
        for _ in 0..<6 where !edit.isHittable { app.swipeUp(); pause(0.8) }
        guard edit.isHittable else { throw XCTSkip("NOT TESTED: Edit Home isn't in reach") }
        pause(1)

        // The card right over the button. First as it is, so the place is known to be a card's.
        let above = edit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -50))
        let quiet = Set(app.buttons.allElementsBoundByIndex.filter(\.exists).map(\.label))
        above.press(forDuration: 1.2)
        pause(1.5)
        let items = Set(app.buttons.allElementsBoundByIndex.filter(\.exists).map(\.label)).subtracting(quiet)
        DuoTestHelpers.capturePicture(self, name: "heldmenu-card", app: app)
        guard !items.isEmpty else { throw XCTSkip("NOT TESTED: a hold over Edit Home brings no card's menu") }
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.3)).tap()
        pause(1.5)

        edit.tap()
        guard done.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: Home isn't being edited after the tap") }
        pause(1)
        done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -50)).press(forDuration: 1.2)
        pause(1.5)
        DuoTestHelpers.capturePicture(self, name: "heldmenu-editing", app: app)
        let now = items.filter { app.buttons[$0].firstMatch.exists }
        XCTAssertEqual(now, [], "a hold opens the card's menu while Home is edited")
        done.tap()
        let left = edit.waitForExistence(timeout: 5)
        say("EDITING | the card's own items \(items.sorted()) | now \(now.sorted()) | one tap on Done ends it \(left)")
        XCTAssertTrue(left, "the tap after the hold didn't reach Done, so something was open over it")
        say("EDITING DONE")
    }

    /// Home's page down to its last buttons, on a new start. False when they don't come into reach.
    private func openHomesEnd() -> Bool {
        open("dashboard")
        let edit = app.buttons["Edit Home"].firstMatch
        guard edit.waitForExistence(timeout: 40) else { return false }
        for _ in 0..<6 where !edit.isHittable { app.swipeUp(); pause(0.8) }
        return edit.isHittable
    }
    /// Home's cards in the order the app comes with, by the button in Home's own settings: the order outlasts a start, and with it whatever a drag that
    /// went wrong left behind.
    private func resetHome() -> Bool {
        guard openHomesEnd() else { return false }
        app.scrollViews.buttons["Settings"].firstMatch.tap()
        let reset = app.buttons["Reset Home to default"].firstMatch
        _ = app.staticTexts["Open Vory on"].firstMatch.waitForExistence(timeout: 5)
        // Well over the tab bar, which would take the tap.
        func isClear() -> Bool { reset.exists && reset.isHittable && reset.frame.midY < app.windows.firstMatch.frame.maxY - 100 }
        for _ in 0..<8 where !isClear() { app.swipeUp(); pause(0.8) }
        guard isClear() else { return false }
        reset.tap()
        pause(1)
        app.terminate()
        return true
    }

    /// The last card is dragged onto the one before it, and back again. A drag near a bar scrolls the page, and the card then lands on another one: so both
    /// ends of each drag stand away from the bars, and a page that scrolled all the same is no result.
    func testACardIsDraggedWhileHomeIsEdited() throws {
        addTeardownBlock { @MainActor in
            self.say("DRAG | Home is reset at the end: \(self.resetHome())")
            self.app.terminate()
        }
        guard resetHome() else { throw XCTSkip("NOT TESTED: Home can't be put in its usual order") }
        guard openHomesEnd() else { throw XCTSkip("NOT TESTED: Edit Home isn't in reach") }
        let done = app.buttons["Done"].firstMatch
        app.buttons["Edit Home"].firstMatch.tap()
        guard done.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: Home isn't being edited after the tap") }
        pause(1)

        let home = app.scrollViews.containing(.staticText, identifier: "Pick up where you left off").firstMatch
        let upper = home.staticTexts["Pick up where you left off"].firstMatch
        let lower = home.staticTexts.matching(NSPredicate(format: "label IN {'Since you were here', 'The last day'}")).firstMatch
        let cards = [("overview", home.staticTexts["Overview"].firstMatch), ("bots", home.staticTexts["Bots"].firstMatch), ("pick up", upper), ("since", lower)]
        func order() -> [String] { cards.filter { $0.1.exists }.map { ($0.0, $0.1.frame.minY) }.sorted { $0.1 < $1.1 }.map { $0.0 } }
        let usual = ["overview", "bots", "pick up", "since"], other = ["overview", "bots", "since", "pick up"]
        // The words of the last card are held, 100 points under its title, and it's let go in the middle of the other card, 160 points under that title.
        func drag() throws {
            let window = app.windows.firstMatch.frame, from = lower.frame.minY + 100, to = upper.frame.minY + 160, end = done.frame.minY
            guard min(from, to) > window.minY + 180, max(from, to) < window.maxY - 200 else {
                throw XCTSkip("NOT TESTED: a drag from \(from) to \(to) comes near a bar")
            }
            func point(_ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.midX, dy: y)) }
            point(from).press(forDuration: 1, thenDragTo: point(to), withVelocity: .slow, thenHoldForDuration: 0.4)
            pause(2)
            say("DRAG | from \(from) to \(to) | the page's end \(end), then \(done.frame.minY) | \(order())")
            // Two cards that change places leave the page's end where it is.
            guard abs(done.frame.minY - end) < 4 else { throw XCTSkip("NOT TESTED: the page scrolled during the drag") }
        }
        guard order() == usual else { throw XCTSkip("NOT TESTED: Home isn't in its usual order: \(order())") }
        say("DRAG | upper \(upper.frame.minY), lower \(lower.frame.minY) | \(order())")
        try drag()
        DuoTestHelpers.capturePicture(self, name: "heldmenu-dragged", app: app)
        XCTAssertEqual(order(), other, "the card can't be dragged while Home is edited")
        try drag()
        XCTAssertEqual(order(), usual, "the card can't be dragged back")
        done.tap()
        XCTAssertTrue(app.buttons["Edit Home"].firstMatch.waitForExistence(timeout: 5), "one tap on Done doesn't end it")
        say("DRAG DONE")
    }
}
