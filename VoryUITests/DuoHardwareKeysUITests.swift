import XCTest

/// The Duo's reply bar and the keyboard going away (#845). A hardware key puts the on-screen keyboard away while the
/// field keeps its focus: no key may be lost then, and the card stays. Everywhere else the bar folds as it did: with the
/// keyboard on a tap or a swipe in the thread, after a send, as another field takes the focus, and never a card left
/// standing without its focus after the + panel or a sheet.
///
/// Demo mode, on a Duo closed or open upright: the runner sets the pose and keeps it. Every launch is a new one, so each
/// step starts with the on-screen keyboard and no hardware key before it. What the keyboard and the bar did is read from
/// the motion probe (`-vory-motion-probe`, `debug.kbexpand`), which numbers each hide and each fold.
///
/// Each step prints "DUOHIDE <step> <PASS|FAIL|NOT TESTED|READ> …". NOT TESTED is a step with nothing to judge: it ends
/// the test as a failure, never as a pass. READ is for a person to judge. "rename RENAME COVERED" is the sixth test's own.
@MainActor
final class DuoHardwareKeysUITests: XCTestCase {
    private var app: XCUIApplication!
    /// The Duo is closed; else it is open upright. Set by each launch.
    private var closed = false

    private static let typings = 10
    private static let words = "a quick check"
    /// Send's tries, and what each one after the first types.
    private static let tries = 3
    private static let more = " again"

    private struct Stop: Error, CustomStringConvertible { let description: String }

    /// The demo's question can come after test1's last look: then it is declined at the next test's first touch.
    override func setUp() async throws { DuoTestHelpers.declineNotificationsAtATouch(in: self) }

    // MARK: Words

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func bit(_ on: Bool) -> Int { on ? 1 : 0 }

    private func say(_ step: String, _ word: String, _ what: String) {
        print("DUOHIDE \(step) \(word) \(what)")
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "\(step) \(word)"
        a.lifetime = .keepAlways
        add(a)
    }
    private func pass(_ step: String, _ what: String) { say(step, "PASS", what) }
    private func fail(_ step: String, _ why: String) -> Stop { say(step, "FAIL", why); return Stop(description: "\(step) FAIL: \(why)") }
    private func nothing(_ step: String, _ why: String) -> Stop { say(step, "NOT TESTED", why); return Stop(description: "\(step) NOT TESTED: \(why)") }

    // MARK: The probe

    private struct Hide {
        var focused = false, first = false, resigning = false, refocusing = false, folds = false
        /// On the device's clock, which is the test's own uptime too.
        var at = 0.0
        /// The field kept its focus as the keyboard went: what a hardware key does.
        var kept: Bool { focused && first && !resigning && !refocusing }
    }
    private struct Fold { var by = "", at = 0.0, afterHideMs: Double? }
    /// `opened`: how often the bar opened into the card with the keyboard.
    private struct Readout { var raw = "", opened = 0, hides: [Hide] = [], folds: [Fold] = [] }

