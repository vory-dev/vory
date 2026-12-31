import XCTest

/// Verification UI tests for the iPhone Duo's two-column Chats split view across open side (`951x669`) and open upright
/// (`669x951`) poses, plus the Duo transcript row-top clearance check after scrolling to the top of the thread:
///   1. `testTapRowOpensChatAndUprightRetapClosesList`:
///      - Verifies tapping a stock sidebar row cell selects the chat into the detail column (`count 1`, `chat.titlePill`,
///        `chat.more`, the reply bar at rest (`composer.pill`), no `BackButton`, no `chat.back`) on both open side and open upright poses.
///      - On open side: verifies the list stays hittable beside the chat, selecting a second row replaces the detail
///        chat at `count 1`, and `Hide Sidebar` / `Show Sidebar` hide and restore the list column while keeping `count 1`.
///      - On open upright: verifies selecting a row dismisses the list overlay (`detailOnly`), `Show Sidebar` brings the
///        overlay back over the open chat, re-tapping the already-open chat row closes the overlay while keeping the
///        same chat open at `count 1`, and selecting another row replaces the chat and closes the overlay.
///   2. `testRowTopClearsChromeAfterScrollingToTop`:
///      - Opens the demo thread on Duo poses, scrolls downward in the chat column's window-normalized coordinate space
///        until the top row settles, requires actual scroll movement when the thread starts scrolled past its first
///        message (such as on `open-side`), and asserts the top row clears the chat column's top chrome within 0.5 pt.
///   3. `testUprightLinkFromHomeOpensTheChatAlone`:
///      - Open upright, on Home before Chats was ever in front: a link opens its chat with no list over it, and
///        `Show Sidebar` then brings the list, which stays.
///   - Every check that lacks the required pose, probe readout, row, toggle, chrome, or scroll movement reports
///     `NOT TESTED` and either skips (`XCTSkip`) or fails (`XCTFail`), never passing silently.
@MainActor
final class DuoChatsSplitUITests: XCTestCase {
    private var app: XCUIApplication!
    private var cues = 0

    /// Asks the runner for one posture press on a `SPLIT81 CUE <n> <open|closed|rotate>` line, counted from 1 in each
    /// test. The window read that follows is the proof that the press took.
    private func cue(_ button: String) {
        cues += 1
        print("SPLIT81 CUE \(cues) \(button)")
        fflush(nil)
    }

    private enum ChatPose: String {
        case closed
        case openUpright = "open-upright"
        case openSide = "open-side"
        case phone
    }

    private struct StripLayoutReadout {
        var raw: String
        var device: String?
        var columnListFrame: CGRect?
    }

