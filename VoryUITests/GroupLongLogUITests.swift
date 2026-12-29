import XCTest

/// A group chat longer than one page of its log (#1073): the gateway gives 200 events at a time, oldest first, and the page
/// went on from the newest number, so the messages between never showed. The mock makes a group with 230 numbered messages.
/// Nothing is sent.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set (a mock with `events` for its rooms, r10 or newer).
@MainActor
final class GroupLongLogUITests: XCTestCase {
    private var app: XCUIApplication!
    private let roomName = "Long planning"
    private let count = 230

    override func setUp() { continueAfterFailure = false }

    /// The mock's answer, handed from URLSession's queue to the test (the semaphore orders them).
    private final class Answer: @unchecked Sendable { var made = false }

    private func makeRoom(_ gateway: String) -> Bool {
        guard let url = URL(string: gateway + "/api/_mock/rooms") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["name": roomName, "handles": ["default", "work"], "events": count])
        let done = DispatchSemaphore(value: 0), answer = Answer()
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            answer.made = json?["room"] != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.made
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// The copy on screen: every tab's page is mounted.
    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let e = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return e }
            pause(0.3)
        }
        return nil
    }

    /// The numbers of the messages in the thread's part that's laid out now.
    private func numbers() -> Set<Int> {
        let said = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", "Message [0-9]+"))
        return Set(said.allElementsBoundByIndex.compactMap { Int($0.label.dropFirst("Message ".count)) })
    }

    func testALongGroupShowsEveryMessage() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        guard makeRoom(url) else { throw XCTSkip("NOT TESTED: the mock made no group") }
        if let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES"]
        } else {
            app = XCUIApplication()
        }
        app.launch()
        let w = app.windows.firstMatch.frame
        print("LONGGROUP window \(Int(w.width))x\(Int(w.height))")

        // From Bots. A page read before the gateway answered has no groups: the tab again, and a pull.
        let named = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.group.' AND label BEGINSWITH %@", roomName))
        var row: XCUIElement?
        for _ in 0..<3 where row == nil {
            try XCTUnwrap(app.appTab("bots", title: "Bots", timeout: 60), "no Bots tab").tap()
            row = hittable(named, timeout: 5)
            for _ in 0..<6 where row == nil { app.swipeUp(velocity: .slow); row = hittable(named, timeout: 1.5) }
            if row == nil { for _ in 0..<4 { app.swipeDown(velocity: .fast) } }
        }
        guard let row else { throw XCTSkip("NOT TESTED: the group isn't on the Bots page") }
        row.tap()

        // The page goes to its end as the messages come. They stand once the highest number is the same twice.
        var newest = 0, before = -1
        let end = Date().addingTimeInterval(30)
        while Date() < end, newest == 0 || newest != before {
            before = newest
            pause(2)
            newest = numbers().max() ?? 0
        }
        guard newest > 0 else { throw XCTSkip("NOT TESTED: the group's page has no numbered message") }
        print("LONGGROUP newest \(newest) of \(count)")
        XCTAssertEqual(newest, count, "the page ends at message \(newest), the group's log at \(count)")

        // Up over the end of the first page, by drags shorter than what's in view, so that nothing is passed unseen.
        var seen = numbers()
        for _ in 0..<20 where (seen.min() ?? 0) > 190 {
            let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            let to = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
            pause(0.5)
            seen.formUnion(numbers())
        }
        let lowest = seen.min() ?? 0
        print("LONGGROUP seen \(lowest) to \(seen.max() ?? 0), \(seen.count) messages")
        guard lowest <= 190 else { throw XCTSkip("NOT TESTED: scrolled up only to message \(lowest)") }
        let missing = Set(lowest...count).subtracting(seen).sorted()
        XCTAssertTrue(missing.isEmpty, "the page leaves out \(missing)")
    }
}
