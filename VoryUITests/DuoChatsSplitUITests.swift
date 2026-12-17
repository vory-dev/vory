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

    private func launchDemo(look: String, probes: Bool, tab: String = "chats") {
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

    private func hittableTabTitles() -> [String] {
        ["Bots", "Chats", "Tasks", "Home", "More", "Settings"].filter { title in
            let tab = app.tabBars.buttons[title].firstMatch
            return tab.exists && tab.isHittable
        }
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
        guard let before = elementText("debug.chatpath"), !before.contains("page appear") else {
            XCTFail("NOT TESTED: the Chats page was made before the link, or its notes are missing")
            return
        }
        let packing = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        app.open(URL(string: "vory://chat/20261014_081500_sprout?profile=default")!)
        guard byID("chat.dock").waitForExistence(timeout: 30) else {
            XCTFail("upright-\(look): the link opened no chat")
            return
        }
        // The split view's late answer came within half a second in every start read. Looked at twice after that.
        for wait in [2.0, 2.0] {
            pause(wait)
            let geo = readGeometrySplitState()
            let tabs = hittableTabTitles()
            print("DUO_SPLIT LINK upright-\(look) | split=\(geo.split ?? "?") overlay=\(geo.overlay ?? "?") columns=\(geo.columns ?? "?") list=\(anyRowHittable(packing)) tabs=\(tabs)")
            XCTAssertEqual(geo.split, "yes", "upright-\(look): expected the split")
            XCTAssertEqual(geo.columns, "detailOnly", "upright-\(look): the list must stay away from a chat a link opened")
            XCTAssertFalse(anyRowHittable(packing), "upright-\(look): the list stands over the chat")
            XCTAssertTrue(tabs.isEmpty, "upright-\(look): the tab bar must stay away over a chat a link opened (saw \(tabs))")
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

    // MARK: - 3b. A Link From an Open Home Chat Into Upright Chats

    /// Open Duo upright with a chat already open on Home (hiding the tab bar via `DuoTabBarHider`),
    /// then a link opens a chat in Chats' detail column (where `DuoTabBarHider` is off): the tabs must
    /// stay away at once and still be away 3 s later, printing readings every 50 ms.
    func testUprightLinkFromOpenHomeChatKeepsTabsAway() throws {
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
        let beforeTabs = hittableTabTitles()
        guard beforeTabs.isEmpty else {
            XCTFail("NOT TESTED: tab bar was not hidden over Home's open chat before link (saw \(beforeTabs))")
            return
        }

        // Open a different chat in Chats via deep link and sample every 50 ms for 3 s.
        let packingPredicate = NSPredicate(format: "label CONTAINS[c] 'Packing list'")
        let packingPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        app.open(URL(string: "vory://chat/20261014_081500_sprout?profile=default")!)

        struct Tick {
            let t: TimeInterval
            let packingShown: Bool
            let columns: String
            let tabBarFrame: CGRect
            let tabShown: Bool
            let tabs: [String]
        }
        var ticks: [Tick] = []
        let start = Date()
        let duration: TimeInterval = 3.0
        let step: TimeInterval = 0.05
        var nextAt = start
        let end = start.addingTimeInterval(duration)

        while true {
            let now = Date()
            let elapsed = now.timeIntervalSince(start)
            if elapsed > duration + 0.005 { break }

            let liveWin = app.windows.firstMatch.frame
            let tabBar = app.tabBars.firstMatch
            let tabBarExists = tabBar.exists
            let tabBarFrame = tabBarExists ? tabBar.frame : .zero
            let tabBarVisible = tabBarExists && !liveWin.isEmpty && !tabBarFrame.isEmpty && tabBarFrame.intersects(liveWin) && tabBar.isHittable
            let tabs = hittableTabTitles()
            let tabShown = tabBarVisible || !tabs.isEmpty
            let geo = readGeometrySplitState()
            let packingShown = packingPill.exists
            let tick = Tick(
                t: elapsed,
                packingShown: packingShown,
                columns: geo.columns ?? "-",
                tabBarFrame: tabBarFrame,
                tabShown: tabShown,
                tabs: tabs
            )
            ticks.append(tick)
            print(String(
                format: "DUO_SPLIT HOME_LINK_SAMPLE upright-%@ t=%.3fs packing=%@ columns=%@ tabBar=(%.0f,%.0f,%.0f,%.0f) tabShown=%@ tabs=%@",
                look,
                elapsed,
                packingShown ? "yes" : "no",
                tick.columns,
                Double(tabBarFrame.minX), Double(tabBarFrame.minY), Double(tabBarFrame.width), Double(tabBarFrame.height),
                tabShown ? "yes" : "no",
                tabs.joined(separator: ",")
            ))

            nextAt = nextAt.addingTimeInterval(step)
            let after = Date()
            if after >= end { break }
            if nextAt > after {
                pause(min(nextAt.timeIntervalSince(after), end.timeIntervalSince(after)))
            } else {
                nextAt = after
            }
        }

        DuoTestHelpers.capturePicture(self, name: "duo-split-home-link-after-\(look)", app: app)
        guard let first = ticks.first, let last = ticks.last else {
            XCTFail("NOT TESTED: no 50 ms readings collected")
            return
        }
        guard packingPill.exists || byID("chat.dock").exists else {
            XCTFail("NOT TESTED: link did not open Packing list in Chats within 3 s")
            return
        }
        let shownTicks = ticks.filter(\.tabShown)
        let geo = readGeometrySplitState()
        print("DUO_SPLIT HOME_LINK_SUMMARY upright-\(look) samples=\(ticks.count) tabShownCount=\(shownTicks.count) firstShown=\(first.tabShown) lastShown=\(last.tabShown) columns=\(geo.columns ?? "?") path=\(pathCount() ?? "?")")

        XCTAssertFalse(first.tabShown, "upright-\(look): tabs appeared at once after link from Home's open chat (tabs=\(first.tabs) frame=\(first.tabBarFrame))")
        XCTAssertFalse(last.tabShown, "upright-\(look): tabs were visible 3 s after link from Home's open chat (tabs=\(last.tabs) frame=\(last.tabBarFrame))")
        XCTAssertEqual(shownTicks.count, 0, "upright-\(look): tabs appeared on \(shownTicks.count) of \(ticks.count) 50 ms readings")
        XCTAssertEqual(geo.columns, "detailOnly", "upright-\(look): list must stay away over linked chat")
        XCTAssertFalse(anyRowHittable(packingPredicate), "upright-\(look): list row stands over linked chat")
    }

    // MARK: - 4. Turn From Side to Upright With a Chat Open

    /// Open Duo on its side with a chat open, turned upright: the chat stays at count 1, the list stays away,
    /// and the tab bar stays hidden over the open upright chat.
    func testTurnFromSideToUprightHidesTabBarOverOpenChat() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        let savedOrientation = XCUIDevice.shared.orientation
        launchDemo(look: look, probes: true)
        defer {
            XCUIDevice.shared.orientation = savedOrientation
            app.terminate()
        }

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

        XCUIDevice.shared.orientation = .portrait
        let turnDeadline = Date().addingTimeInterval(10)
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
        let tabs = hittableTabTitles()
        print("DUO_SPLIT TURN upright-\(look) | columns=\(geo.columns ?? "?") path=\(pathCount() ?? "?") list=\(anyRowHittable(packing)) tabs=\(tabs)")
        XCTAssertEqual(pathCount(), "count 1", "turn-upright-\(look): chat must stay at count 1 after turning from side")
        XCTAssertTrue(packingPill.exists, "turn-upright-\(look): open chat pill disappeared after turning from side")
        XCTAssertEqual(geo.columns, "detailOnly", "turn-upright-\(look): list must stay away after turning from side")
        XCTAssertFalse(anyRowHittable(packing), "turn-upright-\(look): list row stands over the open chat after turn")
        XCTAssertTrue(tabs.isEmpty, "turn-upright-\(look): tab bar must stay away over open chat after turning from side (saw \(tabs))")

        let show = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(becomesHittable(show, timeout: 6), "turn-upright-\(look): Show Sidebar must be reachable after turn")
    }

    // MARK: - 5. Fold and Reopen With a Chat Open

    /// Open Duo with a chat open, folded to closed and reopened (driven by the runner on READY lines):
    /// the chat stays open throughout and the tab bar stays hidden when closed and when upright.
    func testFoldAndReopenKeepsChatAndHidesTabBar() throws {
        let look = ProcessInfo.processInfo.environment["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        launchDemo(look: look, probes: true)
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
            XCTAssertTrue(hittableTabTitles().isEmpty, "fold-open-\(look): tab bar must hide over upright open chat before fold")
        }
        DuoTestHelpers.capturePicture(self, name: "duo-split-fold-before-\(look)", app: app)

        print("DUO_SPLIT FOLD-READY-\(look)")
        fflush(nil)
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
        let closedTabs = hittableTabTitles()
        print("DUO_SPLIT FOLD closed-\(look) | path=\(pathCount() ?? "?") back=\(stockChatBack.exists) tabs=\(closedTabs)")
        XCTAssertEqual(pathCount(), "count 1", "fold-closed-\(look): chat must stay at count 1 after folding")
        XCTAssertTrue(packingPill.exists, "fold-closed-\(look): chat pill missing after folding")
        XCTAssertTrue(stockChatBack.waitForExistence(timeout: 5), "fold-closed-\(look): closed Duo must show stock BackButton")
        XCTAssertFalse(byID("chat.back").exists, "fold-closed-\(look): custom chat.back must not appear")
        XCTAssertTrue(closedTabs.isEmpty, "fold-closed-\(look): tab bar must stay hidden over chat when closed (saw \(closedTabs))")
        XCTAssertNil(app.sideStrip(), "fold-closed-\(look): side strip tabs must stay hidden over open chat when closed")

        print("DUO_SPLIT REOPEN-READY-\(look)")
        fflush(nil)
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
        let reopenGeo = readGeometrySplitState()
        let reopenTabs = hittableTabTitles()
        print("DUO_SPLIT REOPEN \(Int(reopenWin.width))x\(Int(reopenWin.height))-\(look) | columns=\(reopenGeo.columns ?? "?") path=\(pathCount() ?? "?") list=\(anyRowHittable(packing)) tabs=\(reopenTabs)")
        XCTAssertEqual(pathCount(), "count 1", "fold-reopen-\(look): chat must stay at count 1 after reopening")
        XCTAssertTrue(packingPill.exists, "fold-reopen-\(look): chat pill missing after reopening")
        XCTAssertFalse(stockChatBack.exists, "fold-reopen-\(look): stock BackButton must not appear in open split detail")
        XCTAssertFalse(byID("chat.back").exists, "fold-reopen-\(look): custom chat.back must not appear after reopening")
        if reopenWin.width >= 600, reopenWin.width < 700, reopenWin.height > reopenWin.width {
            XCTAssertEqual(reopenGeo.columns, "detailOnly", "fold-reopen-upright-\(look): list must stay away over reopened upright chat")
            XCTAssertFalse(anyRowHittable(packing), "fold-reopen-upright-\(look): list row stands over reopened upright chat")
            XCTAssertTrue(reopenTabs.isEmpty, "fold-reopen-upright-\(look): tab bar must stay away over reopened upright chat (saw \(reopenTabs))")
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
            XCTAssertTrue(hittableTabTitles().isEmpty, "\(tag): tab bar must hide over an open upright chat with list closed")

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
            XCTAssertFalse(composer.isHittable, "\(tag): composer.pill must not be hittable underneath the dimmed list overlay")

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
}
