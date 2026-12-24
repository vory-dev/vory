import XCTest

/// Select mode's controls on the iPhone (#408): the morph bar draws them in its own capsules,
/// Done where the bot's circle sits, the count as the title, the selection's actions where the
/// list's + and filters sit; nothing of the list's stands under the bar. A tester's screenshot
/// had Done behind the bot circle and the actions behind + and the filters, out of reach.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set. HERMES_E2E_BUNDLE=
/// com.vorantx.vory.demo drives the demo copy. HERMES_E2E_SHOTS names a folder for the stills.
@MainActor
final class SelectModeBarUITests: XCTestCase {
    private var app: XCUIApplication!
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"].flatMap { $0.isEmpty ? nil : $0 }
        let d = folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hermes-chat-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
    }

    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).allElementsBoundByIndex.first { $0.isHittable }
            ?? app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
    }

    /// The controls in the bar's band, by label, left to right. A control's icon is listed again
    /// on its own at the control's frame: one entry per frame, the first.
    private func barControls() -> [(label: String, frame: CGRect)] {
        var seen = Set<String>()
        return app.buttons.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.minY < 120 && $0.frame.height > 0 && $0.frame.height < 80 && $0.isHittable }
            .map { ($0.label, $0.frame) }
            .filter { seen.insert("\(Int($0.1.minX.rounded())),\(Int($0.1.maxX.rounded()))").inserted }
            .sorted { $0.frame.minX < $1.frame.minX }
    }

    /// The select bar's own overflow (Apple's "More" when the bar runs short of room): a button in Done's row.
    private func overflowButton() -> XCUIElement? {
        let done = app.buttons["chats.select.done"].firstMatch
        guard done.exists else { return nil }
        return app.buttons.matching(NSPredicate(format: "label == 'More'")).allElementsBoundByIndex
            .first { $0.exists && $0.isHittable && $0.frame.minY < done.frame.maxY && done.frame.minY < $0.frame.maxY }
    }

    /// A selection action by its id or its words: in the bar, or else in the bar's overflow menu, which this opens.
    /// `opened` is whether the overflow menu was opened, for `close`.
    private func selectionAction(_ id: String, _ word: String) -> (item: XCUIElement?, opened: Bool) {
        let match = NSPredicate(format: "identifier == %@ OR label == %@", id, word)
        func reachable() -> XCUIElement? {
            app.buttons.matching(match).allElementsBoundByIndex.first { $0.exists && $0.isHittable && $0.frame.minY < 140 }
        }
        if let inBar = reachable() { return (inBar, false) }
        guard let more = overflowButton() else { return (nil, false) }
        more.tap(); pause(1)
        let inMenu = app.buttons.matching(match).allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        return (inMenu, true)
    }

    /// Closes the overflow menu `selectionAction` opened, by a tap well outside it: low in the window's trailing side,
    /// over the detail column on an iPad, far from the bar, the menu under it and the list. Never a tap where the
    /// overflow button stood: the open menu covers that spot, and a tap there can press one of its items. The menu is
    /// gone when the overflow button is hittable again.
    private func close(_ opened: Bool) {
        guard opened else { return }
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.92)).tap(); pause(1)
        let closed = overflowButton() != nil
        print("SELECT-MENU closed by a tap outside it: \(closed)")
        XCTAssertTrue(closed, "the overflow menu stayed open after a tap outside it")
    }

    /// The bar's visible title: `morph.title` under custom bars, else the navigation bar's title text under stock bars.
    private func barTitle() -> String {
        let morph = app.staticTexts["morph.title"].firstMatch
        if morph.exists { return morph.label }
        let match = NSPredicate(format: "label == 'Chats' OR label == 'Select Chats' OR label ENDSWITH ' Selected'")
        if let navText = app.navigationBars.staticTexts.matching(match).allElementsBoundByIndex.first(where: { $0.exists && !$0.frame.isEmpty }) {
            return navText.label
        }
        return app.staticTexts.matching(match).allElementsBoundByIndex.first(where: { $0.exists && $0.frame.minY < 140 })?.label ?? ""
    }

    func testSelectModesControlsStandInTheBarAlone() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        continueAfterFailure = false
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats", "-colorSchemePreference", "dark"]
        } else {
            app = XCUIApplication()
            app.launchArguments = ["-launchTab", "chats", "-colorSchemePreference", "dark"]
        }
        app.launch()
        try app.requireMorphBar(allowStock: true)
        XCTAssertTrue(row("Rewrite the nightly export job").waitForExistence(timeout: 40), "no chat rows")
        pause(2)

        // Select from a row's menu: that row is picked.
        row("Rewrite the nightly export job").press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Select"].firstMatch.waitForExistence(timeout: 5), "no Select in the row's menu")
        app.buttons["Select"].firstMatch.tap()
        pause(1.5)
        shot("select-bar-one-picked")

        let done = app.buttons["chats.select.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable, "no Done to tap")
        XCTAssertEqual(barTitle(), "1 Selected")
        // Nothing of the list's under the bar: no bot circle, no + or filters, and each control once.
        let controls = barControls()
        print("SELECT-BAR \(controls.map { "\($0.label)@\(Int($0.frame.minX))-\(Int($0.frame.maxX))" })")
        XCTAssertFalse(app.buttons["chats.profile"].firstMatch.exists, "the bot circle is still in the bar")
        for gone in ["New bot", "Sort", "Filters", "View"] {
            XCTAssertFalse(controls.contains { $0.label == gone }, "\(gone) is still in the bar while selecting")
        }
        // Overlap only within one row: on an iPad the tab bar stands at the top, a row above the select bar.
        for (i, a) in controls.enumerated() {
            guard let b = controls.dropFirst(i + 1).first(where: { $0.frame.minY < a.frame.maxY && a.frame.minY < $0.frame.maxY }) else { continue }
            XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 1, "\(a.label) and \(b.label) overlap in the bar")
        }
        // VoiceOver: Done first, then the actions.
        let labels = controls.map(\.label)
        XCTAssertEqual(labels.first, "Done")
        // Archive and Delete are in the bar, or in its overflow when the bar is short of room.
        for (id, word) in [("chats.select.archive", "Archive"), ("chats.select.delete", "Delete")] where !labels.contains(word) {
            let (item, opened) = selectionAction(id, word)
            XCTAssertNotNil(item, "\(word) is neither in the select bar nor in its overflow: \(labels)")
            close(opened)
        }
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            print("SELECT-AUDIT '\(issue.compactDescription)' label '\(issue.element?.label ?? "")' id '\(issue.element?.identifier ?? "")'")
            // Fail on anything in the bar's band.
            return (issue.element?.frame.minY ?? 1000) > 120
        }

        // Nothing picked: the actions wait.
        row("Rewrite the nightly export job").tap()
        pause(1)
        XCTAssertEqual(barTitle(), "Select Chats")
        // Off, and said so: a button that is not enabled is read "dimmed" by VoiceOver.
        for id in ["chats.select.move", "chats.select.archive", "chats.select.delete"] where app.buttons[id].firstMatch.exists {
            XCTAssertFalse(app.buttons[id].firstMatch.isEnabled, "\(id) is on with nothing picked")
        }
        shot("select-bar-none-picked")

        // Done: the list's bar again.
        done.tap()
        pause(1.5)
        XCTAssertTrue(app.buttons["chats.profile"].firstMatch.waitForExistence(timeout: 5), "the bot circle did not come back")
        XCTAssertEqual(barTitle(), "Chats")
        XCTAssertFalse(app.buttons["chats.select.done"].firstMatch.exists, "Done stayed after Done")
        shot("select-bar-after-done")
    }

    /// While chats are chosen, the list is filtered and sorted once each time the page is drawn: the title, the bar and the rows
    /// share it. Read from the list's own count (`-vory-list-probe`), before and after a few taps that choose.
    func testTheListIsFilteredOnceADraw() throws {
        continueAfterFailure = true
        try launchOnChats(["-vory-list-probe"])
        func work() -> (draws: Int, filterings: Int)? {
            let numbers = app.staticTexts["debug.chatlist.work"].firstMatch.label.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
        }
        guard app.staticTexts["debug.chatlist.work"].firstMatch.waitForExistence(timeout: 5) else { throw notTested("the list gives no count of its work") }
        select(from: "Rewrite the nightly export job")
        guard let before = work() else { throw notTested("the count can't be read") }
        for _ in 0..<2 { reveal("Disk cleanup on the log host").tap(); pause(1) }
        reveal("Disk cleanup on the log host").tap(); pause(1)
        guard barTitle() == "2 Selected", let after = work() else { throw notTested("two chats weren't chosen, or the count can't be read") }
        let draws = after.draws - before.draws, filterings = after.filterings - before.filterings
        print("SELECT-WORK \(draws) draws, \(filterings) filterings")
        app.buttons["chats.select.done"].firstMatch.tap(); pause(1)
        guard draws >= 3 else { throw notTested("three taps drew the page \(draws) times") }
        XCTAssertEqual(filterings, draws, "the list was filtered \(filterings) times in \(draws) draws")
    }

    private func launchOnChats(_ more: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats", "-colorSchemePreference", "dark"]
        } else {
            app = XCUIApplication()
            app.launchArguments = ["-launchTab", "chats", "-colorSchemePreference", "dark"]
        }
        app.launchArguments += more
        app.launch()
        try app.requireMorphBar(allowStock: true)
        XCTAssertTrue(row("Rewrite the nightly export job").waitForExistence(timeout: 40), "no chat rows")
        pause(2)
    }

    /// The row titled `title`, scrolled clear of the bar above and the tab bar below (the mock's
    /// extra chats sit below the first screen; a row under the tab bar is "hittable" but a press
    /// there lands on the tab bar).
    private func reveal(_ title: String) -> XCUIElement {
        let height = app.windows.firstMatch.frame.height
        func clear() -> Bool { let r = row(title); return r.isHittable && r.frame.midY > 140 && r.frame.midY < height - 130 }
        for _ in 0..<8 where !clear() { app.swipeUp(velocity: .slow); pause(0.5) }
        for _ in 0..<12 where !clear() { app.swipeDown(velocity: .slow); pause(0.5) }
        return row(title)
    }

    /// Select mode from a row's menu, with that row picked.
    private func select(from title: String) {
        reveal(title).press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Select"].firstMatch.waitForExistence(timeout: 5), "no Select in \(title)'s menu")
        app.buttons["Select"].firstMatch.tap()
        pause(1.5)
        XCTAssertEqual(barTitle(), "1 Selected")
    }

    /// (a) and (b) of the tester's follow-up on 26 ("selecting chats doesn't actually select
    /// them", and a long press opened the row's usual menu): in Select mode a tap picks and
    /// unpicks a row, the count and the actions follow it, and a long press or a swipe opens no
    /// menu of the row's own.
    func testInSelectModeATapPicksAndALongPressOpensNoMenu() throws {
        continueAfterFailure = true
        try launchOnChats()
        select(from: "Rewrite the nightly export job")

        reveal("Backup verification").tap(); pause(1)
        XCTAssertEqual(barTitle(), "2 Selected", "a tap did not pick the row")
        let (archive, opened) = selectionAction("chats.select.archive", "Archive")
        XCTAssertTrue(archive?.isEnabled == true, "Archive is off with two picked")
        close(opened)
        reveal("Backup verification").tap(); pause(1)
        XCTAssertEqual(barTitle(), "1 Selected", "a second tap did not unpick the row")
        shot("select-tap-toggles")

        // A long press: no Open, Pin, Select or Ask Siri of the row's own.
        reveal("Rotate the API keys").press(forDuration: 1.2); pause(1)
        shot("select-long-press")
        // The bar's own Move to Project (chats.select.move) is the selection's, not the row's.
        for item in ["Open", "Select", "Pin", "Ask Siri", "Move to Project"] {
            let rowItem = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'chats.select')", item)).firstMatch
            XCTAssertFalse(rowItem.exists, "a long press in Select mode opened the row's menu (\(item))")
        }
        let title = barTitle()
        XCTAssertTrue(["1 Selected", "2 Selected"].contains(title), "Select mode left after the long press: \(title)")
        if title == "2 Selected" { reveal("Rotate the API keys").tap(); pause(1) }

        // A swipe: no Delete or Archive of the row's own (the bar's are the selection's, in the bar or its overflow).
        reveal("Rotate the API keys").swipeLeft(); pause(1)
        let rowDelete = app.buttons.matching(NSPredicate(format: "label == 'Delete' AND NOT (identifier BEGINSWITH 'chats.select')"))
        XCTAssertEqual(rowDelete.count, 0, "a swipe in Select mode showed the row's Delete")
        shot("select-swipe")
        app.buttons["chats.select.done"].firstMatch.tap(); pause(1)
    }

    /// (c): the bar's Archive acts on exactly the chats picked, and the others stay.
    func testTheSelectionsArchiveTakesThePickedChatsOnly() throws {
        continueAfterFailure = true
        try launchOnChats()
        select(from: "Standup notes")
        reveal("Trim the CI cache").tap(); pause(1)
        XCTAssertEqual(barTitle(), "2 Selected")
        shot("select-two-picked")
        guard let archive = selectionAction("chats.select.archive", "Archive").item else {
            return XCTFail("Archive is neither in the select bar nor in its overflow")
        }
        archive.tap(); pause(3)
        shot("select-after-archive")
        // The picked two are archived (the list shows archived chats by default, marked
        // "Archived"); the rest are not.
        for picked in ["Standup notes", "Trim the CI cache"] {
            let label = reveal(picked).label
            XCTAssertTrue(label.hasPrefix("Archived"), "\(picked) was not archived: \(label)")
        }
        for kept in ["Rotate the API keys", "Backup verification", "Disk cleanup on the log host", "Rewrite the nightly export job"] {
            let label = reveal(kept).label
            XCTAssertFalse(label.hasPrefix("Archived"), "\(kept) was archived with the selection: \(label)")
        }
    }

    /// The selection's Delete takes the picked chats off the gateway: gone from the list, and still gone once the list is
    /// read again. A Hermes that fences its edits (#467; the mock's MOCK_FENCE=1) refused a delete without the chat's
    /// revision, the app swallowed the refusal, and the chats came back with the next list.
    func testTheSelectionsDeleteTakesThePickedChatsForGood() throws {
        continueAfterFailure = true
        try launchOnChats()
        select(from: "Standup notes")
        reveal("Trim the CI cache").tap(); pause(1)
        XCTAssertEqual(barTitle(), "2 Selected")
        guard let delete = selectionAction("chats.select.delete", "Delete").item else {
            return XCTFail("Delete is neither in the select bar nor in its overflow")
        }
        delete.tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete did not ask first")
        confirm.buttons["Delete"].tap(); pause(3)
        shot("select-after-delete")
        XCTAssertFalse(app.alerts.firstMatch.exists, "the delete was refused: \(app.alerts.firstMatch.label)")
        // The list read again from the gateway, in a new launch.
        app.terminate()
        try launchOnChats()
        for gone in ["Standup notes", "Trim the CI cache"] {
            XCTAssertFalse(reveal(gone).exists, "\(gone) came back after it was deleted")
        }
        XCTAssertTrue(reveal("Rotate the API keys").exists, "a chat that was not picked went too")
    }

    /// A delete the gateway refuses says why, in words, and the chat stays. Needs the mock refusing every fenced edit
    /// with session_busy (MOCK_FENCE=1 MOCK_FENCE_REFUSE=session_busy), named in HERMES_E2E_ARGS as
    /// "fence-refuse=session_busy"; skipped otherwise.
    func testARefusedDeleteSaysWhyAndKeepsTheChat() throws {
        guard (ProcessInfo.processInfo.environment["HERMES_E2E_ARGS"] ?? "").contains("fence-refuse=session_busy") else {
            throw XCTSkip("NOT TESTED: needs the mock refusing fenced edits with session_busy")
        }
        continueAfterFailure = true
        try launchOnChats()
        select(from: "Standup notes")
        guard let delete = selectionAction("chats.select.delete", "Delete").item else {
            return XCTFail("Delete is neither in the select bar nor in its overflow")
        }
        delete.tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete did not ask first")
        confirm.buttons["Delete"].tap()
        let refusal = app.alerts.matching(NSPredicate(format: "label BEGINSWITH %@", "Could not delete")).firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 10), "the refused delete said nothing")
        let why = refusal.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "A turn is running")).firstMatch
        XCTAssertTrue(why.exists, "the refusal is not in plain words")
        shot("select-delete-refused")
        if refusal.buttons["OK"].exists { refusal.buttons["OK"].tap() }
        pause(2)
        XCTAssertTrue(reveal("Standup notes").exists, "the refused chat left the list")
    }

    // MARK: A filter that takes a chosen chat away

    private func say(_ what: String) { print("SELECT-FILTER \(what)") }
    private func notTested(_ why: String) -> XCTSkip { shot("select-filter-not-tested"); return XCTSkip("NOT TESTED: \(why)") }

    /// The mock's answer to a GET, or nil: refused, or none in time.
    private func ask(_ path: String) -> String? {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let url = URL(string: base + path) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let done = expectation(description: path), answer = Heard()
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data { answer.set(String(decoding: data, as: UTF8.self)) }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 8)
        return answer.get()
    }

    /// Opens a chat, has its bot ask for an approval in it, and goes back to the list.
    private func leaveAsking(_ title: String, _ id: String) throws {
        let chat = reveal(title)
        guard chat.exists, chat.isHittable else { throw notTested("\(title) isn't on the list") }
        chat.tap()
        var asked = false
        // The mock starts a turn only in a chat the app has open.
        for _ in 0..<15 where !asked { pause(1); asked = ask("/mock/start-turn?session=\(id)&prompt=morph") != nil }
        guard asked else { throw notTested("no turn could be started in \(title)") }
        pause(3)
        DuoTestHelpers.declineNotificationsIfAsked(title)
        // Only the list's bar has the filter, so it tells whether the chat covers the list. The chat's title has the row's words.
        // On an iPad the list stands beside the chat, with no way back to press.
        func onTheList() -> Bool { app.chatsFilterButton(timeout: 1)?.isHittable == true }
        if !onTheList() {
            guard let back = app.appBack(timeout: 5) else { throw notTested("no way back from \(title)") }
            back.tap(); pause(1.5)
        }
        guard onTheList() else { throw notTested("\(title) wasn't left") }
    }

    /// Turns "Needs you" on or off, in the Filter menu of the list's bar. False when the menu didn't show it.
    @discardableResult private func toggleNeedsYou() -> Bool {
        guard let view = app.chatsFilterButton(timeout: 5), view.isHittable else { return false }
        let direct = view.identifier == "chats.filters"
        view.tap(); pause(1)
        if !direct {
            let filter = app.buttons.matching(identifier: "chats.filters").firstMatch
            guard filter.waitForExistence(timeout: 5) else { return false }
            filter.tap(); pause(1)
        }
        let item = app.buttons.matching(NSPredicate(format: "label == 'Needs you'")).firstMatch
        guard item.waitForExistence(timeout: 5) else { return false }
        item.tap(); pause(1.5)
        return true
    }

    /// With "Needs you" on, a chosen chat leaves the list by itself once it's answered on another device. It was still
    /// counted, in the title and in Delete's question, and Delete took it with the others (#1001). Everything is read first
    /// and checked at the end; nothing is deleted when the question counts wrong.
    func testWithNeedsYouOnAnAnsweredChatIsNeitherCountedNorDeleted() throws {
        // A failure that ends the test on the spot runs no `defer`, and the filter would stay on in the app.
        continueAfterFailure = true
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        try launchOnChats()
        let answered = (title: "Rewrite the nightly export job", id: "20260921_093355_d4e5f6")
        let waiting = (title: "Disk cleanup on the log host", id: "20260921_154212_a1b2c3")
        try leaveAsking(answered.title, answered.id)
        try leaveAsking(waiting.title, waiting.id)

        // The filter is remembered by the app, so it's put back however this ends.
        var filtered = false
        defer {
            if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons["Cancel"].firstMatch.tap(); pause(1) }
            let done = app.buttons["chats.select.done"].firstMatch
            if done.exists { done.tap(); pause(1.5) }
            if filtered { say("the filter put back: \(toggleNeedsYou())") }
        }
        filtered = toggleNeedsYou()
        guard filtered else { throw notTested("\"Needs you\" can't be reached in the Filter menu") }
        let other = row("Weekly dependency audit").exists || row("Bot Chat").exists
        guard row(answered.title).waitForExistence(timeout: 10), row(waiting.title).exists, !other else {
            throw notTested("the filter doesn't show the two chats that need an answer, and only those")
        }
        select(from: answered.title)
        let second = reveal(waiting.title)
        guard second.exists, second.isHittable else { throw notTested("\(waiting.title) can't be tapped while choosing") }
        second.tap(); pause(1)
        let before = barTitle()
        guard before == "2 Selected" else { throw notTested("two chats can't be chosen: the title says '\(before)'") }
        shot("select-filter-two-chosen")

        // Answered by another client of the gateway.
        let e = ProcessInfo.processInfo.environment
        guard let device = OtherDevice(e["HERMES_E2E_URL"] ?? "", token: e["HERMES_E2E_TOKEN"] ?? "") else { throw notTested("no address for a second client") }
        defer { device.close() }
        let open = device.call("approval.pending", ["session_id": answered.id])?["approvals"] as? [[String: Any]]
        guard let request = open?.first?["request_id"] as? String,
              device.call("approval.respond", ["session_id": answered.id, "request_id": request, "choice": "once"])?["resolved"] as? Int == 1 else {
            throw notTested("the second client could not answer the approval")
        }
        var left = false
        for _ in 0..<30 where !left { pause(1); left = !row(answered.title).exists }
        guard left, row(waiting.title).exists else { throw notTested("the answered chat did not leave the list, or the waiting one did") }
        pause(1)

        let title = barTitle()
        shot("select-filter-one-left")
        guard let delete = selectionAction("chats.select.delete", "Delete").item else { throw notTested("Delete is neither in the select bar nor in its overflow") }
        delete.tap()
        let question = app.alerts.firstMatch
        guard question.waitForExistence(timeout: 5) else { throw notTested("Delete did not ask first") }
        shot("select-filter-question")
        let asks = question.label
        say("title '\(title)', question '\(asks)'")
        guard title == "1 Selected", asks == "Delete 1 chat?" else {
            return XCTFail("a chat that left the list is still counted: the title says '\(title)', the question '\(asks)'")
        }
        question.buttons["Delete"].tap(); pause(3)
        shot("select-filter-after-delete")
        let chats = try XCTUnwrap(ask("/api/sessions?limit=100"), "the mock didn't list its chats")
        let gone = !chats.contains(waiting.id), kept = chats.contains(answered.id)
        say("the waiting chat is gone \(gone), the answered one is kept \(kept)")
        XCTAssertTrue(gone && kept, "Delete took the wrong chats: the waiting one gone \(gone), the answered one kept \(kept)")
    }
}

