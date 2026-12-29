import XCTest

/// Who New Message is to over a bot's page, before and after the Duo is turned, closed and opened with that page there (#1098): by Command-N, by the page's own
/// New Chat, and by the one of the list that stands over the page with the Duo held upright. At the end the page is closed, and it's to the bot in use.
///
/// In the built-in demo; it opens New Message and closes it again, and sends nothing. The page is Quill's. The bot in use is Sprout,
/// and Gizmo once its chat was opened. It begins with the Duo open on its side and ends with it closed. The runner presses for
/// `SPLIT81 CUE <n> <open|closed|rotate>`, seven times at most.
@MainActor
final class BotInFrontAfterFoldUITests: XCTestCase {
    private var app: XCUIApplication!
    private enum Pose: String { case closed, upright = "open-upright", side = "open-side", other }
    private var cues = 0
    /// Each reading that was to another bot than wanted.
    private var wrong: [String] = []
    private var read = 0

    override func setUp() { continueAfterFailure = false }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ words: String) { print("BOTINFRONT \(words)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private var pose: Pose {
        let s = app.windows.firstMatch.frame.size
        if min(s.width, s.height) < 550 { return .closed }
        if s.width >= 600, s.width < 700, s.height > 900 { return .upright }
        return s.width > 900 && s.height >= 600 && s.height < 700 ? .side : .other
    }
    private func cue(_ button: String) { cues += 1; print("SPLIT81 CUE \(cues) \(button)"); fflush(nil) }
    private func press(_ button: String, until wanted: [Pose]) throws {
        cue(button)
        pause(8)
        guard wait(50, until: { wanted.contains(pose) }) else { throw nothing("the Duo is \(pose.rawValue) after \(button)") }
        pause(3)
    }
    private func turnUpright() throws {
        for _ in 0..<2 where pose != .upright {
            cue("rotate")
            _ = wait(40) { pose == .upright }
        }
        guard pose == .upright else { throw nothing("the Duo didn't turn upright") }
        pause(3)
    }

    private var row: XCUIElement { any("bots.row.quill") }
    private var pill: XCUIElement { any("chat.titlePill") }
    /// The page is Quill's and nothing stands over it.
    private var pageIsThere: Bool {
        let line = app.staticTexts["Profile"].firstMatch
        return line.exists && line.isHittable
    }

    /// Opens New Message in the way given, reads who it's to and closes it. Over the page and over its list that has to be `wanted`.
    private func reading(_ way: String, wanted: String = "Quill", _ open: () throws -> Void) throws {
        let close = any("newchat.close")
        guard !close.exists else { throw nothing("\(way): New Message is there already") }
        try open()
        guard close.waitForExistence(timeout: 10) else { throw nothing("\(way): New Message didn't open") }
        pause(1.5)
        let chips = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH 'to remove'")).allElementsBoundByIndex.filter(\.exists).map(\.label)
        let to = Set(chips.map { String($0.prefix { $0 != "," }) }).sorted().joined(separator: " and "), isRight = to == wanted
        read += 1
        let line = "\(read) \(pose.rawValue) \(way): to \(to.isEmpty ? "nobody" : to), \(isRight ? "right" : "WRONG, \(wanted) wanted")"
        say("READ \(line)")
        DuoTestHelpers.capturePicture(self, name: "botinfront-\(read)-\(pose.rawValue)-\(way.replacingOccurrences(of: " ", with: "-"))", app: app)
        if !isRight { wrong.append(line) }
        close.tap()
        guard close.waitForNonExistence(timeout: 10) else { throw nothing("\(way): New Message didn't close") }
        pause(1)
    }

    private func byCommandN(_ when: String) throws {
        guard wait(10, until: { pageIsThere }) else { throw nothing("\(when): Quill's page isn't in front") }
        try reading("\(when) Command-N") { app.typeKey("n", modifierFlags: .command) }
        guard wait(5, until: { pageIsThere }) else { throw nothing("\(when): Quill's page isn't in front after New Message") }
    }
    /// Command-N and the page's own New Chat.
    private func overThePage(_ when: String) throws {
        try byCommandN(when)
        try reading("\(when) the page's New Chat") {
            let button = app.descendants(matching: .any).matching(identifier: "chats.new").allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            guard let button else { throw nothing("\(when): the page has no New Chat") }
            button.tap()
        }
    }

    /// Upright the list stands over what's open, and a button brings it.
    private func bringTheList(_ when: String) throws {
        let show = app.buttons["Show Sidebar"].firstMatch
        if !(row.exists && row.isHittable) {
            guard wait(8, until: { show.exists && show.isHittable }) else { throw nothing("\(when): no button brings the list") }
            show.tap()
        }
        guard wait(8, until: { row.exists && row.isHittable }) else { throw nothing("\(when): the list doesn't come") }
        pause(1.5)
    }
    /// Quill's row opens its page, and it puts the list away also if the page is open already.
    private func tapTheRow(_ when: String) throws {
        row.tap()
        guard wait(10, until: { pageIsThere && !(row.exists && row.isHittable) }) else { throw nothing("\(when): Quill's page isn't there alone after its row") }
        pause(1.5)
    }

    /// The list over the page has a New Chat of its own that names no bot.
    private func overTheList(_ when: String) throws {
        try bringTheList(when)
        try reading("\(when) the list's New Chat") {
            let list = row.frame
            let button = app.descendants(matching: .any).matching(identifier: "chats.new").allElementsBoundByIndex
                .first { $0.exists && $0.isHittable && $0.frame.midX > list.minX - 20 && $0.frame.midX < list.maxX + 20 }
            guard let button else { throw nothing("\(when): the list has no New Chat") }
            button.tap()
        }
        try tapTheRow(when)
    }

    /// Quill's page goes and is made anew with the Duo already upright: Gizmo's row opens its chat in the page's place.
    private func openThePageAnew() throws {
        try bringTheList("anew")
        let other = any("bots.row.gizmo")
        guard other.exists, other.isHittable else { throw nothing("anew: no row of Gizmo's") }
        other.tap()
        guard wait(15, until: { pill.exists && !pageIsThere }) else { throw nothing("anew: Gizmo's chat doesn't take the page's place") }
        pause(1.5)
        try bringTheList("anew")
        try tapTheRow("anew")
        guard !pill.exists else { throw nothing("anew: Gizmo's chat is still there") }
    }

    func testNewMessageIsToTheBotOfThePageAfterAFold() throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "bots", "-restore.openChat", "none", "-colorSchemePreference", "light"]
        app.launch()
        defer { app.terminate() }
        guard row.waitForExistence(timeout: 40) else { throw nothing("no row of Quill's") }
        pause(2)
        guard pose == .side else { throw nothing("needs the Duo open on its side, it's \(pose.rawValue)") }
        row.tap()
        guard wait(15, until: { pageIsThere }) else { throw nothing("the tap doesn't open Quill's page") }
        pause(1.5)

        try overThePage("before")
        XCTAssertEqual(wrong, [], "NOT TESTED: New Message is to another bot before any turn or fold")

        // Turned only. Then the page made upright, with no turn since. Each is read before the list comes over it and with the list there, which tells
        // a bot the turn has lost from one the list has.
        try turnUpright()
        try byCommandN("turned")
        try overTheList("turned")
        try openThePageAnew()
        try byCommandN("anew")
        try overTheList("anew")

        try press("closed", until: [.closed])
        try overThePage("closed")
        try press("open", until: [.side, .upright])
        try overThePage("opened")
        try turnUpright()
        try overTheList("opened")

        // Closed once more and back at the list, no page of a bot is open: one whose going wasn't reported would still name its bot. The bot in use is
        // Gizmo by now, since its chat was opened.
        try press("closed", until: [.closed])
        guard wait(10, until: { pageIsThere }), let back = app.appBack() else { throw nothing("closed again: Quill's page has no Back") }
        back.tap()
        guard wait(10, until: { row.exists && row.isHittable && !pageIsThere }) else { throw nothing("closed again: Back doesn't lead to the list") }
        pause(1.5)
        try reading("over the list Command-N", wanted: "Gizmo") { app.typeKey("n", modifierFlags: .command) }

        say("DONE, \(read) of 12 read, \(wrong.count) to another bot\(wrong.isEmpty ? "" : ": " + wrong.joined(separator: "; "))")
        XCTAssertEqual(read, 12, "NOT TESTED: New Message wasn't read each time")
        XCTAssertEqual(wrong, [], "after a fold or a turn New Message is to another bot than the page's")
    }
}
