import XCTest

/// The mock's answer, handed from URLSession's queue to the test under a lock.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ d: Data?) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data? { lock.lock(); defer { lock.unlock() }; return data }
}

/// The accessibility audits for what the chat list, Move to Project and New Message say when a bot's answer is missing:
/// each screen in the state that shows it, for the gate's three types.
/// - #871: the list's red line over the other bots' chats, and alone on a page with no chat to show.
/// - #874: the spinner while a search waits for its first answer, and a search's red line over its results.
/// - #872: Move to Project for a bot whose projects aren't known, in a chat's menu and as the sheet.
/// - #887: "In:" for another bot's projects, read and not; and the room it has for a touch, at the normal text size, with a
///   project of one letter, and at the largest text size, with the list over it and the message under it.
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

    /// A fault for each bot, every bot listing its own chats and projects only. `projects` names a bot's own project.
    private func faults(each bots: [String: [String: Any]], projects: [String: String] = [:]) throws {
        var body: [String: Any] = ["bots": bots, "own": true]
        if !projects.isEmpty { body["projects"] = projects }
        let set = try ask("/api/_mock/bot-faults", body)
        XCTAssertEqual(set["on"] as? Bool, true)
    }
    /// The same fault for each of `bots`.
    private func faults(_ bots: [String], _ fault: [String: Any]) throws {
        try faults(each: Dictionary(uniqueKeysWithValues: bots.map { ($0, fault) }))
    }
    private func refuse(_ bots: [String], _ route: String) throws { try faults(bots, ["status": 503, "routes": [route]]) }

    // MARK: The screen

    private func launch(allBots: Bool, largestText: Bool = false, _ before: () throws -> Void = {}) throws {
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
        // For this launch of the app only: the simulator keeps its own text size.
        if largestText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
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

    // MARK: New Message, another bot's projects

    private func inMenu(within seconds: Double = 10) -> XCUIElement? {
        onScreen(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Project: '")), within: seconds)
    }

    /// New Message, open, with no bot picked.
    private func compose(_ step: String, largestText: Bool = false) throws {
        // At the largest text size that chat can be below the screen: any row will do, and In: and the bots say the rest.
        let list = largestText ? app.cells.firstMatch.waitForExistence(timeout: 40) : chat(Self.defaultsChat) != nil
        guard list, let new = onScreen(app.buttons.matching(identifier: "chats.new")) else { throw nothing(step, "no list, or no compose circle") }
        pause(2)
        new.press(forDuration: 1.0)
        guard app.textFields["Bot name"].firstMatch.waitForExistence(timeout: 15) else { throw nothing(step, "New Message didn't open") }
        // In: is there before a bot is picked, so the gateway is known to have projects.
        guard inMenu() != nil else { throw nothing(step, "no In: for the selected bot") }
    }

    private func addWork(_ step: String) throws {
        guard let card = onScreen(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'work'"))) else { throw nothing(step, "no work to add") }
        card.tap()
        pause(2)
        guard onScreen(any("label BEGINSWITH[c] 'work,'"), within: 5) != nil else { throw nothing(step, "work isn't in To:") }
    }

    /// "In:" itself, with work in To:. Nothing here needs the change, so the same test reads an older build.
    func testInForAnotherBotPassesTheAudit() throws {
        let step = "in-closed"
        try launch(allBots: false) { try self.faults([], [:]) }
        defer { calm() }
        try compose(step)
        try addWork(step)
        guard let menu = inMenu() else { throw nothing(step, "no In: with work in To:") }
        try audit(step, changed: keys(menu)) { self.inMenu(within: 2) != nil }
        judge()
    }

    /// Its menu, open: on work's own projects once they're read, and on a line that says they haven't loaded.
    func testInsMenuForAnotherBotPassesTheAudit() throws {
        try launch(allBots: false) { try self.faults([], [:]) }
        defer { calm() }
        try compose("in-open")
        try addWork("in-open")
        guard let read = inMenu() else { throw nothing("in-open", "no In: with work in To:") }
        read.tap()
        guard let own = button("Work project"), let none = button("No project") else { throw nothing("in-open", "the menu doesn't offer work's own project and \"No project\"") }
        try audit("in-open", changed: keys(own, none)) { self.button("Work project", within: 2) != nil }

        app.terminate()
        app.launch()
        try compose("in-unread")
        // The app's socket is dropped and a new one gets no answer for 2 minutes, so work's projects stay unread.
        try ask("/mock/fault?mode=ready-held&count=120")
        try addWork("in-unread")
        guard let unread = inMenu() else { throw nothing("in-unread", "no In: for a bot whose projects aren't known") }
        unread.tap()
        guard let words = onScreen(any("label CONTAINS %@", Self.notLoaded)) else { throw nothing("in-unread", "the menu doesn't say the projects haven't loaded") }
        guard button("No project", within: 1) == nil else { throw nothing("in-unread", "the menu offers \"No project\" too") }
        try audit("in-unread", changed: keys(words)) { self.onScreen(self.any("label CONTAINS %@", Self.notLoaded), within: 2) != nil }
        judge()
    }

    // MARK: New Message, the room "In:" has

    /// Where everything around "In:" is, in one reading of the screen.
    private struct Room {
        let window: CGRect, sheetTop: CGFloat, list: CGRect, menu: CGRect, words: CGRect, field: CGRect
        /// The keyboard's top, or nil with none on the screen.
        let keyboard: CGFloat?
        /// What can be tapped in the bots' list: its rows, top to bottom.
        let bots: [Key]

        @MainActor init?(_ all: [any XCUIElementSnapshot], window w: CGRect) {
            guard let close = all.first(where: { $0.identifier == "newchat.close" }),
                  let menu = all.first(where: { $0.elementType == .button && $0.label.hasPrefix("Project: ") }),
                  let words = all.first(where: { $0.elementType == .staticText && $0.label == "In:" }),
                  let field = all.first(where: { $0.identifier == "newchat.text" }),
                  let list = all.first(where: {
                      $0.elementType == .scrollView && $0.frame.minY >= close.frame.maxY && $0.frame.minY < words.frame.minY && $0.frame.width > w.width / 2
                  }) else { return nil }
            window = w
            // The close button sits 14 points under the sheet's top edge.
            sheetTop = close.frame.minY - 14
            self.list = list.frame; self.menu = menu.frame; self.words = words.frame; self.field = field.frame
            keyboard = all.first { $0.elementType == .keyboard && $0.frame.height > 100 && $0.frame.minY < w.maxY - 100 }?.frame.minY
            bots = ListAndProjectAuditUITests.tree(list).filter { $0.elementType == .button && !$0.label.isEmpty }.map { Key($0) }
                .sorted { $0.frame.minY < $1.frame.minY }
        }

        /// The top of the message's card, by the field in it: 12 points over the field, and at the normal text size half of what
        /// the field's line is short of its row as well (28 points without the 2 over it).
        var card: CGFloat { field.minY - 12 - max(0, (28 - field.height) / 2) }
        /// The same edge by "In:", where the text is at its normal size: the row of In: ends 8 points over the message, and the
        /// card starts 8 under that.
        var cardByIn: CGFloat { words.maxY + 16 }
        var line: String {
            "window \(Int(window.width)) by \(Int(window.height)), sheet from \(sheetTop), bots' list \(list.minY) to \(list.maxY) (\(list.height) high), "
                + "In: \(words.minY) to \(words.maxY), its button \(menu.minY) to \(menu.maxY) (\(menu.height) high, \(menu.width) wide), "
                + "card from \(card) by its field and \(cardByIn) by In:, the message's field from \(field.minY) (\(field.height) high), "
                + "keyboard \(keyboard.map { "from \($0)" } ?? "away")"
        }
        /// What's wrong with the room "In:" has: nothing on the list's side, nothing on the message's. Half a point is rounding.
        var faults: [String] {
            var all: [String] = []
            if menu.height < 43.5 { all.append("the button is \(menu.height) high to a touch, under 44") }
            // Told by a project of one letter alone: a longer name is wider than that with its folder and arrows.
            if menu.width < 43.5 { all.append("the button is \(menu.width) wide to a touch, under 44") }
            if menu.minY < list.maxY - 0.5 { all.append("the button covers \(list.maxY - menu.minY) of the bots' list") }
            if menu.maxY > card + 0.5 { all.append("the button covers \(menu.maxY - card) of the message's card") }
            if words.maxY > card + 0.5 { all.append("In: covers \(words.maxY - card) of the message's card") }
            return all
        }
    }

    private func room() -> Room? { Room(everything(in: app), window: app.windows.firstMatch.frame) }
    private func room(_ step: String) throws -> Room {
        pause(1)
        guard let r = room() else { throw nothing(step, "the close button, the bots' list, In: and the message aren't all on the screen") }
        say(step, "ROOM", r.line)
        // Two ways to the card's edge with nothing in common but the layout: apart, one of them doesn't fit it any more, and what
        // the button covers can't be told.
        guard r.words.height >= 30 || abs(r.card - r.cardByIn) < 1 else {
            throw nothing(step, "the message's card starts at \(r.card) by its field and at \(r.cardByIn) by In:, so its edge isn't known")
        }
        return r
    }
    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// Whether a tap at a place on the button, or beside it, opens its menu. An open one is closed by picking `choice`, which is
    /// only in it. The button is looked up before each tap: a menu that closes can move what's around it. With no button to aim
    /// at, nothing is tapped, and that's no answer.
    private func opens(_ step: String, _ place: String, _ choice: String, _ at: (CGRect) -> CGPoint) throws -> Bool {
        guard let now = room()?.menu else { throw nothing(step, "\(place): In: and what's around it can't be read, so there was no tap") }
        let to = at(now)
        point(to.x, to.y).tap()
        let open = button(choice, within: 3)
        print("LISTAUDIT \(step) TAP \(place), at \(to.x), \(to.y), the button \(now): \(open == nil ? "no menu" : "the menu")")
        guard let picked = open else { return false }
        picked.tap()
        pause(1.5)
        return true
    }

    /// A tap on the button's middle, then one at each place, wanted to open the menu or not.
    private func taps(_ step: String, _ choice: String, _ places: [(String, (CGRect) -> CGPoint, Bool)]) throws {
        guard try opens(step, "its middle", choice, { CGPoint(x: $0.midX, y: $0.midY) }) else { throw nothing(step, "a tap on its middle opens no menu") }
        for (place, at, wanted) in places {
            let did = try opens(step, place, choice, at)
            if did != wanted { flagged.append("\(step): a tap \(place) opens \(did ? "the menu" : "no menu")") }
        }
        guard button(choice, within: 1) == nil, inMenu(within: 2) != nil else { throw nothing(step, "a menu is still open, or In: has gone") }
    }

    /// The button at the normal text size, with no bot picked and the keyboard up: its height, what's next to it, and a tap
    /// just inside and just outside its top and bottom. An older build fails on the height, and prints the same numbers.
    func testInTakesATouchOver44Points() throws {
        let step = "in-room"
        try launch(allBots: false) { try self.faults([], [:]) }
        defer { calm() }
        try compose(step)
        let r = try room(step)
        guard r.keyboard != nil else { throw nothing(step, "the keyboard isn't up") }
        guard r.words.height < 30 else { throw nothing(step, "the text isn't at its normal size: In: is \(r.words.height) high") }
        flagged += r.faults.map { "\(step): \($0)" }

        try taps(step, "No project", [
            ("3 under its top", { CGPoint(x: $0.midX, y: $0.minY + 3) }, true), ("3 over its bottom", { CGPoint(x: $0.midX, y: $0.maxY - 3) }, true),
            ("3 over its top", { CGPoint(x: $0.midX, y: $0.minY - 3) }, false), ("3 under its bottom", { CGPoint(x: $0.midX, y: $0.maxY + 3) }, false),
        ])
        say(step, flagged.isEmpty ? "PASS" : "FAIL", flagged.isEmpty ? "\(r.menu.height) points high and \(r.menu.width) wide, nothing covered, 5 taps as wanted" : "\(flagged)")
        judge()
    }

    /// The same room with a project of one letter, the narrowest the button gets: without a least width its folder, the letter
    /// and the arrows make fewer than 44 points. It's work's own project here, picked from the menu first, and the taps are just
    /// inside and just outside its left and right.
    func testInForAProjectOfOneLetterTakesATouch44PointsWide() throws {
        let step = "in-short", name = "i"
        try launch(allBots: false) { try self.faults(each: [:], projects: ["work": name]) }
        defer { calm() }
        try compose(step)
        try addWork(step)
        guard let menu = inMenu() else { throw nothing(step, "no In: with work in To:") }
        menu.tap()
        guard let own = button(name) else { throw nothing(step, "the menu doesn't offer work's project \"\(name)\"") }
        own.tap()
        pause(1.5)
        guard button("Project: \(name)", within: 5) != nil else { throw nothing(step, "In: doesn't show \"\(name)\"") }
        let r = try room(step)
        guard r.words.height < 30 else { throw nothing(step, "the text isn't at its normal size: In: is \(r.words.height) high") }
        flagged += r.faults.map { "\(step): \($0)" }

        try taps(step, name, [
            ("1 inside its left", { CGPoint(x: $0.minX + 1, y: $0.midY) }, true), ("1 inside its right", { CGPoint(x: $0.maxX - 1, y: $0.midY) }, true),
            ("3 left of it", { CGPoint(x: $0.minX - 3, y: $0.midY) }, false), ("3 right of it", { CGPoint(x: $0.maxX + 3, y: $0.midY) }, false),
        ])
        say(step, flagged.isEmpty ? "PASS" : "FAIL", flagged.isEmpty ? "\(r.menu.width) points wide and \(r.menu.height) high, nothing covered, 5 taps as wanted" : "\(flagged)")
        judge()
    }

    /// The same room at the largest text size, and the last bot in the list: it can be scrolled fully into view. With the
    /// keyboard up a row can be higher than the list is; then it's put away first, with a drag down from the list.
    func testInAtTheLargestTextSize() throws {
        let step = "in-largest"
        try launch(allBots: false, largestText: true) { try self.faults([], [:]) }
        defer { calm() }
        try compose(step, largestText: true)
        let up = try room(step)
        guard up.words.height > 45 else { throw nothing(step, "the text isn't at its largest: In: is \(up.words.height) high") }
        guard up.keyboard != nil else { throw nothing(step, "the keyboard isn't up") }
        flagged += up.faults.map { "\(step), keyboard up: \($0)" }

        var seen = Set<String>()
        /// The last bot's row and the list it's in, scrolled to the end: the end is where a drag moves nothing more.
        func end() throws -> (row: Key, room: Room) {
            var before: Key?
            for _ in 0..<12 {
                guard let now = room(), let last = now.bots.last else { throw nothing(step, "no bot in the list") }
                seen.formUnion(now.bots.map(\.words))
                if let before, before.words == last.words, abs(before.frame.minY - last.frame.minY) < 1 { return (last, now) }
                before = last
                let x = now.list.midX
                point(x, now.list.maxY - 8).press(forDuration: 0.05, thenDragTo: point(x, now.list.minY + 8), withVelocity: .slow, thenHoldForDuration: 0.3)
                pause(0.8)
            }
            throw nothing(step, "the list still moves after 12 drags")
        }
        func inView(_ row: Key, _ r: Room) -> Bool { row.frame.minY >= r.list.minY - 0.5 && row.frame.maxY <= r.list.maxY + 0.5 }

        let first = try end()
        let high = first.row.frame.height
        print("LISTAUDIT \(step) LAST keyboard up: \(first.row.line), the list \(first.room.list.height) high, \(inView(first.row, first.room) ? "fully in view" : "not fully in view")")
        if !inView(first.row, first.room) {
            if high <= first.room.list.height { flagged.append("\(step): the last bot's row would fit over the keyboard and doesn't scroll into view") }
            // The 8 points In: takes from the list mustn't be what keeps it out.
            if high > first.room.list.height, high <= first.room.list.height + 8 { flagged.append("\(step): the last bot's row is \(high) high and misses the list by less than 8") }
        }

        let x = first.room.list.midX
        point(x, first.room.list.minY + 8).press(forDuration: 0.05, thenDragTo: point(x, first.room.window.maxY - 10), withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(1.5)
        let down = try room(step)
        guard down.keyboard == nil else { throw nothing(step, "a drag down from the list doesn't put the keyboard away") }
        flagged += down.faults.map { "\(step), keyboard away: \($0)" }
        let last = try end()
        print("LISTAUDIT \(step) LAST keyboard away: \(last.row.line), the list \(last.room.list.height) high, \(inView(last.row, last.room) ? "fully in view" : "not fully in view")")
        if !inView(last.row, last.room) { flagged.append("\(step): the last bot can't be scrolled fully into view: row \(last.row.frame), list \(last.room.list)") }
        guard seen.count == 3 else { throw nothing(step, "\(seen.count) bots seen in the list, not 3: \(seen.sorted())") }
        say(step, flagged.isEmpty ? "PASS" : "FAIL", flagged.isEmpty ? "nothing covered, and the last of 3 bots fully in view" : "\(flagged)")
        judge()
    }
}
