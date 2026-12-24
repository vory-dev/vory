import XCTest

/// The composer's chooser against the mock gateway: "/" lists its commands and skills (not the
/// terminal-only ones), typing narrows the list, a pick puts a skill in the field or runs a bare
/// command; "/model " lists the models (the chat's own marked) and a pick switches the chat. On a
/// hardware keyboard the arrows move the mark, Tab completes it and Return takes it; a recalled
/// command opens no list, so the arrows step through history past it. (Escape is not here: a
/// hardware Escape typed by the test never reaches the app in the simulator, nor does a hardware
/// Return; the arrows and Tab do.) Skipped unless
/// HERMES_E2E_URL / HERMES_E2E_TOKEN are set; HERMES_E2E_BUNDLE=com.vorantx.vory.demo drives the
/// demo copy (Tools/dev/make-demo-app-sim.sh), pointed at the gateway by launch argument, and
/// HERMES_E2E_SHOTS names a folder for the screenshots.
@MainActor
final class SlashMenuUITests: XCTestCase {
    private var app: XCUIApplication!

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"].flatMap { $0.isEmpty ? nil : $0 }
        let d = folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hermes-chat-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
        print("CHAT-SHOT \(d.appendingPathComponent("\(name).png").path)")
    }

    private func launch(url: String, token: String) {
        if let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES"]
        } else {
            app = XCUIApplication()
        }
        app.launch()
    }

    // MARK: The chooser's rows

    /// The list hangs above the message bar, outside the bar's own rectangle, and the accessibility hit test can answer with
    /// the thread behind it: a row that shows and takes a finger then reads as not hittable. So a row counts when it is
    /// hittable, or when it is the only one with its id and stands whole on screen: in the window, in its list and above the
    /// keyboard. Two copies of which none is hittable count for nothing: one can be another tab's page.
    private func matches(_ id: String) -> [XCUIElement] {
        app.buttons.matching(identifier: id).allElementsBoundByIndex.filter { $0.exists }
    }

    private var keyboardTop: CGFloat {
        let keyboard = app.keyboards.firstMatch
        return keyboard.exists ? keyboard.frame.minY : .infinity
    }

    /// The scroll view that holds the row; nil when there is none.
    private func listFrame(_ id: String) -> CGRect? {
        let list = app.scrollViews.containing(.button, identifier: id).firstMatch
        return list.exists ? list.frame : nil
    }

    private func standsOnScreen(_ frame: CGRect, in list: CGRect?, above keyboardTop: CGFloat) -> Bool {
        guard let list, !frame.isEmpty else { return false }
        return app.windows.firstMatch.frame.contains(frame) && list.insetBy(dx: -1, dy: -1).contains(frame) && frame.maxY <= keyboardTop
    }

    /// The chooser's row for a command or skill, or for a model; the one on screen (every tab
    /// page is mounted, so the first match can be another copy).
    private func row(_ id: String) -> XCUIElement? {
        // Not a row whose frame is under the keyboard: the simulator's keyboard comes and goes
        // while the runner types, and a row's reported frame can lag a keyboard move; a tap
        // there landed on the keyboard.
        let top = keyboardTop, all = matches(id)
        if let r = all.first(where: { $0.isHittable && $0.frame.midY < top }) { say(id, r, hittable: true); return r }
        guard all.count == 1, !all[0].isHittable, standsOnScreen(all[0].frame, in: listFrame(id), above: top) else { return nil }
        say(id, all[0], hittable: false)
        return all[0]
    }

    private var said = false
    private var test: String { String(name.split(separator: " ").last ?? "").replacingOccurrences(of: "]", with: "") }

    /// Once a test: whether the accessibility hit test finds its first row. VoiceOver's touch goes by the same.
    private func say(_ id: String, _ r: XCUIElement, hittable: Bool) {
        guard !said else { return }
        said = true
        print("SLASHROW \(test) first row \(id) hittable \(hittable ? "yes" : "NO") frame \(r.frame)")
    }

    /// What there was when a row wasn't found in time.
    private func facts(_ id: String) {
        let all = matches(id), top = keyboardTop
        print("SLASHROW \(test) not found \(id): \(all.count) match(es), keyboard top \(top), window \(app.windows.firstMatch.frame), "
              + "list \(listFrame(id).map { "\($0)" } ?? "none")")
        for (i, r) in all.enumerated() {
            print("SLASHROW \(test) not found \(id) copy \(i + 1): frame \(r.frame) hittable \(r.isHittable) selected \(r.isSelected)")
        }
    }

    /// A tap on a row: its own where the hit test finds it, else in the middle of its frame as a point of the window.
    private func tap(_ r: XCUIElement) {
        if r.isHittable { r.tap(); return }
        let f = r.frame
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
    }

    /// Slow swipes up in the list that holds `r`: one where the hit test finds the row, as before, else until `id` is listed.
    private func scroll(from r: XCUIElement, to id: String) {
        if r.isHittable { r.swipeUp(velocity: .slow); return }
        guard let list = listFrame(r.identifier) else { return }
        let window = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<8 where row(id) == nil {
            window.withOffset(CGVector(dx: list.midX, dy: list.maxY - 12))
                .press(forDuration: 0.05, thenDragTo: window.withOffset(CGVector(dx: list.midX, dy: list.minY + 12)), withVelocity: .slow, thenHoldForDuration: 0)
        }
    }

    private func waitForRow(_ id: String, timeout: TimeInterval = 15) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if row(id) != nil {
                // The simulator's keyboard comes back a moment after the runner types; a row
                // found before that is tapped where it was. Look again once it has settled.
                RunLoop.current.run(until: Date().addingTimeInterval(0.7))
                if let r = row(id) { return r }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        facts(id)
        shot("missing-\(id)")
        return nil
    }

    /// None left: a row that still stands in the window counts, hittable or not.
    private func waitForNoRows(_ prefix: String, timeout: TimeInterval = 5) -> Bool {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let window = app.windows.firstMatch.frame
        // A row can go between two looks: its snapshot then says so, with no failure.
        func stands(_ r: XCUIElement) -> Bool {
            guard let f = (try? r.snapshot())?.frame, !f.isEmpty else { return false }
            return window.contains(f)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !rows.allElementsBoundByIndex.contains(where: { $0.exists && ($0.isHittable || stands($0)) }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        shot("still-open-\(prefix)")
        return false
    }

    /// The model rows on screen, top to bottom, each counted as `row` counts one.
    private func modelRows() -> [XCUIElement] {
        let all = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'composer.model.'")).allElementsBoundByIndex.filter { $0.exists }
        guard let first = all.first else { return [] }
        let ids = all.map { $0.identifier }, list = listFrame(first.identifier), top = keyboardTop
        return zip(all, ids).filter { r, id in r.isHittable || (ids.filter { $0 == id }.count == 1 && standsOnScreen(r.frame, in: list, above: top)) }
            .map { $0.0 }.sorted { $0.frame.minY < $1.frame.minY }
    }

    private func text(_ fragment: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", fragment)).firstMatch
    }

    /// Empties the field. Once hardware keys have been sent a quick run of deletes can drop some,
    /// so it goes round until the field is empty.
    private func clear(_ composer: XCUIElement) {
        for _ in 0..<6 {
            let n = (composer.value as? String)?.count ?? 0
            if n == 0 { return }
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n))
        }
        XCTAssertEqual((composer.value as? String) ?? "", "", "the field did not empty")
    }

    /// Waits for `id`'s row to be the marked one (Return and Tab take it).
    private func waitForMark(_ id: String, timeout: TimeInterval = 4) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if row(id)?.isSelected == true { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        facts(id)
        return false
    }

    private func openNewChat() -> XCUIElement {
        let newChat = app.buttons["chats.new"].firstMatch
        XCTAssertTrue(newChat.waitForExistence(timeout: 40))
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: newChat)], timeout: 60)
        newChat.tap()
        // At rest the bar is a pill: a tap on it brings the field.
        let composer = app.focusComposer(timeout: 30)
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "no message bar")
        // The window's size, which on an iPhone Duo says which way it's held.
        let window = app.windows.firstMatch.frame
        print("SLASHMENU POSE window \(Int(window.width.rounded()))x\(Int(window.height.rounded()))")
        // The command list comes from the gateway when the chat opens.
        sleep(2)
        composer.tap()
        return composer
    }

    /// VoiceOver's touch goes by the same hit test as `isHittable`: each row that shows is found, not the thread behind it
    /// (#982). The + panel stands in the same place above the bar.
    func testEachRowIsFoundWhereItShows() throws {
        guard let (url, token) = env else { throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token)
        let composer = openNewChat()

        composer.typeText("/")
        _ = try XCTUnwrap(waitForRow("composer.command.agents"), "the command list did not open")
        sleep(1)
        let list = try XCTUnwrap(listFrame("composer.command.agents"), "no list around the rows")
        try found("list", "composer.command.", in: list)

        clear(composer)
        XCTAssertTrue(waitForNoRows("composer.command."), "the list stayed open over an empty field")
        app.buttons["composer.attach"].firstMatch.tap()
        XCTAssertTrue(app.buttons["attach.files"].firstMatch.waitForExistence(timeout: 5), "the + panel did not open")
        sleep(1)
        try found("panel", "attach.", in: app.windows.firstMatch.frame)
    }

    /// Every button of `prefix` that shows whole in `place` is found by the hit test. The audit's issues there are printed.
    private func found(_ what: String, _ prefix: String, in place: CGRect) throws {
        let all = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
        let shown = all.filter { $0.exists && !$0.frame.isEmpty && place.insetBy(dx: -1, dy: -1).contains($0.frame) }
        let missed = shown.filter { !$0.isHittable }.map { $0.identifier }
        print("SLASHHIT \(what) shown \(shown.count) missed \(missed.count) \(missed)")
        XCTAssertGreaterThanOrEqual(shown.count, 3, "too few rows to judge: \(what)")
        XCTAssertTrue(missed.isEmpty, "not found where they show: \(what) \(missed)")
        shot("slash-found-\(what)")
        try app.performAccessibilityAudit { issue in
            if let e = issue.element, e.identifier.hasPrefix(prefix) { print("SLASHHIT \(what) AUDIT \(e.identifier) \(issue.compactDescription)") }
            return true
        }
        print("SLASHHIT \(what) AUDIT done")
    }

    func testSlashListsCommandsAndSkillsAndModelListsModels() throws {
        guard let (url, token) = env else { throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        continueAfterFailure = false
        launch(url: url, token: token)
        let composer = openNewChat()

        // "/": the commands and the skills, each with its line.
        composer.typeText("/")
        let first = try XCTUnwrap(waitForRow("composer.command.agents"), "the command list did not open")
        sleep(1)
        shot("slash-1-list")
        // The commands come first, A to Z; the skills follow, further down the list.
        scroll(from: first, to: "composer.command.code-review")
        XCTAssertNotNil(waitForRow("composer.command.code-review", timeout: 5), "a skill is missing from the list")
        XCTAssertTrue(text("Review a diff").exists, "a row has no description")
        // Terminal-only commands are not offered.
        XCTAssertNil(row("composer.command.cron"))
        sleep(1)
        shot("slash-1b-list-skills")

        // Typing narrows it: "rev" is the skill's second word.
        composer.typeText("rev")
        let skill = try XCTUnwrap(waitForRow("composer.command.code-review"), "the skill is not found by a word of its name")
        XCTAssertTrue(waitForNoRows("composer.command.status"), "the list did not narrow")
        sleep(1)
        shot("slash-2-filtered")

        // A skill goes in the field, ready for its task.
        tap(skill)
        XCTAssertEqual(composer.value as? String, "/code-review ")
        XCTAssertTrue(waitForNoRows("composer.command."), "the list stayed open after the pick")
        shot("slash-3-skill-picked")
        clear(composer)

        // A command that takes nothing runs when picked.
        composer.typeText("/stat")
        tap(try XCTUnwrap(waitForRow("composer.command.status"), "the command is not listed"))
        XCTAssertTrue(text("/status ran on the gateway").waitForExistence(timeout: 20), "the command did not run")
        XCTAssertEqual((composer.value as? String) ?? "", "", "the field kept the command")
        shot("slash-4-command-ran")

        // "/model ": the gateway's models; typing narrows them; a pick switches the chat.
        composer.typeText("/model ")
        let deadline = Date().addingTimeInterval(20)
        while modelRows().isEmpty, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertGreaterThan(modelRows().count, 1, "the model list did not open")
        sleep(1)
        shot("slash-5-models")
        composer.typeText("mini")
        sleep(1)
        let minis = modelRows()
        XCTAssertFalse(minis.isEmpty, "no model matches \"mini\"")
        XCTAssertTrue(minis.allSatisfy { $0.identifier.lowercased().contains("mini") }, "the model list did not narrow")
        shot("slash-6-models-filtered")
        let picked = String(minis[0].identifier.dropFirst("composer.model.".count))
        tap(minis[0])
        XCTAssertTrue(text("Model set to \(picked)").waitForExistence(timeout: 20), "the model did not switch")
        XCTAssertTrue(waitForNoRows("composer.model."), "the model list stayed open")
        sleep(1)
        shot("slash-7-model-set")
    }

    func testTheKeyboardMovesAndTakesTheMark() throws {
        guard let (url, token) = env else { throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        continueAfterFailure = false
        launch(url: url, token: token)
        let composer = openNewChat()

        // "/co": the command first, then the skill; Down marks the skill and Tab takes it.
        composer.typeText("/co")
        XCTAssertNotNil(waitForRow("composer.command.compress"))
        XCTAssertTrue(waitForMark("composer.command.compress"), "the first row is not marked")
        composer.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertTrue(waitForMark("composer.command.code-review"), "Down did not move the mark")
        shot("slash-keys-1-marked")
        composer.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/code-review ", "Tab did not take the marked row")
        clear(composer)

        // A later "/word" is a command's argument: Tab puts the marked row in place of the word.
        composer.typeText("/code-review then /sta")
        XCTAssertTrue(waitForMark("composer.command.status"), "the list for a later word did not open")
        composer.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/code-review then /status ", "the later word was not completed in place")
        shot("slash-keys-2-later-word")
        clear(composer)

        // "/model ": the mark starts on the chat's own model; Down, Return: the model after it.
        composer.typeText("/model ")
        let deadline = Date().addingTimeInterval(20)
        while modelRows().count < 2, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertGreaterThan(modelRows().count, 1)
        sleep(1)
        let rows = modelRows()
        let start = try XCTUnwrap(rows.firstIndex { $0.isSelected }, "no model row is marked")
        XCTAssertEqual(rows[start].value as? String, "Current model", "the mark did not start on the chat's model")
        composer.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        sleep(1)
        let after = modelRows()
        let marked = try XCTUnwrap(after.first { $0.isSelected }, "no model row is marked")
        XCTAssertEqual(marked.identifier, after[(start + 1) % after.count].identifier, "Down did not mark the next model")
        let picked = String(marked.identifier.dropFirst("composer.model.".count))
        shot("slash-keys-3-model-marked")
        // The keyboard's Return (a typed hardware Return, like Escape, never reaches the app in
        // the simulator; both Returns call the same pick).
        composer.typeText("\n")
        XCTAssertTrue(text("Model set to \(picked)").waitForExistence(timeout: 20), "Return did not take the marked model")
        XCTAssertEqual((composer.value as? String) ?? "", "", "the field kept the command")
        shot("slash-keys-4-model-set")
    }

    /// Tab completes and never runs; "/model" Return Return keeps the chat's model; a typed model
    /// name goes out as typed; Up and Down step through history past a command.
    func testTabCompletesReturnKeepsTheModelAndHistoryStepsPastCommands() throws {
        guard let (url, token) = env else { throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        continueAfterFailure = false
        launch(url: url, token: token)
        let composer = openNewChat()

        // Tab on a command that takes nothing puts it in the field; it does not run it.
        composer.typeText("/stat")
        XCTAssertTrue(waitForMark("composer.command.status"), "the command list did not open")
        composer.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/status ", "Tab did not complete the command")
        sleep(2)
        XCTAssertFalse(text("/status ran on the gateway").exists, "Tab ran the command")
        shot("slash-tab-1-completed")
        clear(composer)

        // "/model", Return: the model list opens with the chat's own model marked; Return again
        // keeps it (no switch).
        composer.typeText("/model")
        XCTAssertTrue(waitForMark("composer.command.model"), "the command list did not open")
        composer.typeText("\n")
        let deadline = Date().addingTimeInterval(20)
        while modelRows().count < 2, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertEqual(composer.value as? String, "/model ", "Return did not open the model list")
        sleep(1)
        let current = try XCTUnwrap(modelRows().first { $0.isSelected }, "no model row is marked")
        XCTAssertEqual(current.value as? String, "Current model", "the mark is not on the chat's model")
        shot("slash-return-1-current-marked")
        composer.typeText("\n")
        XCTAssertTrue(waitForNoRows("composer.model."), "the model list stayed open")
        XCTAssertEqual((composer.value as? String) ?? "", "", "the field kept the command")
        sleep(2)
        XCTAssertFalse(text("Model set to").exists, "Return Return switched the model")
        shot("slash-return-2-kept")

        // A typed name is not swapped for the closest listed model: nothing is marked, and Return
        // sends it as typed for the gateway to resolve.
        composer.typeText("/model mini")
        let listed = Date().addingTimeInterval(10)
        func narrowed() -> Bool { let r = modelRows(); return !r.isEmpty && r.allSatisfy { $0.identifier.contains("mini") } }
        while !narrowed(), Date() < listed { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        sleep(1)
        XCTAssertTrue(narrowed(), "the model list did not narrow to \"mini\"")
        XCTAssertNil(modelRows().first { $0.isSelected }, "a typed name marked a row")
        shot("slash-return-3-typed")
        composer.typeText("\n")
        XCTAssertTrue(text("Model set to mini").waitForExistence(timeout: 20), "the typed name did not go out as typed")
        XCTAssertEqual((composer.value as? String) ?? "", "", "the field kept the command")

        // Another command, sent with the button, then back through history with the arrows: a
        // recalled command opens no list, so Up gets past it.
        composer.typeText("/usage")
        XCTAssertNotNil(waitForRow("composer.command.usage"))
        app.buttons["composer.send"].firstMatch.tap()
        XCTAssertTrue(text("Session Token Usage").waitForExistence(timeout: 20), "the command did not run")
        composer.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/usage", "Up did not recall the last entry")
        XCTAssertTrue(waitForNoRows("composer.command.", timeout: 2), "a recalled command opened the list")
        composer.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/model mini", "Up did not step past the recalled command")
        XCTAssertTrue(waitForNoRows("composer.model.", timeout: 2), "a recalled command opened the model list")
        shot("slash-history-1-recalled")
        composer.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/usage", "Down did not step forward")
        composer.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [])
        XCTAssertEqual((composer.value as? String) ?? "", "", "Down past the newest entry did not empty the field")
        // Edited after recall, the list opens again.
        composer.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [])
        XCTAssertEqual(composer.value as? String, "/usage")
        composer.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertNotNil(waitForRow("composer.command.usage", timeout: 5), "an edited entry did not open the list")
        shot("slash-history-2-edited")
    }
}
