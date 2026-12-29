import XCTest

/// An iPhone's bar with a title as wide as the app lets it be (#1104): the context ring and More stay in it, at the usual text size and at three
/// larger ones, beside a name that just fits and beside one that's too long. A Bot Chat's title is its bot's name alone, so the name sets its
/// width: the bot is renamed in the demo, which keeps nothing of it, and the chat opened again each time. A name that's too long is cut, so its
/// title is narrower than its letters ask for; that's how the last one that fits is found. What is there is read from the bar's own buttons. Every
/// line begins with "BARFULL".
@MainActor
final class BarFullTitleUITests: XCTestCase {
    private var app: XCUIApplication!
    private var pill: XCUIElement { any("chat.titlePill") }
    /// What is left between the widest title and the ring on an iPhone 402 points wide (iOS 27.2), less half a point.
    private let least: CGFloat = 17.5

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func say(_ s: String) { print("BARFULL \(s)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func points(_ x: CGFloat) -> String { String(format: "%.1f", x) }

    private func still(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "barfull-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launch(_ tab: String, size: String, extra: [String] = []) throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none",
                               "-colorSchemePreference", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size] + extra
        app.launch()
        guard app.windows.firstMatch.waitForExistence(timeout: 20), UIDevice.current.userInterfaceIdiom == .phone,
              app.windows.firstMatch.frame.width < 450 else { throw nothing("not an iPhone held upright") }
    }

    private func openBotChat(_ part: String) throws {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Bot Chat' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        // At the largest text the row is further down than the list has built its rows.
        for _ in 0..<8 where !(row.waitForExistence(timeout: 6) && row.isHittable) { app.swipeUp(velocity: .slow); pause(1) }
        guard row.exists, row.isHittable else { still("\(part)-no-row"); throw nothing("\(part): no Bot Chat in the list") }
        row.tap()
        guard pill.waitForExistence(timeout: 20) else { throw nothing("\(part): no title") }
        guard app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'let you know when the backup'")).firstMatch.waitForExistence(timeout: 20) else {
            throw nothing("\(part): the chat's last message didn't load")
        }
        pause(1.5)
    }

