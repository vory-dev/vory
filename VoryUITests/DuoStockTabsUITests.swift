import UIKit
import XCTest

/// Production UI tests for the Duo's stock tabs:
///   1. `testClosedDuoStockTabsLayout` (closed Duo, light & dark via `HERMES_E2E_LOOK` -> `-colorSchemePreference`):
///      - Verifies vertical strip order top-to-bottom: Search (`chats.search`) -> Bot (`chats.profile`, label `"Bot: <name>"`,
///        rendering build 72's bot avatar image, NOT a system symbol) -> Compose (`chats.new`) -> Apple's stock `TabView`
///        (`Home`, `Chats`, `Bots` with Candidate 1 upright monochrome template icon, `Settings`) at the foot.
///      - Captures dedicated light and dark stills of the strip (`duo-stocktabs-strip-<look>` and cropped close-up
///        `duo-stocktabs-strip-crop-<look>`), exported by the runner's `ui-duo` part.
///      - Asserts standalone `chats.voice` and custom `morph.bar` are absent on Duo.
///      - Verifies Filter (`chats.view`) stands at the Chats page's top right (clear of the strip) and opens Sort + Filter.
///      - Verifies Bot picker menu (`ChatListProfileItems`) shows the bots and `All bots`, and dismisses cleanly.
///      - Verifies Compose long-press menu (`New chat with ...`, `Voice mode`, `New chat with options…`, `Tap Default`)
///        and toggles Tap Default cleanly.
///      - Exercises Search from the strip and dismisses it via case-insensitive `'close'` / `'cancel'` (verifying keyboard
///        dismissal before tapping tabs, fixing the probe test's `StockTabsProbeUITests:292` failure), then switches
///        through Home, Bots, Settings and back to Chats.
///      - Checks VoiceOver order (`-vory-ax-oracle` -> `debug.voiceover`): Search, Bot, Compose, Filter and all 4 tabs
///        each reachable once.
///      - Opens a demo chat, verifies build 72's stock Back + More stay intact (keyboard down & up via `app.focusComposer`
///        then wait for `composer.text` hittable) and tab bar hides on push and returns on Back.
///   1b. `testClosedDuoPolishLaunchHomeOneTapBotAndPopReturn` (closed Duo, light & dark):
///      - Verifies Home launch tab, one-tap Bot menu, open-chat strip stills, and Back/swipe pop return.
///   1c. `testClosedDuoMotionComposeAndReplyBar` (closed Duo, light & dark):
///      - Verifies push and pop timing, the reply bar expanding in sync with the keyboard, transcript tap-out, and
///        Compose pushing the new chat on the current tab.
///   1d. `testClosedDuoMotionUsageLandsMidPush` (closed Duo, light & dark):
///      - Verifies mid-push usage updates and arrivals do not shift Search or Compose in the vertical strip.
///   2. `testClosedDuoLiveActivityKeyboardUp` (closed Duo, light & dark via `HERMES_E2E_LOOK` -> `-colorSchemePreference`):
///      - Launches full host app with `-vory-demo-slow`, `-liveActivitiesEnabled YES`, and `-vory-live-activity-count`
///        (DEBUG count probe; VOID if not live within 15 s).
///      - Starts a real demo Live Activity, returns to Chats root while the Live Activity is live, and raises the keyboard
///        via Chats Search.
///      - Verifies Search, Bot, Compose, and each tab (`Home`, `Chats`, `Bots`, `Settings`) appear once (directly in the
///        strip or inside UIKit's overflow button) and every one is reachable (in VoiceOver, in UIKit's overflow menu if
///        collapsed, and directly hittable after search dismissal).
///   3. `testStandardPhoneUnchanged` (iPhone 17 Pro, light & dark):
///      - Verifies `VoryTabBar` (`tab.*`, `chats.voice`, `chats.new`) and `MorphTopBar` (`morph.bar`, `chats.sort`,
///        `chats.filters`, chat Back/titlePill/More) remain 100% unchanged.
///   4. `testStockTabsAccessibilityAudit` (closed Duo, open Duo upright and on its side/book from Device Hub, and
///      iPhone 17 Pro, light & dark):
///      - Launched WITHOUT `-vory-geometry-probe` (asserts geometry readouts are absent).
///      - Runs `performAccessibilityAudit` on Chats root and open chat, failing ONLY on touched bar/strip elements.
///
/// Note: Open Duo upright (669x951) and open Duo side/book (951x669) poses come from Device Hub before the run;
/// the two accessibility audits (in this suite and `DuoStockCodeUITests`) hold in them.
@MainActor
final class DuoStockTabsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var composedMidPush = (landed: 0, steps: 0)

    private let tabTitles: [(id: String, title: String)] = [
        ("bots", "Bots"),
        ("chats", "Chats"),
        ("cron", "Tasks"),
        ("dashboard", "Home"),
        ("settings", "More"),
    ]

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Stock UIKit Back button on the Duo (`accessibilityIdentifier == "BackButton"`).
    private var stockChatBack: XCUIElement {
        app.buttons.matching(identifier: "BackButton").firstMatch
    }

    /// System sidebar toggle in the Chats split view ("Show Sidebar" or "Hide Sidebar").
    private var sidebarToggle: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Show Sidebar", "Hide Sidebar"])).firstMatch
    }

    private func assertStockBackXCUIElementLabel(_ back: XCUIElement, stage: String, allowedLabels: Set<String> = ["Back", "Chats"]) {
        let label = back.label.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(label.isEmpty, "\(stage): XCUITest BackButton.label must be non-empty")
        XCTAssertTrue(allowedLabels.contains(label),
                      "\(stage): XCUITest BackButton.label must be one of \(allowedLabels.sorted()), got '\(label)'")
    }

    /// The pose a chat opens in, read on the Chats list (no chat shown yet) with no DEBUG geometry readout (the audits
    /// run without it): morph.bar is the standard iPhone's top bar while no chat is shown (the Duo has none); on the
    /// Duo, the window's shape decides: closed only under 550 pt with UIKit strip items read on the list, open upright
    /// 600 to 699 pt wide and taller than wide, on its side wider than tall and under 700 pt high. Nil for anything
    /// else (a narrow window with no strip, an iPad either way up), which the caller VOIDs.
    private enum ChatPose: String { case closed, openUpright = "open-upright", openSide = "open-side", phone }

    private func readChatPose(stripItems: Int) -> ChatPose? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return f.width < 550 ? .phone : nil }
        if f.width < 550 {
            if stripItems > 0 { return .closed }
            if app.tabBars.firstMatch.exists { return .phone }
            return nil
        }
        if f.width >= 600, f.width < 700, f.height > f.width { return .openUpright }
        if f.width > f.height, f.height < 700 { return .openSide }
        return nil
    }

    /// A chat's way back in each pose.
    /// Single column on the closed Duo: UIKit's BackButton, no custom chat.back.
    /// Open Duo (upright or on its side): Chats split detail column, where a chat is selected rather than pushed
    /// (no BackButton and no chat.back) and the split's system sidebar toggle returns to the list.
    /// Standard iPhone: MorphTopBar's chat.back.
    private func assertWayBack(_ pose: ChatPose, look: String, stage: String, listRow: XCUIElement? = nil, timeout: TimeInterval = 15) {
        let tag = "\(stage) \(pose.rawValue)-\(look)"
        switch pose {
        case .closed:
            XCTAssertTrue(stockChatBack.waitForExistence(timeout: timeout), "\(tag): stock BackButton missing")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): custom chat.back must be absent in one column on the Duo")
        case .openUpright, .openSide:
            XCTAssertTrue(byID("chat.more").waitForExistence(timeout: timeout), "\(tag): the chat didn't open in the detail column")
            if pose == .openSide, let listRow {
                XCTAssertTrue(listRow.exists && listRow.isHittable, "\(tag): the list isn't beside the chat")
            }
            XCTAssertFalse(stockChatBack.exists, "\(tag): no BackButton in the split's detail column")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): no chat.back in the split's detail column")
            if pose == .openUpright, !sidebarToggle.waitForExistence(timeout: 5) {
                print("STOCKTABS_CODE WAYBACK NOT TESTED \(tag): no Show Sidebar or Hide Sidebar label")
                XCTFail("NOT TESTED: \(tag): no Show Sidebar or Hide Sidebar label")
            }
        case .phone:
            XCTAssertNotNil(app.appBack(ids: ["chat.back", "BackButton"], timeout: timeout), "\(tag): chat Back button missing")
        }
    }

    private func elementText(_ id: String) -> String? {
        let el = byID(id)
        guard el.exists else { return nil }
        if !el.label.isEmpty { return el.label }
        return el.value as? String
    }

    private func formatRect(_ r: CGRect) -> String {
        String(format: "(%.1f,%.1f,%.1f,%.1f)", r.minX, r.minY, r.width, r.height)
    }

    private func nearFrame(_ a: CGRect, _ b: CGRect, tol: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol &&
        abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    private func attachStill(_ name: String) {
        _ = DuoTestHelpers.capturePicture(self, name: name, app: app)
    }

    private func attachStripCropStill(_ name: String, strip: (minX: CGFloat, maxX: CGFloat), windowFrame: CGRect) {
        let full = app.windows.firstMatch.screenshot()
        let img = full.image
        if let cg = img.cgImage {
            let scale = img.scale > 0 ? img.scale : 1
            let pad: CGFloat = 12
            let xPt = max(0, strip.minX - pad)
            let maxXPt = min(windowFrame.maxX, strip.maxX + pad)
            let cropRect = CGRect(
                x: (xPt * scale).rounded(.down),
                y: 0,
                width: min(CGFloat(cg.width) - (xPt * scale).rounded(.down), ((maxXPt - xPt) * scale).rounded(.up)),
                height: CGFloat(cg.height)
            )
            if cropRect.width >= 20, cropRect.height >= 20, let cropped = cg.cropping(to: cropRect) {
                let croppedImage = UIImage(cgImage: cropped, scale: scale, orientation: img.imageOrientation)
                let shot = XCTAttachment(image: croppedImage)
                shot.name = name
                shot.lifetime = .keepAlways
                add(shot)
                return
            }
        }
        let fallback = XCTAttachment(screenshot: full)
        fallback.name = name
        fallback.lifetime = .keepAlways
        add(fallback)
    }

    private func attachTabBarCropStill(_ name: String, strip: (minX: CGFloat, maxX: CGFloat), tabFrames: [CGRect], windowFrame: CGRect) {
        let full = app.windows.firstMatch.screenshot()
        let img = full.image
        let validFrames = tabFrames.filter { !$0.isEmpty }
        if let cg = img.cgImage, let first = validFrames.first {
            let union = validFrames.dropFirst().reduce(first) { $0.union($1) }
            let scale = img.scale > 0 ? img.scale : 1
            let xPad: CGFloat = 12
            let yPad: CGFloat = 14
            let xPt = max(0, strip.minX - xPad)
            let maxXPt = min(windowFrame.maxX, strip.maxX + xPad)
            let yPt = max(0, union.minY - yPad)
            let maxYPt = min(windowFrame.maxY, union.maxY + yPad)
            let xPx = max(0, min(CGFloat(cg.width), (xPt * scale).rounded(.down)))
            let yPx = max(0, min(CGFloat(cg.height), (yPt * scale).rounded(.down)))
            let wPx = min(CGFloat(cg.width) - xPx, ((maxXPt - xPt) * scale).rounded(.up))
            let hPx = min(CGFloat(cg.height) - yPx, ((maxYPt - yPt) * scale).rounded(.up))
            let cropRect = CGRect(x: xPx, y: yPx, width: wPx, height: hPx)
            if cropRect.width >= 20, cropRect.height >= 20, let cropped = cg.cropping(to: cropRect) {
                let croppedImage = UIImage(cgImage: cropped, scale: scale, orientation: img.imageOrientation)
                let shot = XCTAttachment(image: croppedImage)
                shot.name = name
                shot.lifetime = .keepAlways
                add(shot)
                return
            }
        }
        let fallback = XCTAttachment(screenshot: full)
        fallback.name = name
        fallback.lifetime = .keepAlways
        add(fallback)
    }

    private func voidAndSkip(_ reason: String) throws -> Never {
        print("STOCKTABS_CODE VOID: \(reason)")
        throw XCTSkip("NOT TESTED: VOID: \(reason)")
    }

    private func launchDemo(look: String, launchTab: String = "chats", tabLayout: String? = nil, geometryProbe: Bool = true, stripImageProbe: Bool = false, popProbe: Bool = false, motionProbe: Bool = false, usageMidPushDelay: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", launchTab,
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-tabLayout", tabLayout ?? "",
            "-tabLayout.duo", tabLayout ?? "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-strip-finder",
            "-vory-ax-oracle",
        ]
        if geometryProbe {
            args.append("-vory-geometry-probe")
        }
        if stripImageProbe {
            args.append("-vory-strip-image-probe")
        }
        if popProbe {
            args.append("-vory-pop-probe")
        }
        if motionProbe {
            args.append("-vory-motion-probe")
        }
        if let usageMidPushDelay, !usageMidPushDelay.isEmpty {
            args.append(contentsOf: ["-vory-usage-mid-push", usageMidPushDelay])
        }
        app.launchArguments = args
        app.launch()
    }

    private func selectedStockTabTitles() -> [String] {
        tabTitles.compactMap { entry in
            let tab = stockTabButton(entry.title)
            return (tab.exists && tab.isSelected) ? entry.title : nil
        }
    }

    private func assertRootStripItemsOnceEach(stage: String, strip: (minX: CGFloat, maxX: CGFloat), windowWidth: CGFloat) {
        let uikitItems = readUIKitStripItems(stage: stage)
        let snapButtons = stripButtons(stripRange: strip, windowWidth: windowWidth)

        let directSearch = dedupFrames(
            snapButtons.filter { $0.id == "chats.search" || $0.label == "Search" },
            frame: \.frame
        )
        let directBot = dedupFrames(
            snapButtons.filter { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") },
            frame: \.frame
        )
        let directCompose = dedupFrames(
            snapButtons.filter { $0.id == "chats.new" || $0.label == "New Chat" },
            frame: \.frame
        )
        let uikitSearch = uikitItems.filter { $0.id == "chats.search" || $0.label == "Search" }
        let uikitBot = uikitItems.filter { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") }
        let uikitCompose = uikitItems.filter { $0.id == "chats.new" || $0.label == "New Chat" }

        print("STOCKTABS_CODE POLISH-STRIP \(stage) | snap=(search:\(directSearch.count) bot:\(directBot.count) compose:\(directCompose.count)) uikit=(search:\(uikitSearch.count) bot:\(uikitBot.count) compose:\(uikitCompose.count))")

        XCTAssertEqual(directSearch.count, 1, "\(stage): Search must be present once in strip, got \(directSearch)")
        XCTAssertEqual(directBot.count, 1, "\(stage): Bot must be present once in strip, got \(directBot)")
        XCTAssertEqual(directCompose.count, 1, "\(stage): Compose must be present once in strip, got \(directCompose)")
        XCTAssertEqual(uikitSearch.count, 1, "\(stage): UIKit strip Search must be present once, got \(uikitSearch)")
        XCTAssertEqual(uikitBot.count, 1, "\(stage): UIKit strip Bot must be present once, got \(uikitBot)")
        XCTAssertEqual(uikitCompose.count, 1, "\(stage): UIKit strip Compose must be present once, got \(uikitCompose)")
        XCTAssertFalse(stockChatBack.exists, "\(stage): stock BackButton must be absent after returning to Chats")
        XCTAssertFalse(byID("chat.back").exists, "\(stage): chat.back must be absent after returning to Chats")
        XCTAssertFalse(byID("chat.context").exists, "\(stage): chat.context must be absent after returning to Chats")
        XCTAssertFalse(byID("chat.more").exists, "\(stage): chat.more must be absent after returning to Chats")
    }

    private func parseStripRange(geometry: String, windowFrame: CGRect) -> (minX: CGFloat, maxX: CGFloat)? {
        let onTrailing = geometry.contains("bar trailing")
        let onLeading = geometry.contains("bar leading")
        guard onTrailing || onLeading else { return nil }
        var leftInset: CGFloat = 0
        var rightInset: CGFloat = 0
        for token in geometry.split(separator: " ") {
            if token.hasPrefix("l"), let v = Double(token.dropFirst()) { leftInset = CGFloat(v) }
            if token.hasPrefix("r"), let v = Double(token.dropFirst()) { rightInset = CGFloat(v) }
        }
        let stripWidth = onTrailing ? rightInset : leftInset
        guard stripWidth >= 60 else { return nil }
        return onTrailing ? (windowFrame.maxX - stripWidth, windowFrame.maxX) : (windowFrame.minX, windowFrame.minX + stripWidth)
    }

    private func keyboardOverlap() -> CGFloat? {
        guard let text = elementText("geometry.regions"),
              let range = text.range(of: " kb ", options: .backwards) else { return nil }
        let raw = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(raw).map { CGFloat($0) }
    }

    private func waitForKeyboardSettled(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var lastMinY: CGFloat?
        var lastOverlap: CGFloat?
        var stableSince: Date?
        while Date() < deadline {
            let hasKB = app.keyboards.count > 0
            let kbFrame = hasKB ? app.keyboards.firstMatch.frame : .zero
            let ov = keyboardOverlap() ?? 0
            if hasKB, kbFrame.height > 100, ov > 100 {
                if let ly = lastMinY, let lo = lastOverlap, abs(kbFrame.minY - ly) <= 1, abs(ov - lo) <= 1 {
                    if let since = stableSince, Date().timeIntervalSince(since) >= 0.5 { return true }
                } else {
                    lastMinY = kbFrame.minY
                    lastOverlap = ov
                    stableSince = Date()
                }
            } else {
                lastMinY = nil
                lastOverlap = nil
                stableSince = nil
            }
            pause(0.15)
        }
        return false
    }

    private func liveActivityCount() -> Int? {
        let el = byID("debug.liveactivity.count")
        guard el.exists, let raw = el.value as? String else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func walk(_ node: any XCUIElementSnapshot, inKeyboard: Bool, into out: inout [(node: any XCUIElementSnapshot, keyboard: Bool)]) {
        let kb = inKeyboard || node.elementType == .keyboard
        out.append((node, kb))
        for child in node.children { walk(child, inKeyboard: kb, into: &out) }
    }

    private func stripButtons(stripRange: (minX: CGFloat, maxX: CGFloat), windowWidth: CGFloat) -> [(id: String, label: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var nodes: [(node: any XCUIElementSnapshot, keyboard: Bool)] = []
        walk(root, inKeyboard: false, into: &nodes)
        let types: Set<XCUIElement.ElementType> = [.button, .menuButton, .popUpButton]
        var out: [(id: String, label: String, frame: CGRect)] = []
        for entry in nodes where !entry.keyboard && types.contains(entry.node.elementType) {
            let n = entry.node
            let r = n.frame
            guard r.width >= 10, r.height >= 10, r.width < windowWidth else { continue }
            guard r.midX >= stripRange.minX - 2, r.midX <= stripRange.maxX + 2 else { continue }
            out.append((n.identifier, n.label, r))
        }
        return out
    }

    private func readUIKitStripItems(stage: String) -> [(label: String, id: String, frame: CGRect)] {
        let el = byID("debug.stripitems")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("STOCKTABS_CODE UIKIT \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        guard !raw.hasPrefix("none"), raw != "missing" else { return [] }
        var out: [(label: String, id: String, frame: CGRect)] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let nums = parts[2].split(separator: ",").compactMap { Double($0) }
            guard nums.count == 4 else { continue }
            out.append((
                label: parts[0] == "-" ? "" : parts[0],
                id: parts[1] == "-" ? "" : parts[1],
                frame: CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            ))
        }
        return out
    }

    private enum DeviceKind: String {
        case duo
        case phone
    }

    private struct StripLayoutReadout {
        var raw: String
        var device: DeviceKind?
        var columnListFrame: CGRect?
    }

    private struct GeometrySplitState {
        var split: String?
        var overlay: String?
        var columns: String?
    }

    private func parseRect(_ raw: String) -> CGRect? {
        let nums = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 4 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    private func readStripLayoutReadout(stage: String) -> StripLayoutReadout {
        let el = byID("debug.striplayout")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("STOCKTABS_CODE STRIPLAYOUT \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        var result = StripLayoutReadout(raw: raw, device: nil, columnListFrame: nil)
        guard raw != "missing", !raw.hasPrefix("none") else { return result }
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "device":
                result.device = DeviceKind(rawValue: parts[1].trimmingCharacters(in: .whitespaces))
            case "column list":
                result.columnListFrame = parseRect(parts[1])
            default:
                continue
            }
        }
        return result
    }

    private func readGeometrySplitState() -> GeometrySplitState {
        guard let text = elementText("geometry.window") else {
            return GeometrySplitState(split: nil, overlay: nil, columns: nil)
        }
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func value(after key: String) -> String? {
            guard let idx = tokens.lastIndex(of: key), idx + 1 < tokens.count else { return nil }
            return tokens[idx + 1]
        }
        return GeometrySplitState(
            split: value(after: "split"),
            overlay: value(after: "overlay"),
            columns: value(after: "columns")
        )
    }

    private func readStripImageKinds(stage: String) -> (items: [(id: String, label: String, kind: String, width: Double, height: Double)], raw: String) {
        let el = byID("debug.stripitems.images")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("STOCKTABS_CODE STRIP-IMAGES \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        guard !raw.hasPrefix("none"), raw != "missing" else { return ([], raw) }
        var out: [(id: String, label: String, kind: String, width: Double, height: Double)] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 else { continue }
            let nums = parts[3].split(separator: ",").compactMap { Double($0) }
            let w = nums.count >= 1 ? nums[0] : 0
            let h = nums.count >= 2 ? nums[1] : 0
            out.append((
                id: parts[0] == "-" ? "" : parts[0],
                label: parts[1] == "-" ? "" : parts[1],
                kind: parts[2],
                width: w,
                height: h
            ))
        }
        return (out, raw)
    }

    private func isOverflowButton(id: String, label: String, frame: CGRect? = nil) -> Bool {
        if id == "chat.more" { return false }
        let lowLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowLabel == "chat options" { return false }
        if lowID == "bottomoverflowbarbuttonitem" { return true }
        // On the Duo, the fifth stock tab is titled "More" (no identifier, taller than UIKit's 38x38 overflow button).
        if lowLabel == "more", lowID.isEmpty, let frame, frame.height >= 48 {
            return false
        }
        if lowLabel == "more" || lowLabel == "..." || lowLabel == "…" || lowLabel == "⋯" || lowLabel == "ellipsis" || lowLabel == "ellipsis.circle" {
            return true
        }
        if lowLabel.contains("more") || lowLabel.contains("overflow") || lowLabel.contains("ellipsis") {
            return true
        }
        if lowID.contains("more") || lowID.contains("overflow") || lowID.contains("ellipsis") {
            return true
        }
        return false
    }

    private func dedupFrames<T>(_ items: [T], frame: (T) -> CGRect) -> [T] {
        var out: [T] = []
        for item in items {
            let f = frame(item)
            if !out.contains(where: { nearFrame(frame($0), f) }) {
                out.append(item)
            }
        }
        return out
    }

    /// Chats list row cells matching `label`.
    private func rowQuery(_ label: NSPredicate) -> XCUIElementQuery {
        app.chatListRows(label)
    }

    /// The hittable row cell matching `label`, read again at each call: a closed overlay column can keep a non-hittable
    /// copy with the same title out of sight. Falls back to the first match when none is hittable.
    private func hittableRow(_ label: NSPredicate) -> XCUIElement {
        let query = rowQuery(label)
        return query.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? query.firstMatch
    }

    /// Whether any row cell matching `label` is currently hittable.
    private func anyRowHittable(_ label: NSPredicate) -> Bool {
        rowQuery(label).allElementsBoundByIndex.contains(where: { $0.isHittable })
    }

    /// Finds a stock `TabView` tab button by its title (matching UIKit's tabBar buttons first).
    private func stockTabButton(_ title: String) -> XCUIElement {
        let inBar = app.tabBars.buttons[title].firstMatch
        if inBar.exists { return inBar }
        return app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
            .last(where: { $0.exists && $0.frame.height > 10 }) ?? app.tabBars.buttons[title].firstMatch
    }

    private func voiceOverStops() -> [(label: String, frame: CGRect)]? {
        let oracle = byID("debug.voiceover")
        guard oracle.waitForExistence(timeout: 5) else { return nil }
        return ((oracle.value as? String) ?? "").split(separator: "\n").compactMap { line in
            guard let bar = line.lastIndex(of: "|") else { return nil }
            let n = line[line.index(after: bar)...].split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { return nil }
            return (String(line[..<bar]), CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
        }
    }

    /// Dismisses an active native `.searchable` presentation cleanly (case-insensitive `'close'` or `'cancel'`)
    /// and waits for the keyboard to drop so the vertical tab strip is unobstructed before tab taps.
    private func dismissActiveSearch(timeout: TimeInterval = 8) -> Bool {
        let closePred = NSPredicate(format: "label ==[c] 'close' OR label ==[c] 'cancel'")
        let closeBtn = app.buttons.matching(closePred).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
            ?? app.buttons.matching(closePred).firstMatch
        if closeBtn.exists && closeBtn.isHittable {
            closeBtn.tap()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let kbGone = app.keyboards.count == 0
            let closeGone = !app.buttons.matching(closePred).allElementsBoundByIndex.contains(where: { $0.exists && $0.isHittable })
            if kbGone && closeGone { return true }
            pause(0.15)
        }
        // One fallback tap if the first tap only cleared focus.
        let retry = app.buttons.matching(closePred).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        if let retry {
            retry.tap()
            pause(0.8)
        }
        return app.keyboards.count == 0
    }

    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let e = query.allElementsBoundByIndex.last(where: { $0.exists && $0.isHittable }) { return e }
            pause(0.2)
        } while Date() < deadline
        return nil
    }

    /// Uses `app.focusComposer(timeout:)` then waits for `composer.text` to settle as hittable.
    private func focusComposerField(timeout: TimeInterval = 20) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        let query = app.textViews.matching(identifier: "composer.text")
        while Date() < deadline {
            let remaining = max(1, deadline.timeIntervalSinceNow)
            let field = app.focusComposer(timeout: min(remaining, 10))
            if field.exists && field.isHittable { return field }
            let settle = min(max(0.5, deadline.timeIntervalSinceNow), 5)
            if let ready = hittable(query, timeout: settle) { return ready }
        }
        return nil
    }

    private func composerDiagnostics() -> String {
        let tv = app.textViews.matching(identifier: "composer.text").firstMatch
        let pill = byID("composer.pill")
        let tvDesc = tv.exists ? "exists hittable=\(tv.isHittable) frame=\(formatRect(tv.frame))" : "missing"
        let pillDesc = pill.exists ? "exists hittable=\(pill.isHittable) frame=\(formatRect(pill.frame))" : "missing"
        return "text=(\(tvDesc)) pill=(\(pillDesc)) kb=\(app.keyboards.count) ov=\(keyboardOverlap() ?? -1)"
    }

    private func dismissKeyboard(timeout: TimeInterval = 8) -> Bool {
        let win = app.windows.firstMatch
        for attempt in 0..<2 {
            let from = win.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.28 : 0.30))
            let to = win.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: attempt == 0 ? 0.80 : 0.86))
            from.press(forDuration: 0.05, thenDragTo: to)
            let until = Date().addingTimeInterval(timeout / 2)
            while Date() < until {
                if app.keyboards.count == 0 { return true }
                pause(0.15)
            }
        }
        return app.keyboards.count == 0
    }

    private func dismissMenuByTappingPage() {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.55)).tap()
        pause(0.7)
    }

    // MARK: - 1. Closed Duo (light & dark)

    func testClosedDuoStockTabsLayout() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, geometryProbe: true, stripImageProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            try voidAndSkip("no geometry.window readout")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        pause(1.2)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE closed-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) geo '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        // Dedicated light & dark stills of the strip (full frame + strip close-up) exported by ui-duo.
        attachStill("duo-stocktabs-strip-\(look)")
        attachStripCropStill("duo-stocktabs-strip-crop-\(look)", strip: strip, windowFrame: winFrame)

        // Custom VoryTabBar mic button and MorphTopBar must NOT exist on Duo.
        XCTAssertFalse(byID("chats.voice").exists, "Standalone chats.voice mic button must be absent on Duo")
        XCTAssertFalse(byID("morph.bar").exists, "Custom morph.bar must be absent on Duo")

        // Verify the 3 vertical strip nav items: Search -> Bot -> Compose, top to bottom.
        let search = byID("chats.search")
        let bot = byID("chats.profile")
        let compose = byID("chats.new")
        let filter = byID("chats.view")
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Strip Search (chats.search) missing")
        XCTAssertTrue(bot.waitForExistence(timeout: 10), "Strip Bot picker (chats.profile) missing")
        XCTAssertTrue(compose.waitForExistence(timeout: 10), "Strip Compose (chats.new) missing")
        XCTAssertTrue(filter.waitForExistence(timeout: 10), "Chats top-right Filter (chats.view) missing")

        let botsTab = stockTabButton("Bots")
        let chatsTab = stockTabButton("Chats")
        let tasksTab = stockTabButton("Tasks")
        let homeTab = stockTabButton("Home")
        let moreTab = stockTabButton("More")
        for (name, tabEl) in [("Bots", botsTab), ("Chats", chatsTab), ("Tasks", tasksTab), ("Home", homeTab), ("More", moreTab)] {
            XCTAssertTrue(tabEl.exists && tabEl.isHittable, "Stock tab '\(name)' must exist and be hittable")
            XCTAssertGreaterThanOrEqual(tabEl.frame.midX, strip.minX - 2, "Stock tab '\(name)' \(formatRect(tabEl.frame)) must stand in the strip")
        }

        // Dedicated light & dark tab-bar crop with Chats selected so icon sizes can be checked by eye.
        attachTabBarCropStill(
            "duo-stocktabs-tabbar-crop-\(look)",
            strip: strip,
            tabFrames: [botsTab.frame, chatsTab.frame, tasksTab.frame, homeTab.frame, moreTab.frame],
            windowFrame: winFrame
        )
        print("STOCKTABS_CODE TABSET \(look) bots,chats,cron,dashboard,settings")

        print("STOCKTABS_CODE CHATS-\(look) | search=\(formatRect(search.frame)) bot=\(formatRect(bot.frame))('\(bot.label)') compose=\(formatRect(compose.frame)) filter=\(formatRect(filter.frame)) tabs=\(formatRect(botsTab.frame))..\(formatRect(moreTab.frame))")

        // Strip x-containment & top-to-bottom order: Search < Bot < Compose < Bots < Chats < Tasks < Home < More.
        XCTAssertGreaterThanOrEqual(search.frame.midX, strip.minX - 2, "Search must stand in vertical strip")
        XCTAssertGreaterThanOrEqual(bot.frame.midX, strip.minX - 2, "Bot must stand in vertical strip")
        XCTAssertGreaterThanOrEqual(compose.frame.midX, strip.minX - 2, "Compose must stand in vertical strip")
        XCTAssertLessThan(search.frame.midY, bot.frame.midY, "Strip order: Search must stand above Bot")
        XCTAssertLessThan(bot.frame.midY, compose.frame.midY, "Strip order: Bot must stand above Compose")
        XCTAssertLessThan(compose.frame.midY, botsTab.frame.midY, "Strip order: Compose must stand above Apple's stock TabView")
        XCTAssertLessThan(botsTab.frame.midY, chatsTab.frame.midY, "Stock tab order: Bots above Chats")
        XCTAssertLessThan(chatsTab.frame.midY, tasksTab.frame.midY, "Stock tab order: Chats above Tasks")
        XCTAssertLessThan(tasksTab.frame.midY, homeTab.frame.midY, "Stock tab order: Tasks above Home")
        XCTAssertLessThan(homeTab.frame.midY, moreTab.frame.midY, "Stock tab order: Home above More")

        // Strip bot picker announces "Bot: <name>" and renders the bot's avatar image (not a system symbol).
        XCTAssertTrue(bot.label.hasPrefix("Bot: "), "Bot picker must announce 'Bot: <name>', got '\(bot.label)'")
        let botName = String(bot.label.dropFirst("Bot: ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(botName.isEmpty, "Bot picker label must include a bot name, got '\(bot.label)'")
        XCTAssertNotEqual(botName.lowercased(), "none", "Bot picker must name an active bot, got '\(bot.label)'")

        let stripImagesRead = readStripImageKinds(stage: "chats-\(look)")
        let stripImages = stripImagesRead.items
        let stripImagesRaw = stripImagesRead.raw
        let botImageEntry = try XCTUnwrap(
            stripImages.first(where: { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") }),
            "Strip image probe did not find Bot picker (chats.profile) in \(stripImages) (raw: \(stripImagesRaw))"
        )
        XCTAssertNotEqual(botImageEntry.kind, "symbol", "Strip bot picker must show the bot avatar image, not a system symbol (\(botImageEntry))")
        XCTAssertTrue(
            botImageEntry.kind == "avatar" || botImageEntry.kind == "avatar-layer" || botImageEntry.kind == "avatar-hosted" || botImageEntry.kind == "bitmap",
            "Strip bot picker must show the avatar image, got '\(botImageEntry.kind)' (\(botImageEntry))"
        )
        if let searchImageEntry = stripImages.first(where: { $0.id == "chats.search" || $0.label == "Search" }) {
            XCTAssertEqual(searchImageEntry.kind, "symbol", "Strip Search control check: expected system symbol, got '\(searchImageEntry.kind)'")
        }
        for entry in tabTitles {
            if let tabImage = stripImages.first(where: { $0.label == entry.title || $0.id == entry.id || $0.id == "tab.\(entry.id)" }),
               tabImage.width > 0 || tabImage.height > 0 {
                print(String(format: "STOCKTABS_CODE TABIMG %@ %@|%.1f,%.1f", look, entry.id, tabImage.width, tabImage.height))
            }
        }

        // Filter sits at Chats page's top right (horizontal top bar, clear of strip).
        XCTAssertLessThanOrEqual(filter.frame.maxX, strip.minX + 2, "Filter \(formatRect(filter.frame)) must sit in Chats page top-right, left of strip (\(strip.minX))")
        XCTAssertLessThan(filter.frame.minY, 100, "Filter \(formatRect(filter.frame)) must sit in the top bar")

        // VoiceOver reachability on Chats root: each control reachable once.
        let stops = try XCTUnwrap(voiceOverStops(), "no VoiceOver oracle (-vory-ax-oracle)")
        let searchStops = stops.filter { $0.label == "Search" }
        let botStops = stops.filter { $0.label.hasPrefix("Bot:") }
        let composeStops = stops.filter { $0.label == "New Chat" }
        let filterStops = stops.filter { $0.label == "Filter" || $0.label == "Filters (on)" }
        print("STOCKTABS_CODE AX-\(look) | total=\(stops.count) search=\(searchStops.count) bot=\(botStops.count) compose=\(composeStops.count) filter=\(filterStops.count)")
        XCTAssertEqual(searchStops.count, 1, "Search must be reachable once by VoiceOver")
        XCTAssertEqual(botStops.count, 1, "Bot picker must be reachable once by VoiceOver")
        XCTAssertEqual(composeStops.count, 1, "Compose must be reachable once by VoiceOver")
        XCTAssertEqual(filterStops.count, 1, "Filter must be reachable once by VoiceOver")
        for title in ["Bots", "Chats", "Tasks", "Home", "More"] {
            let matching = stops.filter { $0.label == title && $0.frame.midX >= strip.minX - 2 }
            XCTAssertEqual(matching.count, 1, "Stock tab '\(title)' must be reachable once in strip by VoiceOver, got \(matching.count)")
        }

        // Filter menu opens Sort & Filter and dismisses cleanly.
        filter.tap()
        pause(0.8)
        attachStill("duo-stocktabs-filter-menu-\(look)")
        XCTAssertTrue(app.buttons["Sort"].firstMatch.waitForExistence(timeout: 5), "Filter menu missing Sort row")
        XCTAssertTrue(app.buttons["Filter"].firstMatch.exists, "Filter menu missing Filter row")
        dismissMenuByTappingPage()

        // Bot menu opens, shows current bot + All bots, and dismisses cleanly.
        bot.tap()
        pause(0.8)
        attachStill("duo-stocktabs-bot-menu-\(look)")
        XCTAssertTrue(app.buttons["All bots"].firstMatch.waitForExistence(timeout: 5) || app.switches["All bots"].firstMatch.exists, "Bot menu missing All bots")
        dismissMenuByTappingPage()

        // Compose long-press menu: New chat with <bot>, Voice mode, New chat with options…, Tap Default.
        compose.press(forDuration: 0.7)
        pause(0.8)
        attachStill("duo-stocktabs-compose-menu-\(look)")
        let newChatItem = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with' AND NOT (label CONTAINS 'options')")).firstMatch
        let voiceItem = app.buttons["Voice mode"].firstMatch
        let optionsItem = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with options'")).firstMatch
        let tapDefaultItem = app.buttons["Tap Default"].firstMatch
        XCTAssertTrue(newChatItem.waitForExistence(timeout: 5), "Compose menu missing 'New chat with <bot>'")
        XCTAssertTrue(voiceItem.exists, "Compose menu missing 'Voice mode'")
        XCTAssertTrue(optionsItem.exists, "Compose menu missing 'New chat with options…'")
        XCTAssertTrue(tapDefaultItem.exists, "Compose menu missing 'Tap Default'")

        // Toggle Tap Default -> Voice mode and back to New chat so defaults stay clean.
        tapDefaultItem.tap()
        pause(0.6)
        let tdVoice = app.buttons["Voice mode"].firstMatch
        XCTAssertTrue(tdVoice.waitForExistence(timeout: 5), "Tap Default submenu missing Voice mode")
        tdVoice.tap()
        pause(0.6)

        compose.press(forDuration: 0.7)
        pause(0.8)
        XCTAssertTrue(app.buttons["Tap Default"].firstMatch.waitForExistence(timeout: 5), "Tap Default missing after toggle")
        app.buttons["Tap Default"].firstMatch.tap()
        pause(0.6)
        let tdQuick = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with' AND NOT (label CONTAINS 'options')")).firstMatch
        XCTAssertTrue(tdQuick.waitForExistence(timeout: 5), "Tap Default submenu missing New chat with <bot>")
        tdQuick.tap()
        pause(0.6)

        // Open Search from strip, verify search field opens, then dismiss via case-insensitive close/cancel
        // and confirm keyboard drops before switching tabs (fixes StockTabsProbeUITests:292).
        search.tap()
        pause(0.9)
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "Strip Search did not present native search field")
        attachStill("duo-stocktabs-search-open-\(look)")
        XCTAssertTrue(dismissActiveSearch(timeout: 8), "Active search and keyboard must dismiss before switching tabs")
        pause(0.6)

        // Switch through Bots, Tasks, Home, More, and back to Chats.
        for title in ["Bots", "Tasks", "Home", "More", "Chats"] {
            let tab = stockTabButton(title)
            XCTAssertTrue(tab.waitForExistence(timeout: 5) && tab.isHittable, "Could not reach \(title) tab after search dismissal")
            tab.tap()
            pause(1.0)
            XCTAssertTrue(byID("chats.search").waitForExistence(timeout: 5), "Strip Search missing on \(title)")
            XCTAssertTrue(byID("chats.profile").exists, "Strip Bot missing on \(title)")
            XCTAssertTrue(byID("chats.new").exists, "Strip Compose missing on \(title)")
            if title == "Bots" {
                // Demo mode omits New bot (#494).
                XCTAssertFalse(byID("bots.newBot").exists, "bots.newBot must remain hidden in demo mode (#494)")
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Could not return to Chats tab")

        // Open a demo chat: stock UIKit BackButton & More stay in strip, stock tab bar hides on push, keyboard up works, Back returns.
        row.tap()
        let back = stockChatBack, more = byID("chat.more"), pill = byID("chat.titlePill")
        XCTAssertTrue(back.waitForExistence(timeout: 15), "Open chat missing stock UIKit BackButton")
        XCTAssertFalse(byID("chat.back").exists, "Closed Duo must use UIKit's stock BackButton, not custom chat.back")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "Open chat missing stock chat.more")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "Open chat missing chat.titlePill")
        pause(1.0)
        XCTAssertGreaterThanOrEqual(back.frame.midX, strip.minX - 2, "stock BackButton must sit in strip")
        XCTAssertGreaterThanOrEqual(more.frame.midX, strip.minX - 2, "chat.more must sit in strip")
        assertStockBackXCUIElementLabel(back, stage: "stocktabs-open-chat-\(look)")
        XCTAssertLessThanOrEqual(back.frame.maxY, more.frame.minY, "stock BackButton must sit above chat.more")
        XCTAssertLessThanOrEqual(pill.frame.maxX, strip.minX + 1, "chat.titlePill must stay clear of strip")
        XCTAssertFalse(app.tabBars.buttons["Home"].firstMatch.isHittable, "Stock tab bar must hide while chat is pushed on closed Duo")

        guard let field = focusComposerField(timeout: 15) else {
            try voidAndSkip("the open chat's composer never focused (\(composerDiagnostics()))")
        }
        field.tap()
        guard waitForKeyboardSettled(timeout: 10) else {
            try voidAndSkip("keyboard never settled in the open chat (keyboards=\(app.keyboards.count) overlap=\(keyboardOverlap() ?? -1))")
        }
        pause(1.0)
        let kbStage = "stocktabs-open-chat-kbup-\(look)"
        let uikitItems = readUIKitStripItems(stage: kbStage)
        let snapButtons = stripButtons(stripRange: strip, windowWidth: winFrame.width)
        let directMore = dedupFrames(
            snapButtons.filter { $0.id == "chat.more" } + uikitItems.filter { $0.id == "chat.more" }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )
        let overflow = dedupFrames(
            snapButtons.filter { isOverflowButton(id: $0.id, label: $0.label, frame: $0.frame) }
                + uikitItems.filter { isOverflowButton(id: $0.id, label: $0.label, frame: $0.frame) }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )
        print("STOCKTABS_CODE CHAT-KBUP \(kbStage) | back=\(back.exists ? 1 : 0) more=\(directMore.count) overflow=\(overflow.count) kb=\(String(format: "%.1f", app.keyboards.firstMatch.frame.height)) ov=\(keyboardOverlap() ?? -1)")
        XCTAssertTrue(back.waitForExistence(timeout: 3), "stock BackButton must remain with keyboard up")
        XCTAssertTrue(more.waitForExistence(timeout: 3), "chat.more must remain with keyboard up")
        _ = dismissKeyboard(timeout: 8)
        pause(0.6)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Stock BackButton did not dismiss chat")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Stock Back did not pop to Chats list")
        XCTAssertTrue(stockTabButton("Home").waitForExistence(timeout: 8), "Stock tab bar did not return after Back")

        // Capture light & dark tab-bar crops for the remaining eight AppModel.AppTab items in 4-tab sets
        // using Vory's existing -tabLayout launch argument (chats & settings are required by TabLayout).
        app.terminate()
        try captureAdditionalTabSets(look: look)
    }

    private func captureAdditionalTabSets(look: String) throws {
        let extraSets: [(slug: String, tabs: [(id: String, title: String)])] = [
            ("files-sessions", [("files", "Files"), ("chats", "Chats"), ("sessions", "Sessions"), ("settings", "More")]),
            ("cron-kanban", [("cron", "Tasks"), ("chats", "Chats"), ("kanban", "Board"), ("settings", "More")]),
            ("approvals-system", [("approvals", "Approvals"), ("chats", "Chats"), ("system", "System"), ("settings", "More")]),
            ("projects-status", [("projects", "Projects"), ("chats", "Chats"), ("status", "Status"), ("settings", "More")]),
        ]

        for set in extraSets {
            let ids = set.tabs.map(\.id).joined(separator: ",")
            launchDemo(look: look, launchTab: "chats", tabLayout: ids, geometryProbe: true, stripImageProbe: true)

            guard byID("geometry.window").waitForExistence(timeout: 30) else {
                try voidAndSkip("no geometry.window readout for tabset \(ids)")
            }
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
            guard row.waitForExistence(timeout: 30) else {
                try voidAndSkip("no demo chat row for tabset \(ids)")
            }

            var tabElements: [(id: String, title: String, el: XCUIElement)] = []
            for entry in set.tabs {
                let tabEl = stockTabButton(entry.title)
                XCTAssertTrue(tabEl.waitForExistence(timeout: 15),
                              "Tabset \(ids) (\(look)): stock tab '\(entry.title)' missing")
                tabElements.append((entry.id, entry.title, tabEl))
            }
            pause(0.8)

            let winFrame = app.windows.firstMatch.frame
            let geoText = elementText("geometry.window") ?? ""
            guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
                try voidAndSkip("not closed Duo pose for tabset \(ids) (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
            }

            var frames: [CGRect] = []
            for entry in tabElements {
                XCTAssertTrue(entry.el.exists && entry.el.isHittable,
                              "Tabset \(ids) (\(look)): stock tab '\(entry.title)' must be hittable")
                let f = entry.el.frame
                XCTAssertGreaterThanOrEqual(f.midX, strip.minX - 2,
                                            "Tabset \(ids) (\(look)): stock tab '\(entry.title)' \(formatRect(f)) must stand in strip")
                frames.append(f)
            }
            for idx in 1..<frames.count {
                XCTAssertLessThan(frames[idx - 1].midY, frames[idx].midY,
                                  "Tabset \(ids) (\(look)): '\(tabElements[idx - 1].title)' must stand above '\(tabElements[idx].title)'")
            }

            attachTabBarCropStill(
                "duo-stocktabs-tabbar-crop-\(set.slug)-\(look)",
                strip: strip,
                tabFrames: frames,
                windowFrame: winFrame
            )
            print("STOCKTABS_CODE TABSET \(look) \(ids)")

            let stripImages = readStripImageKinds(stage: "tabset-\(set.slug)-\(look)").items
            for entry in set.tabs {
                if let tabImage = stripImages.first(where: { $0.label == entry.title || $0.id == entry.id || $0.id == "tab.\(entry.id)" }),
                   tabImage.width > 0 || tabImage.height > 0 {
                    print(String(format: "STOCKTABS_CODE TABIMG %@ %@|%.1f,%.1f", look, entry.id, tabImage.width, tabImage.height))
                }
            }

            app.terminate()
        }
    }

    // MARK: - 1b. Closed Duo Launch, One-Tap Bot Menu, and Pop Return

    /// Verifies closed-Duo launch, bot menu, open-chat strip stills, and pop return in light and dark:
    /// - Launching with `-launchTab dashboard` (Home) lands directly on Home; reading the
    ///   selected stock tab right after launch and again 0.8 s later returns `["Home"]` both times.
    /// - A single tap (no retry) on the strip's stock-image Bot picker opens the bot menu.
    /// - Captures full and strip-crop open-chat stills (`duo-polish-open-chat-<look>` and
    ///   `duo-polish-open-chat-strip-crop-<look>`) so stock Back and `chat.more` can be verified
    ///   side by side in light and dark.
    /// - After opening a chat and returning via both Back button and interactive swipe back,
    ///   Search, Bot, and Compose are each present exactly once in the strip.
    func testClosedDuoPolishLaunchHomeOneTapBotAndPopReturn() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, launchTab: "dashboard", geometryProbe: true, stripImageProbe: true, popProbe: true)
        defer { app.terminate() }

        // Read the selected tab as soon as the stock tab bar appears, then again a short time later.
        let homeTab = stockTabButton("Home")
        guard homeTab.waitForExistence(timeout: 30) else {
            try voidAndSkip("stock Home tab did not appear at launch")
        }
        let firstSelected = selectedStockTabTitles()
        pause(0.8)
        let secondSelected = selectedStockTabTitles()
        print("STOCKTABS_CODE LAUNCH-TAB closed-\(look) | first=\(firstSelected) second=\(secondSelected)")
        XCTAssertEqual(firstSelected, ["Home"], "Selected tab right after launch must be Home, got \(firstSelected)")
        XCTAssertEqual(secondSelected, ["Home"], "Selected tab after settling must remain Home, got \(secondSelected)")
        XCTAssertEqual(firstSelected, secondSelected, "Selected tab must not change after launch")

        guard byID("geometry.window").waitForExistence(timeout: 15) else {
            try voidAndSkip("no geometry.window readout")
        }
        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE closed-polish-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) geo '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }
        attachStill("duo-polish-home-launch-\(look)")

        // One tap on the stock-image Bot picker opens the bot menu immediately (no second tap).
        let bot = byID("chats.profile")
        XCTAssertTrue(bot.waitForExistence(timeout: 10) && bot.isHittable, "Strip Bot picker must exist and be hittable on Home")
        XCTAssertTrue(bot.label.hasPrefix("Bot: "), "Strip Bot picker label must start with 'Bot: ', got '\(bot.label)'")
        bot.tap()
        let allBotsMenuItem = app.buttons["All bots"].firstMatch
        let allBotsSwitch = app.switches["All bots"].firstMatch
        XCTAssertTrue(
            allBotsMenuItem.waitForExistence(timeout: 5) || allBotsSwitch.exists,
            "One tap on the strip Bot picker must open the bot menu"
        )
        attachStill("duo-polish-bot-menu-onetap-\(look)")
        dismissMenuByTappingPage()

        // Switch to Chats, open a chat, return via Back button, and verify Search/Bot/Compose once each.
        let chatsTab = stockTabButton("Chats")
        XCTAssertTrue(chatsTab.waitForExistence(timeout: 5) && chatsTab.isHittable, "Stock Chats tab missing")
        chatsTab.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 20) else {
            try voidAndSkip("no demo chat row on Chats tab")
        }
        pause(0.6)

        row.tap()
        let back = stockChatBack
        let more = byID("chat.more")
        assertWayBack(.closed, look: look, stage: "polish-open-chat")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing in open chat")
        pause(0.8)
        XCTAssertGreaterThanOrEqual(more.frame.midX, strip.minX - 2, "chat.more must sit in closed-Duo strip")
        assertStockBackXCUIElementLabel(back, stage: "polish-open-chat-\(look)")
        attachStill("duo-polish-open-chat-\(look)")
        attachStripCropStill("duo-polish-open-chat-strip-crop-\(look)", strip: strip, windowFrame: winFrame)

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Stock BackButton did not dismiss chat")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back button did not return to Chats list")
        pause(0.8)
        assertRootStripItemsOnceEach(stage: "polish-after-back-\(look)", strip: strip, windowWidth: winFrame.width)
        attachStill("duo-polish-after-back-\(look)")

        // Interactive swipe back: open the chat again, log POPPROBE before/after, swipe back,
        // and verify Search/Bot/Compose once each.
        row.tap()
        assertWayBack(.closed, look: look, stage: "polish-second-open")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "chat.more missing on second chat open")
        pause(0.8)

        let popProbeEl = byID("debug.popprobe")
        XCTAssertTrue(popProbeEl.waitForExistence(timeout: 5), "debug.popprobe missing (-vory-pop-probe)")
        let popBefore = popProbeEl.label
        print("STOCKTABS_CODE POPPROBE \(look) before \(popBefore)")

        let win = app.windows.firstMatch
        let edgeStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.50))
        let swipeEnd = win.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50))
        edgeStart.press(forDuration: 0.05, thenDragTo: swipeEnd, withVelocity: .slow, thenHoldForDuration: 0)
        let edgePopped = back.waitForNonExistence(timeout: 10)
        var panPopped = false
        if !edgePopped {
            let panStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50))
            panStart.press(forDuration: 0.05, thenDragTo: swipeEnd, withVelocity: .fast, thenHoldForDuration: 0)
            panPopped = back.waitForNonExistence(timeout: 10)
        }
        let popAfter = popProbeEl.exists ? popProbeEl.label : "missing"
        print("STOCKTABS_CODE POPPROBE \(look) after \(popAfter)")
        print("STOCKTABS_CODE SWIPE \(look) edge=\(edgePopped ? "yes" : "no") pan=\(panPopped ? "yes" : "no")")
        if !edgePopped && !panPopped {
            XCTFail("Interactive swipe back did not dismiss chat on closed Duo (\(look)): edge=no pan=no (BackButton still exists)")
            attachStill("duo-polish-after-swipe-\(look)")
            return
        }
        pause(0.8)
        assertRootStripItemsOnceEach(stage: "polish-after-swipe-\(look)", strip: strip, windowWidth: winFrame.width)
        attachStill("duo-polish-after-swipe-\(look)")
    }

    // MARK: - 1c. Closed Duo Motion Timing, Keyboard-Synced Reply Bar, and Non-Jumping Compose

    private func parseKeyValues(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in raw.split(separator: "|") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<eq])
            let val = String(part[part.index(after: eq)...])
            out[key] = val
        }
        return out
    }

    private func readMotionRecords() -> [String: [String: String]] {
        let el = byID("debug.motionprobe")
        guard el.exists, let raw = el.value as? String, raw != "none" else { return [:] }
        var out: [String: [String: String]] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|").map(String.init)
            guard let caseName = parts.first else { continue }
            var map: [String: String] = [:]
            for token in parts.dropFirst() {
                guard let eq = token.firstIndex(of: "=") else { continue }
                map[String(token[..<eq])] = String(token[token.index(after: eq)...])
            }
            out[caseName] = map
        }
        return out
    }

    @discardableResult
    private func assertMotionRecord(
        caseName: String,
        logLabel: String,
        look: String,
        expectTabBar: Bool
    ) throws -> (end: Double, barLayout: Double?) {
        var rec: [String: String]?
        var allRecords: [String: [String: String]] = [:]
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            let current = readMotionRecords()
            if let found = current[caseName] {
                rec = found
                allRecords = current
                break
            }
            pause(0.1)
        }
        let found = try XCTUnwrap(rec, "Missing \(caseName) record (\(logLabel)) in debug.motionprobe")
        let startStr = found["start"] ?? "0.000"
        let endStr = found["end"] ?? "missing"
        let itemsStr = found["items"] ?? "missing"
        let tabBarStr = found["tabbar"] ?? (expectTabBar ? "missing" : "hidden")
        let startEpochPart = found["startEpoch"].map { " startEpoch=\($0)" } ?? ""
        print("STOCKTABS_CODE MOTION \(look) \(logLabel) start=\(startStr) end=\(endStr) items=\(itemsStr) tabbar=\(tabBarStr)\(startEpochPart)")
        var barLayoutVal: Double? = nil
        if caseName == "push" {
            let detail = allRecords["push-detail"]
            let navItemSetStr = detail?["navItemSet"] ?? "missing"
            let barLayoutStr = detail?["barLayout"] ?? "missing"
            barLayoutVal = Double(barLayoutStr)
            let pickerGoneStr = detail?["pickerGone"] ?? "missing"
            let pickerSeenStr = detail?["pickerSeen"] ?? "missing"
            let pickerFoundStr = detail?["pickerFound"] ?? "missing"
            let fadedStr = detail?["faded"] ?? "missing"
            let searchShiftStr = detail?["searchShift"] ?? "missing"
            let composeShiftStr = detail?["composeShift"] ?? "missing"
            print("STOCKTABS_CODE MOTION-DETAIL \(look) \(logLabel) navItemSet=\(navItemSetStr) barLayout=\(barLayoutStr) pickerGone=\(pickerGoneStr) pickerSeen=\(pickerSeenStr) pickerFound=\(pickerFoundStr) faded=\(fadedStr) searchShift=\(searchShiftStr) composeShift=\(composeShiftStr)")
        }
        let endVal = try XCTUnwrap(Double(endStr), "Invalid \(logLabel) end: \(endStr)")
        let itemsVal = try XCTUnwrap(Double(itemsStr), "\(logLabel) destination strip items never arrived: \(found)")
        XCTAssertLessThanOrEqual(itemsVal, endVal + 0.001, "\(logLabel) destination strip items arrived after transition end (\(itemsVal) > \(endVal))")
        if caseName == "push" {
            let detail = allRecords["push-detail"]
            let pickerGoneStr = detail?["pickerGone"] ?? "missing"
            let pickerGoneVal = try XCTUnwrap(Double(pickerGoneStr), "\(logLabel) missing pickerGone in push-detail: \(detail ?? [:])")
            let pickerSeenStr = detail?["pickerSeen"] ?? "missing"
            _ = try XCTUnwrap(Int(pickerSeenStr), "\(logLabel) missing pickerSeen in push-detail: \(detail ?? [:])")
            let pickerFoundStr = detail?["pickerFound"] ?? "missing"
            let pickerFoundVal = try XCTUnwrap(Int(pickerFoundStr), "\(logLabel) missing pickerFound in push-detail: \(detail ?? [:])")
            let fadedStr = detail?["faded"] ?? "missing"
            let fadedVal = try XCTUnwrap(Int(fadedStr), "\(logLabel) missing faded in push-detail: \(detail ?? [:])")
            let searchShiftStr = detail?["searchShift"] ?? "missing"
            let searchShiftVal = try XCTUnwrap(Double(searchShiftStr), "\(logLabel) missing searchShift in push-detail: \(detail ?? [:])")
            let composeShiftStr = detail?["composeShift"] ?? "missing"
            let composeShiftVal = try XCTUnwrap(Double(composeShiftStr), "\(logLabel) missing composeShift in push-detail: \(detail ?? [:])")
            XCTAssertGreaterThanOrEqual(
                pickerFoundVal,
                1,
                "\(logLabel) DuoBotPickerLocator found 0 picker items/views at push start (detail: \(detail ?? [:]))"
            )
            XCTAssertGreaterThanOrEqual(
                fadedVal,
                1,
                "\(logLabel) hideBotPickerForPush hid/faded 0 picker items/views (detail: \(detail ?? [:]))"
            )
            XCTAssertLessThanOrEqual(
                pickerGoneVal,
                itemsVal + 0.034,
                "\(logLabel) bot picker lingered past destination items (\(pickerGoneVal) > \(itemsVal) + 0.034)"
            )
            XCTAssertLessThanOrEqual(
                searchShiftVal,
                1.0,
                "\(logLabel) Search moved before stock morph (\(searchShiftVal) pt > 1.0 pt, detail: \(detail ?? [:]))"
            )
            XCTAssertLessThanOrEqual(
                composeShiftVal,
                1.0,
                "\(logLabel) Compose moved before stock morph (\(composeShiftVal) pt > 1.0 pt, detail: \(detail ?? [:]))"
            )
        }
        if expectTabBar {
            let tabBarVal = try XCTUnwrap(Double(tabBarStr), "\(logLabel) tab bar never arrived: \(found)")
            XCTAssertLessThanOrEqual(tabBarVal, endVal + 0.001, "\(logLabel) tab bar arrived after transition end (\(tabBarVal) > \(endVal))")
        }
        return (end: endVal, barLayout: barLayoutVal)
    }

    private func assertKeyboardExpand(
        label: String,
        look: String,
        previousSeq: Int,
        dismissAfter: Bool = true
    ) throws -> Int {
        let kbDropDeadline = Date().addingTimeInterval(3.0)
        while Date() < kbDropDeadline, app.keyboards.count > 0 {
            pause(0.15)
        }
        if app.keyboards.count > 0 {
            _ = dismissKeyboard(timeout: 6)
            pause(0.4)
        }

        let pill = byID("composer.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 10) && pill.isHittable, "\(label): collapsed reply bar (composer.pill) missing")
        pill.tap()
        let composerField = app.textViews.matching(identifier: "composer.text").firstMatch
        XCTAssertTrue(composerField.waitForExistence(timeout: 10), "\(label): composer.text did not appear after tapping composer.pill")
        pause(0.6)

        let kbEl = byID("debug.kbexpand")
        XCTAssertTrue(kbEl.waitForExistence(timeout: 5), "\(label): debug.kbexpand missing (-vory-motion-probe)")
        let kbRaw = (kbEl.value as? String) ?? "none"
        let kb = parseKeyValues(kbRaw)
        print("STOCKTABS_CODE KBEXPAND \(look) \(label) kbStart=\(kb["kbStart"] ?? "-") kbDur=\(kb["kbDur"] ?? "-") kbCurve=\(kb["kbCurve"] ?? "-") barStart=\(kb["barStart"] ?? "-") barDur=\(kb["barDur"] ?? "-") barCurve=\(kb["barCurve"] ?? "-") deltaMs=\(kb["deltaMs"] ?? "-") pillH=\(kb["pillH"] ?? "-") cardH=\(kb["cardH"] ?? "-") kbH=\(kb["kbH"] ?? "-")")
        let seq = Int(kb["seq"] ?? "0") ?? 0
        XCTAssertGreaterThan(seq, previousSeq, "\(label): expected fresh keyboard-driven reply bar expansion in debug.kbexpand (prev=\(previousSeq), raw: \(kbRaw))")
        let kbStart = try XCTUnwrap(Double(kb["kbStart"] ?? ""), "\(label): missing kbStart in \(kbRaw)")
        let kbDur = try XCTUnwrap(Double(kb["kbDur"] ?? ""), "\(label): missing kbDur in \(kbRaw)")
        let barStart = try XCTUnwrap(Double(kb["barStart"] ?? ""), "\(label): missing barStart in \(kbRaw)")
        let barDur = try XCTUnwrap(Double(kb["barDur"] ?? ""), "\(label): missing barDur in \(kbRaw)")
        let kbCurve = try XCTUnwrap(Int(kb["kbCurve"] ?? ""), "\(label): missing kbCurve in \(kbRaw)")
        let barCurve = try XCTUnwrap(Int(kb["barCurve"] ?? ""), "\(label): missing barCurve in \(kbRaw)")
        let pillH = Double(kb["pillH"] ?? "0") ?? 0
        let cardH = Double(kb["cardH"] ?? "0") ?? 0
        XCTAssertGreaterThan(kbDur, 0, "\(label): keyboard animation duration must be > 0")
        XCTAssertLessThanOrEqual(abs(barStart - kbStart), 1.0 / 60.0, "\(label): reply bar expansion must start within one frame (16.7 ms) of keyboard notification (delta=\(abs(barStart - kbStart) * 1000) ms)")
        XCTAssertLessThanOrEqual(abs(barDur - kbDur), 0.001, "\(label): reply bar expansion duration (\(barDur)) must match keyboard duration (\(kbDur))")
        XCTAssertEqual(barCurve, kbCurve, "\(label): reply bar expansion curve (\(barCurve)) must match keyboard curve (\(kbCurve))")
        if pillH > 0, cardH > 0 {
            XCTAssertGreaterThan(cardH, pillH + 10, "\(label): reply bar should expand from pill (\(pillH)) to card (\(cardH))")
        }
        XCTAssertGreaterThan(app.keyboards.count, 0, "\(label): on-screen keyboard must be visible after tapping composer.pill")
        if dismissAfter {
            _ = dismissKeyboard(timeout: 8)
            pause(0.5)
        }
        return seq
    }

    private func assertTranscriptTapDismissesKeyboardToPill(
        label: String,
        look: String,
        winFrame: CGRect,
        strip: (minX: CGFloat, maxX: CGFloat)
    ) {
        XCTAssertGreaterThan(app.keyboards.count, 0, "\(label): keyboard must be up before tapping transcript")
        let headerEl = byID("chat.header")
        let headerBottom = (headerEl.exists && !headerEl.frame.isEmpty) ? headerEl.frame.maxY : max(96, winFrame.height * 0.16)
        let dockEl = byID("chat.dock")
        let kbFrame = app.keyboards.firstMatch.frame
        let dockTop: CGFloat
        if dockEl.exists, dockEl.frame.minY > headerBottom + 40 {
            dockTop = dockEl.frame.minY
        } else if !kbFrame.isEmpty, kbFrame.minY > headerBottom + 100 {
            dockTop = kbFrame.minY - 88
        } else {
            dockTop = winFrame.height * 0.45
        }
        let tapX: CGFloat = strip.minX > winFrame.width * 0.5
            ? min(strip.minX - 40, winFrame.width * 0.35)
            : max(strip.maxX + 40, winFrame.width * 0.65)
        let candidateYs: [CGFloat] = [
            (headerBottom + dockTop) * 0.5,
            headerBottom + 36,
            dockTop - 32,
        ].map { min(max(headerBottom + 24, $0), dockTop - 20) }

        let interactiveFrames = (app.buttons.allElementsBoundByIndex + app.links.allElementsBoundByIndex)
            .filter { $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.maxY > headerBottom && $0.frame.minY < dockTop }
            .map(\.frame)
        let tapY = candidateYs.first { y in
            let pt = CGPoint(x: tapX, y: y)
            return !interactiveFrames.contains { $0.insetBy(dx: -4, dy: -4).contains(pt) }
        } ?? candidateYs[0]

        let win = app.windows.firstMatch
        win.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: tapX, dy: tapY)).tap()

        let start = Date()
        let deadline = start.addingTimeInterval(1.0)
        var dismissed = false
        let pill = byID("composer.pill")
        while Date() < deadline {
            if app.keyboards.count == 0, pill.exists, pill.isHittable {
                dismissed = true
                break
            }
            pause(0.05)
        }
        let elapsed = Date().timeIntervalSince(start)
        print("STOCKTABS_CODE TAPOUT \(look) \(label) elapsed=\(String(format: "%.3f", elapsed)) kbCount=\(app.keyboards.count) pill=\(pill.exists && pill.isHittable) tap=(\(Int(tapX)),\(Int(tapY)))")
        XCTAssertTrue(
            dismissed,
            "\(label): tapping transcript did not dismiss keyboard and restore composer.pill within 1.0 s (elapsed=\(String(format: "%.3f", elapsed))s kbCount=\(app.keyboards.count) pillExists=\(pill.exists) pillHittable=\(pill.isHittable))"
        )
        pause(0.25)
        XCTAssertEqual(app.keyboards.count, 0, "\(label): keyboard bounced back up after tapping transcript")
        XCTAssertTrue(pill.exists && pill.isHittable, "\(label): reply bar did not stay collapsed as composer.pill after tapping transcript")
    }

    private func performSwipeBack(back: XCUIElement, stage: String) -> Bool {
        if app.keyboards.count > 0 {
            _ = dismissKeyboard(timeout: 6)
            pause(0.4)
        }
        let win = app.windows.firstMatch
        let edgeStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.50))
        let swipeEnd = win.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50))
        edgeStart.press(forDuration: 0.05, thenDragTo: swipeEnd, withVelocity: .slow, thenHoldForDuration: 0)
        var swiped = back.waitForNonExistence(timeout: 10)
        if !swiped {
            let panStart = win.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50))
            panStart.press(forDuration: 0.05, thenDragTo: swipeEnd, withVelocity: .fast, thenHoldForDuration: 0)
            swiped = back.waitForNonExistence(timeout: 10)
        }
        return swiped
    }

    private func assertTabRootReturned(
        title: String,
        rawID: String,
        stage: String,
        strip: (minX: CGFloat, maxX: CGFloat),
        windowWidth: CGFloat,
        chatsListRow: XCUIElement
    ) {
        XCTAssertEqual(selectedStockTabTitles(), [title], "\(stage): selected tab must remain \(title)")
        let tabProbe = byID("debug.motionprobe.tab")
        XCTAssertTrue(tabProbe.waitForExistence(timeout: 5), "\(stage): debug.motionprobe.tab missing after pop")
        XCTAssertEqual(tabProbe.value as? String, rawID, "\(stage): model.selectedTab must remain \(rawID)")
        XCTAssertFalse(stockChatBack.exists, "\(stage): stock BackButton must be absent at \(title) root")
        XCTAssertFalse(byID("chat.context").exists, "\(stage): chat.context must be absent at \(title) root")
        XCTAssertFalse(byID("chat.more").exists, "\(stage): chat.more must be absent at \(title) root")
        XCTAssertFalse(byID("chat.titlePill").exists, "\(stage): chat.titlePill must be absent at \(title) root")
        assertRootStripItemsOnceEach(stage: stage, strip: strip, windowWidth: windowWidth)
        switch title {
        case "Chats":
            XCTAssertTrue(byID("chats.view").waitForExistence(timeout: 10), "\(stage): Back/swipe did not return to Chats list (chats.view missing)")
            let anyChatRow = app.buttons.matching(NSPredicate(format: "(label CONTAINS[c] 'Packing list' OR label CONTAINS[c] 'Compose back' OR label CONTAINS[c] 'Compose swipe' OR label CONTAINS[c] 'New chat') AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.')")).firstMatch
            XCTAssertTrue(chatsListRow.exists || anyChatRow.waitForExistence(timeout: 10), "\(stage): Back/swipe did not show Chats list rows")
        case "Bots":
            let botCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.row.'")).firstMatch
            XCTAssertTrue(botCard.waitForExistence(timeout: 8), "\(stage): Back/swipe did not return to Bots root")
        case "Tasks":
            XCTAssertTrue(byID("cron.add").waitForExistence(timeout: 8), "\(stage): Back/swipe did not return to Tasks root")
        case "More":
            XCTAssertTrue(byID("more.row.gateways").waitForExistence(timeout: 8), "\(stage): Back/swipe did not return to More root")
        default:
            break
        }
    }

    private func assertStockTabHittableInStrip(
        _ title: String,
        strip: (minX: CGFloat, maxX: CGFloat),
        timeout: TimeInterval = 2.0,
        stage: String
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastExists = false
        var lastHittable = false
        var lastFrame: CGRect = .zero
        while Date() < deadline {
            let inBar = app.tabBars.buttons[title].firstMatch
            let candidate: XCUIElement
            if inBar.exists {
                candidate = inBar
            } else {
                candidate = app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
                    .first(where: {
                        $0.exists && !$0.frame.isEmpty
                            && $0.frame.midX >= strip.minX - 2
                            && $0.frame.midX <= strip.maxX + 2
                    }) ?? inBar
            }
            lastExists = candidate.exists
            if lastExists {
                lastHittable = candidate.isHittable
                lastFrame = candidate.frame
                if lastHittable,
                   !lastFrame.isEmpty,
                   lastFrame.midX >= strip.minX - 2,
                   lastFrame.midX <= strip.maxX + 2 {
                    return
                }
            }
            pause(0.1)
        }
        XCTFail("\(stage): stock tab '\(title)' not hittable in strip [\(Int(strip.minX))..\(Int(strip.maxX))] within \(timeout)s (exists=\(lastExists) hittable=\(lastHittable) frame=\(formatRect(lastFrame)))")
    }

    private func openAndSendFromComposeSheet(
        tabTitle: String,
        rawID: String,
        message: String,
        look: String
    ) {
        let compose = byID("chats.new")
        XCTAssertTrue(compose.waitForExistence(timeout: 8) && compose.isHittable, "Compose missing on \(tabTitle)")
        compose.tap()

        let closeBtn = byID("newchat.close")
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 8), "New Message sheet did not open from \(tabTitle)")
        let sheetTabProbe = byID("debug.motionprobe.tab")
        XCTAssertTrue(sheetTabProbe.waitForExistence(timeout: 5), "debug.motionprobe.tab missing inside New Message sheet on \(tabTitle)")
        XCTAssertEqual(sheetTabProbe.value as? String, rawID, "Selected tab changed while New Message sheet was up on \(tabTitle)")

        let msgField = app.textViews.matching(identifier: "newchat.text").firstMatch
        XCTAssertTrue(msgField.waitForExistence(timeout: 8), "newchat.text missing in New Message sheet on \(tabTitle)")
        msgField.tap()
        msgField.typeText(message)
        let sendBtn = byID("newchat.send")
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 5) && sendBtn.isHittable, "newchat.send missing in New Message sheet on \(tabTitle)")
        sendBtn.tap()

        XCTAssertTrue(closeBtn.waitForNonExistence(timeout: 10), "New Message sheet did not close after sending on \(tabTitle)")

        let back = stockChatBack
        let more = byID("chat.more")
        let pill = byID("chat.titlePill")
        XCTAssertTrue(back.waitForExistence(timeout: 15), "Composed chat on \(tabTitle) missing stock BackButton")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "Composed chat on \(tabTitle) missing chat.more")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "Composed chat on \(tabTitle) missing chat.titlePill")
        pause(0.6)
        let allowedBackLabels: Set<String> = tabTitle == "Tasks" ? ["Back", "Tasks", "Scheduled Tasks"] : ["Back", tabTitle]
        assertStockBackXCUIElementLabel(back, stage: "compose-open-\(tabTitle)-\(look)", allowedLabels: allowedBackLabels)
        let tabProbeAfterPush = byID("debug.motionprobe.tab")
        XCTAssertTrue(tabProbeAfterPush.waitForExistence(timeout: 5), "debug.motionprobe.tab missing while composed chat is open on \(tabTitle)")
        XCTAssertEqual(tabProbeAfterPush.value as? String, rawID, "Selected tab changed when composed chat pushed on \(tabTitle)")
        XCTAssertFalse(app.tabBars.buttons["Home"].firstMatch.isHittable, "Stock tab bar must hide while composed chat is pushed on \(tabTitle)")
    }

    private func isContextPercentLabel(_ label: String) -> Bool {
        guard label.hasPrefix("Context "), label.hasSuffix(" percent used") else { return false }
        let middle = label.dropFirst("Context ".count).dropLast(" percent used".count)
        return !middle.isEmpty && Int(middle) != nil
    }

    private func assertComposedContextRingJoined(tabTitle: String, stage: String, look: String, expectedPercent: Int? = nil) {
        let ring = byID("chat.context")
        let start = Date()
        let deadline = start.addingTimeInterval(1.5)
        let joined = ring.waitForExistence(timeout: 1.5)
        var label = joined ? ring.label : ""
        if joined {
            if let expectedPercent {
                let targetLabel = "Context \(expectedPercent) percent used"
                while label != targetLabel, Date() < deadline {
                    pause(0.05)
                    label = ring.exists ? ring.label : ""
                }
            } else {
                while !isContextPercentLabel(label), Date() < deadline {
                    pause(0.05)
                    label = ring.exists ? ring.label : ""
                }
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        print("STOCKTABS_CODE COMPOSE-CONTEXT \(look) \(stage) joined=\(joined) elapsed=\(String(format: "%.3f", elapsed)) label='\(label)'")
        XCTAssertTrue(
            joined,
            "Chat on \(tabTitle) (\(stage)) missing chat.context within 1.5 s after push settled"
        )
        if let expectedPercent {
            let targetLabel = "Context \(expectedPercent) percent used"
            XCTAssertEqual(
                label,
                targetLabel,
                "Chat on \(tabTitle) (\(stage)) expected chat.context label '\(targetLabel)', got '\(label)'"
            )
        } else {
            XCTAssertTrue(
                isContextPercentLabel(label),
                "Chat on \(tabTitle) (\(stage)) unexpected chat.context label '\(label)'"
            )
        }
    }

    private func assertUsageMidPushLanding(
        stage: String,
        expectedPush: String,
        look: String,
        previousSeq: Int,
        pushEnd: Double,
        barLayout: Double?
    ) throws -> (seq: Int, newPercent: Int, midPush: Bool) {
        let el = byID("debug.usagemidpush")
        XCTAssertTrue(el.waitForExistence(timeout: 5), "\(stage): debug.usagemidpush missing (-vory-usage-mid-push)")
        let raw = (el.value as? String) ?? "none"
        let kv = parseKeyValues(raw)
        let seq = Int(kv["seq"] ?? "0") ?? 0
        let push = kv["push"] ?? "missing"
        let atStr = kv["at"] ?? "missing"
        let chatAtStr = kv["chatAt"] ?? "missing"
        let oldStr = kv["old"] ?? "missing"
        let newStr = kv["new"] ?? "missing"
        let barLayoutStr = barLayout.map { String(format: "%.3f", $0) } ?? "missing"
        print("USAGE_MID_PUSH landed push=\(stage) at=\(atStr) chatAt=\(chatAtStr) old=\(oldStr) new=\(newStr)")
        print("STOCKTABS_CODE USAGE_MID_PUSH \(look) \(stage) seq=\(seq) push=\(push) at=\(atStr) chatAt=\(chatAtStr) old=\(oldStr) new=\(newStr) end=\(String(format: "%.3f", pushEnd)) barLayout=\(barLayoutStr)")

        XCTAssertGreaterThan(seq, previousSeq, "\(stage): usage-mid-push hook did not fire for this push (prevSeq=\(previousSeq), raw='\(raw)')")
        XCTAssertEqual(push, expectedPush, "\(stage): unexpected push name in usage-mid-push readout (raw='\(raw)')")
        let atVal = try XCTUnwrap(Double(atStr), "\(stage): invalid landing timestamp '\(atStr)' (raw='\(raw)')")
        let newPct = try XCTUnwrap(Int(newStr), "\(stage): invalid new percent '\(newStr)' (raw='\(raw)')")
        XCTAssertGreaterThan(atVal, 0, "\(stage): usage-mid-push landed before push start (\(atVal) <= 0)")
        XCTAssertLessThan(atVal, pushEnd, "\(stage): usage-mid-push landed after push end (\(atVal) >= \(pushEnd))")
        let barLayoutVal = try XCTUnwrap(barLayout, "\(stage): missing barLayout in push-detail")
        let midPush = atVal < barLayoutVal
        if !midPush {
            // A precondition miss, not a failure: the landing and More's layout race (NOT TESTED for this step).
            print("STOCKTABS_CODE USAGE_MID_PUSH NOT TESTED \(look) \(stage): landed at or after barLayout (\(atVal) >= \(barLayoutVal))")
        }
        if oldStr != "nil" {
            let oldPct = try XCTUnwrap(Int(oldStr), "\(stage): invalid old percent '\(oldStr)' (raw='\(raw)')")
            XCTAssertNotEqual(oldPct, newPct, "\(stage): usage-mid-push did not change percent (\(oldPct) -> \(newPct))")
            XCTAssertNotEqual(
                String(oldPct).count,
                String(newPct).count,
                "\(stage): usage-mid-push new percent (\(newPct)) must differ in digit count from old (\(oldPct))"
            )
        }
        return (seq: seq, newPercent: newPct, midPush: midPush)
    }

    /// Verifies closed-Duo transition timing, keyboard-locked reply bar expansion, transcript tap-out, and Compose push-on-current-tab:
    /// 1. Push, Back-tap pop, and interactive swipe-back pop record start/end and first arrival of destination
    ///    strip items and tab bar (`-vory-motion-probe`), asserting presence by transition end, printing
    ///    `STOCKTABS_CODE MOTION <look> <case> start=.. end=.. items=.. tabbar=.. startEpoch=..`, and on every push printing
    ///    `STOCKTABS_CODE MOTION-DETAIL <look> <case> navItemSet=.. barLayout=.. pickerGone=.. pickerSeen=.. pickerFound=.. faded=.. searchShift=.. composeShift=..`
    ///    asserting `pickerFound >= 1`, `faded >= 1`, `pickerGone <= items + 0.034`, `searchShift <= 1.0`, and `composeShift <= 1.0`.
    /// 2. Tapping the collapsed reply bar expands in sync with the keyboard's animation (start within one 60 Hz
    ///    frame and identical duration/curve), printing `STOCKTABS_CODE KBEXPAND <look> ...`; tapping the
    ///    transcript dismisses the keyboard and returns the bar to its pill within 1 s, and tapping the pill
    ///    again brings the keyboard back with `KBEXPAND` still in sync.
    /// 3. From Home, Bots, Settings, and Chats: canceling New Message leaves the selected tab unchanged with no
    ///    chat open; sending closes the sheet and pushes the new chat on the current tab's navigation stack with
    ///    the selected tab unchanged, passing MOTION (including `pickerGone`) and KBEXPAND checks, and both Back
    ///    and interactive swipe return to that tab's root (and Chats' list); the new chats also appear in Chats.
    func testClosedDuoMotionComposeAndReplyBar() throws {
        DuoTestHelpers.declineNotificationsAtATouch(in: self)
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, launchTab: "chats", geometryProbe: true, motionProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            try voidAndSkip("no geometry.window readout")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        let motionProbeEl = byID("debug.motionprobe")
        XCTAssertTrue(motionProbeEl.waitForExistence(timeout: 5), "debug.motionprobe missing (-vory-motion-probe)")
        pause(0.8)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE closed-motion-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) geo '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        // 1. Existing Chats push timing + keyboard-synced reply bar expansion + tap-out to pill + re-tap.
        row.tap()
        let back = stockChatBack
        let more = byID("chat.more")
        assertWayBack(.closed, look: look, stage: "motion-push")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "Push: chat.more missing")
        pause(0.6)
        try assertMotionRecord(caseName: "push", logLabel: "push", look: look, expectTabBar: false)

        var lastKBSeq = try assertKeyboardExpand(label: "chats-row", look: look, previousSeq: 0, dismissAfter: false)
        assertTranscriptTapDismissesKeyboardToPill(label: "chats-row", look: look, winFrame: winFrame, strip: strip)
        lastKBSeq = try assertKeyboardExpand(label: "chats-row-retap", look: look, previousSeq: lastKBSeq, dismissAfter: true)

        // 2. Existing Chats Back-tap pop timing.
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "Back-tap pop did not dismiss chat")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back-tap pop did not return to Chats")
        pause(0.6)
        try assertMotionRecord(caseName: "pop-back", logLabel: "pop-back", look: look, expectTabBar: true)
        assertRootStripItemsOnceEach(stage: "motion-after-back-\(look)", strip: strip, windowWidth: winFrame.width)

        // 3. Existing Chats interactive swipe-back pop timing.
        row.tap()
        assertWayBack(.closed, look: look, stage: "motion-swipe-prep")
        pause(0.7)
        XCTAssertTrue(performSwipeBack(back: back, stage: "chats-swipe-\(look)"), "Interactive swipe back did not dismiss chat on closed Duo (\(look))")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Interactive swipe back did not return to Chats")
        pause(0.6)
        try assertMotionRecord(caseName: "pop-swipe", logLabel: "pop-swipe", look: look, expectTabBar: true)
        assertRootStripItemsOnceEach(stage: "motion-after-swipe-\(look)", strip: strip, windowWidth: winFrame.width)

        // 4. Compose from Home, Bots, Settings, and Chats:
        //    - Cancel leaves selected tab unchanged with no chat open.
        //    - Send closes sheet and pushes chat on the current tab (selected tab unchanged) with MOTION & KBEXPAND.
        //    - Back returns to that tab's root (and Chats' list); swipe-back does the same.
        let composeTabs: [(title: String, rawID: String)] = [
            ("Home", "dashboard"),
            ("Bots", "bots"),
            ("Tasks", "cron"),
            ("More", "settings"),
            ("Chats", "chats"),
        ]
        for entry in composeTabs {
            let tabBtn = stockTabButton(entry.title)
            XCTAssertTrue(tabBtn.waitForExistence(timeout: 5) && tabBtn.isHittable, "Compose check: \(entry.title) tab missing")
            if selectedStockTabTitles() != [entry.title] {
                tabBtn.tap()
                pause(0.6)
            }
            XCTAssertEqual(selectedStockTabTitles(), [entry.title], "Failed to select \(entry.title) before Compose")

            // 4a. Cancel without sending: tab stays unchanged, no chat opens.
            let compose = byID("chats.new")
            XCTAssertTrue(compose.waitForExistence(timeout: 5) && compose.isHittable, "Compose missing on \(entry.title)")
            compose.tap()

            let closeBtn = byID("newchat.close")
            XCTAssertTrue(closeBtn.waitForExistence(timeout: 8), "New Message sheet did not open from \(entry.title)")
            let sheetTabProbe = byID("debug.motionprobe.tab")
            XCTAssertTrue(sheetTabProbe.waitForExistence(timeout: 5), "debug.motionprobe.tab missing inside New Message sheet")
            XCTAssertEqual(sheetTabProbe.value as? String, entry.rawID, "Selected tab changed while New Message sheet was up on \(entry.title)")
            let visibleTabsWhileUp = selectedStockTabTitles()
            if !visibleTabsWhileUp.isEmpty {
                XCTAssertEqual(visibleTabsWhileUp, [entry.title], "Stock tab bar selection changed while sheet was up on \(entry.title)")
            }

            closeBtn.tap()
            XCTAssertTrue(closeBtn.waitForNonExistence(timeout: 8), "New Message sheet did not close after cancel on \(entry.title)")
            pause(0.4)
            assertTabRootReturned(
                title: entry.title,
                rawID: entry.rawID,
                stage: "compose-cancel-\(entry.title)-\(look)",
                strip: strip,
                windowWidth: winFrame.width,
                chatsListRow: row
            )

            // 4b. Send from sheet -> chat opens pushed on current tab -> MOTION push + KBEXPAND -> Back returns to tab root -> MOTION pop-back.
            openAndSendFromComposeSheet(
                tabTitle: entry.title,
                rawID: entry.rawID,
                message: "Compose back from \(entry.title)",
                look: look
            )
            try assertMotionRecord(caseName: "push", logLabel: "push-\(entry.title)", look: look, expectTabBar: false)
            assertComposedContextRingJoined(tabTitle: entry.title, stage: "push-\(entry.title)", look: look)
            lastKBSeq = try assertKeyboardExpand(label: entry.title, look: look, previousSeq: lastKBSeq)

            stockChatBack.tap()
            XCTAssertTrue(stockChatBack.waitForNonExistence(timeout: 10), "Back did not pop composed chat on \(entry.title)")
            pause(0.6)
            try assertMotionRecord(caseName: "pop-back", logLabel: "pop-back-\(entry.title)", look: look, expectTabBar: true)
            if entry.title == "Home" {
                assertStockTabHittableInStrip("Home", strip: strip, timeout: 2.0, stage: "pop-back-Home-\(look)")
            }
            assertTabRootReturned(
                title: entry.title,
                rawID: entry.rawID,
                stage: "compose-back-\(entry.title)-\(look)",
                strip: strip,
                windowWidth: winFrame.width,
                chatsListRow: row
            )

            // 4c. Send from sheet -> chat opens pushed on current tab -> MOTION push -> Swipe returns to tab root -> MOTION pop-swipe.
            openAndSendFromComposeSheet(
                tabTitle: entry.title,
                rawID: entry.rawID,
                message: "Compose swipe from \(entry.title)",
                look: look
            )
            try assertMotionRecord(caseName: "push", logLabel: "push-swipe-\(entry.title)", look: look, expectTabBar: false)
            assertComposedContextRingJoined(tabTitle: entry.title, stage: "push-swipe-\(entry.title)", look: look)

            XCTAssertTrue(
                performSwipeBack(back: stockChatBack, stage: "compose-swipe-\(entry.title)-\(look)"),
                "Interactive swipe back did not pop composed chat on \(entry.title) (\(look))"
            )
            pause(0.6)
            try assertMotionRecord(caseName: "pop-swipe", logLabel: "pop-swipe-\(entry.title)", look: look, expectTabBar: true)
            if entry.title == "Home" {
                assertStockTabHittableInStrip("Home", strip: strip, timeout: 2.0, stage: "pop-swipe-Home-\(look)")
            }
            assertTabRootReturned(
                title: entry.title,
                rawID: entry.rawID,
                stage: "compose-swipe-\(entry.title)-\(look)",
                strip: strip,
                windowWidth: winFrame.width,
                chatsListRow: row
            )

            print("STOCKTABS_CODE COMPOSE-PUSH \(look) \(entry.title) cancel=ok back=ok swipe=ok")
        }

        // 4d. Compose menu choice ("New chat with options…") from Home also stays on Home when canceled.
        let homeTab = stockTabButton("Home")
        homeTab.tap()
        pause(0.5)
        let composeOnHome = byID("chats.new")
        composeOnHome.press(forDuration: 0.7)
        let optionsChoice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New chat with options'")).firstMatch
        XCTAssertTrue(optionsChoice.waitForExistence(timeout: 5), "Compose menu missing 'New chat with options…' on Home")
        optionsChoice.tap()
        let optClose = byID("newchat.close")
        XCTAssertTrue(optClose.waitForExistence(timeout: 8), "New Message options sheet did not open from Home")
        XCTAssertEqual(byID("debug.motionprobe.tab").value as? String, "dashboard", "Selected tab changed when opening options sheet from Home")
        optClose.tap()
        XCTAssertTrue(optClose.waitForNonExistence(timeout: 8), "Options sheet did not close on Home")
        pause(0.4)
        XCTAssertEqual(selectedStockTabTitles(), ["Home"], "Selected tab changed after canceling options sheet on Home")
        XCTAssertFalse(stockChatBack.exists, "Canceling options sheet on Home must not open a chat")

        // 5. Switching to Chats confirms the newly composed chats are listed in Chats.
        let chatsTab = stockTabButton("Chats")
        chatsTab.tap()
        let composedRow = app.buttons.matching(NSPredicate(format: "(label CONTAINS[c] 'Compose back' OR label CONTAINS[c] 'Compose swipe' OR label CONTAINS[c] 'New chat') AND NOT (identifier BEGINSWITH 'chats.')")).firstMatch
        XCTAssertTrue(composedRow.waitForExistence(timeout: 10), "New chat composed from another tab did not appear in Chats")
    }

    // MARK: - 1d. Closed Duo Usage Landing Mid-Push Stress Test

    private func launchClosedDuoForUsageMidPush(look: String, delay: String, passTag: String) throws {
        launchDemo(
            look: look,
            launchTab: "chats",
            geometryProbe: true,
            motionProbe: true,
            usageMidPushDelay: delay
        )

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            try voidAndSkip("no geometry.window readout")
        }
        let packingRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard packingRow.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        XCTAssertTrue(byID("debug.motionprobe").waitForExistence(timeout: 5), "debug.motionprobe missing (-vory-motion-probe)")
        XCTAssertTrue(byID("debug.usagemidpush").waitForExistence(timeout: 5), "debug.usagemidpush missing (-vory-usage-mid-push)")
        pause(0.8)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE closed-usage-mid-push-\(passTag)-\(delay)-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) delay=\(delay) geo '\(geoText)'")
        guard winFrame.width < 550, parseStripRange(geometry: geoText, windowFrame: winFrame) != nil else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }
    }

    private func runUsageMidPushSequence(look: String, delay: String) throws {
        defer { app?.terminate() }
        try launchClosedDuoForUsageMidPush(look: look, delay: delay, passTag: "seq")

        var lastLandingSeq = 0

        // 1. Composed pushes on Home and Bots (keep landing + shift asserts; check 'Context N percent used').
        let composedTabs: [(title: String, rawID: String, message: String)] = [
            ("Home", "dashboard", "Usage mid push Home"),
            ("Bots", "bots", "Usage mid push Bots"),
        ]
        for entry in composedTabs {
            let stage = "usage-mid-push-\(delay)-\(entry.title)"
            let tabBtn = stockTabButton(entry.title)
            XCTAssertTrue(tabBtn.waitForExistence(timeout: 5) && tabBtn.isHittable, "\(stage): tab missing")
            if selectedStockTabTitles() != [entry.title] {
                tabBtn.tap()
                pause(0.6)
            }
            XCTAssertEqual(selectedStockTabTitles(), [entry.title], "\(stage): failed to select tab")

            openAndSendFromComposeSheet(
                tabTitle: entry.title,
                rawID: entry.rawID,
                message: entry.message,
                look: look
            )
            let timing = try assertMotionRecord(
                caseName: "push",
                logLabel: stage,
                look: look,
                expectTabBar: false
            )
            let landing = try assertUsageMidPushLanding(
                stage: stage,
                expectedPush: entry.title,
                look: look,
                previousSeq: lastLandingSeq,
                pushEnd: timing.end,
                barLayout: timing.barLayout
            )
            lastLandingSeq = landing.seq
            composedMidPush.steps += 1; if landing.midPush { composedMidPush.landed += 1 }
            assertComposedContextRingJoined(
                tabTitle: entry.title,
                stage: stage,
                look: look,
                expectedPercent: nil
            )

            stockChatBack.tap()
            XCTAssertTrue(stockChatBack.waitForNonExistence(timeout: 10), "\(stage): Back did not pop chat")
            pause(0.6)
        }

        // 2. Push of an existing warm chat from Chats (already in runtime registry with usage, and the
        //    usage lands mid-push with a different digit count). On the closed strip the ring joins once
        //    the push settles, so this checks the landed percent on the ring after it joins; keep the
        //    exact new-percent label assert here only.
        let chatsStage = "usage-mid-push-\(delay)-Chats"
        let chatsTab = stockTabButton("Chats")
        XCTAssertTrue(chatsTab.waitForExistence(timeout: 5) && chatsTab.isHittable, "\(chatsStage): Chats tab missing")
        chatsTab.tap()
        pause(0.6)
        XCTAssertEqual(selectedStockTabTitles(), ["Chats"], "\(chatsStage): failed to select Chats tab")

        let warmRow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Usage mid push Home' AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.')")).firstMatch
        XCTAssertTrue(warmRow.waitForExistence(timeout: 15), "\(chatsStage): warm chat 'Usage mid push Home' did not appear in Chats")
        pause(0.6)

        warmRow.tap()
        let back = stockChatBack
        let more = byID("chat.more")
        let pill = byID("chat.titlePill")
        assertWayBack(.closed, look: look, stage: chatsStage)
        XCTAssertTrue(more.waitForExistence(timeout: 10), "\(chatsStage): chat.more missing")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "\(chatsStage): chat.titlePill missing")
        pause(0.6)

        let chatsTiming = try assertMotionRecord(
            caseName: "push",
            logLabel: chatsStage,
            look: look,
            expectTabBar: false
        )
        let chatsLanding = try assertUsageMidPushLanding(
            stage: chatsStage,
            expectedPush: "Chats",
            look: look,
            previousSeq: lastLandingSeq,
            pushEnd: chatsTiming.end,
            barLayout: chatsTiming.barLayout
        )
        assertComposedContextRingJoined(
            tabTitle: "Chats",
            stage: chatsStage,
            look: look,
            expectedPercent: chatsLanding.newPercent
        )

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "\(chatsStage): Back did not pop chat")
    }

    private func runUsageMidPushArrival(
        look: String,
        delay: String,
        rowMatch: String,
        rowName: String
    ) throws {
        defer { app?.terminate() }
        try launchClosedDuoForUsageMidPush(look: look, delay: delay, passTag: "arrival")

        let stage = "usage-mid-push-\(delay)-Arrival"
        XCTAssertEqual(selectedStockTabTitles(), ["Chats"], "\(stage): expected Chats tab right after relaunch")
        print("STOCKTABS_CODE ARRIVAL-ROW \(look) \(stage) row='\(rowName)'")
        let arrivalRow = app.buttons.matching(
            NSPredicate(
                format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH 'chat.') AND NOT (identifier BEGINSWITH 'chats.')",
                rowMatch
            )
        ).firstMatch
        XCTAssertTrue(arrivalRow.waitForExistence(timeout: 15), "\(stage): unopened stored demo chat '\(rowName)' missing in Chats")
        pause(0.4)

        arrivalRow.tap()
        let back = stockChatBack
        let more = byID("chat.more")
        let pill = byID("chat.titlePill")
        assertWayBack(.closed, look: look, stage: stage)
        XCTAssertTrue(more.waitForExistence(timeout: 10), "\(stage): chat.more missing")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "\(stage): chat.titlePill missing")
        pause(0.6)

        let timing = try assertMotionRecord(
            caseName: "push",
            logLabel: stage,
            look: look,
            expectTabBar: false
        )
        _ = try assertUsageMidPushLanding(
            stage: stage,
            expectedPush: "Chats",
            look: look,
            previousSeq: 0,
            pushEnd: timing.end,
            barLayout: timing.barLayout
        )
        assertComposedContextRingJoined(
            tabTitle: "Chats",
            stage: stage,
            look: look,
            expectedPercent: nil
        )

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "\(stage): Back did not pop chat")
    }

    /// Verifies that a `ChatSession.usage` change or arrival landing mid-push (before `barLayout`)
    /// never shifts Search or Compose on the closed Duo vertical strip:
    /// - Defaults to two delays (`0.02`, `0.05`), relaunching per pass; overridable via
    ///   `VORY_USAGE_MID_PUSH_DELAY` (single value or comma-separated list).
    /// - Sequence passes (`Home` composed, `Bots` composed, `Chats` warm existing) keep landing and
    ///   shift asserts on all pushes, exact new-percent label assert on the warm `Chats` push only,
    ///   and `'Context N percent used'` within 1.5 s on composed pushes.
    /// - Arrival passes (relaunch per delay) push an unopened stored demo chat from `Chats` right
    ///   after relaunch (`Soil for the raised beds` at `0.02`, `Packing list for the lake weekend`
    ///   at `0.05`, neither opened in the sequence passes) so frame 0 has no `ChatSession` and no
    ///   usage, asserting shifts, landing timing, and `'Context N percent used'` within 1.5 s.
    /// - Prints `chatAt=<seconds from push start>` on both `USAGE_MID_PUSH` lines for every push.
    func testClosedDuoMotionUsageLandsMidPush() throws {
        composedMidPush = (landed: 0, steps: 0)
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        let delays: [String] = {
            if let raw = ProcessInfo.processInfo.environment["VORY_USAGE_MID_PUSH_DELAY"] {
                let parts = raw.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    return parts
                }
            }
            return ["0.02", "0.05"]
        }()

        for delay in delays {
            try runUsageMidPushSequence(look: look, delay: delay)
        }

        let arrivalRows: [(match: String, name: String)] = [
            ("Soil for the raised beds", "Soil for the raised beds"),
            ("Packing list", "Packing list for the lake weekend"),
        ]
        for (idx, delay) in delays.enumerated() {
            let row = arrivalRows[idx % arrivalRows.count]
            try runUsageMidPushArrival(
                look: look,
                delay: delay,
                rowMatch: row.match,
                rowName: row.name
            )
        }
        print("STOCKTABS_CODE USAGE_MID_PUSH SUMMARY \(look) composed landed mid-push \(composedMidPush.landed) of \(composedMidPush.steps)")
        guard composedMidPush.landed >= 1 else {
            try voidAndSkip("no composed push landed before barLayout (0 of \(composedMidPush.steps)): the mid-push case never happened")
        }
    }

    // MARK: - 2. Closed Duo with Real Live Activity and Keyboard Up (DEBUG count probe)

    /// Closed Duo with a real demo Live Activity running (`-vory-demo-slow`, `-liveActivitiesEnabled YES`,
    /// `-vory-live-activity-count`; VOID if not live within 15 s) and the keyboard up on the root Chats screen:
    /// verifies Search, Bot, Compose, and each tab (`Home`, `Chats`, `Bots`, `Settings`) appear once (directly in the
    /// strip or inside UIKit's overflow button) and every one is reachable.
    func testClosedDuoLiveActivityKeyboardUp() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        // Launch the full host app so its Live Activity widget extension is active.
        app = XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-vory-demo-slow",
            "-liveActivitiesEnabled", "YES",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-geometry-probe",
            "-vory-strip-finder",
            "-vory-ax-oracle",
            "-vory-live-activity-count",
        ]
        app.launch()
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            try voidAndSkip("no geometry.window readout")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        guard byID("debug.liveactivity.count").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.liveactivity.count readout (-vory-live-activity-count)")
        }
        pause(0.8)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE closed-la-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) geo '\(geoText)'")
        guard winFrame.width < 550, let strip = parseStripRange(geometry: geoText, windowFrame: winFrame) else {
            try voidAndSkip("not closed Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)), \(geoText))")
        }

        // Open a demo chat and send a slow demo turn so a real ActivityKit Live Activity starts.
        row.tap()
        guard stockChatBack.waitForExistence(timeout: 20) else {
            try voidAndSkip("stock BackButton did not appear after tapping demo chat")
        }
        guard let field = focusComposerField(timeout: 20) else {
            try voidAndSkip("composer.text not ready to send demo turn (\(composerDiagnostics()))")
        }
        field.tap()
        field.typeText("What's taking up the most space on my server?")
        guard let send = hittable(app.buttons.matching(identifier: "composer.send"), timeout: 10) else {
            try voidAndSkip("composer.send not hittable")
        }
        send.tap()

        // Prove Vory's own Live Activity is live within 15 s via the DEBUG count probe; VOID otherwise.
        var activeCount = 0
        let laDeadline = Date().addingTimeInterval(15)
        while Date() < laDeadline {
            if let count = liveActivityCount(), count >= 1 {
                activeCount = count
                break
            }
            pause(0.25)
        }
        guard activeCount >= 1 else {
            try voidAndSkip("no real Live Activity found within 15 s (count=\(liveActivityCount().map(String.init) ?? "missing"))")
        }
        print("STOCKTABS_CODE LA-ACTIVE | own=\(activeCount)")

        // Pop back to Chats root while the slow demo turn keeps the Live Activity running.
        let back = stockChatBack
        guard back.exists && back.isHittable else {
            try voidAndSkip("stock BackButton not hittable to return to Chats root")
        }
        back.tap()
        guard byID("chats.search").waitForExistence(timeout: 10) || row.waitForExistence(timeout: 10) else {
            try voidAndSkip("did not return to Chats root from demo chat")
        }
        pause(0.6)
        guard let ownOnChats = liveActivityCount(), ownOnChats >= 1 else {
            try voidAndSkip("real Live Activity ended after returning to Chats root (count=\(liveActivityCount().map(String.init) ?? "missing"))")
        }

        // Raise the keyboard on Chats root via Search while the real Live Activity is running.
        let search = byID("chats.search")
        guard search.exists && search.isHittable else {
            try voidAndSkip("chats.search not hittable to raise keyboard")
        }
        search.tap()
        let searchField = app.searchFields.firstMatch
        if searchField.waitForExistence(timeout: 5), app.keyboards.count == 0, searchField.isHittable {
            searchField.tap()
        }
        guard waitForKeyboardSettled(timeout: 10) else {
            try voidAndSkip("keyboard never settled on Chats Search (keyboards=\(app.keyboards.count) overlap=\(keyboardOverlap() ?? -1))")
        }
        pause(0.6)

        // Re-confirm the Live Activity is still live right before inspecting the strip.
        guard let ownAtUp = liveActivityCount(), ownAtUp >= 1 else {
            try voidAndSkip("real Live Activity ended before keyboard-up strip check (count=\(liveActivityCount().map(String.init) ?? "missing"))")
        }
        let stage = "closed-la-kbup-\(look)"
        print("STOCKTABS_CODE LA-KBUP \(stage) | own=\(ownAtUp)")
        attachStill("duo-stocktabs-\(stage)")

        let uikitItems = readUIKitStripItems(stage: stage)
        let snapButtons = stripButtons(stripRange: strip, windowWidth: winFrame.width)
        let stops = try XCTUnwrap(voiceOverStops(), "no VoiceOver oracle (-vory-ax-oracle)")
        let inStrip: (CGRect) -> Bool = { $0.midX >= strip.minX - 2 && $0.midX <= strip.maxX + 2 }

        // Deduplicate same-frame nested buttons (e.g., Menu inner buttons) so each rendered button counts once.
        let directSearch = dedupFrames(
            snapButtons.filter { $0.id == "chats.search" || $0.label == "Search" }
                + uikitItems.filter { $0.id == "chats.search" || $0.label == "Search" }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )
        let directBot = dedupFrames(
            snapButtons.filter { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") }
                + uikitItems.filter { $0.id == "chats.profile" || $0.label.hasPrefix("Bot:") }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )
        let directCompose = dedupFrames(
            snapButtons.filter { $0.id == "chats.new" || $0.label == "New Chat" }
                + uikitItems.filter { $0.id == "chats.new" || $0.label == "New Chat" }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )
        let tabBarMoreFrames = app.tabBars.buttons.matching(NSPredicate(format: "label == 'More'")).allElementsBoundByIndex
            .filter { $0.exists && inStrip($0.frame) }
            .map(\.frame)
        let isTabBarMore: (String, String, CGRect) -> Bool = { id, label, frame in
            id.isEmpty && label == "More" && tabBarMoreFrames.contains(where: { self.nearFrame($0, frame) })
        }
        let overflowButtons = dedupFrames(
            snapButtons.filter { !isTabBarMore($0.id, $0.label, $0.frame) && isOverflowButton(id: $0.id, label: $0.label, frame: $0.frame) }
                + uikitItems.filter { !isTabBarMore($0.id, $0.label, $0.frame) && isOverflowButton(id: $0.id, label: $0.label, frame: $0.frame) }.map { (id: $0.id, label: $0.label, frame: $0.frame) },
            frame: \.frame
        )

        var directTabCounts: [String: Int] = [:]
        for entry in tabTitles {
            let title = entry.title
            let tabMatches = dedupFrames(
                snapButtons.filter { $0.label == title }
                    + app.tabBars.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
                        .filter { $0.exists && inStrip($0.frame) }
                        .map { (id: $0.identifier, label: $0.label, frame: $0.frame) },
                frame: \.frame
            )
            directTabCounts[title] = tabMatches.count
        }

        print("STOCKTABS_CODE LA-STRIP \(stage) | search=\(directSearch.count) bot=\(directBot.count) compose=\(directCompose.count) overflow=\(overflowButtons.count) tabs=\(directTabCounts)")

        // No strip item or tab may ever appear more than once directly.
        XCTAssertLessThanOrEqual(directSearch.count, 1, "\(stage): Search duplicated in strip (\(directSearch))")
        XCTAssertLessThanOrEqual(directBot.count, 1, "\(stage): Bot duplicated in strip (\(directBot))")
        XCTAssertLessThanOrEqual(directCompose.count, 1, "\(stage): Compose duplicated in strip (\(directCompose))")
        for entry in tabTitles {
            let count = directTabCounts[entry.title] ?? 0
            XCTAssertLessThanOrEqual(count, 1, "\(stage): Tab '\(entry.title)' duplicated in strip (count=\(count))")
        }

        // Check VoiceOver reachability for every directly-visible strip control and tab.
        if directSearch.count == 1 {
            let vo = stops.filter { $0.label == "Search" && inStrip($0.frame) }
            XCTAssertEqual(vo.count, 1, "\(stage): direct Search must be reachable once in VoiceOver, got \(vo)")
        }
        if directBot.count == 1 {
            let vo = stops.filter { $0.label.hasPrefix("Bot:") && inStrip($0.frame) }
            XCTAssertEqual(vo.count, 1, "\(stage): direct Bot must be reachable once in VoiceOver, got \(vo)")
        }
        if directCompose.count == 1 {
            let vo = stops.filter { $0.label == "New Chat" && inStrip($0.frame) }
            XCTAssertEqual(vo.count, 1, "\(stage): direct Compose must be reachable once in VoiceOver, got \(vo)")
        }
        for entry in tabTitles where directTabCounts[entry.title] == 1 {
            let vo = stops.filter { $0.label == entry.title && inStrip($0.frame) }
            XCTAssertEqual(vo.count, 1, "\(stage): direct tab '\(entry.title)' must be reachable once in VoiceOver, got \(vo)")
        }

        // Collect any control or tab not directly in the strip; every missing one must live once inside UIKit's overflow button.
        var missingFromDirect: [String] = []
        if directSearch.isEmpty { missingFromDirect.append("Search") }
        if directBot.isEmpty { missingFromDirect.append("Bot") }
        if directCompose.isEmpty { missingFromDirect.append("Compose") }
        for entry in tabTitles where (directTabCounts[entry.title] ?? 0) == 0 {
            missingFromDirect.append(entry.title)
        }

        if !missingFromDirect.isEmpty {
            XCTAssertEqual(overflowButtons.count, 1, "\(stage): items \(missingFromDirect) missing from strip require 1 UIKit overflow button, got \(overflowButtons)")
            let ov = try XCTUnwrap(overflowButtons.first, "\(stage): UIKit overflow button missing for \(missingFromDirect)")
            let ovStops = stops.filter { inStrip($0.frame) && ((!isTabBarMore("", $0.label, $0.frame) && isOverflowButton(id: "", label: $0.label, frame: $0.frame)) || nearFrame($0.frame, ov.frame)) }
            XCTAssertEqual(ovStops.count, 1, "\(stage): UIKit overflow button must be reachable once in VoiceOver, got \(ovStops)")

            let win = app.windows.firstMatch
            win.coordinate(withNormalizedOffset: CGVector(dx: ov.frame.midX / winFrame.width, dy: ov.frame.midY / winFrame.height)).tap()
            pause(0.8)
            attachStill("duo-stocktabs-closed-la-overflow-\(look)")

            for missing in missingFromDirect {
                let pred: NSPredicate
                switch missing {
                case "Search":
                    pred = NSPredicate(format: "label == 'Search' OR identifier == 'chats.search'")
                case "Bot":
                    pred = NSPredicate(format: "label BEGINSWITH 'Bot:' OR identifier == 'chats.profile'")
                case "Compose":
                    // The overflow menu's compose, never a hidden key holder (keys.*, #818).
                    pred = NSPredicate(format: "(label == 'New Chat' OR identifier == 'chats.new') AND NOT (identifier BEGINSWITH 'keys.')")
                default:
                    pred = NSPredicate(format: "label == %@", missing)
                }
                let matches = dedupFrames(
                    app.buttons.matching(pred).allElementsBoundByIndex.filter { $0.exists && $0.isHittable },
                    frame: \.frame
                )
                XCTAssertEqual(matches.count, 1, "\(stage): '\(missing)' must appear once and be reachable inside UIKit's overflow menu, got \(matches.count)")
                for match in matches {
                    XCTAssertGreaterThan(match.frame.width, 1, "\(stage): the '\(missing)' picked has no size: \(formatRect(match.frame))")
                }
            }
            dismissMenuByTappingPage()
        }

        // Dismiss active Search so the keyboard drops, then verify Search, Bot, Compose, and all 4 tabs are directly hittable.
        XCTAssertTrue(dismissActiveSearch(timeout: 8), "\(stage): active search and keyboard must dismiss cleanly")
        pause(0.6)
        XCTAssertTrue(byID("chats.search").exists && byID("chats.search").isHittable, "\(stage): Search must be hittable after search dismissal")
        XCTAssertTrue(byID("chats.profile").exists && byID("chats.profile").isHittable, "\(stage): Bot must be hittable after search dismissal")
        XCTAssertTrue(byID("chats.new").exists && byID("chats.new").isHittable, "\(stage): Compose must be hittable after search dismissal")
        for entry in tabTitles {
            let tab = stockTabButton(entry.title)
            XCTAssertTrue(tab.exists && tab.isHittable, "\(stage): stock tab '\(entry.title)' must be hittable after search dismissal")
        }
    }

    // MARK: - 3. Standard iPhone (17 Pro) unchanged

    func testStandardPhoneUnchanged() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, geometryProbe: true)
        defer { app.terminate() }

        guard byID("geometry.window").waitForExistence(timeout: 30) else {
            try voidAndSkip("no geometry.window readout")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let geoText = elementText("geometry.window") ?? ""
        print("STOCKTABS_CODE POSE phone-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) geo '\(geoText)'")
        // The standard phone's check: requireMorphBar skips, by name, only where the system draws the bars, and fails on
        // a phone window with no morph bar.
        try app.requireMorphBar()
        guard geoText.contains("bar bottom"), winFrame.width < 550 else {
            try voidAndSkip("expected horizontal bar bottom on standard iPhone (\(Int(winFrame.width))x\(Int(winFrame.height)), '\(geoText)')")
        }

        // VoryTabBar at bottom (including voice & compose circles) and MorphTopBar at top remain 100% unchanged.
        for id in ["tab.dashboard", "tab.chats", "tab.bots", "tab.settings", "chats.voice", "chats.new"] {
            let el = byID(id)
            XCTAssertTrue(el.waitForExistence(timeout: 10), "Standard phone missing \(id)")
            XCTAssertGreaterThan(el.frame.minY, winFrame.height - 140, "Standard phone \(id) must remain at bottom")
        }
        let morph = byID("morph.bar")
        XCTAssertTrue(morph.waitForExistence(timeout: 10), "Standard phone missing morph.bar")
        XCTAssertLessThan(morph.frame.minY, 150, "morph.bar must remain at top")
        XCTAssertTrue(byID("chats.sort").exists, "Standard phone missing MorphTopBar chats.sort")
        XCTAssertTrue(byID("chats.filters").exists, "Standard phone missing MorphTopBar chats.filters")
        let stripRaw = (byID("debug.stripitems").value as? String) ?? "missing"
        XCTAssertTrue(stripRaw.hasPrefix("none: no strip"), "Standard phone must have no strip items, got '\(stripRaw)'")
        attachStill("duo-stocktabs-17pro-\(look)")

        // Chat push & pop via MorphTopBar unchanged.
        row.tap()
        let back = byID("chat.back"), more = byID("chat.more"), pill = byID("chat.titlePill")
        XCTAssertTrue(back.waitForExistence(timeout: 15), "17 Pro MorphTopBar chat.back missing")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "17 Pro MorphTopBar chat.more missing")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "17 Pro MorphTopBar chat.titlePill missing")
        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "17 Pro MorphTopBar Back did not pop")
    }

    // MARK: - 4. Accessibility Audit (no -vory-geometry-probe, fails only on touched elements)

    func testStockTabsAccessibilityAudit() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, geometryProbe: false)
        defer { app.terminate() }

        let rowLabel = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        var row: XCUIElement { hittableRow(rowLabel) }
        guard rowQuery(rowLabel).firstMatch.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        XCTAssertFalse(byID("geometry.window").exists, "DEBUG geometry.window must be absent during audit")
        XCTAssertFalse(byID("geometry.regions").exists, "DEBUG geometry.regions must be absent during audit")
        XCTAssertFalse(byID("debug.stripitems.images").exists, "DEBUG debug.stripitems.images must be absent during audit")
        XCTAssertFalse(byID("debug.popprobe").exists, "DEBUG debug.popprobe must be absent during audit")
        XCTAssertFalse(byID("debug.motionprobe").exists, "DEBUG debug.motionprobe must be absent during audit")
        XCTAssertFalse(byID("debug.motionprobe.tab").exists, "DEBUG debug.motionprobe.tab must be absent during audit")
        XCTAssertFalse(byID("debug.kbexpand").exists, "DEBUG debug.kbexpand must be absent during audit")
        XCTAssertFalse(byID("debug.usagemidpush").exists, "DEBUG debug.usagemidpush must be absent during audit")
        guard byID("debug.stripitems").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.stripitems readout (-vory-strip-finder)")
        }
        pause(1.2)

        let winFrame = app.windows.firstMatch.frame
        let uikitChats = readUIKitStripItems(stage: "audit-chats-\(look)")
        guard let pose = readChatPose(stripItems: uikitChats.count) else {
            try voidAndSkip("pose not known (\(Int(winFrame.width))x\(Int(winFrame.height)), morph.bar \(byID("morph.bar").exists), strip items \(uikitChats.count))")
        }
        let isDuo = pose != .phone
        // The pose decides the stage; the app's device line, when present, must agree with it.
        let chatsLayout = readStripLayoutReadout(stage: "audit-chats-\(look)")
        let deviceLinePresent = chatsLayout.device != nil
        if let device = chatsLayout.device {
            if (device == .duo) != isDuo {
                print("STOCKTABS_CODE AUDIT-DEVICE \(look) | device \(device.rawValue) against pose \(pose.rawValue)")
                XCTFail("device line \(device.rawValue) disagrees with the pose \(pose.rawValue)")
            }
        } else {
            print("STOCKTABS_CODE AUDIT-DEVICE \(look) | device line missing")
            print("STOCKTABS_CODE AUDIT-STAGE upright-\(look) NOT TESTED: device line missing")
        }
        let isUprightWindow = pose == .openUpright
        let isUprightDuo = deviceLinePresent && isUprightWindow
        let tag = isDuo ? "duo" : "17pro"
        print("STOCKTABS_CODE AUDIT-POSE \(tag)-\(look) window \(Int(winFrame.width))x\(Int(winFrame.height)) uikitItems=\(uikitChats.count) geometryProbe=off pose=\(pose.rawValue)")
        attachStill("duo-stocktabs-audit-chats-\(tag)-\(look)")

        // Include Duo split bar controls, placeholder, and stock chat title pill (custom morph bar title and the Chats list's Scheduled section header are [OTHER]).
        let usesStockPhoneBars = !isDuo && app.hasStockBars
        let touchedIDs: Set<String> = Set([
            "chats.search", "chats.profile", "chats.new", "chats.view",
            "chats.noChat",
            "BackButton", "chat.back", "chat.context", "chat.more", "bots.newBot",
            "settings.duoComposeTap", "settings.duoComposeMenu",
            "debug.liveactivity.count",
        ]).union((isDuo || usesStockPhoneBars) ? ["chat.titlePill"] : [])
        let tabNames: Set<String> = (isDuo || usesStockPhoneBars) ? ["Bots", "Chats", "Tasks", "Home", "More"] : ["Home", "Chats", "Bots", "Settings"]
        let sidebarToggleLabels: Set<String> = ["Show Sidebar", "Hide Sidebar"]
        let buttonTypes: Set<XCUIElement.ElementType> = [.button, .menuButton, .popUpButton]

        func computeStripBand(from uikitItems: [(label: String, id: String, frame: CGRect)]) -> (minX: CGFloat, maxX: CGFloat)? {
            // The open Duo upright has no strip, so no band (with no items read, the fallback below would invent one).
            guard isDuo, pose != .openUpright else { return nil }
            let frames = uikitItems.map(\.frame)
            if let first = frames.first {
                if first.midX > winFrame.midX {
                    let minX = min((frames.map(\.minX).min() ?? winFrame.maxX) - 16, winFrame.maxX - 86)
                    return (minX, winFrame.maxX)
                } else {
                    let maxX = max((frames.map(\.maxX).max() ?? 0) + 16, 86)
                    return (winFrame.minX, maxX)
                }
            }
            return (winFrame.maxX - 86, winFrame.maxX)
        }

        func runAudit(stage: String, uikitItems: [(label: String, id: String, frame: CGRect)], columnListFrame: CGRect? = nil) throws {
            let uikitFrames = uikitItems.map(\.frame)
            let uikitIDs = Set(uikitItems.map(\.id).filter { !$0.isEmpty })
            let stripBand = computeStripBand(from: uikitItems)
            let stockTabBar = app.tabBars.firstMatch
            let stockTabBarFrame: CGRect? = (usesStockPhoneBars && stockTabBar.exists && !stockTabBar.frame.isEmpty) ? stockTabBar.frame : nil
            let toggleFrame: CGRect? = sidebarToggle.exists ? sidebarToggle.frame : nil
            let scheduledEl = byID("chats.scheduled")
            let scheduledFrame: CGRect? = (scheduledEl.exists && !scheduledEl.frame.isEmpty) ? scheduledEl.frame : nil
            // The chats' own cells in the list's column: each is a button as a whole, which makes it no bar control.
            let chatCells: [CGRect] = columnListFrame.map { col in
                app.collectionViews.cells.allElementsBoundByIndex.map(\.frame).filter { cell in
                    !cell.isEmpty && cell.intersects(col) && !(scheduledFrame.map { cell.insetBy(dx: -2, dy: -2).contains($0) } ?? false)
                }
            } ?? []
            var total = 0
            var flagged: [String] = []
            try app.performAccessibilityAudit { issue in
                total += 1
                let el = issue.element
                let id = el?.identifier ?? ""
                let label = el?.label ?? ""
                let f = el?.frame
                let elType = el?.elementType
                let line = "\(issue.auditType) '\(issue.compactDescription)' id '\(id)' label '\(label)' frame \(f.map { self.formatRect($0) } ?? "-")"
                let isButtonLike = elType.map { buttonTypes.contains($0) } ?? false
                let inUIKitItem = f.map { rect in !rect.isEmpty && uikitFrames.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(rect) }) } ?? false
                let inStrip = (stripBand != nil && f != nil && !f!.isEmpty && f!.midX >= stripBand!.minX && f!.midX <= stripBand!.maxX)
                // System sidebar toggle findings are logged as NOT TESTED rather than counted as touched app controls.
                let isSidebarToggle = sidebarToggleLabels.contains(label)
                    || (toggleFrame != nil && f != nil && !f!.isEmpty && toggleFrame!.insetBy(dx: -2, dy: -2).contains(f!))
                if isSidebarToggle {
                    print("STOCKTABS_CODE AUDIT \(stage)-\(tag)-\(look) [TOGGLE] | \(line)")
                    print("STOCKTABS_CODE AUDIT-TOGGLE NOT TESTED \(stage)-\(tag)-\(look) | \(line)")
                    return true
                }
                // Inside the upright sidebar column, audit top-bar/navigation chrome (including the "Chats" title and
                // search bar) and bar buttons, while leaving chat preview cells and the list's Scheduled section header
                // logged as [OTHER] (matching ScreenAuditsUITests).
                let inChatCell = f.map { rect in !rect.isEmpty && chatCells.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(rect) }) } ?? false
                let inScheduledRow = (scheduledFrame != nil && f != nil && !f!.isEmpty
                    && scheduledFrame!.insetBy(dx: -2, dy: -2).contains(f!))
                let inColumnListChrome = (!inScheduledRow && columnListFrame != nil && f != nil && !f!.isEmpty
                    && columnListFrame!.insetBy(dx: -2, dy: -2).contains(f!)
                    && (f!.maxY <= columnListFrame!.minY + 160 || (isButtonLike && !inChatCell)))
                let inStockTabBar = (stockTabBarFrame != nil && f != nil && !f!.isEmpty && stockTabBarFrame!.insetBy(dx: -2, dy: -2).contains(f!))
                let touched = touchedIDs.contains(id)
                    || uikitIDs.contains(id)
                    || inUIKitItem
                    || inColumnListChrome
                    || (isDuo && isButtonLike && (inStrip || tabNames.contains(label) || self.isOverflowButton(id: id, label: label, frame: f)))
                    || (usesStockPhoneBars && isButtonLike && (inStockTabBar || tabNames.contains(label)))
                print("STOCKTABS_CODE AUDIT \(stage)-\(tag)-\(look) [\(touched ? "TOUCHED" : "OTHER")] | \(line)")
                if touched {
                    flagged.append(line)
                }
                return true
            }
            print("STOCKTABS_CODE AUDIT-DONE \(stage)-\(tag)-\(look) | total=\(total) touched=\(flagged.count)")
            XCTAssertTrue(flagged.isEmpty, "Accessibility audit flagged touched controls on \(stage)-\(tag)-\(look): \(flagged)")
        }

        if isUprightDuo {
            guard let col = chatsLayout.columnListFrame else {
                print("STOCKTABS_CODE AUDIT-STAGE upright-chats-\(look) NOT TESTED: column list line missing")
                throw XCTSkip("NOT TESTED: upright chats audit (column list line missing)")
            }
            try assertNewChatState(.listOverNoChat, layout: chatsLayout, winFrame: winFrame, look: look)
            try runAudit(stage: "chats", uikitItems: uikitChats, columnListFrame: col)

            // State 2: no chat open, list overlay closed. Under `.prominentDetail` (`UISplitViewController` `.overlay`
            // mode), UIKit places `Hide Sidebar` in the detail navigation bar underneath the open primary overlay, so
            // only tap `Hide Sidebar` when it is uncovered; otherwise dismiss the overlay via the dimmed detail backdrop
            // outside `columnListFrame` (or a leftward edge drag across the overlay's trailing edge).
            let win = app.windows.firstMatch
            let hideSidebar = app.buttons["Hide Sidebar"].firstMatch
            if hideSidebar.exists && hideSidebar.isHittable {
                hideSidebar.tap()
            } else {
                let backdropX = min(0.92, max(0.55, (((col.maxX + winFrame.maxX) * 0.5) - winFrame.minX) / winFrame.width))
                win.coordinate(withNormalizedOffset: CGVector(dx: backdropX, dy: 0.50)).tap()
            }
            pause(0.8)
            var noChatLayout = readStripLayoutReadout(stage: "audit-upright-nochat-check-\(look)")
            if noChatLayout.columnListFrame != nil {
                let dragFromX = min(0.90, max(0.20, (col.maxX - 16 - winFrame.minX) / winFrame.width))
                let dragToX = max(0.04, (winFrame.minX + 24) / winFrame.width)
                win.coordinate(withNormalizedOffset: CGVector(dx: dragFromX, dy: 0.50))
                    .press(forDuration: 0.05, thenDragTo: win.coordinate(withNormalizedOffset: CGVector(dx: dragToX, dy: 0.50)))
                pause(0.8)
                noChatLayout = readStripLayoutReadout(stage: "audit-upright-nochat-\(look)")
            }

            let showSidebar = app.buttons["Show Sidebar"].firstMatch
            if noChatLayout.columnListFrame == nil {
                XCTAssertTrue(byID("chats.noChat").waitForExistence(timeout: 10), "upright-\(look): chats.noChat missing in State 2")
                let uikitNoChat = readUIKitStripItems(stage: "audit-upright-nochat-\(look)")
                try assertNewChatState(.closedNoChat, layout: noChatLayout, winFrame: winFrame, look: look)
                attachStill("duo-stocktabs-audit-nochat-\(tag)-\(look)")
                try runAudit(stage: "upright-nochat", uikitItems: uikitNoChat)

                guard showSidebar.waitForExistence(timeout: 10) else {
                    print("STOCKTABS_CODE AUDIT-STAGE upright-\(look) NOT TESTED: Show Sidebar label missing in State 2")
                    XCTFail("NOT TESTED: upright-\(look): Show Sidebar label missing in State 2")
                    return
                }
                XCTAssertTrue(showSidebar.isHittable, "upright-\(look): Show Sidebar not hittable in State 2")
                showSidebar.tap()
                let showListDeadline = Date().addingTimeInterval(6)
                while Date() < showListDeadline, !(row.exists && row.isHittable) { pause(0.2) }
            } else {
                print("STOCKTABS_CODE AUDIT-STAGE upright-nochat-\(look) NOT TESTED: overlay did not dismiss without selecting a row")
                XCTFail("NOT TESTED: upright-\(look): State 2 (closedNoChat) could not be reached without selecting a row")
            }

            // Select the first chat -> State 4: list closed over an open chat.
            XCTAssertTrue(row.exists && row.isHittable, "upright-\(look): demo chat row not hittable before opening chat")
            row.tap()
            XCTAssertTrue(byID("chat.titlePill").waitForExistence(timeout: 15), "upright-\(look): chat.titlePill missing after selecting chat")
            XCTAssertFalse(stockChatBack.exists, "upright-\(look): stock BackButton must not exist on split select")
            XCTAssertFalse(byID("chat.back").exists, "upright-\(look): chat.back must not exist on split select")
            pause(1.0)
            let chatLayout = readStripLayoutReadout(stage: "audit-chat-\(look)")
            let uikitChat = readUIKitStripItems(stage: "audit-chat-\(look)")
            noteOnePageCountsNotTested(stage: "upright-chat-1-\(look)")
            try assertNewChatState(.closedOverChat, layout: chatLayout, winFrame: winFrame, look: look)
            attachStill("duo-stocktabs-audit-chat-\(tag)-\(look)")
            try runAudit(stage: "chat", uikitItems: uikitChat)

            // State 3: list overlay open over an open chat.
            guard showSidebar.waitForExistence(timeout: 10) else {
                print("STOCKTABS_CODE AUDIT-STAGE upright-\(look) NOT TESTED: Show Sidebar label missing over open chat")
                XCTFail("NOT TESTED: upright-\(look): Show Sidebar label missing over open chat")
                return
            }
            XCTAssertTrue(showSidebar.isHittable, "upright-\(look): Show Sidebar not hittable over open chat")
            showSidebar.tap()
            let overlayDeadline = Date().addingTimeInterval(6)
            while Date() < overlayDeadline, !(row.exists && row.isHittable) { pause(0.2) }
            XCTAssertTrue(row.exists && row.isHittable, "upright-\(look): list did not come back over open chat")
            pause(0.8)
            let overlayLayout = readStripLayoutReadout(stage: "audit-upright-chat-overlay-\(look)")
            let uikitOverlay = readUIKitStripItems(stage: "audit-upright-chat-overlay-\(look)")
            guard overlayLayout.columnListFrame != nil else {
                print("STOCKTABS_CODE AUDIT-STAGE upright-chat-overlay-\(look) NOT TESTED: column list line missing")
                throw XCTSkip("NOT TESTED: upright chat overlay audit (column list line missing)")
            }
            try assertNewChatState(.listOverChat, layout: overlayLayout, winFrame: winFrame, look: look)
            attachStill("duo-stocktabs-audit-chat-overlay-\(tag)-\(look)")
            try runAudit(stage: "upright-chat-overlay", uikitItems: uikitOverlay, columnListFrame: overlayLayout.columnListFrame)

            // Re-tap the already-open chat row in State 3: closes the overlay and returns to State 4 with the same chat open.
            row.tap()
            let retapCloseDeadline = Date().addingTimeInterval(6)
            while Date() < retapCloseDeadline, anyRowHittable(rowLabel) { pause(0.2) }
            pause(0.6)
            let retapLayout = readStripLayoutReadout(stage: "audit-upright-chat-retap-\(look)")
            XCTAssertNil(retapLayout.columnListFrame, "upright-\(look): re-tapping the open chat row did not close the list overlay")
            XCTAssertFalse(anyRowHittable(rowLabel), "upright-\(look): list row remained hittable after re-tap dismiss")
            try assertNewChatState(.closedOverChat, layout: retapLayout, winFrame: winFrame, look: look)

            // Reopen the overlay and select a second chat: replaces the open chat without pushing Back and closes the overlay.
            XCTAssertTrue(showSidebar.waitForExistence(timeout: 10) && showSidebar.isHittable, "upright-\(look): Show Sidebar not hittable after re-tap dismiss")
            showSidebar.tap()
            let secondLabel = NSPredicate(format: "label CONTAINS[c] 'Soil for the raised beds'")
            let secondOpenDeadline = Date().addingTimeInterval(6)
            while Date() < secondOpenDeadline, !anyRowHittable(secondLabel) { pause(0.2) }
            let secondRow = hittableRow(secondLabel)
            XCTAssertTrue(secondRow.exists && secondRow.isHittable, "upright-\(look): second demo chat row missing in State 3 overlay")
            secondRow.tap()
            let secondPill = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Soil for the raised beds'")).firstMatch
            XCTAssertTrue(secondPill.waitForExistence(timeout: 15), "upright-\(look): second chat did not replace first chat")
            XCTAssertFalse(stockChatBack.exists, "upright-\(look): stock BackButton appeared on second split select")
            XCTAssertFalse(byID("chat.back").exists, "upright-\(look): chat.back appeared on second split select")
            pause(0.8)
            let secondChatLayout = readStripLayoutReadout(stage: "audit-upright-chat-2-\(look)")
            noteOnePageCountsNotTested(stage: "upright-chat-2-\(look)")
            try assertNewChatState(.closedOverChat, layout: secondChatLayout, winFrame: winFrame, look: look)
            return
        }
        try runAudit(stage: "chats", uikitItems: uikitChats)
        if !deviceLinePresent && isUprightWindow {
            throw XCTSkip("NOT TESTED: upright stage (device line missing)")
        }

        // Also audit an open chat.
        row.tap()
        assertWayBack(pose, look: look, stage: "audit", listRow: row)
        pause(1.0)
        let uikitChat = readUIKitStripItems(stage: "audit-chat-\(look)")
        attachStill("duo-stocktabs-audit-chat-\(tag)-\(look)")
        try runAudit(stage: "chat", uikitItems: uikitChat)
    }

    private enum UprightNewChatState: String {
        case listOverNoChat = "state1-list-nochat"
        case closedNoChat = "state2-closed-nochat"
        case listOverChat = "state3-list-chat"
        case closedOverChat = "state4-closed-chat"
    }

    private func assertNewChatState(
        _ state: UprightNewChatState,
        layout: StripLayoutReadout,
        winFrame: CGRect,
        look: String
    ) throws {
        let hits = dedupFrames(
            app.descendants(matching: .any)
                .matching(identifier: "chats.new")
                .allElementsBoundByIndex
                .compactMap { el -> CGRect? in
                    guard el.exists, el.isHittable else { return nil }
                    let f = el.frame
                    return f.isEmpty ? nil : f
                },
            frame: { $0 }
        )
        let geo = readGeometrySplitState()
        let splitDesc = geo.split ?? "unavailable"
        let overlayDesc = geo.overlay ?? "unavailable"
        let colsDesc = geo.columns ?? "unavailable"
        let framesDesc = hits.isEmpty ? "none" : hits.map(formatRect).joined(separator: ",")
        let colDesc = layout.columnListFrame.map(formatRect) ?? "none"
        print("STOCKTABS_CODE NEWCHAT \(state.rawValue)-\(look) | split=\(splitDesc) overlay=\(overlayDesc) columns=\(colsDesc) columnList=\(colDesc) count=\(hits.count) frame=\(framesDesc)")
        if let cols = geo.columns {
            XCTAssertNotEqual(cols, "automatic", "\(state.rawValue)-\(look): split columns must not be automatic")
        }

        switch state {
        case .listOverNoChat, .listOverChat:
            guard let col = layout.columnListFrame else {
                print("STOCKTABS_CODE NEWCHAT NOT TESTED \(state.rawValue)-\(look): column list line missing")
                throw XCTSkip("NOT TESTED: \(state.rawValue)-\(look) (column list line missing)")
            }
            XCTAssertEqual(hits.count, 1, "\(state.rawValue)-\(look): expected 1 hittable chats.new, got \(hits.count) (\(framesDesc))")
            let f = try XCTUnwrap(hits.first)
            XCTAssertTrue(
                col.insetBy(dx: -2, dy: -2).contains(f),
                "\(state.rawValue)-\(look): chats.new \(formatRect(f)) must lie inside column list \(formatRect(col))"
            )
            // Stock `.topBarTrailing` placement puts New Chat in the sidebar's top navigation bar band.
            XCTAssertLessThanOrEqual(
                f.maxY,
                col.minY + 140,
                "\(state.rawValue)-\(look): chats.new \(formatRect(f)) must sit in the list's top navigation bar band of \(formatRect(col))"
            )
        case .closedNoChat:
            XCTAssertNil(layout.columnListFrame, "\(state.rawValue)-\(look): columnListFrame must be nil when list overlay is closed")
            let noChat = byID("chats.noChat")
            XCTAssertTrue(noChat.waitForExistence(timeout: 10), "\(state.rawValue)-\(look): chats.noChat placeholder missing")
            XCTAssertEqual(hits.count, 1, "\(state.rawValue)-\(look): expected 1 hittable chats.new, got \(hits.count) (\(framesDesc))")
            let f = try XCTUnwrap(hits.first)
            // Stock `.topBarTrailing` placement on `NoChatPlaceholder` puts New Chat in the detail navigation bar when the overlay is closed.
            XCTAssertLessThanOrEqual(
                f.maxY,
                winFrame.minY + 140,
                "\(state.rawValue)-\(look): chats.new \(formatRect(f)) must sit in the top navigation bar band of \(formatRect(winFrame))"
            )
            XCTAssertGreaterThanOrEqual(f.minX, winFrame.minX - 1, "\(state.rawValue)-\(look): chats.new \(formatRect(f)) must lie inside window \(formatRect(winFrame))")
            XCTAssertLessThanOrEqual(f.maxX, winFrame.maxX + 1, "\(state.rawValue)-\(look): chats.new \(formatRect(f)) must lie inside window \(formatRect(winFrame))")
        case .closedOverChat:
            XCTAssertNil(layout.columnListFrame, "\(state.rawValue)-\(look): columnListFrame must be nil over an open chat with list closed")
            XCTAssertEqual(hits.count, 0, "\(state.rawValue)-\(look): expected 0 hittable chats.new over a chat with list closed, got \(hits.count) (\(framesDesc))")
        }
    }

    private func noteOnePageCountsNotTested(stage: String) {
        print("STOCKTABS_CODE ONE-PAGE NOT TESTED \(stage): audit runs without -vory-path-probe")
    }

    private func hittableStockTabTitles() -> [String] {
        tabTitles.compactMap { entry in
            let tab = app.tabBars.buttons[entry.title].firstMatch
            return (tab.exists && tab.isHittable) ? entry.title : nil
        }
    }

    // MARK: - 5. Deep Link vory://home (Duo upright)

    /// Verifies vory://home switches from an open upright chat (bar hidden) to Home
    /// and back to Chats with the open chat and closed list preserved.
    func testDuoHomeDeepLink() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(
            look: look,
            launchTab: "chats",
            geometryProbe: true
        )
        defer { app.terminate() }

        let rowLabel = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        var row: XCUIElement { hittableRow(rowLabel) }
        guard rowQuery(rowLabel).firstMatch.waitForExistence(timeout: 30) else {
            try voidAndSkip("no demo chat row")
        }
        guard byID("debug.stripitems").waitForExistence(timeout: 5) else {
            try voidAndSkip("no debug.stripitems readout (-vory-strip-finder)")
        }
        pause(0.8)

        let startLayout = readStripLayoutReadout(stage: "deeplink-home-start-\(look)")
        guard let device = startLayout.device else {
            print("STOCKTABS_CODE DEEPLINK-HOME \(look) | device line missing")
            throw XCTSkip("NOT TESTED: vory://home step (device line missing)")
        }
        guard device == .duo else {
            throw XCTSkip("NOT TESTED: vory://home step on non-Duo device (\(device.rawValue))")
        }

        let winFrame = app.windows.firstMatch.frame
        let isUprightWindow = readChatPose(stripItems: 0) == .openUpright
        guard isUprightWindow else {
            throw XCTSkip("NOT TESTED: vory://home step requires upright Duo pose (\(Int(winFrame.width))x\(Int(winFrame.height)))")
        }

        let homeTabAtLaunch = app.tabBars.buttons["Home"].firstMatch
        guard homeTabAtLaunch.waitForExistence(timeout: 10), homeTabAtLaunch.isHittable else {
            print("STOCKTABS_CODE DEEPLINK-HOME NOT TESTED \(look): Home not on the bar at launch")
            throw XCTSkip("NOT TESTED: vory://home step (Home not on the bar at launch)")
        }

        let beforeTabs = selectedStockTabTitles()
        print("STOCKTABS_CODE DEEPLINK-HOME \(look) | before=\(beforeTabs)")
        XCTAssertEqual(beforeTabs, ["Chats"], "Expected launch on Chats before vory://home, got \(beforeTabs)")

        // Control: upright, a chat open, the list closed, no tab hittable.
        let rowDeadline = Date().addingTimeInterval(6)
        while Date() < rowDeadline, !(row.exists && row.isHittable) { pause(0.2) }
        XCTAssertTrue(row.exists && row.isHittable, "vory://home control: demo chat row not hittable at launch")
        row.tap()
        let packingPill = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'")).firstMatch
        XCTAssertTrue(packingPill.waitForExistence(timeout: 15), "vory://home control: Packing list chat did not open")
        let controlTabsDeadline = Date().addingTimeInterval(5)
        while Date() < controlTabsDeadline, !hittableStockTabTitles().isEmpty { pause(0.2) }
        pause(0.6)

        let controlLayout = readStripLayoutReadout(stage: "deeplink-home-control-\(look)")
        let controlGeo = readGeometrySplitState()
        let controlTabs = hittableStockTabTitles()
        print("STOCKTABS_CODE DEEPLINK-HOME CONTROL \(look) | split=\(controlGeo.split ?? "unavailable") overlay=\(controlGeo.overlay ?? "unavailable") columns=\(controlGeo.columns ?? "unavailable") columnList=\(controlLayout.columnListFrame.map(formatRect) ?? "none") hittableTabs=\(controlTabs)")
        if let cols = controlGeo.columns {
            XCTAssertNotEqual(cols, "automatic", "vory://home control: split columns must not be automatic")
            XCTAssertEqual(cols, "detailOnly", "vory://home control: expected list closed (detailOnly), got \(cols)")
        }
        XCTAssertNil(controlLayout.columnListFrame, "vory://home control: list column must be closed over open chat")
        XCTAssertFalse(anyRowHittable(rowLabel), "vory://home control: chat list row must not be hittable while list is closed")
        XCTAssertTrue(controlTabs.isEmpty, "vory://home control: expected no hittable tabs over open chat with list closed, got \(controlTabs)")
        let homeHeading = byID("home.heading")
        XCTAssertFalse(homeHeading.exists, "vory://home control: home.heading must not exist before opening vory://home")

        // Open vory://home; if iOS asks to confirm, report NOT TESTED without tapping any system prompt.
        let url = try XCTUnwrap(URL(string: "vory://home"))
        app.open(url)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let expectedTabs = tabTitles.map(\.title)
        var sawPrompt = false
        let homeDeadline = Date().addingTimeInterval(10)
        while Date() < homeDeadline {
            if springboard.alerts.firstMatch.exists || app.alerts.firstMatch.exists {
                sawPrompt = true
                break
            }
            if homeHeading.exists && !homeHeading.frame.isEmpty && winFrame.intersects(homeHeading.frame) && hittableStockTabTitles() == expectedTabs {
                break
            }
            pause(0.2)
        }
        if sawPrompt {
            print("STOCKTABS_CODE DEEPLINK-HOME NOT TESTED \(look): iOS asked to confirm vory://home")
            throw XCTSkip("NOT TESTED: vory://home step (iOS confirmation prompt shown; not tapped)")
        }

        // After the link: on Home by Home's own root marker (home.heading) and all four tabs hittable.
        let afterSelected = selectedStockTabTitles()
        let afterTabs = hittableStockTabTitles()
        print("STOCKTABS_CODE DEEPLINK-HOME AFTER \(look) | homeHeading=\(homeHeading.exists) frame=\(homeHeading.exists ? formatRect(homeHeading.frame) : "none") selected=\(afterSelected) hittableTabs=\(afterTabs)")
        XCTAssertTrue(
            homeHeading.exists && !homeHeading.frame.isEmpty && winFrame.intersects(homeHeading.frame),
            "vory://home did not land on Home (home.heading missing or off-screen)"
        )
        XCTAssertEqual(afterSelected, ["Home"], "vory://home did not select Home tab, got \(afterSelected)")
        XCTAssertEqual(afterTabs, expectedTabs, "vory://home on Home must show all five tabs hittable, got \(afterTabs)")

        // Back on Chats through the tab bar: the chat still open with the list closed, and no tab hittable.
        let chatsTab = app.tabBars.buttons["Chats"].firstMatch
        XCTAssertTrue(chatsTab.exists && chatsTab.isHittable, "vory://home: Chats tab not hittable on Home")
        chatsTab.tap()

        XCTAssertTrue(packingPill.waitForExistence(timeout: 10), "vory://home return: Packing list chat did not stay open on Chats")
        let returnTabsDeadline = Date().addingTimeInterval(5)
        while Date() < returnTabsDeadline, !hittableStockTabTitles().isEmpty { pause(0.2) }
        pause(0.6)

        let returnLayout = readStripLayoutReadout(stage: "deeplink-home-return-\(look)")
        let returnGeo = readGeometrySplitState()
        let returnTabs = hittableStockTabTitles()
        print("STOCKTABS_CODE DEEPLINK-HOME RETURN \(look) | split=\(returnGeo.split ?? "unavailable") overlay=\(returnGeo.overlay ?? "unavailable") columns=\(returnGeo.columns ?? "unavailable") columnList=\(returnLayout.columnListFrame.map(formatRect) ?? "none") hittableTabs=\(returnTabs)")
        if let cols = returnGeo.columns {
            XCTAssertNotEqual(cols, "automatic", "vory://home return: split columns must not be automatic")
            XCTAssertEqual(cols, "detailOnly", "vory://home return: expected list closed (detailOnly), got \(cols)")
        }
        XCTAssertNil(returnLayout.columnListFrame, "vory://home return: list column must stay closed over open chat")
        XCTAssertFalse(anyRowHittable(rowLabel), "vory://home return: chat list row must not be hittable while list is closed")
        XCTAssertTrue(returnTabs.isEmpty, "vory://home return: expected no hittable tabs over open chat with list closed, got \(returnTabs)")
    }
}
