#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// The Duo's reply bar when the on-screen keyboard goes away (#845). A hardware key puts it away while the field keeps
/// its focus: the bar stays the card, and nothing redraws the field between two keys. Focus ending still folds the bar
/// with the keyboard.
@MainActor @Suite(.serialized) struct ComposerKeyboardHideTests {
    // MARK: The rule

    @Test func aHardwareKeyPuttingTheKeyboardAwayKeepsTheCard() {
        #expect(!ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: true, isFirstResponder: true, isResigning: false, isRefocusing: false))
    }

    @Test func focusEndingFoldsTheBarWithTheKeyboard() {
        // A tap in the thread: UIKit says the keyboard is going while the field is still giving its focus up.
        #expect(ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: true, isFirstResponder: true, isResigning: true, isRefocusing: false))
        // The composer let go first, or the field has already gone.
        #expect(ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: false, isFirstResponder: true, isResigning: false, isRefocusing: false))
        #expect(ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: true, isFirstResponder: false, isResigning: false, isRefocusing: false))
        #expect(ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: false, isFirstResponder: false, isResigning: false, isRefocusing: false))
    }

    @Test func aFieldTakingItsKeyboardBackKeepsTheCard() {
        #expect(!ReplyBarKeyboardMotion.collapsesOnKeyboardHide(focused: true, isFirstResponder: true, isResigning: true, isRefocusing: true))
    }

    @Test func aComposerWithNoFieldFolds() {
        #expect(ComposerFieldState().collapsesOnKeyboardHide(focused: true))
    }

    // MARK: The composer itself, as on the Duo

    @Test func theCardStaysWhileTheFieldKeepsItsFocus() throws {
        let duo = try DuoComposer()
        defer { duo.close() }
        try duo.openWithTheKeyboard()
        duo.post(UIResponder.keyboardWillHideNotification, height: 0, duration: 0.4)
        duo.pump()
        #expect(duo.field.isFirstResponder)
        #expect(duo.isCard)
    }

    @Test func nothingRedrawsTheFieldWhileItKeepsItsFocus() throws {
        let duo = try DuoComposer()
        defer { duo.close() }
        try duo.openWithTheKeyboard()

        // The same mark and the same wait with nothing posted: what the field shows below is the post's doing. The
        // hide's motion isn't the show's, so keeping it in the composer's state would be a redraw too.
        try duo.waitUntilNothingRedraws()
        duo.post(UIResponder.keyboardWillHideNotification, height: 0, duration: 0.4)
        duo.pump()
        #expect(duo.field.isFirstResponder)
        #expect(duo.markStands, "The keyboard going away redrew the field while it kept its focus")

        // A key typed next is in the field and in the composer's text.
        duo.field.insertText("a")
        duo.field.insertText(" ")
        duo.pump()
        #expect(duo.field.text == "a ")
        #expect(duo.model.text == "a ")
    }

    @Test func aTapInTheThreadFoldsTheBarInTheKeyboardsOwnPass() throws {
        let duo = try DuoComposer()
        defer { duo.close() }
        try duo.openWithTheKeyboard()
        try duo.waitUntilNothingRedraws()

        // UIKit posts the hide from inside the resign, while the field is still first responder and the composer still
        // says focused: posted here at that moment. Only the hide can fold the bar here: the composer's other way, its
        // wait after the focus ended, runs on the main queue, and the test holds that until it returns.
        let coordinator = try #require(duo.field.coordinator)
        let state = ComposerFieldState()
        state.field = duo.field
        var posted = 0
        let relay = EndEditingRelay(to: coordinator) {
            #expect(duo.field.isFirstResponder)
            #expect(coordinator.isResigning)
            #expect(coordinator.parent.focused)
            #expect(state.collapsesOnKeyboardHide(focused: coordinator.parent.focused))
            posted += 1
            duo.post(UIResponder.keyboardWillHideNotification, height: 0, duration: 0.4)
        }
        duo.field.delegate = relay
        defer { duo.field.delegate = coordinator }
        let resigned = withExtendedLifetime(relay) { duo.field.resignFirstResponder() }
        #expect(resigned)
        #expect(posted == 1)
        #expect(!coordinator.isResigning)
        duo.pump()
        #expect(!duo.field.isFirstResponder)
        #expect(!duo.isCard)
        #expect(!duo.markStands, "The fold didn't redraw the field, so the mark can't tell a redraw")
    }

    // MARK: The field giving its focus up to take it back

