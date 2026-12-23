import UIKit
import XCTest

/// A chat opened from a bot's page, and Back from it, with a chat left open on Chats (#386), on an iPhone and an upright
/// iPad with Apple's bars. The chat has a Back a finger can reach by a second. Back lands on the bot's page, with the
/// page's own bar and no chat's bar left over it. One test opens one of the bot's chats, the other a new chat.
///
/// Each check has its control: the page's bar and the chat's bar are both read while they should be there, by the same
/// calls that later say which of them is left. The chat left open on Chats is looked at again at the end.
///
/// Off the Duo the New Chat button stands on a tab's first page only (`DuoRootToolbar`), so a bot's page may have none. The
/// new chat's test uses the button when there is one and Command-N when there isn't, and prints which.
///
/// Every line begins with "C386 <leg>", the leg being bot-chat or new-chat. A step that couldn't be set up skips the test by
/// name. Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set (the mock gateway); HERMES_E2E_BUNDLE picks the copy of
/// the app (the demo by default).
@MainActor
final class BotsChatBarUITests: XCTestCase {
    private var app: XCUIApplication!
    private var leg = ""
    private var faults: [String] = []

    /// The mock's chats: one left open on Chats, one opened from the default bot's page.
    private static let leftOpen = "Rewrite the nightly export job"
    private static let botsChat = "Disk cleanup on the log host"
    /// A new chat's title until its first reply.
    private static let newChat = "New chat"

    func testABotsChatGoesBackToTheBotsPage() throws {
        leg = "bot-chat"
        let bot = try openTheBotsPage()
        // Clear of the tab bar: a tap on a row behind it lands on a tab.
        let limit = app.windows.firstMatch.frame.maxY - 120
        func clearRow() -> XCUIElement? { hittable(rows(Self.botsChat), timeout: 0).flatMap { $0.frame.maxY < limit ? $0 : nil } }
        for _ in 0..<4 where clearRow() == nil { app.swipeUp(velocity: .slow); pause(0.5) }
        guard let row = clearRow() else { throw nothing("the bot's chat isn't clear of the tab bar") }
        row.tap()
        try checkTheChat(titled: Self.botsChat, from: bot, by: "its row", since: Date())
    }

    func testANewChatGoesBackToTheBotsPage() throws {
        leg = "new-chat"
        let bot = try openTheBotsPage()
        let way: String
        if let button = hittable(byID("chats.new"), timeout: 3) {
            way = "the New Chat button"
            button.tap()
        } else {
            way = "Command-N"
            app.typeKey("n", modifierFlags: .command)
        }
        let opened = Date()
        say(way == "Command-N" ? "way Command-N: no New Chat button can be reached on the bot's page" : "way button: New Chat is on the bot's page")
        try checkTheChat(titled: Self.newChat, from: bot, by: way, since: opened)
    }

    // MARK: Reading

