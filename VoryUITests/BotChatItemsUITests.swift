import XCTest

/// A bot's Bot Chat keeps its name and its place: its menus, its bot's card and its rows leave out what would rename, file,
/// close, archive or delete it, and a notice in it opens no further chat (#347). An ordinary chat is read the same way beside
/// it, and has to show every one of the items, or it's NOT TESTED. The Bot Chat is the mock's work bot's.
///
/// Everything is read first and checked at the end, so one run shows every check that fails. Every line begins with
/// "BOTCHAT-ITEMS". Skipped unless HERMES_E2E_URL, HERMES_E2E_TOKEN and HERMES_E2E_BUNDLE are set.
@MainActor
final class BotChatItemsUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let botChat = "Bot Chat", ordinary = "Rewrite the nightly export job"
    /// Both, with a short name for the lines and the pictures. The ordinary one first: it's the control.
    private static let both = [(title: ordinary, short: "ordinary"), (title: botChat, short: "botchat")]

    private func say(_ what: String) { print("BOTCHAT-ITEMS \(what)") }
    private func nothing(_ why: String) -> XCTSkip { shot("not-tested"); return XCTSkip("NOT TESTED: \(why)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func list(_ found: [String]) -> String { found.isEmpty ? "none" : found.joined(separator: ", ") }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = "botchat-items-\(name)"; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("botchat-items-\(name).png"))
        }
    }

    private func launch(tab: String) throws {
        continueAfterFailure = false
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: bundle)
        // `<true/>`: the app reads All bots as a Bool, and "YES" is a String.
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", tab,
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-chats.allBots", "<true/>"]
        app.launch()
        guard app.windows.firstMatch.waitForExistence(timeout: 20) else { throw nothing("no window") }
        let size = app.windows.firstMatch.frame.size
        say("window \(Int(size.width))x\(Int(size.height))")
    }

    // MARK: Rows and menus

    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", title)).firstMatch
    }

    /// The row in the middle of its list, clear of the bars over and under it.
    private func shown(_ title: String) throws -> XCUIElement {
        let r = row(title), window = app.windows.firstMatch
        _ = r.waitForExistence(timeout: 30)
        func clear() -> Bool {
            r.exists && r.isHittable && r.frame.midY > window.frame.height * 0.2 && r.frame.midY < window.frame.height * 0.8
        }
        for (from, to) in [(0.65, 0.5), (0.35, 0.5)] {
            for _ in 0..<8 where !clear() {
                let x = r.exists ? r.frame.midX / window.frame.width : 0.5
                window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: from))
                    .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: to)))
                pause(0.6)
            }
        }
        guard clear() else { throw nothing("no row of '\(title)' in view") }
        return r
    }

    private func open(_ title: String) throws {
        try shown(title).tap()
        let pill = any("chat.titlePill")
        guard pill.waitForExistence(timeout: 15), pill.label.contains(title) else {
            throw nothing("'\(title)' didn't open (in front: \(pill.exists ? pill.label : "no chat"))")
        }
        pause(1.5)
    }

    /// Which of `labels` can be pressed now, by their whole label, or by its start where one ends in a colon. With a menu open
    /// only the menu's own buttons can be: what is behind it is covered.
    private func pressable(_ labels: [String]) -> [String] {
        labels.filter { label in
            app.buttons.matching(NSPredicate(format: label.hasSuffix(":") ? "label BEGINSWITH %@" : "label == %@", label))
                .allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        }
    }

    /// The items of the menu now open that are among `labels`. `sure` is one it always has: without it no menu is open.
    private func menu(_ what: String, sure: String, _ labels: [String]) throws -> [String] {
        let end = Date().addingTimeInterval(5)
        while pressable([sure]).isEmpty, Date() < end { pause(0.25) }
        pause(0.5)
        guard !pressable([sure]).isEmpty else { throw nothing("\(what) has no '\(sure)', so it isn't open") }
        let found = pressable(labels)
        say("\(what): \(list(found))")
        return found
    }

    /// The menu put away by a tap beside it.
    private func closeMenu(_ sure: String) throws {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap()
        let end = Date().addingTimeInterval(5)
        while !pressable([sure]).isEmpty, Date() < end { pause(0.25) }
        guard pressable([sure]).isEmpty else { throw nothing("the menu with '\(sure)' stayed open") }
        pause(0.6)
    }

    /// One place read in both chats: `all` is what the ordinary one has to show there, and the Bot Chat none of.
    private struct Place { let what: String, ordinary: [String], botChat: [String], all: [String] }

    /// The controls of every place first, and only then the checks, each of which is made whatever the others say.
    private func check(_ places: [Place]) throws {
        for p in places {
            let missing = p.all.filter { !p.ordinary.contains($0) }
            guard missing.isEmpty else { throw nothing("\(p.what) of an ordinary chat has no \(missing.joined(separator: ", "))") }
        }
        continueAfterFailure = true
        for p in places { XCTAssertEqual(p.botChat, [], "\(p.what) of a Bot Chat still offers \(p.botChat.joined(separator: ", "))") }
    }

    // MARK: Tests

    /// The chat's ... menu, the long press on its title, and its bot's card, which opens from the title in both.
    func testABotChatsOwnMenusLeaveTheItemsOut() throws {
        try launch(tab: "chats")
        let more = ["Bot info", "Rename chat", "Project:", "New Chat", "Close session"]
        var inMore: [[String]] = [], onPill: [[String]] = [], onCard: [[String]] = []
        for (title, short) in Self.both {
            try open(title)
            any("chat.more").tap()
            inMore.append(try menu("the menu (\(short))", sure: "Refresh usage", more))
            shot("menu-\(short)")
            try closeMenu("Refresh usage")
            any("chat.titlePill").press(forDuration: 0.9)
            onPill.append(try menu("the title's menu (\(short))", sure: "Bot info", ["Rename chat"]))
            shot("title-\(short)")
            try closeMenu("Bot info")
            any("chat.titlePill").tap()
            guard any("profile.close").waitForExistence(timeout: 10) else { throw nothing("the bot's card didn't open") }
            app.swipeUp(velocity: .fast)
            pause(1)
            let name = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Name'")).firstMatch
            guard name.waitForExistence(timeout: 5) else { throw nothing("the card shows no Name row") }
            let found = ["profile.rename", "profile.more"].filter { any($0).exists }
            say("the card (\(short)): \(list(found))")
            onCard.append(found)
            shot("card-\(short)")
            any("profile.close").tap()
            guard any("profile.close").waitForNonExistence(timeout: 5) else { throw nothing("the card stayed open") }
            // On an iPad the list stands beside the chat, with no way back to press.
            if !row(Self.botChat).isHittable, let back = app.appBack(timeout: 3) { back.tap(); pause(1) }
        }
        try check([Place(what: "the menu", ordinary: inMore[0], botChat: inMore[1], all: more),
                   Place(what: "the title's menu", ordinary: onPill[0], botChat: onPill[1], all: ["Rename chat"]),
                   Place(what: "the card", ordinary: onCard[0], botChat: onCard[1], all: ["profile.rename", "profile.more"])])
    }

    /// Its row in Chats: the long press, both swipes, and Select with its count.
    func testABotChatsRowLeavesTheItemsOut() throws {
        try launch(tab: "chats")
        let held = ["Archive", "Move to Project", "Select", "Delete"]
        var inMenu: [[String]] = [], swiped: [[String]] = []
        for (title, short) in Self.both {
            try shown(title).press(forDuration: 1.1)
            inMenu.append(try menu("the row's menu (\(short))", sure: "Open", held))
            shot("row-\(short)")
            try closeMenu("Open")
            var found: [String] = []
            for (label, from, to) in [("Delete", 0.8, 0.35), ("Archive", 0.2, 0.65)] {
                let r = try shown(title)
                r.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: r.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)))
                pause(0.8)
                found += pressable([label])
                shot("swipe-\(label.lowercased())-\(short)")
                // Back, where the swipe opened something, so nothing is left open under the next touch.
                if !pressable(["Delete", "Archive", "Pin", "Unpin"]).isEmpty {
                    r.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
                        .press(forDuration: 0.05, thenDragTo: r.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5)))
                    pause(0.8)
                }
                guard pressable(["Delete", "Archive", "Pin", "Unpin"]).isEmpty else { throw nothing("a swipe on '\(title)' stayed open") }
                // With no swipe on its row, a drag that ends on it counts as a tap and opens the Bot Chat. The ordinary chat's never may.
                let pill = any("chat.titlePill")
                if pill.waitForExistence(timeout: 1) {
                    guard title == Self.botChat, pill.label.contains(title) else {
                        throw nothing("a swipe on '\(title)' opened a chat: \(pill.exists ? pill.label : "gone again")")
                    }
                    say("the swipe for \(label) (\(short)) opened the chat")
                    guard let back = app.appBack(timeout: 5) else { throw nothing("no Back from the chat a swipe opened") }
                    back.tap()
                    guard pill.waitForNonExistence(timeout: 5) else { throw nothing("Back left the chat a swipe opened in front") }
                    pause(1)
                }
            }
            say("the row's swipes (\(short)): \(list(found))")
            swiped.append(found)
        }

        // Select from the ordinary chat's menu: it's chosen then, and counted. Then a tap on the Bot Chat's row.
        try shown(Self.ordinary).press(forDuration: 1.1)
        _ = try menu("the row's menu, for Select", sure: "Open", ["Select"])
        app.buttons["Select"].firstMatch.tap()
        pause(1)
        guard try shown(Self.ordinary).isSelected, counted() == 1 else { throw nothing("Select didn't choose the ordinary chat and count it: \(counted().map { "\($0)" } ?? "no count")") }
        // By its place: a row that takes no tap may not count as one to press.
        let r = try shown(Self.botChat)
        r.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(0.6)
        let chosen = row(Self.botChat).isSelected, count = counted()
        say("Select: the Bot Chat is \(chosen ? "chosen" : "not chosen"), \(count.map { "\($0)" } ?? "none") counted")
        shot("select")
        guard let count else { throw nothing("Select's count wasn't read after the tap on the Bot Chat") }

        try check([Place(what: "the row's menu", ordinary: inMenu[0], botChat: inMenu[1], all: held),
                   Place(what: "the row's swipes", ordinary: swiped[0], botChat: swiped[1], all: ["Delete", "Archive"])])
        XCTAssertFalse(chosen, "Select chose the Bot Chat")
        XCTAssertEqual(count, 1, "Select counts \(count) with one ordinary chat chosen and the Bot Chat tapped")
    }

    /// The number in "2 Selected", the list's title while selecting.
    private func counted() -> Int? {
        let titles = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH ' Selected' OR identifier ENDSWITH ' Selected'"))
            .allElementsBoundByIndex.filter(\.exists).flatMap { [$0.label, $0.identifier] }
        return titles.compactMap { t in t.hasSuffix(" Selected") ? Int(t.dropLast(" Selected".count)) : nil }.first
    }

    /// Its row on a bot's page, where Delete is all a long press has: no Delete, and no empty menu either. The mock lists every
    /// chat under each of its bots.
    func testABotChatsRowOnTheBotsPageHasNoMenu() throws {
        try launch(tab: "bots")
        let card = any("bots.row.work")
        guard card.waitForExistence(timeout: 40) else { throw nothing("no card of the work bot") }
        card.tap()
        var found: [[String]] = []
        for (title, short) in Self.both {
            let r = try shown(title)
            guard app.appBack(timeout: 3) != nil else { throw nothing("the page's Back can't be reached before the press, so what covers it can't be told") }
            r.press(forDuration: 1.1)
            pause(1.2)
            let here = pressable(["Delete"])
            shot("page-row-\(short)")
            // A menu, an empty one too, covers the page's Back. A press that only opens the chat covers nothing.
            let opened = any("chat.titlePill").exists
            let covered = !opened && app.appBack(timeout: 0) == nil
            say("the page's row (\(short)): \(list(here)), \(opened ? "the chat opened" : covered ? "a menu or its preview is open" : "nothing is open")")
            found.append(here + (covered ? ["a menu"] : []))
            if covered {
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap()
                pause(1)
                guard pressable(["Delete"]).isEmpty else { throw nothing("the row's menu stayed open") }
            } else if opened, title != Self.botChat, let back = app.appBack(timeout: 3) { back.tap(); pause(1) }
        }
        try check([Place(what: "the page's row", ordinary: found[0], botChat: found[1], all: ["Delete", "a menu"])])
    }

    /// The mock's answer to a GET, or nil: refused, or none in time.
    private func ask(_ path: String) -> String? {
        let e = ProcessInfo.processInfo.environment
        guard let url = URL(string: (e["HERMES_E2E_URL"] ?? "") + path) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("Bearer \(e["HERMES_E2E_TOKEN"] ?? "")", forHTTPHeaderField: "Authorization")
        let done = expectation(description: path), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data { answer.set(String(decoding: data, as: UTF8.self)) }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 8)
        return answer.get()
    }

    /// The notices "Message from `sender`" in the open chat: how many are read, and how many of them are buttons.
    private func notices(from sender: String, _ short: String) throws -> (read: Int, buttons: Int) {
        guard app.buttons["show message"].firstMatch.waitForExistence(timeout: 10) else { throw nothing("no notice in the \(short) chat") }
        let match = NSPredicate(format: "label BEGINSWITH %@", "Message from \(sender)")
        let found = (read: app.descendants(matching: .any).matching(match).count, buttons: app.buttons.matching(match).count)
        say("notices (\(short)): \(found.read) read, \(found.buttons) of them buttons")
        shot("notice-\(short)")
        guard found.read > 0 else { throw nothing("no 'Message from \(sender)' to read in the \(short) chat") }
        return found
    }

    /// "Message from default" in the work bot's Bot Chat is a line to read (#347): no button, and its words still unfold. In an
    /// ordinary chat such a notice opens the other bot's chat, and has to be a button there: the mock has none in one, so it's
    /// written first, by a turn, and read after a new start of the app.
    func testANoticeInABotChatOpensNothing() throws {
        try launch(tab: "chats")
        try open(Self.ordinary)
        let id = "20260921_093355_d4e5f6"
        var started = false
        // The mock starts a turn only in a chat the app has open. These words give a short reply that asks for nothing.
        for _ in 0..<15 where !started {
            pause(1)
            started = ask("/mock/start-turn?session=\(id)&prompt=Message+from+work:+the+power+rankings+are+ready.") != nil
        }
        guard started else { throw nothing("no turn could be started in the ordinary chat") }
        var kept = false
        for _ in 0..<30 where !kept { pause(1); kept = ask("/api/sessions/\(id)/messages")?.contains("Message from work: the power rankings") == true }
        guard kept else { throw nothing("the ordinary chat's turn wasn't kept") }
        DuoTestHelpers.declineNotificationsIfAsked("the ordinary chat's turn")
        app.terminate()
        try launch(tab: "chats")
        try open(Self.ordinary)
        let ordinary = try notices(from: "work", "ordinary")
        guard ordinary.buttons > 0 else { throw nothing("a notice in an ordinary chat is no button, so the Bot Chat's says nothing") }
        // On an iPad the list stands beside the chat, with no way back to press.
        if !row(Self.botChat).isHittable, let back = app.appBack(timeout: 3) { back.tap(); pause(1) }

        try open(Self.botChat)
        let buttons = try notices(from: "default", "botchat").buttons
        let show = app.buttons["show message"].firstMatch
        show.tap()
        let unfolds = app.buttons["hide message"].firstMatch.waitForExistence(timeout: 5)
        shot("notice-open")
        continueAfterFailure = true
        XCTAssertEqual(buttons, 0, "a notice in a Bot Chat is still a button")
        XCTAssertTrue(unfolds, "'show message' unfolded nothing")
    }
}

/// One text, handed from URLSession's queue to the test.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    func set(_ new: String) { lock.lock(); text = new; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return text }
}