/// One text, handed from URLSession's queue to the test.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    func set(_ new: String) { lock.lock(); text = new; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return text }
}

/// Another client of the same gateway, as a second device is: one call at a time, each waited for.
private final class OtherDevice: @unchecked Sendable {
    private let socket: URLSessionWebSocketTask
    private let lock = NSLock()
    private var answers: [Int: [String: Any]] = [:]
    private var calls = 0

    init?(_ address: String, token: String) {
        guard address.hasPrefix("http"), let url = URL(string: "ws" + address.dropFirst(4) + "/api/ws?token=\(token)") else { return nil }
        socket = URLSession.shared.webSocketTask(with: url)
        socket.resume()
        listen()
    }

    func close() { socket.cancel(with: .normalClosure, reason: nil) }

    /// The call's result, or nil: refused, or none within 8 seconds.
    func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        calls += 1
        let id = calls
        guard let data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else { return nil }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            if let answer = answer(id) { return answer }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return nil
    }

    private func answer(_ id: Int) -> [String: Any]? { lock.lock(); defer { lock.unlock() }; return answers[id] }

    private func listen() {
        socket.receive { [weak self] result in
            guard let self, case .success(let message) = result else { return }
            if case .string(let text) = message { self.take(text) }
            self.listen()
        }
    }

    private func take(_ text: String) {
        guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let id = frame["id"] as? Int, let result = frame["result"] as? [String: Any] else { return }
        lock.lock(); answers[id] = result; lock.unlock()
    }
}