    private func say(_ what: String) { print("C386 \(leg) \(what)") }
    private func fault(_ what: String) { say("FAULT \(what)"); faults.append(what); XCTFail("\(leg): \(what)") }
    private func nothing(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(leg): \(why)") }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func byID(_ id: String) -> XCUIElementQuery { app.descendants(matching: .any).matching(identifier: id) }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = "c386-\(leg)-\(name)"; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("c386-\(leg)-\(name).png"))
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.25)
        }
        return condition()
    }

    /// The first match a finger can reach. Pages of the other tabs can stay in the tree, so being there isn't enough.
    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            if Date() >= end { return nil }
            pause(0.25)
        }
    }

    /// The rows of the chat `title`, on the list or on a bot's page, without an open chat's own controls.
    private func rows(_ title: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.')", title))
    }

    /// The bar's pill of the open chat `title`.
    private func pills(_ title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label BEGINSWITH %@", "Chat info: \(title)"))
    }

    /// The controls only an open chat's bar has.
    private var chatControls: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' OR identifier == 'chat.more'"))
    }

    /// The bar of the page of `bot`, in front: Apple's, with the bot's name and a Back a finger can reach.
    private func pageBar(of bot: String) -> XCUIElement? {
        let window = app.windows.firstMatch.frame
        return app.navigationBars.allElementsBoundByIndex.first { bar in
            guard bar.exists, !bar.frame.isEmpty, bar.frame.intersects(window),
                  bar.identifier == bot || bar.staticTexts[bot].firstMatch.exists else { return false }
            return bar.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        }
    }

    /// The page of `bot` in front: its bar, and the bot's chat among its rows, with no open chat's control in reach. The chat
    /// list has the row too, but not the bar. That chat's own bar has the bot's name, a Back and the chat's title.
    private func onThePage(of bot: String) -> Bool {
        pageBar(of: bot) != nil && hittable(rows(Self.botsChat), timeout: 0) != nil && hittable(chatControls, timeout: 0) == nil
    }

    /// What is in front, for a landing that isn't the bot's page.
    private func front() -> String {
        if hittable(chatControls, timeout: 0) != nil { return "a chat" }
        if hittable(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.card.'")), timeout: 0) != nil { return "the Bots tab's first page" }
        if app.chatsFilterButton(timeout: 0)?.isHittable == true { return "the chat list" }
        return "another page, bars \(app.navigationBars.allElementsBoundByIndex.filter(\.exists).map(\.identifier))"
    }

    // MARK: Steps

    /// A chat left open on Chats, then the default bot's page. Returns the bot's name as the page's bar has it.
    private func openTheBotsPage() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none"]
        app.launch()

        guard let first = hittable(rows(Self.leftOpen), timeout: 40) else { throw nothing("no \(Self.leftOpen) in the chat list") }
        let w = app.windows.firstMatch.frame
        say("window \(Int(w.width))x\(Int(w.height)) \(UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone")")
        print("POSE BotsChatBarUITests window \(Int(w.width))x\(Int(w.height))")
        guard w.height > w.width else { throw nothing("the window isn't upright") }
        guard app.sideStrip() == nil, !DuoTestHelpers.isOpenDuo(app) else { throw nothing("an iPhone Duo: this is for the other iPhones and the iPad") }
        guard app.hasStockBars else { throw nothing("the app isn't on Apple's bars") }

        first.tap()
        guard hittable(pills(Self.leftOpen), timeout: 15) != nil else { throw nothing("the first chat didn't open on Chats") }
        pause(2)
        // The Overview widget's link goes Home and leaves the chat open on Chats: on an iPhone the chat covers the tab bar.
        app.open(try XCTUnwrap(URL(string: "vory://home")))
        guard let bots = app.appTab("bots", title: "Bots", timeout: 20) else { throw nothing("no Bots tab after the link to Home") }
        bots.tap()
        guard let card = hittable(byID("bots.card.default"), timeout: 20) else { throw nothing("no card of the default bot") }
        // "<name>, <model>, active"
        let bot = card.label.components(separatedBy: ", ").first ?? ""
        guard !bot.isEmpty else { throw nothing("the default bot's card has no name") }
        card.tap()
        guard waitUntil(20, { self.onThePage(of: bot) }) else {
            shot("no-page")
            throw nothing("the page of '\(bot)' wasn't read with its bar and its chat (in front: \(front()))")
        }
        pause(1)
        // The controls for the end: here the page's bar is read, no chat's bar is, and Chats can be reached.
        if let bar = app.chatHeaderFrame(timeout: 0) { fault("the bar of the chat left open on Chats is over the bot's page: \(bar)") }
        guard app.appTab("chats", title: "Chats", timeout: 5) != nil else { throw nothing("no Chats tab on the bot's page") }
        say("page of '\(bot)' in front, its bar \(pageBar(of: bot).map { "\($0.frame)" } ?? "gone")")
        shot("page")
        return bot
    }

    /// The chat `title` just asked for from the page of `bot`: its Back by a second, its bar, and where Back goes.
    private func checkTheChat(titled title: String, from bot: String, by way: String, since asked: Date) throws {
        func elapsed() -> Double { Date().timeIntervalSince(asked) }
        func seconds(_ s: Double) -> String { String(format: "%.2f", s) }

        // At a second: a chat's own control first, then Back. The bot's page has the same Back on an iPhone, so a Back counts
        // only with the chat in front.
        if elapsed() < 1 { pause(1 - elapsed()) }
        let began = elapsed()
        let inFront = hittable(chatControls, timeout: 0) != nil
        let early = app.appBack(timeout: 0)
        let earlyBack = early.map { "\($0.identifier) \($0.frame)" }
        let ended = elapsed()
        say("read from \(seconds(began)) to \(seconds(ended)) s: a chat's control \(inFront ? "yes" : "no"), Back \(earlyBack ?? "none")")

        guard hittable(pills(title), timeout: 10) != nil else {
            shot("no-chat")
            if way == "Command-N", onThePage(of: bot) { throw nothing("Command-N opened nothing: whether the key reached the app isn't known") }
            fault("\(way) opened no chat titled '\(title)' (in front: \(front()))")
            return
        }
        say("opened '\(title)' by \(way)")
        if began > 1.5 { throw nothing("the read for one second began at \(seconds(began)) s") }
        if inFront, earlyBack != nil { say("Back by a second") } else {
            fault("no Back of the chat's a finger can reach at \(seconds(began)) s (a chat's control \(inFront ? "yes" : "no"), Back \(earlyBack ?? "none"))")
        }

        // The chat's bar, by the call that has to find none after Back.
        guard let bar = app.chatHeaderFrame(timeout: 5) else { throw nothing("the open chat's bar wasn't read, so its going can't be") }
        guard !onThePage(of: bot) else { throw nothing("the bot's page still reads as in front with the chat open, so a landing on it says nothing") }
        say("chat's bar shown \(bar)")
        guard let back = app.appBack(timeout: 5) else {
            shot("no-back")
            fault("the open chat has no Back a finger can reach")
            return
        }
        if abs(back.frame.midY - bar.midY) > max(bar.height, 44) / 2 + 4 {
            fault("the Back a finger can reach, \(back.identifier) \(back.frame), isn't in the chat's bar \(bar)")
        }
        shot("chat")

        back.tap()
        let landed = waitUntil(5) { self.onThePage(of: bot) }
        pause(1)
        shot("after")
        if landed, onThePage(of: bot) { say("landed on the bot's page, its bar \(pageBar(of: bot).map { "\($0.frame)" } ?? "gone")") } else {
            fault("Back didn't land on the bot's page (in front: \(front()))")
        }
        // Any chat's bar a finger can reach, and this chat's pill anywhere: the chat left open on Chats has another title.
        if waitUntil(3, { self.app.chatHeaderFrame(timeout: 0) == nil && !self.pills(title).firstMatch.exists }) { say("chat's bar gone") } else {
            fault("a chat's bar stayed after Back: \(app.chatHeaderFrame(timeout: 0).map { "\($0)" } ?? "none in reach"), this chat's pill \(pills(title).firstMatch.exists ? "there" : "gone")")
        }

        // The chat was open on Chats all along, or the case wasn't the one described.
        guard let chats = app.appTab("chats", title: "Chats", timeout: 10) else {
            fault("no Chats tab after Back, though the bot's page had it before")
            return
        }
        chats.tap()
        guard hittable(pills(Self.leftOpen), timeout: 10) != nil else { throw nothing("the first chat didn't stay open on Chats") }
        say("left open on Chats, still")
        if faults.isEmpty { say("verdict=GREEN") }
    }
}
