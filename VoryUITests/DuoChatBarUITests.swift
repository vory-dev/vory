import XCTest

/// The open iPhone Duo upright with a chat open: the tab bar stays under it (#1032), a swipe from the left edge brings the
/// list under the finger, and the thread stands still meanwhile (#1031). The moves are the app's own notes, each with its
/// time (`-vory-path-probe -vory-thread-notes`, the readout `debug.chatpath`): "list", "thread", "inset" and "dock", from
/// where to where. In the demo; a check with nothing to read is NOT TESTED and fails.
@MainActor
final class DuoChatBarUITests: XCTestCase {
    private var app: XCUIApplication!
    private struct Move { let time: Double, what: String, from: Double, to: Double }

    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func text(_ id: String) -> String {
        let el = byID(id)
        guard el.exists else { return "" }
        return el.label.isEmpty ? (el.value as? String ?? "") : el.label
    }
    private var moves: [Move] {
        text("debug.chatpath").split(separator: "\n").compactMap { line in
            let p = line.split(separator: " ").map(String.init)
            guard p.count == 4, ["list", "thread", "inset", "dock", "page"].contains(p[1]),
                  let time = Double(p[0]), let from = Double(p[2]), let to = Double(p[3]) else { return nil }
            return Move(time: time, what: p[1], from: from, to: to)
        }
    }
    private var columns: String { text("geometry.window").components(separatedBy: "columns ").last ?? "?" }
    private var rows: XCUIElementQuery { app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'")) }
    private var listIsUp: Bool { rows.allElementsBoundByIndex.contains { $0.isHittable } }
    private func tab(_ title: String) -> XCUIElement { app.tabBars.buttons.matching(XCUIApplication.stockTab(title)).firstMatch }
    private var tabsCanBeTapped: Bool { ["Bots", "Chats", "Tasks", "Home", "More"].allSatisfy { tab($0).exists && tab($0).isHittable } }
    private var window: XCUIElement { app.windows.firstMatch }
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }

