import CoreGraphics
import UIKit
import XCTest

/// The app's lock on an iPhone: while it's up, the pages are out of reach. Each step has a control in the same run that
/// shows the reading can see what must not be there.
/// - VoiceOver stops on nothing but the lock, over the chat list and over an open chat.
/// - Focus and the keyboard go as the lock comes, from the reply field and from a field in a sheet, and no key does
///   anything: neither a letter nor Command-N.
/// - Back within five seconds the app is open without a question, the cursor where it was.
/// - The app switcher's picture has no words in it: read as the share of neighboring points that differ in brightness,
///   with the lock off and on. The picture is kept nowhere.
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
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("an iPhone's test") }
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

    private func unlock(_ step: String) throws {
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unlock with'")).firstMatch
        guard button.waitForExistence(timeout: 5) else { throw nothing(step, "no button on the lock") }
        button.tap()
        guard waitUntil(5, { self.lock()?.locked == false }) else { throw nothing(step, "the lock's button didn't open it") }
        pause(1)
    }

    /// To the Home Screen for `seconds`, and back. Returns the longest the app can have been away.
    @discardableResult private func leave(for seconds: Double) -> Double {
        let left = Date()
        XCUIDevice.shared.press(.home)
        let first = min(2, seconds)
        pause(first)
        say("trip", "READ", "after Home: app state \(app.state.rawValue)")
        if seconds > first { pause(seconds - first) }
        app.activate()
        let away = Date().timeIntervalSince(left)
        _ = app.wait(for: .runningForeground, timeout: 10)
        return away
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

    // MARK: VoiceOver

    /// What VoiceOver stops on in the app's window, without `debug.lock` and the oracle itself.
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
        let window = app.windows.firstMatch.frame; say(step, "READ", "window \(Int(window.width))x\(Int(window.height))")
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
        // Before the lock's readout, which is out of reach behind a sheet.
        guard !newMessageIsOpen else { throw fail("keys", "Command-N opened New Message under the lock") }
        guard lock()?.locked == true else { throw nothing("keys", "the lock opened during the keys") }
        let underway = path
        try unlock("keys")
        let held = typed, focusedBack = waitUntil(3) { self.hasFocus(self.field) }, kbBack = keyboardUp
        say("keys", "READ", "once it's open the field holds '\(held)', focus is \(focusedBack ? "back" : "not back"), keyboard is \(kbBack ? "up" : "down") (before lock: \(kbBefore ? "up" : "down"))")

        // The control: the same two keys count once it's open.
        if field.exists, held == words {
            if !focusedBack {
                field.tap()
                _ = waitUntil(3) { self.hasFocus(self.field) }
            }
            app.typeKey("z", modifierFlags: [])
            _ = waitUntil(3) { self.typed.count == held.count + 1 }
        }
        let letter = typed.count == held.count + 1
        let open = path
        app.typeKey("n", modifierFlags: .command)
        let command = waitUntil(10) { self.path != open || self.newMessageIsOpen }

        var faults: [String] = []
        if kbSeen.last == true { faults.append("the keyboard stands over the lock") }
        if focusSeen.last == true { faults.append("the reply field still has focus under the lock") }
        if underway != before { faults.append("Command-N changed the path under the lock") }
        if held != words { faults.append("the field holds '\(held)' and not '\(words)'") }
        guard faults.isEmpty else { throw fail("keys", faults.joined(separator: "; ")) }
        guard letter, command else { throw nothing("keys", "once it's open the letter \(letter ? "counts" : "doesn't count") and Command-N \(command ? "counts" : "doesn't"), so the keys weren't delivered") }
        say("keys", "PASS", "no focus, no keyboard and no key under the lock (focus: \(focusSeen.map { $0 ? "1" : "0" }.joined()), keyboard: \(kbSeen.map { $0 ? "1" : "0" }.joined()), before lock keyboard \(kbBefore ? "up" : "down")); both keys count once it's open")
    }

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

    /// The sheet stays where it is, over the lock. What is judged is that its field loses focus and the keyboard, and takes
    /// no key while the app is locked.
    func testAFieldInASheetLosesTheKeyboard() throws {
        try launch(locking: true, extra: ["-compose.tap", "sheet"])
        try waitForLock("sheet", asked: 1)
        try unlock("sheet")
        let (close, bot) = try openNewMessage("sheet")
        if !waitUntil(2, { self.hasFocus(bot) }) {
            bot.tap()
            guard waitUntil(5, { self.hasFocus(bot) }) else { throw nothing("sheet", "the sheet's field didn't take focus") }
        }
        // Control before locking: a hardware key reaches the sheet's focused field.
        app.typeKey("a", modifierFlags: [])
        guard waitUntil(3, { (bot.value as? String) == "a" }) else {
            throw nothing("sheet", "the sheet's field didn't take a letter before locking (holds '\((bot.value as? String) ?? "")')")
        }
        let kbBefore = keyboardUp

        leave(for: 9)
        guard close.exists, bot.exists else { throw nothing("sheet", "the sheet closed during the trip") }
        var focusSeen: [Bool] = [], kbSeen: [Bool] = []
        for _ in 0..<8 {
            pause(0.5)
            focusSeen.append(hasFocus(bot))
            kbSeen.append(keyboardUp)
        }
        app.typeKey("z", modifierFlags: [])
        pause(1)
        let afterText = (bot.value as? String) ?? ""

        // The lock's readout is out of reach behind the sheet, so the sheet goes first. The lock opens only by its button.
        if close.exists && close.isHittable {
            close.tap()
        }
        if !waitUntil(3, { !close.exists }) {
            let top = bot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: -60))
            top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        guard waitUntil(8, { self.lock() != nil }), let now = lock() else { throw nothing("sheet", "the lock's readout didn't come back, so nothing says it was up") }
        guard now.locked, now.asked == 3 else { throw nothing("sheet", "the app wasn't locked: \(now)") }

        var faults: [String] = []
        if kbSeen.last == true { faults.append("the sheet's field has the keyboard with the app locked") }
        if focusSeen.last == true { faults.append("the sheet's field still has focus with the app locked") }
        if afterText != "a" { faults.append("a key reached the sheet's field under the lock (holds '\(afterText)')") }
        guard faults.isEmpty else { throw fail("sheet", faults.joined(separator: "; ")) }
        say("sheet", "PASS", "the sheet's field lost focus and took no key (focus: \(focusSeen.map { $0 ? "1" : "0" }.joined()), keyboard: \(kbSeen.map { $0 ? "1" : "0" }.joined()), before lock keyboard \(kbBefore ? "up" : "down"))")
    }

    // MARK: The five seconds

    func testBackWithinFiveSecondsItIsOpenWithTheCursor() throws {
        try launch(locking: true)
        try waitForLock("short", asked: 1)
        try unlock("short")
        try openChatWithTheCursor("short")
        // The time is the longest the trip can have taken. Locked after a longer one says nothing, so it's tried again.
        for trip in 1...3 {
            guard let before = lock() else { throw nothing("short", "no readout (debug.lock)") }
            let away = leave(for: 0.5)
            pause(2)
            guard let now = lock() else { throw nothing("short", "no readout (debug.lock)") }
            let focused = waitUntil(2, { self.hasFocus(self.field) }), up = keyboardUp, held = typed
            let result = String(format: "trip %d, at most %.1f s: %d new questions, locked %@, covered %@, focus %@, keyboard %@, field '%@'", trip, away,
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

    // MARK: The app switcher

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// The share of neighboring points in the app's card that differ clearly in brightness. Words have many, a page behind
    /// the cover next to none. The card's middle, where the lock's sign stands, and its edges are left out. The picture is
    /// counted in and let go: it's never attached.
    private func detailInTheSwitcher(_ step: String) throws -> Double {
        XCUIDevice.shared.press(.home)
        pause(2)
        let foot = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
        foot.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 1.2)
        pause(1.5)
        let card = springboard.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'card:' AND identifier CONTAINS %@", bundle)).firstMatch
        guard card.waitForExistence(timeout: 5) else { throw nothing(step, "no card of the app in the app switcher") }
        let frame = card.frame, screen = springboard.frame
        guard frame.intersection(screen).width > 150, frame.height > 300 else { throw nothing(step, "the app's card isn't in view: \(frame)") }
        let shot = XCUIScreen.main.screenshot().image
        guard let image = shot.cgImage else { throw nothing(step, "no picture of the screen") }
        let scale = CGFloat(image.width) / screen.width
        var pairs = 0, differ = 0
        for band in [0.15...0.35, 0.65...0.85] {
            let part = CGRect(x: frame.minX + frame.width * 0.1, y: frame.minY + frame.height * band.lowerBound,
                              width: frame.width * 0.8, height: frame.height * (band.upperBound - band.lowerBound)).intersection(screen)
            let pixels = CGRect(x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale).integral
            guard let cut = image.cropping(to: pixels) else { throw nothing(step, "the card couldn't be cut out of the picture") }
            let width = cut.width, height = cut.height
            var gray = [UInt8](repeating: 0, count: width * height)
            let drawn = gray.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn, width > 2 else { throw nothing(step, "the picture couldn't be read") }
            for y in 0..<height {
                for x in 0..<(width - 2) {
                    pairs += 1
                    if abs(Int(gray[y * width + x]) - Int(gray[y * width + x + 2])) > 24 { differ += 1 }
                }
            }
        }
        return Double(differ) / Double(max(pairs, 1))
    }

    func testTheAppSwitcherShowsNoWords() throws {
        func percent(_ share: Double) -> String { String(format: "%.2f%%", share * 100) }
        try launch(locking: false)
        guard row.waitForExistence(timeout: 40) else { throw nothing("switcher", "no chat row") }
        pause(2)
        let open = try detailInTheSwitcher("switcher")
        app.terminate()
        guard open >= 0.01 else { throw nothing("switcher", "with the lock off only \(percent(open)) of the card differs, so the reading can't see words") }

        try launch(locking: true)
        try waitForLock("switcher", asked: 1)
        try unlock("switcher")
        guard row.waitForExistence(timeout: 40) else { throw nothing("switcher", "no chat row with the lock on") }
        pause(2)
        let covered = try detailInTheSwitcher("switcher")
        app.terminate()
        let result = "\(percent(open)) of the card differs with the lock off, \(percent(covered)) with it on"
        guard covered <= open / 5 else { throw fail("switcher", result) }
        say("switcher", "PASS", result)
    }
}
