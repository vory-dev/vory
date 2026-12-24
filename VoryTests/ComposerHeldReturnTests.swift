#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// A held Return on a hardware keyboard repeats, and a repeat can come before the words of the first press have left the
/// field (#816). The chat's own composer in a window, over a chat that records what it sends: the words go once.
@MainActor @Suite struct ComposerHeldReturnTests {
    @MainActor @Observable fileprivate final class Model { var text = ""; var quote = "" }

    private struct Host: View {
        var chat: ChatSession
        @Bindable var model: Model
        @Namespace private var dock
        var body: some View {
            ComposerView(chat: chat, text: $model.text, quote: $model.quote, namespace: dock).padding(.horizontal, 12)
        }
    }

    /// The messages the chat sent, by their words.
    private final class Sent { var words: [String] = [] }
    private struct NeverCame: Error { let what: String }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NeverCame(what: what)
    }

    private func field(in view: UIView) -> PasteTextView? {
        if let field = view as? PasteTextView { return field }
        for sub in view.subviews { if let found = field(in: sub) { return found } }
        return nil
    }

    /// Option-Return pressed twice before the field is updated, then once more after: with a reply running the message is
    /// queued once and nothing is sent; with none it is sent once and nothing is queued. No line break is left behind.
    @Test(arguments: [true, false]) func aHeldOptionReturnGoesOnce(running: Bool) async throws {
        let words = "wait for the reply"
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let chat = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: UUID().uuidString, title: nil)
        let sent = Sent()
        chat.gatewayStandIn = { method, params in
            if method == "prompt.submit" { sent.words.append(params["text"]?.stringValue ?? "") }
            return .object([:])
        }
        chat.isRunning = running
        let model = Model()
        model.text = words

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: Host(chat: chat, model: model))
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.rootViewController = nil
            window.isHidden = true
            chat.queue = []
            chat.isRunning = false
        }
        try await until("the field with its words") {
            window.layoutIfNeeded()
            return field(in: host.view)?.text == words
        }
        let v = try #require(field(in: host.view))
        let key = try #require(v.keyCommands?.first { $0.input == "\r" && $0.modifierFlags == .alternate })
        let action = try #require(key.action)

        _ = v.perform(action)
        // The first press's words are still in the field as the second comes, so the second is a real repeat.
        #expect(v.text == words && model.text == words)
        _ = v.perform(action)
        try await until("the words leaving the field") { model.text.isEmpty }
        try await until("the message") { running ? !chat.queue.isEmpty : !sent.words.isEmpty }
        // And a repeat once the field is updated, if the field still stands.
        try await until("the field's update") { v.window == nil || v.text.isEmpty }
        if v.window != nil { _ = v.perform(action) }
        try await Task.sleep(for: .milliseconds(300))

        #expect(chat.queue.map(\.text) == (running ? [words] : []))
        #expect(sent.words == (running ? [] : [words]))
        #expect(model.text.isEmpty)
    }
}
#endif
