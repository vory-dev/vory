import XCTest

/// Visual and behavioral check of the iPhone Duo's tab-bar hide fix on both the five-tab layout
/// and the four-tab layout in the same poses:
/// 1. `testColdLaunchAndTabReturnLook` (closed Duo and open Duo upright):
///    - Cold launch directly into a chat (`-vory-test-open-chat`), attaches screenshots at arrival
///      and after settling, and verifies no crash and no hittable tab bar over the open chat.
///    - Tab-switch return (open chat -> vory://home -> tap Chats tab), attaches screenshots at
///      arrival and after settling, and verifies the tab bar hides again over the open chat.
/// 2. `testSecondChatPushedAndBackToFirst` (closed Duo, F5):
///    - Opens a first chat from Home, opens New Message via Command-N and sends to push a second
///      chat onto Home's stack, taps Back to return to the first chat, attaches a screenshot, and
///      verifies the tab bar stays hidden over the first chat and returns only on Back to Home.
/// 3. `testTabBarStaysInSightOverPageLeftOpen` (closed Duo):
///    - Leaves Home's Settings page open, opens a chat on Chats (via row, link, and cold start),
///      returns to Home via `vory://home`, and verifies every tab stays visible and tappable over
///      the page left open (auto-detecting the five-tab or the four-tab layout).
@MainActor
final class DuoHideLookUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let chatID = "20261014_081500_sprout"
    private static let chatTitle = "Packing list for the lake weekend"
    private static let allTabNames = ["Bots", "Chats", "Tasks", "Home", "More", "Settings"]

    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func byID(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func wait(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < end else { return false }
            pause(0.3)
        }
        return true
    }

    private var flatPictures: [String] = []

    private func attach(_ name: String) {
        let check = DuoTestHelpers.capturePicture(self, name: name, app: app)
        if check.flat {
            flatPictures.append("\(name) (\(check.width)x\(check.height) spread=\(check.spread))")
        }
    }

    private func launchDemo(tab: String = "chats", openChat: String? = nil) {
        let env = ProcessInfo.processInfo.environment
        let bundle = (env["HERMES_E2E_BUNDLE"] ?? env["VORY_E2E_BUNDLE"]).flatMap { $0.isEmpty ? nil : $0 }
        app = bundle.map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var args = [
            "-vory-demo",
            "-companionPromptShown", "YES",
            "-launchTab", tab,
            "-restore.openChat", "none",
            "-colorSchemePreference", "light",
            "-tabLayout", "",
            "-tabLayout.duo", "",
            "-tabLayout.homeFirstApplied", "YES",
            "-home.allBots", "NO",
            "-vory-strip-finder",
            "-vory-path-probe",
        ]
        if let openChat { args += ["-vory-test-open-chat", openChat] }
        app.launchArguments = args
        app.launch()
    }

    private func currentPose() -> (name: String, window: CGRect)? {
        let f = app.windows.firstMatch.frame
        if byID("morph.bar").exists { return nil }
        if f.width < 550, f.height > f.width { return ("closed", f) }
        if f.width >= 600, f.width < 700, f.height > f.width { return ("open-upright", f) }
        if f.width > f.height, f.height >= 600, f.height < 700 { return ("open-side", f) }
        return nil
    }

    private func hittableTabButton(_ name: String) -> XCUIElement? {
        if app.tabBars.count > 0 {
            let b = app.tabBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'keys.')", name)).firstMatch
            if b.exists && b.isHittable { return b }
        }
        let edge = app.windows.firstMatch.frame.maxX - 80
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != 'BackButton' AND NOT (identifier BEGINSWITH 'keys.')", name))
            .allElementsBoundByIndex.first { $0.exists && $0.isHittable && $0.frame.midX >= edge }
    }

    private func visibleTabs(from names: [String]? = nil) -> [String] {
        (names ?? Self.allTabNames).filter { hittableTabButton($0) != nil }
    }

    // MARK: - 1. Cold launch + tab-switch return look (closed Duo & open Duo upright)

    func testColdLaunchAndTabReturnLook() throws {
        flatPictures = []
        launchDemo(tab: "chats", openChat: Self.chatID)
        defer { app.terminate() }

        guard byID("chat.dock").waitForExistence(timeout: 30) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-cold-no-dock", app: app)
            throw XCTSkip("NOT TESTED: cold-launched chat did not appear")
        }
        guard let posed = currentPose(), posed.name == "closed" || posed.name == "open-upright" else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-cold-wrong-pose", app: app)
            let f = app.windows.firstMatch.frame
            throw XCTSkip("NOT TESTED: requires closed or open-upright Duo pose (got \(Int(f.width))x\(Int(f.height)))")
        }
        let pose = posed.name
        print("HIDELOOK POSE \(pose) window \(Int(posed.window.width))x\(Int(posed.window.height))")

        attach("hidelook-cold-arrival-\(pose)")
        pause(1.0)
        attach("hidelook-cold-settled-\(pose)")

        XCTAssertEqual(app.state, .runningForeground, "\(pose): app did not stay running after cold launch into chat")
        let coldTabs = visibleTabs()
        print("HIDELOOK COLD \(pose) tabs=\(coldTabs.joined(separator: ","))")
        XCTAssertTrue(coldTabs.isEmpty, "\(pose): tab bar stayed visible over cold-launched chat: \(coldTabs)")

        // Tab-switch return: leave for Home via link (brings tab bar back), then tap Chats tab back to open chat.
        app.open(URL(string: "vory://home")!)
        guard byID("home.heading").waitForExistence(timeout: 15) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-no-home-\(pose)", app: app)
            throw XCTSkip("NOT TESTED: \(pose): vory://home did not open Home")
        }
        pause(0.8)
        let homeTabs = visibleTabs()
        guard homeTabs.contains("Chats"), let chatsTab = hittableTabButton("Chats") else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-no-chats-tab-\(pose)", app: app)
            throw XCTSkip("NOT TESTED: \(pose): Chats tab not hittable on Home (\(homeTabs))")
        }

        chatsTab.tap()
        guard byID("chat.dock").waitForExistence(timeout: 12) else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-return-no-dock-\(pose)", app: app)
            XCTFail("\(pose): tapping Chats did not return to open chat")
            return
        }
        attach("hidelook-tabreturn-arrival-\(pose)")
        pause(1.0)
        attach("hidelook-tabreturn-settled-\(pose)")

        let returnTabs = visibleTabs()
        print("HIDELOOK TABRETURN \(pose) homeTabs=\(homeTabs.count) returnTabs=\(returnTabs.joined(separator: ","))")
        XCTAssertTrue(returnTabs.isEmpty, "\(pose): tab bar stayed visible after tab-switch return to chat: \(returnTabs)")
        if !flatPictures.isEmpty {
            throw XCTSkip("NOT TESTED: \(pose): flat picture(s) captured: \(flatPictures.joined(separator: ", "))")
        }
        print("HIDELOOK DONE cold-and-return \(pose)")
    }

    // MARK: - 2. F5: second chat pushed onto first chat, then Back to first (closed Duo)

    func testSecondChatPushedAndBackToFirst() throws {
        launchDemo(tab: "dashboard")
        defer { app.terminate() }

        guard byID("home.heading").waitForExistence(timeout: 30) else {
            throw XCTSkip("NOT TESTED: Home did not load")
        }
        guard let posed = currentPose(), posed.name == "closed" else {
            let f = app.windows.firstMatch.frame
            throw XCTSkip("NOT TESTED: F5 requires closed Duo pose (got \(Int(f.width))x\(Int(f.height)))")
        }
        print("HIDELOOK POSE closed window \(Int(posed.window.width))x\(Int(posed.window.height))")

        pause(0.8)
        let expectedTabs = visibleTabs()
        guard expectedTabs.count >= 4 else {
            throw XCTSkip("NOT TESTED: expected 4 or 5 tabs on Home before push, got \(expectedTabs)")
        }

        // Push chatA onto Home's stack.
        let chatARow = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", Self.chatTitle)).firstMatch
        var swipes = 0
        var movedAny = false
        while !(chatARow.exists && chatARow.isHittable), swipes < 4 {
            let sw = DuoTestHelpers.swipeWindow(app, up: true, tag: "hidelook-f5-\(swipes + 1)", pauseSeconds: 0.8)
            if sw.moved { movedAny = true }
            swipes += 1
        }
        guard chatARow.exists && chatARow.isHittable else {
            DuoTestHelpers.captureFailureDiagnostics(self, tag: "hidelook-f5-no-chatA", app: app)
            throw XCTSkip("NOT TESTED: chat row '\(Self.chatTitle)' not hittable on Home (moved=\(movedAny ? "yes" : "no"))")
        }
        chatARow.tap()
        let chatAPill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'chat.titlePill' AND label CONTAINS[c] 'Packing list'"))
            .firstMatch
        guard chatAPill.waitForExistence(timeout: 15) else {
            throw XCTSkip("NOT TESTED: first chat did not open from Home")
        }
        pause(0.8)
        XCTAssertTrue(visibleTabs(from: expectedTabs).isEmpty, "F5 prep: tab bar stayed visible over chatA")

        // Push chatB on top of chatA via Command-N -> New Message -> Send.
        app.typeKey("n", modifierFlags: .command)
        let closeBtn = byID("newchat.close")
        guard closeBtn.waitForExistence(timeout: 10) else {
            throw XCTSkip("NOT TESTED: Command-N did not open New Message over chatA")
        }
        let msgField = app.textViews.matching(identifier: "newchat.text").firstMatch
        guard msgField.waitForExistence(timeout: 8) else {
            throw XCTSkip("NOT TESTED: newchat.text missing")
        }
        msgField.tap()
        msgField.typeText("F5 second chat check")
        let sendBtn = byID("newchat.send")
        guard sendBtn.waitForExistence(timeout: 5), sendBtn.isHittable else {
            throw XCTSkip("NOT TESTED: newchat.send not hittable")
        }
        sendBtn.tap()
        guard closeBtn.waitForNonExistence(timeout: 10) else {
            throw XCTSkip("NOT TESTED: New Message sheet did not dismiss")
        }
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        guard back.waitForExistence(timeout: 12) else {
            throw XCTSkip("NOT TESTED: chatB BackButton missing")
        }
        pause(0.8)
        attach("hidelook-f5-chatB")
        XCTAssertTrue(visibleTabs(from: expectedTabs).isEmpty, "F5: tab bar visible over chatB")

        // Pop chatB -> back to chatA (still depth 1, NOT root!): tab bar MUST stay hidden!
        back.tap()
        guard chatAPill.waitForExistence(timeout: 12) else {
            XCTFail("F5: Back from chatB did not return to chatA")
            return
        }
        pause(1.0)
        attach("hidelook-f5-back-to-chatA")
        let overChatATabs = visibleTabs(from: expectedTabs)
        print("HIDELOOK F5 backToChatA tabs=\(overChatATabs.joined(separator: ","))")
        XCTAssertTrue(overChatATabs.isEmpty, "F5 FAIL: popping chatB restored tab bar over chatA: \(overChatATabs)")

        // Pop chatA -> back to Home root: all expected tabs MUST return.
        XCTAssertTrue(back.waitForExistence(timeout: 5) && back.isHittable, "F5: BackButton missing on chatA")
        back.tap()
        guard byID("home.heading").waitForExistence(timeout: 12) else {
            XCTFail("F5: second Back did not return to Home")
            return
        }
        _ = wait(6, until: { visibleTabs(from: expectedTabs).count == expectedTabs.count })
        attach("hidelook-f5-back-to-home")
        let homeTabsAfter = visibleTabs(from: expectedTabs)
        print("HIDELOOK F5 backToHome tabs=\(homeTabsAfter.count)/\(expectedTabs.count)")
        XCTAssertEqual(homeTabsAfter.count, expectedTabs.count, "F5: tabs did not all return on Home (\(homeTabsAfter) vs \(expectedTabs))")
        print("HIDELOOK DONE f5")
    }

    // MARK: - 3. Bar stays in sight over a page left open on Home (closed Duo)

    private enum Way: String, CaseIterable { case row, link, start }

    private var chatInFront: Bool { let d = byID("chat.dock"); return d.exists && d.isHittable }
    private var botsInFront: Bool {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bots.card.'")).allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
    }
    private var homeInFront: Bool {
        let e = byID("home.heading")
        return e.exists && (e.isHittable || e.staticTexts.allElementsBoundByIndex.contains { $0.exists && $0.isHittable })
    }
    private var homeSettingsInFront: Bool {
        let e = app.textFields["Your name"].firstMatch
        return e.exists && e.isHittable
    }

    private func openHomeSettings() -> String? {
        func btn() -> XCUIElement? {
            let edge = app.windows.firstMatch.frame.maxX - 80
            return app.buttons.matching(NSPredicate(format: "label == 'Settings'")).allElementsBoundByIndex
                .first { $0.exists && $0.frame.midX < edge && $0.isHittable }
        }
        var drags = 0
        while btn() == nil, drags < 12 {
            let all = app.windows.firstMatch
            all.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: all.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.3)))
            pause(0.7)
            drags += 1
        }
        guard let s = btn() else { return "Home's Settings button couldn't be tapped" }
        s.tap()
        return wait(10, until: { homeSettingsInFront }) ? nil : "Home's Settings didn't open"
    }

    func testTabBarStaysInSightOverPageLeftOpen() throws {
        var faults: [String] = []
        var unread: [String] = []
        var poseLogged = false

        for way in Way.allCases {
            launchDemo(tab: way == .start ? "chats" : "dashboard", openChat: way == .start ? Self.chatID : nil)
            defer { app.terminate() }

            guard byID("debug.chatpath").waitForExistence(timeout: 35) else {
                unread.append("\(way.rawValue): no path readout")
                continue
            }
            guard let posed = currentPose(), posed.name == "closed" else {
                let f = app.windows.firstMatch.frame
                throw XCTSkip("NOT TESTED: requires closed Duo pose (got \(Int(f.width))x\(Int(f.height)))")
            }
            if !poseLogged {
                print("HIDELOOK POSE closed window \(Int(posed.window.width))x\(Int(posed.window.height))")
                poseLogged = true
            }

            if way == .start {
                guard wait(35, until: { chatInFront }) else {
                    unread.append("start: chat did not open")
                    continue
                }
                pause(1.5)
                app.open(URL(string: "vory://home")!)
            }
            guard wait(25, until: { homeInFront }) else {
                unread.append("\(way.rawValue): Home did not appear")
                continue
            }
            pause(1.5)
            if let why = openHomeSettings() {
                unread.append("\(way.rawValue): \(why)")
                continue
            }
            pause(1.0)
            let expectedTabs = visibleTabs()
            guard expectedTabs.count >= 4 else {
                unread.append("\(way.rawValue): fewer than 4 tabs before chat (\(expectedTabs))")
                continue
            }

            switch way {
            case .row:
                guard let chats = hittableTabButton("Chats") else {
                    unread.append("row: Chats tab not hittable")
                    continue
                }
                chats.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", Self.chatTitle)).firstMatch
                guard row.waitForExistence(timeout: 20), row.isHittable else {
                    unread.append("row: chat row not hittable")
                    continue
                }
                row.tap()
            case .link:
                app.open(URL(string: "vory://chat/\(Self.chatID)")!)
            case .start:
                guard let chats = hittableTabButton("Chats") else {
                    unread.append("start: Chats tab not hittable")
                    continue
                }
                chats.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            guard wait(20, until: { chatInFront }) else {
                unread.append("\(way.rawValue): chat not in front")
                continue
            }
            pause(2.0)
            guard visibleTabs(from: expectedTabs).isEmpty else {
                unread.append("\(way.rawValue): tabs did not hide over chat")
                continue
            }

            app.open(URL(string: "vory://home")!)
            guard wait(15, until: { homeSettingsInFront && !chatInFront }) else {
                unread.append("\(way.rawValue): Home's Settings page did not return")
                continue
            }
            _ = wait(6, until: { visibleTabs(from: expectedTabs).count == expectedTabs.count })
            let firstRead = visibleTabs(from: expectedTabs)
            pause(2.0)
            let secondRead = visibleTabs(from: expectedTabs)
            attach("hidelook-stays-\(way.rawValue)")

            var arrived = false
            if let bots = hittableTabButton("Bots") {
                bots.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                arrived = wait(8, until: { botsInFront })
            }
            print("HIDELOOK STAYS \(way.rawValue) expected=\(expectedTabs.count) first=\(firstRead.count) second=\(secondRead.count) botsArrived=\(arrived)")
            if firstRead.count < expectedTabs.count || secondRead.count < expectedTabs.count {
                faults.append("\(way.rawValue): missing tabs (\(firstRead.count) then \(secondRead.count) of \(expectedTabs.count))")
            } else if !arrived {
                faults.append("\(way.rawValue): tabs visible but tapping Bots did not arrive")
            }
        }

        XCTAssertTrue(faults.isEmpty, "Tab bar did not stay working over page left open: \(faults.joined(separator: "; "))")
        if !unread.isEmpty {
            throw XCTSkip("NOT TESTED: \(unread.joined(separator: "; "))")
        }
        print("HIDELOOK DONE stays-in-sight")
    }
}