    /// `bringKeyboard` has the field resign only to get its keyboard back, and the bar doesn't fold in between. A field that
    /// isn't given its focus back has no keyboard either: on the Duo its focus is over then, and the bar folds by that.
    /// Elsewhere the composer's next redraw asks again.
    @Test func aFieldThatIsNotGivenItsFocusBackHasLostItOnTheDuo() async throws {
        let duo = try await afterARefusal(onTheDuo: true)
        #expect(duo.refused > 0, "The field was never asked to take its focus back")
        #expect(!duo.first)
        #expect(!duo.focused)
        let phone = try await afterARefusal(onTheDuo: false)
        #expect(phone.refused > 0, "The field was never asked to take its focus back")
        #expect(!phone.first)
        #expect(phone.focused)
    }

    /// A field with its focus, asked for its keyboard, whose delegate then doesn't let it begin again. The field alone, not
    /// the composer: the test lets go of the main queue here, and another one may run while the app takes itself for a Duo.
    private func afterARefusal(onTheDuo duo: Bool) async throws -> (refused: Int, first: Bool, focused: Bool) {
        @MainActor final class Focus { var on = false }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKey()
        }

        let focus = Focus()
        let coordinator = ComposerTextView(
            text: .constant(""),
            placeholder: "",
            focused: Binding(
                get: { MainActor.assumeIsolated { focus.on } },
                set: { on in MainActor.assumeIsolated { focus.on = on } }
            ),
            duoKeyboardSync: duo
        ).makeCoordinator()
        let field = PasteTextView(frame: CGRect(x: 12, y: 400, width: 320, height: 44))
        field.coordinator = coordinator
        field.delegate = coordinator
        root.view.addSubview(field)
        defer { field.removeFromSuperview() }
        try #require(field.becomeFirstResponder())
        try #require(focus.on)

