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
                               "-launchTab", tab, "-restore.openChat", "none", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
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
    private func openANewGroup(_ part: String, onBots: Bool = false, for poses: [Pose], unevenBy other: OtherDevice? = nil, events: Int = 60) throws -> String {
        let name = try makeGroup(events: other == nil ? events : 12)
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
        guard other != nil || wait(15, until: { inView().contains(events) }) else { throw nothing("\(part): the group's end isn't in view: \(inView())") }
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
            // While it turns, the window's size can be read in between: the pose stands once three readings in a row say so.
            var stood = 0
            _ = wait(50) { stood = pose == want ? stood + 1 : 0; return stood >= 3 }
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
    /// Where the title stands while it can be tapped: scrolled up, it goes away.
    private var titleStood = CGRect.zero
    /// The members' sheet. A hidden title comes back by a tap where it stood, and only its second one opens the sheet.
    private func openTheMembers(_ part: String) throws {
        let title = app.buttons["group.header"].firstMatch
        if !title.isHittable {
            guard !titleStood.isEmpty else { throw nothing("\(part): nobody knows where the title stood") }
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: titleStood.midX, dy: titleStood.midY)).tap()
            guard wait(4, until: { title.isHittable }) else { throw nothing("\(part): the title doesn't come back") }
        }
        title.tap()
    }
    /// The keyboard as somebody has it: up once, by a tap, and no typing. XCTest's typing puts it away and it rises again under a thread that stays.
    private func tapForTheKeyboard(_ part: String) throws {
        let title = app.buttons["group.header"].firstMatch
        if title.isHittable { titleStood = title.frame }
        let low = field.frame.minY
        field.tap()
        guard wait(8, until: { keyboardIsUp && field.frame.minY < low - 150 }) else { throw nothing("\(part): no keyboard came up") }
        pause(1)
        say("KEYBOARD \(part) | field from \(Int(low)) to \(Int(field.frame.minY)) | in view \(inView())")
    }
    /// Both bots' answers to "@all" from a second device, for somebody at the end.
    private func answersAtTheEnd(_ part: String, keyboard: Bool) throws {
        let other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        if keyboard { try tapForTheKeyboard(part) }
        say("BEFORE \(part) | message 60 over the field: " + (over("^Message 60$").map { "\(Int($0))" } ?? "not drawn"))
        let sent = Date()
        guard other.call("groups.send", ["room_id": roomID, "payload": ["text": "@all Pack the tent", "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock didn't take the message") }
        // The first answer, with the second bot still at work under it.
        guard wait(14, until: { over("take the first half") != nil }) else { throw nothing("\(part): no first answer") }
        let under = typing != nil
        pause(1)
        say("FIRST \(part) | the first answer over the field: " + (over("take the first half").map { "\(Int($0))" } ?? "not drawn"))
        guard wait(10, until: { over("take the rest") != nil }) else { throw nothing("\(part): no second answer") }
        let gone = typing == nil
        say(String(format: "SECOND \(part) | after %.1f s", Date().timeIntervalSince(sent)))
        say("TYPING \(part) | a bot's typing row under the first answer: \(under ? "there" : "not seen"), after the second: \(gone ? "gone" : "still there")")
        try restAtTheEnd("take the rest", part)
        guard keyboardIsUp == keyboard else { throw nothing("\(part): the keyboard came or went meanwhile") }
        guard under, gone else { throw nothing("\(part): no typing row that left with the last answer") }
        say("DONE \(part)")
    }
    func testAnswersRestAtTheEndOverATappedKeyboard() throws { try answersAtTheEnd("end-tap", keyboard: true) }
    func testAnswersRestAtTheEndWithoutAKeyboard() throws { try answersAtTheEnd("end-low", keyboard: false) }
    /// Four bots asked at once, with a long text that the first and the fourth repeat: a long answer while three are still at work, and a long one
    /// that takes the typing row along. How far short each rests, for somebody at the end.
    func testLongAnswersOfFourBotsRestAtTheEnd() throws {
        let part = "end-four", long = "take the first half", other = try secondDevice()
        defer { other.close() }
        bots = ["default", "work", "mila", "otto"]
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        func ask(_ words: String) throws {
            guard other.call("groups.send", ["room_id": roomID, "payload": ["text": "@all " + words, "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock didn't take the message") }
        }
        /// Where the typing row ends over the field.
        func typingOver() -> CGFloat? { let place = field.frame; _ = texts(); return typing.map { place.minY - $0.frame.maxY } }
        let sent = Date()
        func at() -> Double { Date().timeIntervalSince(sent) }
        try ask(String(repeating: "The tent, the stove and the maps go in first, then the food for four days. ", count: 8) + "end 16")
        // The first answer comes at 9 seconds, the second at 12.
        _ = wait(14) { over(long) != nil || at() > 10.4 }
        var steps: [String] = [], last: Int?, under: CGFloat?, names = "nobody"
        repeat {
            under = typingOver()
            names = typing?.words ?? "nobody"
            let now = under.map { Int($0) }
            if now != last || steps.isEmpty { steps.append(String(format: "%.1f s ", at()) + (now.map { "\($0)" } ?? "not drawn")); last = now }
            pause(0.1)
        } while at() < 11.2
        let read = at(), firstEnd = over(long)
        say("FIRST \(part) | the answer over the field: " + (firstEnd.map { "\(Int($0))" } ?? "not drawn") + ", the typing row under it: " + steps.joined(separator: ", ") + " | \(names)")
        guard read < 12 else { throw nothing(String(format: "\(part): the first answer was read only at %.1f s", read)) }
        // The fourth comes at 18 seconds.
        var typedAt = 0.0
        _ = wait(20) {
            let row = typingOver()
            if row != nil { typedAt = at() }
            return at() > 19.5 || (at() > 17.9 && row == nil && textsRead > 0)
        }
        say(String(format: "TYPING \(part) | a typing row until %.1f s, gone at %.1f s", typedAt, at()))
        let (rest, end) = try restAtTheEnd(long, part, judged: false)
        // Higher than the thread's end lets it stand, that's the first answer: the fourth isn't drawn.
        let fourth = rest.flatMap { $0 < -4 ? nil : $0 }
        // Where the typing row ends at the thread's own end: read before the next answer comes, 9 seconds after this.
        let more = Date()
        try ask("Once more")
        _ = wait(4) { typingOver() != nil }
        pause(1)
        drag(down: false)
        pause(0.5)
        let low = typingOver(), taken = Date().timeIntervalSince(more)
        func points(_ p: CGFloat?) -> String { p.map { String(format: "%.1f", $0) } ?? "not drawn" }
        say("REFERENCE \(part) | the typing row \(points(low)) over the field at the very end, \(String(format: "%.1f s", taken)) after \"Once more\", the last answer's \(points(end))")
        pause(max(0, 21 - Date().timeIntervalSince(more)))
        // It ends lower than the words in the last bubble did, and over the field. Otherwise the thread wasn't at its end.
        let counts = taken < 8.5 && low.map { $0 > 0 && $0 <= end } ?? false, first = counts ? under.map { low! - $0 } : nil
        say("SHORT \(part) judged | the first \(counts ? points(first) : "not measured"), the fourth \(points(fourth)) points, the very end \(points(end)) over the field")
        XCTAssertTrue((fourth ?? 99) <= 24, "\(part): a long answer rests more than 24 points short of the thread's end, the fourth \(points(fourth))")
        if counts, (first ?? 99) >= -4 {
            XCTAssertTrue((first ?? 99) <= 24, "\(part): a long answer rests more than 24 points short of the thread's end, the first \(points(first))")
        } else { say("NOT TESTED: \(part): how far short the first answer rests: \(counts ? "\(points(first)), over the thread's end" : "no reference")") }
        guard firstEnd != nil, typedAt > 15 else { throw nothing("\(part): no typing row under the first answer and up to the fourth") }
        say("DONE \(part)")
    }

    /// The end of the answer to message `n`, once it's in view: how far it rests from the thread's own end.
    @discardableResult private func judgeTheVeryEnd(_ n: Int, _ part: String) throws -> CGFloat { try restAtTheEnd("end \(n)\\**\\. On it", part).end }
    private func secondDevice() throws -> OtherDevice {
        guard let other = OtherDevice(try address(), token: ProcessInfo.processInfo.environment["HERMES_E2E_TOKEN"] ?? "") else { throw nothing("no second device") }
        return other
    }
    /// Somebody at the end of such a group, and three new messages with their answers, one after the other.
    func testUnevenMessagesShowAtTheEnd() throws {
        let other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup("uneven", for: [.phone], unevenBy: other)
        defer { app.terminate() }
        try judgeEnd(12, "uneven", within: 15)
        for n in 13...15 {
            pause(2)
            try send(n, by: other, "uneven")
            try judgeEnd(n, "uneven", within: 14)
        }
        let very = try judgeTheVeryEnd(15, "uneven")
        // Each answer ends with the same words, so each has the same very end. The twelfth is the one the group opened at: printed only.
        for n in 12...14 {
            let short = rests[n].map { very - $0 }
            say("SHORT uneven \(n) \(n == 12 ? "printed" : "judged") | " + (short.map { String(format: "%.1f points", $0) } ?? "not in view"))
            if n > 12 { XCTAssertTrue(short.map { $0 <= 24 } ?? false, "uneven: the answer to message \(n) rested more than 24 points short of the thread's end, \(short.map { Int($0) } ?? -1)") }
        }
        guard tookTheTypingAlong.isSuperset(of: 13...15) else { throw nothing("uneven: a typing row left only with the answers to \(tookTheTypingAlong.sorted())") }
        say("DONE uneven")
    }

    // MARK: The keyboard, and all of it in a row

    /// How much of the thread's part of the window isn't its plain background, from the group's header to the field. An empty thread has next to nothing.
    private func ink() throws -> Double {
        let place = field.frame, window = app.windows.firstMatch, w = window.frame
        guard let picture = window.screenshot().image.cgImage, w.width > 0 else { throw nothing("no picture of the thread") }
        let scale = CGFloat(picture.width) / w.width, top = threadTop + 8
        guard place.minY - 14 > top, let part = picture.cropping(to: CGRect(x: 0, y: top * scale, width: w.width * scale, height: (place.minY - 14 - top) * scale)) else { throw nothing("no picture of the thread") }
        let wide = 200, high = max(1, Int((place.minY - 14 - top) / 2))
        var grays = [UInt8](repeating: 0, count: wide * high)
        let drawn = grays.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(part, in: CGRect(x: 0, y: 0, width: wide, height: high))
            return true
        }
        guard drawn else { throw nothing("the picture can't be read") }
        var counts = [Int](repeating: 0, count: 256)
        for g in grays { counts[Int(g)] += 1 }
        let plain = counts.indices.max { counts[$0] < counts[$1] } ?? 255
        return Double(grays.filter { abs(Int($0) - plain) > 8 }.count) / Double(grays.count)
    }
    /// The last message stands over the field, no more than a typing row above it, and the thread's picture isn't empty.
    private func judgeTheLast(_ words: String, _ part: String, _ when: String, printed: Bool = false) throws {
        let place = over(words), read = textsRead, share = try ink()
        still("\(part)-\(when.replacingOccurrences(of: " ", with: "-"))")
        let said = (place.map { "\(Int($0)) over the field" } ?? "not drawn") + String(format: ", %.1f%% of the thread drawn", share * 100)
        say("LAST \(part), \(when) | \(said)")
        guard read > 0 else { throw nothing("\(part), \(when): the screen couldn't be read") }
        if printed { return }
        XCTAssertTrue((place.map { $0 >= 8 && $0 <= 160 } ?? false) && share >= 0.03, "\(part), \(when): the last message isn't over the field: \(said)")
    }
    /// A tap brings the keyboard, and nothing new comes. Then it goes and comes again: XCTest's typing does that by itself, a letter and its deletion.
    private func theKeyboardComesGoesAndComes(_ words: String, _ part: String) throws {
        try judgeTheLast(words, part, "no keyboard")
        try tapForTheKeyboard(part)
        try judgeTheLast(words, part, "keyboard")
        pause(3)
        try judgeTheLast(words, part, "keyboard for 3 s")
        let up = field.frame.minY
        app.typeText("a" + XCUIKeyboardKey.delete.rawValue)
        let went = wait(3) { field.exists && field.frame.minY > up + 150 }
        guard wait(8, until: { field.exists && keyboardIsUp && abs(field.frame.minY - up) < 8 }) else { throw nothing("\(part): the keyboard didn't come again") }
        pause(1)
        if !went { say("KEYBOARD \(part) | it went too shortly to be read") }
        // Printed only: XCTest's typing isn't how somebody closes the keyboard.
        try judgeTheLast(words, part, "keyboard again", printed: true)
        pause(3)
        try judgeTheLast(words, part, "keyboard again for 3 s", printed: true)
    }
    /// Somebody at the end taps the field and nothing new comes: the last messages stay over the keyboard.
    func testTheKeyboardLeavesTheLastMessagesInView() throws {
        let part = "keys"
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        try theKeyboardComesGoesAndComes("^Message 60$", part)
        say("DONE \(part)")
    }
    /// The same with three messages, less than the window holds.
    func testTheKeyboardLeavesAShortGroupInView() throws {
        let part = "short-group"
        let name = try makeGroup(events: 3)
        try launch(on: "bots")
        defer { app.terminate() }
        pause(3)
        guard pose == .phone else { throw nothing("\(part): not for \(pose.rawValue)") }
        try open(name, onBots: true, part)
        guard wait(15, until: { inView() == [1, 2, 3] }) else { throw nothing("\(part): not three messages in view: \(inView())") }
        pause(1)
        try tapForTheKeyboard(part)
        for when in ["keyboard", "keyboard for 3 s"] {
            let now = inView(), read = textsRead, share = try ink()
            still("\(part)-\(when.replacingOccurrences(of: " ", with: "-"))")
            say("LAST \(part), \(when) | in view \(now)" + String(format: ", %.1f%% of the thread drawn", share * 100))
            guard read > 0 else { throw nothing("\(part): the screen couldn't be read") }
            XCTAssertTrue(now.contains(3) && share >= 0.03, "\(part), \(when): the last message isn't over the field, \(now) are in view")
            pause(3)
        }
        say("DONE \(part)")
    }
    /// Nine messages that fit the window, and four more with an answer to each from a second device: the thread outgrows the window, and what came last
    /// is in view every time.
    func testAGroupThatOutgrowsTheWindowShowsWhatComes() throws {
        let part = "outgrows", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.phone], events: 9)
        defer { app.terminate() }
        pause(2)
        guard inView() == Array(1...9) else { throw nothing("\(part): it doesn't just fit: \(inView())") }
        var wrong: [String] = []
        for n in 1...4 {
            let words = "Grows \(n) over"
            guard other.call("groups.send", ["room_id": roomID, "payload": ["text": words, "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock took no message") }
            pause(8)
            let place = over("\(words).*On it"), seen = inView()
            guard textsRead > 0 else { throw nothing("\(part) \(n): the screen couldn't be read") }
            still("\(part)-\(n)")
            let stands = place.map { "\(Int($0)) over the field" } ?? "not drawn"
            say("OUTGROWS \(part) \(n) | the answer \(stands), in view \(seen)")
            if (place ?? -1) < 0 { wrong.append("\(n): \(stands)") }
        }
        guard !inView().contains(1) else { throw nothing("\(part): all of it still fits") }
        XCTAssertTrue(wrong.isEmpty, "a group that outgrows the window doesn't show what came last: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    /// The keyboard goes, under the members' sheet or for another app, and comes back by itself.
    private func goesAndComes(_ how: String, _ part: String) throws {
        if how == "sheet" {
            try openTheMembers(part)
            let done = app.buttons["Done"].firstMatch
            guard done.waitForExistence(timeout: 5) else { throw nothing("\(part): the sheet didn't open") }
            say("SHEET \(part) | the members' sheet is open")
            pause(1.5)
            done.tap()
        } else {
            XCUIDevice.shared.press(.home)
            pause(2)
            app.activate()
        }
        guard field.waitForExistence(timeout: 10), wait(8, until: { keyboardIsUp }) else { throw nothing("\(part): the keyboard doesn't come back from the \(how)") }
        pause(1.5)
    }
    /// A group of a height near the window's: its end stays over the field each time the keyboard comes. Somebody who scrolls up a little over the
    /// keyboard stands at the end again once it goes, and so they do as it comes back.
    private func nearTheBorder(_ events: Int, _ part: String) throws {
        let last = "^Message \(events)$"
        _ = try openANewGroup(part, for: [.phone], events: events)
        defer { app.terminate() }
        pause(2)
        guard let low = over(last), low >= 0, inView().contains(events) else { throw nothing("\(part): it doesn't begin at its end") }
        var wrong: [String] = []
        func look(_ when: String) throws {
            let place = over(last), seen = inView()
            guard textsRead > 0 else { throw nothing("\(part), \(when): the screen couldn't be read") }
            still("\(part)-\(when)")
            let stands = place.map { "\(Int($0)) over the field" } ?? "not drawn"
            say("BORDER \(part), \(when) | \(Int(low)) without a keyboard, \(stands), in view \(seen)")
            if (place ?? -1) < 0 { wrong.append("the end, \(when): \(stands)") }
        }
        try tapForTheKeyboard(part)
        pause(1)
        try look("tap")
        for how in ["sheet", "background", "sheet"] { try goesAndComes(how, part); try look(how) }
        // A little further up, by a finger: less than the keyboard is high.
        let window = app.windows.firstMatch, x = field.frame.midX, top = threadTop + 20
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        at(top).press(forDuration: 0.05, thenDragTo: at(top + 100), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
        guard (over(last) ?? -999) <= low - 24 else { throw nothing("\(part): the finger didn't leave the end: \(inView())") }
        for how in ["sheet", "background"] {
            try goesAndComes(how, part)
            try look("up, \(how)")
        }
        XCTAssertTrue(wrong.isEmpty, "a group near the window's height moves as the keyboard comes: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    func testAGroupThatJustFitsHoldsOverTheKeyboard() throws { try nearTheBorder(9, "nine") }
    func testAGroupThatJustDoesNotFitHoldsOverTheKeyboard() throws { try nearTheBorder(10, "ten") }
    /// Two short messages stay where they are: nothing moves as the keyboard comes, twice.
    func testTwoShortMessagesStayAsTheKeyboardComes() throws {
        let part = "two"
        _ = try openANewGroup(part, for: [.phone], events: 2)
        defer { app.terminate() }
        pause(2)
        func tops() -> [Int] { (1...2).compactMap { n in texts().first { $0.words == "Message \(n)" }.map { Int($0.frame.minY.rounded()) } } }
        let before = tops()
        guard before.count == 2 else { throw nothing("\(part): \(before.count) of 2 messages are drawn") }
        try tapForTheKeyboard(part)
        pause(1)
        let tapped = tops()
        try goesAndComes("sheet", part)
        let again = tops()
        still(part)
        say("TWO \(part) | \(before), then \(tapped), then \(again)")
        guard tapped.count == 2, again.count == 2 else { return XCTFail("a message of two isn't drawn: \(tapped), \(again)") }
        XCTAssertTrue(zip(before + before, tapped + again).allSatisfy { abs($0 - $1) <= 1 }, "two short messages move as the keyboard comes: \(before), \(tapped), \(again)")
        say("DONE \(part)")
    }
    /// Four messages fit over the keyboard, with less than two lines to spare: the field grows by two, and later somebody's own message and its answer
    /// make the thread longer than that. The last thing on the page stays over the field.
    func testAGroupThatFitsOverTheKeyboardOutgrowsIt() throws {
        let part = "four", last = "^Message 4$"
        _ = try openANewGroup(part, for: [.phone], events: 4)
        defer { app.terminate() }
        pause(2)
        try tapForTheKeyboard(part)
        guard inView() == Array(1...4), let low = over(last), low >= 0 else { throw nothing("\(part): it doesn't fit over the keyboard: \(inView())") }
        app.typeText("Three lines" + String(repeating: " more words", count: 8))
        guard let box = [app.textViews, app.textFields].map({ $0.matching(NSPredicate(format: "value BEGINSWITH 'Three lines'")).firstMatch }).first(where: \.exists)
        else { throw nothing("\(part): the field doesn't have the words") }
        var stood = box.frame, since = Date()
        guard wait(10, until: {
            if box.frame != stood { (stood, since) = (box.frame, Date()) }
            return keyboardIsUp && Date().timeIntervalSince(since) > 1.5
        }), box.frame.height > 45 else { throw nothing("\(part): the field doesn't stand still with three lines, \(Int(box.frame.height)) points high") }
        let edge = box.frame.minY, grown = texts().filter { $0.words == "Message 4" }.map { edge - $0.frame.maxY }.min()
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        still("\(part)-grown")
        say("FOUR \(part), grown | field \(Int(box.frame.height)) points high, \(Int(low)) before, " + (grown.map { "\(Int($0)) over the field" } ?? "not drawn"))
        XCTAssertTrue((grown ?? -1) >= 0, "a field of three lines covers the last message of four")
        let place = box.frame, beside = app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minX >= place.maxX - 1 && abs($0.frame.midY - place.midY) < 40 }
        guard beside.count == 1, beside[0].isEnabled else { throw nothing("\(part): \(beside.count) buttons to send with") }
        beside[0].tap()
        DuoTestHelpers.declineNotificationsIfAsked("groupplace \(part)")
        guard wait(5, until: { field.exists && keyboardIsUp }) else { throw nothing("\(part): the message wasn't sent over the keyboard") }
        // The lowest words on the page while a bot answers, whatever they are, each half second: the message, the typing row, the answer.
        var lowest: [Int] = []
        for _ in 0..<16 {
            let line = field.frame.minY, now = texts().filter { $0.frame.minX >= 0 && $0.frame.maxY > threadTop && $0.words.range(of: "^Message [0-9]|^Three lines|On it|typing", options: .regularExpression) != nil }
            if let deep = now.map({ line - $0.frame.maxY }).min() { lowest.append(Int(deep)) }
            pause(0.5)
        }
        say("FOUR \(part), sent | the lowest words over the field, each half second: \(lowest)")
        let answer = over("On it\\.")
        still("\(part)-answered")
        guard let answer else { throw nothing("\(part): no answer") }
        XCTAssertTrue(answer >= 0, "the keyboard covers the answer that makes the thread too long: \(Int(answer))")
        say("DONE \(part)")
    }
    /// Somebody scrolls up a little over the keyboard and opens the members' sheet. The keyboard goes with it, and the thread stands at its end again,
    /// without a finger. What comes under the sheet is followed: back on the page, the answer stands over the field.
    private func comesUnderTheSheet(_ events: Int, _ part: String) throws {
        let last = "^Message \(events)$", words = "Under the sheet", answer = "\(words).*On it", other = try secondDevice()
        defer { other.close() }
        _ = try openANewGroup(part, for: [.phone], events: events)
        defer { app.terminate() }
        pause(2)
        try tapForTheKeyboard(part)
        pause(1)
        // Where the keyboard covers the end, a finger finds it first: only from there is a little further up what it says.
        for _ in 0..<4 where (over(last) ?? -1) < 0 { drag(down: false); pause(1) }
        guard let low = over(last), low >= 0 else { throw nothing("\(part): the end isn't over the keyboard") }
        let window = app.windows.firstMatch, x = field.frame.midX, top = threadTop + 20
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        at(top).press(forDuration: 0.05, thenDragTo: at(top + 100), withVelocity: .slow, thenHoldForDuration: 0.3)
        pause(2)
        guard (over(last) ?? -999) <= low - 24 else { throw nothing("\(part): the finger didn't leave the end") }
        try openTheMembers(part)
        let done = app.buttons["Done"].firstMatch
        guard done.waitForExistence(timeout: 5) else { throw nothing("\(part): the sheet didn't open") }
        say("SHEET \(part) | the members' sheet is open")
        pause(2)
        guard other.call("groups.send", ["room_id": roomID, "payload": ["text": words, "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock took no message") }
        pause(12)
        done.tap()
        guard field.waitForExistence(timeout: 10), wait(8, until: { keyboardIsUp }) else { throw nothing("\(part): the keyboard doesn't come back from the sheet") }
        pause(2)
        let place = over(answer), seen = inView()
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        still(part)
        say("UNDER \(part) | the answer " + (place.map { "\(Int($0)) over the field" } ?? "not drawn") + ", in view \(seen)")
        if (place ?? -1) < 0 {
            // It has to have come, or nothing is judged.
            for _ in 0..<6 where (over(answer) ?? -1) < 0 { drag(down: false) }
            guard (over(answer) ?? -1) >= 0 else { throw nothing("\(part): the answer didn't come") }
            say("UNDER \(part) | a finger finds the answer further down")
        }
        XCTAssertTrue((place ?? -1) >= 0, "\(part): what came under the sheet isn't followed: \(place.map { "\(Int($0)) over the field" } ?? "not drawn")")
        say("DONE \(part)")
    }
    func testWhatComesUnderTheSheetIsFollowedInAShortGroup() throws { try comesUnderTheSheet(9, "under-nine") }
    func testWhatComesUnderTheSheetIsFollowedInALongerGroup() throws { try comesUnderTheSheet(20, "under-twenty") }
    /// A finger's way down the thread, toward older messages, in slow steps that don't roll on.
    private func up(_ points: CGFloat, inStepsOf step: CGFloat) {
        let window = app.windows.firstMatch, x = field.frame.midX, top = threadTop + 20
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        for _ in 0..<max(1, Int((points / step).rounded())) { at(top).press(forDuration: 0.05, thenDragTo: at(top + step), withVelocity: .slow, thenHoldForDuration: 0.3); pause(0.5) }
        pause(1.5)
    }
    /// Left a little over the end, further than the 24 points that count as the end: with nothing new the group opens there again.
    func testBackInJustOverTheEndStandsAtTheOldPlace() throws {
        let part = "again-low", last = "^Message 60$"
        let name = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        pause(2)
        guard let low = over(last), low >= 0 else { throw nothing("\(part): it doesn't begin at its end") }
        up(60, inStepsOf: 60)
        guard let place = over(last), low - place >= 30, low - place <= 80 else { throw nothing("\(part): the finger left it \(over(last).map { Int(low - $0) } ?? -9999) points over the end") }
        try leave(name, part)
        try open(name, onBots: false, part)
        pause(3)
        let now = over(last)
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        still(part)
        say("LOW \(part) | message 60 at \(Int(low)) at the end, \(Int(place)) as left, then " + (now.map { "\(Int($0))" } ?? "not drawn"))
        XCTAssertTrue(now.map { abs($0 - low) > 24 } ?? false, "a group left \(Int(low - place)) points over its end opens at the end: \(now.map { Int($0) } ?? -9999)")
        say("DONE \(part)")
    }
    /// Nine messages that don't fit on the open Duo's side, left a little over the end. Upright all of them fit.
    private func turnedToFit(_ part: String) throws -> (low: CGFloat, left: CGFloat, seen: [Int]) {
        let last = "^Message 9$"
        _ = try openANewGroup(part, for: [.side], events: 9)
        pause(2)
        guard let low = over(last), low >= 0 else { throw nothing("\(part): it doesn't begin at its end") }
        up(100, inStepsOf: 100)
        guard let left = over(last), left <= low - 24 else { throw nothing("\(part): the finger didn't leave the end") }
        let before = inView()
        try press("rotate", until: .upright, part)
        guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open upright") }
        pause(3)
        let seen = inView()
        still("\(part)-anew")
        say("AGAIN \(part) | message 9 at \(Int(low)) at the end, \(Int(left)) as left, upright \(over(last).map { Int($0) } ?? -9999), in view \(seen)")
        guard seen == Array(1...9), !keyboardIsUp else { throw nothing("\(part): not all nine are in view upright") }
        return (low, left, before)
    }
    /// Two messages from a second device with an answer to each. At the end an answer rests 67 points over the field, or higher while all of it fits.
    private func followsTwoAnswers(_ part: String, by other: OtherDevice) throws -> [String] {
        var wrong: [String] = []
        for n in 1...2 {
            guard other.call("groups.send", ["room_id": roomID, "payload": ["text": "Anew \(n) over", "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock took no message") }
            pause(9)
            let place = over("Anew \(n) over.*On it")
            guard textsRead > 0 else { throw nothing("\(part), answer \(n): the screen couldn't be read") }
            still("\(part)-answer-\(n)")
            let stands = place.map { "\(Int($0)) over the field" } ?? "not drawn"
            say("AGAIN \(part), answer \(n) | \(stands), in view \(inView())")
            if (place ?? -9999) < 67 - 24 { wrong.append("answer \(n): \(stands)") }
        }
        return wrong
    }
    func testAnswersAreFollowedAfterATurnThatFits() throws {
        let part = "fits-answers", other = try secondDevice()
        defer { other.close(); app.terminate() }
        _ = try turnedToFit(part)
        let wrong = try followsTwoAnswers(part, by: other)
        XCTAssertTrue(wrong.isEmpty, "\(part): the thread stays behind what comes after a turn: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    /// Nothing new came: back on its side the group stands where it was left, not at its end.
    func testATurnThereAndBackLeavesAShortGroupWhereItWas() throws {
        let part = "fits-return"
        defer { app.terminate() }
        let (low, left, before) = try turnedToFit(part)
        try press("rotate", until: .side, part)
        guard field.waitForExistence(timeout: 10) else { throw nothing("\(part): the group isn't open on its side") }
        pause(3)
        let place = over("^Message 9$"), now = inView()
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        still("\(part)-back")
        say("AGAIN \(part), back | message 9 at \(Int(low)) at the end, \(Int(left)) as left, then \(place.map { Int($0) } ?? -9999), in view \(before) before, \(now) now")
        guard let place else { throw nothing("\(part): message 9 isn't drawn after the way back, \(textsRead) texts read, in view \(now)") }
        XCTAssertTrue(place <= low - 24, "\(part): a turn there and back takes a reader to the end: \(Int(place))")
        XCTAssertTrue(now.contains(where: before.contains), "\(part): nothing that was in view before the turn is in view after the way back: \(before), then \(now)")
        say("DONE \(part)")
    }
    /// Somebody further up than the keyboard is high: the thread's end doesn't come to them as it goes, and they stay as it comes again.
    func testAReaderFurtherUpThanTheKeyboardStays() throws {
        let part = "reader"
        _ = try openANewGroup(part, for: [.phone], events: 20)
        defer { app.terminate() }
        pause(2)
        let line = field.frame.minY
        try tapForTheKeyboard(part)
        pause(1)
        guard let low = over("^Message 20$"), low >= 0 else { throw nothing("\(part): it doesn't begin at its end") }
        let rises = line - field.frame.minY
        // How far it went is measured by a message that stands in view before and after each drag.
        var far: CGFloat = 0
        for _ in 0..<2 {
            guard let first = inView().first, let from = over("^Message \(first)$") else { throw nothing("\(part): no message to measure by") }
            up(180, inStepsOf: 180)
            guard let to = over("^Message \(first)$") else { throw nothing("\(part): message \(first) went out of the page") }
            far += from - to
        }
        say("READER \(part) | \(Int(far)) points over the end with the keyboard, \(Int(far - rises)) without it")
        guard far - rises >= 24 else { throw nothing("\(part): without the keyboard it stands at its end: \(Int(far - rises))") }
        let seen = inView()
        guard seen.count >= 3, let mark = seen.dropLast().last, mark < 18, let place = over("^Message \(mark)$") else { throw nothing("\(part): the finger didn't go far enough up: \(seen)") }
        var wrong: [String] = []
        for how in ["sheet", "background"] {
            try goesAndComes(how, part)
            let now = over("^Message \(mark)$")
            guard textsRead > 0 else { throw nothing("\(part), \(how): the screen couldn't be read") }
            say("READER \(part), \(how) | message \(mark) at \(Int(place)), then " + (now.map { "\(Int($0))" } ?? "not drawn"))
            if !(now.map { abs($0 - place) <= 8 } ?? false) { wrong.append("\(how): message \(mark) from \(Int(place)) to \(now.map { Int($0) } ?? -9999)") }
        }
        XCTAssertTrue(wrong.isEmpty, "a reader further up moves as the keyboard comes: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    /// Opened, and nobody has touched it: how far it stands from its very end.
    func testAGroupOpensAtItsEnd() throws {
        let part = "opened"
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        try restAtTheEnd("^Message 60$", part)
        say("DONE \(part)")
    }
    /// Somebody at the end stays there as the keyboard comes: three times by a tap, since one tap isn't like the next, once with the app from the
    /// background, and once as the members' sheet closes. Between the taps it goes with the page, by Back. All of it is printed before any of it
    /// is judged.
    func testTheKeyboardLeavesTheEndInView() throws {
        let part = "keys-end", last = "^Message 60$"
        let name = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        pause(2)
        guard let rest = over(last), rest >= 0 else { throw nothing("\(part): the last message isn't over the field without a keyboard") }
        say("KEYS \(part), no keyboard | \(Int(rest)) over the field")
        var wrong: [String] = [], readings = 0
        /// Over the field, and no further from it than without a keyboard, so a thread that ran away or went blank is wrong as well.
        func isAtTheEnd(_ place: CGFloat?) -> Bool { place.map { $0 >= 0 && $0 <= rest + 24 } ?? false }
        func look(_ when: String) throws {
            let place = over(last), seen = inView()
            guard textsRead > 0 else { throw nothing("\(part), \(when): the screen couldn't be read") }
            still("\(part)-\(when.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "-"))")
            let stands = place.map { "\(Int($0)) over the field" } ?? "not drawn"
            say("KEYS \(part), \(when) | keyboard \(keyboardIsUp ? "up" : "gone"), \(stands), in view \(seen)")
            readings += 1
            if !isAtTheEnd(place) { wrong.append("\(when): \(stands)") }
        }
        func atOnceAndLater(_ when: String) throws {
            let up = Date()
            try look("\(when), at once")
            pause(max(0, 3 - Date().timeIntervalSince(up)))
            try look("\(when), after 3 s")
        }
        for n in 1...3 {
            if n > 1 {
                try leave(name, part)
                pause(1)
                try open(name, onBots: false, part)
                pause(2)
                guard !keyboardIsUp, isAtTheEnd(over(last)) else { throw nothing("\(part): opened again, tap \(n) doesn't begin at the end without a keyboard") }
            }
            try tapForTheKeyboard(part)
            try atOnceAndLater("tap \(n)")
        }
        /// The keyboard goes with `go` and comes back by itself, from the end each time: by a finger, if the thread was left elsewhere.
        func comesBack(_ from: String, _ go: () -> Bool) throws -> Bool {
            if !keyboardIsUp { try tapForTheKeyboard(part) }
            for _ in 0..<4 where (over(last) ?? -1) < 0 { drag(down: false) }
            pause(1)
            let begins = keyboardIsUp && isAtTheEnd(over(last))
            say("KEYS \(part), before the \(from) | keyboard \(keyboardIsUp ? "up" : "gone"), " + (over(last).map { "\(Int($0)) over the field" } ?? "not drawn"))
            guard begins, go() else { return false }
            let itself = field.waitForExistence(timeout: 10) && wait(5) { keyboardIsUp }
            say("KEYS \(part), from the \(from) | the keyboard comes back by itself: \(itself ? "yes" : "no")")
            if itself { try atOnceAndLater(from) }
            return itself
        }
        let background = try comesBack("background") {
            XCUIDevice.shared.press(.home)
            pause(2)
            app.activate()
            return true
        }
        let sheet = try comesBack("sheet") {
            app.buttons["group.header"].firstMatch.tap()
            let done = app.buttons["Done"].firstMatch
            guard done.waitForExistence(timeout: 5) else { return false }
            pause(2)
            done.tap()
            return wait(5) { !done.exists }
        }
        XCTAssertTrue(wrong.isEmpty, "at the end the keyboard covers the last message, \(wrong.count) of \(readings) readings: \(wrong.joined(separator: "; "))")
        guard background, sheet else { throw nothing("\(part): the keyboard came back by itself from the background: \(background), from the sheet: \(sheet)") }
        say("DONE \(part)")
    }
    /// Somebody who reads further up: as the keyboard comes, the messages stay, or all go up with the field, as iOS does it. Nothing else. Once it
    /// has gone, the old place is there again.
    func testTheKeyboardLeavesSomebodyWhoReadsUp() throws {
        let part = "keys-up"
        let name = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        _ = try scrollUp(part, times: 3)
        pause(2)
        /// The upper edge of each message that's drawn, in view or not.
        func edges() -> [Int: CGFloat] {
            var found: [Int: CGFloat] = [:]
            for (words, r) in texts() where words.hasPrefix("Message ") {
                if let n = Int(words.dropFirst("Message ".count)) { found[n] = r.minY }
            }
            return found
        }
        let seen = Set(inView()), before = edges().filter { seen.contains($0.key) }, low = field.frame.minY
        guard before.count >= 3 else { throw nothing("\(part): too few messages in view: \(seen.sorted())") }
        var wrong: [String] = []
        func look(_ when: String) throws {
            let now = edges(), rise = low - field.frame.minY, moves = before.compactMap { n, y in now[n].map { $0 - y } }
            guard textsRead > 0 else { throw nothing("\(part), \(when): the screen couldn't be read") }
            still("\(part)-\(when.replacingOccurrences(of: " ", with: "-"))")
            let stay = moves.allSatisfy { abs($0) <= 8 }, goAlong = moves.allSatisfy { abs($0 + rise) <= 8 }
            let how = moves.isEmpty ? "none drawn" : String(format: "moved %.1f to %.1f", moves.min()!, moves.max()!)
            say("KEYS \(part), \(when) | keyboard \(keyboardIsUp ? "up" : "gone"), the field rose \(Int(rise)), \(moves.count) of \(before.count) messages still drawn, \(how), in view \(inView())")
            if moves.count < 3 || !(stay || goAlong) { wrong.append("\(when): \(how), the field rose \(Int(rise))") }
        }
        say("KEYS \(part), no keyboard | in view \(seen.sorted())")
        try tapForTheKeyboard(part)
        let up = Date()
        try look("at once")
        pause(max(0, 3 - Date().timeIntervalSince(up)))
        try look("after 3 s")
        // In a group the keyboard goes with the page, by Back. Back in: the place from before it came.
        try leave(name, part)
        pause(1)
        try open(name, onBots: false, part)
        pause(3)
        let middle = seen.sorted()[seen.count / 2], again = inView()
        still("\(part)-again")
        guard textsRead > 0 else { throw nothing("\(part), opened again: the screen couldn't be read") }
        say("KEYS \(part), opened again | keyboard \(keyboardIsUp ? "up" : "gone"), message \(middle) was in the middle, in view \(again)")
        if !again.contains(middle) { wrong.append("opened again without message \(middle): \(again)") }
        XCTAssertTrue(wrong.isEmpty, "further up the keyboard moves the thread: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    /// A message from the second device and its answer, for somebody at the end: both in view, and the thread at rest.
    private func answered(_ words: String, by other: OtherDevice, _ part: String) throws {
        guard other.call("groups.send", ["room_id": roomID, "payload": ["text": words, "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock took no message") }
        guard wait(15, until: { (over("\(words).*On it") ?? -1) >= 0 }) else { throw nothing("\(part): the answer to \(words) isn't in view") }
        pause(1.5)
    }
    /// Somebody at the end stays there however the keyboard comes: twenty times in a row, by a tap, from another app, and as the members' sheet closes,
    /// in turn, each with an answer just before it. Every coming is judged on its own.
    func testTwentyComingsOfTheKeyboardLeaveTheEndInView() throws {
        let part = "twenty", other = try secondDevice()
        defer { other.close() }
        let name = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        var wrong: [String] = [], judged = 0, rest: CGFloat?, anew = false
        for n in 1...20 {
            let how = ["tap", "tap", "background", "tap", "sheet"][n % 5], words = "Coming \(n) over", answer = "\(words).*On it"
            if anew || (how == "tap" && n > 1) {
                try leave(name, part)
                pause(1)
                try open(name, onBots: false, part)
                pause(2)
            }
            if how != "tap", !keyboardIsUp { try tapForTheKeyboard(part) }
            try answered(words, by: other, part)
            guard keyboardIsUp == (how != "tap"), let before = over(answer) else { throw nothing("\(part) \(n), \(how): it doesn't begin as it should") }
            if rest == nil { rest = before }
            switch how {
            case "tap": try tapForTheKeyboard(part)
            case "background":
                XCUIDevice.shared.press(.home)
                pause(2)
                app.activate()
            default:
                app.buttons["group.header"].firstMatch.tap()
                let done = app.buttons["Done"].firstMatch
                guard done.waitForExistence(timeout: 5) else { throw nothing("\(part) \(n): the sheet didn't open") }
                pause(1.5)
                done.tap()
                guard wait(5, until: { !done.exists }) else { throw nothing("\(part) \(n): the sheet didn't close") }
            }
            guard field.waitForExistence(timeout: 10), wait(8, until: { keyboardIsUp }) else { throw nothing("\(part) \(n), \(how): no keyboard came") }
            pause(1.5)
            let place = over(answer)
            guard textsRead > 0 else { throw nothing("\(part) \(n), \(how): the screen couldn't be read") }
            let stands = place.map { "\(Int($0)) over the field" } ?? "not drawn"
            say("TWENTY \(part) \(n), \(how) | \(Int(before)) before, \(stands)")
            judged += 1
            anew = !(place.map { $0 >= 0 && $0 <= (rest ?? 0) + 24 } ?? false)
            if anew {
                still("\(part)-\(n)")
                wrong.append("\(n), \(how): \(stands)")
            }
        }
        let kinds = ["tap", "background", "sheet"].map { how in "\(how) \(wrong.filter { $0.contains(", \(how):") }.count)" }.joined(separator: ", ")
        say("TWENTY \(part), wrong | \(kinds), of \(judged) in all")
        XCTAssertTrue(wrong.isEmpty, "the keyboard leaves the end elsewhere, \(wrong.count) of \(judged) comings: \(wrong.joined(separator: "; "))")
        say("DONE \(part)")
    }
    /// A group of 150 messages, somebody among its older ones, which aren't all drawn: the place holds on the way back in, and as something new comes.
    func testAPlaceAmongOldMessagesHoldsInALongGroup() throws {
        let part = "long-group", other = try secondDevice()
        defer { other.close() }
        let name = try openANewGroup(part, for: [.phone], events: 150)
        defer { app.terminate() }
        for _ in 0..<24 where (inView().max() ?? 150) > 60 { drag(down: true) }
        pause(1)
        let before = inView()
        guard before.count >= 3, before.max()! <= 60 else { throw nothing("\(part): the thread isn't at its older messages: \(before)") }
        try leave(name, part)
        try open(name, onBots: false, part)
        pause(3)
        try judge(part, before, "opened-again")
        let again = inView()
        guard other.call("groups.send", ["room_id": roomID, "payload": ["text": "@all Who takes the stove?", "thread_id": "main"]])?["event_id"] != nil else { throw nothing("\(part): the mock didn't take the message") }
        pause(16)
        try judge(part, again, "after-a-message")
        for _ in 0..<40 where !answerIsInView { drag(down: false) }
        guard answerIsInView else { throw nothing("\(part): no answer came further up") }
        say("DONE \(part)")
    }
    /// Somebody at the end writes four lines: the last message stays over the field as it grows, and once they are sent no gap stays below the answer.
    func testAFieldOfFourLinesLeavesTheLastMessageInView() throws {
        let part = "four-lines", last = "^Message 60$"
        _ = try openANewGroup(part, for: [.phone])
        defer { app.terminate() }
        pause(2)
        guard let rest = over(last), rest >= 0 else { throw nothing("\(part): the last message isn't over the field without a keyboard") }
        try tapForTheKeyboard(part)
        app.typeText("Four lines" + String(repeating: " more words", count: 13))
        guard let box = [app.textViews, app.textFields].map({ $0.matching(NSPredicate(format: "value BEGINSWITH 'Four lines'")).firstMatch }).first(where: \.exists)
        else { throw nothing("\(part): the field doesn't have the words") }
        var stood = box.frame, since = Date()
        guard wait(10, until: {
            if box.frame != stood { (stood, since) = (box.frame, Date()) }
            return keyboardIsUp && Date().timeIntervalSince(since) > 1.5
        }), box.frame.height > 60 else { throw nothing("\(part): the field doesn't stand still with four lines over the keyboard, \(Int(box.frame.height)) points high") }
        let edge = box.frame.minY, now = texts().filter { $0.words == "Message 60" }.map { edge - $0.frame.maxY }.min()
        still("\(part)-grown")
        say("LINES \(part), grown | field \(Int(box.frame.height)) points high, " + (now.map { "\(Int($0)) over the field" } ?? "not drawn") + ", \(Int(rest)) without a keyboard, in view \(texts().filter { $0.words.hasPrefix("Message ") && $0.frame.minY >= 60 && $0.frame.maxY <= edge }.map(\.words))")
        guard textsRead > 0 else { throw nothing("\(part): the screen couldn't be read") }
        XCTAssertTrue(now.map { $0 >= 0 && $0 <= rest + 24 } ?? false, "a field of four lines covers the last message: \(now.map { Int($0) } ?? -9999)")
        let place = box.frame, beside = app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minX >= place.maxX - 1 && abs($0.frame.midY - place.midY) < 40 }
        guard beside.count == 1, beside[0].isEnabled else { throw nothing("\(part): \(beside.count) buttons to send with") }
        beside[0].tap()
        DuoTestHelpers.declineNotificationsIfAsked("groupplace \(part)")
        guard wait(15, until: { field.exists && over("On it\\.") != nil }) else { throw nothing("\(part): no answer") }
        let short = try restAtTheEnd("On it\\.", part, judged: false).short
        XCTAssertTrue(short.map { abs($0) <= 24 } ?? false, "after four lines are sent the answer doesn't rest at the thread's end: \(short.map { Int($0) } ?? -9999)")
        say("DONE \(part)")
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
