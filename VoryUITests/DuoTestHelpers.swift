import CoreGraphics
import Foundation
import UIKit
import XCTest

/// Shared helpers for iPhone Duo UI tests:
/// - Window/list drags (never gestures on `app`, which route to the outer display when the Duo is open).
/// - Flat-color picture detection on the window screenshot and every `XCUIScreen.screens` entry.
/// - Button-glyph interior contrast check (`glyph=yes/no`) for toolbar buttons.
/// - Front-of-screen diagnostics (picture, navigation titles, visible headings, and any alert) before a skip or fail.
@MainActor
enum DuoTestHelpers {
    /// The bot's page from the Bots tab's list, by its row's menu: a tap on the row opens the Bot Chat. False: no such menu came.
    static func openBotPage(_ app: XCUIApplication, from row: XCUIElement) -> Bool {
        row.press(forDuration: 1.2)
        let page = app.buttons["Bot page"].firstMatch
        guard page.waitForExistence(timeout: 8) else { return false }
        page.tap()
        return true
    }

    /// Whether this row's bot is the one in use, by its menu, which offers every other one "Make active". Nil: no menu came.
    static func isBotInUse(_ app: XCUIApplication, by row: XCUIElement) -> Bool? {
        row.press(forDuration: 1.2)
        guard app.buttons["Bot settings"].firstMatch.waitForExistence(timeout: 8) else { return nil }
        let isInUse = !app.buttons["Make active"].exists
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        return app.buttons["Bot settings"].firstMatch.waitForNonExistence(timeout: 5) ? isInUse : nil
    }

    struct PictureCheck {
        let name: String
        let width: Int
        let height: Int
        let spread: Int
        let flat: Bool
    }

    struct GlyphCheck {
        let hasGlyph: Bool
        let spread: Int
        let width: Int
        let height: Int
    }

    struct SwipeResult {
        let moved: Bool
        let dy: CGFloat
    }

