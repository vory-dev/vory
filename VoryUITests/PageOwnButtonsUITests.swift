import XCTest

/// #426: under the phone's morph bar a few pages left their own toolbar control out, on the
/// understanding that the bar draws it. The bar draws a page's actions only where the page is a
/// tab's root, so opened from Settings (or in a sheet) they had none: Settings › Projects said
/// "Tap + to make one" with no + on the page, API Keys & Environment could not add a variable,
/// the Board pushed from Settings had no New Task, and Sessions no Options. The Scheduled Tasks
/// tab's + asked a page that was not there and did nothing; it went, and came back with its form (#428).
///
/// #428: every page of Settings and of More that can make something has its + at the top, "Add …" to VoiceOver: Gateways
/// and Scheduled Tasks join API Keys, Projects and the Board. Scheduled Tasks' + makes a task through its new form, and
/// a gateway that answers a create as a route it doesn't know loses the + (run with MOCK_NO_CRON_CREATE=404 and
/// HERMES_E2E_ARGS=no-cron-create).
///
/// On the iPad (no morph bar) the pages are as they were; `testPagesOpenedFromSettings…` runs
/// there as well, for a still. Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set.
@MainActor
final class PageOwnButtonsUITests: XCTestCase {
    private var app: XCUIApplication!

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    private func launch(url: String, token: String, tab: String) {
        let args = ["-companionPromptShown", "YES", "-launchTab", tab, "-colorSchemePreference", "light",
                    "-tabLayout", "chats,projects,cron,settings", "-tabLayout.homeFirstApplied", "YES"]
        if let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"], !bundle.isEmpty {
            app = XCUIApplication(bundleIdentifier: bundle)
            app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop"] + args
        } else {
            app = XCUIApplication()
            app.launchArguments = args
        }
        app.launch()
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            let d = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: d.appendingPathComponent("\(name).png"))
        }
    }
    /// A button in a navigation bar (the page's own), by its label.
    private func barButton(_ label: String) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
    private var wide: Bool { app.windows.firstMatch.frame.width > 700 }

    /// A pushed page's own control: under the phone's morph bar the bar draws it beside its Back, by its id
    /// (#435); elsewhere (a wide window) it is in the page's own navigation bar, by its label.
    private func control(_ id: String, _ label: String) -> XCUIElement {
        let inBar = any(id)
        return inBar.waitForExistence(timeout: 5) ? inBar : barButton(label)
    }

    /// Under the morph bar or stock nav bar: the control is in the bar's band, after Back, and passes the audit.
    private func checkBar(_ id: String, _ label: String, page: String) throws {
        if app.sideStrip() != nil {
            throw XCTSkip("NOT TESTED: \(page): side strip layout puts pushed controls in the vertical strip")
        }
        let winMidX = app.windows.firstMatch.frame.midX
        let navLeadingBack: XCUIElement? = app.hasStockBars
            ? app.navigationBars.buttons.allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.minY < 120 && $0.frame.midX < winMidX
            })
            : nil
        guard let back = app.appBack(ids: ["page.back", "BackButton"], timeout: 5) ?? navLeadingBack else {
            print("NOT TESTED \(page): no Back button in bar")
            XCTFail("NOT TESTED: \(page): no top bar Back button found (wide=\(wide), stockBars=\(app.hasStockBars))")
            return
        }
        let isMorph = back.identifier == "page.back"
        let c = any(id)
        let target = c.exists ? c : barButton(label)
        XCTAssertTrue(target.exists && target.isHittable && target.frame.minY < 120, "\(page): \(label) is not hittable in the top bar: \(target.frame)")
        XCTAssertLessThan(back.frame.midX, target.frame.midX, "\(page): \(label) comes before Back")
        if isMorph {
            XCTAssertFalse(barButton(label).exists && barButton(label).isHittable, "\(page): \(label) is in the page's own bar as well")
        } else {
            let topControls = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", id, label))
                .allElementsBoundByIndex
                .filter { $0.exists && $0.isHittable && !$0.frame.isEmpty && $0.frame.minY < 120 }
            let uniqueControls = topControls.reduce(into: [CGRect]()) { acc, b in
                if !acc.contains(where: { abs($0.minX - b.frame.minX) <= 2 && abs($0.minY - b.frame.minY) <= 2 }) {
                    acc.append(b.frame)
                }
            }
            XCTAssertEqual(uniqueControls.count, 1, "\(page): expected exactly one \(label) in stock top bar, found \(uniqueControls.count) (\(uniqueControls))")
            XCTAssertTrue(barButton(label).exists && barButton(label).isHittable, "\(page): \(label) must live in the stock navigation bar")
            XCTAssertFalse(any("morph.bar").exists, "\(page): custom morph.bar must not appear under stock bars")
            XCTAssertLessThan(back.frame.minY, 120, "\(page): stock Back is not in the top bar: \(back.frame)")
            XCTAssertFalse(any("page.back").exists, "\(page): custom page.back must not appear under stock bars")
        }
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            print("PAGE-AUDIT \(page) '\(issue.compactDescription)' label '\(issue.element?.label ?? "")' id '\(issue.element?.identifier ?? "")'")
            return (issue.element?.frame.minY ?? 1000) > 120
        }
    }

    /// One drag on Settings in window coordinates, the finger up the window's middle (`up`, toward the list's end) or down
    /// it, held at its end so the list doesn't fling. `app.swipeUp` didn't move the list on the open Duo, so a row below the
    /// first screen was never built.
    private func drag(up: Bool) {
        let w = app.windows.firstMatch
        let (from, to) = up ? (0.75, 0.3) : (0.3, 0.75)
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Settings' or More's row `id`, scrolled to and opened.
    private func openSettingsRow(_ id: String) {
        XCTAssertTrue(app.waitForSettingsRoot(timeout: 20), "no Settings rows")
        if id == "gateways" {
            guard let gw = app.gatewaysRow(timeout: 10) else { XCTFail("no Gateways row"); return }
            gw.tap(); pause(1.5)
            return
        }
        let row = any("settings.row.\(id)")
        XCTAssertTrue(app.goToPage(with: id), "no More page for \(id)")
        // Clear of the tab bar: a row behind it reads as hittable, and the tap goes to the bar.
        let limit = app.windows.firstMatch.frame.maxY - 150
        for _ in 0..<12 where !(row.exists && row.isHittable && row.frame.maxY < limit) { drag(up: true); pause(0.5) }
        XCTAssertTrue(row.exists && row.isHittable, "no \(id) row")
        row.tap(); pause(1.5)
    }

    /// Back to Settings' or More's root.
    private func back() {
        app.backToSettings()
        for _ in 0..<10 where !((any("settings.row.gateways").exists && any("settings.row.gateways").isHittable) || (any("more.row.gateways").exists && any("more.row.gateways").isHittable)) { drag(up: false); pause(0.3) }
    }

    /// The four pages opened from Settings and from More each have their own control, and it does what it says.
    func testPagesOpenedFromSettingsKeepTheirOwnButtons() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        continueAfterFailure = true
        launch(url: url, token: token, tab: "settings")
        let device = wide ? "ipad" : "iphone"

        // Settings › More › Projects: its own +, which opens New Project (#426's screen).
        openSettingsRow("projects")
        let plus = control("projects.new", "Add project")
        XCTAssertTrue(plus.waitForExistence(timeout: 10) && plus.isHittable, "More › Projects has no +")
        shot("426-\(device)-settings-projects")
        try checkBar("projects.new", "Add project", page: "Projects")
        if plus.exists {
            plus.tap()
            XCTAssertTrue(app.navigationBars["New Project"].waitForExistence(timeout: 5), "the + did not open New Project")
            app.buttons["Cancel"].firstMatch.tap(); pause(1)
        }
        back()

        // Settings › API Keys & Environment: its own Add, which asks for the variable.
        openSettingsRow("env")
        let add = control("env.add", "Add variable")
        XCTAssertTrue(add.waitForExistence(timeout: 10) && add.isHittable, "API Keys & Environment has no Add")
        shot("426-\(device)-settings-env")
        try checkBar("env.add", "Add variable", page: "API Keys")
        if add.exists {
            add.tap()
            XCTAssertTrue(app.alerts["Add variable"].waitForExistence(timeout: 5), "Add did not ask for a variable")
            app.alerts.buttons["Cancel"].firstMatch.tap(); pause(1)
        }
        back()

        // Settings › More › Board: its own New Task (the mock has the kanban plugin).
        openSettingsRow("kanban")
        let newTask = control("board.new", "Add task")
        XCTAssertTrue(newTask.waitForExistence(timeout: 10) && newTask.isHittable, "the Board from Settings has no New Task")
        shot("426-\(device)-settings-board")
        try checkBar("board.new", "Add task", page: "Board")
        if newTask.exists {
            newTask.tap()
            XCTAssertTrue(app.navigationBars["New Task"].waitForExistence(timeout: 5), "New Task did not open its sheet")
            app.buttons["Cancel"].firstMatch.tap(); pause(1)
        }
        back()

        // Settings › More › Sessions: its own Options, with Advanced in it.
        openSettingsRow("sessions")
        let options = control("sessions.options", "Options")
        XCTAssertTrue(options.waitForExistence(timeout: 10) && options.isHittable, "Sessions from Settings has no Options")
        shot("426-\(device)-settings-sessions")
        try checkBar("sessions.options", "Options", page: "Sessions")
        if options.exists {
            options.tap()
            XCTAssertTrue(app.buttons["Advanced"].waitForExistence(timeout: 5), "Options has no Advanced")
            shot("426-\(device)-settings-sessions-options")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap(); pause(1)
        }
        back()
    }

    /// The Projects tab's + (the bar's) opens one New Project, on that tab, with Settings › More ›
    /// Projects open on the Settings tab; and the Scheduled Tasks tab's + opens its form (#428).
    func testTheProjectsTabsPlusOpensOneSheetAndScheduledTasksHasItsOwn() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "settings")
        try app.requireMorphBar(allowStock: true)
        openSettingsRow("projects")
        XCTAssertTrue(control("projects.new", "Add project").waitForExistence(timeout: 10), "More › Projects has no +")

        // The Projects tab: the bar's +, one sheet.
        try XCTUnwrap(app.appTab("projects", title: "Projects", timeout: 10), "no Projects tab").tap(); pause(1.5)
        let barPlus = any("projects.new")
        XCTAssertTrue(barPlus.waitForExistence(timeout: 10) && barPlus.isHittable, "the Projects tab has no + in the bar")
        barPlus.tap()
        XCTAssertTrue(app.navigationBars["New Project"].waitForExistence(timeout: 5), "the bar's + did not open New Project")
        pause(1)
        XCTAssertEqual(app.navigationBars.matching(identifier: "New Project").count, 1, "more than one New Project")
        shot("426-projects-tab-sheet")
        app.buttons["Cancel"].firstMatch.tap(); pause(1.5)
        // Settings' copy of the page did not answer the bar too: no New Project waiting there.
        try XCTUnwrap(app.appTab("settings", title: "Settings", timeout: 10), "no Settings tab").tap(); pause(2)
        XCTAssertFalse(app.navigationBars["New Project"].exists, "More › Projects opened a New Project for the Projects tab's +")
        shot("426-settings-after-projects-tab-plus")

        // Scheduled Tasks: the bar's + opens the new-task form, once (#428).
        try XCTUnwrap(app.appTab("cron", title: "Tasks", timeout: 10), "no Tasks tab").tap(); pause(2)
        shot("428-scheduled-tasks-tab")
        let cronPlus = any("cron.add")
        XCTAssertTrue(cronPlus.waitForExistence(timeout: 10) && cronPlus.isHittable, "the Scheduled Tasks tab has no +")
        XCTAssertEqual(cronPlus.label, "Add scheduled task")
        cronPlus.tap()
        XCTAssertTrue(app.navigationBars["New Task"].waitForExistence(timeout: 5), "the tab's + did not open the new-task form")
        XCTAssertEqual(app.navigationBars.matching(identifier: "New Task").count, 1, "more than one new-task form")
        app.buttons["Cancel"].firstMatch.tap(); pause(1)
    }

    /// #428: Gateways and Scheduled Tasks, opened from Settings and from More, each have their + at the top, read "Add …",
    /// pass the audit in the bar's band, and open their form; Scheduled Tasks' makes a task that the list then shows.
    func testSettingsPagesThatMakeSomethingHaveTheirPlus() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        if (ProcessInfo.processInfo.environment["HERMES_E2E_ARGS"] ?? "").contains("no-cron-create") { throw XCTSkip("NOT TESTED: the refusing mock") }
        launch(url: url, token: token, tab: "settings")
        let device = wide ? "ipad" : "iphone"

        openSettingsRow("gateways")
        let addGateway = control("gateways.add", "Add gateway")
        XCTAssertTrue(addGateway.waitForExistence(timeout: 10), "Settings › Gateways has no +")
        XCTAssertEqual(addGateway.label, "Add gateway")
        try checkBar("gateways.add", "Add gateway", page: "Gateways")
        addGateway.tap()
        XCTAssertTrue(app.navigationBars["Add Gateway"].waitForExistence(timeout: 5), "Add gateway did not open the gateway form")
        shot("428-\(device)-gateway-new")
        app.buttons["Cancel"].firstMatch.tap(); pause(1.5)
        back()

        openSettingsRow("cron")
        let addTask = control("cron.add", "Add scheduled task")
        XCTAssertTrue(addTask.waitForExistence(timeout: 10), "More › Scheduled Tasks has no +")
        XCTAssertEqual(addTask.label, "Add scheduled task")
        try checkBar("cron.add", "Add scheduled task", page: "Scheduled Tasks")
        addTask.tap()
        XCTAssertTrue(app.navigationBars["New Task"].waitForExistence(timeout: 5), "Add scheduled task did not open its form")
        let name = any("cron.new.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        // The form is a new screen: all of it passes the audit, before the keyboard is up. On the iPad the dimmed page
        // behind the form sheet shows as text with no element and no frame; the existing Add Gateway sheet shows the
        // same, so only that one is let through there.
        pause(1)
        shot("428-\(device)-cron-form-audit")
        let wideSheet = wide
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .elementDetection]) { issue in
            print("PAGE-AUDIT New Task (scheduled) '\(issue.compactDescription)' label '\(issue.element?.label ?? "")' id '\(issue.element?.identifier ?? "")' frame \(issue.element?.frame ?? .zero)")
            return wideSheet && issue.auditType == .elementDetection && issue.element == nil
        }
        name.tap(); name.typeText("Nightly disk check")
        let prompt = any("cron.new.prompt")
        prompt.tap(); prompt.typeText("Check the disk use on the log host.")
        shot("428-\(device)-cron-new")
        let add = any("cron.new.add")
        XCTAssertTrue(add.isEnabled, "Add stays off with a schedule and a prompt")
        add.tap()
        XCTAssertTrue(app.staticTexts["Nightly disk check"].waitForExistence(timeout: 10), "the new task is not in the list")
        shot("428-\(device)-cron-made")
        back()
    }

    /// #428: a gateway that answers a create as a route it doesn't know (an older Hermes; the mock with
    /// MOCK_NO_CRON_CREATE=404) says so once, in plain words, and has no + from then on.
    func testAGatewayThatCantMakeTasksLosesItsPlus() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        guard (ProcessInfo.processInfo.environment["HERMES_E2E_ARGS"] ?? "").contains("no-cron-create") else { throw XCTSkip("NOT TESTED: needs the refusing mock") }
        launch(url: url, token: token, tab: "settings")
        openSettingsRow("cron")
        let addTask = control("cron.add", "Add scheduled task")
        XCTAssertTrue(addTask.waitForExistence(timeout: 10), "no + before the gateway has said anything")
        addTask.tap()
        let prompt = any("cron.new.prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5)); prompt.tap(); prompt.typeText("Anything.")
        any("cron.new.add").tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "no alert for the refusal")
        let words = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "can\u{2019}t create scheduled tasks from Vory")).firstMatch
        XCTAssertTrue(words.exists, "the refusal isn't in plain words")
        shot("428-cron-refused")
        alert.buttons["OK"].tap(); pause(1.5)
        XCTAssertFalse(app.navigationBars["New Task"].exists, "the form stays open after the refusal")
        XCTAssertFalse(any("cron.add").exists, "the + is still there after the gateway refused")
        XCTAssertFalse(barButton("Add scheduled task").exists, "the page's own + is still there")
        // And still gone the next time the page opens.
        back()
        openSettingsRow("cron"); pause(1)
        XCTAssertFalse(any("cron.add").exists, "the + came back")

        // Nor on the Tasks tab, whose + stands in the tab's own bar. The page still open under More shows the same rows, so
        // the tab has to be the selected one and a row in reach before a missing + says anything.
        guard let tasks = app.appTab("cron", title: "Tasks") else { return XCTFail("NOT TESTED: no Tasks tab to go to") }
        tasks.tap()
        let job = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekly dependency audit"))
        let end = Date().addingTimeInterval(15)
        var there = false
        while !there, Date() < end {
            pause(0.5)
            there = app.appTab("cron", title: "Tasks", timeout: 1)?.isSelected == true && job.allElementsBoundByIndex.contains { $0.isHittable }
        }
        guard there else { return XCTFail("NOT TESTED: the Tasks tab isn't in front with its list") }
        pause(1.5)
        shot("428-tasks-tab-refused")
        let compose = app.buttons.matching(identifier: "chats.new").allElementsBoundByIndex.contains { $0.isHittable }
        print("NOCRON Tasks tab in front with its list | plus \(any("cron.add").exists ? "there" : "gone") compose \(compose ? "there" : "gone")")
        XCTAssertFalse(any("cron.add").exists, "the Tasks tab still has a + after the gateway refused")
        XCTAssertFalse(barButton("Add scheduled task").exists, "the Tasks tab's bar still has a + after the gateway refused")
        XCTAssertTrue(compose, "Compose is gone from the Tasks tab along with the +")
    }

    /// Chats › Filters › Manage projects…: the sheet's page has its own +.
    func testManageProjectsSheetHasItsPlus() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "chats")
        // Read the bar first, so a slow system tab bar isn't taken for the phone's.
        let bar = app.barRead(timeout: 15)
        print("BARFRAME PageOwnButtons manage-projects \(bar.readout)")
        var isStrip = false
        if case .strip = bar { isStrip = true }
        if wide || isStrip || app.tabBars.firstMatch.exists || app.hasStockBars {
            // Sort and filters stand in one View menu (chats.view) at the page's top right: on a wide window, under the
            // system's tab bar, and on the closed Duo, whose side strip carries no Filters of its own.
            let view = any("chats.view")
            XCTAssertTrue(view.waitForExistence(timeout: 20), "no View menu on Chats")
            pause(2)
            view.tap(); pause(1)
        }
        let filters = any("chats.filters")
        XCTAssertTrue(filters.waitForExistence(timeout: wide ? 5 : 20), "no Filters on Chats")
        pause(wide ? 0.5 : 2)
        filters.tap()
        let manage = app.buttons["Manage projects…"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5), "no Manage projects in Filters")
        manage.tap(); pause(1.5)
        let plus = barButton("Add project")
        XCTAssertTrue(plus.waitForExistence(timeout: 10) && plus.isHittable, "Manage projects has no +")
        shot("426-manage-projects")
        if plus.exists {
            plus.tap()
            XCTAssertTrue(app.navigationBars["New Project"].waitForExistence(timeout: 5), "the + did not open New Project")
            app.buttons["Cancel"].firstMatch.tap(); pause(1)
        }
        app.buttons["Done"].firstMatch.tap()
    }

    /// #435 with one board (the mock's MOCK_ONE_BOARD=1, named "one-board" in HERMES_E2E_ARGS): the Board pushed from
    /// Settings has no picker and no bar of its own, so the morph bar draws its options and New Task beside its Back.
    func testTheBoardWithOneBoardHasItsControlsInTheBar() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        guard (ProcessInfo.processInfo.environment["HERMES_E2E_ARGS"] ?? "").contains("one-board") else { throw XCTSkip("NOT TESTED: the mock is not in its one-board mode") }
        launch(url: url, token: token, tab: "settings")
        try app.requireMorphBar(allowStock: true)
        openSettingsRow("kanban")
        let newTask = any("board.new"), options = any("board.options")
        XCTAssertTrue(newTask.waitForExistence(timeout: 10) && newTask.isHittable, "no New Task in the bar")
        XCTAssertTrue(options.exists && options.isHittable, "no Board options in the bar")
        // One board, so no board picker (KanbanView.swift:230): a second board would add "Choose a board". The page's
        // title is the chosen board's name only once the gateway's list of boards is read (KanbanView.swift:47; "Board"
        // before), and an empty list shows no picker either: so the board's name first, then the picker's absence.
        let named = NSPredicate(format: "label == 'Default' OR identifier == 'Default'")
        func titled() -> Bool {
            app.navigationBars.matching(named).firstMatch.exists || app.navigationBars.staticTexts["Default"].exists
                || (any("morph.title").exists && any("morph.title").label == "Default")
        }
        let until = Date().addingTimeInterval(15)
        while !titled() && Date() < until { pause(0.5) }
        XCTAssertTrue(titled(), "the Board's title never read the mock's board name, so its list of boards wasn't shown read")
        XCTAssertFalse(app.buttons["Choose a board"].firstMatch.exists, "the board picker shows with one board")
        shot("435-iphone-settings-board-one")
        try checkBar("board.new", "Add task", page: "Board, one board")
        XCTAssertLessThan(options.frame.midX, newTask.frame.midX, "Board options comes after New Task")
        newTask.tap()
        XCTAssertTrue(app.navigationBars["New Task"].waitForExistence(timeout: 5), "New Task did not open its sheet")
        app.buttons["Cancel"].firstMatch.tap(); pause(1)
        options.tap()
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5), "Board options has no Refresh")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap(); pause(1)
    }
}
