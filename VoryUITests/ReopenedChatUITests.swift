import XCTest

/// A chat opened a second time from its bot's page stands at its end, as it did the first time. Its rows are there at once then,
/// and are laid out before the room for the bars is. A chat too long for the room between the bars, and short enough for the
/// screen without them, stood at its top for good on the iPhone Duo open upright, its last message behind the reply bar and the
/// tab bar. In the built-in demo.
@MainActor
final class ReopenedChatUITests: XCTestCase {
    private struct Chat { var name: String, first: String, last: String }
    private static let packing = Chat(name: "Packing list", first: "heading to the lake for two", last: "Have a great trip")
    /// Many screens long.
    private static let long = Chat(name: "Morning checks", first: "", last: "Traffic over the last day")
    private static let others = [Chat(name: "Colors for the garden", first: "community garden needs a sign", last: "hex codes handy"),
                                 Chat(name: "Newsletter intro", first: "rewrite the intro of this month", last: "Preview line:"),
                                 Chat(name: "Compare three", first: "an e-reader for travel", last: "on a budget, but keep it away"),
                                 Chat(name: "Rename the lake trip", first: "rename the lake trip photos so", last: "on a copy of the folder first"),
                                 Chat(name: "Soil for the raised", first: "building two raised beds", last: "add them to the shopping list")]

    private var app: XCUIApplication!
    /// When a chat's row was last tapped.
    private var tapped = Date()
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func text(_ part: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    private func one(_ v: CGFloat) -> String { String(format: "%.1f", v) }
    private func say(_ s: String) { print("REOPENED \(s)") }

    private func drag(from: CGFloat, to: CGFloat) {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// The app on the bot's page, its chats under it.
    private func openTheBotsPage(size: String, pose: String) throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-restore.openChat", "none", "-launchTab", "bots",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)", "-vory-geometry"]
        app.launch()
        let card = any("bots.card.default")
        guard card.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(size): no card of the bot") }
        pause(1)
        card.tap()
        guard app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(size): the bot's page didn't open") }
        // The closed Duo by its window, a line of its own for each test.
        let window = app.windows.firstMatch.frame.size
        if Int(window.width) == 466, Int(window.height) == 678 {
            print("STOCKTABS_CODE POSE closed-reopened-\(pose) window \(Int(window.width))x\(Int(window.height))")
        }
    }

    /// Opens the chat by its row, which a drag or a few bring into reach. False when it has none. `atOnce` doesn't wait for the chat:
    /// each wait for an element takes a second or more here, and the app has looked at the thread's place for the last time by then.
    private func open(_ chat: Chat, atOnce: Bool = false) -> Bool {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.card')", chat.name)).firstMatch
        let height = app.windows.firstMatch.frame.height
        // In the page's middle: clear of a tab bar, under which a row reads as hittable too.
        func reachable() -> Bool { row.exists && row.isHittable && row.frame.midY > height * 0.12 && row.frame.midY < height * 0.82 }
        _ = row.waitForExistence(timeout: 3)
        for _ in 0..<7 where !reachable() { drag(from: 0.7, to: 0.4); pause(0.6) }
        for _ in 0..<9 where !reachable() { drag(from: 0.4, to: 0.7); pause(0.6) }
        guard reachable() else { return false }
        tapped = Date()
        row.tap()
        if atOnce { return true }
        return any("chat.titlePill").waitForExistence(timeout: 20) && text(chat.last).waitForExistence(timeout: 20)
    }

