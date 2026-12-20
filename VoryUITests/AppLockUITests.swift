import CoreGraphics
import UIKit
import XCTest

/// The app's lock on an iPhone and an iPad: while it's up, the pages are out of reach. Each step has a control in the
/// same run that shows the reading can see what must not be there.
/// - VoiceOver stops on nothing but the lock, over the chat list and over an open chat.
/// - The keyboard goes as the lock comes, and no key does anything: neither a letter nor Command-N.
///   In a simulator that gets no hardware letter into any field, the PASS line says that this one was not judged.
/// - A sheet, an alert and the system's photo picker lie under it, and are there as they were once it's open.
/// - Back within five seconds the app is open without a question, the cursor where it was, in a sheet too.
/// - Neither the app switcher's picture nor the locked screen has words in it, a sheet's neither: read as the share of
///   neighboring points that differ in brightness, with the lock off and on. The pictures are kept nowhere.
/// - On an iPad the app has to fill the screen: each step says its window and the screen, and ends NOT TESTED where the app
///   stands in a window of its own.
///
/// `-vory-lock-test` stands in for Face ID, which a test can't answer: the question that comes by itself gets a no, the
/// button's a yes, and `debug.lock` says how many were put. `-appLockEnabled YES` turns the lock on for the launch only.
///
/// Every line starts with "APPLOCK <step> <PASS|FAIL|NOT TESTED|READ>". NOT TESTED is a step with nothing to judge and
/// fails the test. READ is for a person to judge.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set: the repo's mock gateway. HERMES_E2E_BUNDLE names the copy of
/// the app to drive.
@MainActor
final class AppLockUITests: XCTestCase {
    private var app: XCUIApplication!
    private let words = "a quick check"

    private struct Stop: Error, CustomStringConvertible { let description: String }

    // MARK: Words

