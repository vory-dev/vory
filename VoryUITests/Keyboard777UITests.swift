import XCTest

/// #777: the message bar and the thread against the on-screen keyboard as it opens and closes in a chat, many times over,
/// for a recording read frame by frame from outside the test (a simctl recording of the simulator). Each open is a tap on
/// the bar at rest (the pill). Each close is a tap in the thread beside a message of the person's own (#350) or a slow
/// swipe down over the thread (the interactive dismiss), one after the other.
///
/// One line per step, "K777 <cycle> <step> ... t=<wall time>", with the dock's and the keyboard's frames with the
/// keyboard up and with it down, so each still can be timed and the bar's place read against the keyboard's in every
/// frame. How the bar moves is read from the recording, not here. The test asserts only that each open brought the
/// software keyboard and each close took it away; a close that didn't is printed and done again by a tap.
///
/// The demo; skips without HERMES_E2E_BUNDLE, and without a software keyboard (a hardware keyboard attached). The
/// number of cycles is K777_CYCLES (20 by default); the look is light. K777_ORIENT (portrait, portraitUpsideDown,
/// landscapeLeft or landscapeRight) turns the device for the run and back to portrait after it; unset, the device is
/// left as it is.
@MainActor
final class Keyboard777UITests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    private func say(_ s: String) { print("K777 \(s) t=\(String(format: "%.3f", Date().timeIntervalSince1970))") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func f(_ r: CGRect) -> String { String(format: "(%.1f,%.1f,%.1f,%.1f)", r.minX, r.minY, r.width, r.height) }
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private var keyboardUp: Bool { app.keyboards.count > 0 }
    private var keyboardFrame: String {
        let k = app.keyboards.firstMatch
        return keyboardUp && k.exists ? f(k.frame) : "-"
    }

    /// Waits up to `s` seconds for the keyboard to be up (`up`) or gone.
    private func waitKeyboard(_ up: Bool, _ s: Double) -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            if keyboardUp == up { return true }
            pause(0.1)
        }
        return keyboardUp == up
    }

    private func launch() throws {
        guard let bundle = env["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("NOT TESTED: HERMES_E2E_BUNDLE not set") }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "chats", "-restore.openChat", "none",
                               "-colorSchemePreference", "light"]
        app.launch()
    }

    /// The demo's first chat, opened by its row, with the bar at rest.
    private func openChat() throws {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else { say("VOID SETUP: no demo chat row"); throw XCTSkip("NOT TESTED: no demo chat row") }
        row.tap()
        guard el("composer.pill").waitForExistence(timeout: 20) else { say("VOID SETUP: no bar at rest"); throw XCTSkip("NOT TESTED: no bar at rest") }
        pause(1.5)
        say("SETUP window \(f(app.windows.firstMatch.frame)) dock \(f(el("chat.dock").frame))")
    }

    /// The thread's band above the dock, where a tap or a swipe reaches the thread: from `bandTop` below the window's top,
    /// clear of the top bar's row on a phone and on the Duo, to the dock. Not from the header element's frame: on the
    /// closed Duo it takes in the strip's Back and More, down past the dock's top with the keyboard up.
    private let bandTop: CGFloat = 140

    /// Closes the keyboard by a tap in the thread, beside the lowest message of the person's own in the band; with none
    /// there, at the thread's leading margin 40 pt above the dock.
    private func closeByTap(_ cycle: Int) {
        let dock = el("chat.dock").frame, win = app.windows.firstMatch.frame
        let top = win.minY + bandTop, bottom = dock.minY - 8
        let rows = app.descendants(matching: .any).matching(identifier: "thread.row.user").allElementsBoundByIndex
        let point: CGPoint
        if let row = rows.last(where: { $0.frame.midY > top && $0.frame.midY < bottom && $0.frame.width > 64 }) {
            point = CGPoint(x: row.frame.minX + 8, y: row.frame.midY)
        } else {
            point = CGPoint(x: win.minX + 12, y: max(top, dock.minY - 40))
        }
        say("\(cycle) close tap at (\(Int(point.x)),\(Int(point.y)))")
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x - win.minX, dy: point.y - win.minY)).tap()
    }

    /// Closes the keyboard by a slow swipe down over the thread, from the band to the window's foot, through the keyboard
    /// (the thread dismisses it interactively).
    private func closeBySwipe(_ cycle: Int) {
        let dock = el("chat.dock").frame, win = app.windows.firstMatch.frame
        let from = CGPoint(x: win.midX, y: max(win.minY + bandTop, dock.minY - 120)), to = CGPoint(x: win.midX, y: win.maxY - 12)
        say("\(cycle) close swipe from (\(Int(from.x)),\(Int(from.y))) to (\(Int(to.x)),\(Int(to.y)))")
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: from.x - win.minX, dy: from.y - win.minY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x - win.minX, dy: to.y - win.minY)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// An orientation by its name, as K777_ORIENT gives it; nil for none or any other word.
    static func orientation(_ name: String?) -> UIDeviceOrientation? {
        switch name {
        case "portrait": .portrait
        case "portraitUpsideDown": .portraitUpsideDown
        case "landscapeLeft": .landscapeLeft
        case "landscapeRight": .landscapeRight
        default: nil
        }
    }

    func testKeyboardOpensAndClosesInAChat() throws {
        // As TabDragHitch796UITests turns it: set for the run, set back when the test ends, however it ends.
        let turned = Self.orientation(env["K777_ORIENT"])
        if let turned { XCUIDevice.shared.orientation = turned; pause(2.5) }
        defer { if turned != nil { XCUIDevice.shared.orientation = .portrait } }
        say("ORIENT \(env["K777_ORIENT"] ?? "as found")")
        try launch()
        try openChat()
        let cycles = Int(env["K777_CYCLES"] ?? "") ?? 20
        var redone = 0
        for cycle in 1...cycles {
            say("\(cycle) open tap")
            el("composer.pill").tap()
            guard waitKeyboard(true, 5) else {
                say("VOID \(cycle): no software keyboard after the tap (a hardware keyboard attached?)")
                throw XCTSkip("NOT TESTED: no software keyboard")
            }
            pause(1.2)
            let header = app.chatHeaderFrame(timeout: 2)
            XCTAssertNotNil(header, "cycle \(cycle): chat header frame missing")
            say("\(cycle) up dock \(f(el("chat.dock").frame)) keyboard \(keyboardFrame) header \(header.map { f($0) } ?? "-")")
            if cycle % 2 == 1 { closeByTap(cycle) } else { closeBySwipe(cycle) }
            if !waitKeyboard(false, 5) {
                redone += 1
                say("\(cycle) the close left the keyboard up: closed again by a tap")
                closeByTap(cycle)
                XCTAssertTrue(waitKeyboard(false, 5), "cycle \(cycle): the keyboard didn't close")
            }
            pause(1.2)
            say("\(cycle) down dock \(f(el("chat.dock").frame)) keyboard \(keyboardFrame)")
            XCTAssertTrue(el("composer.pill").waitForExistence(timeout: 5), "cycle \(cycle): the bar isn't back at rest")
        }
        say("DONE cycles \(cycles), closes done again by a tap \(redone)")
    }
}
