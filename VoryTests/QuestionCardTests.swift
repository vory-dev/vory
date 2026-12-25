#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// Two questions that wait in one chat, over the chat's own dock in a window: each gets its own card.
@MainActor @Suite(.serialized) struct QuestionCardTests {
    private struct Dock: View {
        var chat: ChatSession
        @State private var text = ""
        @State private var quote = ""
        @Namespace private var space
        var body: some View {
            BottomDock(chat: chat, text: $text, quote: $quote, namespace: space).frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private struct NeverCame: Error { let what: String }

    /// The chat, its dock in a window, and what each question was answered with.
    @MainActor private final class Page {
        let chat: ChatSession
        private(set) var answers: [String: String] = [:]
        private let window: UIWindow
        private let keyBefore: UIWindow?
        private let domain = "dev.vory.tests.questioncard." + UUID().uuidString

        init() throws {
            let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
            let rt = GatewayRuntime(connection: conn, store: ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: []))
            rt.socketEnabled = false
            chat = ChatSession(runtime: rt, storedID: UUID().uuidString, title: nil)
            chat.gatewayStandIn = { _, _ in .object([:]) }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            keyBefore = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: Dock(chat: chat))
            window.makeKeyAndVisible()
        }

        func close() {
            then = nil
            for card in chat.cards { settleElsewhere(card.id) }
            window.rootViewController = nil
            window.isHidden = true
            keyBefore?.makeKey()
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }

        /// What the gateway does once it has an answer.
        var then: (@MainActor (String) async -> Void)?

        /// The gateway asks, as it does over the socket.
        func put(_ id: String, _ method: String) {
            let params: JSONValue = method == "sudo"
                ? ["session_id": "live-1", "command": "make install"]
                : ["session_id": "live-1", "prompt": "Some words, please", "env_var": "SOME_WORDS"]
            Task {
                let reply = await chat.answer(serverRequest: ServerRequest(id: id, method: method, params: params))
                answers[id] = reply?["value"]?.stringValue ?? "none"
                await then?(id)
            }
        }

        /// The same, and back once the question waits here.
        func ask(_ id: String, _ method: String) async throws {
            put(id, method)
            try await until("the question \(id)") { chat.cards.contains { $0.id == id } }
        }

        func settleElsewhere(_ id: String) {
            chat.handle(event: GatewayEvent(type: "request.cancel", sessionID: chat.runtimeID, payload: .object(["id": .string(id), "reason": "answered"])))
        }

