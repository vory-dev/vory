import XCTest

/// A group chat's title in a single chat's pill (#629): where it stands closed, beside the list and upright, how wide it is, what it says, one
/// Back, how it goes and comes back, and the place in a long group over a turn.
///
/// Place, tap and audit run in the demo, which has one group of two bots. The others need the mock (HERMES_E2E_URL / TOKEN / BUNDLE); each leaves
/// its groups there, and nothing is sent. Each test names the poses it's for, any other is NOT TESTED. The runner presses for
/// `SPLIT81 CUE <n> rotate`. HERMES_E2E_LOOK: light (default) or dark.
@MainActor
final class GroupTitleUITests: XCTestCase {
    private enum Pose: String { case closed, upright = "open-upright", side = "open-side", phone, other }
    private static let demoGroup = "Weekend projects"
    private static let textSize = "-UIPreferredContentSizeCategoryName"
    private var app: XCUIApplication!
    private var cues = 0
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] ?? "light" }

    override func setUp() { continueAfterFailure = false }

    // MARK: Reading

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func say(_ words: String) { print("GROUPTITLE \(look) \(words)"); fflush(nil) }
    private func nothing(_ why: String) -> XCTSkip { say("NOT TESTED: \(why)"); return XCTSkip("NOT TESTED: \(why)") }
    private func f(_ r: CGRect) -> String { String(format: "%.1f..%.1f x %.1f..%.1f", r.minX, r.maxX, r.minY, r.maxY) }
    private func still(_ name: String) { DuoTestHelpers.capturePicture(self, name: "grouptitle-\(look)-\(name)", app: app, includeAllScreens: true) }
    private func wait(_ seconds: Double, until isSo: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() { if Date() > end { return false }; pause(0.3) }
        return true
    }
    private var pose: Pose {
        let s = app.windows.firstMatch.frame.size, short = min(s.width, s.height), long = max(s.width, s.height)
        if UIDevice.current.userInterfaceIdiom != .phone { return .other }
        // The closed Duo is 466 pt wide, no iPhone is wider than 440. The smallest is as low as the Duo.
        if short < 550 { return short > 450 && long < 750 ? .closed : .phone }
        if s.width >= 600, s.width < 700, s.height > 900 { return .upright }
        return s.width > 900 && s.height >= 600 && s.height < 700 ? .side : .other
    }
    private var title: XCUIElement { any("group.header") }
    private var field: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Message the group' OR value == 'Message the group'")).firstMatch
    }
    /// Every Back that a finger reaches, Apple's and the app's own.
    private var backs: [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "identifier IN {'BackButton', 'chat.back', 'page.back', 'group.back'}")).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
    }

    // MARK: Doing

    /// The app on `tab`, in the demo or at the mock. At the default text size unless `extra` has another.
    private func launch(_ part: String, on tab: String, mock: Bool = false, extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment, bundle = e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = (mock ? ["-vory-demo-gateway", try address(), e["HERMES_E2E_TOKEN"] ?? "", "Workshop"] : ["-vory-demo"])
            + ["-companionPromptShown", "YES", "-launchTab", tab, "-restore.openChat", "none", "-colorSchemePreference", look] + extra
        if !extra.contains(Self.textSize) { app.launchArguments += [Self.textSize, "UICTContentSizeCategoryL"] }
        app.launch()
        guard app.windows.firstMatch.waitForExistence(timeout: 20) else { throw nothing("\(part): no window") }
    }

    /// The group `name`, from the Bots tab. The Chats list has groups only with its "Group chats" filter on, and that's off at first.
    private func openGroup(_ part: String, _ name: String = demoGroup, for poses: [Pose], mock: Bool = false, extra: [String] = []) throws {
        try launch(part, on: "bots", mock: mock, extra: extra)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", name + ",")).firstMatch
        guard row.waitForExistence(timeout: 40) else { throw nothing("\(part): no row of the group on Bots") }
        pause(2)
        let w = app.windows.firstMatch.frame.size
        say("OPEN \(part) \(pose.rawValue) window \(Int(w.width))x\(Int(w.height))")
        guard poses.contains(pose) else { throw nothing("\(part): not for \(pose.rawValue)") }
        for _ in 0..<4 where !row.isHittable { DuoTestHelpers.swipeWindow(app, up: true, tag: "grouptitle") }
        guard row.isHittable else { throw nothing("\(part): the group's row isn't in reach") }
        row.tap()
        guard field.waitForExistence(timeout: 20) else { throw nothing("\(part): the group didn't open") }
        XCTAssertTrue(title.waitForExistence(timeout: 5), "\(part): the group has no title")
        pause(2)
    }

    private func turn(until want: Pose, _ part: String) throws {
        for _ in 0..<3 where pose != want {
            cues += 1
            print("SPLIT81 CUE \(cues) rotate"); fflush(nil)
            _ = wait(40) { pose == want }
        }
        guard pose == want else { throw nothing("\(part): the Duo didn't turn to \(want.rawValue)") }
        pause(3)
    }

    /// Drags the thread by a part of the window's height, or `by` points: down, toward older messages, or up.
    private func drag(down: Bool, by points: CGFloat? = nil) {
        let window = app.windows.firstMatch, h = window.frame.height, x = field.frame.midX, way = points ?? h * 0.35
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        at(h * (down ? 0.35 : 0.7)).press(forDuration: 0.05, thenDragTo: at(h * (down ? 0.35 : 0.7) + (down ? way : -way)), withVelocity: .default, thenHoldForDuration: 0.3)
        pause(1)
    }

    /// The mock's messages in view, "Message 12" as 12, from top to bottom: under the title and over the field.
    private func inView() -> [Int] { placed().map(\.n) }
    private func placed() -> [(n: Int, y: CGFloat)] {
        let place = field.frame
        let all = app.staticTexts.matching(NSPredicate(format: "label MATCHES 'Message [0-9]+'")).allElementsBoundByIndex
            + app.textViews.matching(NSPredicate(format: "value MATCHES 'Message [0-9]+'")).allElementsBoundByIndex
        return all.filter { $0.exists }.compactMap { e -> (n: Int, y: CGFloat)? in
            let words = e.label.isEmpty ? e.value as? String ?? "" : e.label, r = e.frame
            guard let n = Int(words.dropFirst("Message ".count)), r.minY >= 60, r.maxY <= place.minY, r.midX > place.minX - 60 else { return nil }
            return (n, r.minY)
        }.sorted { $0.y < $1.y }
    }

    // MARK: Where it stands

    /// Closed: 20 points from the edge and 48 tall, as a chat's. One Back, Apple's, and it leads to the list.
    func testClosedItStandsAtTheEdgeWithOneBack() throws {
        try openGroup("closed", for: [.closed], extra: ["-vory-geometry-probe"])
        defer { app.terminate() }
        let frame = title.frame, probe = any("geometry.window"), geometry = probe.exists ? probe.label : ""
        say("PLACE closed | title \(f(frame)) backs \(backs.map { "\($0.identifier) \(f($0.frame))" }) geometry '\(geometry)'")
        still("closed")
        guard let edge = geometry.firstMatch(of: /safe t\d+ l(\d+)/).flatMap({ Double($0.1) }) else { throw nothing("closed: no leading safe edge in the readout") }
        XCTAssertEqual(frame.minX - CGFloat(edge), 20, accuracy: 1, "the title isn't 20 points from the edge")
        XCTAssertEqual(frame.height, 48, accuracy: 1, "the title isn't 48 points tall")
        try oneBack("closed")
        say("PLACE DONE closed")
    }

    private func oneBack(_ part: String) throws {
        let all = backs
        XCTAssertEqual(all.map(\.identifier), ["BackButton"], "\(part): not Apple's Back alone")
        XCTAssertFalse(all[0].frame.intersects(title.frame), "\(part): the title stands on Back")
        all[0].tap()
        XCTAssertTrue(wait(10) { !title.exists && app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.'")).firstMatch.isHittable }, "\(part): one Back doesn't lead to the list")
    }

    /// Beside the list of bots: level with its header and no Back. With the list hidden: right after the button that brings it back, at the same height.
    func testBesideTheListItIsLevelWithItsHeader() throws {
        try openGroup("level", for: [.side])
        defer { app.terminate() }
        let hide = app.buttons["Hide Sidebar"].firstMatch, show = app.buttons["Show Sidebar"].firstMatch
        guard hide.waitForExistence(timeout: 10), hide.isHittable else { throw nothing("level: no list beside the group") }
        let beside = title.frame, header = hide.frame
        say("LEVEL beside | title \(f(beside)) header \(f(header)) backs \(backs.map(\.identifier))")
        still("side-beside")
        XCTAssertLessThanOrEqual(header.maxX, beside.minX, "NOT TESTED: level: the header's button isn't the list's, before the title")
        XCTAssertEqual(beside.midY, header.midY, accuracy: 1, "the title isn't level with the list's header")
        XCTAssertEqual(backs.map(\.identifier), [], "a Back beside the list")
        hide.tap()
        guard show.waitForExistence(timeout: 10) else { throw nothing("level: the list didn't go") }
        pause(1.5)
        // The button's glass ends 4 points past its frame.
        let alone = title.frame, gap = alone.minX - (show.frame.maxX + 4)
        say("LEVEL hidden | title \(f(alone)) button \(f(show.frame)) gap \(gap)")
        still("side-hidden")
        XCTAssertLessThan(alone.minX, beside.minX - 100, "NOT TESTED: level: the title didn't move over as the list went")
        XCTAssertTrue((10...16).contains(gap), "the title begins \(gap) points after the list button's glass")
        XCTAssertEqual(alone.midY, beside.midY, accuracy: 1, "the title jumps up or down as the list goes")
        XCTAssertTrue(show.isHittable, "the button that brings the list back can't be tapped")
        say("LEVEL DONE")
    }

    /// From the Chats list, which has the group once its "Group chats" filter is on (the demo keeps nothing of it): no Back beside the list there either.
    func testFromTheChatsListItHasNoBack() throws {
        try launch("chats", on: "chats")
        defer { app.terminate() }
        guard let view = app.chatsFilterButton(timeout: 20), pose == .side else { throw nothing("chats: no filters, or not for \(pose.rawValue)") }
        view.tap()
        let filters = app.buttons.matching(NSPredicate(format: "identifier != 'chats.view' AND (identifier == 'chats.filters' OR label BEGINSWITH 'Filter')")).firstMatch
        let groups = app.descendants(matching: .any)["Group chats"].firstMatch, row = app.chatListRows(NSPredicate(format: "label CONTAINS %@", Self.demoGroup)).firstMatch
        for next in [filters, groups, row] {
            guard next.waitForExistence(timeout: 10) else { throw nothing("chats: no \(next)") }
            pause(1)
            next.tap()
        }
        guard field.waitForExistence(timeout: 20), title.waitForExistence(timeout: 5) else { throw nothing("chats: the group didn't open") }
        pause(2)
        say("CHATS | title \(f(title.frame)) backs \(backs.map(\.identifier))")
        still("side-chats")
        XCTAssertEqual(backs.map(\.identifier), [], "a Back beside the Chats list")
    }

    /// Upright it stands in Apple's bar, as tall as closed, and right after the button that brings the list of bots over it. It has no Back.
    func testUprightItFollowsTheListButton() throws {
        try openGroup("upright", for: [.upright])
        defer { app.terminate() }
        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 8) && show.isHittable, "no button for the list")
        // The button's glass ends 4 points past its frame.
        let frame = title.frame, gap = frame.minX - (show.frame.maxX + 4)
        say("UPRIGHT | button \(f(show.frame)) title \(f(frame)) gap \(gap) backs \(backs.map(\.identifier))")
        still("upright")
        XCTAssertEqual(backs.map(\.identifier), [], "the only page beside the list has a Back")
        XCTAssertTrue((10...16).contains(gap), "the title begins \(gap) points after the list button's glass")
        XCTAssertGreaterThanOrEqual(frame.height, 47, "the bar cuts the title's height")
        show.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.'")).firstMatch
        XCTAssertTrue(wait(8) { row.exists && row.isHittable }, "Show Sidebar doesn't bring the list")
        say("UPRIGHT DONE")
    }

    /// On an iPhone it stands in Apple's bar beside Apple's Back, as tall as a chat's there. Then a group of six at the mock, for its picture.
    func testOnAnIPhoneItStandsInTheBar() throws {
        try openGroup("phone", for: [.phone])
        defer { app.terminate() }
        let frame = title.frame
        say("PHONE | title \(f(frame)) backs \(backs.map { "\($0.identifier) \(f($0.frame))" })")
        still("phone")
        XCTAssertEqual(frame.height, 44, accuracy: 1, "the title isn't 44 points tall")
        XCTAssertGreaterThanOrEqual(frame.minX, backs.first?.frame.maxX ?? .infinity, "the title doesn't follow Back")
        try oneBack("phone")
        app.terminate()

        // Six bots, whose names are cut in the bar and all spoken.
        let bots = ["default", "work", "research", "ops", "data", "design"], name = "Plan \(bots.count) \(UUID().uuidString.prefix(4))"
        try makeGroup(name, bots: bots, events: 2)
        try openGroup("phone-names", name, for: [.phone], mock: true)
        let six = title.frame, window = app.windows.firstMatch.frame
        say("PHONE names-\(bots.count) | title \(f(six)) label '\(title.label)'")
        still("phone-names-\(bots.count)")
        XCTAssertEqual(title.label, "\(name): \(bots.map(\.capitalized).formatted(.list(type: .and)))", "not every name is spoken")
        XCTAssertTrue(six.maxX <= window.maxX - 16, "the title runs out of the window")
        say("PHONE DONE")
    }

    /// At larger text a long name and those of six bots are cut in an iPhone's bar and all spoken: at two lines' largest text, at the largest the
    /// bar has, and at the largest of all, where the title is as wide as at the bar's largest. Back stays.
    func testOnAnIPhoneALongNameLeavesBackClearAtLargerText() throws {
        let bots = ["default", "work", "research", "ops", "data", "design"], name = "A long weekend at the lake \(UUID().uuidString.prefix(4))"
        try makeGroup(name, bots: bots, events: 2)
        var widths: [CGFloat] = []
        for (part, size) in [("large-xxl", "XXL"), ("large-xxxl", "XXXL"), ("large-accessibility", "AccessibilityXXXL")] {
            try openGroup(part, name, for: [.phone], mock: true, extra: [Self.textSize, "UICTContentSizeCategory" + size])
            let frame = title.frame, window = app.windows.firstMatch.frame, all = backs
            say("LARGE \(part) | title \(f(frame)) backs \(all.map { "\($0.identifier) \(f($0.frame))" }) label '\(title.label)'")
            still(part)
            XCTAssertEqual(all.map(\.identifier), ["BackButton"], "\(part): not Apple's Back alone")
            XCTAssertGreaterThanOrEqual(frame.minX, all[0].frame.maxX, "\(part): the title stands on Back")
            XCTAssertTrue(frame.maxX <= window.maxX - 16, "\(part): the title runs out of the window")
            XCTAssertEqual(title.label, "\(name): \(bots.map(\.capitalized).formatted(.list(type: .and)))", "\(part): not every name is spoken")
            widths.append(frame.width)
            app.terminate()
        }
        XCTAssertGreaterThanOrEqual(widths[2], widths[1] - 0.5, "the title is narrower than at the bar's largest text")
        say("LARGE DONE | \(widths)")
    }

    // MARK: Its words

    /// The names set the width, by the same sum in every pose of the Duo, so it's as wide upright as closed. All names are spoken, those of six too.
    func testItsNamesSetTheWidthAndAreAllSpoken() throws {
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        for bots in [["default", "work", "research"], ["default", "work", "research", "ops", "data", "design"]] {
            let part = "names-\(bots.count)", name = "Plan \(bots.count) \(UUID().uuidString.prefix(4))"
            try makeGroup(name, bots: bots, events: 2)
            try openGroup(part, name, for: [.closed, .side, .upright], mock: true)
            let members = bots.map(\.capitalized).formatted(.list(type: .and)), frame = title.frame, window = app.windows.firstMatch.frame
            // The face with its margins, the second line, the trailing margin, in whole points with half a point to spare.
            let wanted = (50 + max(120, (members as NSString).size(withAttributes: [.font: caption]).width) + 14 + 0.5).rounded(.up)
            say("NAMES \(part) \(pose.rawValue) | title \(f(frame)) width \(frame.width) wanted \(wanted) label '\(title.label)'")
            still("\(pose.rawValue)-\(part)")
            XCTAssertEqual(title.label, "\(name): \(members)", "not every name is spoken")
            XCTAssertTrue(frame.maxX <= window.maxX - 16, "the title runs out of the window")
            // Six names are cut where the bar has no room for them, so only the three have a width that's known.
            if bots.count == 3 { XCTAssertEqual(frame.width, wanted, accuracy: 1.1, "the title isn't as wide as its names") }
            app.terminate()
        }
        say("NAMES DONE")
    }

    /// A group with a name of its own has its bots under it. One named after its bots has one line: two sizes up two lines are taller, one isn't.
    func testAGroupNamedAfterItsBotsHasOneLine() throws {
        let own = "Lines \(UUID().uuidString.prefix(4))", after = "Default, Work"
        var tall: [CGFloat] = []
        for name in [own, after] {
            try makeGroup(name, bots: ["default", "work"], events: 1)
            try openGroup("lines", name, for: [.closed, .side, .upright], mock: true, extra: [Self.textSize, "UICTContentSizeCategoryXXL"])
            tall.append(title.frame.height)
            say("LINES \(pose.rawValue) | '\(title.label)' title \(f(title.frame))")
            still("\(pose.rawValue)-lines-\(tall.count)")
            app.terminate()
        }
        guard tall[0] > 51 else { throw nothing("lines: two lines are no taller than one at this text size (\(tall[0]))") }
        XCTAssertEqual(tall[1], 48, accuracy: 1, "a group named after its bots has a second line")
        say("LINES DONE | \(tall)")
    }

    // MARK: What it does

    /// A tap opens the members, and the audit finds nothing on the title but one thing by design: its second line doesn't grow to the largest text,
    /// it goes there. All else it finds is printed as OTHER.
    func testATapOpensTheMembersAndTheAuditPasses() throws {
        try openGroup("tap", for: [.closed, .side, .upright, .phone])
        defer { app.terminate() }
        XCTAssertEqual(title.label, "\(Self.demoGroup): Gizmo and Quill")
        let place = title.frame
        title.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] '2 bots'")).firstMatch.waitForExistence(timeout: 10), "a tap doesn't open the members")
        still("\(pose.rawValue)-members")
        app.buttons["Done"].firstMatch.tap()
        guard wait(8, until: { title.exists && title.isHittable }) else { return XCTFail("the title isn't there after the members") }
        pause(1)
        var total = 0, found: [String] = []
        try app.performAccessibilityAudit { issue in
            total += 1
            let frame = issue.element?.frame ?? .zero, id = issue.element?.identifier ?? ""
            let isOurs = id == "group.header" || !frame.isEmpty && place.insetBy(dx: -4, dy: -4).contains(frame)
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(issue.element?.label ?? "")' \(self.f(frame))"
            let byDesign = isOurs && issue.auditType == .dynamicType && id.isEmpty && issue.element?.label == "Gizmo and Quill"
            self.say("AUDIT \(byDesign ? "BY DESIGN" : isOurs ? "FOUND" : "OTHER") \(line)")
            if isOurs, !byDesign { found.append(line) }
            return true
        }
        guard total > 0 else { throw nothing("tap: the audit found nothing at all, so nothing shows that it looked") }
        XCTAssertEqual(found, [], "the audit found something on the title")
        say("TAP DONE | \(total) findings, none on the title")
    }

    /// A finger's scroll toward older messages takes the title away, and Back stays. Toward the newer ones it comes back, at its old place, both by
    /// its words in the picture. Gone, a tap there opens nothing. Back, it opens the members, over a message and at the thread's end.
    func testItGoesAndComesBackWithTheThread() throws {
        let name = "Scroll \(UUID().uuidString.prefix(4))"
        try makeGroup(name, bots: ["default", "work"], events: 60)
        try openGroup("scroll", name, for: [.closed, .side, .upright, .phone], mock: true)
        defer { app.terminate() }
        guard wait(15, until: { inView().contains(60) }) else { throw nothing("scroll: the group's end isn't in view: \(inView())") }
        let place = title.frame, had = backs.map(\.identifier), before = inView()
        guard let mark = DuoTestHelpers.TitleMark(app, at: place) else { throw nothing("scroll: the title's words can't be told in the picture") }
        func tree() -> String { title.exists ? "\(f(title.frame)) hittable \(title.isHittable)" : "none" }
        // On an iPhone and on the open Duo upright a bot's words end left of the title's middle, so the message is looked for and tapped 40 points
        // further left there.
        let overWords = place.midX - (pose == .upright || pose == .phone ? 40 : 0)
        func tap(_ y: CGFloat, x: CGFloat) { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap() }
        let members = app.staticTexts.matching(NSPredicate(format: "label ==[c] '2 bots'")).firstMatch
        guard !members.exists else { throw nothing("scroll: '2 bots' is there before the members are open") }
        say("SCROLL before | title \(tree())")
        drag(down: true); drag(down: true)
        let up = inView()
        guard let top = before.first, let now = up.first, now < top - 1 else { throw nothing("scroll: the thread didn't move: \(before) then \(up)") }
        let gone = mark.part(app)
        // Out of sight it should be out of the accessibility tree too.
        say("SCROLL gone | in the tree \(title.exists), \(tree()), words \(gone.map { String(format: "%.2f", $0) } ?? "unread")")
        still("\(pose.rawValue)-gone")
        guard let stays = DuoTestHelpers.TitleMark.stands(gone) else { throw nothing("scroll: the picture doesn't tell whether the title is gone") }
        XCTAssertFalse(stays, "the title stays while older messages are read")
        XCTAssertEqual(backs.map(\.identifier), had, "Back went with the title")
        tap(place.midY, x: place.midX)
        XCTAssertFalse(members.waitForExistence(timeout: 2), "a tap where the title stood opens the members")
        // Printed only: whether that tap moved the thread.
        say("SCROLL tapped | \(up) then \(inView())")
        // In Apple's bar that tap brings the title back. Away once more by the finger, or the next steps would show nothing.
        if pose == .phone || pose == .upright {
            drag(down: false, by: 40); drag(down: true, by: 60)
            guard DuoTestHelpers.TitleMark.stands(mark.part(app)) == false else { throw nothing("scroll: the title isn't out of sight again after the tap") }
        }
        func tapOpens(_ part: String, _ y: CGFloat, x: CGFloat) throws {
            tap(y, x: x)
            let opened = members.waitForExistence(timeout: 10)
            say("SCROLL TAP \(part) | at \(String(format: "%.1f, %.1f", x, y)) members \(opened ? "yes" : "no")")
            still("\(pose.rawValue)-tap-\(part)")
            XCTAssertTrue(opened, "a tap on the title, on its \(part), doesn't open the members")
            guard opened else { return }
            app.buttons["Done"].firstMatch.tap()
            guard members.waitForNonExistence(timeout: 8) else { throw nothing("scroll: the members don't close") }
            pause(1)
        }
        // A little toward the newer messages, so far that one of them lies under the title: the title takes the tap, not the message.
        func under() -> [(words: String, y: CGFloat)] {
            app.staticTexts.matching(NSPredicate(format: "label MATCHES 'Message [0-9]+'")).allElementsBoundByIndex
                .filter { $0.exists && $0.frame.minX < overWords && $0.frame.maxX > overWords }.map { (words: $0.label, y: $0.frame.midY) }
        }
        func onIt() -> (words: String, y: CGFloat)? { under().first { abs($0.y - place.midY) <= 10 } }
        for _ in 0..<3 where onIt() == nil {
            guard let next = under().filter({ $0.y - place.midY >= 40 }).min(by: { $0.y < $1.y }) else { break }
            // The thread starts to move 10 points into a drag.
            drag(down: false, by: next.y - place.midY + 10)
        }
        let shown = mark.part(app)
        say("SCROLL under | \(onIt().map { "\($0.words) at \(String(format: "%.1f", $0.y))" } ?? "no message") words \(shown.map { String(format: "%.2f", $0) } ?? "unread")")
        var missed: XCTSkip?
        if let on = onIt(), DuoTestHelpers.TitleMark.stands(shown) == true { try tapOpens("message", on.y, x: overWords) }
        else { missed = nothing("scroll: no message lies under the title with the title there") }
        // From wherever that tap left the thread, its start too.
        var last = inView(), drags = 0
        while !last.contains(60), drags < 12 {
            drag(down: false)
            last = inView()
            drags += 1
        }
        guard last.contains(60) else { throw nothing("scroll: the thread didn't come back to its end in \(drags) drags: \(last)") }
        let end = mark.part(app)
        say("SCROLL end | after \(drags) drags, title \(tree()), words \(end.map { String(format: "%.2f", $0) } ?? "unread")")
        still("\(pose.rawValue)-end")
        guard let isBack = DuoTestHelpers.TitleMark.stands(end) else { throw nothing("scroll: the picture doesn't tell whether the title is back") }
        XCTAssertTrue(isBack, "the title doesn't come back at the end, at its old place")
        try tapOpens("middle", place.midY, x: place.midX)
        say("SCROLL DONE | \(before) then \(up) then \(last)")
        // Printed only: how far down the system's own tap at the window's top edge reaches into the title.
        if pose == .closed {
            let sixty = app.staticTexts.matching(NSPredicate(format: "label == 'Message 60'")).firstMatch
            guard sixty.exists, TitleTopEdgeUITests.tapDown(app, x: place.midX, sheet: members, close: app.buttons["Done"].firstMatch, last: sixty, say: { say("GROUP \($0)") })
            else { throw nothing("edge: not every height was tapped from the end") }
            say("GROUP EDGE DONE")
        }
        if let missed { throw missed }
    }

    /// Scrolled up in a long group, on its side, upright and back: the message in the middle is still in view. **It runs on the code without the title
    /// first**, so an old loss isn't taken for a new one.
    func testATurnKeepsThePlaceInALongGroup() throws {
        let name = "Turn \(UUID().uuidString.prefix(4))"
        try makeGroup(name, bots: ["default", "work"], events: 60)
        try openGroup("turn", name, for: [.side], mock: true)
        defer { app.terminate() }
        guard wait(15, until: { inView().contains(60) }) else { throw nothing("turn: the group's end isn't in view: \(inView())") }
        for _ in 0..<5 { drag(down: true) }
        pause(1)
        let before = inView()
        guard before.count >= 3, before.max()! < 55 else { throw nothing("turn: the thread isn't scrolled up: \(before)") }
        let middle = before[before.count / 2]
        still("turn-1-side")
        var seen: [(String, [Int])] = []
        for (want, what) in [(Pose.upright, "upright"), (.side, "back")] {
            try turn(until: want, "turn")
            guard field.waitForExistence(timeout: 10) else { throw nothing("turn: the group isn't open \(what)") }
            pause(2)
            seen.append((what, inView()))
            still("turn-\(what)")
        }
        say("TURN | \(before), middle \(middle) | \(seen.map { "\($0.0) \($0.1)" })")
        for (what, now) in seen {
            guard !now.isEmpty else { throw nothing("turn: no message was read \(what)") }
            XCTAssertTrue(now.contains(middle), "\(what): message \(middle) isn't in view any more, \(now) are")
        }
        say("TURN DONE")
    }

    // MARK: Where a hidden title stood

    /// A group of 60 messages at the mock with its title scrolled out of sight, far from both ends. Whether the title is gone is read off
    /// the picture, by its words at their old place: the accessibility tree can still have it.
    private func openWithTheTitleAway(_ part: String, for poses: [Pose], extra: [String] = []) throws -> (place: CGRect, mark: DuoTestHelpers.TitleMark, before: [(n: Int, y: CGFloat)]) {
        let name = "Place \(UUID().uuidString.prefix(4))"
        try makeGroup(name, bots: ["default", "work"], events: 60)
        try openGroup(part, name, for: poses, mock: true, extra: extra)
        guard wait(15, until: { inView().contains(60) }) else { throw nothing("\(part): the group's end isn't in view: \(inView())") }
        let place = title.frame
        guard let mark = DuoTestHelpers.TitleMark(app, at: place) else { throw nothing("\(part): the title's words can't be told in the picture") }
        drag(down: true); drag(down: true)
        let now = placed(), seen = mark.part(app)
        say("PLACE \(part) before | title stood \(f(place)), \(share(seen)) of its words there | \(said(now))")
        still("\(part)-\(pose.rawValue)-before")
        guard DuoTestHelpers.TitleMark.stands(seen) == false else { throw nothing("\(part): the title isn't out of sight") }
        guard let first = now.first, let last = now.last, first.n >= 10, last.n < 60 else { throw nothing("\(part): the thread stands too near an end: \(now.map(\.n))") }
        return (place, mark, now)
    }

    private func share(_ part: Double?) -> String { part.map { String(format: "%.2f", $0) } ?? "unread" }
    private func said(_ rows: [(n: Int, y: CGFloat)]) -> String {
        rows.first.map { "first in view \($0.n) at \(String(format: "%.1f", $0.y)), last \(rows.last?.n ?? 0)" } ?? "no message in view"
    }
    private func press(_ place: CGRect) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
    }
    private var members: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label ==[c] '2 bots'")).firstMatch }

    /// One tap in the middle of the title's old place, with everything read again and printed before it's judged. What is wrong with the
    /// thread's place or the members, and whether the title stands there now.
    private func tapThePlace(_ part: String, _ place: CGRect, _ mark: DuoTestHelpers.TitleMark, _ before: [(n: Int, y: CGFloat)]) throws -> (faults: [String], stands: Bool) {
        guard !members.exists else { throw nothing("\(part): '2 bots' is there before the members are open") }
        press(place)
        let opened = members.waitForExistence(timeout: 2), now = placed(), seen = mark.part(app)
        say("PLACE \(part) after | \(share(seen)) of the title's words there | \(said(now)) | \(opened ? "the members opened" : "nothing opened")")
        still("\(part)-\(pose.rawValue)-after")
        guard let stands = DuoTestHelpers.TitleMark.stands(seen) else { throw nothing("\(part): the picture doesn't tell whether the title is there after the tap") }
        guard let was = before.first, let first = now.first else { throw nothing("\(part): no message in view after the tap") }
        var faults = opened ? ["the tap opened the members"] : []
        if first.n != was.n || abs(first.y - was.y) > 1 { faults.append("the thread moved, from message \(was.n) at the top to \(first.n)") }
        return (faults, stands)
    }

    /// In Apple's bar a tap where the hidden title stood brings the title back and leaves the thread where it is. Left to the system that tap
    /// sends the thread to its start. A second tap, on the title now, opens the members.
    func testInTheBarATapWhereTheHiddenTitleStoodBringsItBack() throws {
        defer { app?.terminate() }
        let (place, mark, before) = try openWithTheTitleAway("bar-tap", for: [.phone, .upright])
        let (faults, stands) = try tapThePlace("bar-tap", place, mark, before)
        XCTAssertEqual(faults + (stands ? [] : ["the title doesn't come back"]), [], "a tap where the hidden title stood")
        press(place)
        let opens = members.waitForExistence(timeout: 10)
        say("PLACE bar-tap again | \(opens ? "the members opened" : "nothing opened")")
        XCTAssertTrue(opens, "a tap on the title that came back doesn't open the members")
        say("PLACE BAR TAP DONE")
    }

    /// Beside the Duo's strip nothing of the app's stands where the hidden title stood, so what lies there can be pressed. A tap there
    /// leaves the title out of sight and the thread where it is.
    func testBesideTheStripATapWhereTheHiddenTitleStoodLeavesItAway() throws {
        defer { app?.terminate() }
        let (place, mark, before) = try openWithTheTitleAway("strip-tap", for: [.closed, .side])
        let (faults, stands) = try tapThePlace("strip-tap", place, mark, before)
        XCTAssertEqual(faults + (stands ? ["the title comes back"] : []), [], "a tap on the thread where the hidden title stood")
        say("PLACE STRIP TAP DONE")
    }

    /// Out of sight the title isn't among what VoiceOver would stop on. Back in sight it's there again, once and at its old place.
    func testAHiddenTitleIsNoStopForVoiceOver() throws {
        defer { app?.terminate() }
        let (place, mark, _) = try openWithTheTitleAway("stops", for: [.closed, .side, .upright, .phone], extra: ["-vory-ax-oracle"])
        let name = title.label
        func read() -> (title: [CGRect], all: Int) {
            let all = DuoTestHelpers.voiceOverStops(app)
            return (all.filter { $0.label == name }.map(\.frame), all.count)
        }
        // The walk can be a moment behind the picture.
        _ = wait(3) { read().title.isEmpty }
        let away = read()
        drag(down: false, by: 60)
        let seen = mark.part(app), back = read()
        say("PLACE stops | '\(name)' away: \(away.title.count) of \(away.all) stops \(away.title.map(f)) | back: \(share(seen)) of its words, \(back.title.count) of \(back.all) stops \(back.title.map(f))")
        guard away.all > 0, DuoTestHelpers.TitleMark.stands(seen) == true else { throw nothing("stops: nothing was read, or the title didn't come back into sight") }
        var faults = away.title.isEmpty ? [] : ["out of sight it is still a stop, at \(away.title.map(f))"]
        if back.title.count != 1 { faults.append("back in sight it's a stop \(back.title.count) times") }
        if let now = back.title.first, abs(now.minX - place.minX) > 1 || abs(now.minY - place.minY) > 1 { faults.append("back in sight it's at \(f(now)), it stood at \(f(place))") }
        XCTAssertEqual(faults, [], "the title among VoiceOver's stops")
        say("PLACE STOPS DONE")
    }

    /// In Apple's bar a drag that begins where the hidden title stood. How far the thread goes with it is printed, to be held against a build
    /// from before something of the app's stood there.
    func testInTheBarADragFromWhereTheHiddenTitleStood() throws {
        defer { app?.terminate() }
        let (place, _, before) = try openWithTheTitleAway("bar-drag", for: [.phone, .upright])
        let window = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        window.withOffset(CGVector(dx: place.midX, dy: place.midY)).press(forDuration: 0.05, thenDragTo: window.withOffset(CGVector(dx: place.midX, dy: place.midY + 60)),
                                                                          withVelocity: .slow, thenHoldForDuration: 0.5)
        pause(1)
        let now = placed()
        say("PLACE bar-drag after | \(said(now))")
        // By a message in the middle that's in view before and after.
        guard let was = before.dropFirst(before.count / 2).first, let same = now.first(where: { $0.n == was.n }) else { throw nothing("bar-drag: no message is in view before and after") }
        say("PLACE BAR DRAG moved \(Int((same.y - was.y).rounded())) of 60")
        say("PLACE BAR DRAG DONE")
    }

    /// The bar with its title out of sight passes the audit: nothing is found on the title, or at its old place but the thread's own messages.
    func testInTheBarAHiddenTitlePassesTheAudit() throws {
        defer { app?.terminate() }
        let (place, _, _) = try openWithTheTitleAway("bar-audit", for: [.phone, .upright])
        var total = 0, found: [String] = []
        try app.performAccessibilityAudit { issue in
            total += 1
            let frame = issue.element?.frame ?? .zero, id = issue.element?.identifier ?? "", label = issue.element?.label ?? ""
            let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' \(self.f(frame))"
            let its = id == "group.header" || (!frame.isEmpty && place.insetBy(dx: -4, dy: -4).contains(frame) && !label.hasPrefix("Message "))
            self.say("PLACE bar-audit \(its ? "TITLE" : "other") | \(line)")
            if its { found.append(line) }
            return true
        }
        guard total > 0 else { throw nothing("bar-audit: the audit found nothing at all, so nothing shows that it looked") }
        XCTAssertEqual(found, [], "the audit found something where the hidden title stood")
        say("PLACE BAR AUDIT DONE | \(total) findings, none where the title stood")
    }

    // MARK: The mock

    private func address() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], !url.isEmpty, e["HERMES_E2E_TOKEN"]?.isEmpty == false else { throw nothing("needs the mock (HERMES_E2E_URL / TOKEN)") }
        return url
    }
    private final class Answer: @unchecked Sendable { var isGood = false }
    private func makeGroup(_ name: String, bots: [String], events: Int) throws {
        guard let url = URL(string: try address() + "/api/_mock/rooms") else { throw nothing("no address for the mock") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "handles": bots, "events": events] as [String: Any])
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            answer.isGood = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["room"] != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard answer.isGood else { throw nothing("the mock made no group \(name)") }
    }
}
