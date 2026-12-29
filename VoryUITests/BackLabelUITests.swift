import XCTest

/// Apple's Back on every kind of pushed page: it says where it goes, by its label and for VoiceOver. On an iPhone it's the
/// arrow alone, as the bar draws it when nothing of ours is set; an iPad has the words beside it. An item of ours made an
/// iPhone's bar empty Back about half a second into each push and draw it again; that only shows in a film, so the pages rest
/// before and after each push. In the built-in demo; it sends nothing. On the Duo open upright a long name beside Back can leave
/// it no room for its word: the page "chat-beside-a-long-name" prints Back's label, width and spoken name there and holds them
/// to nothing.
@MainActor
final class BackLabelUITests: XCTestCase {
    private var app: XCUIApplication!
    private var opened: [String] = []

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func say(_ s: String) { print("BACKLABEL \(s)") }
    private var now: String { String(format: "%.3f", Date().timeIntervalSince1970) }
    private var window: CGRect { app.windows.firstMatch.frame }
    /// The Duo, by its three windows: there Back keeps our item, and the open one can show the words too.
    private var isDuo: Bool { [466, 669, 951].contains(Int(window.width)) }
    /// The Duo open upright, the one pose with its bar across the top: Back draws its page's name there, but its label and
    /// VoiceOver have only "Back" (vory-dev/vory#1093). Closed and on its side they have the name.
    private var saysOnlyBack: Bool { Int(window.width) == 669 && window.height > window.width }

    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')", name)).firstMatch
    }

    /// Between the bar at the top and the tab bar, under which a row reads as hittable too.
    private func reach(_ e: XCUIElement) -> Bool {
        let frame = window, bar = app.tabBars.firstMatch
        var bottom = frame.maxY - 30
        if bar.exists, !bar.frame.isEmpty, bar.frame.minY > frame.midY { bottom = bar.frame.minY }
        func there() -> Bool { e.exists && e.isHittable && e.frame.minY > frame.minY + 100 && e.frame.maxY < bottom }
        _ = e.waitForExistence(timeout: 10)
        // A row far from the screen isn't in the tree, below or above: down the list first, then back up.
        for turn in 0..<18 where !there() {
            let up = e.exists ? e.frame.midY > frame.midY : turn < 6
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.7 : 0.4))
                .press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.4 : 0.7)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.6)
        }
        return there()
    }

    /// Opens a page by its row, or by a button `inTheBar`, and holds Back's name to `name`. False when the page has no Back of Apple's.
    private func open(_ page: String, _ e: XCUIElement, back name: String, onlyPrinted: Bool = false, inTheBar: Bool = false) -> Bool {
        guard inTheBar ? e.waitForExistence(timeout: 5) && e.isHittable : reach(e) else { XCTFail("NOT TESTED: \(page): no row in reach"); return false }
        pause(1.5)
        say("TAP \(page) at \(now)")
        e.tap()
        pause(3)
        guard let back = app.appBack(ids: ["BackButton"], timeout: 2) else {
            say("NO BACK \(page): the page has none of Apple's in a window \(Int(window.width)) wide")
            return false
        }
        let f = back.frame
        let stops = ((any("debug.voiceover").value as? String) ?? "").split(separator: "\n", omittingEmptySubsequences: false).compactMap { line -> (String, CGPoint)? in
            guard let bar = line.lastIndex(of: "|") else { return nil }
            let n = line[line.index(after: bar)...].split(separator: ",").compactMap { Double($0) }
            return n.count == 4 ? (String(line[..<bar]), CGPoint(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2)) : nil
        }
        // The thread's own stops can stand behind Back: its name has to be among those at its place.
        let spoken = stops.filter { f.insetBy(dx: -4, dy: -4).contains($0.1) }.map(\.0)
        say("BACK \(page): '\(back.label)', \(Int(f.width))x\(Int(f.height)), VoiceOver says \(spoken)")
        // The title's button has a second one inside it for XCUITest: only printed, whether VoiceOver stops there too.
        let title = any("chat.titlePill")
        if title.exists {
            let inTitle = stops.filter { title.frame.insetBy(dx: 2, dy: 2).contains($0.1) }.map(\.0)
            say("TITLE \(page): \(inTitle.count) stops of VoiceOver in it \(inTitle), \(title.descendants(matching: .button).count) buttons inside it for XCUITest")
        }
        // Which bar it's in: a wide window can have a list beside the page, each with a bar of its own.
        let bar = app.navigationBars.allElementsBoundByIndex.map(\.frame).first { $0.contains(CGPoint(x: f.midX, y: f.midY)) }
        let place = bar.map { $0.width >= window.width * 0.9 ? "full width" : $0.minX <= window.minX + 20 ? "the narrow list column" : "the chat's column" } ?? "no bar found"
        say("PLACE \(page): Back from x \(Int(f.minX)), its bar \(bar.map { "\(Int($0.minX)) to \(Int($0.maxX))" } ?? "-") of \(Int(window.width)): \(place)")
        if !onlyPrinted {
            // Where it's known (vory-dev/vory#1093) it's held to "Back" just as strictly: red with any other word, and red once
            // the page's name is said there. Then `saysOnlyBack` goes, and the names hold in that pose too.
            let known = saysOnlyBack, said = known ? "Back" : name
            XCTAssertEqual(back.label, said, "\(page): Back's label")
            XCTAssertTrue(spoken.contains(said), "\(page): VoiceOver doesn't say '\(said)' at Back, it says \(spoken)")
            if known {
                say("KNOWN \(page): '\(back.label)' for '\(name)', vory-dev/vory#1093")
                if name != said { XCTAssertFalse(spoken.contains(name), "\(page): VoiceOver says '\(name)' at Back now, #1093 is gone here") }
                XCTAssertGreaterThan(f.width, 60, "\(page): Back is the arrow alone, without its word")
            }
        }
        // A wide iPad's bar has room for the words: there the width is only printed.
        if !onlyPrinted, !isDuo, window.width < 600 { XCTAssertLessThanOrEqual(f.width, 60, "\(page): Back isn't the arrow alone") }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "backlabel-\(page)"; shot.lifetime = .keepAlways; add(shot)
        opened.append(page)
        return true
    }

    /// The page of the bot Sprout. `besideBots`: it's the only page beside the list of bots, so a Back there is a fault.
    private func openTheBotsPage(_ page: String, _ besideBots: Bool) -> Bool {
        guard besideBots else { return open(page, any("bots.row.default"), back: "Bots") }
        guard reach(any("bots.row.default")) else { XCTFail("NOT TESTED: \(page): no row in reach"); return false }
        any("bots.row.default").tap()
        guard app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10) else { XCTFail("NOT TESTED: \(page): the bot's page didn't open"); return false }
        pause(2)
        let back = app.appBack(ids: ["BackButton"], timeout: 1)
        say("BACK \(page): \(back.map { "'\($0.label)'" } ?? "none, beside the list of bots")")
        XCTAssertNil(back, "\(page): the only page beside the list has a Back")
        return true
    }

    private func leave(_ page: String) {
        say("LEAVE \(page) at \(now)")
        app.appBack(ids: ["BackButton", "chat.back", "page.back"], timeout: 3)?.tap()
        pause(1.5)
    }

    private func show(_ id: String, _ title: String) -> Bool {
        guard let tab = app.appTab(id, title: title, timeout: 10) else { XCTFail("NOT TESTED: \(title): no tab"); return false }
        tab.tap()
        pause(1.5)
        return true
    }

    private func launch(_ scheme: String, extra: [String] = []) throws {
        guard let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_BUNDLE not set") }
        continueAfterFailure = true
        opened = []
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-restore.openChat", "none", "-launchTab", "chats", "-vory-ax-oracle",
                               "-colorSchemePreference", scheme] + extra
        app.launch()
        XCTAssertTrue(row("Bot Chat").waitForExistence(timeout: 30), "NOT TESTED: no list of chats")
    }

    /// The system's accessibility audit on the page in front, held to Back alone; what it finds elsewhere is printed.
    private func audit(_ page: String) throws {
        var total = 0, found: [String] = []
        try app.performAccessibilityAudit { issue in
            total += 1
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(issue.element?.identifier ?? "")' label '\(issue.element?.label ?? "")'"
            let back = issue.element?.identifier == "BackButton"
            self.say("AUDIT \(page) \(back ? "FOUND" : "OTHER") \(line)")
            if back { found.append(line) }
            return true
        }
        say("AUDIT \(page) DONE, \(total) in all, \(found.count) at Back")
        XCTAssertEqual(found, [], "\(page): the audit has something on Back")
    }

    /// The ten chats of the demo, each opened from Chats twice, in the dark. For the film: the light ones are in
    /// DemoChatOpenUITests' run. Only where a chat from Chats has Apple's Back.
    func testBackInTheTenChatsInTheDark() throws {
        // Two of the ten are scheduled: their section open, so their rows are in the list.
        try launch("dark", extra: ["-chats.scheduled.open", "YES"])
        guard window.width < 600 else { throw XCTSkip("NOT TESTED: dark: a chat from Chats has no Back of Apple's in a window \(Int(window.width)) wide") }
        let titles = ["Packing list for the lake weekend", "Morning checks on the home servers", "Bot Chat", "Why is the NAS slow tonight",
                      "Newsletter intro, take two", "Colors for the garden sign", "Compare three e-readers", "Weekly budget check-in",
                      "Soil for the raised beds", "Rename the lake trip photos by date"]
        for round in 1...2 {
            for title in titles where open("dark-\(round) \(title)", row(title), back: "Chats") { leave("dark-\(round) \(title)") }
        }
        say("DARK DONE, \(opened.count) of 20 openings")
        XCTAssertEqual(opened.count, 20, "NOT TESTED: dark: not every opening was there")
    }

    func testBackSaysWhereItGoesOnEveryPushedPage() throws {
        try launch("light")
        // A wide window has the list beside the chat, or the chat's own header: no Back of Apple's in a chat there.
        let wide = window.width >= 600
        if window.width < 500, window.height < 700 { print("STOCKTABS_CODE POSE closed-back window \(Int(window.width))x\(Int(window.height))") }
        say("WINDOW \(Int(window.width))x\(Int(window.height))")
        if !wide {
            for (page, name) in [("bot-chat", "Bot Chat"), ("packing", "Packing list for the lake weekend"), ("nas", "Why is the NAS slow tonight")]
            where open(page, row(name), back: "Chats") {
                if page == "bot-chat" {
                    try audit(page)
                    // The bot's page over its Bot Chat, by the bar's button or by More: its Back is only printed.
                    let button = any("chat.botPage"), inMore = app.buttons["Bot page"].firstMatch
                    if !button.exists { any("chat.more").tap(); pause(1) }
                    if open("page-over-bot-chat", button.exists ? button : inMore, back: "", onlyPrinted: true, inTheBar: true) { leave("page-over-bot-chat") }
                }
                leave(page)
            }
        }
        // On the open Duo the bot's page stands beside the list of bots, or under it: the only page there has no Back.
        let besideBots = isDuo && wide
        if show("bots", "Bots"), openTheBotsPage("bots-page", besideBots) {
            try audit("bots-page")
            // Twice: at the second opening everything that a first one sets on the bot's page is there already.
            for page in ["chat-over-bots-page", "chat-over-bots-page-again"] {
                _ = open(page, row("Packing list for the lake weekend"), back: "Sprout")
                leave(page)
            }
            if !besideBots { leave("bots-page") }
        }
        if show("settings", "More"), open("gateways", any("more.row.gateways"), back: "More") { leave("gateways") }
        // Home has no title of its own, so Back has none to name.
        if show("dashboard", "Home"), open("home-settings", app.buttons["Settings"].firstMatch, back: "Back") { leave("home-settings") }
        say("DONE, \(opened.count) pages with a Back: \(opened.joined(separator: ", "))")
        let wanted = besideBots ? ["chat-over-bots-page", "chat-over-bots-page-again", "gateways", "home-settings"]
            : wide ? ["bots-page", "gateways", "home-settings"]
            : ["bot-chat", "packing", "nas", "bots-page", "chat-over-bots-page", "chat-over-bots-page-again", "gateways", "home-settings"]
        XCTAssertEqual(wanted.filter { !opened.contains($0) }, [], "NOT TESTED: pages without a Back of Apple's")
        guard isDuo, wide, window.height > window.width else { return }
        // Open upright, with the chat's own long name first beside Back.
        try launch("light", extra: ["-chatHeaderShowsTitle", "YES"])
        let beside = show("bots", "Bots") && openTheBotsPage("bots-page-again", true)
            && open("chat-beside-a-long-name", row("Packing list for the lake weekend"), back: "Sprout", onlyPrinted: true)
        say("LONG NAME \(beside ? "DONE" : "NOT TESTED")")
    }
}
