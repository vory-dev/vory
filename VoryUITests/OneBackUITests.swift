import XCTest

/// On the open iPhone Duo a chat has exactly one Back, whichever way it was opened, and that Back leads to the page before
/// it (vory-dev/vory#1011: it had two, the system's and the app's own under it). The ways, each a test of its own: a row on
/// a bot's page, a row on Home, and the New Message sheet and then `/new` in its chat. In the Chats page the list's Show Sidebar is
/// the way back, so a chat has no Back there. The same on Bots for a page that's opened from the list: New chat in a bot's menu, and a
/// group chat (#725).
/// For a Duo that is open, in any pose; every Back found is printed with its frame (ONE-BACK). A way that can't be walked is
/// NOT TESTED, by its name. Skipped unless HERMES_E2E_URL / TOKEN / BUNDLE are set; HERMES_E2E_LOOK=dark for dark, else light.
@MainActor
final class OneBackUITests: XCTestCase {
    private var app: XCUIApplication!
    private let groupName = "One Back group"
    private let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= end { return false }
            pause(0.25)
        }
        return true
    }

    private func notTested(_ way: String, _ why: String) -> XCTSkip {
        DuoTestHelpers.capturePicture(self, name: "one-back-not-tested", app: app)
        print("NOT TESTED \(way): \(why)")
        return XCTSkip("NOT TESTED \(way): \(why)")
    }

    // MARK: Setting up

    private var mock: (url: String, token: String, bundle: String)? {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { return nil }
        return (url, token, bundle)
    }

    /// The app on `tab`, on a Duo that is open: anything else is not this test's.
    private func launch(on tab: String, way: String) throws {
        guard let mock else { throw XCTSkip("NOT TESTED \(way): needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        continueAfterFailure = true
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: mock.bundle)
        app.launchArguments = ["-vory-demo-gateway", mock.url, mock.token, "Workshop", "-companionPromptShown", "YES", "-launchTab", tab,
                               "-restore.openChat", "none", "-colorSchemePreference", look, "-home.allBots", "YES"]
        app.launch()
        guard app.windows.firstMatch.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED \(way): no window") }
        pause(2)
        guard DuoTestHelpers.isOpenDuo(app) else { throw notTested(way, "not an open Duo: window \(app.windows.firstMatch.frame)") }
        let window = app.windows.firstMatch.frame
        print("ONE-BACK \(way): open Duo, \(window.width > window.height ? "on its side" : "upright"), \(look), window \(window)")
    }

    private final class Answer: @unchecked Sendable { var status = 0 }

    /// A group chat on the mock, which lists none of its own.
    private func makeGroup(_ way: String) throws {
        guard let mock, let address = URL(string: mock.url + "/api/_mock/rooms") else {
            throw XCTSkip("NOT TESTED \(way): needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        var request = URLRequest(url: address, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": groupName, "handles": ["default", "work"]])
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            answer.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard answer.status == 200 else { throw XCTSkip("NOT TESTED \(way): the mock made no group chat (\(answer.status))") }
    }

    /// The first of `query` that a finger can reach, with the page scrolled up to it.
    private func reachable(_ query: XCUIElementQuery, scrolls: Int = 6) -> XCUIElement? {
        guard query.firstMatch.waitForExistence(timeout: 20) || scrolls > 0 else { return nil }
        for turn in 0...scrolls {
            if let found = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return found }
            if turn < scrolls { DuoTestHelpers.swipeWindow(app, up: true, tag: "one-back") }
        }
        return nil
    }

    // MARK: Judging

    /// Every Back on the screen: the system's, the app's own on a chat, a page or a group chat, or one by its name. One
    /// button can be in the tree twice, so the same id in the same place counts once. Two buttons with different ids in one
    /// place are two.
    private func backs(_ way: String) -> [(id: String, frame: CGRect)] {
        let window = app.windows.firstMatch.frame
        let query = app.buttons.matching(NSPredicate(format: "identifier IN {'BackButton', 'chat.back', 'page.back', 'group.back'} OR label == 'Back'"))
        var found: [(id: String, frame: CGRect)] = []
        for back in query.allElementsBoundByIndex where back.exists {
            let id = back.identifier, frame = back.frame
            print("ONE-BACK \(way): Back id '\(id)' label '\(back.label)' frame \(frame) hittable \(back.isHittable)")
            guard !frame.isEmpty, window.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            guard !found.contains(where: { $0.frame.intersects(frame) && ($0.id == id || $0.id.isEmpty || id.isEmpty) }) else { continue }
            found.append((id, frame))
        }
        return found
    }

    /// The chat is on the screen, with the bar it ends up with: the app's own Back came a moment after the chat did.
    private func chatOpened(_ way: String, header: String = "chat.titlePill") throws {
        guard element(header).waitForExistence(timeout: 20) else { throw notTested(way, "the chat didn't open: no \(header)") }
        pause(2)
        DuoTestHelpers.capturePicture(self, name: "one-back-\(way.replacingOccurrences(of: " ", with: "-"))-\(look)", app: app)
    }

    /// Exactly one Back, and a tap on it leads to `before`.
    private func judge(_ way: String, leadsTo place: String, _ before: () -> Bool) {
        let found = backs(way)
        print("ONE-BACK \(way): \(found.count) in all")
        XCTAssertEqual(found.count, 1, "\(way): exactly one Back belongs on the chat, found \(found.map { "\($0.id) \($0.frame)" })")
        guard let back = app.appBack(ids: ["BackButton", "chat.back", "page.back", "group.back"], timeout: 5) else {
            return XCTFail("\(way): no Back that a finger can reach")
        }
        back.tap()
        let there = wait(10, until: before)
        print("ONE-BACK \(way): Back led to \(place): \(there ? "yes" : "no")")
        XCTAssertTrue(there, "\(way): Back didn't lead to \(place)")
    }

    /// The only page beside the Bots tab's list: no Back, and the list there, or one tap on Show Sidebar away.
    private func judgeBesideTheList(_ way: String, row: XCUIElement) throws {
        let found = backs(way), shows = { row.exists && row.isHittable }, there = shows()
        print("ONE-BACK \(way): \(found.count) in all, the list \(there ? "beside it" : "away")")
        XCTAssertEqual(found.count, 0, "\(way): no Back belongs on the only page beside the list, found \(found.map { "\($0.id) \($0.frame)" })")
        guard !there else { return }
        let show = app.buttons["Show Sidebar"].firstMatch
        guard show.exists, show.isHittable else { return XCTFail("\(way): no list and no way to it") }
        show.tap()
        XCTAssertTrue(wait(10, until: shows), "\(way): Show Sidebar doesn't bring the list")
    }

    // MARK: The ways in

    private var chatGone: Bool { !element("chat.titlePill").exists }

    private var diskCleanup: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')"))
    }

    /// The page the row was tapped on is in front again.
    private var rowsPageInFront: Bool { chatGone && diskCleanup.allElementsBoundByIndex.contains { $0.exists && $0.isHittable } }

    func testAChatFromABotsPageHasOneBack() throws {
        let way = "a bot page"
        try launch(on: "bots", way: way)
        let card = element("bots.row.default")
        guard card.waitForExistence(timeout: 40) else { throw notTested(way, "no card of the default bot") }
        card.tap()
        let profile = app.staticTexts["Profile"].firstMatch
        guard profile.waitForExistence(timeout: 10) else { throw notTested(way, "the bot's page didn't open") }
        guard let row = reachable(diskCleanup) else { throw notTested(way, "no Disk cleanup row on the bot's page") }
        row.tap()
        try chatOpened(way)
        judge(way, leadsTo: "the bot's page") { self.rowsPageInFront && profile.exists && profile.isHittable }
    }

    func testANewChatFromABotsMenuHasTheListAndNoBack() throws {
        let way = "a bot menu"
        try launch(on: "bots", way: way)
        let card = element("bots.row.default")
        guard card.waitForExistence(timeout: 40) else { throw notTested(way, "no card of the default bot") }
        card.press(forDuration: 1.2)
        let new = app.buttons["New chat"].firstMatch
        guard new.waitForExistence(timeout: 8) else { throw notTested(way, "no New chat in the bot's menu") }
        new.tap()
        try chatOpened(way)
        try judgeBesideTheList(way, row: card)
    }

    func testAChatFromHomeHasOneBack() throws {
        let way = "Home"
        try launch(on: "dashboard", way: way)
        guard app.staticTexts["Pick up where you left off"].firstMatch.waitForExistence(timeout: 40) else { throw notTested(way, "no Pick up card on Home") }
        guard let row = reachable(diskCleanup) else { throw notTested(way, "no Disk cleanup row on Home") }
        row.tap()
        try chatOpened(way)
        judge(way, leadsTo: "Home") { self.rowsPageInFront }
    }

    /// The sheet's chat first, on Home. Then `/new` puts a second chat over it, whose one Back leads to the first, and that
    /// one's to Home.
    func testAChatFromNewMessageAndOneOverItHaveOneBack() throws {
        let way = "New Message", over = "new over a chat"
        // The mock answers this with one line. Most other words bring an approval card, which stands in the message field's place.
        let words = "Short link"
        try launch(on: "dashboard", way: way)
        let compose = element("chats.new")
        guard compose.waitForExistence(timeout: 40), wait(5, until: { compose.isHittable }) else { throw notTested(way, "no Compose on Home") }
        compose.tap()
        let close = element("newchat.close"), text = app.textViews.matching(identifier: "newchat.text").firstMatch
        guard close.waitForExistence(timeout: 10), text.waitForExistence(timeout: 8) else { throw notTested(way, "New Message didn't open") }
        text.tap()
        text.typeText(words)
        let sheetSend = element("newchat.send")
        guard wait(5, until: { sheetSend.exists && sheetSend.isEnabled && sheetSend.isHittable }) else { throw notTested(way, "no Send in New Message") }
        sheetSend.tap()
        declineNotifications("after the sheet's Send")
        guard close.waitForNonExistence(timeout: 10) else { throw notTested(way, "New Message didn't close after Send") }
        try chatOpened(way)
        let found = backs(way)
        print("ONE-BACK \(way): \(found.count) in all")
        XCTAssertEqual(found.count, 1, "\(way): exactly one Back belongs on the chat, found \(found.map { "\($0.id) \($0.frame)" })")

        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        let onHome = { self.chatGone && compose.exists && compose.isHittable }
        guard message.waitForExistence(timeout: 10) else { throw notTested(over, "the first chat doesn't show its message, so the two chats can't be told apart") }
        // The reply ends first: Stop stands in Send's place while it runs.
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "every shard matched")).firstMatch
        guard reply.waitForExistence(timeout: 30) else { throw notTested(over, "no reply in the first chat") }
        _ = app.buttons["Stop"].firstMatch.waitForNonExistence(timeout: 60)
        let field = app.focusComposer(timeout: 10)
        guard field.exists else { throw notTested(over, "no message field") }
        field.typeText("/new"); pause(1)
        let send = element("composer.send")
        guard wait(5, until: { send.exists && send.isEnabled && send.isHittable }) else { throw notTested(over, "no Send for /new") }
        send.tap()
        guard wait(15, until: { !message.exists && self.element("chat.titlePill").exists }) else { throw notTested(over, "/new brought no new chat") }
        try chatOpened(over)
        judge(over, leadsTo: "the first chat") { message.exists && message.isHittable }
        judge("\(way), after the second chat", leadsTo: "Home", onHome)
    }

    /// The first message can bring the question about notifications: Don't Allow, before anything else is touched.
    private func declineNotifications(_ tag: String) {
        for _ in 0..<4 {
            pause(0.5)
            if !DuoTestHelpers.handleAlerts(app: app, tag: tag).isEmpty { return }
        }
    }

    /// A group chat has its own title, so its result is its own too.
    func testAGroupChatHasTheListAndNoBack() throws {
        let way = "group chat"
        try makeGroup(way)
        try launch(on: "bots", way: way)
        guard element("bots.row.default").waitForExistence(timeout: 40) else { throw notTested(way, "no bots") }
        // By its id: the open group's title has the name too.
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label CONTAINS %@", groupName))
        guard let group = reachable(card) else { throw notTested(way, "the group chat isn't listed on Bots") }
        group.tap()
        try chatOpened(way, header: "group.header")
        try judgeBesideTheList(way, row: card.firstMatch)
    }

    /// The Chats page: no Back in a chat, with the list beside it or hidden, and one Show Sidebar once it is hidden.
    func testAChatInChatsHasShowSidebarAndNoBack() throws {
        let way = "Chats"
        try launch(on: "chats", way: way)
        let rows = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'"))
        guard rows.firstMatch.waitForExistence(timeout: 40), let row = rows.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            throw notTested(way, "no Disk cleanup row in Chats")
        }
        row.tap()
        try chatOpened(way)
        let beside = backs("\(way), the list as it is")
        XCTAssertTrue(beside.isEmpty, "\(way): a Back beside the list's own button: \(beside)")
        // Upright the list goes by itself as the chat opens.
        let hide = app.buttons["Hide Sidebar"].firstMatch, show = app.buttons.matching(identifier: "Show Sidebar")
        if hide.exists, hide.isHittable { hide.tap(); pause(1.5) }
        guard show.firstMatch.waitForExistence(timeout: 8) else { throw notTested(way, "the list can't be hidden: no Show Sidebar") }
        let hidden = backs("\(way), the list hidden")
        let shows = show.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        print("ONE-BACK \(way): the list hidden, \(hidden.count) Back, \(shows.count) Show Sidebar")
        XCTAssertTrue(hidden.isEmpty, "\(way): a Back beside Show Sidebar: \(hidden)")
        XCTAssertEqual(shows.count, 1, "\(way): exactly one Show Sidebar is the way back to the list")
        shows.first?.tap()
        XCTAssertTrue(wait(8, until: { rows.allElementsBoundByIndex.contains { $0.isHittable } }), "\(way): Show Sidebar didn't bring the list")
    }
}
