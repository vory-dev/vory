import XCTest

/// The accessibility audits for the Hermes compatibility fixes: each screen whose words or chrome changed, audited in the
/// state that shows the change, against the mock gateway in the state its group names. The gate's three types (plus
/// contrast in the Companion wizard's Credentials section). Every issue is printed ("AUDIT67 <device> <screen> <state>
/// NEW|old ..."), and a test fails only on an issue whose element is one of the elements the change touched or inside
/// one, read before the audit (an audit changes the text size and back). An issue with no element is printed and counted
/// as old: it can't be placed.
///
/// Skipped unless HERMES_E2E_URL is the mock, HERMES_E2E_BUNDLE is the demo copy, and HERMES_E2E_GROUP names the test's
/// group. The token groups read HERMES_E2E_TOKEN (or HERMES_E2E_OLD_TOKEN, the token a migrated gateway refuses); the
/// password groups read HERMES_E2E_USER and HERMES_E2E_PASSWORD, with the mock's password gate already on. Stills go to
/// HERMES_E2E_SHOTS when it is set.
@MainActor
final class Compat67AuditUITests: XCTestCase {
    private var app: XCUIApplication!
    private var base = ""
    private var bundle = ""
    private var flagged: [String] = []
    private let gate: XCUIAccessibilityAuditType = [.sufficientElementDescription, .hitRegion, .elementDetection]
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    // MARK: Setup

    private func need(_ group: String) throws {
        guard let url = env["HERMES_E2E_URL"], !url.isEmpty, let b = env["HERMES_E2E_BUNDLE"], b.hasSuffix(".demo"),
              env["HERMES_E2E_GROUP"] == group else {
            throw XCTSkip("NOT TESTED: needs the mock (HERMES_E2E_URL), the demo copy (HERMES_E2E_BUNDLE) and HERMES_E2E_GROUP=\(group)")
        }
        base = url; bundle = b
        continueAfterFailure = true
    }

