import XCTest

/// A message the gateway lost track of (#1038): the row over the reply bar names it, says how many wait behind it and has Discard. The message
/// that waits is answered afterwards, once, and stands in the thread once.
///
/// Needs the mock's newer protocol with its list of waiting messages (--waiting --authority). The message that's lost is sent from the app, and
/// the mock loses it from outside while its reply runs. The row passes the accessibility audit, light or dark by HERMES_E2E_LOOK. Every line
/// begins with "LOST-MESSAGE". Skipped unless HERMES_E2E_URL, HERMES_E2E_TOKEN and HERMES_E2E_BUNDLE are set.
@MainActor
final class LostMessageUITests: XCTestCase {
    private var app: XCUIApplication!
    private let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
    /// The mock answers it for half a minute, as it begins with "long".
    private static let lost = "Long shot: what fills up the backups disk?"
    private static let next = "And the logs?"
    private static let says = "The gateway lost track of this message."

    nonisolated private static func say(_ what: String) { print("LOST-MESSAGE \(what)") }
    private func notTested(_ why: String) -> XCTSkip { shot("not-tested"); return XCTSkip("NOT TESTED: \(why)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = "lost-message-\(name)-\(look)"; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("lost-message-\(name)-\(look).png"))
        }
    }

    // MARK: The mock

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var code = 0, started: [String] = []
        func set(_ c: Int, _ words: [String]) { lock.withLock { (code, started) = (c, words) } }
        func get() -> (code: Int, started: [String]) { lock.withLock { (code, started) } }
    }

    /// Asks the mock for `path` in this chat: its status, and the messages that have begun there, in order.
    private func mock(_ path: String, in id: String, _ also: String = "") -> (code: Int, started: [String]) {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let url = URL(string: "\(base)/mock/\(path)?session=\(id)\(also)") else { return (0, []) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let done = expectation(description: "\(path) in \(id)"), answer = Answer()
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let said = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let words = (said?["started"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
            answer.set((response as? HTTPURLResponse)?.statusCode ?? 0, words)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 8)
        return answer.get()
    }

    // MARK: The chat

    private func openChat(_ title: String, largest: Bool = false, also: [String] = []) throws {
        continueAfterFailure = false
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                               "-restore.openChat", "none", "-colorSchemePreference", look]
            + (largest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []) + also
        app.launch()
        guard app.appTab("chats", title: "Chats", timeout: 40) != nil else { throw notTested("no tab bar") }
        let window = app.windows.firstMatch.frame.size
        Self.say("\(look) window \(Int(window.width))x\(Int(window.height))")
        pause(2)
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", title))
        var row = rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        // At the largest text size it can stand further down.
        for _ in 0..<6 where row == nil { app.swipeUp(); pause(1); row = rows.allElementsBoundByIndex.first { $0.exists && $0.isHittable } }
        guard let row else { throw notTested("no row with '\(title)'") }
        row.tap()
        pause(2)
    }

    private var send: XCUIElement { app.buttons.matching(identifier: "composer.send").firstMatch }

    private func send(_ words: String) throws {
        let box = app.focusComposer(timeout: 30)
        guard box.waitForExistence(timeout: 10) else { throw notTested("no reply bar") }
        box.tap()
        box.typeText(words)
        guard (box.value as? String) == words else { throw notTested("the box took '\((box.value as? String) ?? "")' of '\(words)'") }
        guard send.waitForExistence(timeout: 5) else { throw notTested("no Send") }
        // Where it stands over the settled keyboard: its frame the same twice.
        var at = CGRect.null
        for _ in 0..<15 {
            let f = send.frame
            if f == at { break }
            at = f; pause(0.2)
        }
        send.tap()
        DuoTestHelpers.declineNotificationsIfAsked(words)
    }

    /// The first message sent, and lost while its reply runs. `also`: what the mock is told with it.
    private func lose(in id: String, _ also: String = "") throws {
        try send(Self.lost)
        var code = 0
        for _ in 0..<15 where code != 200 { pause(1); code = mock("lose-turn", in: id, also).code }
        guard code == 200 else { throw notTested("the mock didn't lose the message: \(code)") }
    }

    // MARK: The row

    private var words: XCUIElement { app.descendants(matching: .any).matching(identifier: "chat.lost.words").firstMatch }
    private var discard: XCUIElement { app.buttons.matching(identifier: "chat.lost.discard").firstMatch }

    /// What the row says once it says `ending`, or after 10 s.
    private func row(ending: String) -> String {
        var said = ""
        for _ in 0..<20 where !said.hasSuffix(ending) { pause(0.5); said = words.exists ? words.label : "" }
        return said
    }

    /// The person's messages in the thread with `words`. A row there is a group with no label of its own, so its texts are read.
    private func mine(_ words: String) -> [XCUIElement] {
        app.descendants(matching: .any).matching(identifier: "thread.row.user").allElementsBoundByIndex
            .filter { $0.exists && $0.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).count > 0 }
    }

    /// It names the message, counts what waits, and Discard lets that go on.
    func testTheRowNamesTheMessageAndDiscardLetsTheNextOneGo() throws {
        let id = "20260920_221014_99aabb"
        // The mock has it as a scheduled one: that section is open.
        try openChat("Weekly dependency audit", also: ["-chats.scheduled.open", "YES"])
        try lose(in: id)
        let first = row(ending: "until you discard it.")
        Self.say("\(look) the row: '\(first)', Discard \(discard.exists), Send says '\(send.exists ? send.label : "none")'")
        shot("nothing-waits")
        XCTAssertEqual(first, "“\(Self.lost)”\n\(Self.says) New messages wait until you discard it.")
        XCTAssertTrue(discard.exists && discard.isHittable, "no Discard to tap")

        try send(Self.next)
        let second = row(ending: "1 message waits until you discard it.")
        Self.say("\(look) one waits: '\(second)'")
        shot("one-waits")
        XCTAssertTrue(second.hasSuffix(" 1 message waits until you discard it."), "it says '\(second)'")
        guard mock("line", in: id).started == [Self.lost] else { throw notTested("the mock has begun the next one already") }
        try audit()
        try measureOverABubble()

        discard.tap()
        let gone = words.waitForNonExistence(timeout: 10)
        var started: [String] = []
        for _ in 0..<15 where started.count < 2 { pause(1); started = mock("line", in: id).started }
        pause(3)
        let mine = self.mine(Self.next).count
        Self.say("\(look) discarded: row gone \(gone), begun \(started), '\(Self.next)' stands there \(mine) times")
        shot("discarded")
        XCTAssertTrue(gone, "the row is still there after Discard")
        XCTAssertEqual(started, [Self.lost, Self.next], "each begins once, and the lost one isn't sent again")
        XCTAssertEqual(mine, 1, "the next one doesn't stand in the thread once")
        app.terminate()
    }

    /// While the gateway checks there's nothing to tap, and then there is.
    func testWhileTheGatewayChecksThereIsNoButton() throws {
        let id = "20260921_093355_d4e5f6", checks = "The gateway is checking whether the reply to this message still runs."
        try openChat("Rewrite the nightly export job")
        try lose(in: id, "&hold=300")
        let said = row(ending: checks), button = discard.exists
        Self.say("\(look) checked: '\(said)', Discard \(button)")
        shot("checked")
        XCTAssertEqual(said, "“\(Self.lost)”\n\(checks)")
        XCTAssertFalse(button, "there's a Discard that the gateway would refuse")
        Self.say("\(look) no button while it's checked, so there's none that is dimmed: \(!button)")
        guard mock("lose-turn", in: id, "&free=1").code == 200 else { throw notTested("the mock goes on checking") }
        let after = discard.waitForExistence(timeout: 10)
        Self.say("\(look) no longer checked: Discard \(after)")
        XCTAssertTrue(after, "no Discard once the check is over")
        app.terminate()
    }

    /// At the largest text size what's wrong comes first, and Discard can be tapped.
    func testAtTheLargestTextDiscardIsInReach() throws {
        // Not the next two tests' chats: what a test leaves at the mock is still there for the next one.
        let id = "20260921_154212_a1b2c3"
        try openChat("Disk cleanup on the log host", largest: true)
        try lose(in: id)
        let there = discard.waitForExistence(timeout: 10), said = words.exists ? words.label : ""
        pause(1)
        let reach = there && discard.isHittable
        Self.say("\(look) largest text: '\(said)', Discard \(there), in reach \(reach), at \(there ? "\(discard.frame)" : "none")")
        shot("largest")
        XCTAssertTrue(said.hasPrefix(Self.says) && said.hasSuffix("“\(Self.lost)”"), "it says '\(said)'")
        XCTAssertTrue(reach, "Discard can't be tapped")
        discard.tap()
        XCTAssertTrue(words.waitForNonExistence(timeout: 10), "the row is still there after Discard")
        app.terminate()
    }

    /// How far the lost message, the thread's last one, ends over the dock. Below zero it's behind the row or the reply bar.
    private func overTheDock() -> CGFloat {
        let dock = app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch
        return mine(Self.lost).last.map { dock.frame.minY - $0.frame.maxY } ?? -10_000
    }

    /// Somebody closes the app with a lost message in a long chat, and opens the chat again. The row comes with the gateway's first answer, and
    /// the thread stands at its end over it, as it does after Discard. By its name it runs last: another test has discarded its message in this chat.
    func testWithTheAppClosedInBetweenItIsStillThere() throws {
        let id = "20260921_154212_a1b2c3", title = "Disk cleanup on the log host", keeps = ["-vory-demo-gateway-id", UUID().uuidString]
        try openChat(title, also: keeps)
        // Ten answers to another device make it many screens long.
        let already = mock("line", in: id).started.count
        for n in 1...10 { guard mock("waiting", in: id, "&text=table%20\(n)").code == 200 else { throw notTested("the mock didn't take message \(n)") } }
        var begun = 0
        for _ in 0..<60 where begun < 10 { pause(1); begun = mock("line", in: id).started.count - already }
        pause(4)
        try lose(in: id)
        let before = row(ending: "until you discard it.")
        guard begun == 10, before.contains(Self.lost) else { throw notTested("\(begun) of 10 begun, and the row said '\(before)'") }
        pause(3)
        app.terminate()

        try openChat(title, also: keeps)
        let said = row(ending: "until you discard it.")
        pause(2)
        let button = discard.exists && discard.isHittable, withRow = overTheDock()
        Self.say("\(look) opened again: '\(said)', Discard \(button), the last message \(withRow) over the dock")
        shot("opened-again")
        XCTAssertTrue(said.contains(Self.lost) && button, "no row after the app was closed: '\(said)'")
        XCTAssertGreaterThanOrEqual(withRow, 0, "the last message isn't in sight over the row")
        discard.tap()
        XCTAssertTrue(words.waitForNonExistence(timeout: 10), "the row is still there after Discard")
        pause(2)
        let without = overTheDock()
        shot("opened-again-discarded")
        // Where the thread's end is.
        for _ in 0..<3 { app.swipeUp() }
        pause(2)
        let end = overTheDock()
        Self.say("\(look) over the dock: \(withRow) with the row, \(without) without it, \(end) at the thread's end")
        XCTAssertEqual(withRow, end, accuracy: 8, "with the row the thread doesn't stand at its end")
        XCTAssertEqual(without, end, accuracy: 8, "after Discard the thread doesn't stand at its end")
        app.terminate()
    }

    /// The row's own parts have to pass. Every other finding is noted and let go.
    ///
    /// The contrast of the row's words and of Discard is measured from their own pictures, found or not (`measure`): on glass the audit says
    /// there's too little across the app.
    private func audit() throws {
        let look = self.look, measured = ["chat.lost.words", "chat.lost.discard"]
        try app.performAccessibilityAudit(for: [.contrast, .sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let id = issue.element?.identifier ?? ""
            let ours = id.hasPrefix("chat.lost") && !(issue.auditType == .contrast && measured.contains(id))
            Self.say("AUDIT \(look) \(ours ? "FAIL" : "noted") '\(id)' '\(issue.element?.label ?? "")' \(issue.compactDescription)")
            return !ours
        }
        Self.say("AUDIT \(look) done")
        try measure("as it stands")
    }

    /// The words and Discard have a contrast of 4.5 to 1 or more, each in its own picture.
    private func measure(_ when: String) throws {
        // A dimmed button isn't measured. While the gateway checks there's none at all (testWhileTheGatewayChecksThereIsNoButton).
        guard discard.exists, discard.isEnabled, discard.isHittable else { throw notTested("\(when): no Discard to tap, so none to measure") }
        for (name, element) in [("words", words), ("Discard", discard)] {
            guard let seen = Self.contrast(in: element.screenshot(), isDark: look == "dark") else { throw notTested("\(when): no letters found in the picture of \(name)") }
            Self.say(String(format: "CONTRAST %@ %@, %@: %.1f to 1 at the worst, letters %@ on %@, mostly on %@", look, when, name, seen.ratio, seen.letters, seen.worst, seen.usual))
            XCTAssertGreaterThanOrEqual(seen.ratio, 4.5, "\(when), \(name): letters \(seen.letters) on \(seen.worst)")
        }
    }

    /// The thread is drawn down until the lost message's own bubble, the last one, stands behind the row, measured there, and drawn back to its end.
    private func measureOverABubble() throws {
        // Asked for anew each time: the rows count from the first one that's loaded.
        func bubble() -> CGRect? {
            let texts = mine(Self.lost).last?.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", Self.lost)).firstMatch
            return texts.flatMap { $0.exists ? $0.frame : nil }
        }
        guard bubble() != nil else { throw notTested("the lost message has no bubble in sight") }
        // The way can be longer than one stroke, so the bubble's place is asked for after each.
        for _ in 0..<6 {
            guard let now = bubble() else { throw notTested("the bubble went out of sight on its way behind the row") }
            let way = words.frame.midY - now.midY
            if abs(way) < 4 { break }
            draw(by: way)
        }
        let row = words.frame, button = discard.frame
        guard let behind = bubble() else { throw notTested("the bubble went out of sight behind the row") }
        Self.say("\(look) behind the row: the bubble's words at \(behind), the row's at \(row), Discard at \(button)")
        shot("over-a-bubble")
        // Behind the last third of the row's words or more, and behind Discard's middle.
        guard behind.minY < button.maxY - 12, behind.maxY > button.minY + 12, behind.maxX > button.midX, behind.minX < row.maxX - row.width / 3 else {
            throw notTested("the bubble doesn't stand behind both the row's words and Discard")
        }
        try measure("over a bubble")
        for _ in 0..<5 { draw(by: -400) }
    }

    /// Draws the thread by `way` points, down if it's above zero, or by as much of it as one stroke takes. The finger stays between the header
    /// and the dock, since higher up it belongs to the title bar or to iOS, and it rests before it lifts.
    private func draw(by way: CGFloat) {
        guard abs(way) >= 4 else { return }
        let window = app.windows.firstMatch, dock = app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch.frame
        let low = dock.minY - 24, most = low - 150, step = max(-most, min(most, way + (way > 0 ? 10 : -10))), from = way > 0 ? low - step : low
        func at(_ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.midX, dy: y)) }
        at(from).press(forDuration: 0.05, thenDragTo: at(from + step), withVelocity: .slow, thenHoldForDuration: 0.4)
        pause(1)
    }

    /// The letters' color in a picture of words, the backgrounds they stand on, and the contrast at the worst of them as WCAG counts it.
    ///
    /// The letters are the darkest there is in light and the brightest in dark, and gray: a bubble behind the glass is neither. The ground is every
    /// pixel farther than their soft edge from a letter. Its worst part is the one closest to the letters in brightness, but for the last fiftieth.
    private static func contrast(in picture: XCUIScreenshot, isDark: Bool) -> (ratio: Double, letters: String, worst: String, usual: String)? {
        guard let image = picture.image.cgImage, image.width > 0, image.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = image.width, h = image.height, edge = 4
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let linear = (0...255).map { (c: Int) -> Double in let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func brightness(_ i: Int) -> Double {
            let r = linear[Int(bytes[i * 4])], g = linear[Int(bytes[i * 4 + 1])], b = linear[Int(bytes[i * 4 + 2])]
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        let light = (0..<w * h).map(brightness)
        func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        func color(_ i: Int) -> String { "(\(bytes[i * 4]), \(bytes[i * 4 + 1]), \(bytes[i * 4 + 2]))" }

        let every = light.indices
        guard let letter = isDark ? every.max(by: { light[$0] < light[$1] }) : every.min(by: { light[$0] < light[$1] }) else { return nil }
        let parts = bytes[letter * 4..<letter * 4 + 3]
        guard let most = parts.max(), let least = parts.min(), most - least <= 40 else { return nil }
        var isNear = [Bool](repeating: false, count: w * h), count = 0
        for i in every where ratio(light[i], light[letter]) < 1.25 {
            count += 1
            for y in max(0, i / w - edge)...min(h - 1, i / w + edge) { for x in max(0, i % w - edge)...min(w - 1, i % w + edge) { isNear[y * w + x] = true } }
        }
        // Letters cover a small part of their picture, and enough of the rest is left to stand for the ground.
        let ground = every.filter { !isNear[$0] }.sorted { ratio(light[$0], light[letter]) < ratio(light[$1], light[letter]) }
        guard count * 200 > w * h, count * 2 < w * h, ground.count * 10 > w * h else { return nil }
        let worst = ground[ground.count / 50]
        return (ratio(light[worst], light[letter]), color(letter), color(worst), color(ground[ground.count / 2]))
    }
}
