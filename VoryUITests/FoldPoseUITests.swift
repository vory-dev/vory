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
}
