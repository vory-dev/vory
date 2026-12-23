import XCTest

/// Finding 6 (#283's check): a gateway form, whose own Cancel is the way back, is not swiped away.
/// Neither the edge swipe nor the full-screen pan pops it: the swipe dropped its edits unasked.
/// The pages around it still go back by a swipe: Gateways, Status and a chat.
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN are set. HERMES_E2E_BUNDLE=com.vorantx.vory.demo
/// drives the demo copy.
@MainActor
final class FormSwipeUITests: XCTestCase {
    private var app: XCUIApplication!

    private var env: (String, String)? {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["HERMES_E2E_URL"], let t = e["HERMES_E2E_TOKEN"], !u.isEmpty, !t.isEmpty else { return nil }
        return (u, t)
    }

    /// With no URL, the demo starts with no gateway (onboarding).
    private func launch(url: String?, token: String, tab: String) {
        let args = ["-companionPromptShown", "YES", "-launchTab", tab, "-colorSchemePreference", "light"]
        let bundle = ProcessInfo.processInfo.environment["HERMES_E2E_BUNDLE"] ?? ""
        app = bundle.isEmpty ? XCUIApplication() : XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = (url.map { ["-vory-demo-gateway", $0, token, "Workshop"] } ?? []) + args
        app.launch()
        let w = app.windows.firstMatch.frame
        print("POSE FormSwipeUITests window \(Int(w.width))x\(Int(w.height))")
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    /// From the screen's left edge, the system's back swipe, from a start clear of controls; then the covered check.
    /// `page` names, by its id, a page with no bar of its own that may be in front afterward. False when either is
    /// NOT TESTED: the test returns.
    private func edgeSwipe(_ name: String, page: String? = nil) -> Bool {
        guard let y = freeStart(x: 1, oldY: app.frame.height * 0.5, name: name) else { return false }
        at(1, y).press(forDuration: 0.05, thenDragTo: at(app.frame.width * 0.8, y), withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.5)
        return !covered(after: name, page: page)
    }

    /// From a third of the way in, the stack's own full-screen back pan, from a start clear of controls (on a short
    /// window with none, after one scroll); then the covered check. False when either is NOT TESTED: the test returns.
    private func swipeAcross(_ name: String) -> Bool {
        let x = app.frame.width * 0.3
        var start = freeStart(x: x, oldY: app.frame.height * 0.55, name: name, last: false)
        if start == nil {
            // The round trip's scroll drag, once.
            let window = app.windows.firstMatch.frame
            at(window.midX, window.height * 0.7).press(forDuration: 0.05, thenDragTo: at(window.midX, window.height * 0.3), withVelocity: .slow, thenHoldForDuration: 0)
            pause(0.6)
            if covered(after: "\(name) scroll") { return false }
            start = freeStart(x: x, oldY: app.frame.height * 0.55, name: name)
        }
        guard let y = start else { return false }
        at(x, y).press(forDuration: 0.05, thenDragTo: at(app.frame.width * 0.95, y), withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.5)
        return !covered(after: name)
    }

    /// A swipe's start at x that no control stands on: a swipe that starts on a control can work it instead (a drag
    /// along a menu picker opens its menu). From one snapshot, the first y outward from the window's middle in 4 pt
    /// steps, kept between a quarter of the way down and 150 pt above the bottom (then, if none, between a tenth of the
    /// way down and 60 pt above the bottom), where the point and 6 pt above and below miss every control's frame, hosts
    /// left out. Prints what the old fixed start (x, oldY) stood on, then the start used.
    private func freeStart(x: CGFloat, oldY: CGFloat, name: String, last: Bool = true) -> CGFloat? {
        let types: Set<XCUIElement.ElementType> = [
            .button, .cell, .textField, .secureTextField, .textView, .switch, .toggle, .slider, .stepper,
            .picker, .pickerWheel, .datePicker, .segmentedControl, .link, .menuButton, .popUpButton, .comboBox,
            .searchField, .menu, .menuItem, .navigationBar, .tabBar, .toolbar, .keyboard,
        ]
        var controls: [(type: XCUIElement.ElementType, id: String, label: String, frame: CGRect)] = []
        // A node covering half the window or more is a host (an iPad's toolbar holding its top tab pill spans the whole
        // window), not a control: every point falls inside it. Left out, and counted.
        let hostArea = app.frame.width * app.frame.height * 0.5
        var hosts = 0
        func collect(_ node: XCUIElementSnapshot) {
            if types.contains(node.elementType), !node.frame.isEmpty {
                if node.frame.width * node.frame.height >= hostArea {
                    hosts += 1
                } else {
                    controls.append((node.elementType, node.identifier, node.label, node.frame))
                }
            }
            for child in node.children { collect(child) }
        }
        let root: XCUIElementSnapshot
        do {
            root = try app.snapshot()
        } catch {
            print("FORMSWIPE NOT TESTED | no snapshot for the \(name): \(error)")
            XCTFail("NOT TESTED: no snapshot for the \(name)")
            return nil
        }
        collect(root)
        func point(_ y: CGFloat) -> String { String(format: "(%.1f, %.1f)", x, y) }
        let old = CGPoint(x: x, y: oldY)
        let area = { (f: CGRect) in f.width * f.height }
        if let hit = controls.filter({ $0.frame.contains(old) }).min(by: { area($0.frame) < area($1.frame) }) {
            print("FORMSWIPE \(name) old start \(point(oldY)) on \(hit.type.rawValue) id '\(hit.id)' label '\(String(hit.label.prefix(40)))' (hosts left out: \(hosts)) bars: \(bars(root))")
        } else {
            print("FORMSWIPE \(name) old start \(point(oldY)) on nothing (hosts left out: \(hosts)) bars: \(bars(root))")
        }
        func free(_ y: CGFloat) -> Bool {
            [y - 6, y, y + 6].allSatisfy { py in !controls.contains { $0.frame.contains(CGPoint(x: x, y: py)) } }
        }
        let window = app.frame
        let mid = window.height * 0.5
        func scan(_ low: CGFloat, _ high: CGFloat) -> CGFloat? {
            var step: CGFloat = 0
            while mid + step <= high || mid - step >= low {
                for y in (step == 0 ? [mid] : [mid + step, mid - step]) where y >= low && y <= high && free(y) { return y }
                step += 4
            }
            return nil
        }
        if let y = scan(window.height * 0.25, window.maxY - 150) {
            print("FORMSWIPE \(name) start \(point(y)) free of controls")
            return y
        }
        // A short window full of fields (the closed Duo): the same scan over a wider band. Bars still block their frames.
        if let y = scan(window.height * 0.1, window.maxY - 60) {
            print("FORMSWIPE \(name) start \(point(y)) free of controls (wide scan)")
            return y
        }
        guard last else {
            print("FORMSWIPE \(name) no control-free start at x \(Int(x)); scrolling once")
            return nil
        }
        print("FORMSWIPE NOT TESTED | no control-free start at x \(Int(x))")
        XCTFail("NOT TESTED: no control-free start for the \(name)")
        return nil
    }

    /// Every navigation bar in a snapshot, as its identifier and frame; "none" when there are none.
    private func bars(_ root: XCUIElementSnapshot) -> String {
        var found: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if node.elementType == .navigationBar { found.append("'\(node.identifier)' \(node.frame)") }
            for child in node.children { walk(child) }
        }
        walk(root)
        return found.isEmpty ? "none" : found.joined(separator: "; ")
    }