    /// Cheap pixel spread check across a 32x32 sample of `image` (or an optional normalized sub-rect).
    /// Returns whether all sampled pixels sit within `flatThreshold` of a single RGB color.
    static func analyzeImage(
        _ image: UIImage,
        normalizedCrop: CGRect? = nil,
        flatThreshold: Int = 4
    ) -> (flat: Bool, width: Int, height: Int, spread: Int) {
        guard let rawCG = image.cgImage else {
            return (true, 0, 0, 0)
        }
        let targetCG: CGImage
        if let crop = normalizedCrop {
            let rect = CGRect(
                x: (CGFloat(rawCG.width) * crop.minX).rounded(.down),
                y: (CGFloat(rawCG.height) * crop.minY).rounded(.down),
                width: max(4, (CGFloat(rawCG.width) * crop.width).rounded(.down)),
                height: max(4, (CGFloat(rawCG.height) * crop.height).rounded(.down))
            ).intersection(CGRect(x: 0, y: 0, width: rawCG.width, height: rawCG.height))
            targetCG = rawCG.cropping(to: rect) ?? rawCG
        } else {
            targetCG = rawCG
        }
        let sampleW = 32
        let sampleH = 32
        var bytes = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &bytes,
                width: sampleW,
                height: sampleH,
                bitsPerComponent: 8,
                bytesPerRow: sampleW * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return (true, targetCG.width, targetCG.height, 0)
        }
        ctx.interpolationQuality = .low
        ctx.draw(targetCG, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var minR = 255, maxR = 0
        var minG = 255, maxG = 0
        var minB = 255, maxB = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let r = Int(bytes[i])
            let g = Int(bytes[i + 1])
            let b = Int(bytes[i + 2])
            if r < minR { minR = r }
            if r > maxR { maxR = r }
            if g < minG { minG = g }
            if g > maxG { maxG = g }
            if b < minB { minB = b }
            if b > maxB { maxB = b }
        }
        let spread = max(maxR - minR, max(maxG - minG, maxB - minB))
        return (spread <= flatThreshold, rawCG.width, rawCG.height, spread)
    }

    /// What VoiceOver would stop on, by the app's own walk (`VoiceOverOracle`; the app needs `-vory-ax-oracle`). XCUITest's tree lists hidden
    /// views as well. The places are in whole points.
    static func voiceOverStops(_ app: XCUIApplication) -> [(label: String, frame: CGRect)] {
        let value = app.descendants(matching: .any).matching(identifier: "debug.voiceover").firstMatch.value as? String ?? ""
        return value.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line in
            guard let bar = line.lastIndex(of: "|") else { return nil }
            let n = line[line.index(after: bar)...].split(separator: ",").compactMap { Double($0) }
            return n.count == 4 ? (String(line[..<bar]), CGRect(x: n[0], y: n[1], width: n[2], height: n[3])) : nil
        }
    }

    /// A chat title's words as the window's picture has them, to see later whether they still stand there. The accessibility tree can keep a title
    /// that is out of sight, and call one that is back out of reach. Only the strokes count, by their own brightness: the thread may run under the
    /// glass around them. A picture can be upside down on a Duo held upright, so the way round that shows the title's faces counts.
    @MainActor
    struct TitleMark {
        private let place: CGRect
        private let turned: Bool
        private let strokes: [(at: Int, light: Double)]

        /// Nil: no face, or too few strokes to go by.
        init?(_ app: XCUIApplication, at place: CGRect) {
            let ways = [false, true].compactMap { turned in Self.read(app, place, turned: turned).map { (turned, $0) } }
            guard let (turned, picture) = ways.max(by: { $0.1.face < $1.1.face }), picture.face >= 300 else { return nil }
            let ground = picture.light.values.sorted()[picture.light.count / 2]
            let most = picture.light.values.map { abs($0 - ground) }.max() ?? 0
            let strokes = picture.light.filter { abs($0.value - ground) >= most * 0.8 }
            guard most >= 120, strokes.count >= 150 else { return nil }
            (self.place, self.turned) = (place, turned)
            self.strokes = strokes.map { (at: $0.key, light: $0.value) }
        }

        /// How much of the words stands there now, from 0 to 1. Nil: no picture to read.
        func part(_ app: XCUIApplication) -> Double? {
            guard let now = Self.read(app, place, turned: turned) else { return nil }
            return Double(strokes.filter { stroke in now.light[stroke.at].map { abs($0 - stroke.light) <= 45 } ?? false }.count) / Double(strokes.count)
        }

        /// Whether the title stands there, by `part`. Nil: neither clearly there nor clearly gone.
        static func stands(_ part: Double?) -> Bool? { part.flatMap { $0 >= 0.8 ? true : $0 <= 0.35 ? false : nil } }

        /// Two pixels a point: the brightness (0 to 255) right of the faces, and how many pixels have a strong color where the faces are.
        private static func read(_ app: XCUIApplication, _ place: CGRect, turned: Bool) -> (light: [Int: Double], face: Int)? {
            let window = app.windows.firstMatch, size = window.frame.size, image = window.screenshot().image
            let wide = Int(place.width * 2), tall = Int(place.height * 2)
            guard (image.size.width < image.size.height) == (size.width < size.height), wide > 140, tall > 40 else { return nil }
            var bytes = [UInt8](repeating: 0, count: wide * tall * 4)
            let isDrawn = bytes.withUnsafeMutableBytes { raw in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.concatenate(CGAffineTransform(a: 2, b: 0, c: 0, d: -2, tx: -place.minX * 2, ty: CGFloat(tall) + place.minY * 2))
                if turned { context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)) }
                UIGraphicsPushContext(context)
                image.draw(in: CGRect(origin: .zero, size: size))
                UIGraphicsPopContext()
                return true
            }
            guard isDrawn else { return nil }
            var light: [Int: Double] = [:], face = 0
            for y in 6..<(tall - 6) {
                for x in 4..<(wide - 16) {
                    let i = (y * wide + x) * 4, r = Double(bytes[i]), g = Double(bytes[i + 1]), b = Double(bytes[i + 2])
                    if x >= 96 { light[i] = 0.299 * r + 0.587 * g + 0.114 * b } else if max(r, g, b) - min(r, g, b) >= 100 { face += 1 }
                }
            }
            return light.isEmpty ? nil : (light, face)
        }
    }

    private final class MockAnswer: @unchecked Sendable { var status = 0 }

    /// Has the mock gateway count the requests it gets, with every answer as it was. The run's log reads the count to know that
    /// the app reached the mock.
    static func countRequests(at url: String) throws {
        guard let address = URL(string: url + "/api/_mock/bot-faults") else { throw XCTSkip("NOT TESTED: no address for the mock") }
        var request = URLRequest(url: address, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"bots": {}}"#.utf8)
        let answer = MockAnswer(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            answer.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        guard answer.status == 200 else { throw XCTSkip("NOT TESTED: the mock doesn't count (\(answer.status))") }
    }

    static func isOpenDuo(_ app: XCUIApplication) -> Bool {
        let f = app.windows.firstMatch.frame
        if app.descendants(matching: .any).matching(identifier: "morph.bar").firstMatch.exists {
            return false
        }
        let upright = f.width >= 600 && f.width < 700 && f.height > f.width
        let side = f.width > f.height && f.height >= 600 && f.height < 700
        return upright || side
    }

    /// Captures the app window screenshot (and every `XCUIScreen.screens` entry when `includeAllScreens` is true),
    /// prints `PICTURE <name> <w>x<h> flat=yes/no` for each, attaches all of them, and returns the window check.
    @discardableResult
    static func capturePicture(
        _ test: XCTestCase,
        name: String,
        app: XCUIApplication,
        includeAllScreens: Bool? = nil
    ) -> PictureCheck {
        let winShot = app.windows.firstMatch.screenshot()
        let winInfo = analyzeImage(winShot.image)
        let winAttachment = XCTAttachment(screenshot: winShot)
        winAttachment.name = name
        winAttachment.lifetime = .keepAlways
        test.add(winAttachment)
        print("PICTURE \(name) \(winInfo.width)x\(winInfo.height) flat=\(winInfo.flat ? "yes" : "no")")

        let allScreens = includeAllScreens ?? isOpenDuo(app)
        if allScreens {
            for (idx, screen) in XCUIScreen.screens.enumerated() {
                let sShot = screen.screenshot()
                let sInfo = analyzeImage(sShot.image)
                let sName = "\(name)-screen\(idx)"
                let sAttachment = XCTAttachment(screenshot: sShot)
                sAttachment.name = sName
                sAttachment.lifetime = .keepAlways
                test.add(sAttachment)
                print("PICTURE \(sName) \(sInfo.width)x\(sInfo.height) flat=\(sInfo.flat ? "yes" : "no")")
            }
        }
        return PictureCheck(
            name: name,
            width: winInfo.width,
            height: winInfo.height,
            spread: winInfo.spread,
            flat: winInfo.flat
        )
    }

    /// Captures a toolbar button's own screenshot and inspects the interior 48%x48% box for a drawn glyph.
    /// An empty round button has only a uniform fill in its center (spread <= 12); a drawn symbol has strokes (spread >= 20).
    static func checkButtonGlyph(
        _ button: XCUIElement,
        test: XCTestCase,
        name: String
    ) -> GlyphCheck {
        let shot = button.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)

        let centerCrop = CGRect(x: 0.26, y: 0.26, width: 0.48, height: 0.48)
        let info = analyzeImage(shot.image, normalizedCrop: centerCrop, flatThreshold: 19)
        let hasGlyph = !info.flat
        print("PICTURE \(name) \(info.width)x\(info.height) flat=\(info.flat ? "yes" : "no")")
        return GlyphCheck(hasGlyph: hasGlyph, spread: info.spread, width: info.width, height: info.height)
    }

    /// Picks a visible row or text element inside the window to measure scroll displacement.
    private static func measureAnchorY(in app: XCUIApplication, explicit: XCUIElement?) -> CGFloat? {
        if let explicit, explicit.exists, !explicit.frame.isEmpty {
            return explicit.frame.midY
        }
        let win = app.windows.firstMatch.frame
        let cells = app.collectionViews.cells.allElementsBoundByIndex
        if let cell = cells.first(where: { $0.exists && !$0.frame.isEmpty && $0.frame.intersects(win) && $0.frame.minY > win.minY + 60 && $0.frame.maxY < win.maxY - 60 }) {
            return cell.frame.midY
        }
        let buttons = app.buttons.allElementsBoundByIndex
        if let btn = buttons.first(where: { $0.exists && !$0.frame.isEmpty && $0.frame.minY > win.minY + 100 && $0.frame.maxY < win.maxY - 120 && $0.frame.width > 120 }) {
            return btn.frame.midY
        }
        return nil
    }

    /// Performs a vertical drag on `app.windows.firstMatch` (or `container`), never on `app`,
    /// measures how far a row moved, and prints `SWIPE <tag> dy=<pts> moved=yes/no`.
    @discardableResult
    static func swipeWindow(
        _ app: XCUIApplication,
        up: Bool,
        tag: String,
        container: XCUIElement? = nil,
        anchor: XCUIElement? = nil,
        xNormalized: CGFloat = 0.45,
        pauseSeconds: Double = 0.7
    ) -> SwipeResult {
        let target = container ?? app.windows.firstMatch
        let beforeY = measureAnchorY(in: app, explicit: anchor)
        let startY: CGFloat = up ? 0.72 : 0.30
        let endY: CGFloat = up ? 0.28 : 0.74
        let from = target.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: startY))
        let to = target.coordinate(withNormalizedOffset: CGVector(dx: xNormalized, dy: endY))
        from.press(forDuration: 0.06, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        RunLoop.current.run(until: Date().addingTimeInterval(pauseSeconds))
        let afterY = measureAnchorY(in: app, explicit: anchor)
        let dy: CGFloat
        if let beforeY, let afterY {
            dy = afterY - beforeY
        } else {
            dy = 0
        }
        let moved = abs(dy) >= 2.0
        print(String(format: "SWIPE %@ dir=%@ dy=%.1f moved=%@", tag, up ? "up" : "down", Double(dy), moved ? "yes" : "no"))
        return SwipeResult(moved: moved, dy: dy)
    }

    /// The open chat's title pill, in sight. It hides as the thread scrolls toward older messages. The accessibility tree can keep a hidden
    /// one: with `mark`, its words in the picture say whether it's there, without it only the tree does. A short drag toward newer
    /// messages brings it back; the same drag toward older ones before it leaves the thread about where it was.
    /// Nothing is dragged while the pill shows. Never on a test's way to judging the hiding itself.
    ///
    /// At the newest message the pill always shows. Hidden there it is a fault, which fails here and isn't mended by a drag.
    static func showTitlePill(_ app: XCUIApplication, tag: String, mark: TitleMark? = nil) -> Bool {
        let pill = app.descendants(matching: .any).matching(identifier: "chat.titlePill").firstMatch
        func inSight(_ wait: TimeInterval) -> Bool {
            guard let mark else { return pill.waitForExistence(timeout: wait) }
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            return TitleMark.stands(mark.part(app)) == true
        }
        guard !(mark == nil ? pill.exists : inSight(0)) else { return true }
        let win = app.windows.firstMatch, frame = win.frame
        let dock = app.descendants(matching: .any).matching(identifier: "chat.dock").firstMatch
        // The thread's last row ends above the message bar only at the newest message: further up, rows go on under the bar.
        let last = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'thread.'")).allElementsBoundByIndex
            .compactMap { $0.exists ? $0.frame.maxY : nil }.max()
        if dock.exists, let last, last <= dock.frame.minY + 1, !inSight(1) {
            print("TITLEPILL-BACK \(tag) hidden at the newest message: last row ends at \(last), message bar at \(dock.frame.minY)")
            XCTFail("\(tag): the title pill is hidden at the newest message")
            return false
        }
        // The thread's own column: a list may stand beside it. Half way to the message bar.
        let column = dock.exists ? dock.frame : CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0)
        let high = win.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: column.midX - frame.minX, dy: (column.minY - frame.minY) / 2))
        let low = high.withOffset(CGVector(dx: 0, dy: 44))
        for (from, to) in [(high, low), (low, high)] {
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let shown = inSight(2)
        print("TITLEPILL-BACK \(tag) \(shown ? "in sight" : "still hidden")")
        return shown
    }

    /// A tap at the middle of the chat's title pill, or a press for `seconds`, at that point of the window: XCTest's own point on
    /// the pill can be at its top, where a touch doesn't reach it.
    static func touchTitlePill(_ app: XCUIApplication, for seconds: TimeInterval? = nil) {
        let pill = app.descendants(matching: .any).matching(identifier: "chat.titlePill").firstMatch, window = app.windows.firstMatch
        guard pill.waitForExistence(timeout: 5) else { return XCTFail("no title pill to touch") }
        let at = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: pill.frame.midX - window.frame.minX, dy: pill.frame.midY - window.frame.minY))
        if let seconds { at.press(forDuration: seconds) } else { at.tap() }
    }

    /// Reads any active app or SpringBoard alert (label + button titles).
    static func activeAlerts(app: XCUIApplication) -> [(source: String, label: String, buttons: [String], alert: XCUIElement)] {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var out: [(String, String, [String], XCUIElement)] = []
        for (source, host) in [("springboard", springboard), ("app", app)] {
            let alert = host.alerts.firstMatch
            if alert.exists {
                let btns = alert.buttons.allElementsBoundByIndex.filter(\.exists).map(\.label)
                out.append((source, alert.label, btns, alert))
            }
        }
        return out
    }

    /// Prints every active alert's label and buttons. If a SpringBoard notification permission alert is in front,
    /// taps "Don't Allow" and prints that action.
    @discardableResult
    static func handleAlerts(app: XCUIApplication, tag: String) -> [String] {
        var labels: [String] = []
        for entry in activeAlerts(app: app) {
            labels.append("\(entry.source):\(entry.label)")
            print("ALERT \(tag) source=\(entry.source) label='\(entry.label)' buttons=[\(entry.buttons.joined(separator: ", "))]")
            let isNotification = entry.label.localizedCaseInsensitiveContains("Notification")
            if entry.source == "springboard" && isNotification {
                let deny = entry.alert.buttons.matching(NSPredicate(format: "label == \"Don't Allow\" OR label == \"Don’t Allow\"")).firstMatch
                if deny.exists && deny.isHittable {
                    deny.tap()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                    print("ALERT \(tag) tapped 'Don't Allow' on notification alert")
                }
            }
        }
        return labels
    }

    /// The demo asks for notifications on its first message (#501), and XCTest taps Allow on a question no test answers.
    /// For a class that sends there: "Don't Allow", at the first touch the question is in the way of. Any other alert is
    /// left as it was.
    static func declineNotificationsAtATouch(in test: XCTestCase) {
        _ = test.addUIInterruptionMonitor(withDescription: "The notification question") { declineNotifications($0, "at a touch") }
    }

    /// The same at once and with no wait, for a test with no touch after its send.
    static func declineNotificationsIfAsked(_ tag: String) {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.exists { _ = declineNotifications(alert, tag) }
    }

    /// Prints DECLINED only once the question is gone. True when Don't Allow was tapped, even if the question stayed: a
    /// false hands it to XCTest, which taps Allow.
    private static func declineNotifications(_ alert: XCUIElement, _ tag: String) -> Bool {
        let label = alert.label
        guard label.localizedCaseInsensitiveContains("Notification") else { return false }
        let deny = alert.buttons.matching(NSPredicate(format: "label == \"Don't Allow\" OR label == \"Don’t Allow\"")).firstMatch
        guard deny.exists else { print("NOTIFICATIONS NOT DECLINED \(tag): no Don't Allow on '\(label)'"); return false }
        deny.tap()
        let gone = alert.waitForNonExistence(timeout: 2)
        print(gone ? "NOTIFICATIONS DECLINED \(tag): '\(label)'" : "NOTIFICATIONS NOT DECLINED \(tag): still up 2 s after the tap, '\(label)'")
        return true
    }

    /// Takes a picture and prints what is in front (navigation titles, top headings, and any alerts)
    /// before a test skips or fails.
    static func captureFailureDiagnostics(_ test: XCTestCase, tag: String, app: XCUIApplication) {
        if app.state == .runningForeground {
            _ = capturePicture(test, name: "diag-\(tag)", app: app)
        }
        let navTitles = app.navigationBars.allElementsBoundByIndex
            .filter(\.exists)
            .map { $0.identifier.isEmpty ? $0.label : "\($0.identifier):\($0.label)" }
        let win = app.windows.firstMatch.frame
        let headings = app.staticTexts.allElementsBoundByIndex
            .filter { $0.exists && !$0.label.isEmpty && $0.frame.intersects(win) }
            .prefix(8)
            .map(\.label)
        let alerts = handleAlerts(app: app, tag: "diag-\(tag)")
        print("DIAG \(tag) state=\(app.state.rawValue) window=\(Int(win.width))x\(Int(win.height)) nav=[\(navTitles.joined(separator: ", "))] text=[\(headings.joined(separator: " | "))] alerts=[\(alerts.joined(separator: " | "))]")
    }
}
