import XCTest

/// The closed foldable's side strip, page by page: where each page's Back and its own controls stand against the strip,
/// with a still of every Settings page. Every Settings row one level down, a chat, and every tab's root (four tabs at a
/// time, the phone's most). The demo; it taps only Settings rows, tabs, the demo chat and Back, and scrolls with swipes
/// and held drags. One line per page
/// ("STRIP <page> back <who>:<where> actions <who> <id>:<where>,..."), then the pushed pages whose Back or controls stand
/// in the page: attachments, and printed. Skips unless the window has the closed foldable's side strip.
@MainActor
final class StripCrawlUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Where the side strip starts, in window points: the window's trailing edge less the trailing safe area.
    private var edge: CGFloat = 0
    private var lines: [String] = []
    private var inPage: [String] = []

    private let tabTitleByID: [String: String] = [
        "chats": "Chats", "dashboard": "Home", "bots": "Bots", "settings": "More",
        "files": "Files", "sessions": "Sessions", "cron": "Tasks", "kanban": "Board",
        "approvals": "Approvals", "system": "System", "projects": "Projects", "status": "Status",
    ]
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tabControl(_ id: String) -> XCUIElement {
        let title = tabTitleByID[id] ?? id
        if let found = app.appTab(id, title: title, timeout: 0.5) { return found }
        return app.tabBars.buttons[title].firstMatch
    }

    private func launch(tabs: [String]) throws {
        let e = ProcessInfo.processInfo.environment
        let look = e["HERMES_E2E_LOOK"] == "dark" ? "dark" : "light"
        app = XCUIApplication(bundleIdentifier: e["HERMES_E2E_BUNDLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "com.vorantx.vory.demo")
        let joined = tabs.joined(separator: ",")
        app.launchArguments = ["-vory-demo", "-companionPromptShown", "YES", "-launchTab", "settings", "-colorSchemePreference", look,
                               "-restore.openChat", "none", "-vory-geometry-probe",
                               "-tabLayout", joined, "-tabLayout.duo", joined, "-tabLayout.homeFirstApplied", "YES"]
        app.launch()
        let probe = any("geometry.window")
        XCTAssertTrue(probe.waitForExistence(timeout: 30), "no geometry probe")
        let text = probe.label.isEmpty ? ((probe.value as? String) ?? "") : probe.label
        guard let m = text.firstMatch(of: /safe t\d+ l\d+ b\d+ r(\d+)/), let strip = Double(m.1), strip >= 60 else {
            throw XCTSkip("NOT TESTED: not the closed foldable's side strip: \(text)")
        }
        edge = app.windows.firstMatch.frame.maxX - CGFloat(strip)
    }

    /// Where a control stands: in the strip, in the page, or not there.
    private func place(_ e: XCUIElement) -> String {
        guard e.exists, !e.frame.isEmpty else { return "none" }
        return e.frame.minX >= edge - 1 ? "strip" : "page"
    }

    /// The system's Back on the page in front, if it shows one.
    private var systemBack: XCUIElement {
        let byID = app.navigationBars.buttons["BackButton"].firstMatch
        return byID.exists ? byID : app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch
    }
    /// The top bar's Back: a pushed page's, or a chat's.
    private var barBack: XCUIElement { any("page.back").exists ? any("page.back") : any("chat.back") }

    /// The page in front: its Back (the system's or the top bar's) and every other control in the system's bar and the
    /// top bar. `judged`: a pushed page, whose Back and controls belong in the strip on the closed foldable.
    private func record(_ page: String, judged: Bool) {
        let sys = systemBack, bar = barBack
        let back = sys.exists ? "system:\(place(sys))" : (bar.exists ? "bar:\(place(bar))" : "none")
        var acts: [String] = []
        for b in app.navigationBars.buttons.allElementsBoundByIndex where b.exists && b.identifier != "BackButton" && b.label != "Back" {
            acts.append("system \(b.identifier.isEmpty ? b.label : b.identifier):\(place(b))")
        }
        let header = any("morph.bar").exists ? any("morph.bar") : any("chat.header")
        if header.exists {
            for b in header.buttons.allElementsBoundByIndex where b.exists && b.identifier != "page.back" && b.identifier != "chat.back" {
                acts.append("bar \(b.identifier.isEmpty ? b.label : b.identifier):\(place(b))")
            }
        }
        let line = "STRIP \(page) back \(back) actions \(acts.isEmpty ? "none" : acts.joined(separator: ","))"
        print(line)
        lines.append(line)
        if judged, back.hasSuffix(":page") || acts.contains(where: { $0.hasSuffix(":page") }) { inPage.append(page) }
    }

    private func still(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Back to the page under, by whichever Back the page shows; false if it shows none.
    private func goBack() -> Bool {
        for b in [systemBack, barBack] where b.exists && b.isHittable {
            b.tap()
            pause(1)
            return true
        }
        return false
    }

    private func toTop() { for _ in 0..<4 { app.swipeDown(velocity: .fast) } }

    /// Settings / More rows by their identifiers, top to bottom.
    private func settingsRows() -> [String] {
        var seen: [String] = []
        for _ in 0..<12 {
            let before = seen.count
            let rows = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'settings.row.' OR identifier BEGINSWITH 'more.row.'"))
                .allElementsBoundByIndex
            for r in rows where r.exists && !seen.contains(r.identifier) { seen.append(r.identifier) }
            if seen.count == before { break }
            app.swipeUp(velocity: .slow)
            pause(0.6)
        }
        toTop()
        return seen
    }

    /// A drag on the page by a set length, held at its end so the list doesn't coast on: up (negative) shows rows further
    /// down. It starts in the middle of the page, clear of every edge and of the strip.
    private func drag(by dy: CGFloat) {
        let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.4)
        pause(0.4)
    }

    /// Brings a Settings row into the band where a tap reaches it, below the top bar's rows and above the foot, and taps
    /// it. A swipe moved the list about 500 points, enough to carry a row from below the foot to under the top bar, where
    /// the tap scrolled the list to its top and opened nothing; a held drag moves it by the distance asked. A row that
    /// stops moving (the list's end) is taken where it is, if it's below the top bar.
    private func open(_ id: String) -> Bool {
        let row = any(id), win = app.windows.firstMatch.frame
        let top = win.minY + 170, bottom = win.maxY - 120, middle = (top + bottom) / 2
        var last = CGFloat.nan
        for _ in 0..<24 {
            guard row.exists else { drag(by: -300); continue }
            let f = row.frame
            if f.minY >= top, f.maxY <= bottom || abs(f.midY - last) < 1, row.isHittable { break }
            last = f.midY
            drag(by: max(-300, min(300, middle - f.midY)))
        }
        // A row never found is a VOID, not a failure: its frame is read only once it's there.
        guard row.exists else {
            print("STRIP-TAP \(id) not found after the drags, band \(Int(top)) to \(Int(bottom))")
            return false
        }
        let f = row.frame
        print("STRIP-TAP \(id) at x \(Int(f.minX)) y \(Int(f.minY)) w \(Int(f.width)) h \(Int(f.height)), band \(Int(top)) to \(Int(bottom))")
        guard row.isHittable, f.minY >= top else { return false }
        row.tap()
        pause(1.5)
        return true
    }

    private func attach(_ text: String, _ name: String) {
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testEveryPageAgainstTheStrip() throws {
        continueAfterFailure = true
        let first = ["bots", "chats", "cron", "dashboard", "settings"]
        var voids: [String] = []

        // More (and its rows, including Settings): every row one level down, judged, with a still of each page.
        try launch(tabs: first)
        tabControl("settings").tap()
        pause(1)
        let rows = settingsRows()
        XCTAssertFalse(rows.isEmpty, "no More/Settings rows")
        for id in rows {
            let suffix = id.hasPrefix("settings.row.")
                ? String(id.dropFirst("settings.row.".count))
                : String(id.dropFirst("more.row.".count))
            let name = "settings." + suffix
            guard open(id) else {
                let msg = "STRIP \(name) VOID the row takes no tap"
                lines.append(msg)
                voids.append(msg)
                toTop()
                continue
            }
            record(name, judged: true)
            still("still-\(name)")
            if !goBack() {
                let msg = "STRIP \(name) VOID no Back; relaunched"
                lines.append(msg)
                voids.append(msg)
                try launch(tabs: first)
                tabControl("settings").tap()
                pause(1)
            }
            toTop()
        }

        // A chat: stock Back and More stand in the vertical side strip, matching Settings pages.
        tabControl("chats").tap()
        pause(1)
        let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (identifier BEGINSWITH 'chats.')",
                                                    "Packing list for the lake weekend")).firstMatch
        if chat.waitForExistence(timeout: 10), chat.isHittable {
            chat.tap()
            pause(1.5)
            record("chat", judged: true)
            still("still-chat")
            _ = goBack()
        } else {
            let msg = "STRIP chat VOID no demo chat row"
            lines.append(msg)
            voids.append(msg)
        }

        // Every tab's root, not judged: a root's own row is the top bar's, by design.
        for group in [["dashboard", "bots"], ["files", "sessions"], ["cron", "kanban"], ["approvals", "system"], ["projects", "status"]] {
            try launch(tabs: ["chats"] + group + ["settings"])
            for tab in group {
                let t = tabControl(tab)
                guard t.waitForExistence(timeout: 10), t.isHittable else {
                    let msg = "STRIP tab.\(tab) VOID no tab"
                    lines.append(msg)
                    voids.append(msg)
                    continue
                }
                t.tap()
                pause(1.5)
                record("tab.\(tab)", judged: false)
                still("still-tab.\(tab)")
            }
        }

        let summary = (lines + ["", "pushed pages with Back or controls in the page (\(inPage.count)): "
                                + (inPage.isEmpty ? "none" : inPage.joined(separator: ", "))]).joined(separator: "\n")
        print(summary)
        attach(summary, "strip-crawl-summary")
        XCTAssertTrue(inPage.isEmpty, "Pushed pages with Back or controls outside the side strip: \(inPage.joined(separator: ", "))")
        XCTAssertTrue(voids.isEmpty, "NOT TESTED: \(voids.count) crawl step(s) were VOID: \(voids.joined(separator: "; "))")
    }
}