    /// `atOnce` where the next tap can't wait: `waitForExistence` takes a second even for what is there.
    private func readout(_ step: String, atOnce: Bool = false) throws -> Readout {
        let probe = byID("debug.kbexpand")
        guard (atOnce && probe.exists) || probe.waitForExistence(timeout: 5), let raw = probe.value as? String else { throw nothing(step, "no probe readout (debug.kbexpand)") }
        var found: [String: String] = [:]
        for part in raw.split(separator: "|") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            found[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        func facts(_ key: String) throws -> [String: String] {
            guard let line = found[key] else { throw nothing(step, "the readout counts \(key) and doesn't list it: \(raw)") }
            var out: [String: String] = [:]
            for fact in line.split(separator: ",") {
                guard let colon = fact.firstIndex(of: ":") else { continue }
                out[String(fact[..<colon])] = String(fact[fact.index(after: colon)...])
            }
            return out
        }
        var read = Readout(raw: raw, opened: Int(found["seq"] ?? "0") ?? 0)
        for n in 0..<(Int(found["hides"] ?? "0") ?? 0) {
            let f = try facts("hide\(n + 1)")
            read.hides.append(Hide(focused: f["focused"] == "1", first: f["first"] == "1", resigning: f["resigning"] == "1",
                                   refocusing: f["refocusing"] == "1", folds: f["folds"] == "1", at: f["at"].flatMap(Double.init) ?? 0))
        }
        for n in 0..<(Int(found["folds"] ?? "0") ?? 0) {
            let f = try facts("fold\(n + 1)")
            read.folds.append(Fold(by: f["by"] ?? "", at: f["at"].flatMap(Double.init) ?? 0, afterHideMs: f["afterHideMs"].flatMap(Double.init)))
        }
        return read
    }

    /// What the probe has that it didn't have at `before`.
    private func since(_ before: Readout, _ step: String, atOnce: Bool = false) throws -> Readout {
        let now = try readout(step, atOnce: atOnce)
        return Readout(raw: now.raw, opened: now.opened - before.opened, hides: Array(now.hides.dropFirst(before.hides.count)),
                       folds: Array(now.folds.dropFirst(before.folds.count)))
    }

    private func show(_ folds: [Fold]) -> String {
        folds.isEmpty ? "none" : folds.map { "\($0.by) \($0.afterHideMs.map { String(format: "%.0f ms", $0) } ?? "with no hide before it")" }.joined(separator: ", ")
    }

    /// How often the keyboard went away with the field still focused, and when. Between two of them it had come back.
    private func goings(_ new: Readout) -> String {
        let goes = new.hides.filter(\.kept).map { String(format: "%.2f", $0.at) }
        return "\(goes.count) time(s), at \(goes.joined(separator: " ")), and came back \(max(goes.count - 1, 0)) time(s) in between"
    }

    // MARK: The chat

    private var field: XCUIElement { app.textViews.matching(identifier: "composer.text").firstMatch }
    private var pill: XCUIElement { byID("composer.pill") }
    private var typed: String { (field.value as? String) ?? "" }
    private func hasFocus(_ element: XCUIElement) -> Bool { element.exists && ((element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) }
    private var focused: Bool { hasFocus(field) }
    /// The on-screen keyboard as the tree has it: whether it covers part of the window (one put away by a hardware key may
    /// stay in the tree), and the same in words with the time, on the probe's clock. Read at once: read one property at a
    /// time, a keyboard that goes in between fails the test.
    private var keyboard: (up: Bool, words: String) {
        let element = app.keyboards.firstMatch, at = String(format: "%.2f", ProcessInfo.processInfo.systemUptime)
        guard element.exists, let frame = (try? element.snapshot())?.frame else { return (false, "no keyboard in the tree at \(at)") }
        let up = frame.height > 100 && frame.minY < app.windows.firstMatch.frame.maxY - 100
        return (up, String(format: "a keyboard from %.0f to %.0f in the tree at ", frame.minY, frame.maxY) + at)
    }
    private var keyboardUp: Bool { keyboard.up }

    private func until(_ seconds: Double, _ met: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if met() { return true }; pause(0.05) }
        return met()
    }

    /// A new launch, the demo's chat, and its field with the on-screen keyboard up.
    private func openWithTheKeyboard(_ step: String) throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        continueAfterFailure = false
        app?.terminate()
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", env["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light",
            "-vory-geometry-probe",
            "-vory-motion-probe",
        ]
        app.launch()

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw nothing(step, "no demo chat row") }
        let window = app.windows.firstMatch.frame.size
        let geometry = byID("geometry.window")
        let says = geometry.exists ? (geometry.label.isEmpty ? (geometry.value as? String ?? "") : geometry.label) : ""
        closed = window.width < 550 && (says.contains("bar trailing") || says.contains("bar leading"))
        let upright = abs(window.width - 669) < 2 && abs(window.height - 951) < 2
        guard closed || upright else { throw nothing(step, "not a Duo closed or upright: \(Int(window.width))x\(Int(window.height)) '\(says)'") }
        print("DUOHIDE POSE \(closed ? "closed" : "open-upright") window \(Int(window.width))x\(Int(window.height))")

        row.tap()
        guard byID("chat.titlePill").waitForExistence(timeout: 20) else { throw nothing(step, "the demo chat didn't open") }
        pause(1)
        guard app.focusComposer(timeout: 20).exists else { throw nothing(step, "no field after a tap on the reply bar") }
        guard until(5, { keyboardUp && focused }) else {
            throw nothing(step, "the field didn't take focus with the on-screen keyboard: keyboard \(keyboardUp), focus \(focused)")
        }
        pause(0.8)
        let raw = try readout(step).raw
        print("DUOHIDE \(step) READ \(closed ? "closed" : "upright") \(Int(window.width))x\(Int(window.height)), \(raw)")
    }

    /// A point in the thread, between the header and the reply bar, that is on no button and no link.
    private func blankInTheThread(_ step: String) throws -> XCUICoordinate {
        let window = app.windows.firstMatch
        let header = byID("chat.header"), dock = byID("chat.dock")
        guard dock.exists else { throw nothing(step, "no reply bar to stay above") }
        let top = (header.exists ? header.frame.maxY : 120) + 24, bottom = dock.frame.minY - 20
        let x = window.frame.width * 0.35
        let taken = (app.buttons.allElementsBoundByIndex + app.links.allElementsBoundByIndex)
            .map(\.frame).filter { !$0.isEmpty && $0.maxY > top && $0.minY < bottom }
        guard let y = stride(from: bottom, through: top, by: -12).first(where: { y in
            !taken.contains { $0.insetBy(dx: -4, dy: -4).contains(CGPoint(x: x, y: y)) }
        }) else { throw nothing(step, "nowhere in the thread to tap that isn't a control") }
        return window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// The bar after `what` in the thread: the pill, folded once, by the keyboard going and not by the wait after it.
    private func judgeTheFold(_ step: String, after what: String, since before: Readout) throws {
        guard until(2, { !keyboardUp }) else { throw nothing(step, "\(what) left the keyboard up") }
        let folded = until(2, { pill.exists && !field.exists })
        pause(0.5)
        let new = try since(before, step)
        guard folded else { throw fail(step, "\(what) closed the keyboard and the card still stands; folds: \(show(new.folds)); \(new.raw)") }
        guard !new.hides.isEmpty else { throw nothing(step, "the keyboard went and the probe has no hide: \(new.raw)") }
        guard new.folds.count == 1, new.folds[0].by == "hide" else {
            throw fail(step, "\(what) has to fold the bar once, with the keyboard; folds: \(show(new.folds)); \(new.raw)")
        }
        pass(step, "\(what): folded with the keyboard, \(show(new.folds)); hides \(new.hides.count); \(new.raw)")
    }

    /// The bar at rest after `what`: the card with its focus, or the pill. Never the card without its focus.
    private func judgeTheRest(_ step: String, after what: String, since before: Readout) throws {
        let settled = until(3, { pill.exists != field.exists && (pill.exists || focused) })
        pause(1)
        let new = try since(before, step)
        let now = "card \(field.exists), pill \(pill.exists), focus \(focused), keyboard \(keyboardUp), hides \(new.hides.count), folds: \(show(new.folds))"
        guard settled, pill.exists != field.exists, pill.exists || focused else { throw fail(step, "after \(what): \(now); \(new.raw)") }
        pass(step, "after \(what): \(now); \(new.raw)")
    }

    /// Send, with its own typing on a new launch: the keys put the on-screen keyboard away and Send is tapped at once, so the
    /// focus ends with the keyboard already off the screen. Two things can fold the bar then, and the first one does: the
    /// hide that may still come as the field gives its focus up, or the wait after the focus ended. A keyboard that is back
    /// before the tap is sent away again by more hardware keys, three tries at most, and never by anything that ends the
    /// focus: Send has to. It does in the demo. A chat on a person's own gateway keeps its focus then.
    private func sendWithTheKeyboardAway() throws {
        let step = "send"
        try openWithTheKeyboard(step)
        let before = try readout(step), button = app.buttons.matching(identifier: "composer.send").firstMatch
        var words = "", looks: [String] = []
        for n in 1...Self.tries {
            let keys = n == 1 ? Self.words : Self.more
            field.typeText(keys)
            words += keys
            // Nothing pauses from here to the tap: the keyboard can be back a second after the last key. It is read last.
            var now: Readout, has: String, there: Bool, look: (up: Bool, words: String)
            let end = Date().addingTimeInterval(2)
            repeat {
                now = try since(before, step, atOnce: true)
                has = typed
                there = button.exists && button.isHittable && button.isEnabled
                look = keyboard
            } while (now.hides.isEmpty || look.up || has != words || !there) && Date() < end
            looks.append("try \(n): \(look.words)")
            guard has == words else { throw fail(step, "a key is lost: the field has '\(has)', not '\(words)'; \(looks.joined(separator: ", ")); \(now.raw)") }
            guard there else { throw nothing(step, "no Send to tap; \(looks.joined(separator: ", ")); \(now.raw)") }
            guard !now.hides.isEmpty, !look.up else { continue }
            let tapped = ProcessInfo.processInfo.systemUptime
            button.tap()
            return try judgeTheSend(step, looks, words, tapped, since: before)
        }
        let now = try since(before, step)
        throw nothing(step, "the on-screen keyboard was there before Send in all \(Self.tries) tries (\(looks.joined(separator: ", "))); it was sent away \(goings(now)); \(now.raw)")
    }

    /// The bar after Send: the message out, the focus over, and only then the bar folded to the pill, once, by the hide or by
    /// the wait, and no card again for 3 s, longer than the on-screen keyboard takes to come back. Anything else is a failure.
    private func judgeTheSend(_ step: String, _ looks: [String], _ words: String, _ tapped: Double, since before: Readout) throws {
        let folded = until(3, { pill.exists && !field.exists })
        // A card at any look counts, also one that folds again.
        let back = folded && until(3, { field.exists || !pill.exists })
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
        let sent = message.waitForExistence(timeout: 3), focus = focused
        let new = try since(before, step)
        let facts = String(format: "facts tap:%.4f", tapped) + ",sent:\(bit(sent)),folded:\(bit(folded)),back:\(bit(back)),opened:\(new.opened),focus:\(bit(focus))"
        let all = "\(facts); Send on try \(looks.count) of \(Self.tries) (\(looks.joined(separator: ", "))); the keyboard was sent away \(goings(new)); \(new.raw)"
        guard sent else { throw fail(step, "no message went out; folds: \(show(new.folds)); \(all)") }
        guard !new.folds.contains(where: { $0.at < tapped }) else { throw fail(step, "the bar folded before Send; folds: \(show(new.folds)); \(all)") }
        guard folded else { throw fail(step, "the card still stands after Send: focus \(focus), folds: \(show(new.folds)); \(all)") }
        guard new.folds.count == 1, let fold = new.folds.first else { throw fail(step, "the bar has to fold once after Send; folds: \(show(new.folds)); \(all)") }
        // The wait folds the bar only once the focus is over. A hide says for itself what the focus was.
        if fold.by != "fallback" {
            guard let hide = new.hides.last(where: { $0.folds && $0.at <= fold.at }), !hide.focused else {
                throw fail(step, "the bar folded with its focus still kept; folds: \(show(new.folds)); \(all)")
            }
        }
        guard !back, new.opened == 0, !focus else { throw fail(step, "the bar came back up after it had folded; folds: \(show(new.folds)); \(all)") }
        let way = fold.by == "fallback" ? "wait" : "hide"
        pass(step, "the message went out, the focus was over, and the bar folded once, by the \(way), and stayed folded, \(show(new.folds)); \(all)")
    }

    // MARK: Rename chat

    private var renameName: XCUIElement { app.textFields["rename.name"].firstMatch }

    private static func tree(_ s: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var all: [any XCUIElementSnapshot] = [s]
        for child in s.children { all += tree(child) }
        return all
    }
    private static func entries(_ s: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        tree(s).filter { $0.elementType == .button && !$0.label.isEmpty }
    }
    /// The smallest element with Rename chat and another entry in it.
    private static func menu(in s: any XCUIElementSnapshot) -> (any XCUIElementSnapshot)? {
        for child in s.children { if let found = menu(in: child) { return found } }
        let all = entries(s)
        return all.count > 1 && all.contains(where: { $0.label == "Rename chat" }) ? s : nil
    }
    /// The open menu, read at once: its own frame and every entry's.
    private func menu() -> (box: CGRect, entries: [(label: String, frame: CGRect)])? {
        guard let all = try? app.snapshot(), let found = Self.menu(in: all) else { return nil }
        return (box: found.frame, entries: Self.entries(found).map { (label: $0.label, frame: $0.frame) })
    }
    private var keyboardFrame: CGRect? {
        let element = app.keyboards.firstMatch
        return element.exists ? (try? element.snapshot())?.frame : nil
    }
    private func rect(_ f: CGRect) -> String { String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, f.minY, f.width, f.height) }

    /// Prints the window, the keyboard, the menu and its entries, each with its frame (x, y, width, height), and whether the
    /// keyboard and the entries can be tapped. Returns what it printed.
    private func sayTheMenu(_ step: String, _ when: String) -> String {
        var words = "window \(rect(app.windows.firstMatch.frame)); "
        if let frame = keyboardFrame {
            let element = app.keyboards.firstMatch
            words += "keyboard \(rect(frame)) hittable \(bit(element.exists && element.isHittable)); "
        } else {
            words += "no keyboard in the tree; "
        }
        if let now = menu() {
            var each: [String] = []
            for entry in now.entries {
                let element = app.buttons.matching(NSPredicate(format: "label == %@", entry.label)).firstMatch
                each.append("'\(entry.label)' \(rect(entry.frame)) hittable \(bit(element.exists && element.isHittable))")
            }
            words += "menu \(rect(now.box)): \(each.joined(separator: ", "))"
        } else {
            words += "no menu with Rename chat in the tree"
        }
        print("DUOHIDE \(step) READ menu \(when): \(words)")
        return words
    }

    /// Until the element is in the same place at two looks in a row.
    private func settle(_ element: XCUIElement, _ seconds: Double) {
        var last = CGRect.null
        _ = until(seconds, {
            guard element.exists, let now = (try? element.snapshot())?.frame else { return false }
            if now == last { return true }
            last = now
            pause(0.2)
            return false
        })
    }

    /// One flick in the open menu towards Rename chat, above the keyboard. False when the entry is inside the menu's own
    /// frame, so that there is nothing to scroll, or when there is no room for a flick. Never on a menu that doesn't scroll:
    /// a finger that is dragged over it and lifted presses the entry under it.
    private func scrollTheMenu() -> Bool {
        guard let now = menu(), let entry = now.entries.first(where: { $0.label == "Rename chat" }) else { return false }
        let below = entry.frame.midY > now.box.maxY, above = entry.frame.midY < now.box.minY
        guard below || above else { return false }
        let high = now.box.minY + 16, low = min(now.box.maxY, keyboardFrame?.minY ?? .infinity) - 16
        guard low - high > 40 else { return false }
        let window = app.windows.firstMatch, corner = window.coordinate(withNormalizedOffset: .zero)
        let x = now.box.midX - window.frame.minX, top = window.frame.minY
        let from = corner.withOffset(CGVector(dx: x, dy: (below ? low : high) - top))
        let to = corner.withOffset(CGVector(dx: x, dy: (below ? high : low) - top))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        return true
    }

    private enum Way { case opened, covered(String), missing(String) }

    /// Presses Rename chat in the menu that `from` has just opened, with the on-screen keyboard as it is, and prints what the
    /// menu looks like each time: once it has settled, 2 s later if the entry can't be tapped, and after a scroll. The last
    /// way is a touch at the middle of an entry that stands clear of the keyboard, whatever the tree says of it: what a
    /// finger there would do. `covered` is an entry none of that opens, `missing` a menu with nothing to judge.
    private func pressRename(_ step: String, in from: String) -> Way {
        let item = app.buttons["Rename chat"].firstMatch
        guard item.waitForExistence(timeout: 5) else { return .missing("no Rename chat in \(from): \(sayTheMenu(step, "in \(from), after 5 s"))") }
        settle(item, 5)
        var looks = sayTheMenu(step, "in \(from), settled"), how = "a tap", scrolled = false
        if !until(2, { item.exists && item.isHittable }) {
            looks = sayTheMenu(step, "in \(from), 2 s later")
            scrolled = scrollTheMenu()
            if scrolled {
                settle(item, 5)
                looks = sayTheMenu(step, "in \(from), after a scroll")
                how = "a tap after a scroll"
            }
        }
        if item.exists, item.isHittable {
            item.tap()
            guard renameName.waitForExistence(timeout: 5) else { return .missing("\(how) on Rename chat in \(from) opened no sheet; \(looks)") }
        } else {
            let window = app.windows.firstMatch, scroll = scrolled ? "after a scroll too" : "with nothing to scroll"
            guard item.exists, let frame = (try? item.snapshot())?.frame else { return .missing("Rename chat went from \(from), \(scroll); \(looks)") }
            // Only an entry all in the window and above the keyboard: a touch on the keyboard would type a letter.
            let keys = keyboardFrame, inside = window.frame.contains(frame), above = keys.map { frame.maxY <= $0.minY } ?? true
            let keysAt = keys.map { rect($0) } ?? "not in the tree"
            let place = "its frame is \(rect(frame)), the window \(rect(window.frame)), the keyboard \(keysAt)"
            guard inside, above else { return .covered("Rename chat in \(from) can't be tapped, \(scroll), and no touch was tried, as it isn't clear of the keyboard: \(place); \(looks)") }
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)).tap()
            guard renameName.waitForExistence(timeout: 5) else { return .covered("Rename chat in \(from) can't be tapped, \(scroll), and a touch at its middle didn't open it: \(place); \(looks)") }
            how = "a touch at its middle, \(scroll), though the tree says it can't be tapped: \(place)"
        }
        print("DUOHIDE \(step) READ opened from \(from) by \(how)")
        return .opened
    }

    // MARK: The tests

    /// Ten times: the on-screen keyboard is up, hardware keys type, the keyboard goes away, and every key is in the field.
    /// Then Send, which ends the focus with the keyboard already off the screen: the bar folds once and stays folded.
    /// A lost key or a typing with nothing to judge ends the test there; a bar that folded is kept, and fails it at its end.
    func test1HardwareKeysLoseNoLetterThenSendFolds() throws {
        // Send is the last touch here, so the demo's question is declined at the end.
        defer { DuoTestHelpers.declineNotificationsIfAsked("after Send"); app?.terminate() }
        var folded: [Stop] = []
        for n in 1...Self.typings {
            let step = "typing \(n)"
            try openWithTheKeyboard(step)
            let before = try readout(step)
            field.typeText(Self.words)
            pause(1)
            let new = try since(before, step)
            let kept = new.hides.filter(\.kept)
            // A lost key is a failure whatever the keyboard did.
            guard typed == Self.words else { throw fail(step, "a key is lost: the field has '\(typed)'; hides \(new.hides.count), folds: \(show(new.folds)); \(new.raw)") }
            guard !kept.isEmpty else { throw nothing(step, "the keyboard didn't go away with the field still focused: \(new.raw)") }
            guard !kept.contains(where: \.folds), new.folds.isEmpty else { folded.append(fail(step, "the bar folded while the field kept its focus; folds: \(show(new.folds)); \(new.raw)")); continue }
            guard field.exists, focused, !pill.exists else { folded.append(fail(step, "the card or its focus is gone: card \(field.exists), focus \(focused), pill \(pill.exists); \(new.raw)")); continue }
            pass(step, "every key is there; the keyboard went \(kept.count) time(s) with the field still focused, and the card stayed; \(new.raw)")
        }
        if let first = folded.first { throw first }
        try sendWithTheKeyboardAway()
    }

    /// The on-screen keyboard up and nothing typed, then a tap in the thread: the bar folds with the keyboard.
    func test2ATapInTheThreadFoldsWithTheKeyboard() throws {
        defer { app?.terminate() }
        let step = "tap"
        try openWithTheKeyboard(step)
        let before = try readout(step), blank = try blankInTheThread(step)
        blank.tap()
        try judgeTheFold(step, after: "a tap in the thread", since: before)
    }

    /// The same with a swipe down, which takes the keyboard along: the bar folds with it, not after a wait.
    func test3ASwipeDownFoldsWithTheKeyboard() throws {
        defer { app?.terminate() }
        let step = "swipe"
        try openWithTheKeyboard(step)
        let before = try readout(step), window = app.windows.firstMatch
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.28))
        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.80))
        from.press(forDuration: 0.05, thenDragTo: to)
        try judgeTheFold(step, after: "a swipe down", since: before)
    }

    /// The + panel over the focused field, opened and closed: the card keeps its focus, or it is the pill.
    func test4ThePlusPanelLeavesNoCardWithoutItsFocus() throws {
        defer { app?.terminate() }
        let step = "panel"
        try openWithTheKeyboard(step)
        let before = try readout(step)
        let plus = byID("composer.attach"), files = app.buttons["attach.files"].firstMatch
        guard plus.exists, plus.isHittable else { throw nothing(step, "no + to tap") }
        plus.tap()
        guard files.waitForExistence(timeout: 5) else { throw nothing(step, "the + panel didn't open") }
        try judgeTheRest("panel open", after: "the + panel opened", since: before)
        plus.tap()
        guard until(5, { !files.exists }) else { throw nothing(step, "the + panel didn't close") }
        try judgeTheRest(step, after: "the + panel closed", since: before)
    }

    /// The context sheet over the focused field and back: the card has its focus again, or it is the pill. Open upright, the
    /// ring may open a popover instead, and the step is named for what opened.
    func test5ASheetLeavesNoCardWithoutItsFocus() throws {
        defer { app?.terminate() }
        var step = "sheet"
        try openWithTheKeyboard(step)
        let before = try readout(step)
        let ring = byID("chat.context"), panel = byID("context.panel")
        guard ring.exists, ring.isHittable else { throw nothing(step, "no context ring to tap") }
        ring.tap()
        guard panel.waitForExistence(timeout: 10) else { throw nothing(step, "the context sheet didn't open") }
        pause(1)
        // A sheet on the upright Duo is 500 pt wide or more, the popover at most 384.
        if !closed, panel.frame.width <= 384 { step = "popover" }
        let over = try since(before, step)
        say(step, "READ", "with the \(step) up, \(Int(panel.frame.width)) pt wide: keyboard \(keyboardUp), hides \(over.hides.count), folds: \(show(over.folds))")
        let close = app.buttons["context.close"].firstMatch
        guard close.exists, close.isHittable else { throw nothing(step, "no Close on the context sheet") }
        close.tap()
        guard until(5, { !panel.exists }) else { throw nothing(step, "the context sheet didn't close") }
        try judgeTheRest(step, after: "the \(step)", since: before)
    }

    /// Renaming the chat with the reply bar focused: the sheet's own field takes the focus, so the bar's focus ends with no
    /// keyboard of its own left to go, and the wait after it folds the bar. A person's way there, on any gateway. Then
    /// Cancel, which renames nothing: the card has its focus again, or it is the pill.
    ///
    /// More is the way there. Where its Rename chat can't be pressed with the keyboard up, the test says "RENAME COVERED" with
    /// the frames, which is no failure of the bar's, and goes by the title's menu on a new launch: a long press, at the top
    /// of the chat. If that can't be pressed either, the test ends there and says so.
    func test6RenamingFoldsTheBarAsTheNameTakesItsFocus() throws {
        defer { app?.terminate() }
        let step = "rename", open = "rename open"
        try openWithTheKeyboard(step)
        var before = try readout(step)
        let more = byID("chat.more")
        guard more.exists, more.isHittable else { throw nothing(open, "no More to tap") }
        more.tap()
        switch pressRename(open, in: "More") {
        case .opened: break
        case .missing(let why): throw nothing(open, why)
        case .covered(let why):
            say(step, "RENAME COVERED", why)
            try openWithTheKeyboard(step)
            before = try readout(step)
            let title = byID("chat.titlePill")
            guard title.exists, title.isHittable else { print("DUOHIDE \(step) READ no other way: no title to press"); return }
            title.press(forDuration: 0.8)
            switch pressRename(open, in: "the title's menu") {
            case .opened: break
            case .missing(let why), .covered(let why): print("DUOHIDE \(step) READ no other way: \(why)"); return
            }
        }
        let name = renameName
        guard until(5, { hasFocus(name) }) else { throw nothing(open, "the name didn't take the focus") }
        pause(1)
        let over = try since(before, open)
        let all = "keyboard \(keyboardUp), hides \(over.hides.count), folds: \(show(over.folds)); \(over.raw)"
        guard over.folds.count == 1 else { throw fail(open, "the name took the focus and the bar has to fold once; \(all)") }
        guard over.folds[0].by == "fallback" else { throw nothing(open, "the bar folded with the keyboard, not by the wait after the focus; \(all)") }
        pass(open, "the name took the focus and the wait after it folded the bar; \(all)")
        let cancel = app.buttons["Cancel"].firstMatch
        guard cancel.exists, cancel.isHittable else { throw nothing(step, "no Cancel on the rename sheet") }
        cancel.tap()
        guard until(5, { !name.exists }) else { throw nothing(step, "the rename sheet didn't close") }
        try judgeTheRest(step, after: "the rename sheet", since: before)
    }
}
