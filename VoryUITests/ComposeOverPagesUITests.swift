import CoreGraphics
import UIKit
import XCTest

/// Starting a chat from the New Message sheet on Settings (root control, one plain page deep on
/// About, and two plain pages deep on Acknowledgements), then going Back to confirm the pages
/// underneath stay in place and Back returns through them in order.
///
/// Covers:
/// - Control at depth 0 (Settings -> chat -> Back to Settings), by button and by left-edge swipe.
/// - One plain page deep (Settings -> About), Back by button and by left-edge swipe.
/// - Two plain pages deep (Settings -> About -> Acknowledgements), Back by button and by swipe.
/// - `/new` typed inside the sheet's chat one page deep (first message disappears, empty-thread
///   prompt appears, and one Back returns straight to About).
/// - Cancelled half-swipe from About toward Settings before opening New Message (Back returns to About).
///
/// On non-Duo iPhones, the New Chat circle (`chats.new`) stays on screen in the tab bar on pushed
/// Settings pages, and pressing and holding it opens New Message. On the closed Duo, the strip's
/// New Chat item lives only on each tab's root view and is absent on pushed pages, so the test
/// logs that fact and opens New Message via Command-N (`HardwareKeys`, which invokes the Duo's
/// compose sheet over the current tab).
///
/// Every line starts with "STEP67 <step> <PASS|FAIL|NOT TESTED|READ>". NOT TESTED is a step with
/// nothing to judge and fails the test. FAIL with the fixed phrases is emitted only when Back
/// lands on an earlier page of Settings' stack; any unresponsive Back or unexpected page is
/// reported as NOT TESTED. No screenshots are captured or attached.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set (the mock gateway). HERMES_E2E_BUNDLE
/// names the copy of the app to drive.
@MainActor
final class ComposeOverPagesUITests: XCTestCase {
    private var app: XCUIApplication!

    private struct Stop: Error, CustomStringConvertible { let description: String }

    // MARK: Reporting & timing

    private func say(_ step: String, _ word: String, _ what: String) {
        print("STEP67 \(step) \(word) \(what)")
    }

    private func fail(_ step: String, _ why: String) -> Stop {
        say(step, "FAIL", why)
        return Stop(description: "\(step) FAIL: \(why)")
    }

