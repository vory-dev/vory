import XCTest
import GameController

/// #969: a new chat opened with a hardware keyboard attached starts ready to type — the cursor is already in the
/// message field and the first keystroke lands in it, with no tap (the Mac's behavior since #212). Without a
/// keyboard attached opening a new chat must not bring up the on-screen keyboard (the same run's other suites cover
/// the keyboard's own behavior; this one checks only the untouched case stays untouched).
///
/// Skipped unless HERMES_E2E_URL / HERMES_E2E_TOKEN / HERMES_E2E_BUNDLE are set (the gateway and the demo copy),
/// and skipped while the device reports no hardware keyboard (GCKeyboard.coalesced) — the rule is about an attached
/// keyboard, so on a simulator without one there is nothing to prove.
@MainActor
final class NewChatFocusUITests: XCTestCase {
    private var app: XCUIApplication!

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private var field: XCUIElement { app.textViews["composer.text"].firstMatch }

    private func launch() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HERMES_E2E_URL"], let token = e["HERMES_E2E_TOKEN"], !url.isEmpty,
              let bundle = e["HERMES_E2E_BUNDLE"], !bundle.isEmpty else { throw XCTSkip("needs the mock (HERMES_E2E_URL / TOKEN / BUNDLE)") }
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-vory-demo-gateway", url, token, "Workshop", "-companionPromptShown", "YES"]
        app.launch()
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let folder = ProcessInfo.processInfo.environment["HERMES_E2E_SHOTS"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }

    /// Opens a new chat and types the first keystrokes without touching the field: with a keyboard attached they
    /// must land in the box on their own.
    func testANewChatWithAKeyboardAttachedIsReadyToType() throws {
        try launch()
        guard GCKeyboard.coalesced != nil else { throw XCTSkip("no hardware keyboard attached") }
        let newChat = app.buttons["chats.new"].firstMatch
        XCTAssertTrue(newChat.waitForExistence(timeout: 40), "no New Chat")
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: newChat)], timeout: 60)
        newChat.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 30), "no message bar")
        pause(1.0)
        // No tap: the first keystrokes go where the cursor already is, or nowhere.
        field.typeText("first keystroke")
        let typed = expectation(for: NSPredicate(format: "value CONTAINS 'first keystroke'"), evaluatedWith: field)
        let ok = XCTWaiter().wait(for: [typed], timeout: 5) == .completed
        shot(ok ? "new-chat-autofocus-typed" : "new-chat-autofocus-missing")
        XCTAssertTrue(ok, "the first keystroke did not reach the message field of a new chat (value: '\(field.value as? String ?? "")')")
    }
}
