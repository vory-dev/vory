import XCTest

/// Two questions or two approvals in one chat, one right after the other or both waiting at once: each gets its own card, and
/// the gateway gets for each what was answered on its own.
///
/// The mock gateway asks with made-up words (`/mock/question`, `/mock/approval`) and keeps which one got which answer
/// (`/api/_mock/questions`, `/api/_mock/approvals`).
/// Each test prints "CARD <case> …" lines. One in which a card doesn't come, or a tap or the typing doesn't arrive, is skipped
/// as NOT TESTED, never passed.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class QuestionCardUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""

    private final class Box: @unchecked Sendable { var status = 0; var data: Data? }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private var dock: XCUIElement { app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch }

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

    private func notTested(_ name: String, _ why: String) -> XCTSkip {
        still("\(name)-not-tested")
        return XCTSkip("NOT TESTED: \(name): \(why)")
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

    /// What the mock keeps of the questions `ids`: how many are open, the protocol they were asked on, and every answer that
    /// was taken, in the order they came.
    private func kept(_ ids: [String]) -> (open: Int, way: String, answers: [String]) {
        let r = get("/api/_mock/questions").json
        let asked = (r["questions"] as? [[String: Any]] ?? []).filter { ids.contains($0["id"] as? String ?? "") }
        let taken = (r["answers"] as? [[String: Any]] ?? []).filter { ids.contains($0["id"] as? String ?? "") && $0["taken"] as? Bool == true }
        return (asked.filter { $0["open"] as? Bool == true }.count, asked.first?["protocol"] as? String ?? "-",
                taken.map { "\($0["id"] as? String ?? "-"): \($0["value"] as? String ?? "-")" })
    }

    private func ask(_ name: String, _ id: String, _ kind: String, _ more: [(String, String)] = []) throws {
        var status = 0
        // The chat is on the page before the gateway has it open.
        _ = wait(15) {
            status = get("/mock/question", [("session", "Disk cleanup"), ("id", id), ("kind", kind), ("words", "Made-up question")] + more).status
            return status != 404
        }
        guard status == 200 else { throw notTested(name, "the mock didn't ask \(id) (\(status))") }
    }

    // MARK: The chat and its card

    private func openChat() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        continueAfterFailure = true
        base = url
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light"]
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND identifier != 'chat.titlePill'")).firstMatch
        guard row.waitForExistence(timeout: 40) else { throw notTested("open", "no Disk cleanup row") }
        row.tap()
        guard dock.waitForExistence(timeout: 20) else { throw notTested("open", "the chat didn't open") }
        pause(2)
        _ = DuoTestHelpers.handleAlerts(app: app, tag: "open")
    }

    private var field: XCUIElement { dock.secureTextFields.firstMatch }
    private var submit: XCUIElement { dock.buttons["Submit"].firstMatch }

    /// How many characters the card's field holds. An empty one reads as its placeholder.
    private func held() -> Int {
        let value = field.value as? String ?? ""
        return value == (field.placeholderValue ?? "") || value == "Value" ? 0 : value.count
    }

    private func cardUp(_ name: String, _ id: String) throws {
        let words = dock.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", id)).firstMatch
        guard words.waitForExistence(timeout: 15), field.waitForExistence(timeout: 5), submit.waitForExistence(timeout: 5) else {
            throw notTested(name, "no card for \(id)")
        }
        pause(1)
    }

    private func fill(_ name: String, _ words: String) throws {
        field.tap()
        pause(0.5)
        field.typeText(words)
        pause(0.5)
        guard held() == words.count, submit.isEnabled else {
            throw notTested(name, "the field holds \(held()) characters of \(words.count), Submit \(submit.isEnabled)")
        }
    }

    // MARK: The rule

    /// Asks two questions, answers the first with a tap on Submit, and taps Submit on the next one's card before anything is
    /// typed there. `after`: the next is asked so many milliseconds after the first is over; nil: both wait from the start.
    private func twoQuestions(_ name: String, _ kinds: (String, String), after: Int?) throws {
        let one = "\(name)-one", two = "\(name)-two"
        if let after {
            try ask(name, one, kinds.0, [("then", two), ("after", "\(after)")])
        } else {
            try ask(name, one, kinds.0)
            try cardUp(name, one)
            try ask(name, two, kinds.1)
            guard wait(10, until: { kept([one, two]).open == 2 }) else { throw notTested(name, "two don't wait at the mock") }
            pause(1)
        }
        try cardUp(name, one)
        try fill(name, "words for one")
        still("\(name)-first")
        submit.tap()
        guard wait(10, until: { !kept([one]).answers.isEmpty }), kept([one]).answers == ["\(one): words for one"] else {
            throw notTested(name, "the first question got \(kept([one]).answers)")
        }
        try cardUp(name, two)
        let characters = held(), lit = submit.isEnabled
        still("\(name)-next")
        if lit { submit.tap(); pause(3) }
        let early = kept([two]).answers
        print("CARD \(name) NEXT its field holds \(characters) characters, Submit \(lit ? "lit" : "gray"), one tap sends \(early.isEmpty ? "nothing" : early.joined(separator: ", "))")
        if early.isEmpty {
            try fill(name, "words for two")
            submit.tap()
            _ = wait(10) { !kept([two]).answers.isEmpty }
        }
        let all = kept([one, two])
        print("CARD \(name) ANSWERS on the \(all.way) protocol: \(all.answers.joined(separator: ", "))")
        XCTAssertEqual(characters, 0, "\(name): the next question has its own card")
        XCTAssertEqual(all.answers, ["\(one): words for one", "\(two): words for two"], "\(name): each question has its own answer")
    }

    func testOneRightAfterTheOther() throws {
        try openChat()
        try twoQuestions("after-0", ("secret", "secret"), after: 0)
        try twoQuestions("after-300", ("secret", "secret"), after: 300)
    }

    func testTwoAtOnce() throws {
        try openChat()
        try twoQuestions("at-once", ("sudo", "secret"), after: nil)
    }

    // MARK: A typed answer that's no secret

    /// The field of a question's card, and the button that sends it. The two protocols have a card each for one question.
    /// One is a text field, the other, which grows with its lines, may be a text view.
    private var answerField: XCUIElement {
        let line = dock.textFields.firstMatch
        return line.exists ? line : dock.textViews.matching(NSPredicate(format: "identifier != 'composer.text'")).firstMatch
    }
    private var answerButton: XCUIElement {
        let named = dock.buttons["Answer"].firstMatch
        return named.exists ? named : dock.buttons.matching(NSPredicate(format: "label != 'Skip'")).firstMatch
    }
    private func answerHeld() -> String {
        let value = answerField.value as? String ?? ""
        return value == (answerField.placeholderValue ?? "") || value == "Answer" || value == "Your answer" ? "" : value
    }

    private func questionUp(_ name: String, _ id: String) throws {
        let words = dock.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", id)).firstMatch
        guard words.waitForExistence(timeout: 15), answerField.waitForExistence(timeout: 5), answerButton.waitForExistence(timeout: 5) else {
            throw notTested(name, "no card for \(id)")
        }
        pause(1)
    }

    private func answer(_ name: String, _ words: String) throws {
        answerField.tap()
        pause(0.5)
        answerField.typeText(words)
        pause(0.5)
        guard answerHeld() == words else { throw notTested(name, "the field holds '\(answerHeld())', not '\(words)'") }
        print("CARD \(name) SENDS by '\(answerButton.label)'")
        answerButton.tap()
    }

    func testTypedAnswers() throws {
        try openChat()
        let name = "typed", one = "typed-one", two = "typed-two"
        try ask(name, one, "clarify", [("then", two), ("after", "0")])
        try questionUp(name, one)
        try answer(name, "words for one")
        guard wait(10, until: { !kept([one]).answers.isEmpty }), kept([one]).answers == ["\(one): words for one"] else {
            throw notTested(name, "the first question got \(kept([one]).answers)")
        }
        try questionUp(name, two)
        let words = answerHeld()
        still("\(name)-next")
        print("CARD \(name) NEXT its field holds '\(words)'")
        if words.isEmpty { try answer(name, "words for two") } else { answerButton.tap() }
        _ = wait(10) { !kept([two]).answers.isEmpty }
        let all = kept([one, two])
        print("CARD \(name) ANSWERS on the \(all.way) protocol: \(all.answers.joined(separator: ", "))")
        XCTAssertEqual(all.answers, ["\(one): words for one", "\(two): words for two"], "\(name): each question has its own answer")
    }

    // MARK: Two approvals

    /// What the mock keeps of the approvals `ids`: which are open, the protocol, and every answer that was taken.
    private func keptApprovals(_ ids: [String]) -> (open: [String], way: String, answers: [String]) {
        let r = get("/api/_mock/approvals").json
        let asked = (r["approvals"] as? [[String: Any]] ?? []).filter { ids.contains($0["id"] as? String ?? "") }
        let taken = (r["answers"] as? [[String: Any]] ?? []).filter { ids.contains($0["id"] as? String ?? "") && $0["taken"] as? Bool == true }
        return (asked.filter { $0["open"] as? Bool == true }.compactMap { $0["id"] as? String }, asked.first?["protocol"] as? String ?? "-",
                taken.map { "\($0["id"] as? String ?? "-"): \($0["choice"] as? String ?? "-")" })
    }

    /// Two made-up approvals in the chat, the first one's card up. The mock runs no command.
    private func twoApprovals(_ name: String, _ choices: String) throws -> (String, String) {
        try openChat()
        let one = "\(name)-one", two = "\(name)-two"
        for id in [one, two] {
            var status = 0
            _ = wait(15) {
                status = get("/mock/approval", [("session", "Disk cleanup"), ("id", id), ("command", "echo made-up-\(id)"),
                                                ("about", "Would delete a folder that isn't there"), ("choices", choices)]).status
                return status != 404
            }
            guard status == 200 else { throw notTested(name, "the mock didn't ask for \(id) (\(status))") }
            guard shows(one, within: 15) else { throw notTested(name, "no card for \(one)") }
        }
        guard dock.staticTexts["2 waiting"].waitForExistence(timeout: 10) else { throw notTested(name, "the card doesn't say that two wait") }
        pause(1)
        return (one, two)
    }

    private func shows(_ id: String, within timeout: TimeInterval) -> Bool {
        dock.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "made-up-\(id)")).firstMatch.waitForExistence(timeout: timeout)
    }

    /// The everyday case: the first is allowed, the next one's card comes. The stills show the change.
    func testTwoApprovals() throws {
        let name = "approvals", (one, two) = try twoApprovals(name, "once,always,deny")
        still("\(name)-before")
        let from = Date()
        dock.buttons["Allow once"].firstMatch.tap()
        var stills: [(ms: Int, still: XCUIScreenshot)] = []
        for _ in 0..<10 { stills.append((Int(Date().timeIntervalSince(from) * 1000), XCUIScreen.main.screenshot())) }
        for s in stills {
            let a = XCTAttachment(screenshot: s.still)
            a.name = "\(name)-change-\(s.ms)ms"; a.lifetime = .keepAlways; add(a)
        }
        guard shows(two, within: 15) else { throw notTested(name, "no card for \(two)") }
        pause(1.5)
        still("\(name)-after")
        let first = keptApprovals([one, two])
        print("CARD \(name) NEXT stills at \(stills.map(\.ms)) ms from before the tap; answers so far: \(first.answers.joined(separator: ", ")), open: \(first.open.joined(separator: ", "))")
        XCTAssertEqual(first.answers, ["\(one): once"], "\(name): the first has its own answer")
        XCTAssertEqual(first.open, [two], "\(name): the next one still waits")
        dock.buttons["Deny"].firstMatch.tap()
        _ = wait(10) { keptApprovals([two]).open.isEmpty }
        let all = keptApprovals([one, two])
        print("CARD \(name) ANSWERS on the \(all.way) protocol: \(all.answers.joined(separator: ", "))")
        XCTAssertEqual(all.answers, ["\(one): once", "\(two): deny"], "\(name): each approval has its own answer")
    }

    /// "Always allow…?" belongs to the approval it came up for, also when that one is over without it.
    func testAlwaysAllowStaysWithItsApproval() throws {
        let name = "always", (one, two) = try twoApprovals(name, "once,always,deny")
        dock.buttons["Always allow…"].firstMatch.tap()
        let question = app.alerts.firstMatch
        guard question.waitForExistence(timeout: 10), question.label.hasPrefix("Always allow") else { throw notTested(name, "no question came up") }
        pause(1)
        still("\(name)-question")
        guard get("/mock/settle", [("id", one)]).status == 200, wait(10, until: { keptApprovals([one, two]).open == [two] }) else {
            throw notTested(name, "the first isn't over at the mock")
        }
        pause(3)
        still("\(name)-over")
        let up = app.alerts.firstMatch.exists
        print("CARD \(name) NEXT the first is over; the question \(up ? "is still up: '\(app.alerts.firstMatch.label)'" : "went with it")")
        if up {
            app.alerts.firstMatch.buttons["Always allow"].firstMatch.tap()
            pause(3)
        }
        let all = keptApprovals([one, two])
        print("CARD \(name) ANSWERS on the \(all.way) protocol: \(all.answers.isEmpty ? "none" : all.answers.joined(separator: ", ")), open: \(all.open.joined(separator: ", "))")
        XCTAssertEqual(all.answers, [], "\(name): each approval has its own answer")
        XCTAssertEqual(all.open, [two], "\(name): the next one still waits")
        _ = get("/mock/settle", [("id", two)])
    }
}