    /// After a drag, what is in front. A menu the drag opens sits in a window of its own that hides the page and its
    /// bar, so a tree with no navigation bar means something covers the window. A page with no bar of its own
    /// (Troubleshooting) is named by its id in `page`: that id in the tree means the page is in front, not covered.
    /// It also prints where the form's Cancel and Save buttons stand, inside a navigation bar or outside one.
    /// Covered is NOT TESTED by name, not a failure; true when covered.
    private func covered(after name: String, page: String? = nil) -> Bool {
        let root: XCUIElementSnapshot
        do {
            root = try app.snapshot()
        } catch {
            print("FORMSWIPE NOT TESTED | no snapshot after \(name): \(error)")
            XCTFail("NOT TESTED: no snapshot after \(name)")
            return true
        }
        var bar = false
        var pageFound = false
        var labels: [String] = []
        var formButtons: [String] = []
        func walk(_ node: XCUIElementSnapshot, inBar: Bool) {
            if node.elementType == .navigationBar { bar = true }
            if let page, node.identifier == page { pageFound = true }
            if labels.count < 5, node.elementType != .application, !node.label.isEmpty { labels.append(String(node.label.prefix(40))) }
            if node.elementType == .button {
                for word in ["Cancel", "Save"] where node.identifier == word || node.label == word {
                    formButtons.append("'\(word)' \(inBar ? "in bar" : "outside bar") \(node.frame)")
                }
            }
            for child in node.children { walk(child, inBar: inBar || node.elementType == .navigationBar) }
        }
        walk(root, inBar: false)
        print("FORMSWIPE \(name) after: bars \(bars(root)); form buttons \(formButtons.isEmpty ? "none" : formButtons.joined(separator: ", "))")
        if bar { return false }
        if let page, pageFound {
            print("FORMSWIPE \(name) after: page '\(page)' in front, no bar")
            return false
        }
        print("FORMSWIPE NOT TESTED | something covers the window after \(name): \(labels.joined(separator: ", "))")
        XCTFail("NOT TESTED: something covers the window after \(name)")
        return true
    }