    private func leave(_ part: String) throws {
        let back = app.buttons["BackButton"].firstMatch
        guard back.waitForExistence(timeout: 5), back.isHittable else { throw XCTSkip("NOT TESTED: \(part): no Back") }
        back.tap()
        guard any("chat.titlePill").waitForNonExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): Back didn't leave the chat") }
        pause(1.5)
    }

    /// How far the last message ends over the reply bar: below zero it's behind it.
    private func overTheBar(_ chat: Chat) -> CGFloat { any("chat.dock").frame.minY - text(chat.last).frame.maxY }

    /// How much longer the chat is than the room between the bars, standing at its end, and how much room the bars take. The
    /// thread's own readout has the insets, and a thread's first message begins 53 pt under its top, below the date.
    private func length(_ chat: Chat) -> (longer: CGFloat, bars: CGFloat)? {
        let readout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'dockTop'")).firstMatch, first = text(chat.first)
        guard readout.exists, first.exists, let m = readout.label.firstMatch(of: /inset (\d+) dist .* adj (-?\d+)\/(-?\d+)/),
              let inset = Double(m.1), let top = Double(m.2), let bottom = Double(m.3) else { return nil }
        return (CGFloat(top) + 53 - first.frame.minY, CGFloat(top - 16 + bottom - inset - 8))
    }

    /// Opens the chat, leaves it and opens it again: its last message stands where it did.
    private func check(_ part: String, _ chat: Chat) throws {
        let first = overTheBar(chat)
        guard first >= 0 else { XCTFail("NOT TESTED: \(part): the first opening doesn't stand at its end (\(one(first)))"); return }
        try leave(part)
        guard open(chat) else { XCTFail("NOT TESTED: \(part): the chat didn't open again"); return }
        // The push, and the thread's last look at its place (1.2 s).
        pause(3)
        let second = overTheBar(chat)
        say("\(part) | over the bar by \(one(first)) at first, \(one(second)) again")
        DuoTestHelpers.capturePicture(self, name: "reopened-\(part)", app: app, includeAllScreens: true)
        XCTAssertEqual(second, first, accuracy: 8, "\(part): the chat opened again doesn't stand at its end")
    }

    /// On the open Duo upright this chat is of such a length at both sizes.
    func testAChatOpenedAgainStandsAtItsEnd() throws {
        continueAfterFailure = true
        for size in ["L", "M"] {
            try openTheBotsPage(size: size, pose: "end")
            guard open(Self.packing) else { throw XCTSkip("NOT TESTED: packing-\(size): the chat didn't open") }
            pause(3)
            if let l = length(Self.packing) { say("LENGTH packing-\(size) | \(one(l.longer)) longer than the room, the bars take \(one(l.bars))") }
            try check("packing-\(size)", Self.packing)
            app.terminate()
        }
        say("END DONE")
    }

    /// A chat of many screens stands at its end the second time too, with or without the bars' room.
    func testALongChatOpenedAgainStandsAtItsEnd() throws {
        try openTheBotsPage(size: "L", pose: "long")
        defer { app.terminate() }
        guard open(Self.long) else { throw XCTSkip("NOT TESTED: long: the chat didn't open") }
        pause(3)
        try check("long", Self.long)
        say("LONG DONE")
    }

    /// On any screen: the demo's chats at a few text sizes, and each that is of such a length there opened again.
    func testEveryChatOfSuchALengthStandsAtItsEnd() throws {
        continueAfterFailure = true
        var checked = 0
        for size in ["L", "S", "XXL"] where checked < 3 {
            try openTheBotsPage(size: size, pose: "every")
            for chat in [Self.packing] + Self.others where checked < 3 {
                let part = "\(chat.name.split(separator: " ")[0])-\(size)"
                guard open(chat) else {
                    say("LENGTH \(part) | not opened")
                    if any("chat.titlePill").exists { try leave(part) }
                    continue
                }
                pause(2)
                guard let l = length(chat) else { say("LENGTH \(part) | no measure"); try leave(part); continue }
                let fits = l.longer >= 12 && l.longer <= l.bars - 12
                say("LENGTH \(part) | \(one(l.longer)) longer than the room, the bars take \(one(l.bars)): \(fits ? "of such a length" : "not")")
                if fits { try check(part, chat); checked += 1 }
                try leave(part)
            }
            app.terminate()
        }
        guard checked > 0 else { throw XCTSkip("NOT TESTED: every: none of the chats is of such a length on this screen") }
        say("EVERY DONE \(checked)")
    }

    /// The readout's lower edge and the reply bar's top in shares of the window: the reader's drag runs between them.
    private func sayWhereTheDragRuns(_ part: String) {
        let window = app.windows.firstMatch.frame, bar = any("chat.dock").frame
        let readout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'dockTop'")).firstMatch.frame
        func share(_ y: CGFloat) -> String { String(format: "%.3f", (y - window.minY) / window.height) }
        let clear = readout.maxY < window.minY + window.height * 0.45 && bar.minY > window.minY + window.height * 0.7
        say("\(part) | the readout ends at \(share(readout.maxY)), the reply bar begins at \(share(bar.minY)): the drag from 0.45 to 0.70 is \(clear ? "clear of both" : "NOT clear of both"), the keyboard is \(app.keyboards.firstMatch.exists ? "UP" : "down")")
    }

    /// Whoever scrolls up right after opening it again is left there: nothing takes the thread back to its end.
    func testAReaderWhoScrollsUpIsLeftThere() throws {
        continueAfterFailure = true
        try openTheBotsPage(size: "L", pose: "reader")
        defer { app.terminate() }
        for (part, chat) in [("reader-packing", Self.packing), ("reader-long", Self.long)] {
            guard open(chat) else { throw XCTSkip("NOT TESTED: \(part): the chat didn't open") }
            pause(2)
            let end = overTheBar(chat)
            sayWhereTheDragRuns(part)
            let window = app.windows.firstMatch.frame
            try leave(part)
            guard open(chat, atOnce: true) else { throw XCTSkip("NOT TESTED: \(part): the chat didn't open again") }
            // The drag begins as soon as the thread stands at its end: from its top a drag down shows nothing.
            // The bar's own place comes from the same look: a keyboard that came up by itself puts it over the drag's way,
            // and a look of its own would cost the time before the app's last one.
            var barTop: CGFloat = 0
            func place() -> CGFloat? {
                guard any("chat.dock").exists, text(chat.last).exists else { return nil }
                barTop = any("chat.dock").frame.minY
                return barTop - text(chat.last).frame.maxY
            }
            func share(_ y: CGFloat) -> CGFloat { (y - window.minY) / window.height }
            var seen = place()
            while seen.map({ abs($0 - end) > 8 }) ?? true, Date().timeIntervalSince(tapped) < 4 { pause(0.1); seen = place() }
            guard let again = seen else { throw XCTSkip("NOT TESTED: \(part): the chat didn't open again") }
            let stood = Date().timeIntervalSince(tapped)
            // From below the thread's readout, which takes a touch that begins on it.
            let began = Date().timeIntervalSince(tapped)
            drag(from: 0.45, to: 0.7)
            let ended = Date().timeIntervalSince(tapped), at = overTheBar(chat)
            let barBefore = share(barTop), barAfter = share(any("chat.dock").frame.minY)
            say("\(part) | the reply bar begins at \(String(format: "%.3f", barBefore)) right before the drag, \(String(format: "%.3f", barAfter)) after it, the keyboard is \(app.keyboards.firstMatch.exists ? "UP" : "down")")
            pause(3)
            let later = overTheBar(chat)
            say("\(part) | over the bar by \(one(end)) at its end, \(one(again)) again, \(one(at)) after the drag, \(one(later)) 3 s later")
            // The app looks at the thread's place twice after an opening, the last time at 1.2 s.
            say("\(part) | after the tap: \(abs(again - end) <= 8 ? "at its end" : "NOT at its end") by \(one(stood)) s, the drag from \(one(began)) to \(one(ended)) s, begun \(began < 1.2 ? "before" : "AFTER") the app's last look")
            DuoTestHelpers.capturePicture(self, name: "reopened-\(part)", app: app, includeAllScreens: true)
            XCTAssertEqual(again, end, accuracy: 8, "\(part): the chat opened again doesn't stand at its end")
            XCTAssertGreaterThan(min(barBefore, barAfter), 0.7, "NOT TESTED: \(part): the reply bar stood in the drag's way")
            XCTAssertLessThan(at, end - 24, "NOT TESTED: \(part): the drag didn't scroll the thread up")
            XCTAssertEqual(later, at, accuracy: 8, "\(part): the thread didn't stay where the reader left it")
            try leave(part)
        }
        say("READER DONE")
    }
}
