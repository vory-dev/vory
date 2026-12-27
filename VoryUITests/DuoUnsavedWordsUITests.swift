import XCTest

/// What's typed in a bot's instructions or description and not saved, over a fold of the Duo (#725). All need the mock (HERMES_E2E_URL / TOKEN /
/// BUNDLE) with instructions it keeps for each bot (`PUT /api/profiles/<bot>/soul`) and a save that fails once (`GET /mock/fail-soul`). The runner
/// presses for `SPLIT81 CUE <n> <open|closed>`, counted through the whole run. HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class DuoUnsavedWordsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }
    private static var cues = 0
    private static let unsaved = "You have unsaved changes."
    private static let changed = "These instructions changed on the gateway since you started. Saving replaces them."
    private static let given = "Keep the answers short."

    override func setUp() { continueAfterFailure = false }

    // MARK: Reading

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ words: String) { print("UNSAVED \(look) \(words)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "unsaved-\(look)-\(name)", app: app) }
    private var isClosed: Bool { let s = app.windows.firstMatch.frame.size; return min(s.width, s.height) < 550 }
    private var editor: XCUIElement { app.textViews.firstMatch }
    private var saveButton: XCUIElement { app.buttons["Save instructions"].firstMatch }
    /// The description's field, by its placeholder or, with words in it, by them.
    private var about: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Description' OR ((elementType == %lu OR elementType == %lu) AND value CONTAINS 'Work profile')",
                                                             XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue)).firstMatch
    }
    private func says(_ words: String) -> Bool { app.staticTexts[words].firstMatch.exists }
    private var saysAnything: Bool { says(Self.unsaved) || says(Self.changed) || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'This description changed'")).firstMatch.exists }

    /// Said before it's judged: whose page it is, what stands in the field, and what the line under it says.
    private func seen(_ field: XCUIElement, of bot: String, in test: String = #function, at line: Int = #line) {
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'unsaved changes' OR label CONTAINS 'changed on the gateway'")).firstMatch
        let words = field.exists ? "'\(((field.value as? String) ?? "").replacingOccurrences(of: "\n", with: "\\n"))'" : "no field"
        say("WORDS \(test) \(line) | bot \(bot) | field \(words) | line \(note.exists ? "'\(note.label)'" : "none")")
    }

    // MARK: The mock

    private final class Answer: @unchecked Sendable { var isGood = false }
    private func ask(_ path: String, _ method: String = "GET", _ body: [String: String]? = nil) throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !token.isEmpty, let url = URL(string: base + path) else {
            throw nothing("needs the mock (HERMES_E2E_URL / TOKEN)")
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            answer.isGood = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + 12) == .success, answer.isGood else { throw nothing("the mock didn't take \(method) \(path)") }
    }
    private func setInstructions(_ text: String, of bot: String) throws { try ask("/api/profiles/\(bot)/soul", "PUT", ["content": text]) }

    // MARK: Doing

    /// The Bots tab over the mock, on the open Duo on its side, with the same instructions for both bots.
    private func open(_ part: String, extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment
        guard let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw nothing("no bundle") }
        for bot in ["default", "work"] { try setInstructions(Self.given, of: bot) }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", e["HERMES_E2E_URL"] ?? "", e["HERMES_E2E_TOKEN"] ?? "", "Workshop", "-companionPromptShown", "YES", "-launchTab", "bots",
                               "-restore.openChat", "none", "-colorSchemePreference", look, "-vory-path-probe"] + extra
        func start() throws {
            app.launch()
            guard any("bots.row.work").waitForExistence(timeout: 40) else { throw nothing("\(part): no row in the list") }
            pause(2)
        }
        try start()
        if Self.cues > 0, isClosed {
            // The test before this one left the Duo closed. The app starts anew once it's open.
            try fold(false, part)
            app.terminate()
            try start()
        }
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) window \(Int(w.width))x\(Int(w.height))")
        guard w.width > 900, w.height < 700 else { throw nothing("\(part): needs the open Duo on its side") }
    }
    /// The bot's settings from its row's menu, at Instructions. Closed, the list has to be in front.
    private func openSettings(of bot: String, _ part: String) throws {
        let row = any("bots.row." + bot)
        guard row.waitForExistence(timeout: 10), row.isHittable else { throw nothing("\(part): no row of \(bot)") }
        row.press(forDuration: 1.2)
        let settings = app.buttons["Bot settings"].firstMatch
        guard settings.waitForExistence(timeout: 8) else { throw nothing("\(part): no Bot settings in the menu") }
        settings.tap()
        try pickInstructions(part)
    }
    private func pickInstructions(_ part: String) throws {
        let tab = any("profile.tab.instructions")
        guard tab.waitForExistence(timeout: 10) else {
            still("\(part)-no-card")
            XCTAssertFalse(any("bots.row.work").isHittable, "\(part): the list stands there and the bot's settings are gone")
            throw nothing("\(part): the card has no Instructions")
        }
        tab.tap()
        pause(1)
    }
    private func openEditor(_ part: String) throws {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Instructions (SOUL.md)'")).firstMatch
        guard row.waitForExistence(timeout: 10), row.isHittable else { throw nothing("\(part): no Instructions (SOUL.md) row") }
        row.tap()
        guard editor.waitForExistence(timeout: 15) else { throw nothing("\(part): the editor didn't open") }
        // Once the page has come to rest: a tap on one that's still sliding in gives no cursor.
        var last = CGRect.null
        _ = wait(6) { let now = editor.frame, rests = now == last; last = now; return rests && editor.isHittable }
        pause(1)
    }
    /// Types into the editor, and gives what stands in it then.
    private func type(_ words: String, _ part: String) throws -> String {
        guard editor.value as? String == Self.given else { throw nothing("\(part): the editor has '\(editor.value as? String ?? "")'") }
        tapTheFirstLine(at: 300)
        editor.typeText(words)
        pause(1)
        guard let now = editor.value as? String, now.contains(words), now != Self.given else { throw nothing("\(part): the editor didn't take the words") }
        XCTAssertFalse(saysAnything, "\(part): a line about unsaved changes while somebody types for the first time")
        return now
    }
    private func fold(_ closed: Bool, _ part: String) throws {
        Self.cues += 1
        print("SPLIT81 CUE \(Self.cues) \(closed ? "closed" : "open")"); fflush(nil)
        pause(8)
        guard wait(50, until: { isClosed == closed }) else { throw nothing("\(part): the Duo isn't \(closed ? "closed" : "open")") }
        pause(2)
        sayStack("\(part) \(closed ? "closed" : "open")")
    }
    /// What the stack did, by the app's own notes: made, a write let go, made again.
    private func sayStack(_ part: String) {
        let notes = any("debug.chatpath")
        let its = notes.exists ? notes.label.split(separator: "\n").map(String.init).filter { $0.contains("folded") || $0.contains("detail") } : []
        say("STACK \(part) | \(its.suffix(10).joined(separator: " | "))")
    }
    private func back(_ part: String) throws {
        try XCTUnwrap(app.appBack(), "\(part): no Back").tap()
        pause(1.5)
    }

    // MARK: The instructions

    /// Folded with the editor open: the card stands there, and the editor has the words again, with the line. Open again, the same.
    func testAFoldKeepsTypedInstructions() throws {
        try open("fold")
        defer { app.terminate() }
        try openSettings(of: "work", "fold")
        try openEditor("fold")
        let typed = try type(" And friendly.", "fold")
        for closed in [true, false, true, false] {
            try fold(closed, "fold")
            let part = closed ? "closed" : "open again"
            if !editor.exists { try pickInstructions(part); try openEditor(part) }
            seen(editor, of: "work")
            XCTAssertEqual(editor.value as? String, typed, "\(part): the words are gone")
            XCTAssertTrue(says(Self.unsaved), "\(part): nothing says that they aren't saved")
            XCTAssertTrue(saveButton.isEnabled, "\(part): they can't be saved")
            still("fold-\(closed ? "closed" : "open")")
        }
        say("FOLD DONE")
    }

    /// Back is told surely: opened again the editor has the gateway's text and no line, and no fold brings the words back. Back twice, the same.
    func testBackLeavesTheGatewaysText() throws {
        try open("back")
        defer { app.terminate() }
        try openSettings(of: "work", "back")
        for times in [1, 2] {
            try openEditor("back")
            _ = try type(" And friendly.", "back")
            try back("back")
            if times == 2 { any("bots.row.default").tap(); pause(1.5); try openSettings(of: "work", "back") }
            try openEditor("back")
            seen(editor, of: "work")
            XCTAssertEqual(editor.value as? String, Self.given, "Back kept the words")
            XCTAssertFalse(saysAnything, "a line about unsaved changes after Back")
            try back("back")
        }
        try fold(true, "back")
        try pickInstructions("back")
        try openEditor("back")
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, Self.given, "the fold brought the words back")
        XCTAssertFalse(saysAnything, "a line about unsaved changes, and there are none")
        // Back out of the settings themselves, right after a fold.
        try back("back")
        try fold(false, "back")
        let settings = any("profile.tab.instructions")
        guard settings.waitForExistence(timeout: 8) else { still("back-open"); XCTFail("open again, the bot's settings are gone"); return }
        Self.cues += 1
        print("SPLIT81 CUE \(Self.cues) closed"); fflush(nil)
        guard wait(50, until: { isClosed }) else { throw nothing("back: the Duo isn't closed") }
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "the bot's settings are gone after the fold")
        try XCTUnwrap(app.appBack(), "the bot's settings have no Back").tap()
        XCTAssertTrue(wait(8) { any("bots.row.work").isHittable && !settings.exists }, "Back right after a fold doesn't lead out of the bot's settings")
        pause(3)
        XCTAssertFalse(settings.exists, "the bot's settings came back by themselves")
        sayStack("back right after")
        say("BACK DONE")
    }

    /// How many swipes back began on this stack since the first look, and how far the last one took the page, by the app's own readout.
    private func swipesBack() -> (began: Int, farthest: Double)? {
        let readout = any("debug.popprobe")
        guard readout.waitForExistence(timeout: 3) else { return nil }
        let parts = readout.label.components(separatedBy: " ")
        func value(_ key: String) -> String? { parts.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } }
        guard let began = value("swipesBegan").flatMap({ Int($0) }), let farthest = value("swipeFarthest").flatMap({ Double($0) }) else { return nil }
        return (began, farthest)
    }

    /// On the closed Duo a tap into the instructions gives the cursor and the keyboard: on the words, and in the empty part below them.
    /// Each tap is the first one in an editor that was just opened.
    func testATapInTheClosedEditorGivesTheCursor() throws {
        try open("cursor")
        defer { app.terminate() }
        try openSettings(of: "work", "cursor")
        try openEditor("cursor")
        try fold(true, "cursor")
        if !editor.exists { try pickInstructions("cursor"); try openEditor("cursor") }
        var got: [String] = []
        for (time, way) in ["words", "empty part"].enumerated() {
            if time > 0 { try back("cursor"); try openEditor("cursor") }
            let box = editor.frame
            if way == "words" { tapTheFirstLine(at: 60) }
            else { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 190, dy: 420)).tap() }
            pause(2)
            let keys = app.keyboards.firstMatch, has = (editor.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
            say("CURSOR \(way) | editor \(box) cursor \(has) keyboard \(keys.exists ? "\(keys.frame)" : "none")")
            still("cursor-\(way.prefix(5))")
            if has { got.append(way) }
        }
        say("CURSOR DONE | taken by \(got.joined(separator: ", "))")
        XCTAssertEqual(got, ["words", "empty part"], "a tap gives no cursor")
    }
    /// A tap by place: the editor runs under the status bar, and XCTest's own tap lands in its top corner, which isn't the app's.
    private func tapTheFirstLine(at x: CGFloat) {
        editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: max(20, 100 - editor.frame.minY))).tap()
    }

    /// A swipe back that's begun and let go isn't Back: the editor stays, and a fold after it keeps the words. Typed while open, swiped closed.
    func testASwipeBackThatIsLetGoKeepsTheWords() throws {
        try open("swipe", extra: ["-vory-pop-probe"])
        defer { app.terminate() }
        try openSettings(of: "work", "swipe")
        try openEditor("swipe")
        let typed = try type(" And friendly.", "swipe")
        try fold(true, "swipe")
        if !editor.exists { try pickInstructions("swipe"); try openEditor("swipe") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "closed: the words are gone")
        let zero = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero), y = app.windows.firstMatch.frame.height * 0.4, before = swipesBack()
        zero.withOffset(CGVector(dx: 10, dy: y))
            .press(forDuration: 0.1, thenDragTo: zero.withOffset(CGVector(dx: 100, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
        guard editor.exists, editor.isHittable else { throw nothing("swipe: it went all the way back") }
        guard let before, let after = swipesBack(), after.began > before.began, after.farthest > 0 else { throw nothing("swipe: nothing shows that a swipe back began") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "the words are gone")
        try fold(false, "swipe")
        if !editor.exists { try pickInstructions("swipe"); try openEditor("swipe") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "the swipe that was let go took the words")
        XCTAssertTrue(says(Self.unsaved), "nothing says that they aren't saved")
        say("SWIPE DONE | let go at \(after.farthest)")
    }

    /// A save that fails keeps the words, also over a fold. Once saved they're gone, and the editor has the saved text without a line.
    func testASaveEndsIt() throws {
        try open("save")
        defer { app.terminate() }
        try openSettings(of: "work", "save")
        try openEditor("save")
        let typed = try type(" And friendly.", "save")
        try ask("/mock/fail-soul")
        saveButton.tap()
        pause(3)
        XCTAssertTrue(editor.exists, "the editor closed though the save failed")
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "the failed save took the words")
        still("save-failed")
        try fold(true, "save")
        if !editor.exists { try pickInstructions("save"); try openEditor("save") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "after the failed save the fold took the words")
        saveButton.tap()
        XCTAssertTrue(wait(10) { !editor.exists }, "the editor stays after the save")
        for part in ["saved", "saved, and open"] {
            if part != "saved" { try back("save"); try fold(false, "save"); try pickInstructions("save") }
            try openEditor("save")
            seen(editor, of: "work")
            XCTAssertEqual(editor.value as? String, typed, "\(part): the editor doesn't have the saved text")
            XCTAssertFalse(saysAnything, "\(part): a line about unsaved changes")
        }
        say("SAVE DONE")
    }

    /// One bot's words never stand in another one's editor.
    func testOneBotsWordsStayItsOwn() throws {
        try open("two")
        defer { app.terminate() }
        try openSettings(of: "work", "two")
        try openEditor("two")
        let typed = try type(" And friendly.", "two")
        try fold(true, "two")
        try fold(false, "two")
        try openSettings(of: "default", "two")
        try openEditor("two")
        seen(editor, of: "default")
        XCTAssertEqual(editor.value as? String, Self.given, "the other bot's editor has the words")
        XCTAssertFalse(saysAnything, "the other bot's editor speaks of unsaved changes")
        try openSettings(of: "work", "two")
        try openEditor("two")
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "the first bot's words are gone")
        say("TWO DONE")
    }

    /// The gateway's text changed since the typing began: the words are there, and the line says so.
    func testItSaysThatTheInstructionsChanged() throws {
        try open("changed")
        defer { app.terminate() }
        try openSettings(of: "work", "changed")
        try openEditor("changed")
        let typed = try type(" And friendly.", "changed")
        try setInstructions("Answer in rhymes.", of: "work")
        try fold(true, "changed")
        if !editor.exists { try pickInstructions("changed"); try openEditor("changed") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, typed, "the words are gone")
        XCTAssertTrue(says(Self.changed), "nothing says that the gateway has another text now")
        XCTAssertFalse(says(Self.unsaved), "it speaks of unsaved changes alone")
        still("changed")
        say("CHANGED DONE")
    }

    /// Nothing typed: no fold makes the editor speak of unsaved changes.
    func testNothingTypedNothingSaid() throws {
        try open("none")
        defer { app.terminate() }
        try openSettings(of: "work", "none")
        try openEditor("none")
        try fold(true, "none")
        if !editor.exists { try pickInstructions("none"); try openEditor("none") }
        seen(editor, of: "work")
        XCTAssertEqual(editor.value as? String, Self.given, "the editor has another text")
        XCTAssertFalse(saysAnything, "a line about unsaved changes, and nobody typed")
        say("NONE DONE")
    }

    // MARK: The description

    /// The card can't tell how it was left, so its words stay after Back too, and it says so. Saved, they're gone.
    func testADescriptionComesBackUntilItIsSaved() throws {
        try open("description")
        defer { app.terminate() }
        try openSettings(of: "work", "description")
        guard about.waitForExistence(timeout: 8), let before = about.value as? String else { throw nothing("description: no field") }
        XCTAssertFalse(saysAnything, "a line about unsaved changes, and there are none")
        about.tap()
        about.typeText(" by night")
        pause(1)
        guard let typed = about.value as? String, typed != before, typed.contains("by night") else { throw nothing("description: the field didn't take the words") }
        for closed in [true, false] {
            try fold(closed, "description")
            try pickInstructions("description")
            seen(about, of: "work")
            XCTAssertEqual(about.value as? String, typed, "\(closed ? "closed" : "open again"): the words are gone")
            XCTAssertTrue(says(Self.unsaved), "nothing says that they aren't saved")
        }
        any("bots.row.default").tap()
        pause(1.5)
        try openSettings(of: "work", "description")
        seen(about, of: "work")
        XCTAssertEqual(about.value as? String, typed, "left for another page, the words are gone")
        XCTAssertTrue(says(Self.unsaved), "nothing says that they aren't saved")
        still("description")
        // On the open Duo the button can lie below the edge, and then it isn't there to find.
        let save = app.buttons["Save description"].firstMatch, page = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        for _ in 1...4 where !(save.exists && save.isHittable) {
            page.withOffset(CGVector(dx: 630, dy: 540)).press(forDuration: 0.05, thenDragTo: page.withOffset(CGVector(dx: 630, dy: 340)))
            pause(1)
        }
        guard save.exists, save.isHittable else { throw nothing("description: Save description isn't reached") }
        save.tap()
        XCTAssertTrue(wait(10) { app.staticTexts["Saved description."].firstMatch.exists }, "it wasn't saved")
        XCTAssertFalse(saysAnything, "the line stays after the save")
        try fold(true, "description")
        try pickInstructions("description")
        seen(about, of: "work")
        XCTAssertEqual(about.value as? String, typed, "saved, and the description is another")
        XCTAssertFalse(saysAnything, "saved, and the line is there again")
        // As it was, for the tests after this one.
        try ask("/api/profiles/work/description", "PUT", ["description": before])
        say("DESCRIPTION DONE")
    }
}