        var fields: [UITextField] { Self.fields(in: window) }
        private static func fields(in view: UIView) -> [UITextField] {
            if let field = view as? UITextField, field.isSecureTextEntry { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }

        func type(_ words: String) async throws {
            try await until("the card's field") { fields.count == 1 }
            let field = try #require(fields.first)
            try #require(field.becomeFirstResponder(), "NOT TESTED: the field didn't take the keyboard")
            field.insertText(words)
            try await Task.sleep(for: .milliseconds(300))
            try #require(field.text == words, "NOT TESTED: the field has \(field.text ?? "nothing")")
        }

        /// Return, as the system hands it to a field.
        func pressReturn() throws {
            let field = try #require(fields.first)
            if field.delegate?.textFieldShouldReturn?(field) ?? true {
                field.sendActions(for: .editingDidEndOnExit)
                field.sendActions(for: .primaryActionTriggered)
            }
        }

        /// The field of the card that's up once `id` is the only question left and the change on screen is over.
        func field(onceOnly id: String) async throws -> UITextField {
            try await until("\(id) alone") { chat.cards.map(\.id) == [id] }
            try await Task.sleep(for: .milliseconds(800))
            try await until("one field") { fields.count == 1 }
            return try #require(fields.first)
        }

        func until(_ what: String, _ condition: () -> Bool) async throws {
            for _ in 0..<500 {
                window.layoutIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NeverCame(what: "NOT TESTED: \(what) never came; waiting \(chat.cards.map(\.id)), fields \(fields.count), answers \(answers)")
        }
    }

    /// A page with two questions waiting, the first one's card up.
    private func twoWaiting(_ first: String, _ second: String) async throws -> Page {
        let page = try Page()
        do {
            try await page.ask("one", first)
            try await page.ask("two", second)
            try #require(page.chat.cards.map(\.id) == ["one", "two"], "NOT TESTED: two questions don't wait here")
        } catch {
            page.close()
            throw error
        }
        return page
    }

    @Test func aCardSendsWhatWasTypedInIt() async throws {
        let page = try Page()
        defer { page.close() }
        try await page.ask("one", "sudo")
        try await page.type("words for one")
        try page.pressReturn()
        try await page.until("the answer") { page.answers["one"] != nil }
        #expect(page.answers["one"] == "words for one")
    }

    @Test(arguments: zip(["sudo", "secret"], ["secret", "sudo"])) func theNextQuestionHasItsOwnCard(first: String, second: String) async throws {
        let page = try await twoWaiting(first, second)
        defer { page.close() }
        try await page.type("words for one")
        try page.pressReturn()
        try await page.until("the first one's answer") { page.answers["one"] != nil }
        try #require(page.answers["one"] == "words for one")
        let field = try await page.field(onceOnly: "two")
        #expect(field.text == "")
    }

    @Test(arguments: zip(["sudo", "secret"], ["secret", "sudo"])) func theNextQuestionHasItsOwnCardAfterOneSettledElsewhere(first: String, second: String) async throws {
        let page = try await twoWaiting(first, second)
        defer { page.close() }
        try await page.type("words for one")
        page.settleElsewhere("one")
        let field = try await page.field(onceOnly: "two")
        #expect(field.text == "")
        #expect(!field.isFirstResponder)
    }

    /// What stood there just before the next question came.
    @MainActor private final class Before {
        var cards = 0
    }

    /// The next question isn't there yet when the first is answered: the gateway asks it so many milliseconds after that.
    @Test(arguments: [5, 20, 50, 100, 200, 300, 500, 1500]) func aQuestionRightAfterAnotherHasItsOwnCard(gap: Int) async throws {
        try #require(UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled, "NOT TESTED: nothing is animated here")
        let page = try Page()
        defer { page.close() }
        try await page.ask("one", "secret")
        try await page.type("words for one")
        let before = Before()
        page.then = { id in
            guard id == "one" else { return }
            try? await Task.sleep(for: .milliseconds(gap))
            before.cards = page.chat.cards.count
            page.put("two", "secret")
        }
        try page.pressReturn()
        // Nothing here touches the window until the change on screen is over.
        try await Task.sleep(for: .milliseconds(gap + 1500))
        try #require(page.answers["one"] == "words for one", "NOT TESTED: the first answer is \(page.answers["one"] ?? "still out")")
        let field = try await page.field(onceOnly: "two")
        let words = field.text ?? "", keyboard = field.isFirstResponder
        _ = field.becomeFirstResponder()
        try page.pressReturn()
        try await Task.sleep(for: .milliseconds(500))
        let sent = page.answers["two"]
        try #require(before.cards == 0, "NOT TESTED: a card was up in between")
        #expect(words == "")
        #expect(!keyboard)
        #expect(sent == nil)
    }

    @Test func theNextQuestionHasItsOwnAnswer() async throws {
        let page = try await twoWaiting("sudo", "secret")
        defer { page.close() }
        try await page.type("words for one")
        try page.pressReturn()
        try await page.until("the first one's answer") { page.answers["one"] != nil }
        let field = try await page.field(onceOnly: "two")
        try #require(field.becomeFirstResponder(), "NOT TESTED: the next field didn't take the keyboard")
        try page.pressReturn()
        try await Task.sleep(for: .milliseconds(800))
        #expect(page.answers["two"] == nil)
        #expect(page.chat.cards.map(\.id) == ["two"])
    }
}
#endif
