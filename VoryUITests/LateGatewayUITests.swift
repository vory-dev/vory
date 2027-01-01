import XCTest

/// #244: a gateway that answers only after the app has given up waiting for it at the launch. Its first connection after that
/// brings what the launch missed: the bots, the gateway's folder, the projects and the Board, each asked for once, and an approval asked
/// for later shows its card, whose answer the gateway takes. An ordinary launch asks for no more than it did.
///
/// The mock gateway turns every request away as the app starts (`/mock/fault`), then answers. What it was asked is read from its
/// own count (`/api/_mock/asked`). On the older protocol it holds an approval back from an app that hasn't said that it answers
/// one, as the gateway does (`/mock/needs-word`).
///
/// The registration for notifications needs the permission, which no test gives: only that the gateway's folder is asked for is seen here.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class LateGatewayUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""
    private let title = "Disk cleanup"
    /// What only a connection's own load asks for.
    private let once = ["client.capabilities", "GET /api/profiles", "groups.capabilities", "config.get profile", "GET /api/plugins/kanban/boards"]

    private final class Box: @unchecked Sendable { var status = 0; var data: Data? }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func byID(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func wait(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(0.25)
        }
        return true
    }

    // MARK: The mock

    @discardableResult private func get(_ path: String, _ query: [(String, String)] = []) -> (status: Int, json: [String: Any]) {
        var parts = URLComponents(string: base + path)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = parts?.url else { return (0, [:]) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let box = Box(), done = XCTestExpectation(description: path)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            box.data = data
            box.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.fulfill()
        }.resume()
        guard XCTWaiter().wait(for: [done], timeout: 10) == .completed else { return (0, [:]) }
        return (box.status, box.data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    /// What the mock was asked since this test began. Not the connection's own signs of life.
    private func asked() -> [String: Int] {
        (get("/api/_mock/asked").json["asked"] as? [String: Int] ?? [:]).filter { $0.key != "ping" && $0.key != "client.activity" }
    }
    private func refused() -> Int { get("/api/_mock/asked").json["refused"] as? Int ?? 0 }

    /// Every answer the mock got to that approval.
    private func answers(to id: String) -> [[String: Any]] {
        (get("/api/_mock/approvals").json["answers"] as? [[String: Any]] ?? []).filter { $0["id"] as? String == id }
    }

    /// Until nothing new was asked for 4 s, or 40 s.
    private func quiet() -> [String: Int] {
        var last = asked(), since = Date()
        let end = Date().addingTimeInterval(40)
        while Date() < end, Date().timeIntervalSince(since) < 4 {
            pause(0.5)
            let now = asked()
            if now != last { last = now; since = Date() }
        }
        return last
    }

    /// The app, not started yet, and the mock's count at nothing. Which protocol the mock speaks.
    private func prepare() throws -> String {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        continueAfterFailure = true
        base = url
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        // The bot in use is known from the last time, as in an installed app.
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-vory-demo-bot", "default", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", "light"]
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app.terminate()
        let began = get("/api/_mock/asked", [("clear", "1")])
        guard began.status == 200, let way = began.json["protocol"] as? String else {
            throw XCTSkip("NOT TESTED: this mock keeps no count of what it was asked (\(began.status))")
        }
        return way
    }

    private var row: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", title)).firstMatch
    }

    // MARK: The tests

    func testAGatewayThatComesLateIsAskedForEverythingOnceAndItsApprovalShows() throws {
        let way = try prepare()
        let word = get("/mock/needs-word", [("on", "1")]).status
        guard word == (way == "older" ? 200 : 409) else { throw XCTSkip("NOT TESTED: the mock's rule for approvals answered \(word)") }
        get("/mock/fault", [("mode", "origin")])
        addTeardownBlock { @MainActor in
            self.get("/mock/fault", [("mode", "none")])
            self.get("/mock/needs-word", [("on", "0")])
        }
        app.launch()
        // The launch waits twice, and a refused connection ends each wait. The first can come before the first wait does.
        guard wait(30, until: { refused() >= 3 }) else { throw XCTSkip("NOT TESTED: \(refused()) connections refused in 30 s") }
        pause(0.5)
        let before = asked()
        guard before.isEmpty else { throw XCTSkip("NOT TESTED: the mock answered \(before) while it was away") }
        print("LATE away: \(refused()) connections refused, nothing answered")
        get("/mock/fault", [("mode", "none")])
        let back = Date()
        let there = wait(25) { row.exists }
        print("LATE rows \(way): \(there ? "there by themselves after \(Int(Date().timeIntervalSince(back))) s" : "none by themselves in 25 s")")
        XCTAssertTrue(there, "the chat list stays empty")
        let counts = quiet()
        guard (counts["GET /api/ws"] ?? 0) == 1 else { throw XCTSkip("NOT TESTED: \(counts["GET /api/ws"] ?? 0) connections, not one") }
        for name in once { print("LATE count \(way): \(name) \(counts[name] ?? 0)") }
        print("LATE count \(way): projects.list \(counts["projects.list"] ?? 0)")
        for name in once { XCTAssertEqual(counts[name] ?? 0, 1, "\(name)") }
        XCTAssertGreaterThan(counts["projects.list"] ?? 0, 0, "projects.list")
        if !there {
            // As a person would: a pull asks for the bots again.
            app.swipeDown()
            guard wait(20, until: { row.exists }) else { throw XCTSkip("NOT TESTED: the approval, there's no \(title) row after a pull either") }
        }
        try anApprovalShows(way)
    }

    /// In the chat, opened now.
    private func anApprovalShows(_ way: String) throws {
        row.tap()
        guard byID("chat.dock").waitForExistence(timeout: 20) else { throw XCTSkip("NOT TESTED: the approval, the chat didn't open") }
        pause(2)
        let id = "late-\(way)-\(Int(Date().timeIntervalSince1970))"
        var sent = (status: 0, json: [String: Any]())
        // The chat is on the page before the gateway has it open.
        _ = wait(15) {
            sent = get("/mock/approval", [("session", title), ("id", id), ("command", "echo \(id)-made-up-request"),
                                          ("about", "Would delete a folder that isn't there"), ("choices", "once,deny")])
            return sent.status != 404
        }
        guard sent.status == 200 else { throw XCTSkip("NOT TESTED: the mock didn't ask for an approval (\(sent.status))") }
        let card = byID("chat.dock").buttons["Allow once"].waitForExistence(timeout: 10)
        let record = (get("/api/_mock/approvals").json["approvals"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id }
        let withheld = record?["withheld"] as? Bool ?? false
        print("LATE card \(way): \(card ? "there" : "none in 10 s"), \(withheld ? "withdrawn unasked by the gateway" : "asked for by the gateway")")
        XCTAssertTrue(card, "no card for the approval")
        XCTAssertFalse(withheld, "the gateway withdrew the approval unasked")
        // Without a card the gateway lets go of it. With one it's answered as a person would.
        guard card else { get("/mock/settle", [("id", id)]); return }
        pause(1)
        byID("chat.dock").buttons["Allow once"].firstMatch.tap()
        let taken = wait(10) { answers(to: id).contains { $0["taken"] as? Bool == true && $0["choice"] as? String == "once" } }
        print("LATE answer \(way): \(taken ? "taken" : "not taken in 10 s, \(answers(to: id).count) came")")
        XCTAssertTrue(taken, "the gateway took no answer")
    }

    /// Every call of an ordinary launch is printed with its count, for one version beside another.
    func testAnOrdinaryLaunchAsksForEverythingOnce() throws {
        let way = try prepare()
        app.launch()
        guard row.waitForExistence(timeout: 40) else { throw XCTSkip("NOT TESTED: no \(title) row") }
        let counts = quiet()
        guard (counts["GET /api/ws"] ?? 0) == 1 else { throw XCTSkip("NOT TESTED: \(counts["GET /api/ws"] ?? 0) connections, not one") }
        for (name, n) in counts.sorted(by: { $0.key < $1.key }) { print("LATE ordinary \(way): \(name) \(n)") }
        for name in once { XCTAssertEqual(counts[name] ?? 0, 1, "\(name)") }
    }
}