    /// The demo with its chat about the packing list open, the list away. False when there's nothing to test.
    private func openChat() -> Bool {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", look, "-tabLayout", "", "-tabLayout.duo", "",
                               "-tabLayout.homeFirstApplied", "YES", "-vory-geometry-probe", "-vory-path-probe",
                               "-vory-thread-notes", "-vory-dock-rest"]
        app.launch()
        guard rows.firstMatch.waitForExistence(timeout: 30) else { XCTFail("NOT TESTED: no chat list within 30 s"); return false }
        pause(2)
        let w = window.frame
        guard w.width >= 600, w.width < 700, w.height > w.width else { XCTFail("NOT TESTED: not the open Duo upright (\(w.size))"); return false }
        guard let row = rows.allElementsBoundByIndex.first(where: { $0.isHittable }) else { XCTFail("NOT TESTED: no row to tap"); return false }
        row.tap()
        guard byID("chat.titlePill").waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: the chat didn't open"); return false
        }
        pause(3)
        guard columns.hasPrefix("detailOnly"), !listIsUp else { XCTFail("NOT TESTED: the list isn't away"); return false }
        guard moves.contains(where: { $0.what == "dock" }) else { XCTFail("NOT TESTED: the app's notes of its moves are missing"); return false }
        return true
    }

    /// From the left edge to `x`, slowly, then held for a moment so that the lift has no speed of its own.
    private func swipe(to x: CGFloat) {
        let origin = window.coordinate(withNormalizedOffset: .zero), y = window.frame.height * 0.45
        origin.withOffset(CGVector(dx: 1, dy: y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
    }

    /// What moved in `step`. The thread, its inset and the dock may not.
    private func step(_ name: String, _ act: () -> Void) -> [Move] {
        let before = moves.last?.time ?? 0
        act()
        let all = moves, new = all.filter { $0.time > before }
        XCTAssertTrue((all.first?.time ?? 0) <= before, "NOT TESTED: \(name): notes were lost")
        let list = new.filter { $0.what == "list" }, rest = new.filter { $0.what != "list" }
        print("DUO_CHAT_BAR \(name) | list moves \(list.count), others \(rest.map { "\($0.what) \(Int($0.from))>\(Int($0.to))" }), columns \(columns), list \(listIsUp), tabs \(tabsCanBeTapped)")
        XCTAssertTrue(rest.isEmpty, "\(name): the chat moved under the list: \(rest.map { "\($0.what) \(Int($0.from)) to \(Int($0.to))" })")
        return list
    }

    private func putListAway() {
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.45)).tap()
        pause(2)
    }

    func testSwipeBringsTheListAndTheTabsWork() {
        guard openChat() else { return }
        defer { app.terminate() }
        let list = step("swipe") { swipe(to: 420) }
        XCTAssertTrue(listIsUp, "the swipe didn't bring the list")
        // Under the finger: in many steps to the right, not at once.
        XCTAssertGreaterThan(list.filter { $0.to > $0.from }.count, 10, "the list didn't follow the finger")
        XCTAssertTrue(tabsCanBeTapped, "the tabs can't be tapped with the list there")
        tab("Home").tap()
        XCTAssertTrue(byID("home.heading").waitForExistence(timeout: 10), "a tab tapped with the list there didn't open its page")
    }

    func testHalfASwipeLeavesTheListAway() {
        guard openChat() else { return }
        defer { app.terminate() }
        let list = step("half a swipe") { swipe(to: 90) }
        XCTAssertGreaterThan(list.count, 4, "NOT TESTED: the list never began to come")
        XCTAssertTrue(columns.hasPrefix("detailOnly") && !listIsUp, "the list stayed after half a swipe")
        XCTAssertTrue(byID("chat.titlePill").exists, "the chat is gone")
        XCTAssertTrue(tabsCanBeTapped, "the tab bar isn't there")
    }

    func testTheThreadStandsStillForTheButton() {
        guard openChat() else { return }
        defer { app.terminate() }
        let show = app.buttons["Show Sidebar"].firstMatch
        guard show.exists, show.isHittable else { return XCTFail("NOT TESTED: no Show Sidebar to tap") }
        _ = step("button") { show.tap(); pause(2) }
        XCTAssertTrue(listIsUp, "Show Sidebar didn't bring the list")
        _ = step("list put away") { putListAway() }
        XCTAssertFalse(listIsUp, "the list didn't go")
    }

    /// The first chat after a launch, and the keyboard: the reply bar 8 pt above the tab bar, 8 pt above the keyboard, and
    /// back, one way only each time.
    func testReplyBarStandsAboveTheTabBarAndTheKeyboard() {
        guard openChat() else { return }
        defer { app.terminate() }
        continueAfterFailure = true
        let bar = app.tabBars.firstMatch
        let first = moves.filter { $0.what == "dock" }
        print("DUO_CHAT_BAR first chat | dock \(first.map { "\($0.time)s \(Int($0.from))>\(Int($0.to))" }) \(text("debug.dockrest"))")
        // What the page's bottom inset started with, and what was measured: the same if the first chat's start is right.
        let page = moves.filter { $0.what == "page" }
        // Values without a tab bar in them aren't taken; they're only printed.
        let refused = text("debug.chatpath").split(separator: "\n").filter { $0.contains(" refused ") }
        print("DUO_CHAT_BAR first inset | \(page.map { "started \(Int($0.from)), measured \(Int($0.to))" }), not taken \(refused)")
        shot("duo-chat-bar-\(look)")
        guard bar.exists, !bar.frame.isEmpty else { return XCTFail("no tab bar under the chat") }
        let rest = byID("chat.dock").frame
        let terms = text("debug.dockrest").split(separator: ";").filter { $0.hasPrefix("pageInset") || $0.hasPrefix("barReserve") }
        print("DUO_CHAT_BAR numbers | \(terms.joined(separator: ", ")), card's bottom \(rest.maxY), tab bar's top \(bar.frame.minY)")
        XCTAssertEqual(Double(bar.frame.minY - rest.maxY), 8, accuracy: 1.5, "the reply bar's gap above the tab bar")
        // Its first note is from the layout before the page has its size. Every move from there goes to the place it has now.
        XCTAssertFalse(page.isEmpty, "NOT TESTED: the page's bottom inset wasn't measured")
        XCTAssertTrue(page.allSatisfy { $0.from == $0.to }, "the first chat started with another inset than the measured one")
        XCTAssertTrue(first.filter { $0.from != $0.to }.allSatisfy { abs($0.to - (first.last?.to ?? 0)) <= 1 },
                      "the first chat's reply bar had another place as the chat opened")
        checkLastRow("at rest", above: rest)

        let beforeKeyboard = moves.last?.time ?? 0
        let up = dockMoves { byID("composer.pill").tap(); wait(keyboard: true) }
        guard keyboardIsUp else { return XCTFail("NOT TESTED: no software keyboard") }
        let dock = byID("chat.dock").frame, keys = app.keyboards.firstMatch.frame
        print("DUO_CHAT_BAR keyboard up | dock \(dock) keyboard \(keys) moves \(up.map { Int($0.to) }) \(text("debug.dockrest"))")
        shot("duo-chat-bar-keyboard-\(look)")
        XCTAssertFalse(up.isEmpty, "NOT TESTED: the reply bar's way up wasn't noted")
        XCTAssertTrue(up.allSatisfy { $0.to <= $0.from + 2 }, "the reply bar went down on its way up: \(up.map { "\(Int($0.from)) to \(Int($0.to))" })")
        // By the app's own reading of the keyboard: its row of suggestions may stand above the frame the test is given.
        let kb = dockTerm("kb")
        XCTAssertGreaterThan(kb, 100, "NOT TESTED: the app read no keyboard")
        XCTAssertEqual(dockTerm("distance"), kb, accuracy: 1.5, "something is added to the keyboard's height")
        XCTAssertEqual(Double(window.frame.maxY - dock.maxY) - kb, 8, accuracy: 1.5, "the reply bar's gap above the keyboard")
        checkLastRow("with the keyboard up", above: dock)

        let down = dockMoves { swipeKeyboardDown() }
        guard !keyboardIsUp else { return XCTFail("NOT TESTED: the keyboard didn't go") }
        let back = byID("chat.dock").frame
        print("DUO_CHAT_BAR keyboard gone | dock \(back) moves \(down.map { Int($0.to) })")
        XCTAssertFalse(down.isEmpty, "NOT TESTED: the reply bar's way down wasn't noted")
        XCTAssertTrue(down.allSatisfy { $0.to >= $0.from - 2 }, "the reply bar went up on its way down: \(down.map { "\(Int($0.from)) to \(Int($0.to))" })")
        XCTAssertEqual(Double(back.maxY), Double(rest.maxY), accuracy: 1, "the reply bar isn't back in its place")
        let paged = moves.filter { $0.what == "page" && $0.time > beforeKeyboard }
        XCTAssertTrue(paged.isEmpty, "the page's bottom inset moved with the keyboard: \(paged.map { "\(Int($0.from)) to \(Int($0.to))" })")
        // The swipe scrolls the thread too.
        scrollToTheEnd()
        checkLastRow("after the keyboard", above: back)
    }

    private func scrollToTheEnd() {
        let jump = app.buttons["Jump to latest"].firstMatch
        if jump.exists, jump.isHittable { jump.tap(); pause(1.5) }
        for _ in 0..<2 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.3)))
            pause(1.5)
        }
    }

    /// The last message ends a little above the reply bar, not under it and not far above. Only a thread longer than the
    /// screen says so.
    private func checkLastRow(_ when: String, above dock: CGRect) {
        let frames = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'thread.row.'"))
            .allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
        let top = Double(frames.map(\.minY).min() ?? 0), gap = Double(dock.minY) - Double(frames.map(\.maxY).max() ?? 0)
        print("DUO_CHAT_BAR last message \(when) | \(gap) pt above the reply bar, first row from \(top)")
        XCTAssertLessThan(top, 200, "NOT TESTED: \(when): the thread is shorter than the screen")
        XCTAssertTrue(gap >= 4 && gap <= 24, "\(when): the last message ends \(gap) pt above the reply bar")
    }

    /// One of the dock's own terms (`debug.dockrest`), -1 without it.
    private func dockTerm(_ name: String) -> Double {
        text("debug.dockrest").split(separator: ";").first { $0.hasPrefix(name + " ") }
            .flatMap { Double($0.dropFirst(name.count + 1)) } ?? -1
    }

    /// A second tap on Chats with a chat open: the chat closes, the list is there, and words not sent yet are in the field when
    /// the same chat is opened again.
    func testASecondTapOnChatsBringsTheListAndKeepsTheWords() {
        guard openChat() else { return }
        defer { app.terminate() }
        let words = "seven tomato plants"
        let field = app.focusComposer(timeout: 10)
        field.typeText(words)
        pause(1)
        swipeKeyboardDown()
        pause(1)
        print("DUO_CHAT_BAR second tap, before | columns \(columns), list \(listIsUp), keyboard \(keyboardIsUp), field \(fieldSays)")
        guard !keyboardIsUp, columns.hasPrefix("detailOnly"), !listIsUp, byID("chat.titlePill").exists,
              fieldSays.contains(words) else { return XCTFail("NOT TESTED: no chat alone with the words in its field and the keyboard away") }
        guard tab("Chats").exists, tab("Chats").isHittable else { return XCTFail("Chats can't be tapped under the chat") }
        tab("Chats").tap()
        pause(2.5)
        print("DUO_CHAT_BAR second tap, after | columns \(columns), list \(listIsUp), chat \(byID("chat.titlePill").exists), tabs \(tabsCanBeTapped)")
        shot("duo-chat-bar-second-tap-\(look)")
        XCTAssertTrue(listIsUp, "the list isn't there after a second tap on Chats")
        guard let row = rows.allElementsBoundByIndex.first(where: { $0.isHittable }) else { return }
        row.tap()
        guard byID("chat.titlePill").waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            return XCTFail("NOT TESTED: the chat didn't open again")
        }
        pause(2)
        print("DUO_CHAT_BAR second tap, chat open again | field \(fieldSays)")
        shot("duo-chat-bar-second-tap-words-\(look)")
        XCTAssertTrue(fieldSays.contains(words), "the words are gone after a second tap on Chats")
    }

    /// What the message field has in it, tapped or at rest.
    private var fieldSays: String {
        ["composer.text", "composer.pill"].map(byID).filter { $0.exists }.map { "\($0.value as? String ?? "") \($0.label)" }.joined(separator: " / ")
    }

    private func dockMoves(_ act: () -> Void) -> [Move] {
        let before = moves.last?.time ?? 0
        act()
        pause(1.2)
        let all = moves
        XCTAssertTrue((all.first?.time ?? 0) <= before, "NOT TESTED: notes were lost")
        return all.filter { $0.time > before && $0.what == "dock" }
    }

    private func wait(keyboard up: Bool) {
        let end = Date().addingTimeInterval(5)
        while Date() < end, keyboardIsUp != up { pause(0.1) }
    }

    /// On the screen: one that has gone can still exist, below the window.
    private var keyboardIsUp: Bool {
        let keys = app.keyboards.firstMatch
        return keys.exists && !keys.frame.isEmpty && keys.frame.minY < window.frame.maxY - 20
    }

    /// Down the thread and past the keyboard's top, as the person does it. A tap in the thread closes it only without a
    /// hardware keyboard, and the simulator can have the Mac's.
    private func swipeKeyboardDown() {
        for attempt in 0..<2 where keyboardIsUp {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.28 : 0.30))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.80 : 0.86)))
            wait(keyboard: false)
        }
    }

    private func shot(_ name: String) { DuoTestHelpers.capturePicture(self, name: name, app: app) }
}
