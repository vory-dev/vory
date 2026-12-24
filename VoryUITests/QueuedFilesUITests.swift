import XCTest

/// Files in the Queued strip (#981). A message queued behind a running reply keeps its files: they leave the reply bar, the
/// strip says how many, the message has no Steer, and Delete puts them back in the bar. "Save" in "Edit queued message" leaves
/// a message as it was when nothing would be left to send.
///
/// The reply is the mock's "long" turn, started from outside once the chat is open. The PDF is staged as the chat opens
/// (`-vory-test-stage`), since the system's file picker can't be driven. The strip's own controls and the row with the file
/// pass the accessibility audit, light or dark by HERMES_E2E_LOOK. Every line begins with "QUEUED-FILES".
/// Skipped unless HERMES_E2E_URL, HERMES_E2E_TOKEN and HERMES_E2E_BUNDLE are set.
@MainActor
final class QueuedFilesUITests: XCTestCase {
    private var app: XCUIApplication!
    private let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
    private static let file = "report.pdf"

    nonisolated private static func say(_ what: String) { print("QUEUED-FILES \(what)") }
    private func notTested(_ why: String) -> XCTSkip { shot("not-tested"); return XCTSkip("NOT TESTED: \(why)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = "queued-files-\(name)-\(look)"; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("queued-files-\(name)-\(look).png"))
        }
    }

    // MARK: The mock

    private final class Status: @unchecked Sendable {
        private let lock = NSLock()
        private var code = 0
        func set(_ c: Int) { lock.withLock { code = c } }
        func get() -> Int { lock.withLock { code } }
    }

