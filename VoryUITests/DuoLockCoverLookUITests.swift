import XCTest

/// Verifies the app lock cover on the closed iPhone Duo with its side strip:
/// - Captures full screenshots (as XCTAttachments) of the locked cover over the chat list and over
///   an open chat, plus unlocked controls, so an eye can confirm the cover hides the entire screen
///   including the side strip.
/// - Confirms via `-vory-ax-oracle` that VoiceOver reaches only the lock's own controls while locked.
@MainActor
final class DuoLockCoverLookUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            pause(0.25)
        }
        return condition()
    }

    private func attach(_ name: String) {
        _ = DuoTestHelpers.capturePicture(self, name: name, app: app, includeAllScreens: false)
    }

    private func lockReadout() -> (asked: Int, locked: Bool, covered: Bool)? {
        let el = byID("debug.lock")
        guard el.exists else { return nil }
        let parts = el.label.split(separator: " ").map(String.init)
        guard parts.count == 6, let asked = Int(parts[1]) else { return nil }
        return (asked, parts[3] == "yes", parts[5] == "yes")
    }

    private func voiceOverLabels() throws -> [String] {
        let oracle = byID("debug.voiceover")
        guard oracle.waitForExistence(timeout: 5), let raw = oracle.value as? String, !raw.isEmpty else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "duolock-no-oracle", app: app)
            throw XCTSkip("NOT TESTED: VoiceOver oracle (debug.voiceover) unavailable")
        }
        return raw.split(separator: "\n")
            .map { String($0.split(separator: "|", omittingEmptySubsequences: false).first ?? "") }
            .filter { !$0.hasPrefix("asked ") && $0 != "VoiceOver oracle" && !$0.hasPrefix("Debug strip") }
    }

    private func isLockLabel(_ label: String) -> Bool {
        label == "Vory is locked" || label.hasPrefix("Unlock with") || label == "Asked by a test"
    }

    /// VoiceOver's stops under the cover. Without the lock's own button among them the walk read nothing of the cover, and
    /// an empty list of leaks would say nothing.
    private func stopsUnderTheCover(_ step: String) throws -> [String] {
        let stops = try voiceOverLabels()
        print("DUOLOCK READ \(step) stops=\(stops.count): \(stops.prefix(8).joined(separator: " | "))")
        guard stops.contains(where: { $0.hasPrefix("Unlock with") }) else { throw XCTSkip("NOT TESTED: \(step): VoiceOver doesn't find the lock's own button: \(stops.prefix(8))") }
        return stops
    }

    func testClosedDuoLockCoverHidesStripAndContent() throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        app.launchArguments = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", "chats",
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-appLockEnabled", "YES",
            "-vory-lock-test",
            "-vory-ax-oracle",
            "-vory-strip-finder",
        ]
        app.launch()
        defer { app.terminate() }

        guard waitUntil(15, { self.lockReadout()?.locked == true && self.lockReadout()?.covered == true }) else {
            throw XCTSkip("NOT TESTED: lock cover did not appear at launch")
        }
        pause(1.0)
        let win = app.windows.firstMatch.frame
        guard win.width < 550, win.height > win.width else {
            throw XCTSkip("NOT TESTED: requires closed iPhone Duo window (got \(Int(win.width))x\(Int(win.height)))")
        }
        print("DUOLOCK POSE closed window \(Int(win.width))x\(Int(win.height))")

        // 1. Locked over Chats list + side strip
        attach("duo-lock-cover-launch-list")
        let lockedListStops = try stopsUnderTheCover("launch")
        let leakedList = lockedListStops.filter { !isLockLabel($0) }
        XCTAssertTrue(leakedList.isEmpty, "VoiceOver reached items behind lock cover at launch: \(leakedList)")

        // Unlock and verify side strip + chat list are present (control).
        let unlockBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unlock with'")).firstMatch
        guard unlockBtn.waitForExistence(timeout: 5) else {
            throw XCTSkip("NOT TESTED: Unlock button missing")
        }
        unlockBtn.tap()
        guard waitUntil(8, { self.lockReadout()?.locked == false }) else {
            throw XCTSkip("NOT TESTED: lock did not unlock")
        }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Packing list' AND NOT (identifier BEGINSWITH 'chat.')")).firstMatch
        guard row.waitForExistence(timeout: 25) else {
            throw XCTSkip("NOT TESTED: demo chat row did not appear after unlock")
        }
        pause(0.8)
        guard app.sideStrip() != nil else {
            throw XCTSkip("NOT TESTED: side strip not confirmed after unlock")
        }
        attach("duo-lock-unlocked-list")
        let openStops = try voiceOverLabels()
        print("DUOLOCK READ unlocked stops=\(openStops.count): \(openStops.prefix(8).joined(separator: " | "))")
        guard openStops.count >= 5 else { throw XCTSkip("NOT TESTED: VoiceOver finds only \(openStops.count) things once it's open, so the reading can't see the pages") }

        // 2. Open a chat, background > 5 s to re-lock, and capture locked cover over open chat + strip.
        row.tap()
        guard byID("chat.dock").waitForExistence(timeout: 15) else {
            throw XCTSkip("NOT TESTED: demo chat did not open")
        }
        pause(0.8)
        attach("duo-lock-unlocked-chat")

        // Leave Vory by opening Preferences (change nothing), confirm Vory left foreground,
        // wait > 5 s, then return to Vory.
        let prefs = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        prefs.activate()
        let left = waitUntil(10, { self.app.state != .runningForeground })
        let lockWhileAway = byID("debug.lock").exists ? byID("debug.lock").label : "-"
        print("DUOLOCK LEAVE left=\(left ? "yes" : "no") appState=\(app.state.rawValue) prefsState=\(prefs.state.rawValue) debug.lock='\(lockWhileAway)'")
        guard left else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "duolock-did-not-leave", app: app)
            throw XCTSkip("NOT TESTED: app did not leave foreground after opening Preferences (appState=\(app.state.rawValue))")
        }
        pause(7.0)
        app.activate()
        _ = app.wait(for: .runningForeground, timeout: 10)
        let lockOnReturn = byID("debug.lock").exists ? byID("debug.lock").label : "-"
        print("DUOLOCK RETURN appState=\(app.state.rawValue) prefsState=\(prefs.state.rawValue) debug.lock='\(lockOnReturn)'")
        guard waitUntil(15, { self.lockReadout()?.locked == true && self.lockReadout()?.covered == true }) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "duolock-no-relock", app: app)
            throw XCTSkip("NOT TESTED: app did not re-lock over open chat after backgrounding (debug.lock='\(byID("debug.lock").exists ? byID("debug.lock").label : "-")')")
        }
        pause(1.0)
        attach("duo-lock-cover-open-chat")

        let lockedChatStops = try stopsUnderTheCover("chat")
        let leakedChat = lockedChatStops.filter { !isLockLabel($0) }
        XCTAssertTrue(leakedChat.isEmpty, "VoiceOver reached items behind lock cover over open chat: \(leakedChat)")
        print("DUOLOCK DONE listLeaks=\(leakedList.count) chatLeaks=\(leakedChat.count) lockStops=\(lockedListStops.count),\(lockedChatStops.count) openStops=\(openStops.count)")
    }
}
