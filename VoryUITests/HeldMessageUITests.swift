import XCTest

/// A message with a file, sent into a chat the gateway has let go (#988): it stands in the Queued strip while the chat is
/// attached again, and then it goes, once. The picture is of the strip, on a closed iPhone Duo.
///
/// Over the mock gateway: the chat is let go with `/mock/reclaim`, and `/mock/fault?mode=slow-resume` answers the attach late,
/// as a slow link would. The app itself waits for nothing. The PDF is staged as the chat opens (`-vory-test-stage`), since the
/// system's file picker can't be driven. Every line begins with "HELD-FILE". A step on the way that doesn't come about is
/// "NOT TESTED". Skipped unless HERMES_E2E_URL, HERMES_E2E_TOKEN and HERMES_E2E_BUNDLE are set.
@MainActor
final class HeldMessageUITests: XCTestCase {
    private static let chat = (title: "Disk cleanup", id: "20260921_154212_a1b2c3")
    private static let file = "report.pdf", words = "short link with the report"
    /// How late the attach is answered.
    private static let late = 12
    private var app: XCUIApplication!
    private var base = ""

    private final class Answer: @unchecked Sendable { var json: [String: Any]? }
    private func say(_ what: String) { print("HELD-FILE \(what)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func untested(_ why: String) -> XCTSkip {
        DuoTestHelpers.capturePicture(self, name: "held-file-not-tested", app: app)
        return XCTSkip("NOT TESTED: \(why)")
    }

    /// What the mock answers; nil for any answer but a 200.
    @discardableResult private func ask(_ path: String) -> [String: Any]? {
        guard let url = URL(string: base + path) else { return nil }
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 {
                answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.json
    }

    private var pencil: XCUIElement { app.buttons.matching(identifier: "queue.edit").firstMatch }
    /// The thread's own rows with the words, never the strip's.
    private var rowsInTheThread: Int {
        app.descendants(matching: .any).matching(identifier: "thread.row.user").allElementsBoundByIndex
            .filter { $0.exists && $0.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", Self.words)).count > 0 }.count
    }

    func testAFileSentIntoAChatTheGatewayLetGoStandsInTheStrip() throws {
        continueAfterFailure = true
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        base = url
        let look = e["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", look, "-vory-test-stage", Self.file]
        app.launch()
        defer { app.terminate() }
        guard app.appTab("chats", title: "Chats", timeout: 40) != nil else { throw untested("no tab bar") }
        let window = app.windows.firstMatch.frame
        say("POSE window \(Int(window.width.rounded()))x\(Int(window.height.rounded()))")
        guard window.width < 550, window.height > window.width else { throw untested("this isn't a closed Duo") }
        pause(2)

        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.')", Self.chat.title))
        guard let row = rows.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else { throw untested("no row with '\(Self.chat.title)'") }
        row.tap()
        guard app.buttons["PDF: \(Self.file)"].firstMatch.waitForExistence(timeout: 20) else { throw untested("the PDF wasn't staged") }
        let box = app.focusComposer(timeout: 30)
        guard box.waitForExistence(timeout: 10) else { throw untested("no reply bar") }
        box.tap()
        box.typeText(Self.words)
        guard (box.value as? String) == Self.words else { throw untested("the box took '\((box.value as? String) ?? "")'") }

        // Let go, with nothing running in it. The app says so in a banner: from then on its live id is over.
        guard ask("/mock/fault?mode=slow-resume&count=\(Self.late)") != nil else { throw untested("the mock didn't take the late attach") }
        addTeardownBlock { @MainActor in self.ask("/mock/fault?mode=none") }
        let gone = ask("/mock/reclaim?session=\(Self.chat.id)")?["reclaimed"] as? [String] ?? []
        guard gone.contains(Self.chat.id) else { throw untested("the mock let go \(gone), not this chat: a reply may run in it") }
        let banner = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'The gateway reclaimed this session'")).firstMatch
        guard banner.waitForExistence(timeout: 10) else { throw untested("the app doesn't say that the chat was let go") }

        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        guard send.waitForExistence(timeout: 5) else { throw untested("no Send") }
        // Where it stands over the settled keyboard: its frame the same twice.
        var at = CGRect.null
        for _ in 0..<15 {
            let f = send.frame
            if f == at { break }
            at = f; pause(0.2)
        }
        send.tap()
        let sent = Date()
        func since() -> String { String(format: "%.1f", Date().timeIntervalSince(sent)) }

        // In sight while the attach is out: the words with their file.
        guard pencil.waitForExistence(timeout: Double(Self.late) - 2) else {
            say("NO STRIP \(look) | none in \(since()) s, rows in the thread \(rowsInTheThread)")
            DuoTestHelpers.capturePicture(self, name: "held-file-no-strip-\(look)", app: app)
            return XCTFail("NOT TESTED: no strip after the send, though the attach is answered \(Self.late) s late")
        }
        let seen = since()
        pause(0.8)
        DuoTestHelpers.capturePicture(self, name: "held-file-strip-\(look)", app: app)
        let shot = since(), still = pencil.exists
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS '1 file'", Self.words)).firstMatch
        let label = text.exists ? text.label : "none", early = rowsInTheThread
        say("STRIP \(look) | seen after \(seen) s, picture by \(shot) s, still there \(still), row '\(label)', rows in the thread \(early)")
        XCTAssertTrue(still, "NOT TESTED: the strip went while the picture was taken")
        XCTAssertTrue(text.exists, "the strip doesn't show the words with their file")
        XCTAssertEqual(early, 0, "the message stands in the thread before it went")

        // Attached again, it goes, once.
        let left = pencil.waitForNonExistence(timeout: Double(Self.late) + 15), went = since()
        let end = Date().addingTimeInterval(10)
        while rowsInTheThread == 0, Date() < end { pause(0.3) }
        pause(2)
        let count = rowsInTheThread
        say("WENT \(look) | strip gone \(left) after \(went) s, rows in the thread \(count)")
        DuoTestHelpers.capturePicture(self, name: "held-file-went-\(look)", app: app)
        XCTAssertTrue(left, "the message still waits in the strip after the chat was attached")
        XCTAssertEqual(count, 1, "the message isn't in the thread once")
        say("DONE \(look)")
    }
}