    /// The demo copy on the mock with a session token, on the given tab, with any of the demo copy's own switches.
    private func launch(token: String, tab: String, extra: [String] = []) {
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", base, token, "Workshop", "-companionPromptShown", "YES", "-launchTab", tab,
                               "-colorSchemePreference", "light"] + extra
        app.launch()
    }

    /// A fresh demo copy signed in to the mock with a username and password, through the first screen and the form.
    private func launchSigningIn(extra: [String] = []) throws {
        guard let user = env["HERMES_E2E_USER"], let password = env["HERMES_E2E_PASSWORD"], !user.isEmpty, !password.isEmpty else {
            throw XCTSkip("NOT TESTED: needs HERMES_E2E_USER and HERMES_E2E_PASSWORD (the mock's password gate)")
        }
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-companionPromptShown", "YES", "-colorSchemePreference", "light"] + extra
        app.launch()
        try tap(app.buttons.matching(identifier: "onboarding.getStarted"), "no first screen", timeout: 30)
        try tap(app.buttons.matching(identifier: "onboarding.skip"), "no Skip")
        try tap(app.buttons.matching(identifier: "onboarding.addGateway"), "no Connect your gateway")
        let name = try XCTUnwrap(hittable(app.textFields.matching(identifier: "gateway.name")), "no form")
        name.tap(); name.typeText("Workshop")
        let address = try XCTUnwrap(hittable(app.textFields.matching(identifier: "gateway.url")), "no address field")
        address.tap(); address.typeText(base)
        try XCTUnwrap(scrolledTo(app.descendants(matching: .any).matching(identifier: "gateway.authMethod")), "no method picker").tap()
        try tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Username & password'")), "no password method", timeout: 5)
        let userField = try XCTUnwrap(scrolledTo(app.textFields.matching(identifier: "gateway.username")), "no username field")
        userField.tap(); userField.typeText(user)
        let secret = try XCTUnwrap(scrolledTo(app.secureTextFields.matching(identifier: "gateway.password")), "no password field")
        secret.tap(); secret.typeText(password)
        try XCTUnwrap(scrolledTo(app.buttons.matching(identifier: "gateway.test")), "no Test Connection").tap()
        let save = app.buttons["gateway.save"].firstMatch
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)], timeout: 40)
        save.tap()
        XCTAssertNotNil(hittable(app.buttons.matching(identifier: "chats.new"), timeout: 40), "the app did not open after Save")
    }

    // MARK: Helpers

    private var device: String { app.windows.firstMatch.frame.width > 700 ? "ipad" : "iphone" }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func labelled(_ format: String, _ args: CVarArg...) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: args))
    }

    /// The first match that can be tapped and isn't under the software keyboard or, while it is there, the floating tab
    /// bar: a row under the bar still reads as hittable, but a tap at its middle lands on the bar. An element other than
    /// the bar's own buttons is judged by its tap point: it counts only when its middle sits above the top of the bar's
    /// area, so a row that merely reaches under the bar can still be tapped. iOS's own "Save Password?" sheet, which comes
    /// up over the app when a form with a password goes away, is answered Not Now on the way, as RememberSignInUITests
    /// does.
    private func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let prompt = app.sheets.matching(NSPredicate(format: "label CONTAINS 'Save Password'")).firstMatch
            if prompt.exists, prompt.buttons["Not Now"].exists { prompt.buttons["Not Now"].tap() }
            let keyboard = app.keyboards.firstMatch
            let covered = keyboard.exists ? keyboard.frame : .null
            let bar = tabBarArea()
            if let e = query.allElementsBoundByIndex.first(where: {
                $0.isHittable && !$0.frame.intersects(covered)
                    && (isBarButton($0) || bar.isNull || $0.frame.midY < bar.minY)
            }) { return e }
            pause(0.3)
        }
        return nil
    }

    /// The tab bar's area while its buttons can be tapped; empty when there is no bottom bar or a sheet covers it.
    private func tabBarArea() -> CGRect {
        let own = all(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.' OR identifier == 'chats.new'")))
            .filter(\.isHittable)
        if let top = own.map(\.frame.minY).min(), top > app.frame.midY {
            let screen = app.frame
            return CGRect(x: screen.minX, y: top - 4, width: screen.width, height: screen.maxY - top + 4)
        }
        let stock = app.tabBars.firstMatch
        let stockActive = stock.exists && !stock.frame.isEmpty && stock.frame.minY > app.frame.midY
            && (stock.isHittable || app.tabBars.buttons.allElementsBoundByIndex.contains { $0.exists && $0.isHittable })
        if stockActive {
            let screen = app.frame
            return CGRect(x: screen.minX, y: stock.frame.minY - 4, width: screen.width, height: screen.maxY - stock.frame.minY + 4)
        }
        return .null
    }

    /// One of the tab bar's own buttons, which the bar's area never hides. Never matches a list row hidden under the bar.
    private func isBarButton(_ e: XCUIElement) -> Bool {
        if e.identifier.hasPrefix("tab.") || e.identifier == "chats.new" { return true }
        guard e.elementType == .button, !e.identifier.hasPrefix("keys."), TabTitles.id(forLabel: e.label) != nil else {
            return false
        }
        return app.tabBars.buttons.allElementsBoundByIndex.contains { b in
            b.exists && b.label == e.label
                && abs(b.frame.minX - e.frame.minX) <= 1 && abs(b.frame.minY - e.frame.minY) <= 1
                && abs(b.frame.width - e.frame.width) <= 1 && abs(b.frame.height - e.frame.height) <= 1
        }
    }

    private func tap(_ query: XCUIElementQuery, _ what: String, timeout: TimeInterval = 10) throws {
        try XCTUnwrap(hittable(query, timeout: timeout), what).tap()
    }

    /// Scrolls up until the element is on screen.
    /// The last drag or swipe this test made before a sign-in, for its SIGNINSTATE line.
    private var lastDrag = "none"

    /// A swipe up on the app, as before, with one SIGNINDRAG line first. XCTest picks the swipe's start itself, somewhere in
    /// the app's frame, and doesn't say where; the frame reaches the window's bottom edge, so the line flags that the start
    /// may lie within 4 pt of it (the edge that can open the App Switcher).
    private func swipeUpLogged() {
        let f = app.frame
        print("SIGNINDRAG \(testLabel): swipeUp on the app, frame \(f); start is XCTest's own, inside that frame, whose bottom is the window's bottom edge (\(f.maxY)): may start within 4 pt of it")
        lastDrag = "swipeUp on the app (start XCTest's own, in \(f))"
        app.swipeUp(velocity: .slow)
    }

    /// The app's state and the last drag before it, one SIGNINSTATE line: just before the return key and the Sign in tap.
    private func signInState(_ when: String) {
        let s: String
        switch app.state {
        case .runningForeground: s = "foreground"
        case .runningBackground: s = "background"
        case .runningBackgroundSuspended: s = "suspended"
        case .notRunning: s = "not running"
        default: s = "unknown (\(app.state.rawValue))"
        }
        print("SIGNINSTATE \(testLabel) \(when): state \(s), last drag \(lastDrag)")
    }

    private func scrolledTo(_ query: XCUIElementQuery, swipes: Int = 8) -> XCUIElement? {
        var e = hittable(query, timeout: 2)
        var n = 0
        while e == nil, n < swipes {
            swipeUpLogged()
            n += 1
            e = hittable(query, timeout: 2)
        }
        return e
    }

    /// Settings (or More, when it's the tab's root), then its row `id`.
    private func openSettings(_ id: String) throws {
        try XCTUnwrap(app.appTab("settings", title: "Settings", timeout: 40), "no Settings tab").tap()
        // With More as the tab's root (five tabs), Gateways' row is more.row.gateways on More (SettingsView.swift:121), and
        // pages placed on Settings are one level in, which goToPage opens (AppBars.swift:425). Either root's row is matched.
        let there = app.goToPage(with: id)
        print("COMPAT67 openSettings \(id): goToPage \(there), a More page \(XCUIApplication.pagesOnMore.contains(id)), More root \(app.descendants(matching: .any).matching(identifier: "more.row.settings").firstMatch.exists)")
        let ids = ["settings.row.\(id)", "more.row.\(id)"]
        try XCTUnwrap(scrolledTo(app.buttons.matching(NSPredicate(format: "identifier IN %@", ids))), "no \(id) row in Settings or More").tap()
        pause(1.5)
    }

    private func all(_ query: XCUIElementQuery) -> [XCUIElement] { query.allElementsBoundByIndex.filter(\.exists) }

    /// Taps a field until it takes the keyboard's focus, three taps at most: a tap that lands while a sheet settles can
    /// leave the focus where it was. The field, or nil when it never took the focus.
    private func focused(_ field: XCUIElement) -> XCUIElement? {
        let has = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: has, object: field)], timeout: 2) == .completed { return field }
        }
        return nil
    }

    /// A secure field's dots, counted: its length as the field shows it. Never its value: only the dot character is
    /// counted, so a field that showed anything else counts nothing of it.
    private func dots(_ field: XCUIElement) -> Int {
        guard field.exists, let v = field.value as? String else { return 0 }
        return v.filter { $0 == "\u{2022}" }.count
    }

    /// The test's own name, short, for the sign-in lines.
    private var testLabel: String {
        name.split(separator: " ").last.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "]")) } ?? "test"
    }

    /// The sign-in sheet's password: typed into the field once it has the keyboard's focus, then its length read back
    /// (its dots). Short of the password's length (iOS's Passwords offer can take the field), the field is cleared and the
    /// password typed once more, the field focused again first. One SIGNINLEN line with lengths only; the Passwords item
    /// is never pressed, and nothing is set.
    private func typePassword(_ secret: XCUIElement, _ password: String) throws {
        let field = try XCTUnwrap(focused(secret), "the Password field never took the keyboard's focus (three taps)")
        field.typeText(password)
        let n = dots(field)
        if n == password.count {
            print("SIGNINLEN \(testLabel): typed \(n) of \(password.count), retyped: no")
            return
        }
        guard let again = focused(secret) else {
            print("SIGNINLEN \(testLabel): typed \(n) of \(password.count), retyped: no (the field didn't take the focus again)")
            return
        }
        again.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: max(n, password.count) + 4))
        again.typeText(password)
        print("SIGNINLEN \(testLabel): typed \(n) of \(password.count), retyped: yes, now \(dots(again)) of \(password.count)")
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        guard let dir = env["HERMES_E2E_SHOTS"], !dir.isEmpty else { return }
        let d = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: d.appendingPathComponent("audit67-\(name).png"))
    }

    /// What the companion's sign-in left on screen, when the row it should bring doesn't come: looks only, presses nothing,
    /// in the app or in SpringBoard, and changes no setting. Attached, as text: the app's tree and SpringBoard's, then a
    /// still. Before anything is attached or logged, the run's test password is taken out wherever it appears, whole or as
    /// any leading part of 6 characters or more (a tree cuts a long value short, "abc..."); a secure field reads as dots,
    /// but this doesn't rest on that. Logged: one SIGNIN786 line naming every element in either whose label reads as a
    /// system password, AutoFill or keychain offer, and every alert or sheet over the app; "none" when there is none.
    private func diagnoseSignIn(_ what: String) {
        let secret = env["HERMES_E2E_PASSWORD"] ?? ""
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (name, tree) in [("signin-app-tree-\(what)", app.debugDescription), ("signin-springboard-tree-\(what)", board.debugDescription)] {
            let a = XCTAttachment(string: redacted(tree)); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        shot("signin-stall-\(what)")
        let offer = NSPredicate(format: "label CONTAINS[c] 'password' OR label CONTAINS[c] 'autofill' OR label CONTAINS[c] 'keychain' OR label CONTAINS[c] 'passwords' OR label CONTAINS[c] 'passkey'")
        var found: [String] = []
        for (who, root) in [("app", app as XCUIApplication), ("springboard", board)] {
            for e in root.descendants(matching: .any).matching(offer).allElementsBoundByIndex where e.exists {
                found.append("\(who) type \(e.elementType.rawValue) '\(redacted(e.label))' id '\(e.identifier)' \(e.frame)")
            }
            for e in root.alerts.allElementsBoundByIndex + root.sheets.allElementsBoundByIndex where e.exists {
                found.append("\(who) over: type \(e.elementType.rawValue) '\(redacted(e.label))' id '\(e.identifier)' \(e.frame)")
            }
        }
        // The sheet's password field's length as it shows it (its dots), against the password's: lengths only.
        let field = app.secureTextFields.matching(NSPredicate(format: "placeholderValue == 'Password'")).firstMatch
        let length = field.exists ? "field \(dots(field)) of \(secret.count)" : "no Password field"
        print("SIGNIN786 \(what): \(length); \(found.isEmpty ? "none" : found.joined(separator: "; "))")
    }

    /// The row a companion sign-in should bring, waited for; when it doesn't come, the stall is looked at first.
    private func afterSignIn(_ row: String, _ what: String, timeout: TimeInterval = 30) -> XCUIElement? {
        if let e = hittable(labelled(row), timeout: timeout) {
            // A sign-in that worked: SpringBoard's tree once, redacted as a stall's is, to set beside a stalled one.
            let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let a = XCTAttachment(string: redacted(board.debugDescription)); a.name = "signin-springboard-tree-ok-\(what)"; a.lifetime = .keepAlways; add(a)
            return e
        }
        diagnoseSignIn(what)
        return nil
    }

    /// Text with the run's test password taken out wherever it appears, whole or as any leading part of 6 characters or
    /// more (a tree cuts a long value short, "abc..."), before it is attached or logged.
    private func redacted(_ s: String) -> String {
        let secret = env["HERMES_E2E_PASSWORD"] ?? ""
        guard secret.count >= 6 else { return s }
        var out = s
        for k in stride(from: secret.count, through: 6, by: -1) {
            out = out.replacingOccurrences(of: String(secret.prefix(k)), with: "<redacted>")
        }
        return out
    }

    /// The sign-in sheet's editing ended by the keyboard's own return key (Return, Go or Done, whichever it shows),
    /// never by the Passwords item, then 2 s to settle. True when that submitted the form: the sheet's Sign in is gone,
    /// or "Signed in" shows. One SIGNINKEY line.
    /// The wizard's own step Back (a 54 pt chevron, label Back): a hittable Back that is neither the top bar's page Back
    /// nor at that Back's frame (its chevron is listed there too); the largest such, nil when none.
    private func stepBack(timeout: TimeInterval = 10) -> XCUIElement? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let page = app.appBack(ids: ["page.back", "BackButton"], timeout: 0.2)
            let pageFrame: CGRect? = page.map(\.frame)
            let backs = all(app.buttons.matching(NSPredicate(format: "label == 'Back'"))).filter { b in
                guard b.isHittable, b.identifier != "page.back", b.identifier != "BackButton" else { return false }
                guard let p = pageFrame else { return true }
                return !(abs(b.frame.minX - p.minX) <= 1 && abs(b.frame.minY - p.minY) <= 1 && abs(b.frame.width - p.width) <= 1 && abs(b.frame.height - p.height) <= 1)
            }
            if let b = backs.max(by: { $0.frame.width < $1.frame.width }) { return b }
            pause(0.5)
        } while Date() < end
        return nil
    }

    /// Once, without failing: whether the top bar's page Back stands over the wizard, and where (E2PAGEBACK).
    private func logPageBackOverWizard() {
        if let page = app.appBack(ids: ["page.back", "BackButton"], timeout: 0.2) {
            let f = page.frame
            print("E2PAGEBACK present at \(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height)), hittable \(page.isHittable)")
        } else {
            print("E2PAGEBACK absent")
        }
    }

    private func pressReturn() -> Bool {
        signInState("before return")
        // The keyboard's return key, by its identifier (a key, not a button; its label reads 'return').
        let key = app.keyboards.keys.matching(identifier: "Return").firstMatch
        var pressed = false
        if key.exists && key.isHittable { key.tap(); pressed = true }
        pause(2)
        let keyboardGone = !app.keyboards.firstMatch.exists
        let sheetSignIn = app.buttons.matching(NSPredicate(format: "label == 'Sign in'")).firstMatch
        let submitted = pressed && (!sheetSignIn.exists || labelled("label BEGINSWITH 'Signed in'").firstMatch.exists)
        print("SIGNINKEY \(testLabel): return \(pressed ? "pressed" : "not found"), keyboard gone: \(keyboardGone ? "yes" : "no"), submitted by return: \(submitted ? "yes" : "no")")
        return submitted
    }

    /// One call to the mock's own controls, answered as JSON (RememberSignInUITests' form).
    private func mock(_ method: String, _ path: String) -> [String: Any]? {
        guard let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 10
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        URLSession.shared.dataTask(with: req) { data, _, _ in
            answer.json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)
        return answer.json
    }

    /// The mock's answer, handed from URLSession's queue to the test (the semaphore orders them).
    private final class Answer: @unchecked Sendable { var json: [String: Any]? }

    /// One element as the audit names it: its type, its label and its frame. A nested type isn't main-actor isolated
    /// with its class, so the init that reads the element is.
    private struct Key {
        let type: UInt, label: String, frame: CGRect
        @MainActor init(_ e: XCUIElement) { type = e.elementType.rawValue; label = e.label; frame = e.frame }
        /// The same type and label, and the frame within 2 points on every side: the issue's element is read again after
        /// the audit has changed the text size and back.
        func matches(_ o: Key) -> Bool {
            type == o.type && label == o.label
                && abs(frame.minX - o.frame.minX) <= 2 && abs(frame.minY - o.frame.minY) <= 2
                && abs(frame.maxX - o.frame.maxX) <= 2 && abs(frame.maxY - o.frame.maxY) <= 2
        }
    }

    /// Audits the screen as it stands. The changed elements are `changed` and every element whose label holds one of
    /// `phrases`, each with its descendants, read before the call. An issue is NEW only when its element is one of them,
    /// so an older element under a sheet stays old wherever its frame lies.
    private func audit(_ screen: String, _ state: String, changed: [XCUIElement], phrases: [String] = [], contrast: Bool = false) throws {
        let d = device
        let tops = changed.filter(\.exists) + phrases.flatMap { all(labelled("label CONTAINS %@", $0)) }
        let keys = tops.flatMap { [Key($0)] + $0.descendants(matching: .any).allElementsBoundByIndex.filter(\.exists).map(Key.init) }
        print("AUDIT67 \(d) \(screen) \(state) changed \(tops.count) at \(tops.map(\.frame)), \(keys.count) with their descendants")
        shot("\(screen)-\(state)")
        var types = gate
        if contrast { types.insert(.contrast) }
        var found: [String] = []
        try app.performAccessibilityAudit(for: types) { issue in
            let el = issue.element
            let new = el.map { e in let k = Key(e); return keys.contains { $0.matches(k) } } ?? false
            let line = "\(issue.auditType) '\(el?.identifier ?? "")' '\(el?.label ?? "")' \(el.map { "\($0.frame)" } ?? "-") \(issue.compactDescription)"
            print("AUDIT67 \(d) \(screen) \(state) \(new ? "NEW" : "old") \(line)")
            if new { found.append("\(screen) \(state): \(line)") }
            return true
        }
        flagged += found
    }

    /// The sign-in banner over the chat list, found by its button: its second line (`line`, a phrase of it), what this
    /// release changes in it. Its title and button are older; they are audited and printed, not judged.
    private func banner(line: String, timeout: TimeInterval) -> [XCUIElement] {
        guard hittable(app.buttons.matching(identifier: "signin.banner"), timeout: timeout) != nil else { return [] }
        return all(labelled("label CONTAINS %@", line))
    }

    // MARK: A, a migrated gateway refusing the configured session token (rows 1 to 5)

    func testA_aRefusedSessionTokenIsSaidAccessibly() throws {
        try need("A")
        let token = try XCTUnwrap(env["HERMES_E2E_OLD_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }, "needs HERMES_E2E_OLD_TOKEN")
        let words = ["webapp/session-token", "after a Hermes update"]

        // 5: the chat list's sign-in banner.
        launch(token: token, tab: "chats")
        let b = banner(line: "is not signed in to this gateway", timeout: 40)
        XCTAssertFalse(b.isEmpty, "no sign-in banner over the chat list, or none with its second line")
        try audit("chats", "token-refused", changed: b)

        // 1: Status's Sign-in row, under the gateways.
        try openSettings("gateways")
        let signIn = try XCTUnwrap(scrolledTo(labelled("label BEGINSWITH 'Sign-in: '")), "no Sign-in row under the gateways")
        try audit("status", "token-refused", changed: [signIn])

        // 3: the gateway form the row opens, after its connection test.
        signIn.tap()
        try XCTUnwrap(scrolledTo(app.buttons.matching(identifier: "gateway.test")), "no Test Connection").tap()
        pause(10)
        let formWords = all(labelled("label CONTAINS 'webapp/session-token' OR label CONTAINS 'public_url'"))
        XCTAssertFalse(formWords.isEmpty, "the form shows neither the token's file nor the public address words")
        try audit("gateway-form", "token-refused", changed: formWords, phrases: words + ["public_url"])

        // 2: Settings > Gateways, its refused line and Sign in again.
        launch(token: token, tab: "settings")
        try openSettings("gateways")
        let refused = all(labelled("label CONTAINS 'webapp/session-token'")) + all(labelled("label == 'Sign in again'"))
        XCTAssertFalse(refused.isEmpty, "Gateways doesn't say the token was refused")
        try audit("gateways", "token-refused", changed: refused, phrases: words)

        // 4: Troubleshooting's two changed lines, each audited on screen (a list's rows off screen aren't there to audit).
        launch(token: token, tab: "settings")
        try openSettings("troubleshooting")
        for (n, phrase) in ["webapp/session-token", "sign in again here first"].enumerated() {
            let line = try XCTUnwrap(scrolledTo(labelled("label CONTAINS %@", phrase)), "no Troubleshooting line with '\(phrase)'")
            try audit("troubleshooting", "line\(n + 1)", changed: [line], phrases: [phrase])
        }
        XCTAssertTrue(flagged.isEmpty, "the audit flags the changed elements: \(flagged)")
    }

    // MARK: B, a password sign-in the gateway has ended (row 6)

    func testB_anEndedSignInIsSaidAccessibly() throws {
        try need("B")
        try launchSigningIn()
        // Every access and refresh token goes, then the sockets drop, so the app's refresh is turned down.
        XCTAssertNotNil(mock("POST", "/api/_mock/expire-sessions"), "the mock didn't expire the sessions")
        _ = mock("GET", "/mock/drop-sockets")
        let ended = "A Hermes update can end every sign-in once"
        let b = banner(line: ended, timeout: 60)
        XCTAssertFalse(b.isEmpty, "no sign-in banner after the sign-in ended")
        XCTAssertTrue(labelled("label CONTAINS %@", ended).firstMatch.exists, "the banner doesn't say the sign-in ended")
        try audit("chats", "sign-in-ended", changed: b, phrases: [ended])
        try openSettings("gateways")
        let signIn = try XCTUnwrap(scrolledTo(labelled("label BEGINSWITH 'Sign-in: '")), "no Sign-in row under the gateways")
        try audit("status", "sign-in-ended", changed: [signIn])
        XCTAssertTrue(flagged.isEmpty, "the audit flags the changed elements: \(flagged)")
    }

    // MARK: C, a gateway restarting (row 7)

    func testC_aRestartIsSaidAccessibly() throws {
        try need("C")
        let token = try XCTUnwrap(env["HERMES_E2E_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }, "needs HERMES_E2E_TOKEN")
        // The mock is left as it was found, whatever happens below.
        defer { _ = mock("GET", "/mock/fault?mode=none") }
        launch(token: token, tab: "chats")
        XCTAssertNotNil(hittable(app.buttons.matching(identifier: "chats.new"), timeout: 40), "the app did not come up")
        XCTAssertNotNil(mock("GET", "/mock/fault?mode=draining&count=120"), "the mock's fault switch didn't answer")
        // The Chats menu's connection line, read with the menu open (ReconnectFaultUITests' chip).
        let restarting = labelled("label CONTAINS[c] 'restarting'")
        var line: XCUIElement?
        for _ in 0..<12 where line == nil {
            if let chip = hittable(labelled("identifier == 'chats.profile' OR label BEGINSWITH 'Profile: '"), timeout: 10) { chip.tap() }
            pause(0.8)
            line = all(restarting).first
            if line == nil { app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8)).tap(); pause(3) }
        }
        let menuLine = try XCTUnwrap(line, "the Chats menu never said the gateway is restarting")
        try audit("chats-menu", "restarting", changed: [menuLine] + all(app.buttons.matching(NSPredicate(format: "label == 'Reconnect'"))))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8)).tap(); pause(0.8)
        try openSettings("gateways")
        let gateway = try XCTUnwrap(scrolledTo(labelled("label BEGINSWITH 'Gateway: ' AND label CONTAINS[c] 'restarting'")),
                                    "Status's Gateway row doesn't say the gateway is restarting")
        try audit("status", "restarting", changed: [gateway])

        // The screen that waits for the unlock, opened by the demo copy's own switch (every saved-gateway read refused):
        // its title, its words and its lock are all new.
        launch(token: token, tab: "chats", extra: ["-vory-demo-keychain-locked"])
        let waiting = try XCTUnwrap(hittable(labelled("label == 'Waiting for Unlock'"), timeout: 30), "the app didn't wait for the unlock")
        let screen = [waiting] + all(labelled("label BEGINSWITH 'Vory reads your saved gateways once'")) + all(labelled("label == 'Lock'"))
        try audit("waiting", "keychain-locked", changed: screen)
        XCTAssertTrue(flagged.isEmpty, "the audit flags the changed elements: \(flagged)")
    }

    // MARK: D, an older companion on the gateway (row 8)

    func testD_anOlderCompanionIsSaidAccessibly() throws {
        try need("D")
        let token = try XCTUnwrap(env["HERMES_E2E_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }, "needs HERMES_E2E_TOKEN")
        launch(token: token, tab: "settings")
        try openSettings("gateways")
        // The row is there at once, and its words once the Companion has been read.
        XCTAssertNotNil(scrolledTo(labelled("label BEGINSWITH 'Companion: '")), "no Companion row under the gateways")
        let row = try XCTUnwrap(hittable(labelled("label BEGINSWITH 'Companion: ' AND label CONTAINS 'Update it from ' AND label CONTAINS 'Settings \u{203A} Companion'"), timeout: 30),
                                "Status's Companion row doesn't ask for the update")
        try audit("status", "older-companion", changed: [row])
        XCTAssertTrue(flagged.isEmpty, "the audit flags the changed elements: \(flagged)")
    }

    // MARK: E1 and E2, the Companion wizard's Credentials section (rows 9 and 10)

    func testE1_aSignedInCompanionIsSaidAccessibly() throws {
        try need("E1")
        try credentials(state: "signed-in", row: "label BEGINSWITH 'Signed in'")
    }

    func testE2_aTurnedDownCompanionSignInIsSaidAccessibly() throws {
        try need("E2")
        try credentials(state: "turned-down", row: "label == \"The gateway turned down the companion's sign-in\"", reopened: true)
    }

    /// Signed in with a password, the wizard opened on its sign-in step (`-vory-setup-signin`), the companion's own
    /// sign-in made in its sheet, then the Credentials section audited with contrast. `reopened`: the companion's
    /// heartbeat still carries the previous sign-in's refusal, which a sign-in made on this visit doesn't show; the
    /// wizard is left by its own Back and Exit and opened again, so the row shows without a sign-in on that visit.
    private func credentials(state: String, row: String, reopened: Bool = false) throws {
        try launchSigningIn(extra: ["-vory-setup-signin"])
        try openSettings("companion")
        try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure'")), "no Configure on the Companion page", timeout: 20)
        try tap(app.buttons.matching(NSPredicate(format: "label == 'Sign in for the companion'")), "the wizard isn't on its sign-in step", timeout: 20)
        let user = env["HERMES_E2E_USER"] ?? "", password = env["HERMES_E2E_PASSWORD"] ?? ""
        let userField = try XCTUnwrap(hittable(app.textFields.matching(NSPredicate(format: "placeholderValue == 'Username'"))), "no Username field")
        userField.tap(); userField.typeText(user)
        let secret = try XCTUnwrap(hittable(app.secureTextFields.matching(NSPredicate(format: "placeholderValue == 'Password'"))), "no Password field")
        try typePassword(secret, password)
        if !pressReturn() { signInState("before Sign in"); try tap(app.buttons.matching(NSPredicate(format: "label == 'Sign in'")), "no Sign in in the sheet") }
        if reopened {
            XCTAssertNotNil(afterSignIn("label BEGINSWITH 'Signed in'", "\(state)-visit"), "a sign-in made on this visit was flagged by the old heartbeat")
            // The demo copy keeps the sign-in in memory only, so the app stays open: Back to the first step, Exit, Configure.
            // The wizard's own step Back, twice; the top bar's page Back stands over the wizard too (as 68 has it), once logged.
            logPageBackOverWizard()
            // Each step Back's state, a still, and a wait while the wizard holds it locked. If it stays locked, the wizard is
            // left by the top bar's page Back (68's own way out); otherwise Back, Back, then Exit, as before.
            var leftByPageBack = false
            for (n, step) in ["the sign-in step", "the address step"].enumerated() where !leftByPageBack {
                let back = try XCTUnwrap(stepBack(), "no step Back on \(step)")
                print("E2STEPBACK \(n + 1): enabled \(back.isEnabled ? "yes" : "no")")
                shot("e2-stepback-\(n + 1)")
                if !back.isEnabled {
                    let start = Date()
                    let enabled = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: back)], timeout: 60) == .completed
                    if !enabled {
                        print("E2LOCKED after \(Int(Date().timeIntervalSince(start))) s")
                        try XCTUnwrap(app.appBack(ids: ["page.back", "BackButton"], timeout: 10), "no page Back to leave the locked wizard by").tap()
                        leftByPageBack = true
                        break
                    }
                }
                back.tap(); pause(1.5)
            }
            if !leftByPageBack { try tap(app.buttons.matching(identifier: "setup.exit"), "no Exit on the first step") }
            try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure'")), "no Configure after leaving the wizard", timeout: 20)
        }
        let label = try XCTUnwrap(afterSignIn(row, state), "the Credentials section doesn't show the \(state) row")
        pause(1)
        // Only what this release adds to the section: the state's row and, when the sign-in was turned down, its line.
        // The section's other controls and the chat under the sheet are older; they are audited and printed, not judged.
        let section = [label] + all(labelled("label BEGINSWITH 'Sign in again, then install'"))
        try audit("companion-credentials", state, changed: section, contrast: true)
        XCTAssertTrue(flagged.isEmpty, "the audit flags the Credentials section: \(flagged)")
    }

    // MARK: #786, the wizard's sign-in step at rest once the companion's sign-in sheet has closed

    /// One Back on the wizard's sign-in step, not two: about 3 s after the companion's sign-in sheet closes, and again
    /// after a scroll of the step. Each Back on screen is printed with its frame ("BACK786"), with a still at each. The
    /// mock with its password gate on, as E1 has it (HERMES_E2E_GROUP=R786).
    func testR786_theSignInStepShowsOneBackAtRest() throws {
        try XCTSkipIf(true, "NOT TESTED: #786 is out of 69: the wizard keeps 68's push and its page Back; a way out while locked is 70's")
        try need("R786")
        try launchSigningIn(extra: ["-vory-setup-signin"])
        try openSettings("companion")
        try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure'")), "no Configure on the Companion page", timeout: 20)
        try tap(app.buttons.matching(NSPredicate(format: "label == 'Sign in for the companion'")), "the wizard isn't on its sign-in step", timeout: 20)
        let user = env["HERMES_E2E_USER"] ?? "", password = env["HERMES_E2E_PASSWORD"] ?? ""
        let userField = try XCTUnwrap(hittable(app.textFields.matching(NSPredicate(format: "placeholderValue == 'Username'"))), "no Username field")
        userField.tap(); userField.typeText(user)
        let secret = try XCTUnwrap(hittable(app.secureTextFields.matching(NSPredicate(format: "placeholderValue == 'Password'"))), "no Password field")
        try typePassword(secret, password)
        if !pressReturn() { signInState("before Sign in"); try tap(app.buttons.matching(NSPredicate(format: "label == 'Sign in'")), "no Sign in in the sheet") }
        XCTAssertNotNil(afterSignIn("label BEGINSWITH 'Signed in'", "r786"), "the sign-in step doesn't show the sign-in")
        // At rest: about 3 s after the sheet has gone.
        pause(3)
        let atRest = backs()
        shot("786-at-rest")
        print("BACK786 at rest: \(atRest.count) on screen \(atRest.map { "\($0.identifier.isEmpty ? "-" : $0.identifier) \($0.frame)" })")
        // After a scroll of the step.
        app.swipeUp(velocity: .slow); pause(1.5)
        let scrolled = backs()
        shot("786-after-scroll")
        print("BACK786 after a scroll: \(scrolled.count) on screen \(scrolled.map { "\($0.identifier.isEmpty ? "-" : $0.identifier) \($0.frame)" })")
        XCTAssertLessThanOrEqual(atRest.count, 1, "the sign-in step shows \(atRest.count) Backs at rest")
        XCTAssertLessThanOrEqual(scrolled.count, 1, "the sign-in step shows \(scrolled.count) Backs after a scroll")
    }

    /// #786's edge swipe: on the wizard's sign-in step at rest, before its sign-in sheet is opened (so no sheet and no
    /// password of the companion's are on screen), a swipe in from the left edge (starting 10 pt in, past the system's 4 pt
    /// edge band). The step is a later one (`-vory-setup-signin` opens the wizard on it, with steps before it). It logs
    /// where it landed, one SWIPE786 line either way: the Companion page (a stock pop out of the wizard), another wizard
    /// step, or the same step (the swipe did nothing). It fails only when it did nothing.
    func testR786S_anEdgeSwipeOnALaterStepLeavesTheStep() throws {
        try XCTSkipIf(true, "NOT TESTED: #786 is out of 69: the wizard keeps 68's push and its page Back; a way out while locked is 70's")
        try need("R786")
        try launchSigningIn(extra: ["-vory-setup-signin"])
        try openSettings("companion")
        try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure'")), "no Configure on the Companion page", timeout: 20)
        // On the sign-in step: its "Sign in for the companion" there, and not tapped.
        XCTAssertNotNil(hittable(app.buttons.matching(NSPredicate(format: "label == 'Sign in for the companion'")), timeout: 20), "the wizard isn't on its sign-in step")
        pause(3)
        let before = backs()
        print("SWIPE786 before: \(where786()), \(before.count) Backs \(before.map { "\($0.identifier.isEmpty ? "-" : $0.identifier) \($0.frame)" })")
        shot("786-swipe-before")

        let w = app.windows.firstMatch.frame
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.minX + 10, dy: w.midY))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.minX + w.width * 0.75, dy: w.midY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.5)

        let landed = where786()
        let after = backs()
        print("SWIPE786 landed: \(landed), \(after.count) Backs \(after.map { "\($0.identifier.isEmpty ? "-" : $0.identifier) \($0.frame)" })")
        shot("786-swipe-after")
        XCTAssertNotEqual(landed, "the same wizard step", "an edge swipe on the wizard's sign-in step did nothing")
    }

    /// Where the Companion wizard's swipe left the app, by what is on screen: the sign-in step (its title), another
    /// wizard step (its Exit or Cancel setup, without that title), or the Companion page (its Configure row).
    private func where786() -> String {
        let configure = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Configure'")).firstMatch
        let wizard = app.buttons.matching(NSPredicate(format: "label == 'Cancel setup' OR identifier == 'setup.exit'")).firstMatch
        let title = app.staticTexts.matching(NSPredicate(format: "label == 'Companion sign-in'")).firstMatch
        if wizard.exists && wizard.isHittable { return title.exists ? "the same wizard step" : "another wizard step" }
        if configure.exists && configure.isHittable { return "the Companion page" }
        return "elsewhere"
    }

    /// Every Back button on screen (hittable), by its label.
    private func backs() -> [XCUIElement] {
        all(app.buttons.matching(NSPredicate(format: "label == 'Back'"))).filter(\.isHittable)
    }
}