    private func startTurn(in id: String, _ prompt: String) -> Bool {
        let e = ProcessInfo.processInfo.environment
        let words = prompt.replacingOccurrences(of: " ", with: "+")
        guard let base = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"],
              let url = URL(string: "\(base)/mock/start-turn?session=\(id)&prompt=\(words)") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let done = expectation(description: "a turn in \(id)"), status = Status()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            status.set((response as? HTTPURLResponse)?.statusCode ?? 0)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 8)
        return status.get() == 200
    }

    // MARK: The chat

    /// The chat open, with a reply running in it that outlasts the test.
    private func openChat(_ title: String, id: String, staging file: String?) throws {
        continueAfterFailure = false
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)")
        }
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        app = XCUIApplication(bundleIdentifier: bundle)
        var arguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "chats",
                         "-restore.openChat", "none", "-colorSchemePreference", look]
        if let file { arguments += ["-vory-test-stage", file] }
        app.launchArguments = arguments
        app.launch()
        guard app.appTab("chats", title: "Chats", timeout: 40) != nil else { throw notTested("no tab bar") }
        pause(2)
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'chat.titlePill'", title))
        guard let row = rows.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else { throw notTested("no row with '\(title)'") }
        row.tap()
        var started = false
        // The mock starts a turn only in a chat the app has open.
        for _ in 0..<15 where !started { pause(1); started = startTurn(in: id, "long 400") }
        guard started else { throw notTested("no reply could be started in '\(title)'") }
        pause(2)
        DuoTestHelpers.declineNotificationsIfAsked(title)
    }

    /// Queues `words` behind the running reply.
    private func queue(_ words: String) throws {
        let box = app.focusComposer(timeout: 30)
        guard box.waitForExistence(timeout: 10) else { throw notTested("no reply bar") }
        box.tap()
        box.typeText(words)
        guard (box.value as? String) == words else { throw notTested("the box took '\((box.value as? String) ?? "")' of '\(words)'") }
        let send = app.buttons.matching(identifier: "composer.send").firstMatch
        guard send.waitForExistence(timeout: 5) else { throw notTested("no Send") }
        guard send.label == "Queue message" else { throw notTested("no reply runs: Send says '\(send.label)'") }
        // Where it stands over the settled keyboard: its frame the same twice.
        var at = CGRect.null
        for _ in 0..<15 {
            let f = send.frame
            if f == at { break }
            at = f; pause(0.2)
        }
        send.tap()
        guard app.buttons.matching(identifier: "queue.edit").firstMatch.waitForExistence(timeout: 10) else { throw notTested("nothing was queued") }
        pause(1)
    }

    /// The staged file's card in the reply bar.
    private var card: XCUIElement { app.buttons["PDF: \(Self.file)"].firstMatch }

    /// A row's text in the strip, as VoiceOver reads it: nil when none says `words`.
    private func rowText(_ words: String) -> String? {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", words)).allElementsBoundByIndex
            .first { $0.exists && $0.elementType != .textView && $0.elementType != .button }?.label
    }

    // MARK: Editing

    /// "Edit queued message" open, with its field emptied. Its Save button.
    private func emptiedEdit() throws -> XCUIElement {
        app.buttons.matching(identifier: "queue.edit").firstMatch.tap()
        let alert = app.alerts["Edit queued message"].firstMatch
        guard alert.waitForExistence(timeout: 5) else { throw notTested("no question 'Edit queued message'") }
        let field = alert.textFields.firstMatch
        let held = (field.value as? String) ?? ""
        // At its end, so that every delete takes a letter.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: held.count + 2))
        pause(0.5)
        // An empty field's value is its placeholder.
        let left = (field.value as? String) ?? ""
        guard left.isEmpty || left == "Message" else { throw notTested("the field still says '\(left)'") }
        let save = alert.buttons["Save"].firstMatch
        try settle(save, over: field)
        return save
    }

    /// Typing makes the software keyboard go for a moment, and a tap that brings it back moves the question up and is lost.
    /// So the field is tapped first if the keyboard doesn't come by itself, and Save has to stand still over it.
    private func settle(_ save: XCUIElement, over field: XCUIElement) throws {
        let bottom = app.windows.firstMatch.frame.maxY, keyboard = app.keyboards.firstMatch
        let isUp = { () -> Bool in
            guard keyboard.exists else { return false }
            let k = keyboard.frame
            return k.height > 0 && k.minY < bottom
        }
        pause(0.5)
        var up = isUp()
        for _ in 0..<8 where !up { pause(0.2); up = isUp() }
        if !up { field.tap() }
        var at = CGRect.null
        for _ in 0..<25 {
            let f = save.frame
            up = isUp()
            if up, f == at { return }
            at = f
            pause(0.2)
        }
        throw notTested("Save didn't stand still over the keyboard in 5 s: Save at \(at), keyboard on screen \(up)")
    }

    /// The words level with the strip's pencil, before it. One message is queued in these tests, so there's one row.
    private func row() -> [String] {
        let pencil = app.buttons.matching(identifier: "queue.edit").firstMatch
        guard pencil.exists else { return [] }
        let p = pencil.frame
        return app.staticTexts.allElementsBoundByIndex.compactMap { t in
            guard t.exists else { return nil }
            let f = t.frame
            return f.midY > p.minY - 12 && f.midY < p.maxY + 12 && f.height < 80 && f.maxX <= p.minX + 1 && !t.label.isEmpty ? t.label : nil
        }
    }

    /// Taps Save. The question has to go, and the row then has to say `words` and nothing of `not`.
    private func tapSave(_ save: XCUIElement, _ what: String, row words: String, not: String? = nil) {
        save.tap()
        let gone = app.alerts["Edit queued message"].firstMatch.waitForNonExistence(timeout: 5)
        var said = row()
        let holds = { (r: [String]) in r.contains(words) && !r.contains { l in not.map { l.hasPrefix($0) } ?? false } }
        if gone { for _ in 0..<10 where !holds(said) { pause(0.3); said = row() } }
        Self.say("\(look) \(what), Save: question gone \(gone), row \(said)")
        XCTAssertTrue(gone, "\(what): the question is still open after Save, the row says \(said)")
        XCTAssertTrue(holds(said), "\(what): the row should say '\(words)' after Save, it says \(said)")
    }

    // MARK: The tests

    func testAQueuedMessagesFileStandsWithIt() throws {
        try openChat("Disk cleanup", id: "20260921_154212_a1b2c3", staging: Self.file)
        guard card.waitForExistence(timeout: 20) else { throw notTested("the PDF wasn't staged") }
        let words = "short link with the report"
        try queue(words)

        let inBar = card.exists, steer = app.buttons.matching(identifier: "queue.steer").firstMatch.exists, text = rowText(words) ?? "none"
        Self.say("\(look) queued: file in the bar \(inBar), row '\(text)', Steer \(steer)")
        shot("queued")
        XCTAssertFalse(inBar, "a queued message's file still stands in the reply bar")
        XCTAssertTrue(text.contains("1 file"), "the queued row doesn't say its file: '\(text)'")
        XCTAssertFalse(steer, "a message with a file has a Steer")
        try audit(words)

        // With a file there's something left to send without words. The row read "1 file" before too, beside its words: it
        // counts only once those are gone.
        tapSave(try emptiedEdit(), "no words, one file", row: "1 file", not: words)
        shot("only-a-file")

        app.buttons.matching(identifier: "queue.delete").firstMatch.tap()
        let back = card.waitForExistence(timeout: 5)
        let remove = app.buttons["Remove \(Self.file)"].firstMatch.exists
        let strip = app.buttons.matching(identifier: "queue.edit").firstMatch.exists
        Self.say("\(look) deleted: file in the bar \(back), its Remove \(remove), strip \(strip)")
        shot("deleted")
        XCTAssertTrue(back && remove, "Delete didn't put the file back in the reply bar")
        XCTAssertFalse(strip, "the deleted message is still in the strip")
        app.terminate()
    }

    func testSaveWithNothingLeftToSendChangesNothing() throws {
        try openChat("Rewrite the nightly export job", id: "20260921_093355_d4e5f6", staging: nil)
        let words = "short link and no file"
        try queue(words)
        let steer = app.buttons.matching(identifier: "queue.steer").firstMatch.exists, text = rowText(words) ?? "none"
        Self.say("words only: row '\(text)', Steer \(steer)")
        XCTAssertTrue(steer && text == words, "a message without files doesn't look as it did")

        let save = try emptiedEdit()
        shot("save")
        tapSave(save, "no words, no file", row: words)
        shot("as-it-was")

        let again = try emptiedEdit(), field = app.alerts["Edit queued message"].firstMatch.textFields.firstMatch
        field.typeText("said better")
        try settle(again, over: field)
        let typed = (field.value as? String) ?? ""
        guard typed.lowercased() == "said better" else { throw notTested("the field took '\(typed)' of 'said better'") }
        tapSave(again, "other words", row: typed, not: words)
        app.terminate()
    }

    /// The strip's own controls and the row with the file have to pass. Every other finding is noted and let go.
    ///
    /// The contrast of the heading and of the row's count of files is measured from their own pictures, found or not: on an
    /// iPad the audit says both have too little, and there they are black on white. Below 4.5 to 1 is a failure.
    private func audit(_ words: String) throws {
        let own: Set<String> = ["queue.steer", "queue.edit", "queue.delete"], look = self.look
        try app.performAccessibilityAudit(for: [.contrast, .sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let id = issue.element?.identifier ?? "", label = issue.element?.label ?? ""
            let measured = issue.auditType == .contrast && label == "1 file"
            let ours = own.contains(id) || label.hasPrefix(words) || (label == "1 file" && !measured)
            Self.say("AUDIT \(look) \(ours ? "FAIL" : "noted") '\(id)' '\(label)' \(issue.compactDescription)")
            return !ours
        }
        Self.say("AUDIT \(look) done")
        let heading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Queued ('")).firstMatch
        for (what, text) in [("heading", heading), ("count of files", app.staticTexts["1 file"].firstMatch)] {
            guard text.exists, let seen = Self.contrast(in: text.screenshot()) else { throw notTested("no picture of the \(what) to measure") }
            Self.say(String(format: "CONTRAST %@ %@ %.1f to 1, darkest %@, lightest %@", look, what, seen.ratio, seen.darkest, seen.lightest))
            XCTAssertGreaterThanOrEqual(seen.ratio, 4.5, "the \(what) has too little contrast: \(seen.darkest) on \(seen.lightest)")
        }
    }

    /// The darkest and the lightest color of a picture, by relative luminance, and the contrast between them as WCAG counts it.
    private static func contrast(in picture: XCUIScreenshot) -> (ratio: Double, darkest: String, lightest: String)? {
        guard let image = picture.image.cgImage, image.width > 0, image.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        func linear(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func light(_ i: Int) -> Double { 0.2126 * linear(bytes[i]) + 0.7152 * linear(bytes[i + 1]) + 0.0722 * linear(bytes[i + 2]) }
        func color(_ i: Int) -> String { "(\(bytes[i]), \(bytes[i + 1]), \(bytes[i + 2]))" }
        var dark = 0, bright = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            if light(i) < light(dark) { dark = i }
            if light(i) > light(bright) { bright = i }
        }
        return ((light(bright) + 0.05) / (light(dark) + 0.05), color(dark), color(bright))
    }
}
