import XCTest

/// The chat's title pill on a Duo with its bars in the side strip: at the thread's leading edge, the bot's face and the two
/// names in it, and the thread around it. The tests named for it are for the Duo open upright, or for an iPhone, where the pill
/// is in Apple's bar. The demo's packing chat, a fresh launch for each part. The numbers are checked here; how it looks is read
/// from the stills.
@MainActor
final class TitlePillUITests: XCTestCase {
    private static let title = "Packing list for the lake weekend"
    private static let spokenPrefix = "Chat info: "
    private var app: XCUIApplication!
    private var look: String { ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light" }
    private var pill: XCUIElement { any("chat.titlePill") }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    private func words(_ f: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", f.minX, f.minY, f.width, f.height) }
    private func say(_ s: String) { print("TITLEPILL \(s)") }

    private func still(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "titlepill-\(name)-\(look)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// An iPhone, held upright. The closed Duo is 466 pt wide, and an iPad's window can be as narrow as an iPhone's.
    private var onPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone && app.windows.firstMatch.frame.width < 450 }
    /// The pill at the default text size: as tall as the buttons beside it.
    private var restHeight: CGFloat { onPhone ? 44 : 48 }

    private static let textSize = "-UIPreferredContentSizeCategoryName"

    /// Opens the packing chat at its end, its last message in view, or another of the demo's by its name. From the Chats page,
    /// or from its bot's page (`fromItsBot`), where it is pushed and has a Back. At the default text size, whatever the
    /// simulator's is, unless `extra` has another.
    private func openChat(_ part: String, named name: String = "Packing list", last: String = "Have a great trip", extra: [String] = [],
                          fromItsBot: Bool = false) throws {
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", fromItsBot ? "bots" : "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", look] + extra
        if !extra.contains(Self.textSize) { app.launchArguments += [Self.textSize, "UICTContentSizeCategoryL"] }
        app.launch()
        if fromItsBot {
            let card = any("bots.row.default")
            guard card.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(part): no card of the chat's bot") }
            pause(1)
            card.tap()
            guard app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): the bot's page didn't open") }
        }
        // A bot's card can have the chat's name on it too.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')", name)).firstMatch
        guard row.waitForExistence(timeout: 30) else { throw XCTSkip("NOT TESTED: \(part): no demo chat row") }
        let window = app.windows.firstMatch.frame
        say("POSE \(part)-\(look) window \(Int(window.width))x\(Int(window.height))")
        row.tap()
        guard pill.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): no chat.titlePill") }
        guard message(last).waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): the chat's last message didn't load") }
        pause(2)
    }

    private func message(_ words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    private var lastMessage: XCUIElement { message("Have a great trip") }

    /// The message field with the keyboard up.
    private func raiseKeyboard(_ part: String) throws -> XCUIElement {
        let rest = any("composer.pill")
        if rest.waitForExistence(timeout: 10) { rest.tap() }
        let field = app.textViews.matching(identifier: "composer.text").firstMatch
        guard field.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): no message field") }
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        guard app.keyboards.firstMatch.waitForExistence(timeout: 10), app.keyboards.firstMatch.frame.height > 100 else {
            throw XCTSkip("NOT TESTED: \(part): the keyboard didn't come up")
        }
        pause(1.5)
        return field
    }

    private var promptUp: Bool { XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists }

    /// iOS asks about notifications when the first reply starts. Declined here before the test touches anything else: XCTest's
    /// own handler would allow it.
    private func declinePrompt(_ part: String) throws {
        let end = Date().addingTimeInterval(4)
        while !promptUp, Date() < end { pause(0.3) }
        if promptUp { DuoTestHelpers.handleAlerts(app: app, tag: "titlepill-\(part)"); pause(0.5) }
        guard !promptUp else { throw XCTSkip("NOT TESTED: \(part): an alert of iOS's is still up") }
    }

    private func window(at p: CGPoint) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    /// A place on the pill, in the window. The face is 36 pt wide, 6 pt in from the leading end, and the words start 8 pt after.
    private func place(_ spot: String, in frame: CGRect) -> CGPoint {
        switch spot {
        case "face": CGPoint(x: frame.minX + 24, y: frame.midY)
        case "name": CGPoint(x: frame.minX + 70, y: frame.midY - 8)
        default: CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    /// How far into the pill its face begins: the first column with a strong color in the pill's leading half, read off the
    /// window's picture. The face alone has one there. The picture can be upside down on a Duo held upright, so the way round
    /// that shows a face counts. Nil when neither does.
    private func faceMargin() -> CGFloat? {
        let window = app.windows.firstMatch, size = window.frame.size, pill = self.pill.frame, image = window.screenshot().image
        guard (image.size.width < image.size.height) == (size.width < size.height), !pill.isEmpty else { return nil }
        let wide = Int(size.width * 2), tall = Int(size.height * 2)
        var best: (points: Int, margin: CGFloat) = (0, 0)
        for turned in [false, true] {
            var bytes = [UInt8](repeating: 0, count: wide * tall * 4)
            bytes.withUnsafeMutableBytes { raw in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                // Two pixels a point, the first row on top as in UIKit.
                context.concatenate(CGAffineTransform(a: 2, b: 0, c: 0, d: -2, tx: 0, ty: CGFloat(tall)))
                if turned { context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)) }
                UIGraphicsPushContext(context)
                image.draw(in: CGRect(origin: .zero, size: size))
                UIGraphicsPopContext()
            }
            var points = 0, first: Int?
            for x in max(0, Int(pill.minX * 2) + 2)..<min(wide, Int(pill.midX * 2)) {
                var column = 0
                for y in max(0, Int(pill.minY * 2) + 8)..<min(tall, Int(pill.maxY * 2) - 8) {
                    let i = (y * wide + x) * 4, color = bytes[i..<(i + 3)]
                    if let high = color.max(), let low = color.min(), high - low >= 100 { column += 1 }
                }
                points += column
                if first == nil, column >= 4 { first = x }
            }
            if let first, points > best.points { best = (points, CGFloat(first) / 2 - pill.minX) }
        }
        return best.points >= 600 ? best.margin : nil
    }

    /// The face stands at the same margin in every pill, whether its names are whole or cut: 6 pt to its frame, and a few more
    /// to the drawn shape. A pill wider than its words had them in its middle.
    private func checkTheFacesMargin(_ part: String) {
        let margin = faceMargin()
        say("FACE \(part) \(look) | begins \(margin.map { String(format: "%.1f", $0) } ?? "nowhere") pt into the pill")
        guard let margin else { return XCTFail("NOT TESTED: \(part): no face found in the pill's picture") }
        XCTAssertTrue(margin >= 5 && margin <= 14, "\(part): the face isn't at the pill's leading margin (\(margin) pt in)")
    }

    /// Holds the pill at its middle, on the name and on the face: its menu opens, and the thread stays where it is. At points
    /// of the window: XCTest's own point may be at the top of the pill, where a touch doesn't reach it.
    private func hold(_ part: String, thread text: XCUIElement, spots: [String] = ["middle", "name", "face"]) {
        for spot in spots {
            guard text.exists, pill.exists else { XCTFail("NOT TESTED: \(part), \(spot): no pill, or nothing in the thread to measure"); continue }
            let before = text.frame.minY, at = place(spot, in: pill.frame)
            say("HOLD \(part) \(spot) \(look) | pill \(words(pill.frame)) hittable \(pill.isHittable) thread at \(String(format: "%.1f", before))")
            window(at: at).press(forDuration: 1.2)
            let rename = app.buttons["Rename chat"].firstMatch
            let opened = rename.waitForExistence(timeout: 5)
            pause(0.8)
            still("\(part)-hold-\(spot)")
            // Read before the menu is closed, so the closing tap can't pass for the hold. An open menu may hide the thread.
            let held: CGFloat? = text.exists ? text.frame.minY - before : opened ? nil : .infinity
            if opened {
                // In the page's empty margin.
                window(at: CGPoint(x: 5, y: app.windows.firstMatch.frame.height * 0.72)).tap()
                XCTAssertTrue(rename.waitForNonExistence(timeout: 5), "\(part), \(spot): the menu stays open")
                pause(1)
            }
            let after: CGFloat = text.exists ? text.frame.minY - before : .infinity
            say("HELD \(part) \(spot) \(look) | at (\(String(format: "%.1f, %.1f", at.x, at.y))) menu \(opened ? "yes" : "no") hittable \(pill.exists && pill.isHittable) thread moved \(held.map { String(format: "%.1f", $0) } ?? "unread") then \(String(format: "%.1f", after))")
            XCTAssertTrue(opened, "\(part), \(spot): a long press on the pill offers no Rename chat")
            XCTAssertLessThan(abs(held ?? after), 2, "\(part), \(spot): the thread moved under a long press on the pill")
        }
    }

    /// At rest, with no reply running. A fresh launch for each place, so a thread that moved doesn't spoil the next one.
    func testHoldingThePillOpensItsMenu() throws {
        for spot in ["middle", "name", "face"] {
            try openChat("hold-\(spot)")
            // With the thread's text behind it: the accessibility hit test, which touch to explore uses, finds the pill.
            XCTAssertTrue(pill.isHittable, "\(spot): the thread answers where the pill stands")
            hold("rest", thread: lastMessage, spots: [spot])
            app.terminate()
        }
        say("HOLD DONE \(look)")
    }

    /// A tap on the face opens Bot info, and the thread stays where it is.
    func testTappingTheFaceOpensBotInfo() throws {
        try openChat("tap")
        defer { app.terminate() }
        let close = app.buttons["Close"].firstMatch
        guard !close.exists else { return XCTFail("NOT TESTED: a Close button stood before the tap") }
        let before = lastMessage.frame.minY, at = place("face", in: pill.frame)
        window(at: at).tap()
        let opened = close.waitForExistence(timeout: 5)
        pause(0.8)
        still("tap-face")
        // Close stands on the card, clear of the thread.
        if opened { close.tap(); pause(1.5) }
        let moved = lastMessage.exists ? lastMessage.frame.minY - before : .infinity
        say("TAPPED face \(look) | at (\(String(format: "%.1f, %.1f", at.x, at.y))) info \(opened ? "yes" : "no") thread moved \(String(format: "%.1f", moved))")
        XCTAssertTrue(opened, "a tap on the bot's face doesn't open Bot info")
        XCTAssertLessThan(abs(moved), 2, "the thread moved under a tap on the bot's face")
    }

    /// The pill stands 20 pt from the thread's leading edge. That edge is the window's safe one where no list stands beside the
    /// chat; beside a list the place is printed and not tested. In a launch of its own: the readout covers part of the page.
    func testThePillStandsAtTheLeadingEdge() throws {
        try openChat("place", extra: ["-vory-geometry-probe"])
        defer { app.terminate() }
        let frame = pill.frame, probe = any("geometry.window"), geometry = probe.exists ? probe.label : ""
        // The row's words begin with the chat's name. The title has a button inside it with no identifier: "Sprout, Packing list…".
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        let rowFrame = row.exists && row.isHittable ? row.frame : nil
        let beside = Self.listBeside(readout: geometry, row: rowFrame, pill: frame)
        say("PLACE \(look) | pill \(words(frame)) dock \(words(any("chat.dock").frame)) row \(rowFrame.map(words) ?? "none") list beside \(beside.map { $0 ? "yes" : "no" } ?? "unclear") geometry '\(geometry)'")
        // Without the side strip the pill is in Apple's bar, after its first button.
        guard !geometry.contains("bar bottom") else { throw XCTSkip("NOT TESTED: place: no side strip, the pill is in Apple's bar") }
        guard let beside else { return XCTFail("NOT TESTED: place: the readout and the chat's row don't agree on a list beside the chat") }
        guard !beside else { throw XCTSkip("NOT TESTED: place: a list stands beside the chat") }
        guard let edge = geometry.firstMatch(of: /safe t\d+ l(\d+)/).flatMap({ Double($0.1) }) else {
            return XCTFail("NOT TESTED: place: no leading safe edge in the readout")
        }
        XCTAssertEqual(frame.minX - CGFloat(edge), 20, accuracy: 1, "the pill isn't 20 pt from the thread's leading edge")
        say("PLACE DONE \(look)")
    }

    /// Whether a list stands beside the chat, by two signs that have to agree: the window's readout (a split view whose list
    /// neither lies over the chat nor is hidden), and the chat's row, which then ends before the pill begins. A button
    /// with the chat's name alone says nothing: one can count as hittable with no list in view. "columns -" is a chat on another
    /// tab, before the Chats page was ever made. Nil: no readout, or no agreement.
    private static func listBeside(readout: String, row: CGRect?, pill: CGRect) -> Bool? {
        guard let said = readout.firstMatch(of: /split (yes|no) overlay (yes|no) columns (\w+|-)/) else { return nil }
        let bySplit = said.1 == "yes" && said.2 == "no" && said.3 != "detailOnly" && said.3 != "-"
        let byRow = row.map { $0.maxX <= pill.minX + 1 } ?? false
        return bySplit == byRow ? bySplit : nil
    }

    /// The guard above, both ways and unclear. Without the app.
    func testTheGuardTellsAListBesideTheChat() {
        let pill = CGRect(x: 20, y: 8, width: 249, height: 48), under = CGRect(x: 0, y: 60, width: 382, height: 90)
        let farPill = CGRect(x: 360, y: 8, width: 249, height: 48), left = CGRect(x: 0, y: 60, width: 330, height: 90)
        let alone = "row 0 room 0  split no overlay no columns doubleColumn", beside = "row 0 room 0  split yes overlay no columns doubleColumn"
        let over = "row 0 room 0  split yes overlay yes columns doubleColumn", hidden = "row 0 room 0  split yes overlay no columns detailOnly"
        XCTAssertEqual(Self.listBeside(readout: alone, row: under, pill: pill), false, "a row under the chat counts as a list beside it")
        XCTAssertEqual(Self.listBeside(readout: alone, row: nil, pill: pill), false)
        XCTAssertEqual(Self.listBeside(readout: beside, row: left, pill: farPill), true, "a list beside the chat isn't seen")
        XCTAssertEqual(Self.listBeside(readout: over, row: under, pill: pill), false, "a list over the chat counts as beside it")
        XCTAssertEqual(Self.listBeside(readout: hidden, row: nil, pill: pill), false, "a hidden list counts as beside the chat")
        XCTAssertEqual(Self.listBeside(readout: "row 0 room 0  split yes overlay no columns -", row: under, pill: pill), false, "a chat on another tab counts as beside the list")
        XCTAssertNil(Self.listBeside(readout: beside, row: nil, pill: farPill), "a split without the chat's row is taken as clear")
        XCTAssertNil(Self.listBeside(readout: alone, row: left, pill: farPill), "a row before the pill without a split is taken as clear")
        XCTAssertNil(Self.listBeside(readout: "", row: nil, pill: pill), "no readout is taken as clear")
        say("GUARD DONE \(look)")
    }

    /// On the Duo open on its side or as a book the pill stands level with the list's header beside it. With the list hidden it
    /// stays at that height, clear of the button that brings the list back, and the chat's first message ends up below it.
    func testBesideTheListThePillIsLevelWithItsHeader() throws {
        try openChat("level")
        defer { app.terminate() }
        let window = app.windows.firstMatch.frame, hide = app.buttons["Hide Sidebar"].firstMatch
        guard window.width > 700, window.width > window.height else {
            throw XCTSkip("NOT TESTED: level: not an open Duo on its side (window \(Int(window.width))x\(Int(window.height)))")
        }
        guard hide.waitForExistence(timeout: 10), hide.isHittable else { throw XCTSkip("NOT TESTED: level: no list beside the chat") }
        let beside = pill.frame, header = hide.frame
        say("LEVEL beside \(look) | pill \(words(beside)) header \(words(header)) middles \(String(format: "%.1f %.1f", beside.midY, header.midY))")
        // Every screen, here and below: the open Duo's isn't the main one.
        DuoTestHelpers.capturePicture(self, name: "titlepill-level-beside-\(look)", app: app, includeAllScreens: true)
        XCTAssertLessThanOrEqual(header.maxX, beside.minX, "NOT TESTED: level: the header's button isn't the list's, before the pill")
        XCTAssertEqual(beside.midY, header.midY, accuracy: 1, "the pill isn't level with the list's header")

        hide.tap()
        let show = app.buttons["Show Sidebar"].firstMatch
        guard show.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: level: the list didn't go") }
        pause(1.5)
        // The button's glass ends 4 pt past its frame.
        let alone = pill.frame, back = show.frame, gap = alone.minX - (back.maxX + 4)
        // The pill begins 40 pt after the width the system gives for the corner, and at 20 when it keeps nothing.
        say("LEVEL hidden \(look) | pill \(words(alone)) button \(words(back)) hittable \(show.isHittable) corner \(alone.minX > 20.5 ? String(format: "%.1f", alone.minX - 40) : "0") glass ends \(String(format: "%.1f", back.maxX + 4)) gap \(String(format: "%.1f", gap))")
        DuoTestHelpers.capturePicture(self, name: "titlepill-level-hidden-\(look)", app: app, includeAllScreens: true)
        XCTAssertLessThan(alone.minX, beside.minX - 100, "NOT TESTED: level: the pill didn't move over as the list went")
        XCTAssertTrue(gap >= 10 && gap <= 16, "the pill doesn't stand right after the button that brings the list back (\(gap) pt after its glass)")
        checkTheFacesMargin("level-hidden")
        XCTAssertEqual(alone.midY, beside.midY, accuracy: 1, "the title jumps up or down as the list goes")
        XCTAssertFalse(back.isEmpty || back.intersects(alone), "the button that brings the list back touches the pill, or has no place")
        XCTAssertTrue(show.isHittable, "the button that brings the list back can't be tapped")

        // To the top of the chat, until the first message stands still.
        let first = message("heading to the lake"), x = any("chat.dock").frame.midX
        var last = CGFloat.nan, drags = 0
        while drags < 25 {
            let now = first.exists ? first.frame.minY : .nan
            if now == last { break }
            last = now
            drags += 1
            self.window(at: CGPoint(x: x, y: window.height * 0.35))
                .press(forDuration: 0.05, thenDragTo: self.window(at: CGPoint(x: x, y: window.height * 0.75)), withVelocity: .slow, thenHoldForDuration: 0.5)
            pause(1.5)
        }
        let top = first.exists ? first.frame : .zero
        // The pill hides on the way up, and its bar keeps its height: its place from before.
        say("LEVEL top \(look) | first message \(words(top)) pill bottom \(String(format: "%.1f", alone.maxY)) after \(drags) drags, pill \(pill.exists ? "in sight" : "hidden")")
        DuoTestHelpers.capturePicture(self, name: "titlepill-level-top-\(look)", app: app, includeAllScreens: true)
        guard !top.isEmpty, top.minY == last else { return XCTFail("NOT TESTED: level: the first message didn't come to rest") }
        XCTAssertGreaterThanOrEqual(top.minY, alone.maxY, "the first message stays under the pill at the chat's top")
        say("LEVEL DONE \(look)")
    }

    /// With the list hidden and the largest text the pill has two lines at, the long name first: still right after the button,
    /// and whole in the window. Off the fold of a book, which the still shows. With the list back it's at its first place again; the
    /// way there only a film shows.
    func testWithTheListHiddenALongNameKeepsItsPlace() throws {
        try openChat("hidden-large", extra: ["-chatHeaderShowsTitle", "YES", Self.textSize, "UICTContentSizeCategoryXXL"])
        defer { app.terminate() }
        let window = app.windows.firstMatch.frame, hide = app.buttons["Hide Sidebar"].firstMatch, show = app.buttons["Show Sidebar"].firstMatch
        guard window.width > 700, window.width > window.height else {
            throw XCTSkip("NOT TESTED: hidden-large: not an open Duo on its side (window \(Int(window.width))x\(Int(window.height)))")
        }
        guard hide.waitForExistence(timeout: 10), hide.isHittable else { throw XCTSkip("NOT TESTED: hidden-large: no list beside the chat") }
        let beside = pill.frame
        hide.tap()
        guard show.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: hidden-large: the list didn't go") }
        pause(1.5)
        // From the end of the button's glass, 4 pt past its frame.
        let frame = pill.frame, back = show.frame, gap = frame.minX - (back.maxX + 4)
        say("HIDDEN LARGE \(look) | pill \(words(frame)) button \(words(back)) glass ends \(String(format: "%.1f", back.maxX + 4)) gap \(String(format: "%.1f", gap)) label '\(pill.label)'")
        DuoTestHelpers.capturePicture(self, name: "titlepill-hidden-large-\(look)", app: app, includeAllScreens: true)
        XCTAssertTrue(pill.label.hasPrefix(Self.spokenPrefix + Self.title), "NOT TESTED: hidden-large: the chat's name doesn't lead: '\(pill.label)'")
        XCTAssertTrue(gap >= 10 && gap <= 16, "hidden-large: the pill doesn't stand right after the button (\(gap) pt after its glass)")
        XCTAssertLessThanOrEqual(frame.maxX, window.maxX - 16, "hidden-large: the pill runs out of the window")
        checkTheFacesMargin("hidden-large")
        show.tap()
        guard hide.waitForExistence(timeout: 10) else { return XCTFail("NOT TESTED: hidden-large: the list didn't come back") }
        pause(1.5)
        let again = pill.exists ? pill.frame : .null
        say("HIDDEN LIST BACK \(look) | pill \(words(beside)) then \(again.isNull ? "none" : words(again))")
        XCTAssertLessThan(frame.minX, beside.minX - 100, "NOT TESTED: hidden-large: the pill didn't move over as the list went")
        XCTAssertTrue(abs(again.minX - beside.minX) <= 1 && abs(again.minY - beside.minY) <= 1 && abs(again.width - beside.width) <= 1,
                      "hidden-large: with the list back the pill stands at another place")
        say("HIDDEN LARGE DONE \(look)")
    }

    /// The bot's name leads and the chat's is under it: both spoken, the bot's first.
    func testTheBotsNameLeadsWithTheChatsUnderIt() throws {
        try openChat("rest")
        defer { app.terminate() }
        let label = pill.label, frame = pill.frame, mark = DuoTestHelpers.TitleMark(app, at: frame)
        say("REST \(look) | label '\(label)' pill \(words(frame)) last \(words(lastMessage.frame))")
        XCTAssertTrue(label.hasPrefix(Self.spokenPrefix) && label.hasSuffix(", \(Self.title)"), "the pill doesn't say the bot, then the chat: '\(label)'")
        XCTAssertFalse(label.hasPrefix(Self.spokenPrefix + Self.title), "the chat's name leads: '\(label)'")
        XCTAssertGreaterThanOrEqual(frame.width, 44)
        XCTAssertEqual(frame.height, restHeight, accuracy: 1, "the pill isn't \(Int(restHeight)) pt tall")
        still("rest")

        // Other words of the thread under the pill: a short slow drag, held at its end.
        let before = lastMessage.frame.minY
        let x = any("chat.dock").frame.midX, tall = app.windows.firstMatch.frame.height
        window(at: CGPoint(x: x, y: tall * 0.45))
            .press(forDuration: 0.05, thenDragTo: window(at: CGPoint(x: x, y: tall * 0.6)), withVelocity: .slow, thenHoldForDuration: 0.5)
        pause(1.5)
        let moved = lastMessage.exists ? lastMessage.frame.minY - before : .infinity
        say("SCROLLED \(look) | moved down \(String(format: "%.1f", moved))")
        XCTAssertGreaterThan(moved, 20, "NOT TESTED: the thread didn't scroll")
        // The way toward older messages hid the pill.
        XCTAssertNotNil(mark, "NOT TESTED: rest: the pill's words can't be told in the picture")
        XCTAssertTrue(DuoTestHelpers.showTitlePill(app, tag: "rest", mark: mark), "NOT TESTED: no pill over the scrolled thread")
        still("scrolled")
        say("REST DONE \(look)")
    }

    /// "Chat header shows: Chat title": the chat's name leads and the bot's is under it.
    func testTheChatsNameLeadsWhenAskedTo() throws {
        try openChat("title", extra: ["-chatHeaderShowsTitle", "YES"])
        defer { app.terminate() }
        let label = pill.label, start = "\(Self.spokenPrefix)\(Self.title), "
        say("TITLE \(look) | label '\(label)' pill \(words(pill.frame))")
        XCTAssertTrue(label.hasPrefix(start) && label.count > start.count, "the pill doesn't say the chat, then the bot: '\(label)'")
        still("title")
        say("TITLE DONE \(look)")
    }

    /// With the keyboard up the chat's last message stands whole between the pill and the message bar.
    func testTheLastMessageShowsWithTheKeyboardUp() throws {
        try openChat("keyboard")
        defer { app.terminate() }
        _ = try raiseKeyboard("keyboard")
        let dock = any("chat.dock").frame, last = lastMessage.frame, top = pill.frame.maxY
        say("KEYBOARD \(look) | pill bottom \(String(format: "%.1f", top)) last \(words(last)) dock \(words(dock)) keyboard \(words(app.keyboards.firstMatch.frame)) thread left \(String(format: "%.1f", dock.minY - top))")
        still("keyboard")
        guard !dock.isEmpty, !last.isEmpty else { return XCTFail("NOT TESTED: no dock or no last message to measure") }
        XCTAssertGreaterThanOrEqual(last.minY, top, "the last message runs under the pill")
        XCTAssertLessThanOrEqual(last.maxY, dock.minY + 0.5, "the last message runs under the message bar")
        say("KEYBOARD DONE \(look)")
    }

    /// The thread behind the pill's words, for its contrast: a still with a message of the bot's there and one with a message
    /// of the person's own. The stills are measured by a script; here only that the message stands behind the words.
    func testThePillOverTheThread() throws {
        // The thread's first two messages: enough of it is under them to scroll them up to the pill.
        for (part, text) in [("incoming", "a list for two nights by the lake"), ("own", "heading to the lake")] {
            try openChat("over-\(part)")
            // The thread's own middle: a list may stand beside it.
            let dock = any("chat.dock").frame
            if part == "own", dock.width > 600 {
                say("OVER own \(look) | NOT TESTED: in a thread \(Int(dock.width)) pt wide it doesn't reach the pill at the other edge")
                app.terminate()
                continue
            }
            let behind = message(text)
            // The words' own place in the pill, past the face. Read once: the pill hides on the way toward older messages, and
            // comes back at the same place.
            let stands = pill.frame
            guard let mark = DuoTestHelpers.TitleMark(app, at: stands) else {
                XCTFail("NOT TESTED: \(part): the pill's words can't be told in the picture"); app.terminate(); continue
            }
            func inSight() -> Bool { DuoTestHelpers.TitleMark.stands(mark.part(app)) == true }
            let words = CGRect(x: stands.minX + 50, y: stands.minY, width: stands.width - 64, height: stands.height)
            // How far the thread has to move for the message to stand behind the middle of the words. Toward older messages
            // while it isn't loaded.
            func off() -> CGFloat {
                guard behind.exists else { return 180 }
                let f = behind.frame, inset = min(20, f.height / 2), mid = words.midY
                return mid - min(max(mid, f.minY + inset), f.maxY - inset)
            }
            var tries = 0
            while abs(off()) > 4 || !inSight(), tries < 24 {
                tries += 1
                // In place, but the last way there hid the pill.
                if abs(off()) <= 4 {
                    guard DuoTestHelpers.showTitlePill(app, tag: "over \(part)", mark: mark) else { break }
                    continue
                }
                let window = app.windows.firstMatch.frame, by = off()
                // Through the thread between the pill and the message bar. A drag starts with some 10 pt that don't scroll.
                let step = min(max(by, -180), 180) + (by > 0 ? 10 : -10)
                let from = CGPoint(x: dock.midX, y: window.height * (step > 0 ? 0.35 : 0.65))
                self.window(at: from).press(forDuration: 0.05, thenDragTo: self.window(at: CGPoint(x: from.x, y: from.y + step)),
                                            withVelocity: .slow, thenHoldForDuration: 0.5)
                pause(1)
            }
            let shared = behind.exists ? words.intersection(behind.frame) : .null
            let stood = inSight() ? pill.frame : .null
            say("OVER \(part) \(look) | pill \(stood.isNull ? "hidden" : self.words(stood)) message \(behind.exists ? self.words(behind.frame) : "gone") shared \(shared.isNull ? "none" : self.words(shared)) after \(tries) drags")
            still("over-\(part)")
            XCTAssertFalse(stood.isNull, "NOT TESTED: \(part): no pill over the message")
            XCTAssertTrue(!shared.isNull && shared.width >= 40 && shared.height >= 16, "NOT TESTED: \(part): the message doesn't stand behind the pill's words")
            app.terminate()
        }
        say("OVER DONE \(look)")
    }

    /// A slow drag in the thread's own column, held at its end so the thread doesn't glide on. Above zero the finger moves
    /// down, toward older messages. Its first 10 pt or so don't scroll.
    private func drag(_ by: CGFloat) {
        let dock = any("chat.dock").frame
        let from = CGPoint(x: dock.midX, y: (dock.minY - by) / 2)
        window(at: from).press(forDuration: 0.05, thenDragTo: window(at: CGPoint(x: from.x, y: from.y + by)),
                               withVelocity: .slow, thenHoldForDuration: 0.5)
        pause(1)
    }

    /// The app's own readout (`-vory-thread-probe`): the runs of the thread's body, the changes of the room it scrolls in, the
    /// bar's height, and how far the thread stands from its end and from its start.
    private func probe() -> (runs: Int, rooms: Int, top: Double, end: Int, start: Int)? {
        let text = any("debug.thread")
        guard text.exists, let m = text.label.firstMatch(of: /runs (\d+) rooms (\d+) top (-?[\d.]+) end (-?\d+) start (-?\d+)/),
              let runs = Int(m.1), let rooms = Int(m.2), let top = Double(m.3), let end = Int(m.4), let start = Int(m.5) else { return nil }
        return (runs, rooms, top, end, start)
    }

    /// What the accessibility tree has under the pill's identifier. A pill that is out of sight is out of it too.
    private func sayTree(_ part: String) {
        let all = app.descendants(matching: .any).matching(identifier: "chat.titlePill").allElementsBoundByIndex.filter(\.exists)
        say("TREE \(part) \(look) | \(all.count) with the pill's identifier"
            + all.map { "; type \($0.elementType.rawValue) \(words($0.frame)) hittable \($0.isHittable) label '\($0.label)'" }.joined())
    }

    /// A scroll toward older messages hides the pill; Back or Show Sidebar, the ring and More stay, and where the pill stood a
    /// tap doesn't open Bot info. A little way toward newer messages it is back where it was, still far from the end. Hidden
    /// once more, the button to the newest message brings it back with no finger on the thread. There the thread rests where
    /// it did, and a tap on the pill opens Bot info. The room the thread scrolls in is the same at every one of these steps.
    /// Whether the pill is in sight is told by its words in the picture, at their old place: the accessibility tree keeps a
    /// hidden one.
    private func hideAndShow(_ part: String) throws {
        func still(_ name: String) {
            DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(name)-\(look)", app: app, includeAllScreens: true)
        }
        let stood = pill.frame, rest = lastMessage.frame.minY, atRest = probe()
        // Down from its place at the end. Out of the tree it is far down.
        func gone() -> CGFloat { lastMessage.exists ? lastMessage.frame.minY - rest : .infinity }
        let bar = [("Back", any("BackButton")), ("Show Sidebar", app.buttons["Show Sidebar"].firstMatch), ("the ring", any("chat.context")), ("More", any("chat.more"))]
        func standing() -> [String] { bar.filter { $0.1.exists && $0.1.isHittable }.map(\.0) }
        let buttons = standing()
        XCTAssertTrue(buttons.contains("More"), "NOT TESTED: \(part): no More beside the pill")
        XCTAssertTrue(buttons.contains("Back") || buttons.contains("Show Sidebar") || app.windows.firstMatch.frame.width > 700,
                      "NOT TESTED: \(part): no first button in the bar")
        guard let mark = DuoTestHelpers.TitleMark(app, at: stood) else { return XCTFail("NOT TESTED: \(part): the pill's words can't be told in the picture") }
        func inSight(_ step: String) -> Bool? {
            let seen = mark.part(app)
            say("WORDS \(part) \(step) \(look) | \(seen.map { String(format: "%.2f", $0) } ?? "unread") of the pill's words stand there")
            return DuoTestHelpers.TitleMark.stands(seen)
        }

        // The app reads the thread's room again only when its height or its distance from the end changes (`ThreadGeometry`), so
        // at rest the readout can still be the one from while the chat came in. About 5 pt from the end, where the pill always
        // shows, it is a new one, and what it says there it has to say at every step after.
        drag(15)
        let shows = inSight("a little up"), little = probe()
        say("ROOM \(part) \(look) | at rest \(atRest.map { "\($0)" } ?? "none") a little up \(little.map { "\($0)" } ?? "none")")
        guard shows == true, let before = little, (1...8).contains(before.end) else {
            still("unclear")
            return XCTFail("NOT TESTED: \(part): no fresh readout with the pill in sight, \(little?.end ?? -1) pt from the end, in sight \(shows.map { "\($0)" } ?? "unclear")")
        }
        if !onPhone {
            // On the Duo the readout at rest was right, too.
            XCTAssertEqual(atRest?.rooms, before.rooms, "\(part): the thread's room changed in a drag that leaves the pill")
            XCTAssertEqual(atRest?.top ?? -1, before.top, accuracy: 0.01, "\(part): the bar had another height at rest")
        }
        var steps: [(name: String, room: (runs: Int, rooms: Int, top: Double, end: Int, start: Int)?)] = []

        // Past the 120 pt from which the button to the newest message shows, with room for the way back.
        drag(190)
        steps.append(("hidden", probe()))
        guard let stays = inSight("hidden") else { still("unclear"); return XCTFail("NOT TESTED: \(part): the picture doesn't tell whether the pill is hidden") }
        let hidden = !stays, up = gone(), left = standing()
        say("HIDE \(part) \(look) | pill stood \(words(stood)) hidden \(hidden) thread down \(String(format: "%.1f", up)) buttons \(left) of \(buttons)")
        sayTree(part)
        still("hidden")
        guard up > 60 else { throw XCTSkip("NOT TESTED: \(part): the thread is too short here for these drags (it moved \(Int(up)) pt)") }
        XCTAssertTrue(hidden, "\(part): the pill stays while the thread scrolls toward older messages")
        XCTAssertEqual(left, buttons, "\(part): a button of the bar goes with the pill")
        guard hidden else { return }

        window(at: CGPoint(x: stood.midX, y: stood.midY)).tap()
        let info = app.buttons["Close"].firstMatch.waitForExistence(timeout: 2)
        say("HIDE TAP \(part) \(look) | info \(info ? "yes" : "no")")
        XCTAssertFalse(info, "\(part): a tap where the hidden pill stood opens Bot info")
        guard !info else { return }
        // In Apple's bar that tap brings the pill back. Away once more by the finger, or the next step would show nothing.
        if inTheBar {
            drag(-40); drag(60)
            guard inSight("away again") == false else { still("unclear"); return XCTFail("NOT TESTED: \(part): the pill isn't out of sight again after the tap") }
        }

        drag(-50)
        steps.append(("back", probe()))
        let back = inSight("back"), down = gone()
        say("SHOW \(part) \(look) | pill back \(back.map { "\($0)" } ?? "unclear") in the tree \(pill.exists ? words(pill.frame) : "none") thread down \(String(format: "%.1f", down))")
        still("back")
        XCTAssertGreaterThan(down, 20, "NOT TESTED: \(part): back at the end, where the pill always shows")
        guard let back else { return XCTFail("NOT TESTED: \(part): the picture doesn't tell whether the pill is back") }
        XCTAssertTrue(back, "\(part): the pill doesn't come back at its place as the thread scrolls toward newer messages")

        // Hidden once more, then to the end by the button. A drag there would show the pill by its direction alone.
        drag(60)
        steps.append(("again", probe()))
        let again = inSight("again") == false, jump = app.buttons["Jump to latest"].firstMatch
        XCTAssertTrue(again, "NOT TESTED: \(part): the pill wasn't hidden on the way to the end")
        guard jump.waitForExistence(timeout: 3), jump.isHittable else {
            return XCTFail("NOT TESTED: \(part): no button to the newest message, \(probe()?.end ?? -1) pt from the end")
        }
        jump.tap()
        pause(2)
        steps.append(("end", probe()))
        let end = gone(), atTheEnd = inSight("end")
        say("END \(part) \(look) | hidden before \(again) by the button, thread down \(String(format: "%.1f", end)) pill \(atTheEnd.map { "\($0)" } ?? "unclear")")
        say("ROOM STEPS \(part) \(look) | before \(before)" + steps.map { " \($0.name) \($0.room.map { "\($0)" } ?? "none")" }.joined())
        still("end")
        guard let atTheEnd else { return XCTFail("NOT TESTED: \(part): the picture doesn't tell whether the pill is there at the end") }
        XCTAssertTrue(atTheEnd, "\(part): no pill at the newest message")
        XCTAssertEqual(end, 0, accuracy: 1, "\(part): the thread rests at another place than before the pill hid")
        for step in steps {
            guard let room = step.room else { return XCTFail("NOT TESTED: \(part): no readout of the thread's room, \(step.name)") }
            XCTAssertEqual(room.rooms, before.rooms, "\(part): the thread's room changed while the pill came and went, \(step.name)")
            XCTAssertEqual(room.top, before.top, accuracy: 0.01, "\(part): the bar has another height, \(step.name)")
        }
        window(at: CGPoint(x: stood.midX, y: stood.midY)).tap()
        let opens = app.buttons["Close"].firstMatch.waitForExistence(timeout: 10)
        say("END TAP \(part) \(look) | info \(opens ? "yes" : "no")")
        XCTAssertTrue(opens, "\(part): a tap on the pill that came back doesn't open Bot info")
    }

    /// Beside the strip: the Duo closed, open on its side or half open like a book.
    func testThePillHidesOnTheWayToOlderMessages() throws {
        try openChat("hide", extra: ["-vory-thread-probe"])
        defer { app.terminate() }
        try hideAndShow("hide")
        say("HIDE DONE \(look)")
    }

    /// The same in Apple's bar, with the Duo open upright.
    func testUprightThePillHidesOnTheWayToOlderMessages() throws {
        try openChat("upright-hide", extra: ["-vory-thread-probe"])
        defer { app.terminate() }
        let window = app.windows.firstMatch.frame
        guard window.width >= 600, window.width < 700, window.height > window.width else {
            throw XCTSkip("NOT TESTED: upright-hide: the Duo isn't open upright (window \(Int(window.width))x\(Int(window.height)))")
        }
        try hideAndShow("upright-hide")
        say("UPRIGHT HIDE DONE \(look)")
    }

    /// The pill comes and goes without the thread's body running for it: a drag that hides or shows the pill runs it no more
    /// often than the same drag right after, where the pill stays as it is. The fewest runs of four rounds count, so
    /// something else that draws the thread in one of them doesn't. It says something only while the plain drag costs next to
    /// nothing, and only away from both ends and from where the button to the newest message comes and goes (120 and 60 pt).
    func testTheThreadIsNotDrawnAgainForThePill() throws {
        try openChat("runs", extra: ["-vory-thread-probe"])
        defer { app.terminate() }
        // In sight or not by its words in the picture: the accessibility tree keeps a hidden pill.
        guard let mark = DuoTestHelpers.TitleMark(app, at: pill.frame) else { return XCTFail("NOT TESTED: runs: the pill's words can't be told in the picture") }
        func inSight() -> Bool? { DuoTestHelpers.TitleMark.stands(mark.part(app)) }
        // Some 200 pt from the end first, with the pill in sight. A round moves the thread up by some 80 pt and back, and the
        // chat is only some 330 pt longer than an iPhone's screen.
        drag(190)
        if let end = probe()?.end, end < 230 { drag(250 - CGFloat(end)) }
        drag(-50)
        guard var was = inSight(), was else { return XCTFail("NOT TESTED: runs: no pill to begin with") }
        func clear(_ p: (runs: Int, rooms: Int, top: Double, end: Int, start: Int)) -> Bool { p.end >= 160 && p.start >= 40 }
        let steps: [(name: String, by: CGFloat, flips: Bool)] = [("hides", 50, true), ("older", 50, false), ("shows", -50, true), ("newer", -50, false)]
        var counts: [String: [Int]] = [:], places: [String] = []
        for round in 1...4 {
            for step in steps {
                guard let before = probe() else { return XCTFail("NOT TESTED: runs: no readout of the thread's runs") }
                drag(step.by)
                guard let after = probe() else { return XCTFail("NOT TESTED: runs: no readout of the thread's runs") }
                guard let now = inSight() else { return XCTFail("NOT TESTED: runs: round \(round), '\(step.name)': the picture doesn't tell whether the pill is there") }
                places.append("\(after.end)/\(after.start)")
                guard clear(before), clear(after) else {
                    say("RUNS \(look) | too near an end in round \(round), '\(step.name)': end/start \(before.end)/\(before.start) then \(after.end)/\(after.start)")
                    throw XCTSkip("NOT TESTED: runs: the thread is too short here to stay clear of its ends and of the button")
                }
                XCTAssertEqual(now != was, step.flips, "NOT TESTED: runs: round \(round), '\(step.name)' \(step.flips ? "didn't change" : "changed") the pill")
                was = now
                counts[step.name, default: []].append(after.runs - before.runs)
            }
        }
        say("RUNS \(look) | " + steps.map { "\($0.name) \(counts[$0.name] ?? [])" }.joined(separator: " ") + " end/start \(places.joined(separator: " "))")
        for (flip, plain) in [("hides", "older"), ("shows", "newer")] {
            guard let a = counts[flip]?.min(), let b = counts[plain]?.min() else { continue }
            XCTAssertLessThanOrEqual(b, 2, "NOT TESTED: runs: a plain drag runs the thread's body \(b) times at best, so the count says nothing")
            XCTAssertLessThanOrEqual(a, b, "the thread's body runs \(a) times in a drag that \(flip) the pill, and \(b) in the same drag without")
        }
        say("RUNS DONE \(look)")
    }

    /// The names set the pill's width, in every pose the same: with a long chat name, a short one, from the bot's page and in a
    /// Bot Chat. Apple's bar, with the Duo open upright, gave it the face's room alone. The width is worked out from the words
    /// at the default text size, so one that is cut shows too.
    func testTheNamesSetThePillsWidthInEveryPose() throws {
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let long = "Packing list for the lake weekend", short = "Soil for the raised beds"
        for (part, name, last, line, pushed) in [("names-long", long, "Have a great trip", long, false), ("names-short", short, "add them to the shopping list", short, false),
                                                 ("names-back", long, "Have a great trip", long, true),
                                                 ("names-botchat", "Bot Chat", "let you know when the backup", "", false)] {
            try openChat(part, named: name, last: last, fromItsBot: pushed)
            let window = app.windows.firstMatch.frame, frame = pill.frame
            // The face with its margins, the words (120 pt at the least with a second line), the trailing margin. A Bot Chat's
            // pill has the name and the arrow, read off beside the strip. In whole points, with half a point to spare.
            let names = line.isEmpty ? 122.3 : 50 + max(120, (line as NSString).size(withAttributes: [.font: caption]).width) + 14
            let wanted = (names + 0.5).rounded(.up)
            say("NAMES \(part) \(look) | window \(Int(window.width))x\(Int(window.height)) pill \(words(frame)) wanted \(String(format: "%.1f", wanted)) label '\(pill.label)'")
            // Every screen: the open Duo's isn't the main one.
            DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(look)", app: app, includeAllScreens: true)
            XCTAssertTrue(pill.label.contains(name), "NOT TESTED: \(part): another chat is open: '\(pill.label)'")
            // A point more is the arrow at another size than beside the strip.
            XCTAssertEqual(frame.width, wanted, accuracy: 1.1, "\(part): the pill isn't as wide as its names")
            checkTheFacesMargin(part)
            app.terminate()
        }
        say("NAMES DONE \(look)")
    }

    /// With the Duo open upright a long bot name stands in Back too, before the pill. Neither runs into the other or into the
    /// ring and More, and every one of them can still be tapped. The bot is renamed in the demo, which keeps nothing of it.
    func testUprightALongBotNameLeavesTheBarsButtonsClear() throws {
        try checkTheBar("long-bot", botNamed: "Garden and workshop assistant", as: "LONG BOT")
        say("LONG BOT DONE \(look)")
    }

    /// The lengths between a short name, which Back has beside the pill, and one it never has room for: 12 and 20 letters, at
    /// the default text size and at the largest the bar has.
    func testUprightANameInBackLeavesTheBarsButtonsClear() throws {
        for (part, name, size) in [("back-12", "Garden coach", "L"), ("back-20", "Garden and shed help", "L"),
                                   ("back-12-large", "Garden coach", "XXXL"), ("back-20-large", "Garden and shed help", "XXXL")] {
            try checkTheBar(part, botNamed: name, extra: [Self.textSize, "UICTContentSizeCategory\(size)"], as: "BACK \(part)")
        }
        say("BACK DONE \(look)")
    }

    private func checkTheBar(_ part: String, botNamed longName: String, extra: [String] = [], as line: String) throws {
        try openChat(part, extra: extra, fromItsBot: true)
        defer { app.terminate() }
        let window = app.windows.firstMatch.frame
        guard window.width >= 600, window.width < 700, window.height > window.width else {
            throw XCTSkip("NOT TESTED: \(part): the Duo isn't open upright (window \(Int(window.width))x\(Int(window.height)))")
        }
        self.window(at: CGPoint(x: pill.frame.minX + 24, y: pill.frame.midY)).tap()
        let header = any("profile.header")
        guard header.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): the bot's card didn't open") }
        pause(1)
        let name = app.textFields["botName.name"].firstMatch, save = app.buttons["botName.save"].firstMatch
        // The name's row is the card's top line, higher up in it the larger the text under it. A tap beside the row does nothing.
        for down in [0.8, 0.7, 0.62] where !name.exists {
            header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down)).tap()
            _ = name.waitForExistence(timeout: 4)
        }
        guard name.waitForExistence(timeout: 10), app.keyboards.firstMatch.waitForExistence(timeout: 10) else {
            throw XCTSkip("NOT TESTED: \(part): the name's sheet didn't open")
        }
        pause(1)
        // The field has the focus and its words selected as the sheet opens, so these take their place. A tap in it would let the
        // selection go.
        app.typeText(longName)
        guard name.value as? String == longName else { throw XCTSkip("NOT TESTED: \(part): the field has '\(name.value as? String ?? "")'") }
        guard save.waitForExistence(timeout: 5), save.isEnabled else { throw XCTSkip("NOT TESTED: \(part): no Save for the name") }
        save.tap()
        pause(2)
        any("profile.close").tap()
        pause(2)
        // Back to all the bots and in again: the bot's page keeps the title it was opened with, and that is Back's name.
        let card = any("bots.row.default")
        // Beside its list the bot's page has no Back: there Show Sidebar brings the bots.
        for _ in 0..<2 where !(card.exists && card.isHittable) {
            let back = app.buttons["BackButton"].firstMatch, list = app.buttons["Show Sidebar"].firstMatch
            guard let next = [back, list].first(where: { $0.exists && $0.isHittable }) else { break }
            next.tap()
            pause(1.5)
        }
        guard card.waitForExistence(timeout: 10), card.isHittable else { throw XCTSkip("NOT TESTED: \(part): no way back to the bots") }
        card.tap()
        guard app.staticTexts["Profile"].firstMatch.waitForExistence(timeout: 10),
              app.navigationBars.staticTexts[longName].firstMatch.waitForExistence(timeout: 5) else {
            throw XCTSkip("NOT TESTED: \(part): the bot's page hasn't the new name, so Back won't either")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'bots.row')")).firstMatch
        guard row.waitForExistence(timeout: 15) else { throw XCTSkip("NOT TESTED: \(part): no way back to the chat") }
        pause(1)
        row.tap()
        guard lastMessage.waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: \(part): the chat's last message didn't load") }
        pause(2)
        let back = app.buttons["BackButton"].firstMatch, ring = any("chat.context"), more = any("chat.more"), frame = pill.exists ? pill.frame : .zero
        say("\(line) \(look) | back \(back.exists ? "'\(back.label)' \(words(back.frame))" : "none") pill \(words(frame)) ring \(ring.exists ? words(ring.frame) : "none") more \(more.exists ? words(more.frame) : "none") label '\(pill.exists ? pill.label : "none")'")
        DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(look)", app: app, includeAllScreens: true)
        guard !frame.isEmpty else { return XCTFail("\(part): the pill left the bar beside Back") }
        let names = extra.contains("-chatHeaderShowsTitle") ? "\(Self.title), \(longName)" : "\(longName), \(Self.title)"
        XCTAssertEqual(pill.label, Self.spokenPrefix + names, "NOT TESTED: \(part): the bot has another name")
        checkTheFacesMargin(part)
        XCTAssertTrue(back.exists && back.isHittable, "\(part): Back can't be tapped beside the pill")
        XCTAssertTrue(ring.exists && ring.isHittable && more.exists && more.isHittable, "\(part): the ring or More is gone beside the pill")
        XCTAssertGreaterThanOrEqual(frame.minX, back.frame.maxX - 0.5, "\(part): the pill runs into Back")
        XCTAssertLessThanOrEqual(frame.maxX, ring.frame.minX + 0.5, "\(part): the pill runs under the ring")
        // The face, the least words and the margins: less, and the names are gone again.
        XCTAssertGreaterThanOrEqual(frame.width, 160, "\(part): Back squeezes the pill")
    }

    /// With the Duo open upright the pill stands in Apple's bar, right after its first button, and as tall as beside the
    /// strip: after Show Sidebar, after Back with its word, and there with the largest text that has two lines and the largest
    /// the bar has. With the long name first too, the ring and More keep their places beside it.
    func testUprightThePillFollowsTheBarsFirstButton() throws {
        let longName = ["-chatHeaderShowsTitle", "YES"]
        for (part, extra, pushed) in [("upright", [String](), false), ("upright-back", longName, true),
                                      ("upright-two-lines", longName + [Self.textSize, "UICTContentSizeCategoryXXL"], true),
                                      ("upright-large", longName + [Self.textSize, "UICTContentSizeCategoryXXXL"], true)] {
            try openChat(part, extra: extra, fromItsBot: pushed)
            let window = app.windows.firstMatch.frame
            guard window.width >= 600, window.width < 700, window.height > window.width else {
                throw XCTSkip("NOT TESTED: \(part): the Duo isn't open upright (window \(Int(window.width))x\(Int(window.height)))")
            }
            let first = [app.buttons["BackButton"].firstMatch, app.buttons["Show Sidebar"].firstMatch].first { $0.exists && $0.isHittable }
            let ring = any("chat.context"), more = any("chat.more"), frame = pill.frame
            say("UPRIGHT \(part) \(look) | first \(first.map { "'\($0.label)' \(words($0.frame))" } ?? "none") pill \(words(frame)) ring \(ring.exists ? words(ring.frame) : "none") more \(more.exists ? words(more.frame) : "none") label '\(pill.label)'")
            // Every screen: the open Duo's isn't the main one.
            DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(look)", app: app, includeAllScreens: true)
            guard let first, ring.exists, more.exists, ring.isHittable, more.isHittable else {
                XCTFail("\(part): a button of the bar is missing beside the pill"); app.terminate(); continue
            }
            XCTAssertEqual(first.identifier == "BackButton", pushed, "NOT TESTED: \(part): the bar's first button is '\(first.label)'")
            let gap = frame.minX - first.frame.maxX
            XCTAssertTrue(gap >= 0 && gap <= 24, "\(part): the pill doesn't follow the bar's first button (\(gap) pt after it)")
            XCTAssertLessThanOrEqual(frame.maxX, ring.frame.minX + 0.5, "\(part): the pill runs under the ring")
            XCTAssertGreaterThanOrEqual(frame.height, 47, "\(part): the bar cuts the pill's height")
            checkTheFacesMargin(part)
            app.terminate()
        }
        say("UPRIGHT DONE \(look)")
    }

    /// Upright, with the button for the list and Back both before it, a pill whose names are too long for its room is cut and ends early
    /// enough: Apple's bar keeps the ring and More. At the default text size, at an accessibility size, and with a long name for the
    /// bot too. After the button for the list alone it is as wide as its names, 272 pt.
    func testUprightAWidePillAfterTwoButtonsKeepsTheRingAndMore() throws {
        let titleFirst = ["-chatHeaderShowsTitle", "YES"]
        for (part, extra, pushed) in [("two-one", titleFirst, false), ("two-wide", titleFirst, true),
                                      ("two-accessibility", titleFirst + [Self.textSize, "UICTContentSizeCategoryAccessibilityM"], true)] {
            try openChat(part, extra: extra, fromItsBot: pushed)
            defer { app.terminate() }
            let window = app.windows.firstMatch.frame
            guard window.width >= 600, window.width < 700, window.height > window.width else {
                throw XCTSkip("NOT TESTED: \(part): the Duo isn't open upright (window \(Int(window.width))x\(Int(window.height)))")
            }
            let list = app.buttons["Show Sidebar"].firstMatch, back = app.buttons["BackButton"].firstMatch
            let ring = any("chat.context"), more = any("chat.more"), frame = pill.frame
            say("TWO \(part) \(look) | list \(list.exists ? words(list.frame) : "none") back \(back.exists ? words(back.frame) : "none") pill \(words(frame)) ring \(ring.exists ? words(ring.frame) : "none") more \(more.exists ? words(more.frame) : "none")")
            DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(look)", app: app, includeAllScreens: true)
            guard list.exists, list.isHittable, (back.exists && back.isHittable) == pushed else {
                XCTFail("NOT TESTED: \(part): other buttons stand before the pill"); continue
            }
            XCTAssertTrue(ring.exists && ring.isHittable && more.exists && more.isHittable, "\(part): the ring or More is gone beside the pill")
            if pushed {
                XCTAssertLessThanOrEqual(frame.maxX, 403.5, "\(part): the pill ends too near the ring")
                // The names are cut in steps, so it can end earlier than it has to.
                XCTAssertGreaterThanOrEqual(frame.width, 200, "\(part): the pill gives up more than it has to")
                if part == "two-wide" {
                    // For the film: whether the ring and More keep their places while the chat slides away. Nothing is judged here.
                    say("TWO BACK \(look) | tap at \(String(format: "%.3f", Date().timeIntervalSince1970))")
                    back.tap()
                    pause(2)
                    say("TWO BACK \(look) | the chat is gone: \(ring.exists ? "no" : "yes")")
                }
            } else {
                XCTAssertGreaterThanOrEqual(frame.width, 270, "\(part): the pill is narrower than its names after one button")
            }
        }
        try checkTheBar("two-long-names", botNamed: "Garden and workshop assistant", extra: titleFirst, as: "TWO two-long-names")
        say("TWO DONE \(look)")
    }

    /// For the tests of an iPhone's bar.
    private func needPhone(_ part: String) throws {
        guard onPhone else {
            app.terminate()
            throw XCTSkip("NOT TESTED: \(part): not an iPhone held upright")
        }
    }

    /// In an iPhone's bar the pill stands right after Back, as tall as the buttons, and clear of the ring and More, which keep
    /// their places whatever its words are: the packing chat with either name first, and a Bot Chat.
    func testOnAnIPhoneThePillFollowsBack() throws {
        var ends: [String: (ring: CGRect, more: CGRect)] = [:]
        for (part, extra, botChat) in [("phone", [String](), false), ("phone-title", ["-chatHeaderShowsTitle", "YES"], false), ("phone-botchat", [], true)] {
            if botChat {
                try openChat(part, named: "Bot Chat", last: "let you know when the backup")
            } else {
                try openChat(part, extra: extra)
            }
            try needPhone(part)
            let window = app.windows.firstMatch.frame, frame = pill.frame
            let back = any("BackButton"), ring = any("chat.context"), more = any("chat.more")
            still(part)
            guard ring.exists, more.exists else {
                XCTFail("\(part): the bar put the ring or More away (the ring \(ring.exists), More \(more.exists), pill \(words(frame)))")
                app.terminate()
                continue
            }
            guard back.exists else { XCTFail("NOT TESTED: \(part): no Back"); app.terminate(); continue }
            say("PHONE \(part) \(look) | window \(Int(window.width)) back \(words(back.frame)) pill \(words(frame)) ring \(words(ring.frame)) more \(words(more.frame)) label '\(pill.label)'")
            let gap = frame.minX - back.frame.maxX
            XCTAssertTrue(gap >= 4 && gap <= 28, "\(part): the pill doesn't stand right after Back, but \(Int(gap)) pt from it")
            XCTAssertGreaterThanOrEqual(ring.frame.minX - frame.maxX, 4, "\(part): the pill reaches the ring")
            XCTAssertLessThanOrEqual(frame.width, max(120, window.width - 200) + 0.5, "\(part): the pill is wider than its room")
            XCTAssertEqual(frame.midY, more.frame.midY, accuracy: 2, "\(part): the pill isn't level with More")
            XCTAssertEqual(frame.height, 44, accuracy: 1, "\(part): the pill isn't 44 pt tall")
            XCTAssertLessThanOrEqual(ring.frame.maxX, more.frame.minX + 0.5, "\(part): the ring runs under More")
            XCTAssertLessThanOrEqual(more.frame.maxX, window.maxX, "\(part): More runs out of the window")
            XCTAssertTrue(back.isHittable && ring.isHittable && more.isHittable, "\(part): a button of the bar can't be tapped")
            ends[part] = (ring.frame, more.frame)
            app.terminate()
        }
        if let first = ends["phone"] {
            for (part, now) in ends where part != "phone" {
                XCTAssertEqual(now.ring.minX, first.ring.minX, accuracy: 1, "\(part): the ring has another place")
                XCTAssertEqual(now.more.minX, first.more.minX, accuracy: 1, "\(part): More has another place")
            }
        }
        say("PHONE DONE \(look)")
    }

    /// At larger text Apple's bar draws the ring and More larger, and once they don't fit it puts both away in a menu of its
    /// own. The pill gives way instead, with a chat name too long for its room: at two lines' largest text, at the largest the
    /// bar has, and at the largest of all, where the pill is as wide as at the bar's largest.
    func testOnAnIPhoneTheRingAndMoreStayAtLargerText() throws {
        var widths: [String: CGFloat] = [:]
        for (part, size) in [("large-xxl", "XXL"), ("large-xxxl", "XXXL"), ("large-accessibility", "AccessibilityXXXL")] {
            try openChat(part, extra: ["-chatHeaderShowsTitle", "YES", Self.textSize, "UICTContentSizeCategory" + size])
            defer { app.terminate() }
            try needPhone(part)
            let window = app.windows.firstMatch.frame, frame = pill.frame
            let back = any("BackButton"), ring = any("chat.context"), more = any("chat.more")
            still(part)
            guard ring.exists, more.exists else {
                XCTFail("\(part): the bar put the ring or More away (the ring \(ring.exists), More \(more.exists), pill \(words(frame)))")
                continue
            }
            guard back.exists else { XCTFail("NOT TESTED: \(part): no Back"); continue }
            say("LARGE \(part) \(look) | window \(Int(window.width)) back \(words(back.frame)) pill \(words(frame)) ring \(words(ring.frame)) more \(words(more.frame)) label '\(pill.label)'")
            XCTAssertTrue(back.isHittable && ring.isHittable && more.isHittable, "\(part): a button of the bar can't be tapped")
            let gap = frame.minX - back.frame.maxX
            XCTAssertTrue(gap >= 4 && gap <= 28, "\(part): the pill doesn't stand right after Back, but \(Int(gap)) pt from it")
            XCTAssertGreaterThanOrEqual(ring.frame.minX - frame.maxX, 8, "\(part): the pill reaches the ring")
            XCTAssertLessThanOrEqual(ring.frame.maxX, more.frame.minX + 0.5, "\(part): the ring runs under More")
            XCTAssertLessThanOrEqual(more.frame.maxX, window.maxX, "\(part): More runs out of the window")
            // The last cuts are three letters apart.
            XCTAssertGreaterThan(frame.width, window.width - 200 - 60, "NOT TESTED: \(part): the pill is far from filling its room")
            widths[size] = frame.width
        }
        if let most = widths["XXXL"], let beyond = widths["AccessibilityXXXL"] {
            XCTAssertGreaterThanOrEqual(beyond, most - 0.5, "the pill gives way further than at the bar's largest text")
        }
        say("LARGE DONE \(look) | \(widths)")
    }

    /// The pill goes on the way to older messages and comes back, beside Back, the ring and More, which stay.
    func testOnAnIPhoneThePillHidesOnTheWayToOlderMessages() throws {
        try openChat("phone-hide", extra: ["-vory-thread-probe"])
        defer { app.terminate() }
        try needPhone("phone-hide")
        try hideAndShow("phone-hide")
        say("PHONE HIDE DONE \(look)")
    }

    /// The pill goes with the page and is back with it: by Back, by a swipe from the edge, and after a swipe let go half way,
    /// which leaves the chat open. How the buttons change into each other is read from the recording, frame by frame.
    func testOnAnIPhoneThePillComesAndGoesWithTheChat() throws {
        try openChat("phone-change")
        try needPhone("phone-change")
        defer { app.terminate() }
        // A row of the list. The pill has the chat's name on a button too.
        let rows = app.chatListRows(NSPredicate(format: "label CONTAINS[c] %@", "Packing list"))
        let stood = pill.frame, size = app.windows.firstMatch.frame.size
        func row() -> XCUIElement? { rows.allElementsBoundByIndex.first { $0.exists && $0.frame.minY >= stood.maxY && $0.isHittable } }
        func swipe(to x: CGFloat) {
            window(at: CGPoint(x: 2, y: size.height * 0.5)).press(forDuration: 0.05, thenDragTo: window(at: CGPoint(x: size.width * x, y: size.height * 0.5)),
                                                                  withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(1.5)
        }
        func reopen(_ way: String) throws {
            guard rows.firstMatch.waitForExistence(timeout: 10), let row = row() else { throw XCTSkip("NOT TESTED: phone-change: \(way) didn't bring the list") }
            XCTAssertFalse(pill.exists, "\(way): the pill stays in the list's bar")
            row.tap()
            XCTAssertTrue(pill.waitForExistence(timeout: 10), "\(way): no pill as the chat opens again")
            pause(1.5)
            let now = pill.exists ? pill.frame : .null
            say("PHONE CHANGE \(way) \(look) | pill \(words(stood)) then \(now.isNull ? "none" : words(now))")
            XCTAssertEqual(now.minX, stood.minX, accuracy: 1, "\(way): the pill is back at another place")
            XCTAssertEqual(now.width, stood.width, accuracy: 1, "\(way): the pill is back with another width")
        }
        any("BackButton").tap()
        pause(1.5)
        try reopen("Back")
        swipe(to: 0.9)
        try reopen("the swipe")
        swipe(to: 0.2)
        let list = row() != nil
        say("PHONE CHANGE half a swipe \(look) | pill \(pill.exists ? words(pill.frame) : "none") list \(list)")
        guard !list else { return XCTFail("NOT TESTED: phone-change: a short swipe closed the chat") }
        guard pill.exists else { return XCTFail("the pill is gone after a swipe let go half way") }
        let left = pill.frame
        XCTAssertTrue(abs(left.minX - stood.minX) <= 1 && abs(left.minY - stood.minY) <= 1 && abs(left.width - stood.width) <= 1
                      && abs(left.height - stood.height) <= 1, "a swipe let go half way leaves the pill at \(words(left)), it stood at \(words(stood))")
        say("PHONE CHANGE DONE \(look)")
    }

    /// The accessibility audit of a chat with the pill in the bar. Every finding is printed. One that reaches over the pill,
    /// Back, the ring or More fails; one without a place, or between them, has a mark of its own (NEAR), to be read. So has one
    /// on the thread's own words, which scroll under the glass there: known by the thread's labels, unless the pill says them too.
    func testOnAnIPhoneTheBarPassesTheAudit() throws {
        try openChat("phone-audit")
        try needPhone("phone-audit")
        defer { app.terminate() }
        let ids = ["chat.titlePill", "BackButton", "chat.context", "chat.more"]
        let frames = ids.compactMap { id in any(id).exists ? any(id).frame : nil }
        XCTAssertEqual(frames.count, ids.count, "NOT TESTED: phone-audit: a button of the bar is missing")
        let spoken = pill.label, thread = Set(app.scrollViews.staticTexts.allElementsBoundByIndex.map(\.label)).filter { !$0.isEmpty && !spoken.contains($0) }
        XCTAssertTrue(thread.contains { $0.contains("Have a great trip") }, "NOT TESTED: phone-audit: the thread's words can't be told from the bar's")
        let band = frames.reduce(CGRect.null) { $0.union($1) }
        var found = 0, near = 0, onTheBar: [String] = []
        try app.performAccessibilityAudit { issue in
            found += 1
            let element = issue.element, frame = element?.frame ?? .null
            let line = "\(issue.compactDescription) id '\(element?.identifier ?? "")' label '\(element?.label ?? "")' frame \(frame.isNull ? "none" : self.words(frame))"
            let under = (element?.identifier ?? "").isEmpty && thread.contains(element?.label ?? "")
            let bar = ids.contains(element?.identifier ?? "") || (!under && !frame.isEmpty && frames.contains { $0.intersects(frame) })
            let beside = !bar && (frame.isEmpty || band.intersects(frame))
            self.say("AUDIT \(self.look) \(bar ? "BAR" : beside ? "NEAR" : "other") | \(line)")
            if bar { onTheBar.append(line) }
            if beside { near += 1 }
            return true
        }
        say("AUDIT DONE \(look) | \(found) findings, \(onTheBar.count) on the bar, \(near) near it or without a place")
        XCTAssertTrue(onTheBar.isEmpty, "the audit has findings on the bar: \(onTheBar)")
    }

    /// Stills to set beside those of the bar with its title in the middle, so it asks nothing of the pill's place: a chat with a
    /// long name, the same scrolled toward older messages, a Bot Chat, and a bot at work.
    func testOnAnIPhonePictures() throws {
        try openChat("picture-long")
        try needPhone("picture")
        try rename("picture-long", to: "Disk cleanup on the log host")
        say("PICTURE long \(look) | pill \(words(pill.frame)) label '\(pill.label)'")
        still("picture-long")
        // The title in the middle says the chat's name first and never hides.
        let hides = pill.label.hasSuffix(", Disk cleanup on the log host"), mark = DuoTestHelpers.TitleMark(app, at: pill.frame)
        drag(190)
        // By its words in the picture: the accessibility tree keeps a hidden pill. The title in the middle has no face to tell it by.
        let seen = hides ? mark.flatMap { DuoTestHelpers.TitleMark.stands($0.part(app)) } : pill.exists
        XCTAssertNotNil(seen, "NOT TESTED: picture-scrolled: the picture doesn't tell whether the pill is there")
        let hidden = seen == false
        say("PICTURE scrolled \(look) | pill \(hidden ? "hidden" : "in sight")\(hides ? "" : ", the title in the middle")")
        sayTree("picture-scrolled")
        XCTAssertEqual(hidden, hides, "NOT TESTED: picture-scrolled: \(hides ? "the pill didn't hide" : "the title in the middle is gone")")
        still("picture-scrolled")
        app.terminate()

        try openChat("picture-botchat", named: "Bot Chat", last: "let you know when the backup")
        say("PICTURE botchat \(look) | pill \(words(pill.frame)) label '\(pill.label)'")
        still("picture-botchat")
        app.terminate()

        try openChat("picture-working")
        defer { app.terminate() }
        let field = try raiseKeyboard("picture-working"), rest = pill.label
        field.typeText("What should I pack for rain")
        any("composer.send").tap()
        try declinePrompt("picture-working")
        let end = Date().addingTimeInterval(30)
        while pill.exists, pill.label == rest, Date() < end { pause(0.2) }
        let label = pill.exists ? pill.label : ""
        still("picture-working")
        say("PICTURE working \(look) | label '\(label)' at rest '\(rest)'")
        XCTAssertTrue(!label.isEmpty && label != rest, "NOT TESTED: picture-working: no status was seen")
        say("PICTURES DONE \(look)")
    }

    /// Apple's bar keeps the pill's text smaller than an accessibility size. A long press is the Large Content Viewer's alone
    /// there all the same, and the menu's at the size just below, held at the same place: the control for the press.
    func testUprightTheLargestTextHasNoMenuOnThePill() throws {
        for (part, size, menu) in [("upright-menu", "UICTContentSizeCategoryXXXL", true), ("upright-viewer", "UICTContentSizeCategoryAccessibilityM", false)] {
            try openChat(part, extra: [Self.textSize, size])
            let window = app.windows.firstMatch.frame
            guard window.width >= 600, window.width < 700, window.height > window.width else {
                throw XCTSkip("NOT TESTED: \(part): the Duo isn't open upright (window \(Int(window.width))x\(Int(window.height)))")
            }
            guard pill.waitForExistence(timeout: 10) else { XCTFail("\(part): no pill in the bar"); app.terminate(); continue }
            self.window(at: place("middle", in: pill.frame)).press(forDuration: 1.2)
            let opened = app.buttons["Rename chat"].firstMatch.waitForExistence(timeout: 4)
            say("UPRIGHT \(part) \(look) | held at the middle of \(words(pill.frame)), menu \(opened ? "yes" : "no")")
            DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-\(look)", app: app, includeAllScreens: true)
            if menu, !opened { throw XCTSkip("NOT TESTED: \(part): the press opens no menu here either") }
            XCTAssertEqual(opened, menu, "\(part): the menu opens under the Large Content Viewer")
            app.terminate()
        }
        say("UPRIGHT VIEWER DONE \(look)")
    }

    /// A Bot Chat's pill has the bot's name alone, so it is narrower than the least pill with two lines, and as tall. Both names
    /// are still spoken: the chat's says which chat this is.
    func testABotChatsPillHasTheBotsNameAlone() throws {
        try openChat("botchat", named: "Bot Chat", last: "let you know when the backup")
        defer { app.terminate() }
        let label = pill.label, frame = pill.frame
        say("BOTCHAT \(look) | label '\(label)' pill \(words(frame))")
        XCTAssertTrue(label.hasPrefix(Self.spokenPrefix) && label.hasSuffix(", Bot Chat"), "the pill doesn't say the bot, then its Bot Chat: '\(label)'")
        XCTAssertLessThan(frame.width, 50 + 120 + 14, "the pill has room for a second line")
        let height = restHeight
        XCTAssertEqual(frame.height, height, accuracy: 1, "the pill isn't \(Int(height)) pt tall")
        still("botchat")
        app.terminate()

        // One line or two is as tall at the default text size. Two sizes up two lines are taller, one still isn't: the
        // packing chat's pill shows that first. With "Chat header shows: Chat title", which counts for the packing chat only.
        var tall: [CGFloat] = [], said: [String] = []
        for (part, name, last) in [("two-lines", "Packing list", "Have a great trip"), ("botchat-large", "Bot Chat", "let you know when the backup")] {
            try openChat(part, named: name, last: last, extra: [Self.textSize, "UICTContentSizeCategoryXXL", "-chatHeaderShowsTitle", "YES"])
            tall.append(pill.frame.height)
            said.append(pill.label)
            say("BOTCHAT LINES \(part) \(look) | pill \(words(pill.frame)) label '\(pill.label)'")
            still(part)
            app.terminate()
        }
        XCTAssertGreaterThan(tall[0], height + 3, "NOT TESTED: two lines are no taller than one at this text size")
        XCTAssertEqual(tall[1], height, accuracy: 1, "a second line stands in the Bot Chat's pill")
        XCTAssertTrue(said[0].hasPrefix(Self.spokenPrefix + Self.title), "NOT TESTED: the setting isn't on: '\(said[0])'")
        XCTAssertEqual(said[1], label, "the setting changes what a Bot Chat's pill says")
        say("BOTCHAT DONE \(look)")
    }

    /// While a reply runs the pill is as wide as at rest, with the packing chat's long name and with a short one, where the
    /// pill is as narrow as a pill with two lines gets.
    func testThePillsWidthWhileAReplyRuns() throws {
        try answerThePrompt("asks")
        for (part, name) in [("width", nil), ("width-short", "Rain")] { try watchTheWidth(part, name: name) }
        say("WIDTH DONE \(look)")
    }

    /// iOS asks about notifications on a fresh install's first message, over the first statuses of its reply. Asked and
    /// declined here, in a launch of its own, before a reply that is watched.
    private func answerThePrompt(_ part: String) throws {
        try openChat(part)
        defer { app.terminate() }
        let field = try raiseKeyboard(part)
        field.typeText("Thanks")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): no Send") }
        send.tap()
        try declinePrompt(part)
    }

    /// Renames the open chat from the pill's menu.
    private func rename(_ part: String, to name: String) throws {
        window(at: place("middle", in: pill.frame)).press(forDuration: 1.2)
        let item = app.buttons["Rename chat"].firstMatch
        guard item.waitForExistence(timeout: 5) else { throw XCTSkip("NOT TESTED: \(part): the pill's menu didn't open") }
        item.tap()
        let field = any("rename.name")
        guard field.waitForExistence(timeout: 10), app.keyboards.firstMatch.waitForExistence(timeout: 10) else {
            throw XCTSkip("NOT TESTED: \(part): no field to rename the chat in")
        }
        pause(1)
        // The old name is selected as the field opens, so typing replaces it.
        field.typeText(name)
        app.buttons["Save"].firstMatch.tap()
        // A title in the middle of the bar has the chat's name first.
        let renamed = expectation(for: NSPredicate(format: "label ENDSWITH %@ OR label BEGINSWITH %@", ", \(name)", Self.spokenPrefix + name + ","), evaluatedWith: pill)
        guard XCTWaiter().wait(for: [renamed], timeout: 10) == .completed else {
            throw XCTSkip("NOT TESTED: \(part): the chat isn't named \(name): '\(pill.exists ? pill.label : "no pill")'")
        }
        pause(1)
    }

    /// A still for each new label, up to eight, so it is seen with the chat's name, a short status and a longer one.
    private func watchTheWidth(_ part: String, name: String?) throws {
        try openChat(part)
        defer { app.terminate() }
        if let name { try rename(part, to: name) }
        let field = try raiseKeyboard(part)
        field.typeText("What should I pack for rain")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: \(part): no Send") }
        let rest = pill.label
        var seen: [(label: String, width: CGFloat)] = [(rest, pill.frame.width)]
        // The words of a pill with two lines are at least 120 pt wide.
        if name != nil { XCTAssertLessThan(seen[0].width, 6 + 36 + 8 + 120 + 14 + 6, "NOT TESTED: \(part): the names are wider than the least pill") }
        still("\(part)-0")
        send.tap()
        let end = Date().addingTimeInterval(60)
        while Date() < end, seen.count <= 8 {
            pause(0.15)
            if promptUp { try declinePrompt(part) }
            // The label and the frame from one read, so they belong together.
            guard let now = try? pill.snapshot() else { continue }
            if now.label != seen[seen.count - 1].label {
                seen.append((now.label, now.frame.width))
                still("\(part)-\(seen.count - 1)")
            }
            if seen.count > 1, now.label == rest { break }
        }
        // The last still above is taken as the label changes, with the face still on its way back. This one shows it back.
        pause(3)
        if promptUp { try declinePrompt(part) }
        let after = pill.label
        still("\(part)-end")
        say("WIDTH END \(part) \(look) | '\(after)'")
        XCTAssertEqual(after, rest, "NOT TESTED: \(part): the pill isn't at rest 3 s after the reply's last label")
        for (i, one) in seen.enumerated() { say("WIDTH \(part) \(look) \(i) | \(String(format: "%.1f", one.width)) pt '\(one.label)'") }
        let widths = seen.map(\.width)
        let narrow = widths.min() ?? 0, wide = widths.max() ?? 0
        say("WIDTH RANGE \(part) \(look) | narrowest \(String(format: "%.1f", narrow)) widest \(String(format: "%.1f", wide)) labels \(seen.count)")
        XCTAssertGreaterThan(Set(seen.map(\.label)).count, 2, "NOT TESTED: \(part): fewer than two statuses were seen")
        XCTAssertGreaterThanOrEqual(narrow, seen[0].width - 0.5, "\(part): the pill gets narrower than at rest while a reply runs")
        XCTAssertLessThanOrEqual(wide, seen[0].width + 0.5, "\(part): the pill gets wider than at rest while a reply runs")
    }

    /// While the bot waits for an approval its face has a "!": the still shows whether it covers the name. The pill says so,
    /// after both names, and a long press still opens its menu.
    func testTheFaceWaitingAndTheLongPress() throws {
        try openChat("waiting")
        defer { app.terminate() }
        let field = try raiseKeyboard("waiting")
        field.typeText("Please clean up some disk space")
        let send = any("composer.send")
        guard send.waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: waiting: no Send") }
        send.tap()
        guard app.buttons["Allow once"].firstMatch.waitForExistence(timeout: 60) else {
            throw XCTSkip("NOT TESTED: waiting: the demo didn't ask for an approval")
        }
        try declinePrompt("waiting")
        pause(1.5)
        let label = pill.label
        say("WAITING \(look) | label '\(label)' pill \(words(pill.frame))")
        XCTAssertTrue(label.hasPrefix(Self.spokenPrefix) && label.hasSuffix(", \(Self.title), Waiting for you"),
                      "the pill doesn't say both names, then that a card waits: '\(label)'")
        still("waiting")
        let mark = DuoTestHelpers.TitleMark(app, at: pill.frame)
        let asked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Your logs folder'")).firstMatch
        hold("waiting", thread: asked)

        // The card keeps the pill in sight on the way to older messages, which hides it otherwise.
        let before = asked.exists ? asked.frame.minY : 0
        drag(120)
        let moved = asked.exists ? asked.frame.minY - before : .infinity
        let stays = mark.flatMap { DuoTestHelpers.TitleMark.stands($0.part(app)) }
        say("WAITING SCROLLED \(look) | thread down \(String(format: "%.1f", moved)) pill \(stays.map { "\($0)" } ?? "unclear")")
        XCTAssertGreaterThan(moved, 40, "NOT TESTED: waiting: the thread didn't scroll")
        guard let stays else { return XCTFail("NOT TESTED: waiting: the picture doesn't tell whether the pill is there") }
        XCTAssertTrue(stays, "the pill hides while the bot waits for an answer")
        say("WAITING DONE \(look)")
    }

    // MARK: Where a hidden pill stood

    /// Whether the pill stands in Apple's own bar: on an iPhone, and with the Duo open upright. Else it's beside the Duo's strip.
    private var inTheBar: Bool {
        let window = app.windows.firstMatch.frame
        return onPhone || (window.width >= 600 && window.width < 700 && window.height > window.width)
    }

    /// Where the thread stands: by the app's readout, and by the first words in view under the pill's place.
    private struct Spot {
        var start: Int, end: Int, words: String, y: CGFloat
        var said: String { "start \(start) end \(end), first in view '\(words)' at \(String(format: "%.1f", y))" }
    }

    private func spot(under bar: CGRect) -> Spot? {
        func texts(_ e: XCUIElementSnapshot) -> [XCUIElementSnapshot] { (e.elementType == .staticText ? [e] : []) + e.children.flatMap { texts($0) } }
        let dock = any("chat.dock").frame
        guard let now = probe(), let all = try? app.snapshot() else { return nil }
        let first = texts(all).filter {
            $0.identifier != "debug.thread" && $0.label.count > 3 && $0.frame.minY >= bar.maxY && $0.frame.maxY <= dock.minY
                && $0.frame.midX > dock.minX && $0.frame.midX < dock.maxX
        }.min { $0.frame.minY < $1.frame.minY }
        return first.map { Spot(start: now.start, end: now.end, words: String($0.label.prefix(30)), y: $0.frame.minY) }
    }

    /// The packing chat with its pill scrolled out of sight and the thread some way from both ends. Whether the pill is gone is read off
    /// the picture, by its words at their old place: the accessibility tree can still have it.
    private func openWithThePillAway(_ part: String, inTheBar wanted: Bool? = nil, extra: [String] = []) throws -> (stood: CGRect, mark: DuoTestHelpers.TitleMark, before: Spot) {
        try openChat(part, extra: ["-vory-thread-probe"] + extra)
        if let wanted, wanted != inTheBar { throw XCTSkip("NOT TESTED: \(part): the pill \(wanted ? "isn't" : "is") in Apple's bar here") }
        let stood = pill.frame
        guard let mark = DuoTestHelpers.TitleMark(app, at: stood) else { throw XCTSkip("NOT TESTED: \(part): the pill's words can't be told in the picture") }
        // Open upright the packing chat has some 155 pt to scroll: room for a drag of 60 and for the way back.
        drag(70)
        let seen = mark.part(app), now = spot(under: stood)
        say("PLACE \(part) \(look) before | pill stood \(words(stood)), \(share(seen)) of its words there | \(now?.said ?? "unread")")
        DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-before-\(look)", app: app, includeAllScreens: true)
        guard DuoTestHelpers.TitleMark.stands(seen) == false else { throw XCTSkip("NOT TESTED: \(part): the pill isn't out of sight") }
        guard let now, now.start >= 40, now.end >= 40 else { throw XCTSkip("NOT TESTED: \(part): the thread stands too near an end") }
        return (stood, mark, now)
    }

    private func share(_ part: Double?) -> String { part.map { String(format: "%.2f", $0) } ?? "unread" }

    /// One tap in the middle of the pill's old place, with everything read again and printed before it's judged.
    private func tapThePlace(_ part: String, _ stood: CGRect, _ mark: DuoTestHelpers.TitleMark) -> (now: Spot, pill: Bool, opened: Bool)? {
        window(at: CGPoint(x: stood.midX, y: stood.midY)).tap()
        let opened = app.buttons["Close"].firstMatch.waitForExistence(timeout: 2), seen = mark.part(app), now = spot(under: stood)
        say("PLACE \(part) \(look) after | \(share(seen)) of the pill's words there | \(now?.said ?? "unread") | \(opened ? "Bot info opened" : "nothing opened")")
        DuoTestHelpers.capturePicture(self, name: "titlepill-\(part)-after-\(look)", app: app, includeAllScreens: true)
        guard let now, let stands = DuoTestHelpers.TitleMark.stands(seen) else { return nil }
        return (now, stands, opened)
    }

    private func checkItStayed(_ part: String, _ before: Spot, _ after: Spot) {
        XCTAssertTrue(abs(after.start - before.start) <= 1 && abs(after.end - before.end) <= 1,
                      "\(part): the tap moved the thread, from start \(before.start) end \(before.end) to start \(after.start) end \(after.end)")
        XCTAssertTrue(after.words == before.words && abs(after.y - before.y) <= 1,
                      "\(part): '\(before.words)' at \(before.y) was first in view, now it's '\(after.words)' at \(after.y)")
    }

    /// In Apple's bar a tap where the hidden pill stood brings the pill back and leaves the thread where it is. Left to the system that tap
    /// sends the thread to its start. A second tap, on the pill now, opens Bot info.
    func testInTheBarATapWhereTheHiddenPillStoodBringsItBack() throws {
        defer { app?.terminate() }
        let (stood, mark, before) = try openWithThePillAway("bar-tap", inTheBar: true)
        guard let after = tapThePlace("bar-tap", stood, mark) else { return XCTFail("NOT TESTED: bar-tap: the thread's place or the picture can't be read after the tap") }
        XCTAssertFalse(after.opened, "bar-tap: a tap where the hidden pill stood opens Bot info")
        checkItStayed("bar-tap", before, after.now)
        XCTAssertTrue(after.pill, "bar-tap: the pill doesn't come back")
        guard after.pill, !after.opened else { return }
        window(at: CGPoint(x: stood.midX, y: stood.midY)).tap()
        let opens = app.buttons["Close"].firstMatch.waitForExistence(timeout: 10)
        say("PLACE bar-tap \(look) again | \(opens ? "Bot info opened" : "nothing opened")")
        XCTAssertTrue(opens, "bar-tap: a tap on the pill that came back doesn't open Bot info")
        say("PLACE BAR TAP DONE \(look)")
    }

    /// Beside the Duo's strip nothing of the app's stands where the hidden pill stood, so what lies there can be pressed. A tap there leaves
    /// the pill out of sight and the thread where it is.
    func testBesideTheStripATapWhereTheHiddenPillStoodLeavesItAway() throws {
        defer { app?.terminate() }
        let (stood, mark, before) = try openWithThePillAway("strip-tap", inTheBar: false)
        guard let after = tapThePlace("strip-tap", stood, mark) else { return XCTFail("NOT TESTED: strip-tap: the thread's place or the picture can't be read after the tap") }
        XCTAssertFalse(after.opened, "strip-tap: a tap where the hidden pill stood opens Bot info")
        checkItStayed("strip-tap", before, after.now)
        XCTAssertFalse(after.pill, "strip-tap: a tap on the thread brings the pill back")
        say("PLACE STRIP TAP DONE \(look)")
    }

    /// Out of sight the pill isn't among what VoiceOver would stop on. Back in sight it's there again, once and at its old place.
    func testAHiddenPillIsNoStopForVoiceOver() throws {
        defer { app?.terminate() }
        let (stood, mark, _) = try openWithThePillAway("stops", extra: ["-vory-ax-oracle"])
        func read() -> (pill: [CGRect], all: Int) {
            let all = DuoTestHelpers.voiceOverStops(app)
            return (all.filter { $0.label.hasPrefix(Self.spokenPrefix) }.map(\.frame), all.count)
        }
        // The walk can be a moment behind the picture.
        let end = Date().addingTimeInterval(3)
        var away = read()
        while !away.pill.isEmpty, Date() < end { pause(0.5); away = read() }
        drag(-40)
        let seen = mark.part(app), back = read()
        say("PLACE stops \(look) | away: \(away.pill.count) of \(away.all) stops \(away.pill.map(words)) | back: \(share(seen)) of its words, \(back.pill.count) of \(back.all) stops \(back.pill.map(words))")
        guard away.all > 0, DuoTestHelpers.TitleMark.stands(seen) == true else { return XCTFail("NOT TESTED: stops: nothing was read, or the pill didn't come back into sight") }
        XCTAssertEqual(away.pill.count, 0, "stops: out of sight the pill is still a stop, at \(away.pill.map(words))")
        XCTAssertEqual(back.pill.count, 1, "stops: back in sight the pill is a stop \(back.pill.count) times")
        if let now = back.pill.first {
            XCTAssertTrue(abs(now.minX - stood.minX) <= 1 && abs(now.minY - stood.minY) <= 1, "stops: back in sight the pill is at \(words(now)), it stood at \(words(stood))")
        }
        say("PLACE STOPS DONE \(look)")
    }

    /// In Apple's bar a drag that begins where the hidden pill stood. How far the thread goes with it is printed, to be held against a build
    /// from before something of the app's stood there.
    func testInTheBarADragFromWhereTheHiddenPillStood() throws {
        defer { app?.terminate() }
        let (stood, _, before) = try openWithThePillAway("bar-drag", inTheBar: true)
        window(at: CGPoint(x: stood.midX, y: stood.midY)).press(forDuration: 0.05, thenDragTo: window(at: CGPoint(x: stood.midX, y: stood.midY + 60)),
                                                               withVelocity: .slow, thenHoldForDuration: 0.5)
        pause(1)
        guard let after = spot(under: stood) else { return XCTFail("NOT TESTED: bar-drag: the thread's place can't be read after the drag") }
        say("PLACE bar-drag \(look) after | \(after.said)")
        say("PLACE BAR DRAG \(look) moved \(before.start - after.start) of 60")
        say("PLACE BAR DRAG DONE \(look)")
    }

    /// The bar with its pill out of sight passes the audit: nothing is found on the pill, or at its old place but the thread's own words.
    func testInTheBarAHiddenPillPassesTheAudit() throws {
        defer { app?.terminate() }
        let (stood, _, _) = try openWithThePillAway("bar-audit", inTheBar: true)
        let thread = Set(app.scrollViews.staticTexts.allElementsBoundByIndex.map(\.label)).filter { !$0.isEmpty }
        // The thread's own button, only 15 points tall wherever it stands (#482).
        func isShowReasoning(_ what: String, _ label: String, _ frame: CGRect) -> Bool {
            guard what == "Hit area is too small", label == "Show reasoning" else { return false }
            return app.scrollViews.buttons.matching(NSPredicate(format: "label == 'Show reasoning'")).allElementsBoundByIndex.contains { words($0.frame) == words(frame) }
        }
        var found = 0, onThePill: [String] = []
        try app.performAccessibilityAudit { issue in
            found += 1
            let element = issue.element, frame = element?.frame ?? .null, id = element?.identifier ?? "", label = element?.label ?? ""
            let line = "\(issue.compactDescription) id '\(id)' label '\(label)' frame \(frame.isNull ? "none" : self.words(frame))"
            let its = id == "chat.titlePill" || (id.isEmpty && !frame.isEmpty && stood.intersects(frame) && !thread.contains(label) && !isShowReasoning(issue.compactDescription, label, frame))
            self.say("PLACE bar-audit \(self.look) \(its ? "PILL" : "other") | \(line)")
            if its { onThePill.append(line) }
            return true
        }
        guard found > 0 else { throw XCTSkip("NOT TESTED: bar-audit: the audit found nothing at all, so nothing shows that it looked") }
        XCTAssertEqual(onThePill, [], "bar-audit: the audit found something where the hidden pill stood")
        say("PLACE BAR AUDIT DONE \(look) | \(found) findings, \(onThePill.count) where the pill stood")
    }
}