    private func nothing(_ step: String, _ why: String) -> Stop {
        say(step, "NOT TESTED", why)
        return Stop(description: "\(step) NOT TESTED: \(why)")
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.2)
        }
        return condition()
    }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let el = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                return el
            }
            pause(0.2)
        } while Date() < end
        return nil
    }

    /// Scrolls the current list up until an element matching `query` is hittable and clear of the
    /// bottom tab bar, falling back to any hittable match if the list is already at its foot.
    private func scrolledTo(_ query: XCUIElementQuery, swipes: Int = 10) -> XCUIElement? {
        let limitY = app.windows.firstMatch.frame.maxY - 105
        func clearMatch() -> XCUIElement? {
            query.allElementsBoundByIndex.first { $0.exists && $0.isHittable && $0.frame.midY < limitY }
        }
        if let el = clearMatch() { return el }
        for _ in 0..<swipes {
            app.swipeUp(velocity: .slow)
            pause(0.5)
            if let el = clearMatch() { return el }
        }
        return hittable(query, timeout: 1.5)
    }

    // MARK: App launch & page reading

    private var bundle: String {
        ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"]
            .flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo"
    }

    /// `popProbe` adds the app's own readout of the swipe back (`debug.popprobe`), for the tests that swipe.
    private func launchOnSettings(_ step: String, popProbe: Bool = false) throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HERMES_E2E_URL"], let token = env["HERMES_E2E_TOKEN"],
              !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("NOT TESTED: an iPhone's test")
        }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = [
            "-vory-demo-gateway", url, token, "Workshop",
            "-companionPromptShown", "YES",
            "-launchTab", "settings",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
        ] + (popProbe ? ["-vory-pop-probe"] : [])
        app.launch()

        guard waitUntil(15, { self.app.windows.firstMatch.exists && self.app.windows.firstMatch.frame.width > 0 }) else {
            throw nothing(step, "the app window didn't appear")
        }
        let win = app.windows.firstMatch.frame
        say(step, "READ", "window \(Int(win.width))x\(Int(win.height))")

        if !waitUntil(10, { self.frontPage() == "Settings" }) {
            if let tab = app.appTab("settings", title: "Settings", timeout: 10), tab.isHittable {
                tab.tap()
            }
            guard waitUntil(15, { self.frontPage() == "Settings" }) else {
                throw nothing(step, "Settings didn't come up (front: '\(frontPage())')")
            }
        }

        let rootCompose = byID("chats.new")
        guard waitUntil(40, { rootCompose.exists && rootCompose.isEnabled }) else {
            throw nothing(step, "gateway didn't connect (chats.new exists=\(rootCompose.exists) enabled=\(rootCompose.exists && rootCompose.isEnabled))")
        }
        pause(1.0)
    }

    private var isChatInFront: Bool {
        byID("chat.dock").exists
    }

    private var isAcknowledgementsInFront: Bool {
        app.staticTexts["Open-source code inside Vory, and the license each comes under."].firstMatch.exists
    }

    private var isAboutInFront: Bool {
        byID("about.acknowledgements").exists
            || byID("about.source").exists
            || byID("about.website").exists
            || app.staticTexts["Version, the Vory cloud, and what is installed."].firstMatch.exists
    }

    private var isSettingsInFront: Bool {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'settings.row.'"))
            .firstMatch.exists
    }

    private var isEmptyThreadPromptVisible: Bool {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Say something to")).firstMatch.exists
    }

    private func isMessageVisible(_ text: String) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }

    /// Identifies the page currently in front by its own unique identifier or description, falling
    /// back to the front navigation bar or visible text so READ lines always report what appeared.
    private func frontPage() -> String {
        if isChatInFront { return "Chat" }
        if isAcknowledgementsInFront { return "Acknowledgements" }
        if isAboutInFront { return "About" }
        if isSettingsInFront { return "Settings" }
        if byID("chats.view").exists { return "Chats" }
        let navBar = app.navigationBars.firstMatch
        if navBar.exists, !navBar.identifier.isEmpty { return navBar.identifier }
        if let heading = app.staticTexts.allElementsBoundByIndex.first(where: {
            $0.exists && !$0.label.isEmpty && $0.frame.height > 1
        }) {
            return String(heading.label.prefix(60))
        }
        return "unknown"
    }

    /// Reads the page standing behind the New Message sheet if the accessibility tree exposes it.
    private func pageUnderSheet() -> String {
        if isChatInFront { return "Chat" }
        if isAcknowledgementsInFront { return "Acknowledgements" }
        if isAboutInFront { return "About" }
        if isSettingsInFront { return "Settings" }
        if byID("chats.view").exists { return "Chats" }
        return "unreadable under sheet"
    }

    /// Requires two equal reads of `frontPage()` spaced 0.5 s apart (retrying up to `attempts`
    /// times) so a mid-transition read is never judged.
    private func settledFrontPage(_ step: String, after label: String, attempts: Int = 6) throws -> String {
        var first = frontPage()
        for _ in 0..<attempts {
            pause(0.5)
            let second = frontPage()
            if first == second { return second }
            first = second
        }
        throw nothing(step, "page didn't settle after \(label) (last read: '\(first)')")
    }

    // MARK: Navigation steps

    private func openAbout(_ step: String) throws {
        // About is on Settings (SettingsPages.swift:64): one level in when More is the tab.
        guard app.goToPage(with: "about") else { throw nothing(step, "couldn't reach Settings from More") }
        let query = app.descendants(matching: .any).matching(identifier: "settings.row.about")
        guard let row = scrolledTo(query) else {
            throw nothing(step, "no About row on Settings")
        }
        row.tap()
        guard waitUntil(10, { self.frontPage() == "About" }),
              app.appBack(timeout: 5) != nil else {
            throw nothing(step, "About didn't open (front: '\(frontPage())')")
        }
        pause(0.6)
    }

    private func openAcknowledgements(_ step: String) throws {
        let query = app.descendants(matching: .any).matching(identifier: "about.acknowledgements")
        guard let row = scrolledTo(query) else {
            throw nothing(step, "no Acknowledgements row on About")
        }
        row.tap()
        guard waitUntil(10, { self.frontPage() == "Acknowledgements" }),
              app.appBack(timeout: 5) != nil else {
            throw nothing(step, "Acknowledgements didn't open (front: '\(frontPage())')")
        }
        pause(0.6)
    }

    private func openNewMessageAndStartChat(_ step: String, expectedUnder: String, message: String) throws {
        let close = byID("newchat.close")
        let msgField = app.textViews.matching(identifier: "newchat.text").firstMatch
        let compose = byID("chats.new")
        let bar = app.barRead(timeout: 2)

        var onStrip = false
        if case .strip = bar { onStrip = true }

        if !onStrip || expectedUnder == "Settings",
           compose.waitForExistence(timeout: 2),
           waitUntil(3, { compose.exists && compose.isEnabled && compose.isHittable }) {
            switch bar {
            case .own:
                say(step, "READ", "opening New Message via chats.new hold (\(bar.readout))")
                compose.press(forDuration: 1.0)
            case .strip, .system, .none:
                if case .system = bar, !onStrip, !DuoTestHelpers.isOpenDuo(app) {
                    // Off the Duo a tap starts a blank chat in Chats (DuoTabView.swift:358-362); the sheet over the page is the
                    // menu's "New chat with options..." (:966-970), and the menu opens on a hold (:999-1001).
                    say(step, "READ", "opening New Message via chats.new menu, New chat with options (\(bar.readout))")
                    compose.press(forDuration: 1.0)
                    let options = app.buttons["New chat with options\u{2026}"].firstMatch
                    guard options.waitForExistence(timeout: 5) else { throw nothing(step, "chats.new's menu has no New chat with options") }
                    options.tap()
                } else {
                    say(step, "READ", "opening New Message via chats.new tap (\(bar.readout))")
                    compose.tap()
                }
            }
            guard waitUntil(15, { close.exists && msgField.exists }) else {
                throw nothing(step, "New Message didn't open from chats.new")
            }
        } else {
            // On the closed Duo, DuoComposeToolbarButton lives only on each tab's root navigation
            // item and is absent on pushed pages; HardwareKeys Command-N is the keyboard shortcut
            // that opens New Message over the current tab.
            say(step, "READ", "chats.new absent on pushed page (\(bar.readout)); opening New Message via Command-N")
            app.typeKey("n", modifierFlags: .command)
            guard waitUntil(15, { close.exists && msgField.exists }) else {
                throw nothing(step, "New Message didn't open (chats.new absent and Command-N did not present the sheet)")
            }
        }

        // Check what stands behind the sheet before typing, so a hold release that also fired
        // the button's tap action (switching to Chats) is caught as NOT TESTED.
        let under = pageUnderSheet()
        say(step, "READ", "under New Message sheet: page='\(under)' (expected '\(expectedUnder)')")
        if under == "Chats" || under == "Chat" {
            throw nothing(step, "page under New Message sheet switched to '\(under)' instead of '\(expectedUnder)'")
        }

        // If no bot is pre-selected (mode: .options on non-Duo iPhones), choose the mock's default bot.
        let botNameField = app.textFields
            .matching(NSPredicate(format: "label == 'Bot name' OR placeholderValue == 'Bot name'"))
            .firstMatch
        if botNameField.exists {
            let botCard = hittable(
                app.staticTexts.matching(NSPredicate(format: "label ==[c] 'default'")),
                timeout: 8
            ) ?? hittable(
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Default' AND NOT (label CONTAINS[c] 'to remove')")),
                timeout: 3
            )
            guard let botCard else {
                throw nothing(step, "no Default bot card in New Message")
            }
            botCard.tap()
            guard waitUntil(5, { !botNameField.exists }) else {
                throw nothing(step, "tapping Default didn't select the bot in New Message")
            }
            pause(0.4)
        }

        guard waitUntil(5, { msgField.exists && msgField.isHittable }) else {
            throw nothing(step, "message field isn't hittable in New Message")
        }
        msgField.tap()
        msgField.typeText(message)

        let send = byID("newchat.send")
        guard waitUntil(5, { send.exists && send.isEnabled && send.isHittable }) else {
            throw nothing(step, "Send button isn't enabled in New Message")
        }
        send.tap()

        guard waitUntil(15, { !close.exists }) else {
            throw nothing(step, "New Message didn't dismiss after Send")
        }
        guard waitUntil(25, { self.isChatInFront }) else {
            throw nothing(step, "the chat didn't come up after Send (front: '\(frontPage())')")
        }
        pause(1.0)
    }

    private func focusComposerField(timeout: TimeInterval = 20) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        let query = app.textViews.matching(identifier: "composer.text")
        while Date() < deadline {
            let remaining = max(1, deadline.timeIntervalSinceNow)
            let field = app.focusComposer(timeout: min(remaining, 10))
            if field.exists && field.isHittable { return field }
            let settle = min(max(0.5, deadline.timeIntervalSinceNow), 5)
            if let ready = hittable(query, timeout: settle) { return ready }
        }
        return nil
    }

    /// What the composer says now, looked up again by its identifier on every call.
    private func composerText() -> String? {
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        guard field.exists else { return nil }
        return (field.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum BackMethod {
        case button
        case leftEdgeSwipe
    }

    private func goBack(_ step: String, number: Int, method: BackMethod) throws {
        switch method {
        case .button:
            guard let back = app.appBack(timeout: 8),
                  waitUntil(5, { back.exists && back.isHittable }) else {
                throw nothing(step, "no hittable Back button before Back \(number)")
            }
            back.tap()
        case .leftEdgeSwipe:
            if number == 1 { readPopProbe(step) }
            edgeSwipe(to: 0.8)
        }
    }

    /// A slow drag from the screen's left edge to `share` of its width, held before it's let go: past the middle it
    /// goes back, let go early it leaves the page where it was. The same drag as in `PushedPageBackUITests`.
    private func edgeSwipe(to share: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: share, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(1.5)
    }

    /// Prints what the app says about the swipe back right before it's tried. Judges nothing.
    private func readPopProbe(_ step: String) {
        let probe = byID("debug.popprobe")
        let label = probe.waitForExistence(timeout: 5) ? probe.label : "not there"
        say(step, "READ", "pop probe before the swipe: \(label)")
    }

    /// Performs Back 1 from the chat and judges the settled page strictly:
    /// - Chat still in front (or wait timed out) -> NOT TESTED ("Back 1 didn't leave the chat").
    /// - Wanted page (`openedOn`) -> returns cleanly.
    /// - An earlier page on Settings' stack (`earlierPages`) -> FAIL by the fixed words.
    /// - Any other page (including `Chats` or `unknown`) -> NOT TESTED naming the page found.
    private func performAndJudgeBack1(
        _ step: String,
        method: BackMethod,
        openedOn: String,
        earlierPages: [String]
    ) throws -> String {
        try goBack(step, number: 1, method: method)
        let leftChat = waitUntil(10, { !self.isChatInFront })
        let afterBack1 = try settledFrontPage(step, after: "Back 1")
        say(step, "READ", "after Back 1: page='\(afterBack1)' left=\(leftChat)")
        guard leftChat && afterBack1 != "Chat" else {
            throw nothing(step, "Back 1 didn't leave the chat (front: '\(afterBack1)')")
        }
        if afterBack1 == openedOn {
            return afterBack1
        }
        if earlierPages.contains(afterBack1) {
            throw fail(step, "Back didn't lead to the page New Message was opened on (found '\(afterBack1)', wanted '\(openedOn)')")
        }
        throw nothing(step, "Back 1 landed on unexpected page '\(afterBack1)' instead of '\(openedOn)'")
    }

    /// Performs Back 2 from `openedOn` to `pageBefore` and judges strictly:
    /// - Still on `openedOn` (or wait timed out) -> NOT TESTED ("Back 2 didn't leave the page").
    /// - Wanted page (`pageBefore`) -> returns cleanly.
    /// - An earlier page on Settings' stack (`earlierPages`) -> FAIL by the fixed words.
    /// - Any other page -> NOT TESTED naming the page found.
    private func performAndJudgeBack2(
        _ step: String,
        method: BackMethod,
        openedOn: String,
        pageBefore: String,
        earlierPages: [String]
    ) throws -> String {
        try goBack(step, number: 2, method: method)
        let leftPage = waitUntil(10, { self.frontPage() != openedOn })
        let afterBack2 = try settledFrontPage(step, after: "Back 2")
        say(step, "READ", "after Back 2: page='\(afterBack2)' left=\(leftPage)")
        guard leftPage && afterBack2 != openedOn else {
            throw nothing(step, "Back 2 didn't leave the page (front: '\(afterBack2)')")
        }
        if afterBack2 == pageBefore {
            return afterBack2
        }
        if earlierPages.contains(afterBack2) {
            throw fail(step, "one more Back didn't lead to the page before (found '\(afterBack2)', wanted '\(pageBefore)')")
        }
        throw nothing(step, "Back 2 landed on unexpected page '\(afterBack2)' instead of '\(pageBefore)'")
    }

    private func runFlow(
        step: String,
        twoDeep: Bool,
        method: BackMethod,
        message: String
    ) throws {
        try launchOnSettings(step, popProbe: method == .leftEdgeSwipe)
        try openAbout(step)
        if twoDeep {
            try openAcknowledgements(step)
        }

        let openedOn = twoDeep ? "Acknowledgements" : "About"
        let pageBefore = twoDeep ? "About" : "Settings"
        let back1Earlier = twoDeep ? ["About", "Settings"] : ["Settings"]
        let back2Earlier = twoDeep ? ["Settings"] : []

        let beforeCompose = frontPage()
        say(step, "READ", "before New Message: page='\(beforeCompose)'")
        guard beforeCompose == openedOn else {
            throw nothing(step, "expected '\(openedOn)' in front before New Message, found '\(beforeCompose)'")
        }

        try openNewMessageAndStartChat(step, expectedUnder: openedOn, message: message)

        let afterBack1 = try performAndJudgeBack1(step, method: method, openedOn: openedOn, earlierPages: back1Earlier)
        let afterBack2 = try performAndJudgeBack2(
            step,
            method: method,
            openedOn: openedOn,
            pageBefore: pageBefore,
            earlierPages: back2Earlier
        )

        say(step, "PASS", "Back led to '\(afterBack1)', and one more Back led to '\(afterBack2)'")
    }

    // MARK: Tests

    /// Control at depth 0 (Settings -> New Message -> chat -> Back by button to Settings).
    /// Proves the harness can launch, send through New Message, open a chat, and go Back to Settings.
    func testControlRootPageBackButton() throws {
        try runControl(step: "control_root", method: .button, message: "Control chat from Settings root")
    }

    /// The same control with a left-edge swipe: a chat started from the New Message sheet can be left by swiping at all.
    func testControlRootPageSwipeBack() throws {
        try runControl(step: "control_swipe", method: .leftEdgeSwipe, message: "Control chat to swipe away")
    }

    /// Off the Duo: a plain tap on chats.new starts a blank chat (DuoTabView.swift:358-362, the doc comment at :886), with no
    /// New Message sheet over the page. A blank chat is the chat's dock with the empty thread's prompt; the reply bar starts
    /// as its pill (composer.pill) until it's tapped. The tabs and bars are printed, not judged.
    private func plainTapStartsABlankChat(_ step: String) throws {
        let compose = byID("chats.new")
        guard waitUntil(3, { compose.exists && compose.isEnabled && compose.isHittable }) else {
            throw nothing(step, "no chats.new to tap on Settings")
        }
        say(step, "READ", "a plain tap on chats.new (off the Duo)")
        compose.tap()
        let landed = waitUntil(10, { byID("chat.dock").exists && isEmptyThreadPromptVisible })
        let sheet = byID("newchat.close").exists
        let tabs = app.tabBars.buttons.allElementsBoundByIndex.filter(\.exists).map { "'\($0.label)' selected \($0.isSelected)" }
        let bars = app.navigationBars.allElementsBoundByIndex.filter(\.exists).map { "'\($0.identifier)'" }
        say(step, "READ", "after the plain tap: tabs \(tabs), bars \(bars), composer.pill=\(byID("composer.pill").exists), composer.text=\(byID("composer.text").exists), chat.dock=\(byID("chat.dock").exists), empty prompt=\(isEmptyThreadPromptVisible), New Message sheet=\(sheet)")
        guard landed else { throw fail(step, "a plain tap on chats.new didn't start a blank chat") }
        guard !sheet else { throw fail(step, "a plain tap on chats.new opened the New Message sheet off the Duo") }
    }

    private func runControl(step: String, method: BackMethod, message: String) throws {
        try launchOnSettings(step, popProbe: method == .leftEdgeSwipe)
        let beforeCompose = frontPage()
        say(step, "READ", "before New Message: page='\(beforeCompose)'")
        guard beforeCompose == "Settings" else {
            throw nothing(step, "expected 'Settings' in front before New Message, found '\(beforeCompose)'")
        }

        // Off the Duo both paths: the plain tap's own result first, then a fresh start for the sheet over the page. The Duo
        // (strip or open) keeps its plain tap, the sheet over the tab (DuoTabView.swift:342-344).
        if case .system = app.barRead(timeout: 2), !DuoTestHelpers.isOpenDuo(app) {
            try plainTapStartsABlankChat(step)
            try launchOnSettings(step, popProbe: method == .leftEdgeSwipe)
            let again = frontPage()
            say(step, "READ", "before New Message, a fresh start: page='\(again)'")
            guard again == "Settings" else {
                throw nothing(step, "expected 'Settings' in front on the fresh start, found '\(again)'")
            }
        }

        try openNewMessageAndStartChat(step, expectedUnder: "Settings", message: message)
        let afterBack1 = try performAndJudgeBack1(step, method: method, openedOn: "Settings", earlierPages: [])
        say(step, "PASS", "control Back led to '\(afterBack1)'")
    }

    /// One plain page deep (Settings -> About): New Message -> chat -> Back (button) to About -> Back (button) to Settings.
    func testOnePageDeepBackButton() throws {
        try runFlow(step: "onepage_button", twoDeep: false, method: .button, message: "Check back one page")
    }

    /// One plain page deep (Settings -> About): New Message -> chat -> Back (left-edge swipe) to About -> Back (left-edge swipe) to Settings.
    func testOnePageDeepSwipeBack() throws {
        try runFlow(step: "onepage_swipe", twoDeep: false, method: .leftEdgeSwipe, message: "Check swipe back one page")
    }

    /// Two plain pages deep (Settings -> About -> Acknowledgements): New Message -> chat -> Back (button) to Acknowledgements -> Back (button) to About.
    func testTwoPagesDeepBackButton() throws {
        try runFlow(step: "twopages_button", twoDeep: true, method: .button, message: "Check back two pages")
    }

    /// Two plain pages deep (Settings -> About -> Acknowledgements): New Message -> chat -> Back (left-edge swipe) to Acknowledgements -> Back (left-edge swipe) to About.
    func testTwoPagesDeepSwipeBack() throws {
        try runFlow(step: "twopages_swipe", twoDeep: true, method: .leftEdgeSwipe, message: "Check swipe back two pages")
    }

    /// One plain page deep (Settings -> About): New Message -> chat -> type `/new` -> verify on screen
    /// that the first chat's message disappeared and the empty-thread prompt ("Say something to ...")
    /// appeared -> one Back leads straight to About -> second Back leads to Settings.
    func testSlashNewOnePageDeep() throws {
        let step = "slash_new"
        let firstMessage = "Check message before slash new"
        try launchOnSettings(step)
        try openAbout(step)

        let beforeCompose = frontPage()
        say(step, "READ", "before New Message: page='\(beforeCompose)'")
        guard beforeCompose == "About" else {
            throw nothing(step, "expected 'About' in front before New Message, found '\(beforeCompose)'")
        }

        try openNewMessageAndStartChat(step, expectedUnder: "About", message: firstMessage)

        let sawFirst = waitUntil(15, { self.isMessageVisible(firstMessage) })
        let emptyBefore = isEmptyThreadPromptVisible
        say(step, "READ", "before /new: firstMsg=\(sawFirst) emptyPrompt=\(emptyBefore)")
        guard sawFirst else {
            throw nothing(step, "first chat's message didn't appear on screen before /new")
        }

        guard let field = focusComposerField(timeout: 20) else {
            throw nothing(step, "composer field wasn't hittable before /new")
        }
        field.tap()
        field.typeText("/new")
        guard waitUntil(3, { self.composerText() == "/new" }) else {
            throw nothing(step, "the composer doesn't say '/new' after typing (it says '\(composerText() ?? "nothing")')")
        }

        let send = byID("composer.send")
        guard waitUntil(5, { send.exists && send.isEnabled && send.isHittable }) else {
            throw nothing(step, "composer Send button wasn't enabled for /new")
        }
        send.tap()

        // The composer empties as soon as Send is taken. Past this point, a first message that is
        // still on screen means the chat wasn't replaced, not that `/new` was never sent.
        guard waitUntil(5, { self.composerText() != "/new" }) else {
            throw nothing(step, "Send didn't take /new (the composer still says it)")
        }

        let replacedOnScreen = waitUntil(15, {
            self.isChatInFront && !self.isMessageVisible(firstMessage) && self.isEmptyThreadPromptVisible
        })
        pause(0.6)
        let firstAfter = isMessageVisible(firstMessage)
        let emptyAfter = isEmptyThreadPromptVisible
        let stillChat = isChatInFront
        say(step, "READ", "after /new: chat=\(stillChat) firstMsg=\(firstAfter) emptyPrompt=\(emptyAfter) replaced=\(replacedOnScreen)")
        guard stillChat else {
            throw fail(step, "/new was sent and the chat left the screen (front: '\(frontPage())')")
        }
        guard !firstAfter else {
            throw fail(step, "/new didn't replace the sheet's chat on screen (firstMsg=\(firstAfter), emptyPrompt=\(emptyAfter))")
        }
        guard replacedOnScreen && emptyAfter else {
            throw nothing(step, "the first message went but the empty chat's words didn't come (read the lines above before judging)")
        }

        // Back 1: must leave the fresh chat and return straight to About (not back to the first chat).
        try goBack(step, number: 1, method: .button)
        let leftOrReturnedToFirst = waitUntil(10, { !self.isChatInFront || self.isMessageVisible(firstMessage) })
        let afterBack1 = try settledFrontPage(step, after: "Back 1")
        let firstBackAgain = isMessageVisible(firstMessage)
        say(step, "READ", "after Back 1: page='\(afterBack1)' left=\(leftOrReturnedToFirst) firstMsg=\(firstBackAgain)")
        if afterBack1 == "Chat" {
            if firstBackAgain {
                throw fail(step, "/new pushed a second chat over the first instead of taking its place")
            }
            throw nothing(step, "Back 1 didn't leave the chat (front: 'Chat')")
        }
        if afterBack1 == "Settings" {
            throw fail(step, "Back didn't lead to the page New Message was opened on (found 'Settings', wanted 'About')")
        }
        guard afterBack1 == "About" else {
            throw nothing(step, "Back 1 landed on unexpected page '\(afterBack1)' instead of 'About'")
        }

        let afterBack2 = try performAndJudgeBack2(
            step,
            method: .button,
            openedOn: "About",
            pageBefore: "Settings",
            earlierPages: []
        )
        say(step, "PASS", "/new replaced chat on screen, Back led to '\(afterBack1)', and one more Back led to '\(afterBack2)'")
    }

    /// One plain page deep (Settings -> About): a whole left-edge swipe leads to Settings, About is opened
    /// again, and the same swipe let go early leaves About in front, then open
    /// New Message -> chat -> Back (button) to About -> Back (button) to Settings.
    func testHalfSwipeThenNewMessage() throws {
        let step = "half_swipe"
        try launchOnSettings(step, popProbe: true)
        try openAbout(step)

        // The swipe proves itself first: the whole way, it leads back to Settings.
        readPopProbe(step)
        edgeSwipe(to: 0.8)
        let afterWhole = try settledFrontPage(step, after: "whole swipe")
        say(step, "READ", "after whole swipe: page='\(afterWhole)'")
        guard afterWhole == "Settings" else {
            throw nothing(step, "the swipe from About didn't lead to Settings, so a half one proves nothing (front: '\(afterWhole)')")
        }
        try openAbout(step)

        edgeSwipe(to: 0.2)
        let afterHalf = try settledFrontPage(step, after: "half-swipe")
        say(step, "READ", "after half-swipe: page='\(afterHalf)'")
        guard afterHalf == "About" else {
            throw nothing(step, "half-swipe didn't cancel back onto About (front: '\(afterHalf)')")
        }

        try openNewMessageAndStartChat(step, expectedUnder: "About", message: "Check after half swipe")
        let afterBack1 = try performAndJudgeBack1(step, method: .button, openedOn: "About", earlierPages: ["Settings"])
        let afterBack2 = try performAndJudgeBack2(
            step,
            method: .button,
            openedOn: "About",
            pageBefore: "Settings",
            earlierPages: []
        )
        say(step, "PASS", "after half-swipe, Back led to '\(afterBack1)', and one more Back led to '\(afterBack2)'")
    }
}