    /// A gateway form in front: its own Cancel and Save.
    private var formUp: Bool { app.navigationBars.buttons["Cancel"].firstMatch.exists && app.navigationBars.buttons["Save"].firstMatch.exists }

    private func cancelForm() { app.navigationBars.buttons["Cancel"].firstMatch.tap(); pause(1.5) }

    /// Settings › Gateways › Edit: the form stays; Gateways still swipes back.
    func testGatewayFormsAreNotSwipedAway() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "settings")
        let gateway = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Workshop'")).firstMatch
        XCTAssertTrue(gateway.waitForExistence(timeout: 20), "no gateway row on Settings")
        pause(2)
        gateway.tap(); pause(1.5)
        XCTAssertNotNil(app.appBack(ids: ["page.back", "BackButton"], timeout: 5), "Gateways did not open")
        let edit = app.buttons["Edit Workshop"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "no Edit Workshop on Gateways")
        edit.tap(); pause(1.5)
        XCTAssertTrue(formUp, "Edit Gateway did not open")
        guard edgeSwipe("edit-form edge swipe") else { return }
        shot("edit-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took Edit Gateway away")
        guard swipeAcross("edit-form swipe across") else { return }
        shot("edit-after-swipe-across")
        XCTAssertTrue(formUp, "Edit Gateway's Cancel and Save are gone after the swipe across")
        XCTAssertTrue(app.navigationBars.buttons["Cancel"].firstMatch.isHittable, "the form's Cancel isn't hittable after the swipes")
        guard formUp else { return }
        cancelForm()
        XCTAssertTrue(any("settings.addGateway").exists, "Cancel did not return to Gateways")
        // Gateways itself still goes back by a swipe.
        guard edgeSwipe("gateways edge swipe") else { return }
        shot("gateways-after-edge-swipe")
        XCTAssertTrue(app.waitForAppBackGone(ids: ["page.back", "BackButton"]), "Gateways did not go back on an edge swipe")
        // Settings' own rows (this test launches on Settings and never scrolls it), and Gateways' own control gone: the
        // second read is what shows Gateways went where Settings' rows stand beside the pushed page (the iPad).
        XCTAssertTrue(any("settings.row.more").waitForExistence(timeout: 5) || any("more.row.settings").exists, "not back on Settings or More")
        XCTAssertFalse(any("settings.addGateway").exists, "Gateways is still in front")
    }

    /// Settings > Gateways > Edit > Troubleshooting, and back to the form by the edge swipe: the form is still held after
    /// the round trip (no swipe takes it away, its Cancel answers) and Cancel goes back to Gateways.
    func testTroubleshootingRoundTripKeepsTheForm() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "settings")
        let gateway = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Workshop'")).firstMatch
        XCTAssertTrue(gateway.waitForExistence(timeout: 20), "no gateway row on Settings")
        pause(2)
        gateway.tap(); pause(1.5)
        XCTAssertNotNil(app.appBack(ids: ["page.back", "BackButton"], timeout: 5), "Gateways did not open")
        let edit = app.buttons["Edit Workshop"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "no Edit Workshop on Gateways")
        edit.tap(); pause(1.5)
        XCTAssertTrue(formUp, "Edit Gateway did not open")
        // The form's own Troubleshooting link (GatewayFormView.swift:290); Settings' own row, which can stand beside
        // the form on a wide layout, is left out by its id.
        let trouble = app.buttons.matching(NSPredicate(format: "label == 'Troubleshooting' AND NOT (identifier BEGINSWITH 'settings.row.')")).firstMatch
        let window = app.windows.firstMatch.frame
        let limit = window.maxY - 150
        // Scrolled by a drag at the window's middle, with the covered check after each drag.
        for _ in 0..<8 where !(trouble.exists && trouble.isHittable && trouble.frame.maxY < limit) {
            at(window.midX, window.height * 0.7).press(forDuration: 0.05, thenDragTo: at(window.midX, window.height * 0.3), withVelocity: .slow, thenHoldForDuration: 0)
            pause(0.6)
            if covered(after: "trip scroll") { return }
        }
        guard trouble.waitForExistence(timeout: 5), trouble.isHittable else {
            XCTFail("NOT TESTED: no hittable Troubleshooting row on the form")
            return
        }
        trouble.tap(); pause(1.5)
        // Troubleshooting by its first row's id (TroubleshootingView.swift:75): the page has no navigation title.
        XCTAssertTrue(any("troubleshooting.healthReports").waitForExistence(timeout: 5), "Troubleshooting did not open from the form")
        XCTAssertFalse(formUp, "the form is still in front over Troubleshooting")
        guard edgeSwipe("trip troubleshooting edge swipe", page: "troubleshooting.healthReports") else { return }
        shot("form-after-troubleshooting-edge-swipe")
        XCTAssertFalse(any("troubleshooting.healthReports").exists, "the edge swipe from Troubleshooting did not leave it")
        XCTAssertTrue(formUp, "the edge swipe from Troubleshooting did not come back to the form")
        guard formUp else { return }
        guard edgeSwipe("trip form edge swipe") else { return }
        shot("round-trip-edge-swipe")
        XCTAssertTrue(formUp, "after the round trip, an edge swipe took Edit Gateway away")
        guard swipeAcross("trip form swipe across") else { return }
        shot("round-trip-swipe-across")
        XCTAssertTrue(formUp, "after the round trip, Edit Gateway's Cancel and Save are gone after the swipe across")
        XCTAssertTrue(app.navigationBars.buttons["Cancel"].firstMatch.isHittable, "the form's Cancel isn't hittable after the round trip")
        cancelForm()
        XCTAssertTrue(any("settings.addGateway").waitForExistence(timeout: 5), "Cancel did not return to Gateways")
    }

    /// Settings › Gateways and Status › Sign-in, the same form from another way in: it stays; the page
    /// still swipes back from its Status rows.
    func testStatusSignInIsNotSwipedAway() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "settings")
        let settingsGateways = any("settings.row.gateways")
        let moreGateways = any("more.row.gateways")
        let status = settingsGateways.waitForExistence(timeout: 10) ? settingsGateways : moreGateways
        XCTAssertTrue(status.waitForExistence(timeout: 10), "no Settings or More rows")
        pause(2)
        status.tap(); pause(1.5); shot("status")
        XCTAssertNotNil(app.appBack(ids: ["page.back", "BackButton"], timeout: 5), "Gateways and Status did not open")
        // Under the gateways in a lazy list: in the tree only once scrolled near.
        let signIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign-in'")).firstMatch
        let limit = app.windows.firstMatch.frame.maxY - 150
        for _ in 0..<8 where !(signIn.exists && signIn.isHittable && signIn.frame.maxY < limit) {
            app.swipeUp(velocity: .slow); pause(0.6)
            if covered(after: "status scroll") { return }
        }
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), "no Sign-in row under the gateways")
        signIn.tap(); pause(1.5)
        XCTAssertTrue(formUp, "Sign-in's form did not open")
        guard edgeSwipe("status-form edge swipe") else { return }
        shot("sign-in-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took Status › Sign-in's form away")
        cancelForm()
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), "Cancel did not return to Status")
        // Status itself still goes back by a swipe across.
        guard swipeAcross("status swipe across") else { return }
        shot("status-after-swipe-across")
        XCTAssertTrue(app.waitForAppBackGone(ids: ["page.back", "BackButton"]), "Status did not go back on a swipe across")
        XCTAssertTrue(status.waitForExistence(timeout: 5) && status.isHittable, "not back on Settings from Status")
    }

    /// A chat still goes back to the list by an edge swipe.
    func testAChatStillSwipesBack() throws {
        guard let (url, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: url, token: token, tab: "chats")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 40), "no chat rows")
        pause(1.5)
        row.tap()
        XCTAssertTrue(any("chat.dock").waitForExistence(timeout: 20), "the chat did not open")
        pause(1.5)
        // Beside the list (a wide iPad) the list never left: the chat's own Back is the way back there (kept by design,
        // ConversationView.swift:844). In one column, the edge swipe, as before. Beside means a row with the chat's name
        // ends left of the chat's dock: on a phone the row can still read as hittable under the pushed chat, and on an iPad
        // the open chat's own title carries the same name in the detail column.
        let dock = any("chat.dock")
        let named = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Disk cleanup'")).allElementsBoundByIndex
        let listRow = named.first { $0.exists && $0.isHittable && dock.exists && $0.frame.maxX <= dock.frame.minX }
        let beside = listRow != nil
        print("FORMSWIPE chat open: list row \(beside ? "beside it" : "gone"), named \(named.filter(\.exists).map { "\($0.frame)" }), dock \(dock.exists ? "\(dock.frame)" : "-"), chat.back \(any("chat.back").exists)")
        if beside {
            let back = any("chat.back")
            XCTAssertTrue(back.waitForExistence(timeout: 5), "a chat beside the list has no Back")
            guard back.exists else { return }
            back.tap(); pause(1.5); shot("chat-after-back")
            XCTAssertFalse(any("chat.dock").exists, "Back did not close the chat beside the list")
        } else {
            guard edgeSwipe("chat edge swipe") else { return }
            shot("chat-after-edge-swipe")
            XCTAssertFalse(any("chat.dock").exists, "an edge swipe did not take the chat back to the list")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "the list is not back")
        }
    }

    /// Onboarding's gateway form: no swipe away either; its Cancel goes back.
    func testOnboardingFormIsNotSwipedAway() throws {
        guard let (_, token) = env else { throw XCTSkip("NOT TESTED: HERMES_E2E_URL / HERMES_E2E_TOKEN not set") }
        launch(url: nil, token: token, tab: "chats")
        let start = app.buttons["Get Started"].firstMatch
        if start.waitForExistence(timeout: 15) { start.tap(); pause(1) }
        if any("onboarding.skip").waitForExistence(timeout: 5) { any("onboarding.skip").tap(); pause(1) }
        let add = any("onboarding.addGateway")
        XCTAssertTrue(add.waitForExistence(timeout: 8), "no Add Gateway in onboarding")
        add.tap(); pause(1.5)
        XCTAssertTrue(formUp, "onboarding's gateway form did not open")
        guard edgeSwipe("onboarding-form edge swipe") else { return }
        shot("onboarding-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took onboarding's form away")
        cancelForm()
        XCTAssertTrue(any("onboarding.addGateway").waitForExistence(timeout: 5), "Cancel did not return to onboarding")
    }
}
