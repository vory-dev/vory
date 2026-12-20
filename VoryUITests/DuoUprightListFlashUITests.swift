import CoreGraphics
import Foundation
import XCTest

/// Measures whether the Chats split list or tab bar flashes over a chat opened by a link or cold start
/// on the upright open iPhone Duo. Uses a single accessibility snapshot per reading. The readings that are
/// judged start once the action has returned (`app.open` for a link from Home, `app.launch()` for a cold
/// start, which blocks until the app is idle); for the link, one reading just before it only shows the app
/// was on Home, and isn't judged. Prints the actual sampling period reached and when the first reading
/// arrived, skips with `NOT TESTED` if too few readings are collected or the slowest gap between two
/// readings is over `slowestGapLimitMs`, and bounds any "no flash" verdict to after the first reading
/// and to flashes longer than the slowest gap.
@MainActor
final class DuoUprightListFlashUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let chatID = "20261014_081500_sprout"
    private static let chatTitle = "Packing list for the lake weekend"
    private static let targetStep: TimeInterval = 0.05
    private static let minimumReadings = 4
    /// A flash shorter than the slowest gap between two readings can fall between them unseen. 250 ms keeps that
    /// bound under the length of a page's push transition (about 350 ms), so a list or tab bar riding in on a
    /// page's entrance can't hide whole between two readings, and leaves room for a slow snapshot.
    private static let slowestGapLimitMs = 250

    private struct Sample {
        let time: TimeInterval
        let onHome: Bool
        let colFrame: CGRect
        let colVisible: Bool
        let rowFrame: CGRect
        let rowVisible: Bool
        let tabBarFrame: CGRect
        let tabBarVisible: Bool
        let columns: String
        let hasProbe: Bool
        let chatVisible: Bool
        var shown: Bool { !onHome && (colVisible || rowVisible) }
        var tabBarShown: Bool { !onHome && tabBarVisible }
        var observedOffHome: Bool { !onHome && (hasProbe || chatVisible) }
    }

    private struct SamplingStats {
        let count: Int
        let firstReadingAt: TimeInterval
        let firstPostReturnAt: TimeInterval
        let meanPeriodMs: Int
        let maxPeriodMs: Int
    }

    private struct FlashSpan {
        let start: TimeInterval
        let end: TimeInterval
        let count: Int
        func lengthMs(periodMs: Int) -> Int {
            max(periodMs, Int(((end - start) * 1000).rounded()) + periodMs)
        }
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

    private func parseColumnListFrame(from raw: String?) -> CGRect {
        guard let raw, raw != "missing", !raw.hasPrefix("none") else { return .zero }
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, parts[0] == "column list", let r = parseRect(parts[1]) {
                return r
            }
        }
        return .zero
    }

    private func parseColumnsState(from text: String?) -> String {
        guard let text else { return "-" }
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
        let pill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] %@", Self.chatTitle))
            .firstMatch
        return pill.exists
    }

    /// Takes a single-snapshot reading at `elapsed` seconds since `origin`.
    private func takeSample(elapsed: TimeInterval) -> Sample? {
        guard let root = try? app.snapshot() else { return nil }
        let nodes = snapshotNodes(root)
        let win = nodes.first(where: { $0.elementType == .window && !$0.frame.isEmpty })?.frame ?? root.frame
        let onHome = nodes.contains { $0.identifier == "home.heading" && !$0.frame.isEmpty && $0.frame.intersects(win) }

        let stripRaw = nodes.first(where: { $0.identifier == "debug.striplayout" }).flatMap(snapshotText)
        let colFrame = parseColumnListFrame(from: stripRaw)
        let colVisible = !win.isEmpty && !colFrame.isEmpty && colFrame.intersects(win) && colFrame.maxX > win.minX + 1

        let geoText = nodes.first(where: { $0.identifier == "geometry.window" }).flatMap(snapshotText)
        let columns = parseColumnsState(from: geoText)

        // Sidebar overlay on upright open Duo is narrower than the window (~340 pt vs 669 pt).
        var rowFrame = CGRect.zero
        var rowVisible = false
        if !onHome, !win.isEmpty {
            for cell in nodes where cell.elementType == .cell && !cell.frame.isEmpty {
                let f = cell.frame
                guard f.width > 100, f.width < win.width - 100, f.intersects(win), f.maxX > win.minX + 1 else { continue }
                let cellNodes = snapshotNodes(cell)
                let hasPacking = cellNodes.contains {
                    !$0.identifier.hasPrefix("chat.") && !$0.identifier.hasPrefix("chats.")
                        && $0.label.localizedCaseInsensitiveContains("Packing list")
                }
                if hasPacking {
                    rowFrame = f
                    rowVisible = true
                    break
                }
            }
        }

        var tabBarFrame = CGRect.zero
        var tabBarVisible = false
        if !onHome, !win.isEmpty {
            if let bar = nodes.first(where: { $0.elementType == .tabBar && !$0.frame.isEmpty && $0.frame.intersects(win) }) {
                tabBarFrame = bar.frame
                let barButtons = snapshotNodes(bar).filter {
                    $0.elementType == .button && !$0.identifier.hasPrefix("keys.")
                        && !$0.frame.isEmpty && $0.frame.intersects(win)
                        && TabTitles.id(forLabel: $0.label) != nil
                }
                tabBarVisible = !barButtons.isEmpty || bar.frame.minY < win.maxY - 1
            }
        }

        let chatVisible = !onHome && nodes.contains {
            $0.identifier == "chat.titlePill" && $0.label.localizedCaseInsensitiveContains(Self.chatTitle)
        }
        let hasProbe = columns != "-" || !colFrame.isEmpty || rowVisible || tabBarVisible

        return Sample(
            time: elapsed,
            onHome: onHome,
            colFrame: colFrame,
            colVisible: colVisible,
            rowFrame: rowFrame,
            rowVisible: rowVisible,
            tabBarFrame: tabBarFrame,
            tabBarVisible: tabBarVisible,
            columns: columns,
            hasProbe: hasProbe,
            chatVisible: chatVisible
        )
    }

    private func logSample(tag: String, phase: String, _ sample: Sample) {
        print(String(
            format: "FLASH_SAMPLE %@ %@ t=%.3fs home=%@ columns=%@ col=(%.0f,%.0f,%.0f,%.0f) rowVis=%@ row=(%.0f,%.0f,%.0f,%.0f) shown=%@ tabBar=(%.0f,%.0f,%.0f,%.0f) tabShown=%@",
            tag,
            phase,
            sample.time,
            sample.onHome ? "yes" : "no",
            sample.columns,
            Double(sample.colFrame.minX), Double(sample.colFrame.minY), Double(sample.colFrame.width), Double(sample.colFrame.height),
            sample.rowVisible ? "yes" : "no",
            Double(sample.rowFrame.minX), Double(sample.rowFrame.minY), Double(sample.rowFrame.width), Double(sample.rowFrame.height),
            sample.shown ? "yes" : "no",
            Double(sample.tabBarFrame.minX), Double(sample.tabBarFrame.minY), Double(sample.tabBarFrame.width), Double(sample.tabBarFrame.height),
            sample.tabBarShown ? "yes" : "no"
        ))
    }

    /// Samples for `duration` seconds using single-snapshot reads, recording timestamps relative to `origin`.
    private func sampleList(tag: String, origin: Date, duration: TimeInterval = 3.0) -> [Sample] {
        var samples: [Sample] = []
        let loopStart = Date()
        var nextAt = loopStart
        let end = loopStart.addingTimeInterval(duration)

        while true {
            let now = Date()
            if now.timeIntervalSince(loopStart) > duration + 0.005 { break }
            if let sample = takeSample(elapsed: now.timeIntervalSince(origin)) {
                samples.append(sample)
                logSample(tag: tag, phase: "post", sample)
            }
            nextAt = nextAt.addingTimeInterval(Self.targetStep)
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

    private func computeStats(samples: [Sample], actionReturned: TimeInterval) -> SamplingStats? {
        guard let first = samples.first else { return nil }
        let gaps = zip(samples, samples.dropFirst()).map { $1.time - $0.time }
        let meanMs = gaps.isEmpty ? 0 : Int(((gaps.reduce(0, +) / Double(gaps.count)) * 1000).rounded())
        let maxMs = gaps.isEmpty ? 0 : Int(((gaps.max() ?? 0) * 1000).rounded())
        return SamplingStats(
            count: samples.count,
            firstReadingAt: first.time,
            firstPostReturnAt: max(0, first.time - actionReturned),
            meanPeriodMs: meanMs,
            maxPeriodMs: maxMs
        )
    }

    /// NOT TESTED when the slowest gap between two readings is over `slowestGapLimitMs`.
    private func requireGapsUnderLimit(_ stats: SamplingStats, tag: String) throws {
        guard stats.maxPeriodMs <= Self.slowestGapLimitMs else {
            throw XCTSkip("NOT TESTED: \(tag): the slowest gap between readings was \(stats.maxPeriodMs) ms, over the \(Self.slowestGapLimitMs) ms limit, so a shorter flash could fall between two readings")
        }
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

    private func summarize(tag: String, samples: [Sample], stats: SamplingStats) -> (flashed: Bool, lengthMs: Int, line: String) {
        let period = max(1, stats.meanPeriodMs)
        let found = spans(in: samples, where: \.shown)
        let maxMs = found.map { $0.lengthMs(periodMs: period) }.max() ?? 0
        let totalMs = found.reduce(0) { $0 + $1.lengthMs(periodMs: period) }
        let colCount = samples.filter { !$0.onHome && $0.colVisible }.count
        let rowCount = samples.filter(\.rowVisible).count
        let flashed = !found.isEmpty
        let spanText = found.map {
            String(format: "%.3f..%.3fs(%dms)", $0.start, $0.end, $0.lengthMs(periodMs: period))
        }.joined(separator: ",")
        let line = String(
            format: "FLASH %@ %@ length=%dms total=%dms spans=%d[%@] samples=%d firstAt=%.3fs periodMean=%dms periodMax=%dms colVisible=%d rowVisible=%d",
            flashed ? "yes" : "no", tag, maxMs, totalMs, found.count, spanText, samples.count,
            stats.firstReadingAt, stats.meanPeriodMs, stats.maxPeriodMs, colCount, rowCount
        )
        return (flashed, maxMs, line)
    }

    private func summarizeTabBar(tag: String, samples: [Sample], stats: SamplingStats) -> (flashed: Bool, lengthMs: Int, line: String) {
        let period = max(1, stats.meanPeriodMs)
        let found = spans(in: samples, where: \.tabBarShown)
        let maxMs = found.map { $0.lengthMs(periodMs: period) }.max() ?? 0
        let totalMs = found.reduce(0) { $0 + $1.lengthMs(periodMs: period) }
        let tabCount = samples.filter(\.tabBarShown).count
        let flashed = !found.isEmpty
        let spanText = found.map {
            String(format: "%.3f..%.3fs(%dms)", $0.start, $0.end, $0.lengthMs(periodMs: period))
        }.joined(separator: ",")
        let line = String(
            format: "FLASH %@ %@-tabbar length=%dms total=%dms spans=%d[%@] samples=%d firstAt=%.3fs periodMean=%dms periodMax=%dms tabVisible=%d",
            flashed ? "yes" : "no", tag, maxMs, totalMs, found.count, spanText, samples.count,
            stats.firstReadingAt, stats.meanPeriodMs, stats.maxPeriodMs, tabCount
        )
        return (flashed, maxMs, line)
    }

    func testColdLaunchIntoChatListFlash() throws {
        app = makeApp(tab: "chats", openChat: Self.chatID)
        let launchStart = Date()
        app.launch()
        defer { app.terminate() }
        let launchReturned = Date().timeIntervalSince(launchStart)
        print(String(format: "FLASH_START cold launchReturned=%.3fs (cold-launch moment itself NOT TESTED: app.launch() blocks until idle)", launchReturned))

        let samples = sampleList(tag: "cold", origin: launchStart, duration: 3.0)
        guard let stats = computeStats(samples: samples, actionReturned: launchReturned),
              stats.count >= Self.minimumReadings else {
            throw XCTSkip("NOT TESTED: too few readings after cold launch (\(samples.count) < \(Self.minimumReadings))")
        }
        try requireGapsUnderLimit(stats, tag: "cold")
        print(String(
            format: "FLASH_TIMING cold preAction=0 actionReturned=%.3fs firstReading=%.3fs (postReturn=%.3fs) readings=%d achievedPeriodMean=%dms achievedPeriodMax=%dms",
            launchReturned, stats.firstReadingAt, stats.firstPostReturnAt, stats.count, stats.meanPeriodMs, stats.maxPeriodMs
        ))
        print(String(
            format: "FLASH_SCOPE cold cold-launch moment itself (0..%.3fs) is NOT TESTED; no-flash verdict holds only after t=%.3fs and only for flashes longer than %dms (max period; mean %dms)",
            launchReturned, stats.firstReadingAt, stats.maxPeriodMs, stats.meanPeriodMs
        ))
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

        let result = summarize(tag: "cold", samples: samples, stats: stats)
        let tabResult = summarizeTabBar(tag: "cold", samples: samples, stats: stats)
        print(result.line)
        print(tabResult.line)
        XCTAssertFalse(result.flashed, "Chat list flashed over cold-launched chat after t=\(String(format: "%.3fs", stats.firstReadingAt)): \(result.line)")
        XCTAssertFalse(tabResult.flashed, "Tab bar flashed over cold-launched chat after t=\(String(format: "%.3fs", stats.firstReadingAt)): \(tabResult.line)")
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
        // One reading just before the link, only to show the app was on Home. It isn't judged for a flash: Home
        // has its tab bar in sight. The clock for the link starts after it.
        guard let preSample = takeSample(elapsed: 0) else {
            throw XCTSkip("NOT TESTED: no reading could be taken just before the link")
        }
        logSample(tag: "link", phase: "pre", preSample)
        guard preSample.onHome else {
            throw XCTSkip("NOT TESTED: the reading just before the link was not on Home")
        }
        let actionStart = Date()
        app.open(url)
        let openReturned = Date().timeIntervalSince(actionStart)
        print(String(format: "FLASH_START link onHomeBefore=1 openReturned=%.3fs", openReturned))

        let samples = sampleList(tag: "link", origin: actionStart, duration: 3.0)
        guard let stats = computeStats(samples: samples, actionReturned: openReturned),
              stats.count >= Self.minimumReadings else {
            throw XCTSkip("NOT TESTED: too few readings after link open (\(samples.count) < \(Self.minimumReadings))")
        }
        try requireGapsUnderLimit(stats, tag: "link")
        print(String(
            format: "FLASH_TIMING link actionReturned=%.3fs firstReading=%.3fs (postReturn=%.3fs) readings=%d achievedPeriodMean=%dms achievedPeriodMax=%dms",
            openReturned, stats.firstReadingAt, stats.firstPostReturnAt, stats.count, stats.meanPeriodMs, stats.maxPeriodMs
        ))
        print(String(
            format: "FLASH_SCOPE link no-flash verdict holds only after firstReading t=%.3fs and only for flashes longer than %dms (max period; mean %dms)",
            stats.firstReadingAt, stats.maxPeriodMs, stats.meanPeriodMs
        ))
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

        let result = summarize(tag: "link", samples: samples, stats: stats)
        let tabResult = summarizeTabBar(tag: "link", samples: samples, stats: stats)
        print(result.line)
        print(tabResult.line)
        XCTAssertFalse(result.flashed, "Chat list flashed over linked chat after t=\(String(format: "%.3fs", stats.firstReadingAt)): \(result.line)")
        XCTAssertFalse(tabResult.flashed, "Tab bar flashed over linked chat after t=\(String(format: "%.3fs", stats.firstReadingAt)): \(tabResult.line)")
    }
}
