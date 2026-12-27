import UIKit
import XCTest

/// The accessibility audit (performAccessibilityAudit, every type) on a bot's page, for its bar with New Chat in it
/// (`BotPageToolbar`): on an iPhone, an upright iPad and the iPhone Duo, light or dark by HERMES_E2E_LOOK.
///
/// Judged are the page's own bar controls and what is inside them: Back (none on the open Duo, whose list stands beside the page or over
/// it), the title and New Chat, and on a Duo with its bars at
/// the side every button in that strip. Everything else is printed as OTHER. One finding is let through by name, printed as
/// KNOWN: "partially unsupported" Dynamic Type on the bar's title, which Apple's own bar title has in a chat too.
///
/// Every line begins with "BOTAUDIT <look>". Needs HERMES_E2E_URL / HERMES_E2E_TOKEN (the mock gateway). Nothing is sent.
@MainActor
final class BotPageAuditUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let bot = "work", botsChat = "Disk cleanup on the log host"
    private let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"

    func testTheBarOfABotsPagePassesTheAudit() throws {
        continueAfterFailure = true
        let name = try openTheBotsPage()
        defer { app.terminate() }

        let strip = app.sideStrip()
        let back = app.appBack(timeout: 5)
        guard let new = hittable(app.buttons.matching(identifier: "chats.new"), timeout: 5), back != nil || isBesideTheList else { throw nothing("no New Chat or no Back in reach, so there's no bar to judge") }
        var own = [("New Chat", new.frame)] + (back.map { [("Back", $0.frame)] } ?? [])
        // At the side the Duo has no bar with a title of the page's own that this test knows; along the top it's required.
        var title: CGRect?
        if strip == nil {
            let texts = app.navigationBars.staticTexts.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            guard let t = texts.first(where: { $0.exists && !$0.frame.isEmpty && $0.isHittable }) else { throw nothing("no title '\(name)' in the page's bar") }
            title = t.frame
            own.append(("title", t.frame))
        }
        let band = strip.map { $0.frame.insetBy(dx: -16, dy: 0) }
        say("judged \(own.map { "\($0.0) \($0.1)" }.joined(separator: ", "))\(band.map { ", and every button from x \($0.minX) to \($0.maxX)" } ?? "")")
        DuoTestHelpers.capturePicture(self, name: "botaudit-\(look)", app: app)

        let buttons: Set<XCUIElement.ElementType> = [.button, .menuButton, .popUpButton]
        var total = 0, unplaced = 0, known = 0, found: [String] = []
        try app.performAccessibilityAudit { issue in
            total += 1
            let el = issue.element, id = el?.identifier ?? "", frame = el?.frame ?? .zero
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(el?.label ?? "")' frame \(frame)"
            let inOwn = !frame.isEmpty && own.contains { $0.1.insetBy(dx: -4, dy: -4).contains(frame) }
            let inBand = !frame.isEmpty && el.map { buttons.contains($0.elementType) } == true && band.map { $0.minX <= frame.midX && frame.midX <= $0.maxX } == true
            guard ["chats.new", "BackButton", "BottomOverflowBarButtonItem"].contains(id) || inOwn || inBand else {
                if frame.isEmpty { unplaced += 1 }
                self.say("OTHER \(line)")
                return true
            }
            if issue.auditType == .dynamicType, issue.compactDescription.contains("partially unsupported"), el?.elementType == .staticText,
               el?.label == name, let title, title.insetBy(dx: -4, dy: -4).contains(frame) {
                known += 1
                self.say("KNOWN \(line)")
                return true
            }
            self.say("FOUND \(line)")
            found.append(line)
            return true
        }
        // The page and its bar as judged, still there at the end.
        guard onThePage(timeout: 2), let after = hittable(app.buttons.matching(identifier: "chats.new"), timeout: 2), abs(after.frame.midX - new.frame.midX) <= 2 else {
            throw nothing("the bot's page or its New Chat didn't stay for the whole audit")
        }
        say("audited: \(total) finding(s), \(found.count) on the bar, \(known) known on its title, \(unplaced) with no place")
        XCTAssertTrue(found.isEmpty, "\(look): the audit flagged the bar of a bot's page: \(found)")
        if found.isEmpty { say("verdict=GREEN") }
    }

    // MARK: Reading and steps

    private func say(_ what: String) { print("BOTAUDIT \(look) \(what)") }
    private func nothing(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(look): \(why)") }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func byID(_ id: String) -> XCUIElementQuery { app.descendants(matching: .any).matching(identifier: id) }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            if Date() >= end { return nil }
            pause(0.25)
        }
    }

    /// Two columns, by `DuoTestHelpers`: the page has no Back, and the list may stand beside it.
    private var isBesideTheList: Bool { DuoTestHelpers.isOpenDuo(app) }

    /// The bot's page in front: its chat in reach, and a Back with no bot's card, or on the open Duo its Profile row.
    private func onThePage(timeout: TimeInterval) -> Bool {
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat') AND NOT (identifier BEGINSWITH 'bots.')", Self.botsChat))
        let end = Date().addingTimeInterval(timeout)
        while true {
            if hittable(rows, timeout: 0) != nil, isBesideTheList ? app.staticTexts["Profile"].firstMatch.exists : app.appBack(timeout: 0) != nil && hittable(byID("bots.row.\(Self.bot)"), timeout: 0) == nil { return true }
            if Date() >= end { return false }
            pause(0.25)
        }
    }

    /// Opens the bot's page and returns the bot's name as its card has it.
    private func openTheBotsPage() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "bots",
                               "-restore.openChat", "none", "-colorSchemePreference", look, "-tabLayout", "", "-tabLayout.duo", "",
                               "-tabLayout.homeFirstApplied", "YES", "-compose.tap", "quick", "-compose.duoSkipMenu", "NO"]
        app.launch()
        guard let card = hittable(byID("bots.row.\(Self.bot)"), timeout: 40) else { throw nothing("no card of the bot \(Self.bot)") }
        let name = card.label.components(separatedBy: ", ").first ?? ""
        guard !name.isEmpty else { throw nothing("the bot's card has no name") }
        pause(1)
        let w = app.windows.firstMatch.frame
        print("POSE BotPageAuditUITests window \(Int(w.width))x\(Int(w.height))")
        say("window \(Int(w.width))x\(Int(w.height))")
        card.tap()
        guard onThePage(timeout: 20) else { throw nothing("the bot's page wasn't read with its chat and its Back") }
        pause(1.5)
        return name
    }
}
