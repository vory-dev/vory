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
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    /// From the screen's left edge, the system's back swipe.
    private func edgeSwipe() {
        let y = app.frame.height * 0.5
        at(1, y).press(forDuration: 0.05, thenDragTo: at(app.frame.width * 0.8, y), withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.5)
    }

    /// From a third of the way in, the stack's own full-screen back pan.
    private func swipeAcross() {
        let y = app.frame.height * 0.55
        at(app.frame.width * 0.3, y).press(forDuration: 0.05, thenDragTo: at(app.frame.width * 0.95, y), withVelocity: .fast, thenHoldForDuration: 0)
        pause(1.5)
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
        edgeSwipe(); shot("edit-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took Edit Gateway away")
        swipeAcross(); shot("edit-after-swipe-across")
        XCTAssertTrue(formUp, "a swipe across took Edit Gateway away")
        cancelForm()
        XCTAssertTrue(any("settings.addGateway").exists, "Cancel did not return to Gateways")
        // Gateways itself still goes back by a swipe.
        edgeSwipe(); shot("gateways-after-edge-swipe")
        XCTAssertTrue(app.waitForAppBackGone(ids: ["page.back", "BackButton"]), "Gateways did not go back on an edge swipe")
        // Settings' own rows (this test launches on Settings and never scrolls it), and Gateways' own control gone: the
        // second read is what shows Gateways went where Settings' rows stand beside the pushed page (the iPad).
        XCTAssertTrue(any("settings.row.more").waitForExistence(timeout: 5) || any("more.row.settings").exists, "not back on Settings or More")
        XCTAssertFalse(any("settings.addGateway").exists, "Gateways is still in front")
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
        for _ in 0..<8 where !(signIn.exists && signIn.isHittable && signIn.frame.maxY < limit) { app.swipeUp(velocity: .slow); pause(0.6) }
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), "no Sign-in row under the gateways")
        signIn.tap(); pause(1.5)
        XCTAssertTrue(formUp, "Sign-in's form did not open")
        edgeSwipe(); shot("sign-in-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took Status › Sign-in's form away")
        cancelForm()
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), "Cancel did not return to Status")
        // Status itself still goes back by a swipe across.
        swipeAcross(); shot("status-after-swipe-across")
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
            edgeSwipe(); shot("chat-after-edge-swipe")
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
        edgeSwipe(); shot("onboarding-after-edge-swipe")
        XCTAssertTrue(formUp, "an edge swipe took onboarding's form away")
        cancelForm()
        XCTAssertTrue(any("onboarding.addGateway").waitForExistence(timeout: 5), "Cancel did not return to onboarding")
    }
}
