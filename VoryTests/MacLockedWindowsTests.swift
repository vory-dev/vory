#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// The app's lock and the windows beside the main one: sheets, questions, panels. The windows are the test's own, off every
/// display and never key, and the lock has the test's person in the system's place. A key is an event made here and handed to the
/// test's own window, never to the system.
@MainActor @Suite struct MacLockedWindowsTests {
    /// A window that stays where it's put: AppKit moves a titled window onto a display, as it's made or ordered in, and a
    /// borderless one it leaves off every display. It can still be the key and main one, as a titled one can.
    private final class OffScreenWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }
    /// A window that landed on a display: when and where, and whether it or the app was in front then.
    private struct Landing {
        weak var window: NSWindow?
        let when: String, place: String, at: ContinuousClock.Instant, front: String
    }
    /// Each test's windows that landed on a display, by the test's name, in order. Counted and said at the test's end, never a
    /// stop: the window stays where AppKit put it, and the test goes on.
    private static var landed: [String: [Landing]] = [:]
    private static var testName: String { Test.current?.name ?? "unnamed" }
    private static func place(_ w: NSWindow) -> String { "\(w.title.isEmpty ? "untitled" : w.title) at \(NSStringFromRect(w.frame))" }
    private static func front(_ w: NSWindow?) -> String { "key=\(w?.isKeyWindow ?? false) main=\(w?.isMainWindow ?? false) active=\(NSApp.isActive)" }
    /// One line to standard error, a single write, so the run's log has it.
    private static func say(_ line: String) {
        try? FileHandle.standardError.write(contentsOf: Data(("LOCK-WINDOWS " + line + "\n").utf8))
    }
    /// Right after a window is made, ordered in or begun as a sheet: one that's on a display is counted, with where it landed.
    static func offScreenNow(_ w: NSWindow, _ when: String) {
        guard NSScreen.screens.contains(where: { $0.frame.intersects(w.frame) }) else { return }
        landed[testName, default: []].append(Landing(window: w, when: when, place: place(w), at: .now, front: front(w)))
    }
    /// The main window, what's open beside it, and the lock.
    @MainActor private final class Desk {
        let main: NSWindow, lock: AppLock, person: LocksPerson
        var open: [NSWindow], spared: NSWindow?, mainIsGone = false
        /// Off, so that no window here is ever made the key one.
        var isActive = false
        private(set) var windows: LockedWindows!

        init() async throws {
            main = try Desk.window("Disk cleanup")
            (lock, person) = try await LocksPerson.openLock([.yes, .yes, .yes])
            open = [main]
            windows = LockedWindows(lock: lock, windows: { [unowned self] in open }, kind: { [unowned self] w in
                w === main && !mainIsGone ? .main : w === spared ? .spared : .other
            }, isActive: { [unowned self] in isActive }, content: { NSView() })   // The lock's own page would ask for the unlock by itself.
            main.orderBack(nil)
            MacLockedWindowsTests.offScreenNow(main, "as it was ordered in")
        }

        static func window(_ title: String = "") throws -> NSWindow {
            let w = OffScreenWindow(contentRect: NSRect(x: -6000, y: -6000, width: 480, height: 360), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.title = title
            MacLockedWindowsTests.offScreenNow(w, "as it was made")
            return w
        }
        /// A sheet with one field, the cursor in it.
        func sheet(_ words: String = "", on parent: NSWindow? = nil) throws -> (window: NSWindow, field: NSTextField) {
            let w = try Desk.window(), field = NSTextField(frame: NSRect(x: 20, y: 20, width: 300, height: 24))
            field.stringValue = words
            w.contentView?.addSubview(field)
            (parent ?? main).beginSheet(w) { _ in }
            MacLockedWindowsTests.offScreenNow(w, "as it was ordered in")
            open.append(w)
            try #require(w.makeFirstResponder(field) && field.currentEditor() != nil)
            return (w, field)
        }
        func shut() throws {
            lock.didEnterBackground(at: .now - .seconds(60))
            lock.willEnterForeground()
            try #require(lock.isLocked)
            windows.update()
        }
        func unlock() async throws {
            await lock.unlock()
            try #require(!lock.isLocked)
            windows.update()
        }
        /// The key as AppKit hands it out: past the lock first, then to its window, as a key equivalent first (a default button's
        /// Return) and as a key only if nothing there takes it.
        func press(_ characters: String, _ code: UInt16, in window: NSWindow, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try #require(event.window === window)
            if let on = windows.hand(event), let to = on.window, !to.performKeyEquivalent(with: on) { to.sendEvent(on) }
        }
        func close() {
            MacLockedWindowsTests.offScreen(open + [main, windows.page])
            windows.stop()
            for w in open.reversed() where w !== main { if let parent = w.sheetParent { parent.endSheet(w) }; w.close() }
            main.close()
        }
    }
    /// At the end of a test, just before its own close orders its windows out: its count of windows that landed on a display, and
    /// of those still on one, each with where it is and whether it or the app was in front. A landed window's seconds run from its
    /// landing to here. Said for every test that calls it, a count of 0 included.
    static func offScreen(_ windows: [NSWindow?]) {
        let screens = NSScreen.screens.map(\.frame), name = testName, came = landed.removeValue(forKey: name) ?? [], now = ContinuousClock.now
        let atEnd = windows.compactMap { $0 }.filter { w in screens.contains { $0.intersects(w.frame) } }
        say("\(name): \(came.count) came on screen, \(atEnd.count) on screen at the end")
        for l in came {
            let ms = Int((now - l.at) / .milliseconds(1))
            say("\(name):   came \(l.when): \(l.place) \(l.front); \(ms) ms to the end; at the end \(l.window.map(place) ?? "gone") \(front(l.window))")
        }
        for w in atEnd { say("\(name):   at the end \(place(w)) \(front(w))") }
    }
    private func hidden(_ w: NSWindow) -> Bool { w.alphaValue == 0 && w.ignoresMouseEvents && w.isAccessibilityHidden() }
    private func shown(_ w: NSWindow) -> Bool { w.alphaValue == 1 && !w.ignoresMouseEvents && !w.isAccessibilityHidden() }
    /// Up to two seconds for something that comes a turn later.
    private func comes(_ what: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    /// With the question up, Return is Delete.
    @Test func returnAnswersNoQuestionBehindTheLock() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let question = NSAlert()
        question.messageText = "Delete this chat?"
        question.addButton(withTitle: "Delete")
        question.addButton(withTitle: "Cancel")
        var answer: NSApplication.ModalResponse?
        question.beginSheetModal(for: desk.main) { answer = $0 }
        Self.offScreenNow(question.window, "as it was ordered in")
        desk.open.append(question.window)
        try desk.shut()
        #expect(hidden(question.window), "the question can be read")
        try desk.press("\r", 36, in: question.window)
        #expect(answer == nil, "answered behind the lock")
        try #require(desk.main.attachedSheet === question.window, "the question is gone")
        // The same key, once it's open, so the first one did have somewhere to go.
        try await desk.unlock()
        try desk.press("\r", 36, in: question.window)
        #expect(answer == .alertFirstButtonReturn, "Return isn't Delete here, so the first check says nothing")
    }

    @Test func aSheetKeepsItsWordsAndItsCursorOutOfSight() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, field) = try desk.sheet("two bags")
        field.currentEditor()?.selectedRange = NSRange(location: 3, length: 0)
        try desk.shut()
        #expect(hidden(sheet), "its words can be read")
        try desk.press("x", 7, in: sheet)
        #expect(field.currentEditor()?.string == "two bags", "a letter went into the sheet")
        try await desk.unlock()
        #expect(shown(sheet) && desk.main.attachedSheet === sheet)
        #expect(field.currentEditor()?.string == "two bags" && field.currentEditor()?.selectedRange == NSRange(location: 3, length: 0))
        try desk.press("x", 7, in: sheet)
        #expect(field.currentEditor()?.string == "twox bags", "the key doesn't reach the field, so the check above says nothing")
    }

    @Test func aSheetOnASheetAndOneThatComesUpLaterAreHiddenToo() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let first = try desk.sheet("one").window, second = try desk.sheet("two", on: first).window
        try desk.shut()
        #expect(hidden(first) && hidden(second))
        let late = try Desk.window()
        late.orderBack(nil)
        Self.offScreenNow(late, "as it was ordered in")
        desk.open.append(late)
        desk.windows.look()
        #expect(hidden(late), "one that came up at the lock can be read")
        try await desk.unlock()
        #expect(shown(first) && shown(second) && shown(late))
    }

    @Test func aWindowGivenItsOpacityBackIsHiddenAtOnce() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one")
        try desk.shut()
        sheet.alphaValue = 1
        #expect(sheet.alphaValue == 0, "in sight behind the lock")
        sheet.ignoresMouseEvents = false
        desk.windows.look()
        #expect(hidden(sheet))
        // Not any more once it's open.
        try await desk.unlock()
        sheet.alphaValue = 0.5
        #expect(sheet.alphaValue == 0.5)
    }

    // MARK: The way back

    /// Nothing is on record for it: it came up by itself while locked, hidden already.
    @Test func aHiddenWindowWithoutARecordComesBack() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let before = try Desk.window()
        before.alphaValue = 0
        desk.open.append(before)
        try desk.shut()
        let stray = try Desk.window()
        stray.alphaValue = 0
        stray.ignoresMouseEvents = true
        stray.setAccessibilityHidden(true)
        desk.open.append(stray)
        try await desk.unlock()
        #expect(shown(stray), "left out of sight")
        #expect(before.alphaValue == 0, "one that Vory had hidden itself came up")
    }

    @Test func withTheMainWindowGoneTheOthersComeBack() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let other = try Desk.window("Other")
        other.orderBack(nil)
        Self.offScreenNow(other, "as it was ordered in")
        desk.open.append(other)
        try desk.shut()
        try #require(desk.windows.page != nil, "no lock's window")
        desk.mainIsGone = true
        desk.open.removeAll { $0 === desk.main }
        desk.main.orderOut(nil)
        desk.windows.look()
        #expect(hidden(other) && desk.windows.page == nil)
        try await desk.unlock()
        #expect(shown(other))
        desk.open.append(desk.main)
    }

    /// Unlocked while AppKit still moves a sheet's opacity: it isn't left half way.
    @Test func aSheetOnItsWayInIsWholeAfterTheLock() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one")
        sheet.alphaValue = 0.4
        try desk.shut()
        #expect(hidden(sheet))
        try await desk.unlock()
        #expect(shown(sheet), "left at \(sheet.alphaValue)")
    }

    @Test func lockedTwiceInARowTheWindowsComeBack() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, field) = try desk.sheet("one")
        for _ in 0..<2 {
            try desk.shut()
            desk.windows.update()
            #expect(hidden(sheet) && desk.windows.page != nil)
            try await desk.unlock()
            desk.windows.update()
            #expect(shown(sheet) && desk.windows.page == nil)
        }
        #expect(field.currentEditor()?.string == "one")
    }

    @Test func aSheetThatClosesAtTheLockStaysClosed() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one")
        try desk.shut()
        try #require(hidden(sheet))
        desk.main.endSheet(sheet)
        sheet.orderOut(nil)
        desk.open.removeAll { $0 === sheet }
        desk.windows.look()
        try await desk.unlock()
        #expect(!sheet.isVisible && desk.main.attachedSheet == nil)
        #expect(shown(desk.main) && desk.windows.page == nil)
    }

    // MARK: The lock's own window

    @Test func theLocksWindowStandsOverTheMainOneAndTakesTheKeys() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one"), voice = try Desk.window("Voice Mode")
        desk.open.append(voice)
        desk.spared = voice
        #expect(desk.windows.page == nil && !desk.windows.takesTheKeys(from: sheet))
        try desk.shut()
        let page = try #require(desk.windows.page, "no lock's window")
        // All of it below the title bar, whose buttons still work (the test's window has none, so that's all of it).
        #expect(page.parent === desk.main && page.frame == desk.main.convertToScreen(desk.main.contentLayoutRect) && page.canBecomeKey)
        #expect(shown(voice) && shown(desk.main) && shown(page))
        // No turn of the main queue from here until it's off again.
        desk.isActive = true
        #expect(desk.windows.takesTheKeys(from: sheet) && desk.windows.takesTheKeys(from: desk.main))
        #expect(!desk.windows.takesTheKeys(from: page) && !desk.windows.takesTheKeys(from: voice))
        // Another app in front has the keys, or the system's question does.
        desk.isActive = false
        #expect(!desk.windows.takesTheKeys(from: sheet))
        try await desk.unlock()
        #expect(desk.windows.page == nil && page.parent == nil && !page.isVisible)
    }

    /// Who gets a key is asked by its window. Quit and Hide go to the menu bar past any window: not pressed here.
    @Test func aKeyGoesOnlyToTheLocksWindowAndToVoiceModes() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one"), voice = try Desk.window("Voice Mode")
        voice.orderBack(nil)
        Self.offScreenNow(voice, "as it was ordered in")
        desk.open.append(voice)
        desk.spared = voice
        func passes(_ window: NSWindow?) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                                                      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            try #require(event.window === window, "the key isn't for that window")
            return desk.windows.hand(event) === event
        }
        #expect(try passes(sheet) && passes(desk.main) && passes(nil))
        try desk.shut()
        #expect(try passes(desk.windows.page) && passes(voice), "Unlock or End gets no key")
        #expect(try !passes(sheet) && !passes(desk.main) && !passes(nil), "a key behind the lock")
        try await desk.unlock()
        #expect(try passes(sheet) && passes(desk.main))
    }

    @Test func theMainWindowsTitleNamesNothing() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        desk.main.subtitle = "with Writer"
        try desk.shut()
        #expect(desk.main.title == "Vory" && desk.main.subtitle.isEmpty, "\(desk.main.title), \(desk.main.subtitle)")
        // The page behind has changed its mind.
        desk.main.title = "Writer"
        desk.main.subtitle = "three chats"
        #expect(desk.main.title == "Vory" && desk.main.subtitle.isEmpty, "\(desk.main.title), \(desk.main.subtitle)")
        try await desk.unlock()
        #expect(desk.main.title == "Writer" && desk.main.subtitle == "three chats")
        // One that takes its second line away while it's locked doesn't get the old one back.
        try desk.shut()
        desk.main.subtitle = ""
        try await desk.unlock()
        #expect(desk.main.title == "Writer" && desk.main.subtitle.isEmpty)
    }

    /// Tab, with no key pressed: from the lock's real page the next key view is always in the lock's window, never in the main
    /// one. The page asks once as it comes up, and the no keeps it locked.
    @Test func tabStaysInTheLocksWindow() async throws {
        // Tab goes to a button only with Keyboard Navigation on.
        guard NSApp.isFullKeyboardAccessEnabled else {
            Issue.record("NOT TESTED: Keyboard Navigation is off in this host, so Tab goes to no button")
            return
        }
        let (lock, person) = try await LocksPerson.openLock()
        let main = try Desk.window("Disk cleanup"), field = NSTextField(frame: NSRect(x: 20, y: 20, width: 300, height: 24))
        main.contentView?.addSubview(field)
        main.orderBack(nil)
        Self.offScreenNow(main, "as it was ordered in")
        let windows = LockedWindows(lock: lock, windows: { [main] }, kind: { $0 === main ? .main : .other }, isActive: { false })
        defer {
            Self.offScreen([main, windows.page])
            windows.stop()
            main.close()
        }
        lock.didEnterBackground(at: .now - .seconds(60))
        lock.willEnterForeground()
        try #require(lock.isLocked)
        windows.update()
        let page = try #require(windows.page, "no lock's window")
        let asked = try await comes { person.asked == 2 }
        try #require(asked && lock.isLocked, "the lock's page didn't come up and ask")
        let before = main.firstResponder
        var reached: [NSView] = []
        for _ in 0..<4 {
            page.selectNextKeyView(nil)
            if let view = PageFocus.holder(of: page.firstResponder) { reached.append(view) }
        }
        #expect(!reached.isEmpty, "Tab got to nothing in the lock's window")
        #expect(reached.allSatisfy { $0.window === page }, "Tab left the lock's window")
        #expect(main.firstResponder === before && PageFocus.holder(of: main.firstResponder) !== field, "Tab got into the main window")
    }

    // MARK: The first screen and the Keychain's page

    /// Every element's words that accessibility is given, down the tree. An element that answers the calls without saying it
    /// conforms is asked them by name, each nil when it doesn't answer.
    private func words(in element: Any, depth: Int = 0) -> [String] {
        guard depth < 60 else { return [] }
        let label: String?, title: String?, value: Any?, children: [Any]?
        if let e = element as? NSAccessibilityProtocol {
            (label, title, value, children) = (e.accessibilityLabel(), e.accessibilityTitle(), e.accessibilityValue(), e.accessibilityChildren())
        } else {
            let o = element as AnyObject
            label = o.accessibilityLabel?() ?? nil
            title = o.accessibilityTitle?() ?? nil
            value = o.accessibilityValue?() ?? nil
            children = o.accessibilityChildren?() ?? nil
        }
        let own = [label, title, value as? String].compactMap { $0 }.filter { !$0.isEmpty }
        return own + (children ?? []).flatMap { words(in: $0, depth: depth + 1) }
    }

    /// The main window's own view, in a window off every display that's never key, with no gateway saved. `marker` is read with
    /// the lock open, nothing of what was read is read while it's locked, and it's read again after the unlock.
    private func screen(unreadable: Bool, marker: String) async throws {
        let (lock, person) = try await LocksPerson.openLock([.yes]), domain = "dev.vory.tests.lockedscreens." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true, unreadable: unreadable)
        let model = AppModel(store: store, lock: lock), opens = MacWindow.openMain
        defer { MacWindow.openMain = opens }
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 900, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MacRootView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer {
            Self.offScreen([window])
            window.close()
            window.contentView = nil
        }
        let seen = try await comes { words(in: host).contains { $0.contains(marker) } }
        try #require(seen, "NOT TESTED: accessibility gives no \(marker) with the lock open")
        let open = Set(words(in: host))
        lock.didEnterBackground(at: .now - .seconds(60))
        lock.willEnterForeground()
        try #require(lock.isLocked)
        let gone = try await comes { Set(words(in: host)).isDisjoint(with: open) }
        #expect(gone, "read behind the lock: \(Set(words(in: host)).intersection(open).sorted())")
        #expect(person.asked == 1, "the main window's view asked")
        await lock.unlock()
        try #require(!lock.isLocked)
        let back = try await comes { words(in: host).contains { $0.contains(marker) } }
        #expect(back, "not read again after the unlock")
    }

    @Test func theKeychainsPageIsNotReadBehindTheLock() async throws {
        try await screen(unreadable: true, marker: "Waiting for the Keychain")
    }

    @Test func theFirstScreenIsNotReadBehindTheLock() async throws {
        try await screen(unreadable: false, marker: "Get Started")
    }

    /// Which keys go to the menu bar past every window. Only the rule: pressed, they would quit or hide the test's own host.
    @Test func onlyQuitAndHideGoToTheMenuBar() throws {
        func goes(_ key: String, _ modifiers: NSEvent.ModifierFlags) throws -> Bool {
            LockedWindows.isQuitOrHide(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                                                     characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)))
        }
        #expect(try goes("q", .command) && goes("h", .command) && goes("h", [.command, .option]) && goes("Q", [.command, .capsLock]))
        #expect(try !goes("q", []) && !goes("h", .option) && !goes("w", .command) && !goes("c", .command) && !goes("d", [.command, .shift]) && !goes("\r", .command))
    }

    /// With the lock off in Settings, or open, nothing of it exists.
    @Test func withoutTheLockNothingIsTouched() async throws {
        let desk = try await Desk()
        defer { desk.close() }
        let (sheet, _) = try desk.sheet("one")
        desk.lock.isEnabled = false
        desk.lock.didEnterBackground(at: .now - .seconds(60))
        desk.lock.willEnterForeground()
        desk.windows.update()
        desk.windows.look()
        #expect(shown(sheet) && desk.main.title == "Disk cleanup" && desk.windows.page == nil)
        sheet.alphaValue = 0.75
        #expect(sheet.alphaValue == 0.75)
    }

    // MARK: The sign-in a restore owes

    /// Up already, the sheet stays, and its window goes out of sight like any other. Not up yet, it waits.
    @Test func theSignInSheetStaysIfItsUpAndWaitsIfItIsnt() {
        #expect(LockedWindows.asksForSignIn(isUp: true, owed: true, locked: true, another: false), "closed at the lock, with what was typed")
        #expect(!LockedWindows.asksForSignIn(isUp: false, owed: true, locked: true, another: false), "opened over the lock")
        #expect(LockedWindows.asksForSignIn(isUp: false, owed: true, locked: false, another: false))
        for locked in [true, false] {
            #expect(!LockedWindows.asksForSignIn(isUp: true, owed: false, locked: locked, another: false), "signed in, and still up")
            #expect(!LockedWindows.asksForSignIn(isUp: false, owed: true, locked: locked, another: true), "over another sheet")
        }
    }
}
#endif
