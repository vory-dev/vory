import XCTest

/// The mock's answer, handed from URLSession's queue to the test under a lock.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ d: Data?) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data? { lock.lock(); defer { lock.unlock() }; return data }
}

/// The accessibility audits for what the chat list and Move to Project say when a bot's answer is missing: each screen in
/// the state that shows it, for the gate's three types.
/// - #871: the list's red line over the other bots' chats, and alone on a page with no chat to show.
/// - #874: the spinner while a search waits for its first answer, and a search's red line over its results.
/// - #872: Move to Project for a bot whose projects aren't known, in a chat's menu and as the sheet.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN point at the mock gateway, started with `--extra-bots 1` (three bots:
/// default, work, ops). HERMES_E2E_BUNDLE picks the app (the demo copy by default).
///
/// Every issue is printed ("LISTAUDIT <step> NEW|old|unplaced|gone …"). One fails the test only when its element is one the
/// change touched, or inside one: the same type and words, wherever it is by then. One with no element can't be placed and
/// is printed only, with all there is on the screen. Each step ends in "LISTAUDIT <step> PASS|FAIL|NOT TESTED …". NOT
/// TESTED is a step whose state wasn't there, before the audit or after it, or with an issue whose element had gone: it
/// ends the test as a failure, never as a pass.
@MainActor
final class ListAndProjectAuditUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""
    private var token = ""
    private var flagged: [String] = []
    private let gate: XCUIAccessibilityAuditType = [.sufficientElementDescription, .hitRegion, .elementDetection]

    /// Words only one bot's chats have on the mock.
    private static let defaultsChat = "Disk cleanup on the log host", worksChat = "The export is paused until you say go"
    /// In a chat of every bot, and in none.
    private static let everyBotsWord = "the", nobodysWord = "zzqx"
    private static let notLoaded = "projects haven't loaded yet"

    private struct Stop: Error, CustomStringConvertible { let description: String }

    // MARK: Words

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func say(_ step: String, _ word: String, _ what: String) {
        print("LISTAUDIT \(step) \(word) \(what)")
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "\(step) \(word)"
        a.lifetime = .keepAlways
        add(a)
    }
    /// Ends the test: the step had nothing to judge.
    private func nothing(_ step: String, _ why: String) -> Stop { say(step, "NOT TESTED", why); return Stop(description: "\(step) NOT TESTED: \(why)") }

    // MARK: The mock

    @discardableResult private func ask(_ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
        request.timeoutInterval = 5
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let done = expectation(description: path), answer = Answer()
        // The handler runs on URLSession's queue: it stores the bytes and nothing else.
        URLSession.shared.dataTask(with: request) { data, response, _ in
            answer.set((response as? HTTPURLResponse)?.statusCode == 200 ? data : nil)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 8)
        let object = answer.get().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return try XCTUnwrap(object, "the mock refused \(path), or isn't one that has it")
    }

    /// Takes the mock's faults off again: every test's last step, however it ends.
    private func calm() {
        _ = try? ask("/mock/fault?mode=none")
        _ = try? ask("/api/_mock/bot-faults", [:])
    }

    /// A fault for each bot, every bot listing its own chats and projects only.
    private func faults(each bots: [String: [String: Any]]) throws {
        let set = try ask("/api/_mock/bot-faults", ["bots": bots, "own": true])
        XCTAssertEqual(set["on"] as? Bool, true)
    }
    /// The same fault for each of `bots`.
    private func faults(_ bots: [String], _ fault: [String: Any]) throws {
        try faults(each: Dictionary(uniqueKeysWithValues: bots.map { ($0, fault) }))
    }
    private func refuse(_ bots: [String], _ route: String) throws { try faults(bots, ["status": 503, "routes": [route]]) }

    // MARK: The screen

    private func launch(allBots: Bool, _ before: () throws -> Void = {}) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !url.isEmpty, !t.isEmpty else {
            throw XCTSkip("HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        base = url; token = t
        continueAfterFailure = true
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        calm()
        try before()
        // `<true/>`: the app reads these as a Bool, and "YES" is a String.
        app.launchArguments = ["-vory-demo-gateway", url, t, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-colorSchemePreference", "light", "-chats.allBots", allBots ? "<true/>" : "<false/>",
                               "-chats.byProject", "<false/>", "-chats.sort", "recent"]
        app.launch()
    }

    private func any(_ format: String, _ args: CVarArg...) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: args))
    }

    /// The first match that can be touched, waited for: not one of a page behind, or under a bar or a sheet.
    private func onScreen(_ query: XCUIElementQuery, within seconds: Double = 10) -> XCUIElement? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let e = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            pause(0.3)
        } while Date() < end
        return nil
    }
    private func text(_ words: String, within seconds: Double = 10) -> XCUIElement? {
        onScreen(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", words)), within: seconds)
    }
    private func chat(_ words: String, within seconds: Double = 40) -> XCUIElement? {
        onScreen(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", words)), within: seconds)
    }
    private func button(_ words: String, within seconds: Double = 10) -> XCUIElement? {
        onScreen(app.buttons.matching(NSPredicate(format: "label == %@", words)), within: seconds)
    }

    /// An element and everything in it, read at once: none when it has gone. Read one property at a time, an element that
    /// goes in between fails the test.
    private func everything(in e: XCUIElement) -> [any XCUIElementSnapshot] {
        guard let now = try? e.snapshot() else { return [] }
        return Self.tree(now)
    }
    private static func tree(_ s: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var all: [any XCUIElementSnapshot] = [s]
        for child in s.children { all += tree(child) }
        return all
    }

    /// The elements and everything in them. None at all when one of them has gone: then the state isn't there.
    private func keys(_ elements: XCUIElement...) -> [Key] {
        let read = elements.map { everything(in: $0) }
        guard !read.contains(where: { $0.isEmpty }) else { return [] }
        return read.flatMap { $0 }.map { Key($0) }
    }

    /// Words in a list or a form, and the row that holds them and nothing else: the audit can name either.
    private func withItsRow(_ words: XCUIElement) -> [Key] {
        guard let line = everything(in: words).first else { return [] }
        var read = Self.tree(line)
        for row in everything(in: app) where row.elementType == .cell && row.frame.intersects(line.frame) {
            let inside = Self.tree(row)
            if inside.contains(where: { $0.label == line.label }) { read += inside }
        }
        return read.map { Key($0) }
    }

    private func openSearch(_ step: String) throws {
        func field() -> XCUIElement? { app.searchFields.allElementsBoundByIndex.first { $0.exists && $0.isHittable } }
        if field() == nil {                     // tucked under the title
            let w = app.windows.firstMatch
            w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)), withVelocity: .slow, thenHoldForDuration: 0.2)
            pause(1.5)
        }
        guard let f = field() else { throw nothing(step, "no search field") }
        f.tap()
        pause(1)
    }

    // MARK: The audit

    /// One element as the audit names it. A nested type isn't main-actor isolated with its class, so the init that reads
    /// the element is.
    private struct Key {
        let type: UInt, id: String, words: String, frame: CGRect
        @MainActor init(_ s: any XCUIElementSnapshot) {
            type = s.elementType.rawValue; id = s.identifier; frame = s.frame
            // A list's row has no label of its own: its words are those in it.
            if s.label.isEmpty, s.elementType == .cell {
                words = ListAndProjectAuditUITests.tree(s).filter { $0.elementType == .staticText }.map { $0.label }.joined(separator: " ")
            } else {
                words = s.label
            }
        }
        var line: String { "type \(type) '\(id)' '\(words)' \(frame)" }
        /// The same type and words, wherever it is: an audit changes the text size and back, which can move a row. With no
        /// words, the same identifier; with neither, the same place, within 2 points on every side.
        func matches(_ o: Key) -> Bool {
            guard type == o.type, words == o.words else { return false }
            if !words.isEmpty { return true }
            if !id.isEmpty || !o.id.isEmpty { return id == o.id }
            return abs(frame.minX - o.frame.minX) <= 2 && abs(frame.minY - o.frame.minY) <= 2
                && abs(frame.maxX - o.frame.maxX) <= 2 && abs(frame.maxY - o.frame.maxY) <= 2
        }
    }

    /// Audits the screen as it stands, judging `changed`. `still` is whether the state is there, asked again once the audit
    /// is done: one that went meanwhile may not have been what was audited.
    private func audit(_ step: String, for types: XCUIAccessibilityAuditType? = nil, changed: [Key], still: () -> Bool) throws {
        guard !changed.isEmpty, still() else { throw nothing(step, "the state isn't there to audit: \(changed.count) elements") }
        for k in changed { print("LISTAUDIT \(step) changed \(k.line)") }
        say(step, "READ", "\(changed.count) elements judged")
        var count = 0, unplaced = 0, gone = 0
        var found: [String] = []
        try app.performAccessibilityAudit(for: types ?? gate) { issue in
            count += 1
            guard let el = issue.element else {
                unplaced += 1
                print("LISTAUDIT \(step) unplaced \(issue.auditType) \(issue.compactDescription): \(issue.detailedDescription.replacingOccurrences(of: "\n", with: " "))")
                return true
            }
            guard let now = try? el.snapshot() else {
                gone += 1
                print("LISTAUDIT \(step) gone \(issue.auditType) \(issue.compactDescription)")
                return true
            }
            let key = Key(now)
            let new = changed.contains { $0.matches(key) }
            let line = "\(issue.auditType) \(key.line) \(issue.compactDescription)"
            print("LISTAUDIT \(step) \(new ? "NEW" : "old") \(line)")
            if new { found.append("\(step): \(line)") }
            return true
        }
        // All there is on the screen, so the one an issue without an element means can be looked for in the log.
        if unplaced > 0 { for s in everything(in: app) { print("LISTAUDIT \(step) screen \(Key(s).line)") } }
        // Issues count whatever came after them; a clean audit counts only with the state still there.
        guard found.isEmpty else { flagged += found; say(step, "FAIL", "\(found.count) of \(count) issues on what changed"); return }
        guard gone == 0 else { throw nothing(step, "\(gone) of \(count) issues name an element that had gone by then: it may be one that changed") }
        guard still() else { throw nothing(step, "the state went while the audit ran (\(count) issues, none on what changed)") }
        say(step, "PASS", "\(count) issues, none on what changed, \(unplaced) without an element")
    }

    private func judge() { XCTAssertTrue(flagged.isEmpty, "the audit flags what changed: \(flagged)") }

    // MARK: The chat list's red line

    /// One bot refused: the line that names it, over the others' chats.
    func testTheLineForAMissingBotPassesTheAudit() throws {
        let step = "missing-bot"
        try launch(allBots: true) { try self.refuse(["work"], "sessions") }
        defer { calm() }
        guard chat(Self.defaultsChat) != nil else { throw nothing(step, "no chat rows in 40 s") }
        guard let line = text("Couldn't load", within: 6) else { throw nothing(step, "no red line with work's chats missing") }
        try audit(step, changed: withItsRow(line)) { self.text("Couldn't load", within: 2) != nil && self.chat(Self.defaultsChat, within: 2) != nil }
        judge()
    }

    /// Every bot refused and nothing to show: the reason alone, and no "No chats yet" under it.
    func testTheLineOnAnEmptyPagePassesTheAudit() throws {
        let step = "empty-page"
        try launch(allBots: true) { try self.refuse(["default", "work", "ops"], "sessions") }
        defer { calm() }
        guard let line = text("failed on purpose", within: 40) else { throw nothing(step, "no red line with every bot refused") }
        guard text("No chats yet", within: 1) == nil, chat(Self.defaultsChat, within: 1) == nil else { throw nothing(step, "the page isn't empty under the line") }
        try audit(step, changed: withItsRow(line)) { self.text("failed on purpose", within: 2) != nil }
        judge()
    }

    // MARK: Searching

    /// A search nobody has answered yet: the spinner in the list's middle. The mock can hold an answer 9 s, so each type of
    /// the audit has a search of its own, for a word no chat has.
    func testTheSearchSpinnerPassesTheAudit() throws {
        let types: [XCUIAccessibilityAuditType] = [.sufficientElementDescription, .hitRegion, .elementDetection]
        try launch(allBots: true)
        defer { calm() }
        guard chat(Self.defaultsChat) != nil else { throw nothing("search-spinner", "no chat rows in 40 s") }
        try openSearch("search-spinner")
        try faults(["default", "work", "ops"], ["seconds": 9, "routes": ["search"]])
        let screen = app.windows.firstMatch.frame
        // Looked for in one reading of the screen: the answer can take it away at any moment.
        func spinner() -> [Key] {
            for s in everything(in: app) where s.elementType == .activityIndicator {
                let x = s.frame.midX, y = s.frame.midY
                guard abs(x - screen.midX) < 30, y > screen.height * 0.2, y < screen.height * 0.85 else { continue }
                return Self.tree(s).map { Key($0) }
            }
            return []
        }
        func settled(_ seconds: Double, up: Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while spinner().isEmpty == up, Date() < end { pause(0.2) }
            return spinner().isEmpty != up
        }
        // The held answers are waited out, whatever happens: a request cut off midway is an error in the mock's log.
        defer { _ = settled(14, up: false) }
        for (n, type) in types.enumerated() {
            let step = "search-spinner-\(n + 1)"
            app.typeText(n == 0 ? Self.nobodysWord : "x")
            guard settled(4, up: true) else { throw nothing(step, "no spinner in the list's middle with the search out") }
            try audit(step, for: type, changed: spinner()) { !spinner().isEmpty }
            guard settled(14, up: false) else { throw nothing(step, "the spinner is still there 14 s later, so the next search can't be told from this one") }
        }
        judge()
    }

    /// One bot refused in a search: its line over the others' results. It's there with their first rows, while the third bot
    /// is still to answer; an older build leaves it out until then. The audit comes once every bot has answered, as the third
    /// one's rows would come in the middle of it.
    func testTheSearchsLinePassesTheAudit() throws {
        let step = "search-line"
        try launch(allBots: true)
        defer { calm() }
        guard chat(Self.defaultsChat) != nil else { throw nothing(step, "no chat rows in 40 s") }
        // The list's own line isn't up, so the one that comes is the search's.
        guard text("Couldn't load", within: 1) == nil else { throw nothing(step, "the list has a red line of its own") }
        try openSearch(step)
        try faults(each: ["work": ["status": 503, "routes": ["search"]], "ops": ["seconds": 9, "routes": ["search"]]])
        app.typeText(Self.everyBotsWord)
        /// ops' searches on the mock: how many have come, and how many of them it has answered, each 9 s later.
        func ops() throws -> (asked: Int, answered: Int) {
            let seen = try ask("/api/_mock/bot-faults")["seen"] as? [String: Any]
            let searches = (seen?["ops"] as? [String: Any])?["search"] as? [String: Any]
            return (searches?["asked"] as? Int ?? 0, searches?["held"] as? Int ?? 0)
        }
        /// Waits for ops' answer, however the test ends: a request cut off midway is an error in the mock's log.
        func waitForOps() {
            let end = Date().addingTimeInterval(14)
            while let n = try? ops(), n.answered < n.asked, Date() < end { pause(0.5) }
        }
        defer { waitForOps() }
        let early = "search-early"
        let there = text("Couldn't load", within: 4) != nil, rows = chat(Self.defaultsChat, within: 1) != nil
        let now = try ops()
        guard now.asked > 0, now.answered == 0 else { throw nothing(early, "ops was asked \(now.asked) times and has answered \(now.answered): the screen wasn't read in between") }
        guard rows else { throw nothing(early, "no rows of the others while ops is still to answer") }
        say(early, there ? "PASS" : "FAIL", "with ops still to answer, the others' rows stand \(there ? "under the line for work" : "without a line for work")")
        if !there { flagged.append("\(early): the others' rows stand without the line for work") }

        waitForOps()
        let later = try ops()
        guard later.answered == later.asked else { throw nothing(step, "ops still hasn't answered 14 s later") }
        pause(1)
        guard let line = text("Couldn't load", within: 12) else { throw nothing(step, "no red line with work's search refused") }
        try audit(step, changed: withItsRow(line)) { self.text("Couldn't load", within: 2) != nil && self.chat(Self.defaultsChat, within: 2) != nil }
        judge()
    }

    // MARK: Move to Project, the bot's projects not known

    /// With All bots off nobody reads the other bots' projects, and the mock lists their chats all the same: a chat of
    /// work's has no projects to offer. First in its menu, then as the sheet.
    func testMoveToProjectWithNothingLoadedPassesTheAudit() throws {
        try launch(allBots: false)
        defer { calm() }
        guard let row = chat(Self.worksChat) else { throw nothing("move-menu", "no chat of work's in 40 s") }
        pause(2)
        func noProjects() -> Bool { button("No project", within: 1) == nil && button("Acme", within: 1) == nil }

        row.press(forDuration: 1.2)
        guard let move = button("Move to Project") else { throw nothing("move-menu", "no Move to Project in the chat's menu") }
        move.tap()
        guard let words = onScreen(any("label CONTAINS %@", Self.notLoaded)) else { throw nothing("move-menu", "the menu doesn't say the projects haven't loaded") }
        guard noProjects() else { throw nothing("move-menu", "the menu offers a project or \"No project\" too") }
        try audit("move-menu", changed: keys(words)) { self.onScreen(self.any("label CONTAINS %@", Self.notLoaded), within: 2) != nil }

        // A new launch for the sheet: closing a menu inside a menu takes a tap that can land on a row.
        app.terminate()
        app.launch()
        guard let again = chat(Self.worksChat) else { throw nothing("move-sheet", "no chat of work's in 40 s") }
        pause(2)
        again.press(forDuration: 1.2)
        guard let select = button("Select") else { throw nothing("move-sheet", "no Select in the chat's menu") }
        select.tap()
        pause(1.5)
        guard let folder = onScreen(app.buttons.matching(NSPredicate(format: "identifier == 'chats.select.move'"))) else { throw nothing("move-sheet", "no Move to Project for the selection") }
        folder.tap()
        guard let line = text(Self.notLoaded) else { throw nothing("move-sheet", "the sheet doesn't say the projects haven't loaded") }
        guard !any("identifier BEGINSWITH 'move.project.'").firstMatch.exists else { throw nothing("move-sheet", "the sheet offers a project or \"No project\" too") }
        try audit("move-sheet", changed: withItsRow(line)) { self.text(Self.notLoaded, within: 2) != nil }
        judge()
    }
}
