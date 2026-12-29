import XCTest

/// Duo stage 2: on a half-open iPhone Duo, no control of the chat's chrome stands on the fold. The fold is read off the
/// app's own readout of the window's reserved regions (`-vory-geometry-probe`, `geometry.regions`), so the test runs in
/// whatever pose Device Hub has the simulator in, and skips with no active fold. In a chat, with the keyboard down and
/// up, nothing open, the + panel open, the "/" list open and the "@" list open: the header's controls (Back, the title,
/// More), the dock's (+, the field, Send, the model chip) and every row of the open list keep clear of the fold's frame.
/// Every frame and its distance from the fold is printed (FOLD-POSE) and each state's screen kept (HERMES_E2E_SHOTS).
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class FoldPoseUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    /// Marks a state for the screenshots taken from outside (`simctl io --display=primary-1`: XCUITest's own screenshot
    /// is of the closed display, black while the Duo is open) and holds it long enough for one.
    private func shot(_ name: String) {
        print("FOLD-POSE state \(name) at \(String(format: "%.1f", Date().timeIntervalSince1970))")
        pause(2.5)
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        // The window's own picture and, on an open Duo, one of every screen, each with a line that says whether it is flat.
        DuoTestHelpers.capturePicture(self, name: "\(name)-window", app: app)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
        }
    }

    /// The active folds in the readout: "fold ON x.. y.. w.. h.. m…" lines.
    static func activeFolds(in readout: String) -> [CGRect] {
        readout.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("fold ON") else { return nil }
            var v: [String: Double] = [:]
            for part in line.split(separator: " ") {
                guard let k = part.first, "xywh".contains(k), let n = Double(part.dropFirst()) else { continue }
                v[String(k)] = n
            }
            guard let x = v["x"], let y = v["y"], let w = v["w"], let h = v["h"] else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }

    private var checked = 0
    /// Each element's frame against the fold: printed, and a failure when they overlap.
    /// `rows`: a list's rows, checked only where they can be hit; a capped list's rows past its scrolled edge report
    /// frames where they would be, and the composer's tap-catcher answers the hit test over the + panel. Those are
    /// printed, not judged, with one exception: beside a fold up the window (a book) every row is judged, since scrolling
    /// doesn't move it sideways. The chrome is always judged.
    private func check(_ what: String, _ elements: [XCUIElement], fold: CGRect, state: String, rows: Bool = false) {
        for e in elements where e.exists {
            let f = e.frame
            guard f.width > 0, f.height > 0 else { continue }
            let book = fold.height > fold.width
            if rows, !book, !e.isHittable { print("FOLD-POSE \(state) \(what) id '\(e.identifier)' frame \(f) not hittable: not judged"); continue }
            checked += 1
            let gap = fold.isNull ? 0 : fold.width > fold.height ? max(fold.minY - f.maxY, f.minY - fold.maxY) : max(fold.minX - f.maxX, f.minX - fold.maxX)
            print("FOLD-POSE \(state) \(what) id '\(e.identifier)' label '\(e.label)' frame \(f) gap \(Int(gap))")
            XCTAssertFalse(f.intersects(fold), "\(state): \(what) '\(e.identifier.isEmpty ? e.label : e.identifier)' \(f) stands on the fold \(fold)")
        }
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    /// Those that are on screen are judged: at rest the message bar is `composer.pill`, and `composer.text` once it is tapped.
    private func chrome() -> [XCUIElement] {
        ["BackButton", "chat.back", "chat.titlePill", "chat.more", "composer.attach", "composer.pill", "composer.text", "composer.send",
         "composer.modelChip", "mic", "composer.voiceMode"].map(element)
    }

    /// Whether the keyboard is on the screen. One that isn't can exist all the same, with a frame below the window: on the
    /// half-open Duo it passed for a keyboard that was up.
    private var keyboardOnScreen: Bool {
        let keyboard = app.keyboards.firstMatch
        return keyboard.exists && keyboard.frame.intersection(app.windows.firstMatch.frame).height > 100
    }

    private var keyboardPlace: String {
        let keyboard = app.keyboards.firstMatch
        return "\(keyboard.exists ? "frame \(keyboard.frame)" : "none"), window \(app.windows.firstMatch.frame)"
    }

    /// The field in focus with the keyboard up. A first tap can leave the keyboard below the window, and a second one brings it.
    private func keyboardUp() -> XCUIElement {
        let field = app.focusComposer(timeout: 10)
        for _ in 0..<4 where !keyboardOnScreen { pause(0.5) }
        if field.exists, !keyboardOnScreen {
            field.tap()
            for _ in 0..<8 where !keyboardOnScreen { pause(0.5) }
        }
        pause(1)
        return field
    }

    /// For a state with the keyboard up: without it nothing is judged, and the state fails as not tested, by its name.
    private func hasKeyboard(_ state: String) -> Bool {
        print("FOLD-POSE \(state) keyboard \(keyboardPlace)")
        guard !keyboardOnScreen else { return true }
        print("NOT TESTED \(state): the keyboard isn't on the screen: \(keyboardPlace)")
        XCTFail("NOT TESTED \(state): the keyboard isn't on the screen: \(keyboardPlace)")
        return false
    }

    func testNoControlOfTheChatStandsOnTheFold() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        continueAfterFailure = true
        let args = ["-companionPromptShown", "YES", "-launchTab", "chats", "-colorSchemePreference", "light", "-vory-geometry-probe"]
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            app = XCUIApplication()
            app.launchArguments = args
        }
        app.launch()
        // HERMES_E2E_ANY_POSE=1: no fold needed (a phone, an iPad, a flat Duo, or a build before the readout had its
        // identifier): every frame is printed for a before-and-after, and nothing can stand on a fold that isn't there.
        let anyPose = e["HERMES_E2E_ANY_POSE"] == "1"
        let readout = app.staticTexts["geometry.regions"].firstMatch
        let hasReadout = readout.waitForExistence(timeout: anyPose ? 8 : 20)
        if !anyPose { XCTAssertTrue(hasReadout, "no regions readout (a Debug build with -vory-geometry-probe)") }
        pause(1)
        if hasReadout { print("FOLD-POSE readout \(readout.label.replacingOccurrences(of: "\n", with: " | "))") }
        let window = app.staticTexts["geometry.window"].firstMatch
        if window.exists { print("FOLD-POSE window \(window.label)") }
        let fold: CGRect
        if let f = hasReadout ? Self.activeFolds(in: readout.label).first : nil { fold = f }
        else if anyPose { fold = .null }
        else { throw XCTSkip("no active fold: put the Duo in a half-open pose in Device Hub first") }
        let pose = fold.isNull ? (e["HERMES_E2E_POSE_NAME"] ?? "any") : fold.width > fold.height ? "laptop" : "book"
        print("FOLD-POSE \(pose) fold \(fold)")

        // A chat.
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND identifier != 'chat.titlePill'"))
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 40), "no Disk cleanup row")
        row.tap()
        XCTAssertTrue(element("composer.attach").waitForExistence(timeout: 20), "no composer")
        pause(1.5)
        shot("\(pose)-1-chat")
        check("chrome", chrome(), fold: fold, state: "\(pose) keyboard down")

        // The + panel, the keyboard down.
        element("composer.attach").tap(); pause(1.2)
        shot("\(pose)-2-plus")
        check("+ row", app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attach.'")).allElementsBoundByIndex, fold: fold, state: "\(pose) + panel, keyboard down", rows: true)
        check("chrome", chrome(), fold: fold, state: "\(pose) + panel, keyboard down")
        element("composer.attach").tap(); pause(1)

        // The keyboard up, nothing open.
        var field = keyboardUp()
        XCTAssertTrue(field.exists, "no message field after a tap on the message pill")
        guard field.exists else { return }
        if hasReadout { print("FOLD-POSE \(pose) keyboard up, readout \(readout.label.replacingOccurrences(of: "\n", with: " | "))") }
        shot("\(pose)-3-keyboard")
        if hasKeyboard("\(pose) keyboard up") {
            check("chrome", chrome(), fold: fold, state: "\(pose) keyboard up")
        }

        // The + panel with the keyboard up.
        element("composer.attach").tap(); pause(1.2)
        shot("\(pose)-4-plus-keyboard")
        if hasKeyboard("\(pose) + panel, keyboard up") {
            check("+ row", app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attach.'")).allElementsBoundByIndex, fold: fold, state: "\(pose) + panel, keyboard up", rows: true)
            check("chrome", chrome(), fold: fold, state: "\(pose) + panel, keyboard up")
        }
        element("composer.attach").tap(); pause(1)

        // The "/" list.
        field = app.focusComposer(timeout: 10)
        field.tap(); field.typeText("/"); pause(1.5)
        shot("\(pose)-5-slash")
        check("/ row", app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'composer.command.'")).allElementsBoundByIndex, fold: fold, state: "\(pose) / list", rows: true)
        check("chrome", chrome(), fold: fold, state: "\(pose) / list")
        field.typeText(XCUIKeyboardKey.delete.rawValue); pause(1)

        // The "@" list.
        field.typeText("@"); pause(1.5)
        shot("\(pose)-6-mention")
        // The bot's face may put words of its own before the name.
        check("@ row", app.buttons.matching(NSPredicate(format: "label BEGINSWITH '@' OR label CONTAINS ', @'")).allElementsBoundByIndex, fold: fold, state: "\(pose) @ list", rows: true)
        check("chrome", chrome(), fold: fold, state: "\(pose) @ list")
        field.typeText(XCUIKeyboardKey.delete.rawValue); pause(1)

        XCTAssertGreaterThan(checked, 10, "too few frames checked (\(checked)): the identifiers may have moved")
    }

    // MARK: A chat over both sides of the fold

    /// The reply bar's Dictate, by its symbol's name. Not by its label: the keyboard's own key has the same one.
    private var dictate: XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'mic'")).firstMatch }
    private var stopReply: XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Stop'")).firstMatch }

    /// Frames that may cross the fold in a chat over both sides, since a tap on either side of it works: printed with
    /// their distance, not judged. A gap below zero crosses the fold.
    private func read(_ what: String, _ elements: [XCUIElement], fold: CGRect, state: String) {
        var crossing = 0, seen = 0
        for e in elements where e.exists {
            let f = e.frame
            guard f.width > 0, f.height > 0 else { continue }
            seen += 1
            if f.intersects(fold) { crossing += 1 }
            print("FOLD-POSE \(state) \(what) id '\(e.identifier)' label '\(e.label)' frame \(f) gap \(Int(max(fold.minX - f.maxX, f.minX - fold.maxX))), read only")
        }
        if seen > 0 { print("FOLD-POSE \(state) \(what) in all: \(crossing) of \(seen) cross the fold") }
    }

    /// One state of a chat over both sides: its pictures, then its buttons against the fold. `needs` are the controls that
    /// show the state is there: with one missing, or the keyboard not as the state says, it is NOT TESTED by name.
    private func bothSides(_ state: String, picture: String, keyboard: Bool, needs: [(name: String, element: XCUIElement)], fold: CGRect) {
        shot(picture)
        var missing = needs.filter { !$0.element.exists || $0.element.frame.isEmpty }.map { $0.name }
        if keyboardOnScreen != keyboard { missing.append("\(keyboard ? "the keyboard" : "a bar without the keyboard") (keyboard \(keyboardPlace))") }
        guard missing.isEmpty else {
            print("NOT TESTED \(state): missing \(missing.joined(separator: ", "))")
            XCTFail("NOT TESTED \(state): missing \(missing.joined(separator: ", "))")
            return
        }
        print("FOLD-POSE \(state) keyboard \(keyboardPlace)")
        for need in needs { check(need.name, [need.element], fold: fold, state: state) }
        let ids = ["BackButton", "chat.back", "chat.titlePill", "chat.more", "composer.attach", "composer.send", "composer.modelChip", "composer.voiceMode"]
        check("chrome", ids.map(element) + [dictate, stopReply], fold: fold, state: state)
        read("field", [element("composer.pill"), element("composer.text")], fold: fold, state: state)
    }

    /// The keyboard put away by a drag down the thread, on the fold's left.
    private func keyboardDown() {
        let window = app.windows.firstMatch
        for end in [0.80, 0.88] where keyboardOnScreen {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: end)))
            for _ in 0..<6 where keyboardOnScreen { pause(0.5) }
        }
        // The drag hides the title pill, whose place is checked against the fold with the rest of the bar.
        XCTAssertTrue(DuoTestHelpers.showTitlePill(app, tag: "fold pose"), "no title pill to check against the fold")
        pause(1)
    }

    /// Where a Back stands on the screen, the system's or the app's own: each place once, as one button can be in the tree
    /// twice.
    private func backPlaces() -> [CGRect] {
        let window = app.windows.firstMatch.frame
        var places: [CGRect] = []
        for back in app.buttons.matching(NSPredicate(format: "identifier IN {'BackButton', 'chat.back', 'page.back'} OR label == 'Back'")).allElementsBoundByIndex where back.exists {
            let f = back.frame
            print("FOLD-POSE Back id '\(back.identifier)' label '\(back.label)' frame \(f)")
            guard !f.isEmpty, window.contains(CGPoint(x: f.midX, y: f.midY)), !places.contains(where: { $0.intersects(f) }) else { continue }
            places.append(f)
        }
        return places
    }

    /// A chat opened from a bot's page, with the Bots tab's list put away: half open like a book it lies over both sides of the fold.
    /// Its buttons (+, Dictate, Voice mode, Send, Stop, the model chip, the header's) and the + panel's rows keep clear of
    /// the fold, with the keyboard down and up, the lists open and a reply running. The message field and the rows of the
    /// "/" and "@" lists may cross it: their frames are printed.
    /// XCTest runs a class's tests by name: this one's sorts after the other's, since it sends a message.
    func testOverBothSidesNoButtonStandsOnTheFold() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        continueAfterFailure = true
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "bots",
                               "-colorSchemePreference", "light", "-vory-geometry-probe"]
        app.launch()
        let readout = app.staticTexts["geometry.regions"].firstMatch
        guard readout.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no regions readout") }
        pause(1)
        guard let fold = Self.activeFolds(in: readout.label).first, fold.height > fold.width else {
            throw XCTSkip("NOT TESTED: no active fold up the window: \(readout.label.replacingOccurrences(of: "\n", with: " | "))")
        }
        let name = "book bot chat"
        print("FOLD-POSE \(name) fold \(fold) window \(app.windows.firstMatch.frame)")

        // The bot's card, its page, a chat on it.
        let card = element("bots.row.default")
        guard card.waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: no card of the default bot") }
        card.tap()
        guard app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: the bot's page didn't open") }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard row.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: no Disk cleanup row on the bot's page") }
        row.tap()
        let plus = element("composer.attach")
        guard plus.waitForExistence(timeout: 20), dictate.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: the bot's chat didn't open") }
        let hide = app.buttons["Hide Sidebar"].firstMatch
        guard hide.waitForExistence(timeout: 5), hide.isHittable else { throw XCTSkip("NOT TESTED: no button puts the list away") }
        hide.tap()
        pause(1.5)
        guard plus.frame.midX < fold.midX, dictate.frame.midX > fold.midX else {
            throw XCTSkip("NOT TESTED: the chat isn't over both sides: + \(plus.frame), Dictate \(dictate.frame), fold \(fold)")
        }
        print("FOLD-POSE \(name) over both sides: + \(plus.frame), Dictate \(dictate.frame)")

        // One way back, not the system's and the app's own one under the other.
        let backs = backPlaces()
        XCTAssertEqual(backs.count, 1, "\(name): exactly one Back belongs in the strip, found \(backs)")

        // At rest, then the + panel.
        let camera = element("attach.camera")
        let panel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attach.'"))
        bothSides("\(name), keyboard down", picture: "botchat-1-rest", keyboard: false, needs: [("+", plus), ("Dictate", dictate)], fold: fold)
        plus.tap(); pause(1.2)
        bothSides("\(name) + panel, keyboard down", picture: "botchat-2-plus", keyboard: false, needs: [("Camera", camera), ("Dictate", dictate)], fold: fold)
        check("+ row", panel.allElementsBoundByIndex, fold: fold, state: "\(name) + panel, keyboard down", rows: true)
        plus.tap(); pause(1)

        // The keyboard up, then the + panel over it.
        var field = keyboardUp()
        guard field.exists else {
            print("NOT TESTED \(name), every state with the keyboard up, Send, Stop and the lists: no message field")
            return XCTFail("NOT TESTED \(name), every state with the keyboard up, Send, Stop and the lists: no message field")
        }
        bothSides("\(name), keyboard up", picture: "botchat-3-keyboard", keyboard: true, needs: [("+", plus), ("Dictate", dictate)], fold: fold)
        plus.tap(); pause(1.2)
        bothSides("\(name) + panel, keyboard up", picture: "botchat-4-plus-keyboard", keyboard: true, needs: [("Camera", camera), ("Dictate", dictate)], fold: fold)
        check("+ row", panel.allElementsBoundByIndex, fold: fold, state: "\(name) + panel, keyboard up", rows: true)
        plus.tap(); pause(1)

        // The two lists. Their rows are read, not judged.
        field = keyboardUp()
        field.typeText("/"); pause(1.5)
        let commands = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'composer.command.'"))
        bothSides("\(name) / list", picture: "botchat-5-slash", keyboard: true, needs: [("+", plus)], fold: fold)
        listRows("/ row", commands, fold: fold, state: "\(name) / list")
        field.typeText(XCUIKeyboardKey.delete.rawValue); pause(1)
        field.typeText("@"); pause(1.5)
        let bots = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '@' OR label CONTAINS ', @'"))
        bothSides("\(name) @ list", picture: "botchat-6-mention", keyboard: true, needs: [("+", plus)], fold: fold)
        listRows("@ row", bots, fold: fold, state: "\(name) @ list")
        field.typeText(XCUIKeyboardKey.delete.rawValue); pause(1)

        // Send, with words in the field: the mock answers "long 120" for about two minutes.
        field.typeText("long 120"); pause(1)
        let send = element("composer.send")
        bothSides("\(name), words typed", picture: "botchat-7-send", keyboard: true, needs: [("Send", send)], fold: fold)
        guard send.exists else {
            print("NOT TESTED \(name), a reply running: no Send")
            return XCTFail("NOT TESTED \(name), a reply running: no Send")
        }
        send.tap()
        // The first message can bring the question about notifications: Don't Allow, before anything else is touched.
        for _ in 0..<4 {
            pause(0.5)
            if !DuoTestHelpers.handleAlerts(app: app, tag: "after the send").isEmpty { break }
        }
        _ = stopReply.waitForExistence(timeout: 15)

        // Stop, with the keyboard down and up. A send may leave the keyboard either way.
        keyboardDown()
        bothSides("\(name) reply running, keyboard down", picture: "botchat-8-stop", keyboard: false,
                  needs: [("Stop", stopReply), ("the title pill", element("chat.titlePill"))], fold: fold)
        _ = keyboardUp()
        bothSides("\(name) reply running, keyboard up", picture: "botchat-9-stop-keyboard", keyboard: true, needs: [("Stop", stopReply)], fold: fold)
        if stopReply.exists { stopReply.tap() }
        print("FOLD-POSE \(name) the reply was stopped: \(stopReply.waitForNonExistence(timeout: 10) ? "yes" : "no")")

        XCTAssertGreaterThan(checked, 20, "too few frames checked (\(checked)): the identifiers may have moved")
    }

    /// An open list's rows, read and not judged; with none there, NOT TESTED by name.
    private func listRows(_ what: String, _ query: XCUIElementQuery, fold: CGRect, state: String) {
        let rows = query.allElementsBoundByIndex
        guard !rows.isEmpty else {
            print("NOT TESTED \(state): no \(what)")
            return XCTFail("NOT TESTED \(state): no \(what)")
        }
        read(what, rows, fold: fold, state: state)
    }
}
