import XCTest

/// A bot's face is tapped through what it sits in (#339): it has no gesture
/// of its own, so a tap on it does what a tap on its card or pill does, and the face reacts. On a
/// Bots card a tap on the face opens the bot; in a chat a tap on the face seated over the pill (its
/// top, its middle) opens Bot info, as the pill does. Before, the face's own tap took the touch:
/// neither opened.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set. HERMES_E2E_BUNDLE=com.vorantx.vory.demo
/// drives the demo copy.
@MainActor
final class FaceTapUITests: XCTestCase {
    private var app: XCUIApplication!

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    private func launch(url: String, token: String, tab: String) {
        let args = ["-companionPromptShown", "YES", "-launchTab", tab, "-colorSchemePreference", "light", "-chat.showBots", "YES"]
            + (ProcessInfo.processInfo.environment["HERMES_E2E_ARGS"] ?? "").split(separator: " ").map(String.init)
        if let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            app = XCUIApplication()
            app.launchArguments = args
        }
        app.launch()
        let w = app.windows.firstMatch.frame
        print("POSE FaceTapUITests window \(Int(w.width))x\(Int(w.height))")
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    /// Bots: a tap on a row's face opens the bot, as a tap on its name does. The mock's Hermes is too old for a Bot Chat, so that's its page.
    func testACardsFaceOpensTheBot() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "bots")
        // The row; the face is the 44 pt square at its leading edge, after the dot's place.
        let card = any("bots.row.work")
        XCTAssertTrue(card.waitForExistence(timeout: 30), "no work card on Bots")
        pause(2)
        let f = card.frame
        print("FACE-TAP card \(f)")
        at(f.minX + 38, f.midY).tap(); pause(1.5); shot("card-face-tap")
        XCTAssertNotNil(app.appBack(ids: ["page.back", "BackButton"], timeout: 5), "a tap on the row's face did not open the bot")
        // Deeper and back (the bot page lands again with no new tap: nothing replays there).
        let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Profile'")).firstMatch
        if profile.waitForExistence(timeout: 5) {
            print("FACE-TAP-AT profile push"); profile.tap(); pause(1.5)
            print("FACE-TAP-AT profile pop"); try XCTUnwrap(app.appBack(ids: ["page.back", "BackButton"])).tap(); pause(2)
        }
        print("FACE-TAP-AT bot page pop"); try XCTUnwrap(app.appBack(ids: ["page.back", "BackButton"])).tap(); pause(1.5)
        // The row's name still opens it too. (Read again: back on Bots the search field may have
        // folded away and the cards moved up.)
        let g = card.frame
        print("FACE-TAP card after Back \(g)")
        at(g.minX + 92, g.minY + 12).tap(); pause(1.5)
        XCTAssertNotNil(app.appBack(ids: ["page.back", "BackButton"], timeout: 5), "a tap on the row's name did not open the bot")
    }

    /// A chat: tapping the face and the title opens Bot info. Under stock bars the face sits inline at the
    /// leading edge of `chat.titlePill`; under custom bars it floats above the pill.
    func testTheChatsFaceOpensBotInfo() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        let customTargets: [(String, CGFloat, CGFloat)] = [("face-top", 0.5, -28.0), ("face-middle", 0.5, -14.0), ("pill", 0.5, 0.0)]
        let stockTargets: [(String, CGFloat, CGFloat)] = [("face-inline", 0.12, 0.0), ("pill", 0.5, 0.0)]
        var targets: [(String, CGFloat, CGFloat)] = []
        var index = 0
        repeat {
            if app != nil { app.terminate() }
            launch(url: url, token: token, tab: "chats")
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 40), "no chat rows")
            pause(1.5)
            row.tap()
            XCTAssertTrue(any("chat.dock").waitForExistence(timeout: 20), "the chat did not open")
            pause(2)
            if targets.isEmpty { targets = app.hasStockBars ? stockTargets : customTargets }
            let (name, fx, dy) = targets[index]
            let pill = any("chat.titlePill")
            XCTAssertTrue(pill.exists, "no pill")
            let p = pill.frame
            let x = p.minX + p.width * fx
            let y = dy == 0 ? p.midY : p.minY + dy
            at(x, y).tap(); pause(1.5); shot("tap-\(name)")
            print("FACE-TAP \(name) at (\(Int(x)), \(Int(y))) pill \(p): Bot info \(app.buttons["Close"].exists)")
            XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 3), "a tap on the chat's \(name) did not open Bot info")
            // Closed again (the chat's face has nothing left to replay).
            print("FACE-TAP-AT close \(name)"); app.buttons["Close"].tap(); pause(1.5)
            index += 1
        } while index < targets.count
    }
}
