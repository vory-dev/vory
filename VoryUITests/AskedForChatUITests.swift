import XCTest

/// A chat asked for by a link (a widget's, the Live Activity's), where something stands in its way (#894):
///
/// - the app isn't running, and "Open Vory on" names another page than Chats: the chat stays in front all the same, also
///   once the Board, which waits for the gateway's word, is on the bar.
/// - the chat couldn't be opened: the same link has its page try again, over the list and beside it, with one page open.
/// - the chat is open, and Home is in front: the link shows that page again, with no second one.
///
/// Each round prints "ASKED RESULT <case> <n> PASS | FAIL | NOT TESTED" with what was read. The test fails on a FAIL and is
/// skipped on a NOT TESTED, never passed. How many pages are open is the Chats path's own count (`-vory-path-probe`).
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set: the mock gateway, whose fault switch it uses (`/mock/fault`).
@MainActor
final class AskedForChatUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""
    private var verdicts: [String] = []

    /// The link names no bot, so the gateway is asked for the chat's bot before its page can open it.
    private static let link = URL(string: "vory://chat/20260921_154212_a1b2c3")!
    private static let home = URL(string: "vory://home")!
    private static let failedTitles = ["Could not open chat", "Couldn't reach Workshop"]

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func shows(_ e: XCUIElement) -> Bool { e.exists && e.isHittable }
    private var dock: XCUIElement { byID("chat.dock") }
    private var chatInFront: Bool { shows(dock) }
    private var failed: Bool { Self.failedTitles.contains { app.staticTexts[$0].firstMatch.exists } }
    private var window: String { let f = app.windows.firstMatch.frame; return "\(Int(f.width))x\(Int(f.height))" }
    /// The path's readout: "count N", then what happened to it, oldest first.
    private var path: [String] {
        let e = byID("debug.chatpath")
        return e.exists ? e.label.split(separator: "\n").map(String.init) : []
    }
    private var count: String { path.first ?? "unread" }
    /// The page in front as the app has it (`-vory-motion-probe`).
    private var page: String {
        let e = byID("debug.motionprobe.tab")
        return e.exists ? e.value as? String ?? "unread" : "unread"
    }

    private func wait(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(0.3)
        }
        return true
    }

    private func result(_ name: String, _ round: Int, _ verdict: String, _ why: String) {
        verdicts.append(verdict)
        print("ASKED RESULT \(name) \(round) \(verdict) | \(why); window \(window), \(path.joined(separator: " / "))")
    }

    private func settle() throws {
        XCTAssertFalse(verdicts.contains("FAIL"), "see the ASKED RESULT lines")
        if verdicts.isEmpty || verdicts.contains("NOT TESTED") { throw XCTSkip("NOT TESTED: see the ASKED RESULT lines") }
    }

    private func setUpApp(launchTab: String) throws {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        base = u
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        app.launchArguments = ["-vory-demo-gateway", u, t, "Workshop", "-companionPromptShown", "YES", "-launchTab", launchTab,
                               "-tabLayout", "dashboard,chats,kanban,settings", "-tabLayout.homeFirstApplied", "YES",
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-vory-path-probe", "-vory-motion-probe"]
    }

    /// The mock's fault switch, and whether it answered.
    private func fault(_ mode: String) -> Bool {
        guard let u = URL(string: "\(base)/mock/fault?mode=\(mode)") else { return false }
        // Not the test case's own: one that isn't met in time is a NOT TESTED here, not a failure of the test.
        let answered = XCTestExpectation(description: "fault \(mode)")
        URLSession.shared.dataTask(with: u) { _, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { answered.fulfill() }
        }.resume()
        return XCTWaiter().wait(for: [answered], timeout: 10) == .completed
    }

    /// The list stands beside the chat. The open Duo has no Back then; the iPad's clears the column.
    private var besideTheList: Bool { let f = app.windows.firstMatch.frame; return f.width > f.height || f.width >= 700 }

    /// The list is the page in front: one column, with no chat on it. The Duo has the system's Back.
    private func backToTheList() -> Bool {
        guard let back = app.appBack(ids: ["chat.back", "BackButton"], timeout: 10) else { return false }
        back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        return wait(10) { !chatInFront && count == "count 0" }
    }

    // MARK: The first screen

    /// A line of the round's own in the mock gateway's log, so the requests of one launch can be told from the others'.
    private func mark(_ name: String, _ round: Int, _ what: String) -> Bool {
        guard let u = URL(string: "\(base)/api/_mock/round-\(name)-\(round)-\(what)") else { return false }
        let answered = XCTestExpectation(description: "mark \(what)")
        URLSession.shared.dataTask(with: u) { _, r, _ in if r != nil { answered.fulfill() } }.resume()
        return XCTWaiter().wait(for: [answered], timeout: 10) == .completed
    }

    /// The link launches the app. Twelve seconds later the Board's wait for the gateway (eight at most) is over.
    /// A link brings no launch arguments, so a launch just before keeps them for that one (`-vory-test-keep-arguments`), and
    /// the readout has to say that they were used and are gone.
    private func launchedByTheLink(firstScreen: String, name: String) throws {
        var keeping = false
        for round in 1...3 {
            try setUpApp(launchTab: firstScreen)
            app.launchArguments.append("-vory-test-keep-arguments")
            app.launch()
            keeping = true
            guard byID("debug.chatpath").waitForExistence(timeout: 30) else {
                result(name, round, "NOT TESTED", "no path readout in the launch before"); continue
            }
            pause(2)
            app.terminate()
            guard app.wait(for: .notRunning, timeout: 10), mark(name, round, "begin") else {
                result(name, round, "NOT TESTED", "the launch before didn't end, or the mock didn't answer"); continue
            }
            app.open(Self.link)
            guard byID("debug.chatpath").waitForExistence(timeout: 30) else {
                result(name, round, "NOT TESTED", "no path readout: the app didn't start as asked"); continue
            }
            pause(12)
            guard mark(name, round, "end"), path.contains(where: { $0.hasSuffix(" arguments kept") }) else {
                result(name, round, "NOT TESTED", "the launch didn't say it used the kept arguments, or the mock didn't answer"); continue
            }
            keeping = false
            let front = chatInFront, shown = page, pages = count
            guard front else {
                // On Chats with no chat on it, the gateway may be what's missing, not the page in front.
                let known = shown == firstScreen || pages == "count 1"
                result(name, round, known ? "FAIL" : "NOT TESTED", "the chat isn't in front: the page is \(shown), \(pages)"); continue
            }
            guard pages == "count 1" else { result(name, round, "FAIL", "the chat is in front, over \(pages)"); continue }
            let beside = besideTheList
            guard beside || backToTheList() else { result(name, round, "FAIL", "Back from the chat isn't the list"); continue }
            if firstScreen == "kanban" {
                let onBar = byID("tab.kanban").exists || app.buttons["Board"].firstMatch.exists
                guard onBar else { result(name, round, "NOT TESTED", "the Board never came on the bar"); continue }
            }
            result(name, round, "PASS", "the chat was in front at 12 s, "
                   + (beside ? "beside the list, with \(pages); Back isn't checked there" : "and Back is the list"))
        }
        // Kept for a launch that never came: any launch takes them out of the settings.
        if keeping { try setUpApp(launchTab: "chats"); app.launch(); pause(2); app.terminate() }
        try settle()
    }

    func testALinkThatLaunchesTheAppStaysInFrontOfHome() throws { try launchedByTheLink(firstScreen: "dashboard", name: "home") }
    func testALinkThatLaunchesTheAppStaysInFrontOfTheBoard() throws { try launchedByTheLink(firstScreen: "kanban", name: "board") }

    // MARK: A chat that couldn't be opened

    private func triedAgainByTheSameLink(beside: Bool, name: String) throws {
        for round in 1...3 {
            try setUpApp(launchTab: "chats")
            app.launch()
            defer { _ = fault("none") }
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
            guard row.waitForExistence(timeout: 40) else { result(name, round, "NOT TESTED", "no chat list"); continue }
            guard besideTheList == beside else { result(name, round, "NOT TESTED", "the other layout"); continue }
            pause(2)
            guard fault("origin") else { result(name, round, "NOT TESTED", "the mock's fault switch didn't answer"); continue }
            app.open(Self.link)
            guard wait(20, until: { failed }) else { result(name, round, "NOT TESTED", "the first open didn't fail"); continue }
            guard fault("none") else { result(name, round, "NOT TESTED", "the mock's fault switch didn't answer"); continue }
            // The gateway is back, and the page doesn't try by itself.
            pause(6)
            let was = path
            guard failed, was.first == "count 1", let mark = was.last else {
                result(name, round, "NOT TESTED", "before the second link: failed \(failed), \(count)"); continue
            }
            app.open(Self.link)
            let opened = wait(20) { chatInFront && !failed }
            pause(2)
            guard path.contains(mark) else { result(name, round, "NOT TESTED", "the readout isn't the same launch's"); continue }
            result(name, round, opened && count == "count 1" ? "PASS" : "FAIL",
                   "after the second link: the chat is \(opened ? "open" : "not open"), failed \(failed), \(count)")
        }
        try settle()
    }

    func testTheSameLinkTriesAFailedChatAgainOverTheList() throws { try triedAgainByTheSameLink(beside: false, name: "over") }
    func testTheSameLinkTriesAFailedChatAgainBesideTheList() throws { try triedAgainByTheSameLink(beside: true, name: "beside") }

    // MARK: A chat left open

    /// Opened from its row (rounds 1 to 3) and by the link (4 and 5): the two put it on the path in their own ways. Each round
    /// is a launch of its own, as a second page would stay for the next one.
    func testALinkToTheChatLeftOpenAddsNoSecondPage() throws {
        for round in 1...5 {
            try setUpApp(launchTab: "chats")
            app.launch()
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
            guard row.waitForExistence(timeout: 40) else { result("left", round, "NOT TESTED", "no chat list"); continue }
            if round <= 3 { row.tap() } else { app.open(Self.link) }
            guard wait(20, until: { chatInFront }), count == "count 1" else {
                result("left", round, "NOT TESTED", "the chat didn't open to begin with"); continue
            }
            pause(2)
            app.open(Self.home)
            guard wait(20, until: { page == "dashboard" && !chatInFront }), count == "count 1" else {
                result("left", round, "NOT TESTED", "Home isn't in front with the chat left open"); continue
            }
            pause(1)
            app.open(Self.link)
            let back = wait(20) { chatInFront && page == "chats" }
            pause(2)
            result("left", round, back && count == "count 1" ? "PASS" : "FAIL",
                   "opened \(round <= 3 ? "from its row" : "by the link"), after the link: the chat is \(back ? "" : "not ")in front, \(count)")
        }
        try settle()
    }
}