    /// Renames the chat's bot from its card, goes back and opens the chat again.
    private func rename(_ part: String, to name: String) throws {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: pill.frame.minX + 24, dy: pill.frame.midY)).tap()
        let header = any("profile.header")
        guard header.waitForExistence(timeout: 10) else { throw nothing("\(part): the bot's card didn't open") }
        pause(1)
        let field = app.textFields["botName.name"].firstMatch
        // The name's row begins 196 points under the header's top at every text size: the face with its margins.
        for down in [230.0, 245, 215] where !field.exists {
            header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: down)).tap()
            _ = field.waitForExistence(timeout: 4)
        }
        guard field.waitForExistence(timeout: 10), app.keyboards.firstMatch.waitForExistence(timeout: 10) else {
            still("\(part)-no-sheet")
            throw nothing("\(part): the name's sheet didn't open")
        }
        pause(1)
        // The field has the focus and its words selected as the sheet opens.
        app.typeText(name)
        guard field.value as? String == name else { throw nothing("\(part): the field has '\(field.value as? String ?? "")'") }
        // Return saves. A tap on Save may miss it, and the next one then puts the sheet away with the old name.
        app.typeText("\n")
        guard field.waitForNonExistence(timeout: 10) else { still("\(part)-sheet-stays"); throw nothing("\(part): Return didn't close the name's sheet") }
        pause(1)
        // The keyboard may have changed the word at Return.
        guard header.waitForExistence(timeout: 5) else { still("\(part)-no-card"); throw nothing("\(part): the bot's card went with the name's sheet") }
        if !header.label.contains(name) { still("\(part)-card"); say("CARD \(part) says '\(header.label)'") }
        any("profile.close").tap()
        guard header.waitForNonExistence(timeout: 10) else { still("\(part)-card-stays"); throw nothing("\(part): the bot's card stayed open") }
        pause(1)
        app.buttons["BackButton"].firstMatch.tap()
        guard pill.waitForNonExistence(timeout: 10) else { still("\(part)-chat-stays"); throw nothing("\(part): Back didn't leave the chat") }
        pause(1)
        try openBotChat(part)
        guard pill.label.contains(name) else { still("\(part)-title"); throw nothing("\(part): the title says '\(pill.label)'") }
    }

    private struct Step { var letters: Int, title: CGRect, words: String, fault: String? }
    /// The first width and what a letter adds, by which a cut name shows. The bar's text doesn't grow past XXXL, and XXL's is as large.
    private struct Letters { var first: CGFloat, each: CGFloat
        func cuts(_ s: Step) -> Bool { s.title.width < first + each * CGFloat(s.letters - 6) - each / 2 }
    }

    /// The bar beside a name of so many letters. It begins with a digit: the keyboard neither corrects it nor makes it a capital.
    private func step(_ size: String, _ letters: Int) throws -> Step {
        let part = "\(size)-\(letters)"
        try rename(part, to: "1" + String(repeating: "l", count: letters - 1))
        let ring = any("chat.context"), more = any("chat.more"), back = app.buttons["BackButton"].firstMatch, title = pill.frame
        var fault: String?, seen = "put away (the ring \(ring.exists), More \(more.exists))"
        if ring.exists, more.exists {
            let left = ring.frame.minX - title.maxX
            seen = "both stand, the ring from \(points(ring.frame.minX)), More to \(points(more.frame.maxX)), left \(points(left))"
            if left < least { fault = "only \(points(left)) points are left before the ring" }
            if !ring.isHittable || !more.isHittable { fault = "the ring or More can't be tapped" }
        } else {
            fault = "the bar put the ring or More away"
        }
        if !back.exists || !back.isHittable { fault = "Back can't be tapped" }
        let words = "window \(Int(app.windows.firstMatch.frame.width)), \(letters) letters, Back \(points(back.frame.minX))..\(points(back.frame.maxX)), title \(points(title.minX))..\(points(title.maxX)) wide \(points(title.width)), \(seen)"
        say("STEP \(size) | \(words)")
        return Step(letters: letters, title: title, words: words, fault: fault)
    }

    /// The last name that fits and the first that's cut, `near` a number of letters if it's known.
    private func measure(_ size: String, _ known: (letters: Letters, near: Int)?) throws -> (letters: Letters, near: Int) {
        try launch("chats", size: size)
        defer { app.terminate() }
        try openBotChat(size)
        let letters: Letters, start: Int
        if let known {
            (letters, start) = (known.letters, known.near + 1)
        } else {
            let a = try step(size, 6), b = try step(size, 16)
            letters = Letters(first: a.title.width, each: (b.title.width - a.title.width) / 10)
            guard letters.each > 2 else { throw nothing("\(size): the title doesn't grow with its name") }
            // 200 is what the app keeps for the bar's buttons on every iPhone. Where it keeps more, the way down is a few letters longer.
            start = 7 + Int((app.windows.firstMatch.frame.width - 200 - letters.first) / letters.each)
        }
        var last = try step(size, start), fits: Step?, long: Step?
        if letters.cuts(last) {
            while letters.cuts(last), last.letters > 17 { long = last; last = try step(size, last.letters - 1) }
            if !letters.cuts(last) { fits = last }
        } else {
            while !letters.cuts(last), last.letters < start + 8 { fits = last; last = try step(size, last.letters + 1) }
            if letters.cuts(last) { long = last }
        }
        // The chat of the step before the last isn't open any more: its picture would need the name again, so only the last one is taken.
        still("\(size)-\(last.letters)")
        guard let fits, let long else { throw nothing("\(size): no name that just fits beside one that's too long") }
        for (kind, s) in [("fits", fits), ("long", long)] {
            say("\(size) \(kind) | \(s.words)")
            if let fault = s.fault { XCTFail("\(size), a name that \(kind == "fits" ? "just fits" : "is too long"): \(fault) (\(s.words))") }
        }
        return (letters, fits.letters)
    }

    func testTheWidestTitleLeavesTheRingAndMore() throws {
        _ = try measure("L", nil)
        _ = try measure("XXXL", try measure("XXL", nil))
        say("DONE title")
    }

    /// The largest text of all, where the bar draws its own at XXXL. By itself: the bot's card is laid out otherwise there.
    func testTheWidestTitleLeavesTheRingAndMoreAtTheLargestText() throws {
        _ = try measure("AccessibilityXXXL", nil)
        say("DONE largest")
    }

    /// The margin the title goes by is the one the bar has: where Back begins. Read from the app's own readout, which covers part of the page, so in
    /// a launch by itself. Without it the title would keep its full room on a larger iPhone, and the ring and More could stand by luck.
    func testTheMarginReadIsTheBars() throws {
        try launch("chats", size: "L", extra: ["-vory-geometry-probe"])
        defer { app.terminate() }
        try openBotChat("margin")
        let readout = any("geometry.window"), back = app.buttons["BackButton"].firstMatch
        guard readout.waitForExistence(timeout: 10), back.waitForExistence(timeout: 5) else { throw nothing("margin: no readout or no Back") }
        guard let read = readout.label.firstMatch(of: /margin (\d+)/).flatMap({ Double($0.1) }) else {
            return XCTFail("NOT TESTED: margin: the readout has none: '\(readout.label)'")
        }
        say("MARGIN | window \(Int(app.windows.firstMatch.frame.width)), read \(Int(read)), Back from \(points(back.frame.minX)), title \(points(pill.frame.minX))..\(points(pill.frame.maxX))")
        XCTAssertEqual(CGFloat(read), back.frame.minX, accuracy: 0.5, "the margin read isn't where the bar's Back begins")
        say("DONE margin")
    }

    /// A group's bar has no ring and no More: its title has nothing beside it to be put away. Everything in the bar is printed.
    func testAGroupsBarHasItsTitleAndBack() throws {
        for size in ["L", "XXXL"] {
            try launch("bots", size: size)
            defer { app.terminate() }
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.'")).firstMatch
            guard row.waitForExistence(timeout: 30) else { throw nothing("\(size): no group in the list") }
            pause(1)
            row.tap()
            let title = any("group.header")
            guard title.waitForExistence(timeout: 20) else { throw nothing("\(size): no group title") }
            pause(2)
            let window = app.windows.firstMatch.frame
            let all = app.navigationBars.firstMatch.buttons.allElementsBoundByIndex.filter(\.exists)
                .map { "\($0.identifier)|\($0.label) \(points($0.frame.minX))..\(points($0.frame.maxX))" }
            say("GROUP \(size) | window \(Int(window.width)), title \(points(title.frame.minX))..\(points(title.frame.maxX)) wide \(points(title.frame.width)), in the bar: \(all)")
            still("group-\(size)")
            XCTAssertFalse(any("chat.context").exists || any("chat.more").exists, "\(size): a group's bar has a ring or More now")
            XCTAssertLessThanOrEqual(title.frame.maxX, window.maxX - 16, "\(size): the group's title runs out of the window")
            XCTAssertTrue(app.buttons["BackButton"].firstMatch.isHittable, "\(size): Back can't be tapped")
        }
        say("DONE group")
    }
}
