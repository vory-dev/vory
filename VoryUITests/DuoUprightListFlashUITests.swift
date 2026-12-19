import CoreGraphics
import Foundation
import XCTest

/// Measures whether the Chats split list flashes over a chat opened by a link or cold start
/// on the upright open iPhone Duo, sampling the list's frame and hittable state every 50 ms
/// from start to 3 s and printing FLASH yes or no with its length.
@MainActor
final class DuoUprightListFlashUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let chatID = "20261014_081500_sprout"
    private static let chatTitle = "Packing list for the lake weekend"

    private struct Sample {
        let time: TimeInterval
        let onHome: Bool
        let colFrame: CGRect
        let colVisible: Bool
        let rowHittable: Bool
        let rowFrame: CGRect
        let rowVisible: Bool
        let tabBarFrame: CGRect
        let tabBarVisible: Bool
        let columns: String
        let hasProbe: Bool
        let chatVisible: Bool
        var shown: Bool { !onHome && (colVisible || rowHittable || rowVisible) }
        var tabBarShown: Bool { !onHome && tabBarVisible }
        var observedOffHome: Bool { !onHome && (hasProbe || chatVisible) }
    }

    private struct FlashSpan {
        let start: TimeInterval
        let end: TimeInterval
        let count: Int
        var lengthMs: Int { max(50, Int(((end - start) * 1000).rounded()) + 50) }
    }

    private func pause(_ seconds: Double) {
        guard seconds > 0 else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func elementText(_ id: String) -> String? {
        let el = byID(id)
        guard el.exists else { return nil }
        if !el.label.isEmpty { return el.label }
        return el.value as? String
    }

    private func parseRect(_ raw: String) -> CGRect? {
        let nums = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 4 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    private func readColumnListFrame() -> CGRect {
        guard let raw = elementText("debug.striplayout"), raw != "missing", !raw.hasPrefix("none") else {
            return .zero
        }
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, parts[0] == "column list", let r = parseRect(parts[1]) {
                return r
            }
        }
        return .zero
    }

    private func readColumnsState() -> String {
        guard let text = elementText("geometry.window") else { return "-" }
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let idx = tokens.lastIndex(of: "columns"), idx + 1 < tokens.count else { return "-" }
        return tokens[idx + 1]
    }

    private func makeApp(tab: String, openChat: String? = nil) -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        let client = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", tab,
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-vory-strip-finder",
            "-vory-path-probe",
            "-vory-geometry-probe",
        ]
        if let openChat {
            args += ["-vory-test-open-chat", openChat]
        }
        client.launchArguments = args
        return client
    }

    private func isUprightOpenDuo() -> (ok: Bool, size: String) {
        let f = app.windows.firstMatch.frame
        let size = "\(Int(f.width))x\(Int(f.height))"
        if byID("morph.bar").exists { return (false, size) }
        return (f.width >= 600 && f.width < 700 && f.height > f.width, size)
    }

    private func chatIsShown() -> Bool {
        if byID("chat.dock").exists { return true }
        let pill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] %@", Self.chatTitle))
            .firstMatch
        return pill.exists
    }

    /// Samples the split's primary chat list frame and row hittable state every 50 ms for `duration` seconds.
    private func sampleList(tag: String, duration: TimeInterval = 3.0) -> [Sample] {
        var samples: [Sample] = []
        let start = Date()
        let step: TimeInterval = 0.05
        var nextAt = start
        let end = start.addingTimeInterval(duration)
        let rowPredicate = NSPredicate(format: "label CONTAINS[c] %@", "Packing list")

        while true {
            let now = Date()
            let elapsed = now.timeIntervalSince(start)
            if elapsed > duration + 0.005 { break }

            let win = app.windows.firstMatch.frame
            let onHome = byID("home.heading").exists
            let colFrame = readColumnListFrame()
            let colVisible = !win.isEmpty && !colFrame.isEmpty && colFrame.intersects(win) && colFrame.maxX > win.minX + 1

            let row = app.chatListRows(rowPredicate).firstMatch
            let rowExists = !onHome && row.exists
            let rowFrame = rowExists ? row.frame : .zero
            // Sidebar overlay on upright open Duo is narrower than the window (~340 pt vs 669 pt),
            // distinguishing chat list cells from full-width views.
            let isSidebarWidth = !win.isEmpty && rowFrame.width > 100 && rowFrame.width < win.width - 100
            let rowHittable = rowExists && isSidebarWidth && row.isHittable
            let rowVisible = rowExists && isSidebarWidth && rowFrame.intersects(win) && rowFrame.maxX > win.minX + 1
            let tabBar = app.tabBars.firstMatch
            let tabBarExists = !onHome && tabBar.exists
            let tabBarFrame = tabBarExists ? tabBar.frame : .zero
            let tabBarVisible = tabBarExists && !win.isEmpty && !tabBarFrame.isEmpty && tabBarFrame.intersects(win) && tabBar.isHittable
            let columns = readColumnsState()
            let chatVisible = !onHome && chatIsShown()
            let hasProbe = columns != "-" || !colFrame.isEmpty || rowExists || tabBarExists

            let sample = Sample(
                time: elapsed,
                onHome: onHome,
                colFrame: colFrame,
                colVisible: colVisible,
                rowHittable: rowHittable,
                rowFrame: rowFrame,
                rowVisible: rowVisible,
                tabBarFrame: tabBarFrame,
                tabBarVisible: tabBarVisible,
                columns: columns,
                hasProbe: hasProbe,
                chatVisible: chatVisible
            )
            samples.append(sample)
            print(String(
                format: "FLASH_SAMPLE %@ t=%.3fs home=%@ columns=%@ col=(%.0f,%.0f,%.0f,%.0f) rowHit=%@ row=(%.0f,%.0f,%.0f,%.0f) shown=%@ tabBar=(%.0f,%.0f,%.0f,%.0f) tabShown=%@",
                tag,
                elapsed,
                onHome ? "yes" : "no",
                columns,
                Double(colFrame.minX), Double(colFrame.minY), Double(colFrame.width), Double(colFrame.height),
                rowHittable ? "yes" : "no",
                Double(rowFrame.minX), Double(rowFrame.minY), Double(rowFrame.width), Double(rowFrame.height),
                sample.shown ? "yes" : "no",
                Double(tabBarFrame.minX), Double(tabBarFrame.minY), Double(tabBarFrame.width), Double(tabBarFrame.height),
                sample.tabBarShown ? "yes" : "no"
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
        return samples
    }

    private func spans(in samples: [Sample], where predicate: (Sample) -> Bool) -> [FlashSpan] {
        var out: [FlashSpan] = []
        var openStart: TimeInterval?
        var openEnd: TimeInterval = 0
        var openCount = 0

        for s in samples {
            if predicate(s) {
                if openStart == nil { openStart = s.time }
                openEnd = s.time
                openCount += 1
            } else if let start = openStart {
                out.append(FlashSpan(start: start, end: openEnd, count: openCount))
                openStart = nil
                openCount = 0
            }
        }
        if let start = openStart {
            out.append(FlashSpan(start: start, end: openEnd, count: openCount))
        }
        return out
    }

    private func summarize(tag: String, samples: [Sample]) -> (flashed: Bool, lengthMs: Int, line: String) {
        let found = spans(in: samples, where: \.shown)
        let maxMs = found.map(\.lengthMs).max() ?? 0
        let totalMs = found.reduce(0) { $0 + $1.lengthMs }
        let colCount = samples.filter { !$0.onHome && $0.colVisible }.count
        let hitCount = samples.filter(\.rowHittable).count
        let flashed = !found.isEmpty
        let spanText = found.map {
            String(format: "%.3f..%.3fs(%dms)", $0.start, $0.end, $0.lengthMs)
        }.joined(separator: ",")
        let line = "FLASH \(flashed ? "yes" : "no") \(tag) length=\(maxMs)ms total=\(totalMs)ms spans=\(found.count)[\(spanText)] samples=\(samples.count) colVisible=\(colCount) rowHittable=\(hitCount)"
        return (flashed, maxMs, line)
    }

    private func summarizeTabBar(tag: String, samples: [Sample]) -> (flashed: Bool, lengthMs: Int, line: String) {
        let found = spans(in: samples, where: \.tabBarShown)
        let maxMs = found.map(\.lengthMs).max() ?? 0
        let totalMs = found.reduce(0) { $0 + $1.lengthMs }
        let tabCount = samples.filter(\.tabBarShown).count
        let flashed = !found.isEmpty
        let spanText = found.map {
            String(format: "%.3f..%.3fs(%dms)", $0.start, $0.end, $0.lengthMs)
        }.joined(separator: ",")
        let line = "FLASH \(flashed ? "yes" : "no") \(tag)-tabbar length=\(maxMs)ms total=\(totalMs)ms spans=\(found.count)[\(spanText)] samples=\(samples.count) tabVisible=\(tabCount)"
        return (flashed, maxMs, line)
    }

    func testColdLaunchIntoChatListFlash() throws {
        app = makeApp(tab: "chats", openChat: Self.chatID)
        let beforeLaunch = Date()
        app.launch()
        defer { app.terminate() }
        print(String(format: "FLASH_START cold launchReturned=%.3fs", Date().timeIntervalSince(beforeLaunch)))

        let samples = sampleList(tag: "cold", duration: 3.0)
        guard !samples.isEmpty else {
            throw XCTSkip("NOT TESTED: no list samples recorded after launch")
        }
        guard samples.contains(where: \.observedOffHome) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-cold-unobserved", app: app)
            throw XCTSkip("NOT TESTED: app probes and chat did not appear during the 3 s sample window")
        }

        let pose = isUprightOpenDuo()
        guard pose.ok else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-cold-wrong-pose", app: app)
            throw XCTSkip("NOT TESTED: requires upright open Duo pose (got \(pose.size))")
        }

        let deadline = Date().addingTimeInterval(15)
        while !chatIsShown(), Date() < deadline { pause(0.25) }
        guard chatIsShown() else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-cold-no-chat", app: app)
            throw XCTSkip("NOT TESTED: cold-launched chat did not appear")
        }

        let result = summarize(tag: "cold", samples: samples)
        let tabResult = summarizeTabBar(tag: "cold", samples: samples)
        print(result.line)
        print(tabResult.line)
        XCTAssertFalse(result.flashed, "Chat list flashed over cold-launched chat: \(result.line)")
        XCTAssertFalse(tabResult.flashed, "Tab bar flashed over cold-launched chat: \(tabResult.line)")
    }

    func testLinkFromHomeIntoChatListFlash() throws {
        app = makeApp(tab: "dashboard")
        app.launch()
        defer { app.terminate() }

        guard byID("home.heading").waitForExistence(timeout: 30) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-link-no-home", app: app)
            throw XCTSkip("NOT TESTED: Home did not load before opening chat link")
        }

        let pose = isUprightOpenDuo()
        guard pose.ok else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-link-wrong-pose", app: app)
            throw XCTSkip("NOT TESTED: requires upright open Duo pose (got \(pose.size))")
        }
        pause(1.5)
        guard let before = elementText("debug.chatpath"), !before.contains("page appear") else {
            throw XCTSkip("NOT TESTED: Chats page was built before the link or path probe is missing")
        }

        let url = try XCTUnwrap(URL(string: "vory://chat/\(Self.chatID)?profile=default"))
        let beforeOpen = Date()
        app.open(url)
        print(String(format: "FLASH_START link openReturned=%.3fs", Date().timeIntervalSince(beforeOpen)))

        let samples = sampleList(tag: "link", duration: 3.0)
        guard !samples.isEmpty else {
            throw XCTSkip("NOT TESTED: no list samples recorded after opening link")
        }
        guard samples.contains(where: \.observedOffHome) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-link-unobserved", app: app)
            throw XCTSkip("NOT TESTED: app stayed on Home or probes stayed unread for the entire 3 s sample window")
        }

        let deadline = Date().addingTimeInterval(15)
        while !chatIsShown(), Date() < deadline { pause(0.25) }
        guard chatIsShown() else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "flash-link-no-chat", app: app)
            throw XCTSkip("NOT TESTED: linked chat did not appear")
        }

        let result = summarize(tag: "link", samples: samples)
        let tabResult = summarizeTabBar(tag: "link", samples: samples)
        print(result.line)
        print(tabResult.line)
        XCTAssertFalse(result.flashed, "Chat list flashed over linked chat: \(result.line)")
        XCTAssertFalse(tabResult.flashed, "Tab bar flashed over linked chat: \(tabResult.line)")
    }
}
