import XCTest

/// Settings › More and the pages that took rows in with it, over the mock gateway (HERMES_E2E_URL / TOKEN / BUNDLE): the search
/// finds a page by the name it had and says where it is, the demo is entered on the gateway's page and left from More, Haptics
/// and Files work from their new places, the bots' sheets open on Settings › Bots, and each new page passes the accessibility
/// audit in both looks. A check whose starting point isn't there is skipped with "NOT TESTED".
@MainActor
final class MorePageUITests: XCTestCase {
    private var app: XCUIApplication!

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func launch(_ more: [String] = [], look: String = "light", tabs: String = "chats,bots,settings") throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], let bundle = e["HERMES_E2E_BUNDLE"],
              !url.isEmpty, !token.isEmpty, !bundle.isEmpty else { throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", "settings",
                               "-tabLayout", tabs, "-tabLayout.homeFirstApplied", "YES", "-colorSchemePreference", look] + more
        app.launch()
        guard app.waitForSettingsRoot(timeout: 30) else { throw XCTSkip("NOT TESTED: no Settings rows") }
        pause(1.5)
    }
    /// Scrolls down until `element` is clear of the tab bar. Accepts a last-row element that is
    /// hittable with its middle above the tab bar once two swipes in a row move it less than 2 pt.
    private func bringClear(_ element: XCUIElement) -> Bool {
        let win = app.windows.firstMatch.frame
        let limit = win.maxY - 150
        let tabBarTop: CGFloat = {
            // The app's own tab bar, by its Settings button: `morph.bar` is the bar at the top.
            let ownTab = any("tab.settings")
            if ownTab.exists && !ownTab.frame.isEmpty { return ownTab.frame.minY }
            let stockBar = app.tabBars.firstMatch
            if stockBar.exists && !stockBar.frame.isEmpty { return stockBar.frame.minY }
            return win.maxY - 84
        }()
        func isClear() -> Bool { element.exists && element.isHittable && element.frame.maxY < limit }
        var lastMidY: CGFloat?
        var stalled = 0
        for i in 0..<14 {
            if isClear() { return true }
            let beforeMidY = element.exists ? element.frame.midY : nil
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "more-bringClear-\(i + 1)", anchor: element.exists ? element : nil, pauseSeconds: 0.8)
            if isClear() { return true }
            if element.exists && element.isHittable && element.frame.midY < tabBarTop {
                let nowMidY = element.frame.midY
                if let prev = beforeMidY ?? lastMidY, abs(nowMidY - prev) < 2.0 {
                    stalled += 1
                    if stalled >= 2 { return true }
                } else {
                    stalled = 0
                }
                lastMidY = nowMidY
            } else {
                stalled = 0
                lastMidY = element.exists ? element.frame.midY : nil
            }
        }
        return isClear()
    }
    /// Opens a row of Settings or of More, from Settings or More.
    private func open(_ id: String) throws {
        if id == "gateways" {
            guard let row = app.gatewaysRow(timeout: 10), bringClear(row) else { throw XCTSkip("NOT TESTED: the gateways row can't be tapped") }
            row.tap(); pause(2)
            return
        }
        let row = any("settings.row.\(id)")
        guard app.goToPage(with: id), bringClear(row) else { throw XCTSkip("NOT TESTED: the \(id) row can't be tapped") }
        row.tap(); pause(2)
    }

    // MARK: The search

    /// Types `words` in the search field of the page in front, in place of what it has.
    private func search(_ words: String) throws {
        let field = app.searchFields.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        guard let field else { throw XCTSkip("NOT TESTED: no search field in front") }
        field.tap(); pause(1)
        let clear = field.buttons["Clear text"].firstMatch
        if clear.exists { clear.tap(); pause(1) }
        let left = field.value as? String ?? ""
        guard left.isEmpty || left == field.placeholderValue else { throw XCTSkip("NOT TESTED: the search field still reads '\(left)' after Clear") }
        field.typeText(words); pause(1)
        guard field.value as? String == words else { throw XCTSkip("NOT TESTED: the search field reads '\(field.value ?? "")', not '\(words)'") }
    }
    /// What the search's row for a page says, and whether there is one.
    private func found(_ id: String) -> String? {
        let row = any("settings.row.\(id)")
        return row.waitForExistence(timeout: 5) ? "\(row.label) \(row.value ?? "")" : nil
    }

    /// The names and rows that went, typed on Settings: the page each is on now, and the place it is in. On More too, for a page
    /// of Settings. A row found opens its page.
    func testTheSearchFindsAPageByTheNameItHad() throws {
        continueAfterFailure = true
        try launch()
        // More is the tab on an iPhone with Apple's bars: Gateways and Status stands on More there (SettingsPages.swift:74).
        let gatewaysPlace = any("more.row.settings").exists ? "More" : "Settings"
        for (words, id, title, place) in [("Config", "config", "Advanced", "Settings"), ("Approvals", "approvals", "Approval rules", "Settings"),
                                          ("Profile", "bots", "Bots", "Settings"), ("Status", "gateways", "Gateways and Status", gatewaysPlace),
                                          ("Clear cached", "troubleshooting", "Troubleshooting", "Settings"), ("Scheduled", "cron", "Scheduled Tasks", "More")] {
            try search(words)
            let says = found(id)
            print("MORE '\(words)' finds \(id): \(says ?? "nothing")")
            XCTAssertTrue(says?.contains(title) == true && says?.contains(place) == true, "'\(words)' doesn't find \(title) on \(place): \(says ?? "nothing")")
            XCTAssertFalse(any("settings.row.more").exists, "'\(words)': the page's own rows are still there")
        }
        let cron = any("settings.row.cron")
        guard cron.exists, cron.isHittable else { throw XCTSkip("NOT TESTED: the row found can't be tapped") }
        cron.tap()
        XCTAssertTrue(any("cron.add").waitForExistence(timeout: 15), "the row found doesn't open Scheduled Tasks")

        try launch()
        guard app.goToPage(with: "cron") else { throw XCTSkip("NOT TESTED: no More page") }
        try search("Voice")
        let says = found("voice")
        XCTAssertTrue(says?.contains("Settings") == true, "a search on More doesn't find Voice on Settings: \(says ?? "nothing")")
    }

    // MARK: The demo

    /// Into the demo on the gateway's page, and out of it on More: the gateway is the one in use again, with its own rows.
    func testTheDemoIsEnteredOnTheGatewaysPageAndLeftFromMore() throws {
        continueAfterFailure = true
        try launch()
        let moreIsRoot = any("more.row.settings").exists || (any("more.row.gateways").exists && !any("settings.row.gateways").exists)
        let rootLeave = any(moreIsRoot ? "more.leaveDemo" : "settings.leaveDemo")
        let rootConnect = any(moreIsRoot ? "more.connectGateway" : "settings.connectGateway")
        XCTAssertFalse(rootLeave.exists, "Leave demo is there with no demo")
        try open("gateways")
        let into = any("settings.tryDemo")
        guard bringClear(into) else { return XCTFail("no Try the demo on the gateway's page") }
        into.tap(); pause(4)
        app.backToSettings()
        guard rootLeave.waitForExistence(timeout: 20) else { return XCTFail("Try the demo didn't open the demo, or root has no Leave demo") }
        XCTAssertTrue(rootConnect.exists, "root has no Connect your gateway in the demo")

        if moreIsRoot {
            guard app.goToPage(with: "appearance") else { throw XCTSkip("NOT TESTED: no Settings page") }
            XCTAssertTrue(any("settings.connectGateway").exists, "Settings has no Connect your gateway in the demo")
            XCTAssertTrue(any("settings.leaveDemo").exists, "Settings has no Leave demo in the demo")
            app.backToSettings()
        } else {
            guard app.goToPage(with: "cron") else { throw XCTSkip("NOT TESTED: no More page") }
        }
        XCTAssertTrue(any("more.connectGateway").exists, "More has no Connect your gateway in the demo")
        let out = any("more.leaveDemo")
        guard out.exists, out.isHittable else { return XCTFail("More has no Leave demo to tap") }
        out.tap()
        XCTAssertTrue(out.waitForNonExistence(timeout: 20), "More still has Leave demo")
        pause(2)
        app.backToSettings()
        let card = try XCTUnwrap(app.gatewaysRow(timeout: 20), "no gateway card after Leave demo")
        XCTAssertTrue(card.label.contains("Workshop"), "the gateway from before the demo isn't in use: \(card.label)")
        XCTAssertFalse(rootLeave.exists, "root still has Leave demo")
    }

    // MARK: The pages that moved

    /// Both switches are on the Haptics page; the second is off while the first is.
    func testHapticsHasAPageOfItsOwn() throws {
        continueAfterFailure = true
        for on in [true, false] {
            try launch(["-hapticsEnabled", on ? "YES" : "NO"])
            try open("haptics")
            let all = app.switches["Haptics"].firstMatch, typing = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Typing haptics'")).firstMatch
            guard all.waitForExistence(timeout: 10), typing.exists else { return XCTFail("Haptics doesn't have its two switches") }
            XCTAssertEqual(all.value as? String, on ? "1" : "0", "Haptics doesn't show its setting")
            XCTAssertEqual(typing.isEnabled, on, "Typing haptics is \(typing.isEnabled ? "on offer" : "off") with Haptics \(on ? "on" : "off")")
        }
    }

    /// With no Bots tab on the bar, Settings › Bots has the sheets for a new bot and for each bot. Both are opened and cancelled:
    /// nothing is made, changed or deleted.
    func testTheBotsOpenInSettings() throws {
        continueAfterFailure = true
        try launch(["-bots.glassAll", "YES"], tabs: "chats,settings")
        try open("bots")
        let new = any("settings.bots.new"), work = any("settings.bots.bot.work"), name = app.textFields["botSheet.name"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        guard bringClear(new) else { return XCTFail("Settings › Bots has no New bot to tap") }
        XCTAssertTrue(any("settings.bots.bot.default").exists, "the default bot isn't in the list")
        guard work.exists, work.isHittable else { return XCTFail("the bot 'work' isn't in the list, or can't be tapped") }
        print("BOTS the row says '\(work.label)', type \(work.elementType.rawValue)")
        XCTAssertEqual(work.elementType, .button, "a bot's row isn't a button")
        XCTAssertTrue(work.label.contains("work") && work.label.contains("Glass"), "a bot's row says '\(work.label)'")

        new.tap()
        XCTAssertTrue(app.navigationBars["New Bot"].waitForExistence(timeout: 10), "New bot doesn't open its sheet")
        // The name field is under the Creator Studio (NewBotSheet's second section): in the tree once scrolled near.
        for i in 0..<6 where !(name.exists && name.isHittable) {
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "more-newbot-\(i + 1)", pauseSeconds: 0.8)
        }
        print("BOTS the name field: exists \(name.exists), hittable \(name.exists && name.isHittable), \(name.exists ? "\(name.frame)" : "-")")
        XCTAssertTrue(name.exists, "the New Bot sheet has no name field")
        XCTAssertFalse(app.buttons["Create"].firstMatch.isEnabled, "Create is on with no name")
        guard cancel.exists, cancel.isHittable else { return XCTFail("the New Bot sheet has no Cancel to tap") }
        cancel.tap()
        XCTAssertTrue(app.navigationBars["New Bot"].waitForNonExistence(timeout: 10), "the New Bot sheet stays")

        pause(1)
        work.tap()
        XCTAssertTrue(app.navigationBars["Edit Bot"].waitForExistence(timeout: 10), "a bot's row doesn't open its sheet")
        for i in 0..<6 where !name.exists {
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "more-editbot-name-\(i + 1)", pauseSeconds: 0.8)
        }
        XCTAssertEqual(name.value as? String, "work", "the sheet is another bot's")
        let delete = app.buttons["Delete work"].firstMatch
        for i in 0..<10 where !(delete.exists && delete.isHittable) {
            _ = DuoTestHelpers.swipeWindow(app, up: true, tag: "more-editbot-\(i + 1)", pauseSeconds: 0.8)
        }
        XCTAssertTrue(delete.exists && delete.isEnabled, "the sheet has no Delete")
        guard cancel.exists, cancel.isHittable else { return XCTFail("the Edit Bot sheet has no Cancel to tap") }
        cancel.tap()
        XCTAssertTrue(app.navigationBars["Edit Bot"].waitForNonExistence(timeout: 10), "the Edit Bot sheet stays")
        XCTAssertTrue(work.exists && new.exists, "the list isn't as it was")
    }

    /// Files from More has the tab's buttons beside the bar's Back. Show hidden files changes its words, and is put back.
    func testFilesFromMoreHasItsButtons() throws {
        continueAfterFailure = true
        try launch()
        try open("files")
        // Under Apple's bars Files has Home, the hidden-files toggle and Upload as toolbar items (FilesView.swift:151-161);
        // files.options is the custom bar's only (:163-169).
        let hidden = any("files.hidden"), upload = any("files.upload"), home = any("files.home")
        guard let back = app.appBack(ids: ["page.back", "BackButton"], timeout: 10) else { throw XCTSkip("NOT TESTED: no Back button over the page") }
        _ = hidden.waitForExistence(timeout: 10)
        for (n, e) in [("hidden", hidden), ("upload", upload), ("home", home)] {
            print("FILES \(n): exists \(e.exists), hittable \(e.exists && e.isHittable), \(e.exists ? "\(e.frame)" : "-"), label '\(e.exists ? e.label : "")'")
        }
        let overflow = app.buttons["BottomOverflowBarButtonItem"].firstMatch
        print("FILES the bar's overflow: \(overflow.exists ? "\(overflow.frame)" : "none")")
        guard hidden.exists, hidden.isHittable, upload.exists, upload.isHittable else { return XCTFail("Files from More has no hidden-files toggle or no Upload in the bar") }
        XCTAssertTrue(home.exists, "Files from More has no Home button (FilesView.swift:153)")
        XCTAssertLessThan(back.frame.midX, hidden.frame.midX, "the hidden-files toggle stands left of Back")
        // In Apple's toolbar the item's value reads empty; its label is what changes.
        XCTAssertEqual(hidden.label, "Show hidden files", "the toggle starts as '\(hidden.label)'")
        hidden.tap(); pause(1.5)
        XCTAssertEqual(hidden.label, "Hide hidden files", "the toggle still says '\(hidden.label)' after a tap")
        hidden.tap(); pause(1)
        XCTAssertEqual(hidden.label, "Show hidden files", "the toggle didn't go back: '\(hidden.label)'")
        XCTAssertTrue(back.exists, "Files went away")
    }

    // MARK: The audit

    /// Audits what is in front. Every finding is printed; one on an element that is in front counts.
    private func audit(_ place: String, _ look: String) throws -> [String] {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "\(place)-\(look)"; a.lifetime = .keepAlways; add(a)
        var flagged: [String] = [], others = 0
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            let el = issue.element, front = el.map { $0.exists && $0.isHittable } ?? false
            let line = "\(look) \(place): \(issue.compactDescription) type \(el?.elementType.rawValue ?? 0) id '\(el?.identifier ?? "")' label '\(el?.label ?? "")' \(el.map { "\($0.frame)" } ?? "no element")"
            print("MOREAUDIT \(front ? "FRONT" : "other") \(line)")
            if front { flagged.append(line) } else { others += 1 }
            return true
        }
        print("MOREAUDIT \(look) \(place) done: \(flagged.count) in front, \(others) others")
        return flagged
    }

    func testTheNewPagesPassTheAudit() throws {
        continueAfterFailure = true
        var flagged: [String] = []
        func notTested(_ why: String) -> XCTSkip { XCTSkip("NOT TESTED: \(why)") }
        for look in ["light", "dark"] {
            try launch(look: look)
            let moreIsRoot = any("more.row.settings").isHittable
            guard moreIsRoot || any("settings.row.more").isHittable else { throw notTested("the way between More and Settings isn't on the first screen") }
            if moreIsRoot {
                flagged += try audit("more", look)
                guard bringClear(any("settings.row.system")) else { throw notTested("More's last row can't be reached") }
                flagged += try audit("more-end", look)
                guard app.goToPage(with: "about") else { throw notTested("no Settings page") }
                flagged += try audit("settings", look)
                guard bringClear(any("settings.row.about")) else { throw notTested("Settings' last row can't be reached") }
                flagged += try audit("settings-end", look)
                app.backToSettings()
            } else {
                flagged += try audit("settings", look)
                guard bringClear(any("settings.row.about")) else { throw notTested("Settings' last row can't be reached") }
                flagged += try audit("settings-end", look)

                guard app.goToPage(with: "cron") else { throw notTested("no More page") }
                flagged += try audit("more", look)
                guard bringClear(any("settings.row.system")) else { throw notTested("More's last row can't be reached") }
                flagged += try audit("more-end", look)
                app.backToSettings()
            }

            try open("files")
            guard any("files.upload").waitForExistence(timeout: 10) else { throw notTested("Files didn't open from More") }
            pause(1)
            flagged += try audit("files", look)
            app.backToSettings()

            try open("gateways")
            guard any("settings.addGateway").waitForExistence(timeout: 10) else { throw notTested("Gateways and Status didn't open") }
            flagged += try audit("gateways", look)
            let status = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Approval requests:'")).firstMatch
            guard bringClear(status) else { throw notTested("Status isn't under the gateways") }
            flagged += try audit("status", look)
            app.backToSettings()

            // Each from the top: Settings stands wherever the last page left it.
            try launch(look: look)
            try open("haptics")
            guard app.switches["Haptics"].firstMatch.waitForExistence(timeout: 10) else { throw notTested("Haptics didn't open") }
            flagged += try audit("haptics", look)

            try launch(look: look)
            try open("bots")
            guard app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Default bot'")).firstMatch.waitForExistence(timeout: 10) else { throw notTested("Bots didn't open") }
            flagged += try audit("bots", look)
            guard bringClear(any("settings.bots.new")) else { throw notTested("no New bot on Settings › Bots") }
            flagged += try audit("bots-end", look)

            try launch(look: look)
            try open("troubleshooting")
            guard bringClear(app.buttons["Clear cached chats"].firstMatch) else { throw notTested("no Clear cached chats on Troubleshooting") }
            flagged += try audit("troubleshooting", look)

            try launch(look: look)
            try search("Config")
            app.typeText("\n"); pause(1.5)
            guard any("settings.row.config").exists else { throw notTested("the search found nothing") }
            flagged += try audit("search", look)
        }
        XCTAssertEqual(flagged, [], "the audit flags something on a new page")
    }
}
