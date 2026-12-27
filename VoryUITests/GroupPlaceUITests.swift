import XCTest

/// The place somebody reads at in a long group chat: over a turn and a fold of the Duo, as new messages come, and on the way back in.
///
/// All need the mock (HERMES_E2E_URL / TOKEN / BUNDLE); each leaves its group there. The group is opened from Chats, or from Bots where a test
/// says so. A place is judged by the message in the middle: it has to be in view again. A thread that isn't scrolled up is NOT TESTED. The
/// mock's two bots answer "@all" about 9 and 12 seconds after it's sent. The runner presses for `SPLIT81 CUE <n> <rotate|open|closed>`.
@MainActor
final class GroupPlaceUITests: XCTestCase {
    private enum Pose: String { case closed, upright = "open-upright", side = "open-side", phone, other }
    private var app: XCUIApplication!
    private static var cues = 0

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Reading

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func say(_ words: String) { print("GROUPPLACE \(words)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "groupplace-\(name)", app: app, includeAllScreens: true) }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private var pose: Pose {
        let s = app.windows.firstMatch.frame.size, short = min(s.width, s.height), long = max(s.width, s.height)
        if UIDevice.current.userInterfaceIdiom != .phone { return .other }
        if short < 550 { return long < 750 ? .closed : .phone }
        if s.width >= 600, s.width < 700, s.height > 900 { return .upright }
        return s.width > 900 && s.height >= 600 && s.height < 700 ? .side : .other
    }
    private var field: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Message the group' OR value == 'Message the group'")).firstMatch
    }
    /// What's drawn now, read in one go, so a row that comes or goes meanwhile can't fail the test.
    private var textsRead = 0
    /// The row of the bots at work, as the last reading had it: whose it is, and where it ends.
    private var typing: (words: String, frame: CGRect)?
    private func texts() -> [(words: String, frame: CGRect)] {
        guard let all = try? app.snapshot() else { textsRead = 0; return [] }
        var found: [(words: String, frame: CGRect)] = []
        typing = nil
        func walk(_ s: XCUIElementSnapshot) {
            let words = s.label.isEmpty ? s.value as? String ?? "" : s.label
            if s.identifier == "group.typing" { typing = (words, s.frame) }
            if !words.isEmpty { found.append((words, s.frame)) }
            for child in s.children { walk(child) }
        }
        walk(all)
        textsRead = found.count
        return found
    }
    /// The mock's messages in view, "Message 12" as 12, from top to bottom: under the bar and over the field.
    private func inView() -> [Int] {
        let place = field.frame
        var seen: [Int: CGFloat] = [:]
        for (words, r) in texts() where words.range(of: "^Message [0-9]+$", options: .regularExpression) != nil {
            guard let n = Int(words.dropFirst("Message ".count)), r.minY >= 60, r.maxY <= place.minY, r.midX > place.minX - 60 else { continue }
            seen[n] = r.minY
        }
        return seen.sorted { $0.value < $1.value }.map(\.key)
    }
    /// The second bot's answer to "@all", in the thread's part of the window.
    private var answerIsInView: Bool {
        let place = field.frame
        return texts().contains { $0.words.contains("take the rest") && $0.frame.minY >= 60 && $0.frame.minY < place.minY && $0.frame.midX > place.minX - 60 }
    }

    // MARK: Doing