        let relay = EndEditingRelay(to: coordinator, begins: false)
        field.delegate = relay
        coordinator.bringKeyboard(field)
        for _ in 0..<40 where relay.refused == 0 { try await Task.sleep(for: .milliseconds(50)) }
        return (relay.refused, field.isFirstResponder, focus.on)
    }

    #if DEBUG
    // MARK: The probe's readout

    @Test func theReadoutSaysWhatEachHideMetAndWhatFoldedTheBar() {
        let up = DuoMotionProbe.KeyboardExpandRecord(seq: 1, kbStart: 300, kbDuration: 0.25, kbCurve: 7, kbHeight: 291,
                                                     barStart: 300, barDuration: 0.25, barCurve: 7, pillHeight: 50, cardHeight: 96)
        #expect(DuoMotionProbe.keyboardReadout(expand: up, hides: [], folds: []) == up.formatted)

        let kept = DuoMotionProbe.KeyboardHideRecord(at: 301, focused: true, firstResponder: true, resigning: false, refocusing: false, folds: false)
        let ending = DuoMotionProbe.KeyboardHideRecord(at: 302, focused: true, firstResponder: true, resigning: true, refocusing: false, folds: true)
        let folds = [DuoMotionProbe.KeyboardFoldRecord(cause: .fallback, at: 301.18, lastHide: 301),
                     DuoMotionProbe.KeyboardFoldRecord(cause: .hide, at: 302, lastHide: 302),
                     DuoMotionProbe.KeyboardFoldRecord(cause: .fallback, at: 303, lastHide: nil)]
        let wanted = [up.formatted,
                      "hides=2",
                      "hide1=at:301.0000,focused:1,first:1,resigning:0,refocusing:0,folds:0",
                      "hide2=at:302.0000,focused:1,first:1,resigning:1,refocusing:0,folds:1",
                      "folds=3",
                      "fold1=by:fallback,at:301.1800,afterHideMs:180.00",
                      "fold2=by:hide,at:302.0000,afterHideMs:0.00",
                      "fold3=by:fallback,at:303.0000,afterHideMs:none"].joined(separator: "|")
        #expect(DuoMotionProbe.keyboardReadout(expand: up, hides: [kept, ending], folds: folds) == wanted)
    }
    #endif

    // MARK: Helpers

    /// The composer in a window the closed Duo's size, with the Duo's own bar.
    @MainActor fileprivate final class DuoComposer {
        @MainActor @Observable final class Model { var text = ""; var quote = "" }

        private struct Host: View {
            var chat: ChatSession
            @Bindable var model: Model
            var geometry: WindowGeometry
            @Namespace private var dock
            var body: some View {
                ComposerView(chat: chat, text: $model.text, quote: $model.quote, namespace: dock)
                    .environment(\.windowGeometry, geometry)
                    .padding(.horizontal, 12)
            }
        }

        let model: Model
        let field: PasteTextView
        private let window: UIWindow
        private let previousKey: UIWindow?
        private let wasDuo: Bool
        private static let mark = 99

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
            let chat = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: UUID().uuidString, title: nil)
            chat.gatewayStandIn = { _, _ in .object([:]) }
            let model = Model(), geometry = WindowGeometry()
            geometry.bounds = CGRect(x: 0, y: 0, width: 466, height: 678)
            geometry.keyboard = CGRect(x: 0, y: 387, width: 466, height: 291)

            let wasDuo = DuoState.shared.isDuo, previousKey = scene.windows.first(where: \.isKeyWindow)
            DuoState.shared.isDuo = true
            let window = UIWindow(windowScene: scene)
            window.frame = geometry.bounds
            let host = UIHostingController(rootView: Host(chat: chat, model: model, geometry: geometry))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            Self.pump(window)
            guard let field = Self.field(in: host.view) else {
                Self.close(window, wasDuo: wasDuo, previousKey: previousKey)
                throw NoField()
            }
            self.model = model; self.field = field
            self.window = window
            self.wasDuo = wasDuo
            self.previousKey = previousKey
        }

        struct NoField: Error {}
        struct NeverQuiet: Error {}

        /// Focus, then the on-screen keyboard coming up: the pill opens into the card.
        func openWithTheKeyboard() throws {
            try #require(!isCard)
            try #require(field.becomeFirstResponder())
            pump()
            post(UIResponder.keyboardWillShowNotification, height: 291, duration: 0.25)
            pump()
            try #require(isCard)
            try #require(model.text.isEmpty)
        }

        /// The card shows the field; the pill keeps it mounted and hidden.
        var isCard: Bool { !field.accessibilityElementsHidden && field.accessibilityIdentifier == "composer.text" }

        /// Every redraw of the field hands its coordinator the composer's values again, so a mark left there is gone
        /// after one.
        var markStands: Bool { field.coordinator?.parent.maxLines == Self.mark }

        func waitUntilNothingRedraws() throws {
            for _ in 0..<50 {
                field.coordinator?.parent.maxLines = Self.mark
                pump()
                if markStands { return }
            }
            throw NeverQuiet()
        }

        func post(_ name: Notification.Name, height: CGFloat, duration: TimeInterval) {
            NotificationCenter.default.post(name: name, object: nil, userInfo: [
                UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: duration),
                UIResponder.keyboardAnimationCurveUserInfoKey: NSNumber(value: 7),
                UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 678 - height, width: 466, height: height)),
            ])
        }

        func pump() { Self.pump(window) }
        func close() { Self.close(window, wasDuo: wasDuo, previousKey: previousKey) }

        private static func pump(_ window: UIWindow) {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            window.layoutIfNeeded()
        }

        private static func close(_ window: UIWindow, wasDuo: Bool, previousKey: UIWindow?) {
            window.rootViewController = nil
            window.isHidden = true
            previousKey?.makeKey()
            DuoState.shared.isDuo = wasDuo
        }

        private static func field(in view: UIView) -> PasteTextView? {
            if let field = view as? PasteTextView { return field }
            for sub in view.subviews { if let found = field(in: sub) { return found } }
            return nil
        }
    }

    /// The field's own coordinator, with a word just before editing ends: inside the resign, as UIKit posts the hide. And a
    /// field that doesn't take its focus, when `begins` is false.
    @MainActor private final class EndEditingRelay: NSObject, UITextViewDelegate {
        private let coordinator: ComposerTextView.Coordinator
        private let ending: () -> Void
        private let begins: Bool
        private(set) var refused = 0
        init(to coordinator: ComposerTextView.Coordinator, begins: Bool = true, ending: @escaping () -> Void = {}) {
            self.coordinator = coordinator; self.begins = begins; self.ending = ending
        }
        func textViewShouldBeginEditing(_ v: UITextView) -> Bool { if !begins { refused += 1 }; return begins }
        func textViewShouldEndEditing(_ v: UITextView) -> Bool { ending(); return true }
        func textViewDidBeginEditing(_ v: UITextView) { coordinator.textViewDidBeginEditing(v) }
        func textViewDidEndEditing(_ v: UITextView) { coordinator.textViewDidEndEditing(v) }
        func textViewDidChange(_ v: UITextView) { coordinator.textViewDidChange(v) }
    }
}
#endif
