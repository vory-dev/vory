#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory

/// A redraw that brings the field an older text of its own must not wipe what was typed since (#845); the app's own changes
/// still go in.
@MainActor @Suite(.serialized) struct FieldEchoesTests {
    // MARK: The rule

    @Test func anOlderTextOfTheFieldsOwnIsLeftOut() {
        var echoes = FieldEchoes()
        for text in ["/", "/u", "/us", "/usa"] { echoes.typed(text) }
        #expect(echoes.answer(app: "/", field: "/usa") == .behind)
        #expect(echoes.answer(app: "/", field: "/usa") == .behind, "The same older text twice")
        #expect(echoes.answer(app: "/us", field: "/usa") == .behind)
        #expect(echoes.answer(app: "/usa", field: "/usa") == .same)
        #expect(echoes == FieldEchoes("/usa"))
    }

    /// The first key: the older text is the one from before it.
    @Test func theTextFromBeforeTheFirstKeyIsLeftOut() {
        var echoes = FieldEchoes("a quick")
        echoes.typed("a quick ")
        #expect(echoes.answer(app: "a quick", field: "a quick ") == .behind)
    }

    @Test func theAppsOwnTextIsWritten() {
        var echoes = FieldEchoes("/stat")
        #expect(echoes.answer(app: "/status ", field: "/stat") == .write)
        #expect(echoes == FieldEchoes("/status "))
        #expect(echoes.answer(app: "", field: "/status ") == .write)
    }

    // MARK: The field

    /// "/usage" typed, with a redraw after "/usa" that still carries "/": the field went on from "/" and held "/ge".
    @Test func aRedrawWithOlderTextWipesNothing() async throws {
        let rig = try Rig()
        defer { rig.close() }
        for key in ["/", "u", "s", "a"] { rig.field.insertText(key) }
        try #require(rig.app == "/usa")
        rig.redraw(bringing: "/")
        #expect(rig.field.text == "/usa", "A redraw wrote older text over newer")
        for key in ["g", "e"] { rig.field.insertText(key) }
        await rig.secondLook()
        #expect(rig.field.text == "/usage")
        #expect(rig.app == "/usage")
    }

    /// Typing in the middle of a text, with a redraw after "abcdyz" that still carries "abcyz". Written over, the field loses
    /// the letter and its caret goes to the end, so the next one lands there.
    @Test func typingInTheMiddleKeepsItsLettersAndItsCaret() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.field.insertText("abyz")
        rig.redraw()
        rig.field.selectedRange = NSRange(location: 2, length: 0)
        for key in ["c", "d"] { rig.field.insertText(key) }
        try #require(rig.app == "abcdyz")
        rig.redraw(bringing: "abcyz")
        #expect(rig.field.text == "abcdyz", "A redraw wrote older text over newer")
        #expect(rig.field.selectedRange == NSRange(location: 4, length: 0), "The caret moved")
        rig.field.insertText("e")
        await rig.secondLook()
        #expect(rig.field.text == "abcdeyz")
        #expect(rig.app == "abcdeyz")
        #expect(rig.field.selectedRange == NSRange(location: 5, length: 0), "The caret moved")
    }

    @Test func aSendsClearEmptiesTheField() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.field.insertText("hello")
        rig.redraw()
        rig.app = ""
        rig.redraw()
        #expect(rig.field.text == "")
        #expect(!rig.field.placeholderLabel.isHidden)
    }

    /// The app's own change can be a text the field has just sent: a clear right after the first key, before any redraw.
    @Test func aClearRightAfterTheFirstKeyEmptiesTheField() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.field.insertText("a")
        rig.app = ""
        rig.redraw()
        try #require(rig.field.text == "a", "NOT TESTED: the redraw wrote it already, so the second look had nothing to do")
        await rig.secondLook()
        #expect(rig.field.text == "")
        #expect(!rig.field.placeholderLabel.isHidden)
    }

    @Test func aCompletedCommandGoesIn() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.field.insertText("/stat")
        rig.app = "/status "
        rig.redraw()
        #expect(rig.field.text == "/status ")
    }

    /// What the second look goes by: outside a redraw, a view's state reads as it was last set.
    @Test func outsideARedrawTheAppsTextIsTheNewestOne() throws {
        struct Host: View {
            @State private var text = ""
            var body: some View { ComposerTextView(text: $text, placeholder: "", focused: .constant(false)) }
        }
        let window = try Rig.window(UIHostingController(rootView: Host()))
        defer { window.isHidden = true }
        let field = try #require(Rig.field(in: window))
        field.insertText("a")
        #expect(field.coordinator?.parent.text == "a")
        field.insertText("b")
        #expect(field.coordinator?.parent.text == "ab")
    }

    // MARK: Helpers

    /// The field alone in a window, with an app text the test can hold back for one redraw.
    @MainActor private final class Rig {
        struct Host: View {
            var text: Binding<String>
            var redraw: Int
            var body: some View { ComposerTextView(text: text, placeholder: "\(redraw)", focused: .constant(false)) }
        }

        var app = ""
        private var older: String?
        private var redraws = 0
        private let window: UIWindow
        private let host: UIHostingController<Host>
        private(set) var field: PasteTextView!

        init() throws {
            host = UIHostingController(rootView: Host(text: .constant(""), redraw: 0))
            window = try Self.window(host)
            field = try #require(Self.field(in: window))
            redraw()
        }

        private var text: Binding<String> {
            Binding(
                get: { MainActor.assumeIsolated { self.older ?? self.app } },
                set: { new in MainActor.assumeIsolated { self.app = new } }
            )
        }

        /// One redraw of the field, done when this returns: with the app's text, or with an older one.
        func redraw(bringing text: String? = nil) {
            older = text
            redraws += 1
            host.rootView = Host(text: self.text, redraw: redraws)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            older = nil
            #expect(field.placeholderLabel.text == "\(redraws)", "The field wasn't redrawn, so nothing was shown")
        }

        /// Returns once what the redraws put on the main queue has run: this comes behind it there. A run loop run from in here
        /// doesn't do it: the test is itself on that queue, which goes on only when the test waits.
        func secondLook() async { await withCheckedContinuation { over in DispatchQueue.main.async { over.resume() } } }
        func close() { window.isHidden = true; window.rootViewController = nil }

        static func window(_ host: UIViewController) throws -> UIWindow {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 200)
            window.rootViewController = host
            window.isHidden = false
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
            return window
        }

        static func field(in view: UIView) -> PasteTextView? {
            (view as? PasteTextView) ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
    }
}
#endif
