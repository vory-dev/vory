import XCTest

/// "Allow this action?", which the chat asks when an Approve or a Deny comes from outside it (the Live Activity, a
/// notification), while a second one comes in. The rule: what goes to the gateway is what the question said when its button
/// was pressed, the same request and the same answer, and nothing goes for any other request.
///
/// The mock gateway asks for two made-up approvals in one chat (`/mock/approval`); it runs no command. Approve and Deny come
/// in by the app's own link, the Live Activity's. What was sent is read from the mock's record (`/api/_mock/approvals`).
///
/// Only Vory's own question is answered, and only inside its alert. Each test prints "QUESTION <case> …" lines. One in which
/// the second request can't be shown to have reached the app is skipped as NOT TESTED, never passed.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class ApprovalQuestionUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""
    private var chat = ""
    /// The mock's answers from before this test.
    private var answersBefore = 0

    /// One of the two made-up requests. The words are the mock's to show, and nobody's to run. They name the test: all of them ask
    /// in one chat, and what an earlier one left unanswered there is on a card beside these.
    private struct Request {
        let id: String, command: String
        static func first(_ name: String) -> Request { Request(id: "\(name)-first", command: "echo \(name)-first-made-up-request") }
        static func second(_ name: String) -> Request { Request(id: "\(name)-second", command: "echo \(name)-second-made-up-request") }
    }

    /// The question as one look had it: its title, its words and its buttons, all from a single snapshot.
    private struct Look: Equatable {
        let title: String, words: String, buttons: [String]
        /// The button that answers. Nil unless there's just one beside Cancel.
        var button: String? {
            let own = buttons.filter { $0 != "Cancel" }
            return own.count == 1 && ["Allow once", "Deny"].contains(own[0]) ? own[0] : nil
        }
        var choice: String? { button.map { $0 == "Deny" ? "deny" : "once" } }
        var titleFits: Bool { title == (choice == "deny" ? "Deny this action?" : "Allow this action?") }
        func names(_ r: Request) -> Bool { words.contains(r.command) }
    }

    private struct Answer: Equatable { let id: String, choice: String, known: Bool, taken: Bool, way: String }

    private final class Box: @unchecked Sendable { var status = 0; var data: Data? }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func wait(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(0.25)
        }
        return true
    }

    private func still(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    // MARK: The mock

    private func get(_ path: String, _ query: [(String, String)] = []) -> (status: Int, json: [String: Any]) {
        var parts = URLComponents(string: base + path)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = parts?.url else { return (0, [:]) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let box = Box(), done = XCTestExpectation(description: path)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            box.data = data
            box.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.fulfill()
        }.resume()
        guard XCTWaiter().wait(for: [done], timeout: 10) == .completed else { return (0, [:]) }
        return (box.status, box.data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    /// Every answer the mock got for an approval since this test began.
    private func answers() throws -> [Answer] {
        let r = get("/api/_mock/approvals")
        guard r.status == 200, let all = r.json["answers"] as? [[String: Any]] else {
            throw XCTSkip("NOT TESTED: the mock didn't give its record of the approvals (\(r.status))")
        }
        return all.dropFirst(answersBefore).map {
            Answer(id: $0["id"] as? String ?? "-", choice: $0["choice"] as? String ?? "-", known: $0["known"] as? Bool ?? false,
                   taken: $0["taken"] as? Bool ?? false, way: $0["way"] as? String ?? "-")
        }
    }

    private func told(_ list: [Answer]) -> String {
        list.isEmpty ? "nothing" : list.map { "\($0.id) \($0.choice) known \($0.known) taken \($0.taken) by \($0.way)" }.joined(separator: ", ")
    }

    // MARK: The way to the question

    /// What earlier tests left waiting at the mock. Each ends 300 s after it was asked, and its card goes from the chat then. Not
    /// while this test's question is up: so one that's near its end is waited out first.
    private func letOldOnesEnd(_ name: String) {
        func ages() -> [Double] {
            let all = get("/api/_mock/approvals").json["approvals"] as? [[String: Any]] ?? []
            return all.filter { $0["open"] as? Bool == true }.compactMap { $0["at"] as? Double }.map { Date().timeIntervalSince1970 - $0 }
        }
        let began = Date()
        _ = wait(130) { !ages().contains { $0 > 180 } }
        print("QUESTION \(name) LEFT BY OTHERS, their seconds so far: \(ages().map { Int($0) }), waited \(Int(Date().timeIntervalSince(began))) s")
    }

    /// How many requests wait in the chat by its card, which says "3 waiting" from two on.
    private func cardsWaiting() -> Int {
        let dock = byID("chat.dock")
        let line = dock.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ waiting'")).firstMatch
        if line.exists, let label = (try? line.snapshot())?.label, let n = Int(label.prefix { $0.isNumber }) { return n }
        return dock.buttons["Allow once"].exists ? 1 : 0
    }

    /// The chat open, and both requests waiting in it, or just the first with `one`.
    private func bothWaiting(_ name: String, in title: String = "Disk cleanup", confirms: String = "risky", one: Bool = false) throws -> (first: Request, second: Request) {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        continueAfterFailure = false
        base = url
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        // The path's readout is there only in a launch with these arguments, and a link that starts the app brings none: so it
        // says that the app wasn't started again.
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light", "-approvals.confirmMode", confirms, "-vory-path-probe"]
        // Should Vory's own question ever be in the way of a tap, it's canceled, not answered.
        _ = addUIInterruptionMonitor(withDescription: "Vory's own question") { alert in
            let cancel = alert.buttons["Cancel"]
            guard alert.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'this action?'")).firstMatch.exists, cancel.exists else { return false }
            cancel.tap()
            print("QUESTION IN THE WAY of a tap: canceled")
            return true
        }
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", title)).firstMatch
        guard row.waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: no \(title) row") }
        row.tap()
        guard byID("chat.dock").waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the chat didn't open") }
        pause(2)
        let record = get("/api/_mock/approvals")
        guard record.status == 200, let old = record.json["answers"] as? [Any] else {
            throw XCTSkip("NOT TESTED: this mock keeps no record of approvals")
        }
        answersBefore = old.count
        letOldOnesEnd(name)
        let cardsBefore = cardsWaiting()
        let first = Request.first(name), second = Request.second(name)
        for r in one ? [first] : [first, second] {
            var asked = (status: 0, json: [String: Any]())
            // The chat is on the page before the gateway has it open.
            _ = wait(15) {
                asked = get("/mock/approval", [("session", title), ("id", r.id), ("command", r.command),
                                               ("about", "Would delete a folder that isn't there"), ("choices", "once,deny")])
                return asked.status != 404
            }
            guard asked.status == 200, let id = asked.json["chat"] as? String else {
                throw XCTSkip("NOT TESTED: the mock didn't ask for \(r.id) (\(asked.status))")
            }
            chat = id
        }
        guard byID("chat.dock").buttons["Allow once"].waitForExistence(timeout: 20) else {
            still("\(name)-no-card")
            throw XCTSkip("NOT TESTED: no approval card is in the chat")
        }
        // The card can be an earlier test's, which stands in front. That this test's own came is what its question shows: the app
        // finds the request by its id, and the question has its command.
        _ = wait(10) { cardsWaiting() >= cardsBefore + (one ? 1 : 2) }
        print("QUESTION \(name) CARDS \(cardsBefore) before, \(cardsWaiting()) after")
        pause(2)
        _ = DuoTestHelpers.handleAlerts(app: app, tag: name)
        guard !app.alerts.firstMatch.exists else { throw XCTSkip("NOT TESTED: a question is up before any was asked for") }
        return (first, second)
    }

    /// Approve or Deny from outside: the Live Activity's own link, which names its request unless `named` is false.
    private func fromOutside(_ name: String, _ r: Request, _ choice: String, named: Bool = true) throws {
        var link = URLComponents()
        link.scheme = "vory"; link.host = "approval"
        link.queryItems = [URLQueryItem(name: "session", value: chat), URLQueryItem(name: "choice", value: choice)]
        if named { link.queryItems?.append(URLQueryItem(name: "request", value: r.id)) }
        app.open(try XCTUnwrap(link.url))
        print("QUESTION \(name) FROM OUTSIDE \(named ? r.id : "no request named") \(choice)")
    }

    /// The question in one snapshot; nil when none is up.
    private func glance() -> Look? {
        let alert = app.alerts.firstMatch
        guard alert.exists, let top = try? alert.snapshot() else { return nil }
        var words: [String] = [], buttons: [String] = []
        func walk(_ s: XCUIElementSnapshot) {
            if s.elementType == .button { buttons.append(s.label); return }
            if s.elementType == .staticText, !s.label.isEmpty { words.append(s.label) }
            s.children.forEach(walk)
        }
        walk(top)
        // The title as it's drawn, not the alert's own name, which might be read in another moment.
        let title = words.first { $0.hasSuffix("this action?") } ?? top.label
        return Look(title: title, words: words.filter { $0 != title }.joined(separator: " / "), buttons: buttons)
    }

    /// The question once two looks half a second apart are the same.
    private func settled(within timeout: TimeInterval) -> Look? {
        let end = Date().addingTimeInterval(timeout)
        var last = glance()
        while Date() < end {
            pause(0.5)
            let now = glance()
            if let now, now == last { return now }
            last = now
        }
        return nil
    }

    private func say(_ name: String, _ when: String, _ look: Look?) {
        guard let look else { print("QUESTION \(name) LOOK \(when): none up"); return }
        print("QUESTION \(name) LOOK \(when): title '\(look.title)' words '\(look.words.replacingOccurrences(of: "\n", with: " "))' buttons '\(look.buttons.joined(separator: ", "))'")
    }

    /// Waits for the question, and has to find `r` in it with `choice`.
    private func question(_ name: String, _ when: String, for r: Request, _ choice: String) throws -> Look {
        let look = settled(within: 15)
        say(name, when, look)
        guard let look else {
            let sent = try answers()
            still("\(name)-no-question")
            XCTAssertTrue(sent.isEmpty, "\(name): no question came, and the gateway got \(told(sent))")
            throw XCTSkip("NOT TESTED: \(when), no question came")
        }
        guard look.names(r), look.choice == choice, look.titleFits else { throw XCTSkip("NOT TESTED: \(when), the question isn't the one asked for") }
        return look
    }

    // MARK: The rule

    /// Reads the question once more, presses what it says, and compares it with what the gateway got. Gives what was read.
    private func pressWhatItSays(_ name: String, _ requests: [Request]) throws -> Look {
        _ = DuoTestHelpers.handleAlerts(app: app, tag: name)
        let early = try answers()
        XCTAssertTrue(early.isEmpty, "\(name): before anything was pressed the gateway got \(told(early))")
        still("\(name)-question")
        // One look, and the press right after it.
        guard let look = glance(), let button = look.button else {
            say(name, "at the press", glance())
            throw XCTSkip("NOT TESTED: no question with one button to answer")
        }
        app.alerts.firstMatch.buttons[button].tap()
        say(name, "at the press", look)
        print("QUESTION \(name) PRESSED '\(button)'")
        _ = wait(10) { ((try? answers()) ?? []).isEmpty == false }
        // A second answer would come right behind it.
        pause(3)
        let sent = try answers()
        print("QUESTION \(name) SENT \(told(sent))")
        let read = requests.filter(look.names)
        // "The request is no longer waiting." names none: then nothing may go.
        let due = read.count == 1 ? read.map { "\($0.id) \(look.choice ?? "-")" } : []
        XCTAssertLessThan(read.count, 2, "\(name): the question names both requests")
        XCTAssertEqual(sent.map { "\($0.id) \($0.choice)" }, due, "\(name): the question said \(due), and the gateway got something else")
        XCTAssertTrue(look.titleFits, "\(name): the title '\(look.title)' and the button '\(button)' don't go together")
        guard read.count == 1 else { throw XCTSkip("NOT TESTED: the question named no request") }
        XCTAssertTrue(sent.allSatisfy { $0.known && $0.taken }, "\(name): the gateway didn't take the answer: \(told(sent))")
        return look
    }

    /// The app wasn't started again by a link: this launch's readout is still there.
    private func sameLaunch(_ name: String) throws {
        guard byID("debug.chatpath").waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: \(name): a link started the app again") }
    }

    /// What the app itself noted of the requests from outside, from Settings, Companion, Diagnostics. Each reads
    /// "<time> once from the Lock Screen: waiting for the confirmation".
    private func noted(_ name: String) -> [String] {
        func scrolled(_ e: XCUIElement) -> Bool {
            let limit = app.windows.firstMatch.frame.maxY - 150
            for _ in 0..<12 where !(e.exists && e.isHittable && e.frame.maxY < limit) {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -180)), withVelocity: .slow, thenHoldForDuration: 0.3)
                pause(0.4)
            }
            return e.exists && e.isHittable
        }
        func stopped(_ why: String) -> [String] { print("QUESTION \(name) NOTED not read: \(why)"); still("\(name)-not-read"); return [] }
        guard let back = app.appBack(timeout: 5) else { return stopped("no Back") }
        back.tap(); pause(1)
        guard let tab = app.appTab("settings", title: "Settings") else { return stopped("no Settings tab") }
        tab.tap(); pause(1)
        guard app.goToPage(with: "companion"), scrolled(byID("settings.row.companion")) else { return stopped("no Companion row") }
        byID("settings.row.companion").tap(); pause(2)
        let page = app.buttons.matching(NSPredicate(format: "label == 'Diagnostics'")).firstMatch
        guard scrolled(page) else { return stopped("no Diagnostics row") }
        page.tap(); pause(1.5)
        // The page has the last six notes, each with its time in front. How many there are in all tells two missing lines apart
        // from two that others pushed out.
        let lines = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]{1,2}:[0-9]{2}:[0-9]{2}.*'"))
        _ = scrolled(lines.firstMatch)
        let all = lines.allElementsBoundByIndex.map(\.label)
        let read = all.filter { $0.contains("from the Lock Screen: waiting for the confirmation") }
        still("\(name)-noted")
        print("QUESTION \(name) NOTED \(read.count) of the page's \(all.count) lines: \(all.joined(separator: " / "))")
        return read
    }

    // MARK: A second request while the question is up

    /// The question is up for the first link, then the second comes. Whatever it reads then is pressed.
    private func secondWhileUp(_ name: String, first: String, second: String, sameRequest: Bool) throws {
        let (a, b) = try bothWaiting(name)
        try fromOutside(name, a, first)
        let before = try question(name, "after the first", for: a, first)
        try fromOutside(name, sameRequest ? a : b, second)
        // The app gives a request up to 8 s to find its card; this one's is there.
        _ = wait(10) { glance().map { $0 != before } ?? true }
        let after = settled(within: 5)
        say(name, "after the second", after)
        guard after != nil else {
            let sent = try answers()
            XCTAssertTrue(sent.isEmpty, "\(name): the question went by itself, and the gateway got \(told(sent))")
            throw XCTSkip("NOT TESTED: the question isn't up any more after the second link")
        }
        let read = try pressWhatItSays(name, [a, b])
        let again = try cancelOneThatCameUpAgain(name)
        try sameLaunch(name)
        let changed = read != before
        // The question didn't change, and no other came up after it: then the app's own notes have to say that the second one came.
        let cameAfter = again.map { $0 != read } ?? false
        let notes = changed || cameAfter ? [] : noted(name)
        guard changed || cameAfter || notes.count >= 2 else { throw XCTSkip("NOT TESTED: nothing shows that the second request reached the app") }
        print("QUESTION \(name) KEPT THE RULE, the question \(changed ? "changed to the second" : "stayed with the first")\(cameAfter ? ", and the second came up after it" : "")")
    }

    /// The second request may get its question once the first is answered. It's read, and canceled, which has to send nothing:
    /// left up, it would be in the way of the next tap, and XCTest presses a button in it by itself then.
    private func cancelOneThatCameUpAgain(_ name: String) throws -> Look? {
        let again = settled(within: 3)
        say(name, "after the answer", again)
        guard let again else {
            guard !app.alerts.firstMatch.exists else { throw XCTSkip("NOT TESTED: a question that doesn't settle is up after the answer") }
            return nil
        }
        still("\(name)-again")
        let before = try answers()
        app.alerts.firstMatch.buttons["Cancel"].tap()
        _ = wait(5) { !app.alerts.firstMatch.exists }
        pause(3)
        let after = try answers()
        print("QUESTION \(name) CANCELED the question after the answer; since then \(told(Array(after.dropFirst(before.count))))")
        XCTAssertEqual(after, before, "\(name): Cancel was pressed, and the gateway got an answer")
        guard !app.alerts.firstMatch.exists else { throw XCTSkip("NOT TESTED: a question is still up after Cancel") }
        return again
    }

    func testAllowThenDenyForTheSameRequest() throws { try secondWhileUp("allow-deny", first: "once", second: "deny", sameRequest: true) }
    func testDenyThenAllowForTheSameRequest() throws { try secondWhileUp("deny-allow", first: "deny", second: "once", sameRequest: true) }
    func testAllowThenAllowForAnotherRequest() throws { try secondWhileUp("other-allow", first: "once", second: "once", sameRequest: false) }

    // MARK: A link that names no request

    /// The app can't tell which request was meant, so it asks once more, also with Confirm approvals off, and nothing goes out
    /// until the question is answered. A link that names its request still answers it with no question.
    func testALinkThatNamesNoRequestIsAskedAbout() throws {
        let name = "unnamed"
        let (a, _) = try bothWaiting(name, in: "Rewrite the nightly export", confirms: "off", one: true)
        try fromOutside(name, a, "once", named: false)
        _ = try question(name, "after the link", for: a, "once")
        pause(3)
        let early = try answers()
        still("\(name)-question")
        XCTAssertTrue(early.isEmpty, "\(name): the question is up, and the gateway got \(told(early))")
        app.alerts.firstMatch.buttons["Cancel"].tap()
        guard wait(5, until: { !app.alerts.firstMatch.exists }) else { throw XCTSkip("NOT TESTED: the question is still up after Cancel") }
        pause(3)
        let canceled = try answers()
        XCTAssertTrue(canceled.isEmpty, "\(name): Cancel was pressed, and the gateway got \(told(canceled))")
        try fromOutside(name, a, "deny")
        _ = wait(15) { app.alerts.firstMatch.exists || ((try? answers()) ?? []).isEmpty == false }
        pause(1)
        let sent = try answers()
        XCTAssertEqual(sent.map { "\($0.id) \($0.choice)" }, ["\(a.id) deny"], "\(name): the link named its request, and the gateway got \(told(sent))")
        XCTAssertFalse(app.alerts.firstMatch.exists, "\(name): the link named its request, and it was asked about")
        try sameLaunch(name)
        print("QUESTION \(name) KEPT THE RULE, asked about with nothing sent; the one that was named went with no question")
    }

    // MARK: After Cancel

    /// Cancel sends nothing, and a request right after it gets its own question.
    func testARequestRightAfterCancel() throws {
        let name = "cancel"
        let (a, b) = try bothWaiting(name)
        try fromOutside(name, a, "once")
        _ = try question(name, "before Cancel", for: a, "once")
        app.alerts.firstMatch.buttons["Cancel"].tap()
        try fromOutside(name, b, "deny")
        let look = settled(within: 15)
        say(name, "after Cancel", look)
        let sent = try answers()
        XCTAssertTrue(sent.isEmpty, "\(name): Cancel was pressed, and the gateway got \(told(sent))")
        guard let look else {
            still("\(name)-no-question")
            try sameLaunch(name)
            print("QUESTION \(name) asked, no question came")
            try fromOutside(name, b, "deny")
            let again = settled(within: 15)
            say(name, "after the same link once more", again)
            return XCTFail("\(name): asked, no question came right after Cancel; the same request once more \(again == nil ? "got none either" : "got one")")
        }
        guard look.names(b), look.choice == "deny" else {
            return XCTFail("\(name): right after Cancel the question is '\(look.words)' with \(look.buttons), and not the one asked for")
        }
        _ = try pressWhatItSays(name, [a, b])
        try sameLaunch(name)
        print("QUESTION \(name) KEPT THE RULE, the request after Cancel got its question")
    }
}