    private func say(_ step: String, _ word: String, _ what: String) { print("APPLOCK \(step) \(word) \(what)") }
    private func fail(_ step: String, _ why: String) -> Stop { say(step, "FAIL", why); return Stop(description: "\(step) FAIL: \(why)") }
    private func nothing(_ step: String, _ why: String) -> Stop { say(step, "NOT TESTED", why); return Stop(description: "\(step) NOT TESTED: \(why)") }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.2)
        }
        return condition()
    }

    // MARK: The app

    private var bundle: String { ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo" }

    /// Launches the app with only the debug overlays the test uses. `-vory-path-probe` is kept off unless `pathProbe` is
    /// true, because its multi-line readout sits in the root overlay outside the lock's hidden pages.
    private func launch(locking: Bool, pathProbe: Bool = false, axOracle: Bool = false, extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        guard [.phone, .pad].contains(UIDevice.current.userInterfaceIdiom) else { throw XCTSkip("an iPhone's or an iPad's test") }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        var args = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                    "-restore.openChat", "none", "-colorSchemePreference", "light",
                    "-appLockEnabled", locking ? "YES" : "NO", "-vory-lock-test"]
        if pathProbe { args.append("-vory-path-probe") }
        if axOracle { args.append("-vory-ax-oracle") }
        args.append(contentsOf: extra)
        app.launchArguments = args
        app.launch()
    }

    private struct Lock { var asked = 0, locked = false, covered = false }

    /// The lock as the app says it: "asked 1 locked yes covered yes".
    private func lock() -> Lock? {
        let readout = byID("debug.lock")
        guard readout.exists else { return nil }
        let parts = readout.label.split(separator: " ").map(String.init)
        guard parts.count == 6, let asked = Int(parts[1]) else { return nil }
        return Lock(asked: asked, locked: parts[3] == "yes", covered: parts[5] == "yes")
    }

    /// Waits for the lock to be up with its own question answered by no, and back at rest.
    private func waitForLock(_ step: String, asked: Int) throws {
        guard waitUntil(15, { self.lock()?.locked == true && self.lock()?.asked == asked }) else {
            throw nothing(step, "the lock didn't come up with question \(asked): \(lock().map { "\($0)" } ?? "no readout (debug.lock)")")
        }
        pause(1)
    }

    private var unlockButton: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unlock with'")).firstMatch }

    /// Once it's open a sheet or an alert keeps the pages' readout out of reach. Then the lock's button being gone says it.
    private func unlock(_ step: String) throws {
        let button = unlockButton
        guard button.waitForExistence(timeout: 5) else { throw nothing(step, "no button on the lock") }
        button.tap()
        guard waitUntil(5, { self.lock().map { !$0.locked } ?? !button.exists }) else { throw nothing(step, "the lock's button didn't open it") }
        pause(1)
    }

    /// To the Home Screen for `seconds`, and back. Returns the longest the app can have been away.
    @discardableResult private func leave(for seconds: Double) -> Double {
        let left = Date()
        XCUIDevice.shared.press(.home)
        let first = min(2, seconds)
        pause(first)
        say("trip", "READ", "after Home: app state \(app.state.rawValue)")
        // The closed iPhone Duo's simulator keeps the app in front at Home. Settings in front of it is the same trip.
        if seconds >= 2, app.state == .runningForeground {
            XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
            say("trip", "READ", "after Settings: app state \(app.state.rawValue)")
        }
        if seconds > first { pause(seconds - first) }
        app.activate()
        let away = Date().timeIntervalSince(left)
        _ = app.wait(for: .runningForeground, timeout: 10)
        return away
    }

    /// To the Home Screen, and back as soon as the app has left the front. Returns its state as it left, and the longest it
    /// can have been away, from the press on. Still in front three seconds after the press, it never left: nothing to judge.
    private func leaveAndReturn(_ step: String) throws -> (state: Int, away: Double) {
        let left = Date()
        XCUIDevice.shared.press(.home)
        var state = app.state
        _ = waitUntil(3) { state = self.app.state; return state != .runningForeground }
        guard state == .runningBackground || state == .runningBackgroundSuspended else {
            throw nothing(step, "the app hadn't left three seconds after Home (app state \(state.rawValue)), so nothing came back")
        }
        app.activate()
        let away = Date().timeIntervalSince(left)
        _ = app.wait(for: .runningForeground, timeout: 10)
        return (Int(state.rawValue), away)
    }

    private var row: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND identifier != 'chat.titlePill'")).firstMatch
    }
    private var field: XCUIElement { app.textViews.matching(identifier: "composer.text").firstMatch }
    private var typed: String { field.exists ? (field.value as? String) ?? "" : "" }
    private var path: String {
        let readout = byID("debug.chatpath")
        return readout.exists ? readout.label : ""
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        element.exists && ((element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false)
    }

    /// Whether the on-screen keyboard covers a part of the window.
    private var keyboardUp: Bool {
        let element = app.keyboards.firstMatch
        guard element.exists, let frame = (try? element.snapshot())?.frame else { return false }
        return frame.height > 100 && frame.minY < app.windows.firstMatch.frame.maxY - 100
    }

    /// Clears any draft already in the focused reply field so typing starts from empty.
    private func clearField(_ box: XCUIElement) {
        let existing = (box.value as? String) ?? ""
        guard !existing.isEmpty else { return }
        app.typeKey("a", modifierFlags: .command)
        pause(0.2)
        app.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        pause(0.3)
        let left = (box.value as? String) ?? ""
        if !left.isEmpty {
            app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)
            pause(0.1)
            box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: left.count + 4))
            pause(0.3)
        }
    }

    private func openChat(_ step: String) throws {
        guard row.waitForExistence(timeout: 40) else { throw nothing(step, "no chat row") }
        pause(1)
        row.tap()
        guard byID("chat.dock").waitForExistence(timeout: 20) else { throw nothing(step, "the chat didn't open") }
        pause(1)
    }

    /// The chat open with `words` typed once into its focused reply field. Works with or without the on-screen keyboard.
    private func openChatWithTheCursor(_ step: String) throws {
        try openChat(step)
        let box = app.focusComposer(timeout: 10)
        guard box.exists else { throw nothing(step, "no reply field") }
        if !waitUntil(2, { self.hasFocus(box) }) {
            box.tap()
            guard waitUntil(5, { self.hasFocus(box) }) else { throw nothing(step, "the reply field didn't take focus") }
        }
        clearField(box)
        guard typed.isEmpty else { throw nothing(step, "the reply field still holds '\(typed)' before typing") }
        box.typeText(words)
        guard waitUntil(5, { self.typed == self.words && self.hasFocus(box) }) else {
            throw nothing(step, "the reply field holds '\(typed)' (focused \(hasFocus(box) ? "yes" : "no"))")
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// For a run on the iPhone Duo: which pose it was in. On an iPad also the screen, which the app has to fill.
    private func sayWindow(_ step: String) throws {
        let window = app.windows.firstMatch.frame
        guard isPad else { return say(step, "READ", "window \(Int(window.width))x\(Int(window.height))") }
        let screen = springboard.frame
        say(step, "READ", "window \(Int(window.width))x\(Int(window.height)), the screen \(Int(screen.width))x\(Int(screen.height))")
        guard window.integral == screen.integral else { throw nothing(step, "the app stands in a window of its own, not on the whole screen") }
    }

    // MARK: VoiceOver

    /// What VoiceOver stops on in the app's windows, without `debug.lock` and the oracle itself.
    private func stops(_ step: String) throws -> [String] {
        let oracle = byID("debug.voiceover")
        guard oracle.waitForExistence(timeout: 5), let value = oracle.value as? String, !value.isEmpty else { throw nothing(step, "nothing read for VoiceOver (debug.voiceover)") }
        return value.split(separator: "\n").map { String($0.split(separator: "|", omittingEmptySubsequences: false).first ?? "") }
            .filter { !$0.hasPrefix("asked ") && $0 != "VoiceOver oracle" }
    }

    /// What XCUITest lists with a label and a size in the window, the keyboard and the readouts left out.
    private func listed() -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        let window = root.frame
        var found: [String] = []
        func walk(_ node: any XCUIElementSnapshot) {
            if node.elementType == .keyboard || node.elementType == .statusBar || node.identifier.hasPrefix("debug.") { return }
            if !node.label.isEmpty, node.elementType != .application, node.elementType != .window, node.frame.width > 1, node.frame.height > 1,
               node.frame.intersects(window) { found.append(node.label) }
            for child in node.children { walk(child) }
        }
        walk(root)
        return found
    }

    private func isTheLocksOwn(_ label: String) -> Bool { label == "Vory is locked" || label.hasPrefix("Unlock with") || label == "Asked by a test" }
    private func start(of labels: [String]) -> String { labels.prefix(6).map { "'\($0.prefix(30))'" }.joined(separator: ", ") }

    private func judgeReach(_ step: String, whereOpen: () throws -> Void) throws {
        try sayWindow(step)
        let under = try stops(step), listedUnder = listed()
        let own = under.filter(isTheLocksOwn), others = under.filter { !isTheLocksOwn($0) }
        let listedOthers = listedUnder.filter { !isTheLocksOwn($0) }
        try unlock(step)
        try whereOpen()
        let open = try stops(step)
        say(step, "READ", "VoiceOver once it's open: " + open.joined(separator: " | "))
        say(step, "READ", "XCUITest lists \(listedOthers.count) of the pages' under the lock, \(listed().count) once it's open: \(start(of: listedOthers))")
        guard own.contains(where: { $0.hasPrefix("Unlock with") }) else { throw nothing(step, "VoiceOver doesn't find the lock's own button: \(start(of: under))") }
        guard open.count >= 5 else { throw nothing(step, "VoiceOver finds only \(open.count) things once it's open, so the reading can't see the pages") }
        guard others.isEmpty else { throw fail(step, "VoiceOver reaches \(others.count) things behind the lock: \(start(of: others))") }
        say(step, "PASS", "VoiceOver finds \(own.count) things, all the lock's own, and \(open.count) once it's open")
    }

    /// Locked again with the list's rows there, then with a chat open.
    func testVoiceOverReachesOnlyTheLock() throws {
        try launch(locking: true, axOracle: true)
        try waitForLock("list", asked: 1)
        try unlock("list")
        guard row.waitForExistence(timeout: 40) else { throw nothing("list", "no chat row") }
        pause(2)
        leave(for: 9)
        try waitForLock("list", asked: 3)
        try judgeReach("list") {
            guard row.exists else { throw nothing("list", "the chat row is gone once it's open") }
        }
        try openChat("chat")
        leave(for: 9)
        try waitForLock("chat", asked: 5)
        try judgeReach("chat") {
            guard byID("chat.dock").waitForExistence(timeout: 5) else { throw nothing("chat", "the chat is gone once it's open") }
        }
    }

    /// Locked from the launch on, the pages made under it. The row there at once as it opens was there before.
    func testVoiceOverReachesOnlyTheLockFromALaunchOn() throws {
        try launch(locking: true, axOracle: true)
        try waitForLock("launch", asked: 1)
        pause(15)
        try judgeReach("launch") {
            guard row.exists else { throw nothing("launch", "the chat row wasn't there as it opened, so nothing says the list stood behind the lock") }
        }
    }

    // MARK: The keyboard and the keys

    /// New Message stands open: what Command-N opens on an iPhone Duo. A bot may be in it already.
    private var newMessageIsOpen: Bool { byID("newchat.close").exists }

    func testTheKeyboardGoesAndNoKeyCounts() throws {
        try launch(locking: true, pathProbe: true)
        try waitForLock("keys", asked: 1)
        try unlock("keys")
        try openChatWithTheCursor("keys")
        try sayWindow("keys")
        let kbBefore = keyboardUp
        let before = path
        guard before.hasPrefix("count 1") else { throw nothing("keys", "the path's readout isn't one chat: '\(before.prefix(40))'") }

        leave(for: 9)
        try waitForLock("keys", asked: 3)
        var focusSeen: [Bool] = [], kbSeen: [Bool] = []
        for _ in 0..<6 {
            pause(0.4)
            focusSeen.append(hasFocus(field))
            kbSeen.append(keyboardUp)
        }
        app.typeKey("z", modifierFlags: [])
        pause(1)
        app.typeKey("n", modifierFlags: .command)
        pause(3)
        // Read first: where the sheet lies over the lock, its readout is out of reach.
        guard !newMessageIsOpen else { throw fail("keys", "Command-N opened New Message under the lock") }
        guard lock()?.locked == true else { throw nothing("keys", "the lock opened during the keys") }
        let underway = path
        try unlock("keys")
        let held = typed, focusedBack = waitUntil(3) { self.hasFocus(self.field) }, kbBack = keyboardUp
        say("keys", "READ", "once it's open the field holds '\(held)', focus is \(focusedBack ? "back" : "not back"), keyboard is \(kbBack ? "up" : "down") (before lock: \(kbBefore ? "up" : "down"))")

        // The control: the same two keys count once it's open. Not every simulator gets a hardware letter into a field. Where
        // it doesn't, an on-screen one is tapped in its place.
        var onScreen: Bool?
        if field.exists, held == words {
            if !focusedBack {
                field.tap()
                _ = waitUntil(3) { self.hasFocus(self.field) }
            }
            app.typeKey("z", modifierFlags: [])
            if !waitUntil(3, { self.typed.count == held.count + 1 }) { onScreen = onScreenLetterCounts(in: field) }
        }
        let letter = onScreen == nil && typed.count == held.count + 1
        let open = path
        app.typeKey("n", modifierFlags: .command)
        let command = waitUntil(10) { self.path != open || self.newMessageIsOpen }

        // The reply field may keep the cursor in its own window: what counts is that no key reaches it. Its focus is only read.
        var faults: [String] = []
        if kbSeen.last == true { faults.append("the keyboard stands over the lock") }
        if underway != before { faults.append("Command-N changed the path under the lock") }
        if held != words { faults.append("the field holds '\(held)' and not '\(words)'") }
        guard faults.isEmpty else { throw fail("keys", faults.joined(separator: "; ")) }
        guard letter || onScreen != nil, command else { throw nothing("keys", "once it's open the letter \(letter ? "counts" : "doesn't count") and Command-N \(command ? "counts" : "doesn't"), so the keys weren't delivered") }
        let seen = "(keyboard: \(kbSeen.map { $0 ? "1" : "0" }.joined()), before lock \(kbBefore ? "up" : "down"); the field's focus: \(focusSeen.map { $0 ? "1" : "0" }.joined()))"
        if letter {
            say("keys", "PASS", "no keyboard and no key under the lock \(seen); judged by a hardware letter and Command-N, which both count once it's open")
            return
        }
        guard onScreen == true else { throw fail("keys", "once it's open neither a hardware letter nor an on-screen one gets into the field") }
        try tryAHardwareLetterWithTheLockOff("keys") { try openChat("keys"); return app.focusComposer(timeout: 10) }
        say("keys", "PASS", "no keyboard and no Command-N under the lock \(seen); an on-screen letter and Command-N count once it's open; hardware letters under the lock not judged, none gets into the field here with the lock off either")
    }

    /// What `element` holds. An empty field says its placeholder.
    private func holds(_ element: XCUIElement) -> String {
        guard element.exists else { return "" }
        let value = text(in: element)
        return value == element.placeholderValue ? "" : value
    }

    /// Whether a letter tapped on the on-screen keyboard gets into `element`. Nil where that keyboard isn't up.
    private func onScreenLetterCounts(in element: XCUIElement) -> Bool? {
        let key = app.keyboards.keys.matching(NSPredicate(format: "label ==[c] 'e'")).firstMatch
        guard waitUntil(3, { self.keyboardUp && key.exists && key.isHittable }) else { return nil }
        let before = holds(element)
        key.tap()
        return waitUntil(3) { self.holds(element).lowercased() == before.lowercased() + "e" }
    }

    /// A hardware letter that doesn't count after the lock says nothing only where it doesn't count without one either. So
    /// the app starts again with the lock off, and the same letter is tried there.
    private func tryAHardwareLetterWithTheLockOff(_ step: String, extra: [String] = [], openTheField: () throws -> XCUIElement) throws {
        app.terminate()
        try launch(locking: false, extra: extra)
        let field = try openTheField()
        if !waitUntil(2, { self.hasFocus(field) }) { field.tap() }
        guard waitUntil(5, { self.hasFocus(field) }) else { throw nothing(step, "with the lock off the field didn't take focus") }
        let before = holds(field)
        app.typeKey("z", modifierFlags: [])
        let counts = waitUntil(3) { self.holds(field) != before }
        say(step, "READ", "with the lock off a hardware letter \(counts ? "gets" : "doesn't get") into the field ('\(before)' > '\(holds(field))')")
        guard !counts else { throw fail(step, "a hardware letter gets into the field with the lock off, and not after the lock") }
    }

    // MARK: Over everything

    /// Opens New Message by tapping New Chat with `-compose.tap sheet` set for the launch, and confirms both the sheet's
    /// close button and its To: field exist before returning. Retries the tap once after 2 s to tell a dropped first tap
    /// (FAIL) from a sheet that never opens (NOT TESTED, with diagnostic state and a screenshot).
    private func openNewMessage(_ step: String) throws -> (close: XCUIElement, field: XCUIElement) {
        guard row.waitForExistence(timeout: 40) else { throw nothing(step, "no chat row") }
        let compose = app.buttons.matching(identifier: "chats.new").firstMatch
        guard compose.waitForExistence(timeout: 15), waitUntil(30, { compose.isEnabled && compose.isHittable }) else {
            throw nothing(step, "no tappable New Chat button")
        }
        pause(1)
        let close = byID("newchat.close")
        let bot = app.textFields.matching(NSPredicate(format: "label == 'Bot name' OR placeholderValue == 'Bot name'")).firstMatch
        compose.tap()
        if close.waitForExistence(timeout: 15), bot.waitForExistence(timeout: 5) {
            say(step, "READ", "New Message opened on tap 1")
            return (close, bot)
        }
        pause(2)
        var retry = "skipped"
        if compose.exists && compose.isHittable {
            retry = "tapped"
            compose.tap()
            if close.waitForExistence(timeout: 15), bot.waitForExistence(timeout: 5) {
                say(step, "READ", "New Message opened on tap 2")
                throw fail(step, "New Chat ignored the first tap after unlocking")
            }
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sheet-missing"
        shot.lifetime = .keepAlways
        add(shot)
        let lockState = lock().map { "asked=\($0.asked)/locked=\($0.locked)/covered=\($0.covered)" } ?? "nil"
        let newMessageAny = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'New Message'")).firstMatch.exists
        let values = "close=\(close.exists), field=\(bot.exists), retry=\(retry), compose.exists=\(compose.exists), compose.isHittable=\(compose.exists && compose.isHittable), row.isHittable=\(row.exists && row.isHittable), chat.dock=\(byID("chat.dock").exists), lock=\(lockState), sheets=\(app.sheets.count), otherClose=\(app.otherElements["newchat.close"].firstMatch.exists), labelNewMsg=\(newMessageAny), navNewMsg=\(app.navigationBars["New Message"].firstMatch.exists)"
        let tree = String(app.debugDescription.prefix(4000))
            .replacingOccurrences(of: "\r\n", with: " | ")
            .replacingOccurrences(of: "\n", with: " | ")
            .replacingOccurrences(of: "\r", with: " | ")
        say(step, "READ", "\(values) | debugDescription[0..4000]=\(tree)")
        throw nothing(step, "tapping New Chat didn't open New Message (\(values))")
    }

    /// Locked with something of the app's over its pages, and opened again. `thing` is a part of it that can be touched as
    /// long as nothing lies over it, `underTheLock` is done while it's locked, and `takeAway` ends the thing: only where the
    /// lock turns out to lie under it, whose readout is out of reach then.
    private func judgeOver(_ step: String, _ what: String, _ thing: XCUIElement, underTheLock: () -> Void = {}, takeAway: () -> Void) throws {
        try sayWindow(step)
        guard thing.exists, thing.isHittable else { throw nothing(step, "\(what) can't be touched before the lock, so nothing says what lies over it") }
        leave(for: 9)
        let seen = (0..<6).map { _ in pause(0.5); return keyboardUp }
        underTheLock()
        let button = unlockButton.exists && unlockButton.isHittable, through = thing.exists && thing.isHittable
        guard button, !through else {
            takeAway()
            guard waitUntil(8, { self.lock()?.locked == true }) else { throw nothing(step, "the app wasn't locked: \(lock().map { "\($0)" } ?? "no readout (debug.lock)")") }
            throw fail(step, "with the app locked \(what) \(through ? "can" : "can't") be touched and the lock's button \(button ? "can" : "can't")")
        }
        guard let now = lock(), now.locked, now.asked == 3 else { throw nothing(step, "the app wasn't locked: \(lock().map { "\($0)" } ?? "no readout (debug.lock)")") }
        let others = try stops(step).filter { !isTheLocksOwn($0) }
        guard others.isEmpty else { throw fail(step, "VoiceOver reaches \(others.count) things behind the lock: \(start(of: others))") }
        guard seen.last == false else { throw fail(step, "the keyboard stands over the lock") }
        try unlock(step)
        guard waitUntil(5, { thing.exists && thing.isHittable }) else { throw fail(step, "\(what) is gone once the app is open") }
        say(step, "READ", "under the lock \(what) can't be touched, its button can; keyboard in six readings: \(seen.map { $0 ? "1" : "0" }.joined())")
    }

    /// New Message with a letter typed into its field, which has the focus: the control for a key that must not get there.
    private func openNewMessageWithTheCursor(_ step: String) throws -> (close: XCUIElement, bot: XCUIElement, held: String) {
        let (close, bot) = try openNewMessage(step)
        if !waitUntil(2, { self.hasFocus(bot) }) {
            bot.tap()
            guard waitUntil(5, { self.hasFocus(bot) }) else { throw nothing(step, "the sheet's field didn't take focus") }
        }
        // On the on-screen keyboard where it's up, which stays up then: a hardware key puts it away.
        let key = app.keyboards.keys["a"].firstMatch
        if waitUntil(2, { self.keyboardUp && key.exists && key.isHittable }) { key.tap() } else { app.typeKey("a", modifierFlags: []) }
        guard waitUntil(3, { self.text(in: bot) == "a" }) else { throw nothing(step, "the sheet's field didn't take a letter (holds '\(text(in: bot))')") }
        return (close, bot, "a")
    }

    private func text(in field: XCUIElement) -> String { field.exists ? (field.value as? String) ?? "" : "" }

    /// New Message by its own button, or pulled down where that doesn't do it.
    private func putAway(_ close: XCUIElement, _ bot: XCUIElement) {
        if close.exists && close.isHittable { close.tap() }
        guard !waitUntil(3, { !close.exists }) else { return }
        let top = bot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: -60))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// The sheet is there with what its field held, and a letter typed under the lock isn't in it. Once it's open the same one is.
    func testTheLockLiesOverASheet() throws {
        try launch(locking: true, axOracle: true, extra: ["-compose.tap", "sheet"])
        try waitForLock("sheet", asked: 1)
        try unlock("sheet")
        let (close, bot, held) = try openNewMessageWithTheCursor("sheet")
        let kbBefore = keyboardUp
        try judgeOver("sheet", "New Message", close, underTheLock: { app.typeKey("z", modifierFlags: []); pause(1) }) { putAway(close, bot) }
        let now = text(in: bot)
        guard now == held else { throw fail("sheet", "its field holds '\(now)' and not '\(held)'") }
        let focused = waitUntil(3) { self.hasFocus(bot) }
        say("sheet", "READ", "focus is \(focused ? "back" : "not back") in the sheet's field, keyboard is \(keyboardUp ? "up" : "down") (before lock: \(kbBefore ? "up" : "down"))")
        // The control: the same key counts once it's open.
        if !focused {
            bot.tap()
            _ = waitUntil(3) { self.hasFocus(bot) }
        }
        app.typeKey("z", modifierFlags: [])
        let keyboard = kbBefore ? "the keyboard was up before the lock and gone under it" : "keyboard not judged, it was down before the lock"
        if waitUntil(3, { self.text(in: bot) == held + "z" }) {
            say("sheet", "PASS", "New Message lay under the lock and is there with its letter; no key got into it there, judged by a hardware letter, which counts once it's open; \(keyboard)")
            return
        }
        guard let onScreen = onScreenLetterCounts(in: bot) else { throw nothing("sheet", "once it's open the field holds '\(text(in: bot))', so the key under the lock wasn't delivered either") }
        guard onScreen else { throw fail("sheet", "once it's open neither a hardware letter nor an on-screen one gets into the field") }
        try tryAHardwareLetterWithTheLockOff("sheet", extra: ["-compose.tap", "sheet"]) { try openNewMessage("sheet").field }
        say("sheet", "PASS", "New Message lay under the lock and is there with its letter; an on-screen letter counts once it's open; hardware letters under the lock not judged, none gets into the field here with the lock off either; \(keyboard)")
    }

    /// The question before a chat is deleted. It's only ever canceled.
    func testTheLockLiesOverAnAlert() throws {
        try launch(locking: true, axOracle: true)
        try waitForLock("alert", asked: 1)
        try unlock("alert")
        guard row.waitForExistence(timeout: 40) else { throw nothing("alert", "no chat row") }
        pause(2)
        row.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        guard delete.waitForExistence(timeout: 5) else { throw nothing("alert", "no Delete on the swiped row") }
        delete.tap()
        let question = app.alerts["Delete chat?"].firstMatch, cancel = question.buttons["Cancel"].firstMatch
        guard cancel.waitForExistence(timeout: 5) else { throw nothing("alert", "no question before the deletion") }
        pause(1)
        try judgeOver("alert", "the alert", cancel) { if cancel.exists { cancel.tap() } }
        cancel.tap()
        guard waitUntil(5, { !question.exists }), row.waitForExistence(timeout: 5) else { throw fail("alert", "the alert didn't go with Cancel, or the chat's row is gone") }
        say("alert", "PASS", "the alert lay under the lock, was there once it's open, and Cancel left the chat as it was")
    }

    func testTheLockLiesOverThePhotoPicker() throws {
        try launch(locking: true, axOracle: true)
        try waitForLock("photos", asked: 1)
        try unlock("photos")
        try openChat("photos")
        let attach = byID("composer.attach")
        guard attach.waitForExistence(timeout: 5) else { throw nothing("photos", "no attach button") }
        attach.tap()
        let photos = app.buttons["Photos"].firstMatch
        guard photos.waitForExistence(timeout: 5) else { throw nothing("photos", "no Photos in the attach panel") }
        pause(1)
        photos.tap()
        let close = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close'}")).firstMatch
        guard close.waitForExistence(timeout: 20), waitUntil(5, { close.isHittable }) else { throw nothing("photos", "the photo picker didn't come, or has no Cancel to read it by") }
        pause(1)
        try judgeOver("photos", "the photo picker", close) { if close.exists { close.tap() } }
        close.tap()
        guard byID("chat.dock").waitForExistence(timeout: 10) else { throw fail("photos", "the chat isn't there after the photo picker") }
        say("photos", "PASS", "the photo picker lay under the lock and was there once it's open")
    }

    // MARK: The five seconds

    func testBackWithinFiveSecondsItIsOpenWithTheCursor() throws {
        try launch(locking: true)
        try waitForLock("short", asked: 1)
        try unlock("short")
        try openChatWithTheCursor("short")
        if isPad { try sayWindow("short") }
        // The time is the longest the trip can have taken. Locked after a longer one says nothing, so it's tried again.
        for trip in 1...3 {
            guard let before = lock() else { throw nothing("short", "no readout (debug.lock)") }
            let (state, away) = try leaveAndReturn("short")
            pause(2)
            guard let now = lock() else { throw nothing("short", "no readout (debug.lock)") }
            let focused = waitUntil(2, { self.hasFocus(self.field) }), up = keyboardUp, held = typed
            let result = String(format: "trip %d, app state %d as it left, at most %.1f s: %d new questions, locked %@, covered %@, focus %@, keyboard %@, field '%@'", trip, state, away,
                                now.asked - before.asked, now.locked ? "yes" : "no", now.covered ? "yes" : "no", focused ? "yes" : "no", up ? "up" : "down", held)
            if now.locked, away >= 5 {
                say("short", "READ", result)
                try unlock("short")
                if !waitUntil(2, { self.hasFocus(self.field) }) { app.focusComposer().tap() }
                guard waitUntil(5, { self.hasFocus(self.field) }) else { throw nothing("short", "no focus before the next trip") }
                continue
            }
            guard !now.locked, !now.covered, now.asked == before.asked, focused, held == words else { throw fail("short", result) }
            say("short", "PASS", result)
            return
        }
        throw nothing("short", "no trip was under five seconds")
    }

    /// The same from a sheet: the next key lands in its field. The lock's readout is out of reach behind the sheet, so the
    /// sheet goes before it's read.
    func testBackWithinFiveSecondsASheetHasItsCursor() throws {
        try launch(locking: true, extra: ["-compose.tap", "sheet"])
        try waitForLock("shortsheet", asked: 1)
        try unlock("shortsheet")
        if isPad { try sayWindow("shortsheet") }
        for trip in 1...3 {
            guard let before = lock() else { throw nothing("shortsheet", "no readout (debug.lock)") }
            let (close, bot, was) = try openNewMessageWithTheCursor("shortsheet")
            let (state, away) = try leaveAndReturn("shortsheet")
            pause(2)
            if away >= 5 {
                say("shortsheet", "READ", String(format: "trip %d took up to %.1f s, so it says nothing", trip, away))
                if unlockButton.exists { try unlock("shortsheet") }
                putAway(close, bot)
                continue
            }
            let button = unlockButton.exists && unlockButton.isHittable, focused = waitUntil(2) { self.hasFocus(bot) }, up = keyboardUp
            app.typeKey("z", modifierFlags: [])
            _ = waitUntil(3) { self.text(in: bot) == was + "z" }
            let held = text(in: bot)
            putAway(close, bot)
            guard waitUntil(8, { self.lock() != nil }), let now = lock() else { throw nothing("shortsheet", "the lock's readout didn't come back") }
            let result = String(format: "trip %d, app state %d as it left, at most %.1f s: %d new questions, locked %@, the lock's button %@, focus %@, keyboard %@, field '%@'", trip, state, away,
                                now.asked - before.asked, now.locked ? "yes" : "no", button ? "up" : "away", focused ? "yes" : "no", up ? "up" : "down", held)
            guard !now.locked, !now.covered, !button, now.asked == before.asked, focused, held == was + "z" else { throw fail("shortsheet", result) }
            say("shortsheet", "PASS", result)
            return
        }
        throw nothing("shortsheet", "no trip was under five seconds")
    }

    // MARK: The app switcher

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    private func percent(_ share: Double) -> String { String(format: "%.2f%%", share * 100) }

    /// What the screen shows in `frame`, a card or the app itself: the share of neighboring points that differ clearly in
    /// brightness. Words have many, a page behind the cover next to none. It's read in two bands, above and below the lock's
    /// page. The middle, where the lock's sign stands, is said beside it and not counted in. The picture is let go: it's never
    /// attached.
    private func detail(_ step: String, _ what: String, in frame: CGRect, of screen: CGRect) throws -> Double {
        let shot = XCUIScreen.main.screenshot().image
        guard let image = shot.cgImage else { throw nothing(step, "no picture of the screen") }
        let scale = CGFloat(image.width) / screen.width
        func count(down: ClosedRange<Double>, across: ClosedRange<Double> = 0.1...0.9) throws -> (pairs: Int, differ: Int) {
            let part = CGRect(x: frame.minX + frame.width * across.lowerBound, y: frame.minY + frame.height * down.lowerBound,
                              width: frame.width * (across.upperBound - across.lowerBound),
                              height: frame.height * (down.upperBound - down.lowerBound)).intersection(screen)
            let pixels = CGRect(x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale).integral
            guard let cut = image.cropping(to: pixels) else { throw nothing(step, "\(what) couldn't be cut out of the picture") }
            let width = cut.width, height = cut.height
            var gray = [UInt8](repeating: 0, count: width * height)
            let drawn = gray.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn, width > 2 else { throw nothing(step, "the picture couldn't be read") }
            var pairs = 0, differ = 0
            for y in 0..<height {
                for x in 0..<(width - 2) {
                    pairs += 1
                    if abs(Int(gray[y * width + x]) - Int(gray[y * width + x + 2])) > 24 { differ += 1 }
                }
            }
            return (pairs, differ)
        }
        func share(_ counts: (pairs: Int, differ: Int)...) -> Double {
            Double(counts.reduce(0) { $0 + $1.differ }) / Double(max(counts.reduce(0) { $0 + $1.pairs }, 1))
        }
        let upper = try count(down: 0.15...0.35), lower = try count(down: 0.65...0.85)
        let middle = try count(down: 0.38...0.475, across: 0.42...0.58)
        say(step, "READ", "\(what): \(percent(share(upper, lower))) differs (upper band \(percent(share(upper))), lower \(percent(share(lower)))), \(percent(share(middle))) in the middle")
        return share(upper, lower)
    }

    private func detailOnTheScreen(_ step: String, _ what: String) throws -> Double {
        let frame = app.frame
        guard frame.width > 300, frame.height > 300 else { throw nothing(step, "the app doesn't fill the screen: \(frame)") }
        return try detail(step, what, in: frame, of: frame)
    }

    private func detailInTheSwitcher(_ step: String, _ what: String) throws -> Double {
        XCUIDevice.shared.press(.home)
        pause(2)
        let foot = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
        foot.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 1.2)
        pause(1.5)
        let card = springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'card:' AND identifier CONTAINS %@", bundle)).firstMatch
        guard card.waitForExistence(timeout: 5) else { throw nothing(step, "no card of the app in the app switcher") }
        let frame = card.frame, screen = springboard.frame
        guard frame.intersection(screen).width > 150, frame.height > 300 else { throw nothing(step, "the app's card isn't in view: \(frame)") }
        return try detail(step, what, in: frame, of: screen)
    }

    /// The app's card with the lock off, with it on, and once more when the app is left while it's locked; and the screen
    /// itself with the app open and locked. All of it is read before any of it is judged.
    private func judgeWords(_ step: String, extra: [String] = [], openThePage: () throws -> Void) throws {
        try launch(locking: false, extra: extra)
        try openThePage()
        if isPad { try sayWindow(step) }
        pause(2)
        let keysOpen = keyboardUp
        let screenOpen = try detailOnTheScreen(step, "the screen, open")
        let cardOpen = try detailInTheSwitcher(step, "the card, lock off")
        app.terminate()

        try launch(locking: true, extra: extra)
        try waitForLock(step, asked: 1)
        try unlock(step)
        try openThePage()
        pause(2)
        let keysCovered = keyboardUp
        let cardCovered = try detailInTheSwitcher(step, "the card, lock on")
        // Away for longer than five seconds, so it's locked on the way back.
        XCUIDevice.shared.press(.home)
        pause(6)
        app.activate()
        try waitForLock(step, asked: 3)
        let screenLocked = try detailOnTheScreen(step, "the screen, locked")
        let cardLocked = try detailInTheSwitcher(step, "the card, left while locked")
        app.terminate()

        guard cardOpen >= 0.01, screenOpen >= 0.01 else {
            throw nothing(step, "open, only \(percent(cardOpen)) of the card and \(percent(screenOpen)) of the screen differ, so the reading can't see words")
        }
        let result = "\(percent(cardOpen)) of the card differs with the lock off, \(percent(cardCovered)) with it on, \(percent(cardLocked)) left while locked; "
            + "\(percent(screenOpen)) of the screen while it's open, \(percent(screenLocked)) while it's locked "
            + "(keyboard up as it was left: \(keysOpen ? "yes" : "no"), \(keysCovered ? "yes" : "no"))"
        guard cardCovered <= cardOpen / 5, cardLocked <= cardOpen / 5, screenLocked <= screenOpen / 5 else { throw fail(step, result) }
        say(step, "PASS", result)
    }

    func testTheAppSwitcherShowsNoWords() throws {
        try judgeWords("switcher") {
            guard row.waitForExistence(timeout: 40) else { throw nothing("switcher", "no chat row") }
            // On an iPad the list stands beside an empty column, with too few words for the reading's control.
            if isPad { try openTheChatBesideTheList("switcher") }
        }
    }

    /// On an iPad: the first chat open in the column beside the list, read by its reply area.
    private func openTheChatBesideTheList(_ step: String) throws {
        pause(1)
        guard row.exists, row.isHittable else { throw nothing(step, "the first chat's row can't be touched") }
        let list = row.frame
        row.tap()
        let dock = byID("chat.dock")
        guard dock.waitForExistence(timeout: 20) else { throw nothing(step, "the first chat didn't open") }
        let reply = dock.frame
        guard row.exists, reply.minX >= list.maxX else {
            throw nothing(step, "the chat isn't beside the list: its reply area starts at x \(Int(reply.minX)), the list's row ends at x \(Int(list.maxX))")
        }
        say(step, "READ", "the chat is open beside the list: its reply area from x \(Int(reply.minX)) to \(Int(reply.maxX)), the list's row up to x \(Int(list.maxX))")
        pause(1)
    }

    /// The same with New Message open over the list.
    func testTheAppSwitcherShowsNoWordsOfASheet() throws {
        try judgeWords("switchersheet", extra: ["-compose.tap", "sheet"]) { _ = try openNewMessage("switchersheet") }
    }
}
