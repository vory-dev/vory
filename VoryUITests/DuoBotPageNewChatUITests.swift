import UIKit
import XCTest

/// New Chat in the iPhone Duo's side strip on a bot's page (`BotPageToolbar`), closed or open on its side: there once, with
/// none outside the strip or in its overflow, after the page is pushed, after a swipe back let go early, and after Back from a
/// chat. Its New Message is addressed to that page's bot alone, which isn't the selected one. Open on its side the page stands beside the
/// list, with nothing under it: no Back there, and no swipe back to make.
///
/// Controls: the same count gives one on the Bots tab's first page, where the button has always been; the swipe let go early
/// counts only when the app's own readout (`debug.popprobe`) has a swipe back begun by it that moved the page; and at the end
/// the same swipe carried through goes back.
///
/// Every line begins with "BOTNEW". Each count is read once the page has settled, so a button doubled only while a page moves
/// isn't seen here. Nothing is sent. Needs HERMES_E2E_URL / HERMES_E2E_TOKEN (the mock gateway, which lists every chat under
/// each of its bots).
@MainActor
final class DuoBotPageNewChatUITests: XCTestCase {
    private var app: XCUIApplication!
    private var strip: (edge: String, frame: CGRect) = ("", .zero)
    /// What was wrong, and which steps showed nothing: "GREEN" is said only with neither.
    private var faults: [String] = [], untested: [String] = []

    private static let selectedBot = "default", pageBot = "work"
    private static let botsChat = "Disk cleanup on the log host"
    private static let toRemove = ", tap to remove"

    func testNewChatStandsOnceInTheStripOnABotsPage() throws {
        continueAfterFailure = true
        try openBots()
        defer { app.terminate() }

        // The control for the count, and for whose New Message it is.
        guard let first = count("the Bots tab"), first.inStrip == 1, first.outside == 0, first.system == 1, !first.overflow, drawn("the Bots tab") else {
            throw nothing("New Chat isn't read once, and drawn, in the strip of the Bots tab, so a count says nothing")
        }
        let selected = [Self.selectedBot, Self.pageBot].filter { DuoTestHelpers.isBotInUse(app, by: byID("bots.row.\($0)").firstMatch) == true }
        guard selected == [Self.selectedBot] else { throw nothing("the selected bot isn't the default one alone: \(selected)") }
        // What the app calls the two, for New Message: a name kept on this device goes before the gateway's.
        let selectedName = shownName(Self.selectedBot), pageName = shownName(Self.pageBot)
        guard !selectedName.isEmpty, !pageName.isEmpty, selectedName != pageName else { throw nothing("the two bots' cards don't name them apart: '\(selectedName)', '\(pageName)'") }
        say("bots selected '\(selectedName)', page '\(pageName)'")

        try openThePage()
        guard once("after the push") else { return }
        if !drawn("after the push") { fault("after the push: New Chat stands in the strip with nothing drawn in it") }

        if !isBesideTheList {
            let before = swipesBack()
            swipeBack(to: 0.25)
            let after = swipesBack()
            guard onThePage(timeout: 5) else { throw nothing("the swipe let go early left the bot's page") }
            say("swipes back read before \(before.map { "\($0)" } ?? "none"), after \(after.map { "\($0)" } ?? "none")")
            if let before, let after, after.began > before.began, after.farthest > 0 {
                say("a swipe back began and was let go at \(after.farthest)")
                guard once("after the swipe let go") else { return }
            } else {
                untested.append("nothing shows that the swipe let go early began a swipe back")
            }
        }

        // Before any of this bot's chats is opened: that would make it the selected one.
        guard let button = hittable(app.buttons.matching(identifier: "chats.new"), timeout: 5) else { return fault("New Chat can't be tapped on the bot's page") }
        button.tap()
        guard hittable(byID("newchat.close"), timeout: 8) != nil else { return fault("New Chat opened no New Message") }
        let to = bots(timeout: 4)
        shot("new-message")
        if to == [pageName] {
            say("New Message is to the page's bot alone, '\(pageName)'")
        } else if !to.isEmpty {
            fault("New Message is to \(to), not to the page's bot '\(pageName)' alone")
        } else if hittable(app.textFields.matching(NSPredicate(format: "placeholderValue == 'Bot name'")), timeout: 0) != nil {
            fault("New Message is to nobody, not to the page's bot '\(pageName)'")
        } else {
            untested.append("who New Message is to wasn't read")
        }
        hittable(byID("newchat.close"), timeout: 2)?.tap()
        guard onThePage(timeout: 8) else { return fault("closing New Message didn't show the bot's page") }
        guard once("after New Message") else { return }

        guard let row = hittable(rows, timeout: 5) else { throw nothing("the bot's chat can't be tapped") }
        row.tap(); pause(1)  // While the chat slides in, asking whether its button can be hit fails the test.
        guard hittable(byID("chat.more"), timeout: 15) != nil, let back = app.appBack(timeout: 5) else { throw nothing("the bot's chat didn't open with its Back") }
        shot("chat")
        back.tap(); pause(1)
        guard onThePage(timeout: 8) else { return fault("Back from the chat didn't land on the bot's page") }
        guard once("after Back") else { return }

        if isBesideTheList {
            guard faults.isEmpty else { return }
            guard untested.isEmpty else { throw nothing(untested.joined(separator: "; ")) }
            return say("verdict=GREEN beside the list, without the swipes")
        }
        swipeBack(to: 0.9)
        guard hittable(byID("bots.row.\(Self.pageBot)"), timeout: 8) != nil else { throw nothing("the same swipe carried through didn't go back") }
        say("the swipe carried through goes back")
        guard once("back on the Bots tab") else { return }

        guard faults.isEmpty else { return }
        guard untested.isEmpty else { throw nothing(untested.joined(separator: "; ")) }
        say("verdict=GREEN")
    }

