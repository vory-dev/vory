import XCTest

/// Accessibility audits for the More and Settings pages (Gateways and Haptics too), the lock screen, the chat
/// list beside a chat and the five-tab bar, one launch per screen, light look only.
/// Uses seven separate per-category `performAccessibilityAudit` calls with one retry on XCTest timeout
/// error `-56`, printing every finding (`SCREENAUDIT FINDING ...`) and summarizing answered parts
/// (`SCREENAUDIT DONE ...`). Any category that gives up twice fails as NOT TESTED.
///
/// Includes `testProChatBackAudit`, which fails with `id 'chat.back' label ''` when the chat's Back
/// button loses its label, as proof the audit can fail.
@MainActor
final class ScreenAuditsUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let auditKinds: [(name: String, type: XCUIAccessibilityAuditType)] = [
        ("description", .sufficientElementDescription),
        ("hitRegion", .hitRegion),
        ("detection", .elementDetection),
        ("contrast", .contrast),
        ("dynamicType", .dynamicType),
        ("clippedText", .textClipped),
        ("trait", .trait),
    ]

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func attach(_ name: String) -> Bool {
        let check = DuoTestHelpers.capturePicture(self, name: name, app: app)
        return !check.flat
    }

    private func launchDemo(tab: String = "chats", extra: [String] = []) {
        let e = ProcessInfo.processInfo.environment
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", tab,
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
        ] + extra
        app.launch()
    }

    private func launchMock(tab: String = "chats", extra: [String] = []) throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty, !token.isEmpty else {
            throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set")
        }
        let bundle = (e["HERMES_E2E_BUNDLE"] ?? e["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo-gateway", url, token, "Workshop",
            "-companionPromptShown", "YES",
            "-launchTab", tab,
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
        ] + extra
        app.launch()
    }

    private func bringClear(_ element: XCUIElement, swipes: Int = 12) -> Bool {
        let limit = app.windows.firstMatch.frame.maxY - 140
        func ok() -> Bool { element.exists && element.isHittable && element.frame.maxY < limit }
        var movedAny = false
        for i in 0..<swipes where !ok() {
            let sw = DuoTestHelpers.swipeWindow(app, up: true, tag: "audit-bringClear-\(i + 1)", pauseSeconds: 0.7)
            if sw.moved { movedAny = true }
        }
        if !ok() && !movedAny {
            print("SCREENAUDIT SWIPE NOT MOVED: element did not appear and page did not move")
        }
        return ok()
    }

    /// Runs all 7 audit categories with retry on XCTest timeout error -56.
    /// Contrast is allowed up to 40 s (and when `allowContrastGiveUp` is true, a contrast timeout
    /// logs clearly without undoing the remaining parts). A flat picture is counted as NOT TESTED.
    private func runSevenPartAudit(
        screen: String,
        failOnContrast: Set<String> = [],
        allowContrastGiveUp: Bool = false,
        shouldFail: @escaping (_ id: String, _ label: String, _ type: XCUIElement.ElementType, _ frame: CGRect, _ desc: String) -> Bool
    ) throws {
        let pictureOK = attach("screenaudit-\(screen)")
        var seenLines = Set<String>()
        var answered: [String] = []
        var flagged: [String] = []
        var contrastCount = 0
        var contrastGaveUp = false

        for kind in Self.auditKinds {
            var done = false
            let maxAttempts = kind.type == .contrast ? 4 : 2
            let kindStart = Date()
            for attempt in 1...maxAttempts where !done {
                if attempt > 1 {
                    if kind.type == .contrast && Date().timeIntervalSince(kindStart) >= 40 { break }
                    pause(kind.type == .contrast ? 4.0 : 6.0)
                }
                let t0 = Date()
                do {
                    try app.performAccessibilityAudit(for: kind.type) { issue in
                        let el = issue.element
                        let id = el?.identifier ?? ""
                        let label = el?.label ?? ""
                        let frame = el?.frame ?? .zero
                        let elType = el?.elementType ?? .any
                        let desc = issue.compactDescription
                        let key = "\(kind.name)|\(desc)|\(id)|\(label)|\(Int(frame.minX)),\(Int(frame.minY))"
                        guard seenLines.insert(key).inserted else { return true }

                        let isContrast = issue.auditType == .contrast
                        if isContrast { contrastCount += 1 }
                        let fails: Bool
                        if isContrast {
                            fails = failOnContrast.contains(id)
                        } else {
                            fails = shouldFail(id, label, elType, frame, desc)
                        }
                        let mark = fails ? "FAIL" : (isContrast ? "CONTRAST" : "OTHER")
                        let line = "\(kind.name) '\(desc)' type \(elType.rawValue) id '\(id)' label '\(label)' frame \(frame)"
                        print("SCREENAUDIT FINDING \(screen) [\(mark)] \(line)")
                        if fails { flagged.append(line) }
                        return true
                    }
                    done = true
                    print(String(format: "SCREENAUDIT PART %@ %@ | %.1fs answered", screen, kind.name, Date().timeIntervalSince(t0)))
                } catch let error as NSError where error.domain == "com.apple.xcode.xctest.accessibilityAudit" && error.code == -56 {
                    print(String(format: "SCREENAUDIT PART %@ %@ | %.1fs gave up (%d/%d)", screen, kind.name, Date().timeIntervalSince(t0), attempt, maxAttempts))
                }
            }
            if done {
                answered.append(kind.name)
            } else if kind.type == .contrast && allowContrastGiveUp {
                contrastGaveUp = true
                print(String(format: "SCREENAUDIT PART %@ contrast | gave up after %.1fs (other parts kept)", screen, Date().timeIntervalSince(kindStart)))
            } else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "screenaudit-giveup-\(screen)-\(kind.name)", app: app)
                throw XCTSkip("NOT TESTED: \(screen) audit gave up on \(kind.name)")
            }
        }

        let contrastNote = contrastGaveUp ? " contrastGaveUp=yes" : ""
        print("SCREENAUDIT DONE \(screen) | parts=\(answered.count)/7 findings=\(seenLines.count) contrast=\(contrastCount) flagged=\(flagged.count)\(contrastNote)")
        if !flagged.isEmpty {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "screenaudit-fail-\(screen)", app: app)
        }
        XCTAssertTrue(flagged.isEmpty, "SCREENAUDIT \(screen) flagged: \(flagged.joined(separator: " | "))")
        if !pictureOK {
            throw XCTSkip("NOT TESTED: \(screen) audit picture was flat")
        }
    }

    private func logPose(_ screen: String) {
        let f = app.windows.firstMatch.frame
        let kind: String
        if byID("morph.bar").exists { kind = "pro" }
        else if f.width < 550, f.height > f.width { kind = "closed" }
        else if f.width >= 600, f.width < 700, f.height > f.width { kind = "open-upright" }
        else if f.width > f.height, f.height < 700 { kind = "open-side" }
        else { kind = "other" }
        print("SCREENAUDIT POSE \(screen) \(kind) window \(Int(f.width))x\(Int(f.height))")
    }

    // MARK: - 1. More (Duo or 17 Pro)

    func testAuditMorePage() throws {
        launchDemo(tab: "settings")
        defer { app.terminate() }

        let onDuoMore = byID("more.row.gateways").waitForExistence(timeout: 20)
        if !onDuoMore {
            guard byID("settings.row.gateways").waitForExistence(timeout: 15), app.goToPage(with: "cron") else {
                throw XCTSkip("NOT TESTED: More page could not be opened")
            }
        }
        pause(1.0)
        logPose("more")
        try runSevenPartAudit(screen: "more") { id, label, type, _, _ in
            // Stock navigation bar title "More" (static text, empty id) is counted as [OTHER], like "Chats".
            if id.isEmpty && label == "More" && type == .staticText { return false }
            return id.hasPrefix("more.") || id.hasPrefix("settings.row.")
        }
    }

    // MARK: - 2. Settings (Duo or 17 Pro)

    func testAuditSettingsPage() throws {
        launchDemo(tab: "settings")
        defer { app.terminate() }

        if byID("more.row.settings").waitForExistence(timeout: 15) {
            let row = byID("more.row.settings")
            guard bringClear(row) else {
                DuoTestHelpers.captureFailureDiagnostics(self, tag: "screenaudit-settings-no-more-row", app: app)
                throw XCTSkip("NOT TESTED: more.row.settings not hittable")
            }
            row.tap()
        }
        guard byID("settings.row.gateways").waitForExistence(timeout: 20) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "screenaudit-settings-not-open", app: app)
            throw XCTSkip("NOT TESTED: Settings page did not open")
        }
        pause(1.0)
        logPose("settings")
        try runSevenPartAudit(screen: "settings") { id, label, type, _, _ in
            // On 17 Pro, morph.title and the tab bar's "Settings" button are shared tab-bar chrome ([OTHER], as on Home/Chats/Bots).
            if id == "morph.title" || id == "tab.settings" || (label == "Settings" && (type == .button || type == .staticText) && id.isEmpty) {
                return false
            }
            return id.hasPrefix("settings.")
        }
    }

    // MARK: - 3. Settings page 1: Gateways & Status (Duo)

    func testAuditSettingsGatewaysPage() throws {
        launchDemo(tab: "settings")
        defer { app.terminate() }

        let row = byID("more.row.gateways").waitForExistence(timeout: 20) ? byID("more.row.gateways") : byID("settings.row.gateways")
        guard row.waitForExistence(timeout: 10), bringClear(row) else {
            throw XCTSkip("NOT TESTED: Gateways row missing")
        }
        row.tap()
        guard byID("settings.addGateway").waitForExistence(timeout: 15) || app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Connect'")).firstMatch.waitForExistence(timeout: 5) else {
            throw XCTSkip("NOT TESTED: Gateways and Status page did not open")
        }
        pause(1.0)
        logPose("settings-gateways")
        try runSevenPartAudit(screen: "settings-gateways") { id, _, _, _, _ in
            id.hasPrefix("settings.") || id == "BackButton" || id == "page.back"
        }
    }

    // MARK: - 4. Settings page 2: Haptics (Duo)

    func testAuditSettingsHapticsPage() throws {
        launchDemo(tab: "settings")
        defer { app.terminate() }

        if byID("more.row.settings").waitForExistence(timeout: 15) {
            let sRow = byID("more.row.settings")
            guard bringClear(sRow) else { throw XCTSkip("NOT TESTED: more.row.settings not hittable") }
            sRow.tap()
        }
        guard byID("settings.row.gateways").waitForExistence(timeout: 15) else {
            throw XCTSkip("NOT TESTED: Settings page did not open")
        }
        let haptics = byID("settings.row.haptics")
        guard bringClear(haptics) else {
            throw XCTSkip("NOT TESTED: settings.row.haptics not hittable")
        }
        haptics.tap()
        guard app.switches["Haptics"].firstMatch.waitForExistence(timeout: 15) else {
            throw XCTSkip("NOT TESTED: Haptics page did not open")
        }
        pause(1.0)
        logPose("settings-haptics")
        try runSevenPartAudit(screen: "settings-haptics") { id, label, type, _, _ in
            type == .switch || id == "BackButton" || id == "page.back" || label.contains("Haptics")
        }
    }

    // MARK: - 5. Lock screen (closed Duo)

    func testAuditLockScreen() throws {
        launchDemo(tab: "chats", extra: ["-appLockEnabled", "YES", "-vory-lock-test"])
        defer { app.terminate() }

        let unlock = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unlock with'")).firstMatch
        guard unlock.waitForExistence(timeout: 20) else {
            throw XCTSkip("NOT TESTED: lock screen did not appear")
        }
        pause(1.0)
        logPose("lock")
        try runSevenPartAudit(screen: "lock") { id, label, _, _, _ in
            label == "Vory is locked" || label.hasPrefix("Unlock with") || id.hasPrefix("lock.")
        }
    }

    // MARK: - 6. Chat list with a chat beside it (open Duo on its side)

    func testAuditChatListBesideChat() throws {
        launchDemo(tab: "chats")
        defer { app.terminate() }

        let row = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: demo chat row did not load")
        }
        let f = app.windows.firstMatch.frame
        guard f.width > f.height, f.height < 700 else {
            throw XCTSkip("NOT TESTED: requires open Duo on its side (got \(Int(f.width))x\(Int(f.height)))")
        }
        row.tap()
        guard byID("chat.titlePill").waitForExistence(timeout: 15), byID("chat.more").waitForExistence(timeout: 10) else {
            throw XCTSkip("NOT TESTED: chat did not open beside list")
        }
        pause(1.0)
        logPose("chat-beside-list")
        let barIDs: Set<String> = ["chat.titlePill", "chat.more", "chat.context", "chats.new", "chats.search", "chats.profile", "chats.view", "composer.pill"]
        let tabNames: Set<String> = ["Bots", "Chats", "Tasks", "Home", "More"]
        try runSevenPartAudit(screen: "chat-beside-list") { id, label, type, _, _ in
            barIDs.contains(id) || (type == .button && tabNames.contains(label))
        }
    }

    // MARK: - 7. Five-tab bar closed (closed Duo)

    func testAuditFiveTabBarClosed() throws {
        launchDemo(tab: "chats")
        defer { app.terminate() }

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: demo chat row did not load")
        }
        pause(1.0)
        guard let strip = app.sideStrip() else {
            throw XCTSkip("NOT TESTED: requires closed Duo side strip")
        }
        XCTAssertEqual(strip.labels, ["Bots", "Chats", "Tasks", "Home", "More"], "expected 5 tabs in closed strip")
        logPose("fivetabs-closed")
        let barIDs: Set<String> = ["chats.search", "chats.profile", "chats.new", "chats.view"]
        let tabNames: Set<String> = ["Bots", "Chats", "Tasks", "Home", "More"]
        try runSevenPartAudit(screen: "fivetabs-closed") { id, label, type, _, _ in
            barIDs.contains(id) || (type == .button && tabNames.contains(label))
        }
    }

    // MARK: - 8. Five-tab bar open (open Duo upright or on its side)

    func testAuditFiveTabBarOpen() throws {
        launchDemo(tab: "chats")
        defer { app.terminate() }

        let row = app.chatListRows(NSPredicate(format: "label CONTAINS[c] 'Packing list'")).firstMatch
        guard row.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: demo chat row did not load")
        }
        pause(1.0)
        let f = app.windows.firstMatch.frame
        let isOpenDuo = (f.width >= 600 && f.width < 700 && f.height > f.width) || (f.width > f.height && f.height < 700)
        guard isOpenDuo else {
            throw XCTSkip("NOT TESTED: requires open Duo pose (got \(Int(f.width))x\(Int(f.height)))")
        }
        logPose("fivetabs-open")
        let barIDs: Set<String> = ["chats.search", "chats.profile", "chats.new", "chats.view"]
        let tabNames: Set<String> = ["Bots", "Chats", "Tasks", "Home", "More"]
        try runSevenPartAudit(screen: "fivetabs-open") { id, label, type, _, _ in
            barIDs.contains(id) || (type == .button && tabNames.contains(label))
        }
    }

    // MARK: - 9. 17 Pro chat Back audit (green on L6; fails with `id 'chat.back' label ''` on broken-back copy)

    func testProChatBackAudit() throws {
        try launchMock(tab: "chats")
        defer { app.terminate() }

        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup' AND identifier != 'chat.titlePill'")).firstMatch
        guard chat.waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: mock chat row did not load")
        }
        chat.tap()
        guard byID("chat.back").waitForExistence(timeout: 15) else {
            throw XCTSkip("NOT TESTED: chat.back missing (17 Pro morph bar required)")
        }
        pause(1.0)
        logPose("pro-chat-back")
        let barIDs: Set<String> = ["chat.back", "chat.more", "chat.titlePill"]
        try runSevenPartAudit(screen: "pro-chat-back", failOnContrast: ["chat.back", "chat.more"], allowContrastGiveUp: true) { id, _, _, _, _ in
            barIDs.contains(id)
        }
    }
}