    private struct GeometrySplitState {
        var split: String?
        var overlay: String?
        var columns: String?
    }

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// On the screen: one that has gone can still exist, below the window.
    private var keyboardIsUp: Bool {
        let keys = app.keyboards.firstMatch
        return keys.exists && !keys.frame.isEmpty && keys.frame.minY < app.windows.firstMatch.frame.maxY - 20
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var stockChatBack: XCUIElement {
        app.buttons.matching(identifier: "BackButton").firstMatch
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

    private func parseRect(_ raw: String) -> CGRect? {
        let nums = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 4 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    /// The reply bar's and the page's bottom inset's moves so far, by the app's own notes (`-vory-thread-notes`).
    private func barMoves() -> [String] {
        (elementText("debug.chatpath") ?? "").split(separator: "\n").map(String.init)
            .filter { $0.contains(" dock ") || $0.contains(" page ") || $0.contains(" refused ") }
    }

    private func launchDemo(look: String, probes: Bool, tab: String = "chats", moves: Bool = false) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", tab,
            "-restore.openChat", "none",
            "-colorSchemePreference", look,
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-strip-finder",
        ]
        if probes {
            args += ["-vory-geometry-probe", "-vory-path-probe"]
        }
        if moves { args.append("-vory-thread-notes") }
        app.launchArguments = args
        app.launch()
    }

    private func readUIKitStripItemCount() -> Int {
        let el = byID("debug.stripitems")
        guard el.exists, let raw = el.value as? String, !raw.hasPrefix("none"), raw != "missing" else { return 0 }
        return raw.split(separator: "\n").filter { $0.split(separator: "|", omittingEmptySubsequences: false).count == 3 }.count
    }

    private func readChatPose(stripItems: Int) -> ChatPose? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return f.width < 550 ? .phone : nil }
        if f.width < 550 { return stripItems > 0 ? .closed : nil }
        if f.width >= 600, f.width < 700, f.height > f.width { return .openUpright }
        if f.width > f.height, f.height < 700 { return .openSide }
        return nil
    }

    private func readStripLayoutReadout(stage: String) -> StripLayoutReadout {
        let el = byID("debug.striplayout")
        let raw = el.exists ? ((el.value as? String) ?? "none: nil value") : "missing"
        print("DUO_SPLIT STRIPLAYOUT \(stage) | \(raw.replacingOccurrences(of: "\n", with: " / "))")
        var result = StripLayoutReadout(raw: raw, device: nil, columnListFrame: nil)
        guard raw != "missing", !raw.hasPrefix("none") else { return result }
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "device":
                result.device = parts[1].trimmingCharacters(in: .whitespaces)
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

    private func pathCount() -> String? {
        guard let raw = elementText("debug.chatpath") else { return nil }
        return raw.split(separator: "\n").first.map(String.init)
    }

    private func hittableRow(_ label: NSPredicate) -> XCUIElement {
        let query = app.chatListRows(label)
        return query.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? query.firstMatch
    }

    private func anyRowHittable(_ label: NSPredicate) -> Bool {
        app.chatListRows(label).allElementsBoundByIndex.contains(where: { $0.isHittable })
    }

    private func becomesHittable(_ el: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if el.exists && el.isHittable { return true }
            pause(0.2)
        }
        return el.exists && el.isHittable
    }

    private static let samplerTargetStep: TimeInterval = 0.05
    private static let minimumSamplerReadings = 4
    /// A flash shorter than the slowest gap between two readings can fall between them unseen. 250 ms keeps that
    /// bound under the length of a page's push transition (about 350 ms), so a tab bar riding in on a page's
    /// entrance can't hide whole between two readings, and leaves room for a slow snapshot.
    private static let samplerSlowestGapLimitMs = 250

    /// Returns every hittable tab label currently in sight across both `app.tabBars` (using prefix matching so
    /// badged labels like `"Chats, 2 notifications"` are still caught) and vertical side-strip edge buttons
    /// (which live outside `app.tabBars` and are read directly without `sideStrip()`'s stability filter), matched
    /// by an exact or badged tab title so a control like "More options" doesn't count as a tab.
    private func visibleTabButtons() -> [String] {
        let win = app.windows.firstMatch.frame
        guard !win.isEmpty else { return [] }
        var seen: [String] = []
        for title in ["Bots", "Chats", "Tasks", "Home", "More", "Settings"] {
            let matches = app.tabBars.buttons.matching(XCUIApplication.stockTab(title)).allElementsBoundByIndex
            if let hit = matches.first(where: { $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.intersects(win) }) {
                seen.append(hit.label)
            }
        }
        // Vertical side-strip tab buttons sit along the leading or trailing 120 pt edge outside `app.tabBars`.
        let edgeButtons = app.buttons.matching(NSPredicate(format: "identifier == ''")).allElementsBoundByIndex
        for b in edgeButtons where b.exists && b.isHittable {
            let f = b.frame
            guard !f.isEmpty, f.intersects(win), f.midX <= win.minX + 120 || f.midX >= win.maxX - 120 else { continue }
            guard let id = TabTitles.exactOrBadgedID(forLabel: b.label),
                  ["bots", "chats", "cron", "dashboard", "settings"].contains(id),
                  !seen.contains(b.label) else { continue }
            seen.append(b.label)
        }
        return seen
    }

    private func snapshotNodes(_ root: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        var out: [any XCUIElementSnapshot] = []
        func walk(_ node: any XCUIElementSnapshot) {
            out.append(node)
            for child in node.children { walk(child) }
        }
        walk(root)
        return out
    }

    private func snapshotText(_ node: any XCUIElementSnapshot) -> String? {
        if !node.label.isEmpty { return node.label }
        return node.value as? String
    }

    /// Reads visible tabs (bottom `tabBar` buttons with prefix badge matching, plus side-strip edge buttons)
    /// from one accessibility snapshot.
    private func snapshotVisibleTabs(in nodes: [any XCUIElementSnapshot], win: CGRect) -> (barFrame: CGRect, labels: [String], shown: Bool) {
        guard !win.isEmpty else { return (.zero, [], false) }
        var barFrame = CGRect.zero
        var labels: [String] = []
        if let bar = nodes.first(where: { $0.elementType == .tabBar && !$0.frame.isEmpty && $0.frame.intersects(win) }) {
            barFrame = bar.frame
            for child in snapshotNodes(bar) where child.elementType == .button && !child.identifier.hasPrefix("keys.") {
                guard !child.frame.isEmpty, child.frame.intersects(win),
                      TabTitles.id(forLabel: child.label) != nil else { continue }
                if !labels.contains(child.label) { labels.append(child.label) }
            }
        }
        for node in nodes where node.elementType == .button && node.identifier.isEmpty {
            let f = node.frame
            guard !f.isEmpty, f.intersects(win), f.midX <= win.minX + 120 || f.midX >= win.maxX - 120 else { continue }
            guard let id = TabTitles.exactOrBadgedID(forLabel: node.label),
                  ["bots", "chats", "cron", "dashboard", "settings"].contains(id),
                  !labels.contains(node.label) else { continue }
            labels.append(node.label)
        }
        let barVisible = !barFrame.isEmpty && barFrame.intersects(win) && barFrame.minY < win.maxY - 1
        return (barFrame, labels, barVisible || !labels.isEmpty)
    }

    private func parseColumnsState(from geoText: String?) -> String {
        guard let geoText else { return "-" }
        let tokens = geoText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let idx = tokens.lastIndex(of: "columns"), idx + 1 < tokens.count else { return "-" }
        return tokens[idx + 1]
    }

    // MARK: - 3. A Link From Home (Upright)

    /// The chat opens as the Chats page first comes up, before the split view has said how its columns stand. The list must
    /// not come over the chat a moment later.
    func testUprightLinkFromHomeOpensTheChatAlone() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true, tab: "dashboard")
        defer { app.terminate() }
        guard byID("home.heading").waitForExistence(timeout: 30) else {
            XCTFail("NOT TESTED: Home did not come up within 30 s")
            return
        }
        let win = app.windows.firstMatch.frame
        guard win.width >= 600, win.width < 700, win.height > win.width else {
            throw XCTSkip("NOT TESTED: requires the open Duo upright (got \(Int(win.width))x\(Int(win.height)))")
        }
        pause(2.0)
        // Control: verify the tabs-hidden check actually detects the visible tab bar on Home root before the link.
        let controlTabs = visibleTabButtons()
        guard !controlTabs.isEmpty else {
            XCTFail("NOT TESTED: control failed — tabs-hidden check saw no tabs on Home root before link")
            return
        }
        guard let before = elementText("debug.chatpath"), !before.contains("page appear") else {
            XCTFail("NOT TESTED: the Chats page was made before the link, or its notes are missing")
            return
        }
        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        app.open(URL(string: "vory://chat/20261014_081500_sprout?profile=default")!)
        guard packingPill.waitForExistence(timeout: 30) else {
            XCTFail("upright-\(look): the link did not open 'Packing list'")
            return
        }
        // The split view's late answer came within half a second in every start read. Looked at twice after that.
        for wait in [2.0, 2.0] {
            pause(wait)
            let geo = readGeometrySplitState()
            let tabs = visibleTabButtons()
            print("DUO_SPLIT LINK upright-\(look) | split=\(geo.split ?? "?") overlay=\(geo.overlay ?? "?") columns=\(geo.columns ?? "?") list=\(anyRowHittable(packing)) tabs=\(tabs)")
            XCTAssertEqual(geo.split, "yes", "upright-\(look): expected the split")
            XCTAssertEqual(geo.columns, "detailOnly", "upright-\(look): the list must stay away from a chat a link opened")
            XCTAssertFalse(anyRowHittable(packing), "upright-\(look): the list stands over the chat")
            XCTAssertFalse(tabs.isEmpty, "upright-\(look): the tab bar must stay under a chat a link opened")
        }
        let show = app.buttons["Show Sidebar"].firstMatch
        guard becomesHittable(show) else {
            XCTFail("upright-\(look): no Show Sidebar over the chat")
            return
        }
        show.tap()
        pause(2.5)
        let shown = readGeometrySplitState()
        print("DUO_SPLIT LINK shown upright-\(look) | columns=\(shown.columns ?? "?") list=\(anyRowHittable(packing))")
        XCTAssertNotEqual(shown.columns ?? "detailOnly", "detailOnly", "upright-\(look): Show Sidebar must bring the list")
        XCTAssertTrue(anyRowHittable(packing), "upright-\(look): the list a tap brought must stay")
        print("DUO_SPLIT LINK DONE upright-\(look)")
    }

    // MARK: - 3a. Chats From Bots, No Chat Open (Upright)

    /// As it's made, the split view may put the list away by itself (#1145). With no chat open the list is there all the same.
    func testUprightChatsFromBotsHasItsList() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        defer { app.terminate() }
        for n in 1...3 {
            launchDemo(look: look, probes: false, tab: "bots")
            guard let chats = app.appTab("chats", title: "Chats", timeout: 30) else { throw XCTSkip("NOT TESTED: no Chats tab in reach, start \(n)") }
            let win = app.windows.firstMatch.frame
            guard win.width >= 600, win.width < 700, win.height > win.width else {
                throw XCTSkip("NOT TESTED: requires the open Duo upright (got \(Int(win.width))x\(Int(win.height)))")
            }
            pause(2.0)
            chats.tap()
            guard byID("chats.noChat").waitForExistence(timeout: 10) else { throw XCTSkip("NOT TESTED: no empty page in Chats, start \(n)") }
            pause(4.0)
            guard anyRowHittable(packing) else {
                XCTFail("upright-\(look): Chats came without its list from Bots, start \(n)")
                return
            }
        }
        print("DUO_SPLIT FROM BOTS DONE upright-\(look)")
    }

    // MARK: - 3b. A Link From an Open Home Chat Into Upright Chats

    /// Open Duo upright with a chat already open on Home, then a link opens a chat in Chats' detail column: asserts one
    /// reading taken just before the link shows the tabs, then, once the link has been opened, samples with
    /// single-snapshot reads for 3 s, prints the actual achieved period and first reading time, verifies the
    /// linked chat itself opened, and asserts the tabs are there at every reading. Any reading without tabs
    /// fails, even when too few readings came; with none, too few readings or a slowest gap over
    /// `samplerSlowestGapLimitMs` is NOT TESTED.
    func testUprightLinkFromOpenHomeChatKeepsTabs() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true, tab: "dashboard")
        defer { app.terminate() }

        guard byID("home.heading").waitForExistence(timeout: 30) else {
            XCTFail("NOT TESTED: Home did not come up within 30 s")
            return
        }
        let win = app.windows.firstMatch.frame
        let startLayout = readStripLayoutReadout(stage: "home-link-start-\(look)")
        guard startLayout.device == "duo", win.width >= 600, win.width < 700, win.height > win.width else {
            throw XCTSkip("NOT TESTED: requires the open Duo upright (got \(Int(win.width))x\(Int(win.height)), device '\(startLayout.device ?? "missing")')")
        }
        pause(1.5)

        // Control: prove both the live check and the snapshot sampler detect visible tabs on Home root.
        let controlLiveTabs = visibleTabButtons()
        let controlSnap: (barFrame: CGRect, labels: [String], shown: Bool) = {
            guard let root = try? app.snapshot() else { return (.zero, [], false) }
            let nodes = snapshotNodes(root)
            let w = nodes.first(where: { $0.elementType == .window && !$0.frame.isEmpty })?.frame ?? root.frame
            return snapshotVisibleTabs(in: nodes, win: w)
        }()
        print("DUO_SPLIT HOME_LINK_CONTROL upright-\(look) | liveTabs=\(controlLiveTabs) snapShown=\(controlSnap.shown) snapLabels=\(controlSnap.labels)")
        guard !controlLiveTabs.isEmpty, controlSnap.shown else {
            XCTFail("NOT TESTED: control failed — tabs-hidden checks did not see tabs on Home root (live=\(controlLiveTabs), snap=\(controlSnap.labels))")
            return
        }

        // Open a chat on Home from "Pick up where you left off", scrolling via the window if needed.
        let soilPredicate = NSPredicate(format: "label CONTAINS[c] 'Soil for the raised beds'")
        let windowEl = app.windows.firstMatch
        var homeChatRow = app.buttons.matching(soilPredicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        for _ in 0..<6 where homeChatRow == nil {
            let from = windowEl.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let to = windowEl.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: to)
            pause(0.5)
            homeChatRow = app.buttons.matching(soilPredicate).allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        }
        guard let rowToTap = homeChatRow else {
            XCTFail("NOT TESTED: 'Soil for the raised beds' row did not appear on Home")
            return
        }
        rowToTap.tap()

        let soilPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Soil for the raised beds'"))
            .firstMatch
        guard soilPill.waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: chat did not open on Home before link")
            return
        }
        pause(1.0)
        DuoTestHelpers.capturePicture(self, name: "duo-split-home-link-before-\(look)", app: app)
        let beforeTabs = visibleTabButtons()
        XCTAssertFalse(beforeTabs.isEmpty, "upright-\(look): tab bar must stay under Home's open chat")

        // One reading just before the link (asserted: tabs), then single-snapshot reads for 3 s once it is opened.
        let packingPredicate = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch

        struct Tick {
            let t: TimeInterval
            let packingShown: Bool
            let columns: String
            let tabBarFrame: CGRect
            let tabShown: Bool
            let tabs: [String]
        }

        func takeTick(elapsed: TimeInterval) -> Tick? {
            guard let root = try? app.snapshot() else { return nil }
            let nodes = snapshotNodes(root)
            let liveWin = nodes.first(where: { $0.elementType == .window && !$0.frame.isEmpty })?.frame ?? root.frame
            let snapTabs = snapshotVisibleTabs(in: nodes, win: liveWin)
            let geoText = nodes.first(where: { $0.identifier == "geometry.window" }).flatMap(snapshotText)
            let columns = parseColumnsState(from: geoText)
            let packingShown = nodes.contains {
                $0.identifier == "chat.titlePill" && $0.label.localizedCaseInsensitiveContains("Packing list")
            }
            return Tick(
                t: elapsed,
                packingShown: packingShown,
                columns: columns,
                tabBarFrame: snapTabs.barFrame,
                tabShown: snapTabs.shown,
                tabs: snapTabs.labels
            )
        }

        guard let preTick = takeTick(elapsed: 0) else {
            XCTFail("NOT TESTED: no reading could be taken just before the link")
            return
        }
        print(String(
            format: "DUO_SPLIT HOME_LINK_SAMPLE upright-%@ pre t=%.3fs packing=%@ columns=%@ tabBar=(%.0f,%.0f,%.0f,%.0f) tabShown=%@ tabs=%@",
            look, preTick.t, preTick.packingShown ? "yes" : "no", preTick.columns,
            Double(preTick.tabBarFrame.minX), Double(preTick.tabBarFrame.minY),
            Double(preTick.tabBarFrame.width), Double(preTick.tabBarFrame.height),
            preTick.tabShown ? "yes" : "no", preTick.tabs.joined(separator: ",")
        ))
        XCTAssertTrue(preTick.tabShown, "upright-\(look): the reading just before the link showed no tabs under Home's open chat (frame=\(preTick.tabBarFrame))")

        let actionStart = Date()
        app.open(URL(string: "vory://chat/20261014_081500_sprout?profile=default")!)
        let openReturned = Date().timeIntervalSince(actionStart)

        var ticks: [Tick] = []
        let loopStart = Date()
        let duration: TimeInterval = 3.0
        var nextAt = loopStart
        let end = loopStart.addingTimeInterval(duration)

        while true {
            let now = Date()
            if now.timeIntervalSince(loopStart) > duration + 0.005 { break }
            if let tick = takeTick(elapsed: now.timeIntervalSince(actionStart)) {
                ticks.append(tick)
                print(String(
                    format: "DUO_SPLIT HOME_LINK_SAMPLE upright-%@ post t=%.3fs packing=%@ columns=%@ tabBar=(%.0f,%.0f,%.0f,%.0f) tabShown=%@ tabs=%@",
                    look,
                    tick.t,
                    tick.packingShown ? "yes" : "no",
                    tick.columns,
                    Double(tick.tabBarFrame.minX), Double(tick.tabBarFrame.minY),
                    Double(tick.tabBarFrame.width), Double(tick.tabBarFrame.height),
                    tick.tabShown ? "yes" : "no",
                    tick.tabs.joined(separator: ",")
                ))
            }

            nextAt = nextAt.addingTimeInterval(Self.samplerTargetStep)
            let after = Date()
            if after >= end { break }
            if nextAt > after {
                pause(min(nextAt.timeIntervalSince(after), end.timeIntervalSince(after)))
            } else {
                nextAt = after
            }
        }

        DuoTestHelpers.capturePicture(self, name: "duo-split-home-link-after-\(look)", app: app)
        // Any reading without tabs fails, whatever else came: too few readings or slow gaps can't make it NOT TESTED.
        let bareTicks = ticks.filter { !$0.tabShown }
        XCTAssertEqual(bareTicks.count, 0, "upright-\(look): the tabs were away on \(bareTicks.count) of \(ticks.count) readings after the link from Home's open chat, first at t=\(bareTicks.first.map { String(format: "%.3fs", $0.t) } ?? "-")")
        guard ticks.count >= Self.minimumSamplerReadings, let first = ticks.first, let last = ticks.last else {
            guard bareTicks.isEmpty else { return }
            throw XCTSkip("NOT TESTED: too few readings after opening link (\(ticks.count) < \(Self.minimumSamplerReadings))")
        }
        let gaps = zip(ticks, ticks.dropFirst()).map { $1.t - $0.t }
        let meanMs = gaps.isEmpty ? 0 : Int(((gaps.reduce(0, +) / Double(gaps.count)) * 1000).rounded())
        let maxMs = gaps.isEmpty ? 0 : Int(((gaps.max() ?? 0) * 1000).rounded())
        print(String(
            format: "DUO_SPLIT HOME_LINK_TIMING upright-%@ openReturned=%.3fs firstReading=%.3fs (postReturn=%.3fs) readings=%d achievedPeriodMean=%dms achievedPeriodMax=%dms",
            look, openReturned, first.t, max(0, first.t - openReturned), ticks.count, meanMs, maxMs
        ))
        if bareTicks.isEmpty, maxMs > Self.samplerSlowestGapLimitMs {
            throw XCTSkip("NOT TESTED: the slowest gap between readings was \(maxMs) ms, over the \(Self.samplerSlowestGapLimitMs) ms limit, so a shorter flash could fall between two readings")
        }
        print(String(
            format: "DUO_SPLIT HOME_LINK_SCOPE upright-%@ no-flash verdict holds only after firstReading t=%.3fs and only for flashes longer than %dms (max period; mean %dms)",
            look, first.t, maxMs, meanMs
        ))

        // Require something only the linked chat has (never chat.dock, which Home's chat already had).
        guard packingPill.exists else {
            XCTFail("NOT TESTED: link did not open 'Packing list' in Chats within 3 s (soilPill=\(soilPill.exists))")
            return
        }
        // With a hardware keyboard, which the simulator can have from the Mac, the linked chat may take the cursor while it
        // loads. The keyboard covers the tabs then, so it goes first.
        if keyboardIsUp {
            print("DUO_SPLIT HOME_LINK_KEYBOARD upright-\(look) | up after the link, swiped away")
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.28))
                .press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.80)))
            pause(1.5)
            guard !keyboardIsUp else { return XCTFail("NOT TESTED: the keyboard stayed over the tabs") }
        }
        let settledLiveTabs = visibleTabButtons()
        let geo = readGeometrySplitState()
        print("DUO_SPLIT HOME_LINK_SUMMARY upright-\(look) samples=\(ticks.count) tabsAwayCount=\(bareTicks.count) firstShown=\(first.tabShown) lastShown=\(last.tabShown) liveTabs=\(settledLiveTabs) columns=\(geo.columns ?? "?") path=\(pathCount() ?? "?")")

        XCTAssertFalse(settledLiveTabs.isEmpty, "upright-\(look): live tabs check saw no tabs under the linked chat")
        XCTAssertEqual(geo.columns, "detailOnly", "upright-\(look): list must stay away over linked chat")
        XCTAssertFalse(anyRowHittable(packingPredicate), "upright-\(look): list row stands over linked chat")
    }

    // MARK: - 4. Turn From Side to Upright With a Chat Open

    /// Open Duo on its side with a chat open, turned upright by the runner (a rotate cue): the chat stays at count 1,
    /// the list stays away, and the tab bar is under the open upright chat. A second rotate cue turns it back
    /// on its side.
    func testTurnFromSideToUprightKeepsTabBarUnderOpenChat() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true, moves: true)
        defer { app.terminate() }

        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        guard app.chatListRows(packing).firstMatch.waitForExistence(timeout: 30) else {
            XCTFail("NOT TESTED: demo chat rows did not load within 30 s")
            return
        }
        pause(1.0)
        let startWin = app.windows.firstMatch.frame
        let startLayout = readStripLayoutReadout(stage: "turn-start-\(look)")
        guard startLayout.device == "duo", startWin.width > startWin.height, startWin.height >= 600, startWin.height < 700 else {
            throw XCTSkip("NOT TESTED: requires the open Duo on its side (got \(Int(startWin.width))x\(Int(startWin.height)), device '\(startLayout.device ?? "missing")')")
        }
        // Control: verify the tabs check detects the side strip on open-side before opening a chat.
        let sideControlTabs = visibleTabButtons()
        guard !sideControlTabs.isEmpty else {
            XCTFail("NOT TESTED: control failed — tabs check saw no side-strip tabs on open-side before turn")
            return
        }

        hittableRow(packing).tap()
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        guard packingPill.waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: chat did not open on open-side before turning")
            return
        }
        pause(1.0)
        XCTAssertEqual(pathCount(), "count 1", "open-side-\(look): expected count 1 before turn")
        DuoTestHelpers.capturePicture(self, name: "duo-split-turn-side-\(look)", app: app)

        let sideGap = Double(app.windows.firstMatch.frame.maxY - byID("chat.dock").frame.maxY)
        let movesOnSide = barMoves()
        cue("rotate")
        let turnDeadline = Date().addingTimeInterval(60)
        var reachedUpright = false
        while Date() < turnDeadline {
            let f = app.windows.firstMatch.frame
            if f.width >= 600, f.width < 700, f.height > f.width {
                reachedUpright = true
                break
            }
            pause(0.2)
        }
        guard reachedUpright else {
            let f = app.windows.firstMatch.frame
            throw XCTSkip("NOT TESTED: turn from side to upright did not take (window \(Int(f.width))x\(Int(f.height)))")
        }
        pause(1.5)
        DuoTestHelpers.capturePicture(self, name: "duo-split-turn-upright-\(look)", app: app)

        let geo = readGeometrySplitState()
        let tabs = visibleTabButtons()
        print("DUO_SPLIT TURN-MOVES-\(look) | \(barMoves().filter { !movesOnSide.contains($0) })")
        print("DUO_SPLIT TURN upright-\(look) | columns=\(geo.columns ?? "?") path=\(pathCount() ?? "?") list=\(anyRowHittable(packing)) tabs=\(tabs)")
        XCTAssertEqual(pathCount(), "count 1", "turn-upright-\(look): chat must stay at count 1 after turning from side")
        XCTAssertTrue(packingPill.exists, "turn-upright-\(look): open chat pill disappeared after turning from side")
        XCTAssertEqual(geo.columns, "detailOnly", "turn-upright-\(look): list must stay away after turning from side")
        XCTAssertFalse(anyRowHittable(packing), "turn-upright-\(look): list row stands over the open chat after turn")
        XCTAssertFalse(tabs.isEmpty, "turn-upright-\(look): tab bar must be under the open chat after turning from side")
        XCTAssertEqual(Double(app.tabBars.firstMatch.frame.minY - byID("chat.dock").frame.maxY), 8, accuracy: 1.5,
                       "turn-upright-\(look): the reply bar's gap above the tab bar after turning from side")

        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(becomesHittable(show, timeout: 6), "turn-upright-\(look): Show Sidebar must be reachable after turn")
        // The tab bar stays with the list over the chat as well.
        show.tap()
        pause(1.2)
        XCTAssertFalse(visibleTabButtons().isEmpty, "turn-upright-\(look): tab bar must stay with the list over the chat")

        cue("rotate")
        let backDeadline = Date().addingTimeInterval(60)
        var backOnSide = false
        while Date() < backDeadline {
            let f = app.windows.firstMatch.frame
            if f.width > f.height, f.height >= 600, f.height < 700 {
                backOnSide = true
                break
            }
            pause(0.25)
        }
        let backWin = app.windows.firstMatch.frame
        print("DUO_SPLIT TURN back-\(look) | window=\(Int(backWin.width))x\(Int(backWin.height)) side=\(backOnSide)")
        guard backOnSide else {
            throw XCTSkip("NOT TESTED: turn back to the side did not take (window \(Int(backWin.width))x\(Int(backWin.height)))")
        }
        pause(1.5)
        let backGap = Double(app.windows.firstMatch.frame.maxY - byID("chat.dock").frame.maxY)
        print("DUO_SPLIT TURN-BACK-GAP \(look) | reply bar \(backGap) pt above the window's bottom, \(sideGap) before the turn")
        XCTAssertEqual(backGap, sideGap, accuracy: 1.5, "turn-back-\(look): the reply bar isn't down again on the side")
    }

    // MARK: - 5. Fold and Reopen With a Chat Open

    /// Open Duo with a chat open, folded to closed and reopened (the runner presses on the cue line printed beside each
    /// READY line):
    /// the chat stays open throughout, the tabs are away when closed, and the tab bar is under the chat when upright.
    func testFoldAndReopenKeepsChatAndTabBar() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true, moves: true)
        defer { app.terminate() }

        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        guard app.chatListRows(packing).firstMatch.waitForExistence(timeout: 30) else {
            XCTFail("NOT TESTED: demo chat rows did not load within 30 s")
            return
        }
        pause(1.0)
        let startWin = app.windows.firstMatch.frame
        let startStrip = readUIKitStripItemCount()
        guard let startPose = readChatPose(stripItems: startStrip), startPose == .openUpright || startPose == .openSide else {
            throw XCTSkip("NOT TESTED: fold/reopen test requires starting on the open Duo (got \(Int(startWin.width))x\(Int(startWin.height)))")
        }
        let startLayout = readStripLayoutReadout(stage: "fold-start-\(look)")
        guard startLayout.device == "duo" else {
            throw XCTSkip("NOT TESTED: requires Duo device readout (got '\(startLayout.device ?? "missing")')")
        }
        // Control: verify the tabs check detects visible tabs on the starting Chats list before opening a chat.
        let foldStartControlTabs = visibleTabButtons()
        guard !foldStartControlTabs.isEmpty else {
            XCTFail("NOT TESTED: control failed — tabs check saw no tabs on open Duo Chats list before fold")
            return
        }

        hittableRow(packing).tap()
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        guard packingPill.waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            XCTFail("NOT TESTED: chat did not open before fold")
            return
        }
        pause(1.0)
        XCTAssertEqual(pathCount(), "count 1", "fold-open-\(look): expected count 1 before fold")
        if startPose == .openUpright {
            XCTAssertFalse(visibleTabButtons().isEmpty, "fold-open-\(look): tab bar must stay under the upright open chat before fold")
        }
        DuoTestHelpers.capturePicture(self, name: "duo-split-fold-before-\(look)", app: app)

        print("DUO_SPLIT FOLD-READY-\(look)")
        fflush(nil)
        cue("closed")
        let foldDeadline = Date().addingTimeInterval(60)
        var reachedClosed = false
        while Date() < foldDeadline {
            let f = app.windows.firstMatch.frame
            if f.width < 500, f.height > f.width {
                reachedClosed = true
                break
            }
            pause(0.25)
        }
        guard reachedClosed else {
            throw XCTSkip("NOT TESTED: fold to closed Duo pose did not arrive within 60 s")
        }
        pause(1.5)
        DuoTestHelpers.capturePicture(self, name: "duo-split-fold-closed-\(look)", app: app)
        let closedTabs = visibleTabButtons()
        print("DUO_SPLIT FOLD closed-\(look) | path=\(pathCount() ?? "?") back=\(stockChatBack.exists) tabs=\(closedTabs)")
        XCTAssertEqual(pathCount(), "count 1", "fold-closed-\(look): chat must stay at count 1 after folding")
        XCTAssertTrue(packingPill.exists, "fold-closed-\(look): chat pill missing after folding")
        XCTAssertTrue(stockChatBack.waitForExistence(timeout: 5), "fold-closed-\(look): closed Duo must show stock BackButton")
        XCTAssertFalse(byID("chat.back").exists, "fold-closed-\(look): custom chat.back must not appear")
        XCTAssertTrue(closedTabs.isEmpty, "fold-closed-\(look): tabs (tab bar or side strip) must stay hidden over chat when closed (saw \(closedTabs))")

        // Folded, nothing of the open Duo's tab bar is kept free under the reply bar.
        let foldedGap = Double(app.windows.firstMatch.frame.maxY - byID("chat.dock").frame.maxY)
        print("DUO_SPLIT FOLD closed-\(look) | reply bar \(foldedGap) pt above the window's bottom")
        XCTAssertLessThan(foldedGap, 34, "fold-closed-\(look): the reply bar stands too high when closed")

        let movesFolded = barMoves()
        print("DUO_SPLIT REOPEN-READY-\(look)")
        fflush(nil)
        cue("open")
        let reopenDeadline = Date().addingTimeInterval(60)
        var reachedOpen = false
        while Date() < reopenDeadline {
            let f = app.windows.firstMatch.frame
            if min(f.width, f.height) >= 600 {
                reachedOpen = true
                break
            }
            pause(0.25)
        }
        guard reachedOpen else {
            throw XCTSkip("NOT TESTED: reopen to open Duo pose did not arrive within 60 s")
        }
        pause(1.5)
        DuoTestHelpers.capturePicture(self, name: "duo-split-fold-reopened-\(look)", app: app)
        let reopenWin = app.windows.firstMatch.frame
        // Each move of the reply bar as the Duo opened, and the page's inset as it was measured.
        print("DUO_SPLIT REOPEN-MOVES-\(look) | \(barMoves().filter { !movesFolded.contains($0) })")
        let reopenGeo = readGeometrySplitState()
        let reopenTabs = visibleTabButtons()
        print("DUO_SPLIT REOPEN \(Int(reopenWin.width))x\(Int(reopenWin.height))-\(look) | columns=\(reopenGeo.columns ?? "?") path=\(pathCount() ?? "?") list=\(anyRowHittable(packing)) tabs=\(reopenTabs)")
        XCTAssertEqual(pathCount(), "count 1", "fold-reopen-\(look): chat must stay at count 1 after reopening")
        XCTAssertTrue(packingPill.exists, "fold-reopen-\(look): chat pill missing after reopening")
        XCTAssertFalse(stockChatBack.exists, "fold-reopen-\(look): stock BackButton must not appear in open split detail")
        XCTAssertFalse(byID("chat.back").exists, "fold-reopen-\(look): custom chat.back must not appear after reopening")
        if reopenWin.width >= 600, reopenWin.width < 700, reopenWin.height > reopenWin.width {
            XCTAssertEqual(reopenGeo.columns, "detailOnly", "fold-reopen-upright-\(look): list must stay away over reopened upright chat")
            XCTAssertFalse(anyRowHittable(packing), "fold-reopen-upright-\(look): list row stands over reopened upright chat")
            XCTAssertFalse(reopenTabs.isEmpty, "fold-reopen-upright-\(look): tab bar must be back under the reopened upright chat")
            XCTAssertEqual(Double(app.tabBars.firstMatch.frame.minY - byID("chat.dock").frame.maxY), 8, accuracy: 1.5,
                           "fold-reopen-upright-\(look): the reply bar's gap above the tab bar after reopening")
        }
    }

    // MARK: - 1. Row Selection (Side & Upright) and Upright Re-Tap Overlay Dismiss

    func testTapRowOpensChatAndUprightRetapClosesList() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true)
        defer { app.terminate() }

        let packingLabel = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        let soilLabel = NSPredicate(format: "label CONTAINS[c] 'Soil for the raised beds'")

        guard app.chatListRows(packingLabel).firstMatch.waitForExistence(timeout: 30) else {
            print("DUO_SPLIT NOT TESTED \(look): demo chat rows did not load")
            XCTFail("NOT TESTED: demo chat rows did not load within 30 s")
            return
        }
        guard byID("debug.stripitems").waitForExistence(timeout: 5),
              byID("debug.striplayout").waitForExistence(timeout: 5),
              byID("geometry.window").waitForExistence(timeout: 5),
              byID("debug.chatpath").waitForExistence(timeout: 5) else {
            print("DUO_SPLIT NOT TESTED \(look): required DEBUG readouts missing")
            XCTFail("NOT TESTED: required DEBUG readouts (-vory-strip-finder / -vory-geometry-probe / -vory-path-probe) missing")
            return
        }
        pause(1.0)

        let winFrame = app.windows.firstMatch.frame
        let stripCount = readUIKitStripItemCount()
        guard let pose = readChatPose(stripItems: stripCount), pose == .openSide || pose == .openUpright else {
            let poseDesc = readChatPose(stripItems: stripCount)?.rawValue ?? "unknown"
            print("DUO_SPLIT NOT TESTED \(look): requires open Duo side or upright pose (got \(poseDesc), window \(Int(winFrame.width))x\(Int(winFrame.height)))")
            throw XCTSkip("NOT TESTED: open Duo split test requires open-side or open-upright pose (got \(poseDesc), \(Int(winFrame.width))x\(Int(winFrame.height)))")
        }

        let tag = "\(pose.rawValue)-\(look)"
        let startLayout = readStripLayoutReadout(stage: "start-\(tag)")
        guard startLayout.device == "duo" else {
            print("DUO_SPLIT NOT TESTED \(tag): device readout is '\(startLayout.device ?? "missing")', expected 'duo'")
            throw XCTSkip("NOT TESTED: \(tag) requires iPhone Duo device readout (got '\(startLayout.device ?? "missing")')")
        }
        guard let initialListFrame = startLayout.columnListFrame else {
            print("DUO_SPLIT NOT TESTED \(tag): column list frame missing at launch")
            XCTFail("NOT TESTED: \(tag): column list frame missing at launch")
            return
        }

        let startGeo = readGeometrySplitState()
        print("DUO_SPLIT START \(tag) | window=\(formatRect(winFrame)) columnList=\(formatRect(initialListFrame)) split=\(startGeo.split ?? "?") overlay=\(startGeo.overlay ?? "?") columns=\(startGeo.columns ?? "?") path=\(pathCount() ?? "?")")
        XCTAssertEqual(startGeo.split, "yes", "\(tag): expected split=yes at launch")
        XCTAssertEqual(startGeo.overlay, pose == .openUpright ? "yes" : "no", "\(tag): unexpected overlay state at launch")
        XCTAssertEqual(pathCount(), "count 0", "\(tag): expected empty detail path before tapping a row")
        XCTAssertTrue(byID("chats.noChat").exists, "\(tag): expected chats.noChat placeholder before tapping a row")
        // The field has its id only while it's being typed in, so the bar at rest is asked for too.
        XCTAssertFalse(byID("composer.pill").exists, "\(tag): composer.pill must be absent before tapping a row")
        XCTAssertFalse(byID("composer.text").exists, "\(tag): composer.text must be absent before tapping a row")
        XCTAssertFalse(byID("chat.more").exists, "\(tag): chat.more must be absent before tapping a row")
        let startControlTabs = visibleTabButtons()
        guard !startControlTabs.isEmpty else {
            XCTFail("NOT TESTED: \(tag): control failed — tabs check saw no tabs on Chats list before opening a chat")
            return
        }

        let packingStart = hittableRow(packingLabel)
        let soilStart = hittableRow(soilLabel)
        guard packingStart.exists && packingStart.isHittable, soilStart.exists && soilStart.isHittable else {
            print("DUO_SPLIT NOT TESTED \(tag): Packing list or Soil for the raised beds row not hittable at launch")
            XCTFail("NOT TESTED: \(tag): both demo rows must be hittable at launch to judge selection and overlay dismissal")
            return
        }

        // Tap the first row ("Packing list", a pinned chat): must open in the split detail column on both poses.
        packingStart.tap()
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        // The reply bar at rest; the dock around it has the chat's width.
        let composer = byID("composer.pill")
        let dock = byID("chat.dock")
        let more = byID("chat.more")
        XCTAssertTrue(packingPill.waitForExistence(timeout: 15), "\(tag): tapping Packing list row did not open chat.titlePill")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "\(tag): chat.more missing after tapping Packing list row")
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "\(tag): composer.pill missing after tapping Packing list row")
        pause(1.0)

        XCTAssertEqual(pathCount(), "count 1", "\(tag): detail path must hold 1 selected route after tapping Packing list")
        XCTAssertFalse(byID("chats.noChat").exists, "\(tag): chats.noChat must disappear once a chat opens")
        XCTAssertFalse(stockChatBack.exists, "\(tag): stock BackButton must not appear in the split detail column")
        XCTAssertFalse(byID("chat.back").exists, "\(tag): custom chat.back must not appear in the split detail column")

        let soilPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Soil for the raised beds'"))
            .firstMatch

        switch pose {
        case .openSide:
            let sideLayout = readStripLayoutReadout(stage: "after-first-select-\(tag)")
            XCTAssertNotNil(sideLayout.columnListFrame, "\(tag): list column must stay visible beside the open chat")
            XCTAssertTrue(anyRowHittable(soilLabel), "\(tag): second chat row must remain hittable beside the open chat")
            XCTAssertTrue(becomesHittable(composer, timeout: 8), "\(tag): composer.pill must be hittable beside the list")

            // Selecting a second row ("Soil for the raised beds", unpinned) replaces the detail chat at count 1.
            hittableRow(soilLabel).tap()
            XCTAssertTrue(soilPill.waitForExistence(timeout: 15), "\(tag): tapping second row did not switch chat.titlePill")
            pause(0.8)
            XCTAssertEqual(pathCount(), "count 1", "\(tag): selecting second row must replace detail route (count 1), not push")
            XCTAssertFalse(stockChatBack.exists, "\(tag): stock BackButton appeared after second row selection")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): chat.back appeared after second row selection")

            // Hide Sidebar and Show Sidebar toggle the primary column without emptying the open chat or showing chat.back.
            let hideSidebar = app.buttons["Hide Sidebar"].firstMatch
            guard hideSidebar.waitForExistence(timeout: 5), hideSidebar.isHittable else {
                print("DUO_SPLIT NOT TESTED \(tag): Hide Sidebar toggle missing or not hittable")
                XCTFail("NOT TESTED: \(tag): Hide Sidebar toggle missing or not hittable")
                return
            }
            hideSidebar.tap()
            pause(1.0)
            let hiddenLayout = readStripLayoutReadout(stage: "hidden-\(tag)")
            XCTAssertNil(hiddenLayout.columnListFrame, "\(tag): Hide Sidebar did not hide the list column")
            XCTAssertFalse(anyRowHittable(soilLabel), "\(tag): list row stayed hittable after Hide Sidebar")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): chat.back must remain absent when sidebar is hidden")

            let showSidebar = app.buttons["Show Sidebar"].firstMatch
            guard showSidebar.waitForExistence(timeout: 5), showSidebar.isHittable else {
                print("DUO_SPLIT NOT TESTED \(tag): Show Sidebar toggle missing or not hittable after hiding list")
                XCTFail("NOT TESTED: \(tag): Show Sidebar toggle missing or not hittable after hiding list")
                return
            }
            showSidebar.tap()
            let showDeadline = Date().addingTimeInterval(6)
            while Date() < showDeadline, !anyRowHittable(soilLabel) { pause(0.2) }
            pause(0.8)
            let restoredLayout = readStripLayoutReadout(stage: "restored-\(tag)")
            XCTAssertNotNil(restoredLayout.columnListFrame, "\(tag): Show Sidebar did not restore the list column")
            XCTAssertTrue(anyRowHittable(soilLabel), "\(tag): list row not hittable after Show Sidebar")
            XCTAssertEqual(pathCount(), "count 1", "\(tag): Show Sidebar must keep the selected chat at count 1")

        case .openUpright:
            // Tapping a row upright automatically dismisses the overlay sidebar so the chat spans the full window.
            let closeDeadline = Date().addingTimeInterval(6)
            while Date() < closeDeadline, anyRowHittable(soilLabel) { pause(0.2) }
            pause(0.6)
            let closedLayout = readStripLayoutReadout(stage: "after-first-select-\(tag)")
            let closedGeo = readGeometrySplitState()
            XCTAssertNil(closedLayout.columnListFrame, "\(tag): selecting a chat upright must close the list overlay")
            XCTAssertEqual(closedGeo.columns, "detailOnly", "\(tag): expected detailOnly after selecting a chat upright")
            XCTAssertFalse(anyRowHittable(packingLabel), "\(tag): Packing list row stayed hittable after overlay closed")
            XCTAssertFalse(anyRowHittable(soilLabel), "\(tag): Soil row stayed hittable after overlay closed")
            XCTAssertTrue(becomesHittable(composer, timeout: 8), "\(tag): composer.pill must be hittable once overlay closes")
            // The dock is the chat's width less 12 pt on each side: 645 of 669 upright.
            XCTAssertTrue(dock.exists, "\(tag): chat.dock missing, the chat's width can't be read")
            XCTAssertGreaterThanOrEqual(
                dock.frame.width,
                winFrame.width * 0.80,
                "\(tag): dock width \(Int(dock.frame.width)) must span at least 80% of window \(Int(winFrame.width))"
            )
            XCTAssertFalse(visibleTabButtons().isEmpty, "\(tag): tab bar must stay under an open upright chat with list closed")

            // Open the overlay list over the open chat via Show Sidebar.
            let showSidebar = app.buttons["Show Sidebar"].firstMatch
            guard showSidebar.waitForExistence(timeout: 8), becomesHittable(showSidebar, timeout: 5) else {
                print("DUO_SPLIT NOT TESTED \(tag): Show Sidebar toggle missing over open upright chat")
                XCTFail("NOT TESTED: \(tag): Show Sidebar toggle missing or not hittable over open upright chat")
                return
            }
            showSidebar.tap()
            let overlayOpenDeadline = Date().addingTimeInterval(6)
            while Date() < overlayOpenDeadline, !(anyRowHittable(packingLabel) && anyRowHittable(soilLabel)) {
                pause(0.2)
            }
            pause(0.6)
            let overlayLayout = readStripLayoutReadout(stage: "overlay-open-\(tag)")
            XCTAssertNotNil(overlayLayout.columnListFrame, "\(tag): Show Sidebar did not bring the list overlay over the chat")
            XCTAssertTrue(anyRowHittable(packingLabel), "\(tag): Packing list row not hittable in upright overlay")
            XCTAssertTrue(anyRowHittable(soilLabel), "\(tag): Soil row not hittable in upright overlay")
            XCTAssertFalse(visibleTabButtons().isEmpty, "\(tag): control failed — tabs check saw no upright tabs with list overlay open")

            // A tap on the message field's part beside the list lands on what dims the chat: no cursor, no keyboard. The field
            // stands above the tab bar, so the test's own hit test finds it there, dimmed or not.
            let field = composer.frame, listEdge = overlayLayout.columnListFrame?.maxX ?? winFrame.maxX
            guard field.maxX > listEdge + 40 else {
                return XCTFail("NOT TESTED: \(tag): no part of the message field beside the list (\(field), list to \(listEdge))")
            }
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: (listEdge + field.maxX) / 2, dy: field.midY)).tap()
            pause(1.5)
            print("DUO_SPLIT DIMMED_TAP \(tag) | field \(formatRect(field)) list to \(listEdge), keyboard \(keyboardIsUp), list \(anyRowHittable(packingLabel))")
            XCTAssertFalse(keyboardIsUp, "\(tag): a tap beside the open list reached the message field")
            XCTAssertTrue(becomesHittable(composer, timeout: 3), "\(tag): the message field took the tap beside the open list")
            if !anyRowHittable(packingLabel) {
                guard becomesHittable(showSidebar, timeout: 5) else { return XCTFail("NOT TESTED: \(tag): Show Sidebar missing after the tap") }
                showSidebar.tap()
                let againDeadline = Date().addingTimeInterval(6)
                while Date() < againDeadline, !(anyRowHittable(packingLabel) && anyRowHittable(soilLabel)) { pause(0.2) }
                pause(0.6)
            }

            // Upright re-tap check: tapping the already-open "Packing list" row closes the list overlay and keeps the chat open.
            hittableRow(packingLabel).tap()
            let retapCloseDeadline = Date().addingTimeInterval(6)
            while Date() < retapCloseDeadline, anyRowHittable(packingLabel) || anyRowHittable(soilLabel) {
                pause(0.2)
            }
            pause(0.6)
            let retapLayout = readStripLayoutReadout(stage: "after-retap-\(tag)")
            let retapGeo = readGeometrySplitState()
            print("DUO_SPLIT RETAP \(tag) | columnList=\(retapLayout.columnListFrame.map(formatRect) ?? "none") columns=\(retapGeo.columns ?? "?") path=\(pathCount() ?? "?")")
            XCTAssertNil(retapLayout.columnListFrame, "\(tag): re-tapping the open chat row did not close the list overlay")
            XCTAssertEqual(retapGeo.columns, "detailOnly", "\(tag): expected detailOnly after re-tapping the open chat row")
            XCTAssertFalse(anyRowHittable(packingLabel), "\(tag): Packing list row stayed hittable after re-tap")
            XCTAssertFalse(anyRowHittable(soilLabel), "\(tag): Soil row stayed hittable after re-tap")
            XCTAssertTrue(packingPill.exists, "\(tag): Packing list chat did not remain open after re-tap")
            XCTAssertEqual(pathCount(), "count 1", "\(tag): re-tapping the open chat row must keep detail path at count 1")
            XCTAssertTrue(becomesHittable(composer, timeout: 8), "\(tag): composer.pill not hittable after re-tap overlay dismiss")

            // Reopen the overlay and tap a different row ("Soil for the raised beds"): switches chats and closes the overlay.
            XCTAssertTrue(becomesHittable(showSidebar, timeout: 5), "\(tag): Show Sidebar not hittable after re-tap dismiss")
            showSidebar.tap()
            let secondOverlayDeadline = Date().addingTimeInterval(6)
            while Date() < secondOverlayDeadline, !anyRowHittable(soilLabel) { pause(0.2) }
            XCTAssertTrue(anyRowHittable(soilLabel), "\(tag): Soil row not hittable after reopening overlay")
            hittableRow(soilLabel).tap()
            XCTAssertTrue(soilPill.waitForExistence(timeout: 15), "\(tag): tapping second row upright did not replace the open chat")
            let secondCloseDeadline = Date().addingTimeInterval(6)
            while Date() < secondCloseDeadline, anyRowHittable(soilLabel) { pause(0.2) }
            pause(0.6)
            let secondLayout = readStripLayoutReadout(stage: "after-second-select-\(tag)")
            XCTAssertNil(secondLayout.columnListFrame, "\(tag): selecting second row upright did not close the list overlay")
            XCTAssertEqual(pathCount(), "count 1", "\(tag): selecting second row upright must replace detail route (count 1)")
            XCTAssertFalse(stockChatBack.exists, "\(tag): stock BackButton appeared after second upright selection")
            XCTAssertFalse(byID("chat.back").exists, "\(tag): chat.back appeared after second upright selection")

        case .closed, .phone:
            XCTFail("NOT TESTED: unexpected pose \(pose.rawValue)")
        }
    }

    // MARK: - 2. Row-Top Clearance Check After Scrolling to Top

    func testRowTopClearsChromeAfterScrollingToTop() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: false)
        defer { app.terminate() }

        let packingLabel = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        guard app.chatListRows(packingLabel).firstMatch.waitForExistence(timeout: 30) else {
            print("DUO_SPLIT ROWTOP NOT TESTED \(look): demo chat row did not load")
            XCTFail("NOT TESTED: demo chat row did not load within 30 s")
            return
        }
        guard byID("debug.stripitems").waitForExistence(timeout: 5),
              byID("debug.striplayout").waitForExistence(timeout: 5) else {
            print("DUO_SPLIT ROWTOP NOT TESTED \(look): debug.stripitems / debug.striplayout missing")
            XCTFail("NOT TESTED: debug.stripitems / debug.striplayout missing")
            return
        }
        pause(1.0)

        let win = app.windows.firstMatch
        let winFrame = win.frame
        let stripCount = readUIKitStripItemCount()
        guard let pose = readChatPose(stripItems: stripCount), pose != .phone else {
            let poseDesc = readChatPose(stripItems: stripCount)?.rawValue ?? "unknown"
            print("DUO_SPLIT ROWTOP NOT TESTED \(poseDesc)-\(look): Duo poses only (\(Int(winFrame.width))x\(Int(winFrame.height)))")
            throw XCTSkip("NOT TESTED: Duo row-top check requires a Duo pose (got \(poseDesc), \(Int(winFrame.width))x\(Int(winFrame.height)))")
        }

        let poseTag = "\(pose.rawValue)-\(look)"
        let layout = readStripLayoutReadout(stage: "rowtop-\(poseTag)")
        guard layout.device == "duo" else {
            print("DUO_SPLIT ROWTOP NOT TESTED \(poseTag): device readout '\(layout.device ?? "missing")' is not duo")
            throw XCTSkip("NOT TESTED: \(poseTag) requires Duo device readout (got '\(layout.device ?? "missing")')")
        }

        let row = hittableRow(packingLabel)
        guard row.exists && row.isHittable else {
            print("DUO_SPLIT ROWTOP NOT TESTED \(poseTag): Packing list row not hittable")
            XCTFail("NOT TESTED: \(poseTag): Packing list row not hittable")
            return
        }
        row.tap()

        let pill = byID("chat.titlePill")
        let more = byID("chat.more")
        guard pill.waitForExistence(timeout: 20), more.waitForExistence(timeout: 10) else {
            print("DUO_SPLIT ROWTOP NOT TESTED \(poseTag): chat did not open (pill=\(pill.exists), more=\(more.exists))")
            XCTFail("NOT TESTED: \(poseTag): chat did not open after tapping Packing list")
            return
        }
        pause(1.5)

        app.assertRowTopClearsChrome(log: "DUO_SPLIT", pose: poseTag, beside: pose == .openSide)
    }

    // MARK: - A Chat Opened From Home, Folded and Opened Both Ways

    /// A chat opened from Home on the open Duo upright has the five tabs under it; folded closed (the runner presses on the cue
    /// line) it has none, and Back brings them. Opened from Home when closed it has none; opened upright it has the five again.
    func testHomesChatHasItsTabsOpenUprightAndNoneClosed() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true, tab: "dashboard", moves: true)
        defer { app.terminate() }
        guard byID("home.heading").waitForExistence(timeout: 30) else { return XCTFail("NOT TESTED: Home did not come up within 30 s") }
        let start = app.windows.firstMatch.frame
        guard start.width >= 600, start.width < 700, start.height > start.width else {
            return XCTFail("NOT TESTED: not the open Duo upright (\(Int(start.width))x\(Int(start.height)))")
        }
        let soil = NSPredicate(format: "label CONTAINS[c] 'Soil for the raised beds'")
        let pill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Soil for the raised beds'")).firstMatch
        func soilRow() -> XCUIElement? { app.buttons.matching(soil).allElementsBoundByIndex.first { $0.exists && $0.isHittable } }
        func openFromHome() -> Bool {
            for _ in 0..<8 where soilRow() == nil {
                let w = app.windows.firstMatch
                w.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.7))
                    .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.35)))
                pause(0.5)
            }
            guard let row = soilRow() else { return false }
            row.tap()
            guard pill.waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else { return false }
            pause(1.5)
            return true
        }

        // Opened upright, then folded.
        pause(1.5)
        guard openFromHome() else { return XCTFail("NOT TESTED: the chat didn't open from Home on the open Duo") }
        let openTabs = visibleTabButtons()
        let openGap = Double(app.tabBars.firstMatch.frame.minY - byID("chat.dock").frame.maxY)
        print("DUO_SPLIT HOME-UPRIGHT \(look) | tabs \(openTabs), reply bar \(openGap) pt above the tab bar")
        XCTAssertEqual(openTabs.count, 5, "home-upright-\(look): the five tabs can't all be tapped under the chat (\(openTabs))")
        XCTAssertEqual(openGap, 8, accuracy: 1.5, "home-upright-\(look): the reply bar's gap above the tab bar")
        let movesOpen = barMoves()
        cue("closed")
        guard windowBecomes({ $0.width < 500 && $0.height > $0.width }) else { return XCTFail("NOT TESTED: the Duo didn't close within 60 s") }
        pause(1.5)
        let foldedTabs = visibleTabButtons()
        print("DUO_SPLIT HOME-THEN-CLOSED \(look) | chat \(pill.exists), tabs \(foldedTabs), moves \(barMoves().filter { !movesOpen.contains($0) })")
        DuoTestHelpers.capturePicture(self, name: "duo-split-home-then-closed-\(look)", app: app)
        XCTAssertTrue(pill.exists, "home-then-closed-\(look): the chat is gone after closing the Duo")
        XCTAssertTrue(foldedTabs.isEmpty, "home-then-closed-\(look): the tabs stand beside the chat on the closed Duo (\(foldedTabs))")
        guard stockChatBack.waitForExistence(timeout: 5), stockChatBack.isHittable else { return XCTFail("NOT TESTED: no Back in the chat on the closed Duo") }
        stockChatBack.tap()
        pause(2)
        let controlTabs = visibleTabButtons()
        print("DUO_SPLIT HOME-BACK closed-\(look) | chat \(pill.exists), tabs \(controlTabs)")
        XCTAssertFalse(pill.exists, "home-back-\(look): Back didn't leave the chat")
        guard !controlTabs.isEmpty else { return XCTFail("home-back-\(look): no tabs on Home after Back on the closed Duo") }

        // Opened when closed, then opened upright.
        guard openFromHome() else { return XCTFail("NOT TESTED: the chat didn't open from Home on the closed Duo") }
        let closedTabs = visibleTabButtons()
        print("DUO_SPLIT HOME-FOLDED closed-\(look) | tabs before \(controlTabs), with the chat \(closedTabs)")
        DuoTestHelpers.capturePicture(self, name: "duo-split-home-closed-chat-\(look)", app: app)
        XCTAssertTrue(closedTabs.isEmpty, "home-closed-\(look): the tabs didn't go when the chat opened on the closed Duo (\(closedTabs))")

        let movesClosed = barMoves()
        cue("open")
        guard windowBecomes({ min($0.width, $0.height) >= 600 }) else { return XCTFail("NOT TESTED: the Duo didn't open within 60 s") }
        pause(1.5)
        let win = app.windows.firstMatch.frame
        guard win.width < 700, win.height > win.width else { return XCTFail("NOT TESTED: open, but not upright (\(Int(win.width))x\(Int(win.height)))") }
        let tabs = visibleTabButtons(), bar = app.tabBars.firstMatch.frame, dock = byID("chat.dock").frame
        print("DUO_SPLIT HOME-OPENED upright-\(look) | tabs \(tabs), tab bar \(bar), reply bar \(dock), moves \(barMoves().filter { !movesClosed.contains($0) })")
        DuoTestHelpers.capturePicture(self, name: "duo-split-home-opened-chat-\(look)", app: app)
        XCTAssertTrue(pill.exists, "home-opened-\(look): the chat is gone after opening the Duo")
        XCTAssertEqual(tabs.count, 5, "home-opened-\(look): the five tabs can't all be tapped under the chat (\(tabs))")
        XCTAssertEqual(Double(bar.minY - dock.maxY), 8, accuracy: 1.5, "home-opened-\(look): the reply bar's gap above the tab bar")
    }

    /// The open Duo upright with a chat open, then half open (the runner presses on the cue line): the tab bar stays, and
    /// neither the reply bar nor any button stands on the fold.
    func testHalfOpenUprightKeepsTheTabBarAndClearsTheFold() throws {
        launchDemo(look: "light", probes: true, moves: true)
        defer { app.terminate() }
        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        guard app.chatListRows(packing).firstMatch.waitForExistence(timeout: 30) else { return XCTFail("NOT TESTED: no chat list within 30 s") }
        pause(1.5)
        let start = app.windows.firstMatch.frame
        guard start.width >= 600, start.width < 700, start.height > start.width else {
            return XCTFail("NOT TESTED: not the open Duo upright (\(Int(start.width))x\(Int(start.height)))")
        }
        hittableRow(packing).tap()
        guard byID("chat.titlePill").waitForExistence(timeout: 15), byID("chat.dock").waitForExistence(timeout: 10) else {
            return XCTFail("NOT TESTED: the chat didn't open")
        }
        pause(1.5)
        let movesFlat = barMoves()
        cue("half")
        let end = Date().addingTimeInterval(60)
        var folds: [CGRect] = []
        while Date() < end, folds.isEmpty {
            pause(0.5)
            folds = FoldPoseUITests.activeFolds(in: elementText("geometry.regions") ?? "")
        }
        guard let fold = folds.first else { return XCTFail("NOT TESTED: the app read no fold within 60 s") }
        pause(1.5)
        let win = app.windows.firstMatch.frame, bar = app.tabBars.firstMatch.frame, dock = byID("chat.dock").frame, tabs = visibleTabButtons()
        print("DUO_SPLIT HALF upright | window \(win), fold \(fold), tabs \(tabs), tab bar \(bar), reply bar \(dock), moves \(barMoves().filter { !movesFlat.contains($0) })")
        DuoTestHelpers.capturePicture(self, name: "duo-split-half-upright", app: app)
        guard win.height > win.width, fold.width > fold.height else { return XCTFail("NOT TESTED: the fold doesn't lie across an upright window") }
        XCTAssertEqual(tabs.count, 5, "half-upright: the five tabs can't all be tapped under the chat (\(tabs))")
        XCTAssertFalse(dock.intersects(fold), "half-upright: the reply bar \(dock) stands on the fold \(fold)")
        XCTAssertLessThanOrEqual(dock.maxY, bar.minY, "half-upright: the reply bar stands on the tab bar")
        for id in ["chat.titlePill", "chat.more", "composer.attach", "composer.pill", "composer.text", "composer.modelChip", "mic", "composer.voiceMode"] {
            let e = byID(id)
            guard e.exists, !e.frame.isEmpty else { continue }
            XCTAssertFalse(e.frame.intersects(fold), "half-upright: \(id) \(e.frame) stands on the fold \(fold)")
        }
        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(show.exists && !show.frame.intersects(fold), "half-upright: Show Sidebar is missing or stands on the fold")
    }

    private func windowBecomes(_ fits: (CGRect) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            if fits(app.windows.firstMatch.frame) { return true }
            pause(0.25)
        }
        return false
    }
}