    // MARK: Reading

    private func say(_ what: String) { print("BOTNEW \(what)") }
    private func fault(_ what: String) { say("FAULT \(what)"); faults.append(what); shot("fault"); XCTFail(what) }
    private func nothing(_ why: String) -> XCTSkip { shot("not-tested"); say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func shot(_ name: String) { if app != nil { DuoTestHelpers.capturePicture(self, name: "botnew-\(name)", app: app) } }
    private func byID(_ id: String) -> XCUIElementQuery { app.descendants(matching: .any).matching(identifier: id) }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            if Date() >= end { return nil }
            pause(0.25)
        }
    }

    /// The bot's chat among the page's rows, without an open chat's own controls.
    private var rows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.') AND NOT (identifier BEGINSWITH 'bots.')", Self.botsChat))
    }

    /// The name the app shows for the bot `profile`, from its row: "<name>, <words>, <time>".
    private func shownName(_ profile: String) -> String {
        byID("bots.row.\(profile)").firstMatch.label.components(separatedBy: ", ").first ?? ""
    }

    /// Every bot in New Message's To:, by name, each of which reads "<name>, tap to remove". Read again half a second after the
    /// first is there, for one that comes later.
    private func bots(timeout: TimeInterval) -> [String] {
        func read() -> [String] {
            let labels = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@", Self.toRemove)).allElementsBoundByIndex.map(\.label)
            return Set(labels.map { String($0.dropLast(Self.toRemove.count)) }).sorted()
        }
        let end = Date().addingTimeInterval(timeout)
        while read().isEmpty, Date() < end { pause(0.25) }
        pause(0.5)
        return read()
    }

    /// The swipes back begun on this page's stack since the first read, and how far the last one took the page. Nil when the
    /// app's readout doesn't say. The first read starts the count.
    private func swipesBack() -> (began: Int, farthest: Double)? {
        let label = byID("debug.popprobe").firstMatch
        guard label.waitForExistence(timeout: 3) else { return nil }
        // Read once, so both numbers come from the same moment.
        let parts = label.label.components(separatedBy: " ")
        func value(_ key: String) -> String? { parts.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } }
        guard let began = value("swipesBegan").flatMap({ Int($0) }), let farthest = value("swipeFarthest").flatMap({ Double($0) }) else { return nil }
        return (began, farthest)
    }

    /// Open on its side: the list stands beside the page (#725).
    private var isBesideTheList: Bool { DuoTestHelpers.isOpenDuo(app) }

    /// The bot's page in front: its chat in reach and no open chat, and a Back with no bot's card, or beside the list its Profile row.
    private func onThePage(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if hittable(rows, timeout: 0) != nil,
               isBesideTheList ? app.staticTexts["Profile"].firstMatch.exists : app.appBack(timeout: 0) != nil && hittable(byID("bots.row.\(Self.pageBot)"), timeout: 0) == nil,
               hittable(byID("chat.more"), timeout: 0) == nil { return true }
            if Date() >= end { return false }
            pause(0.25)
        }
    }

    /// Whether New Chat has a picture in it, and isn't an empty circle.
    private func drawn(_ stage: String) -> Bool {
        guard let button = hittable(app.buttons.matching(identifier: "chats.new"), timeout: 2) else { return false }
        return DuoTestHelpers.checkButtonGlyph(button, test: self, name: "botnew-glyph-\(stage.replacingOccurrences(of: " ", with: "-"))").hasGlyph
    }

    /// Where New Chat stands: the places in the strip with one in reach (a menu's button can be in the tree twice around the
    /// same place), those outside it, how many the system's own bar controls have, and whether the bar has an overflow
    /// button. Nil when the system's can't be read.
    private func count(_ stage: String) -> (inStrip: Int, outside: Int, system: Int, overflow: Bool)? {
        pause(1)
        shot(stage.replacingOccurrences(of: " ", with: "-"))
        var places: [CGRect] = [], outside: [CGRect] = []
        for f in app.buttons.matching(identifier: "chats.new").allElementsBoundByIndex.filter({ $0.exists && $0.isHittable }).map(\.frame) {
            guard f.midX >= strip.frame.minX - 6, f.midX <= strip.frame.maxX + 6 else { outside.append(f); continue }
            if !places.contains(where: { abs($0.midX - f.midX) <= 6 && abs($0.midY - f.midY) <= 6 }) { places.append(f) }
        }
        let raw = (byID("debug.stripitems").firstMatch.value as? String) ?? "none: no readout"
        let overflow = raw.contains("BottomOverflowBarButtonItem") || hittable(byID("BottomOverflowBarButtonItem"), timeout: 0) != nil
        say("STRIP \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / ")) | in reach \(places), outside the strip \(outside), overflow \(overflow ? "yes" : "no")")
        guard raw.contains("|") else { return nil }
        let items = raw.split(separator: "\n").map { $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count == 3 }
        return (places.count, outside.count, items.filter { $0[1] == "chats.new" || $0[0] == "New Chat" }.count, overflow)
    }

    /// New Chat stands in the strip once, with none outside it and no overflow; false, with a fault, when it isn't so.
    private func once(_ stage: String) -> Bool {
        guard let n = count(stage) else { fault("\(stage): the strip's controls can't be read"); return false }
        guard n.inStrip == 1, n.outside == 0, n.system == 1, !n.overflow else {
            fault("\(stage): New Chat in reach \(n.inStrip) times in the strip and \(n.outside) outside it, \(n.system) times among the strip's controls, overflow \(n.overflow ? "yes" : "no")")
            return false
        }
        say("once \(stage)")
        return true
    }

    // MARK: Steps

    private func openBots() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "bots",
                               "-restore.openChat", "none", "-tabLayout", "", "-tabLayout.duo", "", "-tabLayout.homeFirstApplied", "YES",
                               // What a tap on New Chat does, whatever was chosen on this device before.
                               "-compose.tap", "quick", "-compose.duoSkipMenu", "NO", "-vory-strip-finder", "-vory-pop-probe"]
        app.launch()
        for bot in [Self.selectedBot, Self.pageBot] where !byID("bots.row.\(bot)").firstMatch.waitForExistence(timeout: 40) { throw nothing("no card of the bot \(bot)") }
        pause(1)
        let end = Date().addingTimeInterval(5)
        var read = app.sideStrip()
        while read == nil, Date() < end { pause(0.3); read = app.sideStrip() }
        let w = app.windows.firstMatch.frame
        guard let read, !read.frame.isEmpty else { throw nothing("no side strip in a window of \(Int(w.width))x\(Int(w.height)): this is for the Duo closed or open on its side") }
        strip = (read.edge, read.frame)
        say("window \(Int(w.width))x\(Int(w.height)) strip \(read.readout) \(read.frame)")
        print("POSE DuoBotPageNewChatUITests window \(Int(w.width))x\(Int(w.height))")
    }

    private func openThePage() throws {
        guard let card = hittable(byID("bots.row.\(Self.pageBot)"), timeout: 5) else { throw nothing("the bot's card can't be tapped") }
        card.tap()
        guard onThePage(timeout: 20) else { throw nothing("the bot's page wasn't read with its chat and its Back") }
    }

    /// A slow drag to the right from the content's leading edge, clear of a strip that stands there, over `share` of the
    /// content's width (the window without the strip), held before it's let go.
    private func swipeBack(to share: CGFloat) {
        let window = app.windows.firstMatch, w = window.frame, leading = strip.edge == "leading"
        let start = leading ? strip.frame.maxX - w.minX + 14 : 10
        let end = leading ? w.width : strip.frame.minX - w.minX
        let zero = window.coordinate(withNormalizedOffset: .zero), y = w.height * 0.5
        say("swipe from \(Int(start)) to \(Int(start + (end - start) * share)) of \(Int(w.width))")
        zero.withOffset(CGVector(dx: start, dy: y))
            .press(forDuration: 0.1, thenDragTo: zero.withOffset(CGVector(dx: start + (end - start) * share, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(1.5)
    }
}