    private func address() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], !url.isEmpty, e["HERMES_E2E_TOKEN"]?.isEmpty == false else { throw nothing("needs the mock (HERMES_E2E_URL / TOKEN)") }
        return url
    }
    private func launch(on tab: String) throws {
        let e = ProcessInfo.processInfo.environment, bundle = e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo-gateway", try address(), e["HERMES_E2E_TOKEN"] ?? "", "Workshop", "-companionPromptShown", "YES",
                               "-launchTab", tab, "-restore.openChat", "none", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"] + (takesNotes ? ["-vory-path-probe", "-vory-thread-notes"] : [])
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app.launch()
        guard app.windows.firstMatch.waitForExistence(timeout: 20) else { throw nothing("no window") }
    }
    private final class Answer: @unchecked Sendable { var roomID: String? }
    /// A new group of `events` messages at the mock: its name, and its id in `roomID`.
    private var roomID = "", bots = ["default", "work"]
    private func makeGroup(events: Int = 60) throws -> String {
        let name = "Place \(UUID().uuidString.prefix(4))"
        guard let url = URL(string: try address() + "/api/_mock/rooms") else { throw nothing("no address for the mock") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "handles": bots, "events": events] as [String: Any])
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let room = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["room"] as? [String: Any]
            answer.roomID = room?["room_id"] as? String
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard let id = answer.roomID else { throw nothing("the mock made no group") }
        roomID = id
        return name
    }
    private func row(_ name: String, onBots: Bool) -> XCUIElement {
        onBots ? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
            : app.chatListRows(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }
    private func open(_ name: String, onBots: Bool, _ part: String) throws {
        let row = self.row(name, onBots: onBots)
        guard row.waitForExistence(timeout: 20), row.isHittable else { still("\(part)-list"); throw nothing("\(part): no row of the group") }
        row.tap()
        guard field.waitForExistence(timeout: 20) else { throw nothing("\(part): the group didn't open") }
    }
    /// A new group, open and at its end, in one of `poses`.
    private func openANewGroup(_ part: String, onBots: Bool = false, for poses: [Pose], unevenBy other: OtherDevice? = nil) throws -> String {
        let name = try makeGroup(events: other == nil ? 60 : 12)
        if let other { try fill(by: other, part) }
        try launch(on: onBots ? "bots" : "chats")
        pause(3)
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) \(pose.rawValue) window \(Int(w.width))x\(Int(w.height))")
        // The test before may have left the Duo closed or upright.
        if poses == [.side], pose == .closed || pose == .upright {
            try press(pose == .closed ? "open" : "rotate", until: .side, part)
            app.terminate()
            try launch(on: onBots ? "bots" : "chats")
            pause(3)
        }
        guard poses.contains(pose) else { throw nothing("\(part): not for \(pose.rawValue)") }
        // The Chats list has groups only with its "Group chats" filter on.
        if !onBots, !row(name, onBots: false).waitForExistence(timeout: 4) {
            guard let view = app.chatsFilterButton(timeout: 20) else { throw nothing("\(part): no filters in Chats") }
            view.tap()
            let filters = app.buttons.matching(NSPredicate(format: "identifier != 'chats.view' AND (identifier == 'chats.filters' OR label BEGINSWITH 'Filter')")).firstMatch
            for next in [filters, app.descendants(matching: .any).matching(identifier: "Group chats").firstMatch] {
                guard next.waitForExistence(timeout: 10) else { still("\(part)-filter"); throw nothing("\(part): no \(next)") }
                pause(1)
                next.tap()
            }
            pause(1)
        }
        try open(name, onBots: onBots, part)
        guard other != nil || wait(15, until: { inView().contains(60) }) else { throw nothing("\(part): the group's end isn't in view: \(inView())") }
        pause(1)
        return name
    }
    /// Where a finger may begin on the thread: under a phone's group header, which takes every touch on it.
    private var threadTop: CGFloat {
        let header = app.buttons["group.header"].firstMatch
        return max(130, header.exists ? header.frame.maxY + 16 : 0)
    }
    /// One finger down the thread, toward older messages, or up.
    private func drag(down: Bool) {
        let window = app.windows.firstMatch, x = field.frame.midX, top = threadTop, bottom = field.frame.minY - 20
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        at(down ? top : bottom).press(forDuration: 0.05, thenDragTo: at(down ? bottom : top), withVelocity: .default, thenHoldForDuration: 0.2)
        pause(0.3)
    }
    /// Scrolled up: what's in view then, the thread at rest.
    private func scrollUp(_ part: String, times: Int) throws -> [Int] {
        for _ in 0..<times { drag(down: true) }
        pause(0.7)
        let now = inView()
        guard now.count >= 3, now.max()! < 57 else { throw nothing("\(part): the thread isn't scrolled up: \(now)") }
        return now
    }
    private func press(_ button: String, until want: Pose, _ part: String) throws {
        for _ in 0..<(button == "rotate" ? 3 : 1) where pose != want {
            Self.cues += 1
            print("SPLIT81 CUE \(Self.cues) \(button)"); fflush(nil)
            _ = wait(50) { pose == want }
        }
        guard pose == want else { throw nothing("\(part): the Duo isn't \(want.rawValue)") }
        pause(4)
    }
    private func sendToAll(_ part: String, _ words: String = "@all Pack the tent") throws -> Date {
        field.tap()
        field.typeText(words)
        guard let box = [app.textViews, app.textFields].map({ $0.matching(NSPredicate(format: "value == %@", words)).firstMatch }).first(where: \.exists)
        else { throw nothing("\(part): the field doesn't have the message") }
        // XCTest's typing puts the keyboard away and it comes back by itself: Send is tapped once that is over and the field stands still.
        var stood = box.frame, since = Date()
        guard wait(8, until: {
            if box.frame != stood { (stood, since) = (box.frame, Date()) }
            return keyboardIsUp && Date().timeIntervalSince(since) > 1
        }) else { throw nothing("\(part): the field doesn't stand still over the keyboard") }
        let place = box.frame
        let beside = app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minX >= place.maxX - 1 && abs($0.frame.midY - place.midY) < 12 }
        guard beside.count == 1, beside[0].isEnabled else { throw nothing("\(part): \(beside.count) buttons to send with") }
        beside[0].tap()
        let sent = Date()
        DuoTestHelpers.declineNotificationsIfAsked("groupplace \(part)")
        return sent
    }
    private func judge(_ part: String, _ before: [Int], _ name: String) throws {
        let now = inView(), middle = before[before.count / 2]
        say("PLACE \(part) \(name) | before \(before), middle \(middle) | now \(now), \(textsRead) texts read")
        still("\(part)-\(name)")
        guard textsRead > 0 else { throw nothing("\(part), \(name): the screen couldn't be read") }
        guard !now.isEmpty || answerIsInView else { throw nothing("\(part): no message was read") }
        XCTAssertTrue(now.contains(middle), "\(part), \(name): message \(middle) isn't in view any more, \(now) are")
    }

    // MARK: A turn and a fold

    private func turns(_ part: String, onBots: Bool) throws {
        _ = try openANewGroup(part, onBots: onBots, for: [.side])
        defer { app.terminate() }
        let before = try scrollUp(part, times: 4)
        still("\(part)-before")
        for (want, name) in [(Pose.upright, "upright"), (.side, "back")] {
            try press("rotate", until: want, part)
            guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open \(name)") }
            try judge(part, before, name)
        }
        say("DONE \(part)")
    }
    func testATurnKeepsThePlaceInAGroupInBots() throws { try turns("turn-bots", onBots: true) }
    func testATurnKeepsThePlaceInAGroupInChats() throws { try turns("turn-chats", onBots: false) }

    private func folds(_ part: String, onBots: Bool) throws {
        _ = try openANewGroup(part, onBots: onBots, for: [.side])
        defer { app.terminate() }
        let before = try scrollUp(part, times: 4)
        still("\(part)-before")
        for (button, want) in [("closed", Pose.closed), ("open", .side)] {
            try press(button, until: want, part)
            guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open \(want.rawValue)") }
            try judge(part, before, want.rawValue)
        }
        say("DONE \(part)")
    }
    func testAFoldKeepsThePlaceInAGroupInBots() throws { try folds("fold-bots", onBots: true) }
    func testAFoldKeepsThePlaceInAGroupInChats() throws { try folds("fold-chats", onBots: false) }

    /// The same turn in a group of very different heights, the place among its first ones.
    func testATurnKeepsThePlaceAmongUnevenMessages() throws {
        let part = "turn-uneven", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.side], unevenBy: other)
        defer { app.terminate() }
        pause(4)
        var stands: Int?
        for _ in 0..<18 where stands.map({ $0 > 8 }) ?? true {
            drag(down: true)
            pause(0.7)
            stands = unevenInView().middle
        }
        guard let middle = stands, middle <= 8 else { throw nothing("\(part): none of the first eight stands in the middle: \(stands ?? 0)") }
        say("PLACE \(part) before | \(unevenInView().all), middle \(middle)")
        still("\(part)-before")
        for (want, name) in [(Pose.upright, "upright"), (.side, "back")] {
            try press("rotate", until: want, part)
            guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open \(name)") }
            let now = unevenInView().all
            say("PLACE \(part) \(name) | middle \(middle) | now \(now), \(textsRead) texts read")
            still("\(part)-\(name)")
            guard textsRead > 0 else { throw nothing("\(part), \(name): the screen couldn't be read") }
            XCTAssertTrue(now.contains(middle), "\(part), \(name): uneven message \(middle) isn't in view any more, \(now) are")
        }
        say("DONE \(part)")
    }
    /// Two turns, and between them a message with a bot that types and answers, and no scroll: the same place both times.
    func testABotTypingBetweenTwoTurnsLeavesThePlace() throws {
        let part = "typing", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.side])
        defer { app.terminate() }
        let before = try scrollUp(part, times: 4)
        try press("rotate", until: .upright, part)
        guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open upright") }
        try judge(part, before, "upright")
        try send(16, by: other, part)
        pause(14)
        try judge(part, before, "answered")
        try press("rotate", until: .side, part)
        guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open on its side again") }
        try judge(part, before, "back")
        // The answer did come.
        for _ in 0..<16 where gap(16) == nil { drag(down: false) }
        guard gap(16) != nil else { throw nothing("\(part): no answer came") }
        say("DONE \(part)")
    }

    // MARK: New messages, on an iPhone

    /// Somebody reads further up as a bot answers: what they read stays. A second device sends, so the thread moves by nobody's hand after that.
    func testANewMessageLeavesSomebodyWhoReadsUp() throws {
        let part = "new-up", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        let before = try scrollUp(part, times: 3)
        say("NEW UP before the message | in view \(before)")
        still("\(part)-before")
        try send(16, by: other, part)
        pause(12)
        try judge(part, before, "answered")
        // The answer did come.
        for _ in 0..<16 where gap(16) == nil { drag(down: false) }
        guard gap(16) != nil else { throw nothing("\(part): no answer came") }
        say("DONE \(part)")
    }
    /// Sent from further up, somebody's own message is in view.
    func testAnOwnMessageShowsFromFurtherUp() throws {
        _ = try openANewGroup("own-up", for: [.phone])
        defer { app.terminate() }
        _ = try scrollUp("own-up", times: 3)
        _ = try sendToAll("own-up")
        let isSo = wait(8) {
            let place = field.frame
            return texts().contains { $0.words == "@all Pack the tent" && $0.frame.minY >= 60 && $0.frame.maxY <= place.minY }
        }
        still("own-up")
        guard textsRead > 0 else { throw nothing("own-up: the screen couldn't be read") }
        XCTAssertTrue(isSo, "somebody's own message isn't in view")
        say("DONE own-up")
    }
    /// Somebody at the end taps the status bar, reads at the top, and sends from there: their own message is in view.
    func testAnOwnMessageShowsAfterATapOnTheStatusBar() throws {
        let part = "own-top", words = "@all Bring the stove", bar = XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        // The first one puts a slide under way, which the tap falls into.
        _ = try sendToAll(part)
        guard bar.waitForExistence(timeout: 3) else { throw nothing("\(part): no status bar to tap") }
        bar.tap()
        pause(1.5)
        let up = inView()
        say("OWN TOP | after the tap \(up)")
        guard let last = up.max(), last < 40 else { throw nothing("\(part): the tap didn't take the thread up: \(up)") }
        _ = try sendToAll(part, words)
        let isSo = ownMessageShows(words)
        still(part)
        say("OWN TOP | sent, in view \(inView())")
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        XCTAssertTrue(isSo, "somebody's own message, sent from the top, isn't in view")
        say("DONE \(part)")
    }
    private func ownMessageShows(_ words: String) -> Bool {
        wait(8) {
            let place = field.frame
            return texts().contains { $0.words == words && $0.frame.minY >= 60 && $0.frame.maxY <= place.minY }
        }
    }
    /// One finger, from the end up the thread and still on it while the answers come: they don't pull the thread away.
    func testAMessageUnderAFingerLeavesTheThread() throws {
        _ = try openANewGroup("finger", for: [.phone])
        defer { app.terminate() }
        // The finger does move this thread, and then it goes back to its end.
        drag(down: true)
        guard !inView().isEmpty, !inView().contains(60) else { throw nothing("finger: a drag doesn't move the thread: \(inView())") }
        for _ in 0..<3 { drag(down: false) }
        let sent = try sendToAll("finger")
        guard wait(5, until: { inView().contains(60) }) else { throw nothing("finger: the thread isn't at its end: \(inView())") }
        let window = app.windows.firstMatch, x = field.frame.midX, bottom = field.frame.minY - 20, down = Date().timeIntervalSince(sent)
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        guard down < 7 else { throw nothing(String(format: "finger: down only %.1f s after the send", down)) }
        say(String(format: "FINGER goes down at %.1f s | in view ", down) + "\(inView())")
        at(threadTop).press(forDuration: 0.05, thenDragTo: at(bottom), withVelocity: .default, thenHoldForDuration: 15 - down)
        pause(1)
        let now = inView()
        say(String(format: "FINGER down at %.1f s, up at %.1f s | now ", down, Date().timeIntervalSince(sent)) + "\(now), \(textsRead) texts read")
        still("finger")
        guard textsRead > 0 else { throw nothing("finger: the screen couldn't be read") }
        XCTAssertTrue(!now.isEmpty && !now.contains(60), "the answers pulled the thread to its end, \(now) are in view")
        for _ in 0..<8 where !answerIsInView { drag(down: false) }
        guard answerIsInView else { throw nothing("finger: no answer came") }
        say("DONE finger")
    }

    /// Somebody at the end brings up the keyboard, and a new message comes: in view, over the keyboard.
    func testANewMessageShowsAtTheEndOverTheKeyboard() throws {
        let part = "keyboard", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        try tapForTheKeyboard(part)
        try send(16, by: other, part)
        try judgeEnd(16, part, within: 14)
        guard keyboardIsUp else { throw nothing("\(part): the keyboard went meanwhile") }
        try judgeTheVeryEnd(16, part)
        say("DONE \(part)")
    }
    // MARK: Out and in again, on an iPhone

    private func leave(_ name: String, _ part: String) throws {
        guard let back = app.appBack(ids: ["group.back", "BackButton", "chat.back", "page.back"]) else { throw nothing("\(part): no Back") }
        back.tap()
        let row = self.row(name, onBots: false)
        guard wait(10, until: { row.exists && row.isHittable && !field.exists }) else { throw nothing("\(part): Back doesn't lead to the list") }
    }
    /// Nothing new came: the old place.
    func testBackInWithNothingNewStandsAtTheOldPlace() throws {
        let name = try openANewGroup("again", for: [.phone])
        defer { app.terminate() }
        let before = try scrollUp("again", times: 3)
        still("again-before")
        try leave(name, "again")
        try open(name, onBots: false, "again")
        pause(3)
        try judge("again", before, "opened")
        say("DONE again")
    }
    /// A new message came meanwhile: the end, where it stands.
    func testBackInWithANewMessageStandsAtTheEnd() throws {
        let name = try openANewGroup("again-new", for: [.phone])
        defer { app.terminate() }
        let sent = try sendToAll("again-new")
        _ = try scrollUp("again-new", times: 2)
        try leave(name, "again-new")
        let left = Date().timeIntervalSince(sent)
        guard left < 11 else { throw nothing(String(format: "again-new: left only %.1f s after the send", left)) }
        pause(max(0, 16 - Date().timeIntervalSince(sent)))
        try open(name, onBots: false, "again-new")
        XCTAssertTrue(wait(10) { answerIsInView }, "opened again, the new message isn't in view")
        still("again-new")
        say(String(format: "DONE again-new, left at %.1f s", left))
    }

    /// The app notes each scroll in a copy made for it, and only there: offset, lower edge, what's left to the end, and the phase.
    private var takesNotes = false

    // MARK: Messages of very different heights

    /// Four kinds in turn: one line, a long text, a list, code. Each ends with its number, and a bot's answer to it with "On it." right behind that.
    private func uneven(_ n: Int) -> String {
        switch n % 4 {
        case 0: "Short, end \(n)"
        case 1: "A long one. " + String(repeating: "The tent, the stove and the maps go in first, then the food for four days. ", count: 9) + "end \(n)"
        case 2: "To pack:\n\n" + (1...12).map { "- thing \($0)" }.joined(separator: "\n") + "\n\nend \(n)"
        default: "As code:\n\n```\n" + (1...14).map { "let step\($0) = \($0)" }.joined(separator: "\n") + "\n```\n\nend \(n)"
        }
    }
    /// The uneven messages with any part in view, and the one that stands in the middle of the thread's window. Those somebody sent are drawn as one
    /// text each, from the first word to "end 7"; a bot's answers aren't read here.
    private func unevenInView() -> (all: [Int], middle: Int?) {
        let place = field.frame, half = (100 + place.minY) / 2
        var all: [Int: CGRect] = [:]
        for (words, r) in texts() where words.range(of: "^(Short, |A long one\\.|To pack:|As code:)", options: .regularExpression) != nil {
            guard let end = words.range(of: "end [0-9]+$", options: .regularExpression), let n = Int(words[end].dropFirst(4)),
                  r.maxY > 100, r.minY < place.minY, r.midX > place.minX - 60 else { continue }
            all[n] = r
        }
        return (all.keys.sorted(), all.first { $0.value.minY <= half && $0.value.maxY >= half }?.key)
    }
    private func send(_ n: Int, by other: OtherDevice, _ part: String) throws {
        let sent = other.call("groups.send", ["room_id": roomID, "payload": ["text": uneven(n), "thread_id": "main"]])
        guard sent?["event_id"] != nil else { throw nothing("\(part): the mock didn't take message \(n)") }
    }
    /// Twelve of the uneven ones and a bot's answer to each, behind the group's first twelve. The answers come 4 seconds later.
    private func fill(by other: OtherDevice, _ part: String) throws {
        for n in 1...12 {
            try send(n, by: other, part)
            if n % 3 == 0 { pause(4.5) }
        }
    }
    /// Where the end of the answer to message `n` lies in the window, in view or not. None if it isn't drawn.
    private func end(of n: Int, in all: [(words: String, frame: CGRect)]) -> CGFloat? {
        all.filter { $0.words.range(of: "end \(n)\\**\\. On it", options: .regularExpression) != nil }.map(\.frame.maxY).max()
    }
    /// How far it lies over the field, if it's in view: about 40 points at the thread's end.
    private func gap(_ n: Int) -> CGFloat? {
        let place = field.frame
        return end(of: n, in: texts()).flatMap { $0 > 60 && $0 <= place.minY - 8 ? place.minY - $0 : nil }
    }
    /// The answers that came as a bot's typing row went, and how far over the field each answer rested.
    private var tookTheTypingAlong: Set<Int> = [], rests: [Int: CGFloat] = [:]
    private func judgeEnd(_ n: Int, _ part: String, within seconds: Double) throws {
        // The answer before it goes up with each slide to the end. Where it stood, as often as that can be read: a step back down is a slide that
        // rested higher than it began.
        var steps: [Int] = [], typed = false
        _ = wait(seconds) {
            let place = field.frame, all = texts()
            typed = typed || typing != nil
            if let before = end(of: n - 1, in: all).map({ Int(place.minY - $0) }), steps.last != before { steps.append(before) }
            return end(of: n, in: all).map { $0 > 60 && $0 <= place.minY - 8 } ?? false
        }
        pause(2.5)
        let rest = gap(n), gone = textsRead > 0 && typing == nil
        if typed, gone { tookTheTypingAlong.insert(n) }
        rests[n] = rest
        say("SLIDES \(part) \(n) | the answer before it over the field: " + (steps.isEmpty ? "not drawn" : steps.map(String.init).joined(separator: ", ")))
        say("TYPING \(part) \(n) | a bot's typing row before the answer: \(typed ? "there" : "not seen"), after it: \(gone ? "gone" : "still there")")
        say("REST \(part) \(n) | " + (rest.map { String(format: "%.1f over the field", $0) } ?? "not in view") + ", \(textsRead) texts read")
        still("\(part)-\(n)")
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        if rest == nil {
            for _ in 0..<8 where gap(n) == nil { drag(down: false) }
            guard gap(n) != nil else { throw nothing("\(part): the answer to message \(n) isn't found") }
        }
        XCTAssertNotNil(rest, "\(part): the end of the answer to message \(n) isn't in view")
    }
    /// Where the lowest text with these words ends over the field, below its upper edge as a number under 0. None if it isn't drawn.
    private func over(_ words: String) -> CGFloat? {
        let place = field.frame
        return texts().filter { $0.words.range(of: words, options: .regularExpression) != nil }.map { place.minY - $0.frame.maxY }.min()
    }
    /// Somebody at the end, and what came last rests with these words at its end: how far short of the thread's own end, which a finger looks for
    /// afterwards. 24 points are the end in a single chat, too. `judged` or printed only.
    @discardableResult private func restAtTheEnd(_ words: String, _ part: String, judged: Bool = true) throws -> (short: CGFloat?, end: CGFloat) {
        // Every place it had until it stood still for 2.5 seconds: a second slide shows as a second step.
        var steps: [String] = [], last: Int?, changed = Date()
        let start = Date()
        while Date().timeIntervalSince(start) < 12, Date().timeIntervalSince(changed) < 2.5 {
            let now = over(words).map { Int($0) }
            if now != last { steps.append(String(format: "%.1f s ", Date().timeIntervalSince(start)) + (now.map { "\($0)" } ?? "not drawn")); (last, changed) = (now, Date()) }
            pause(0.1)
        }
        let rest = over(words)
        still("\(part)-rest")
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        for _ in 0..<4 { drag(down: false) }
        pause(1)
        guard let end = over(words) else { throw nothing("\(part): the thread's own end isn't found") }
        still("\(part)-very-end")
        let short = rest.map { end - $0 }
        say("STEPS \(part) | over the field: " + steps.joined(separator: ", "))
        say("SHORT \(part) \(judged ? "judged" : "printed") | " + (short.map { String(format: "%.1f points", $0) } ?? "not drawn") + String(format: ", the very end %.1f over the field", end))
        if judged { XCTAssertTrue(short.map { $0 <= 24 } ?? false, "\(part): the last message rests more than 24 points short of the thread's end, \(short.map { Int($0) } ?? -1)") }
        return (short, end)
    }
    /// XCTest goes on listing the keyboard below the screen once it has gone.
    private var keyboardIsUp: Bool { let keys = app.keyboards.firstMatch; return keys.exists && !keys.frame.isEmpty && keys.frame.minY < app.windows.firstMatch.frame.maxY - 20 }
    /// The keyboard as somebody has it: up once, by a tap, and no typing. XCTest's typing puts it away and it rises again under a thread that stays.
    private func tapForTheKeyboard(_ part: String) throws {
        let low = field.frame.minY
        field.tap()
        guard wait(8, until: { keyboardIsUp && field.frame.minY < low - 150 }) else { throw nothing("\(part): no keyboard came up") }
        pause(1)
        say("KEYBOARD \(part) | field from \(Int(low)) to \(Int(field.frame.minY)) | in view \(inView())")
    }
    /// The end of the answer to message `n`, once it's in view: how far it rests from the thread's own end.
    @discardableResult private func judgeTheVeryEnd(_ n: Int, _ part: String) throws -> CGFloat { try restAtTheEnd("end \(n)\\**\\. On it", part).end }
    private func secondDevice() throws -> OtherDevice {
        guard let other = OtherDevice(try address(), token: ProcessInfo.processInfo.environment["HERMES_E2E_TOKEN"] ?? "") else { throw nothing("no second device") }
        return other
    }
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
