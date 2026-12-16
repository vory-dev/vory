#if os(iOS)
import SwiftUI
import UIKit

/// The lock's page in a window of its own, over everything the app shows: its pages, and the sheets, alerts and
/// full-screen pages above them. None of those is closed for it, and what was written in them stays. The system's own
/// questions, the lock's among them, come above it.
@MainActor final class LockWindow: NSObject {
    /// Where it stands, by the lock's two questions (`AppLock.isLocked` and `isCovered`).
    enum Place: Equatable {
        case away
        /// The pages are only out of sight. It takes nothing from them, so the keyboard stays as it was.
        case over
        /// The app is locked: the keys are the lock's, and VoiceOver finds nothing else.
        case inFront

        init(isLocked: Bool, isCovered: Bool) { self = isLocked ? .inFront : isCovered ? .over : .away }
    }

    final class Window: UIWindow {
        fileprivate(set) var hasKeys = false
        /// VoiceOver was told of the lock, so it's told of the pages once they're in sight again.
        fileprivate var isAnnounced = false
        override var canBecomeKey: Bool { hasKeys }
        override var canBecomeFirstResponder: Bool { hasKeys }
    }

    /// The lock's look without its words, in the pages' own window: over everything shown there, and what the app switcher's
    /// picture has of the app. It only hides. Touches, keys and VoiceOver are the lock's window's to keep from the pages.
    final class Cover: UIVisualEffectView {
        /// The lock's window has it too, in the same place. So it's here only while that one isn't in front.
        fileprivate let sign = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44)))

        fileprivate init(over pages: UIWindow) {
            super.init(effect: UIBlurEffect(style: .systemMaterial))
            frame = pages.bounds
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Over a sheet that comes up after it too.
            layer.zPosition = 10_000
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            overrideUserInterfaceStyle = LockWindow.style
            sign.tintColor = .secondaryLabel
            sign.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(sign)
            pages.addSubview(self)
            NSLayoutConstraint.activate([
                sign.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                sign.centerYAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.centerYAnchor, constant: -56),
            ])
            layoutIfNeeded()
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("made in code only") }

        /// It goes by itself from here on. The next time gets a cover of its own, all there at once.
        fileprivate func fade() {
            UIView.animate(withDuration: 0.25) {
                self.effect = nil
                self.sign.alpha = 0
            } completion: { _ in
                self.removeFromSuperview()
            }
        }
    }

    private(set) var place = Place.away
    private(set) var window: Window?
    private(set) var cover: Cover?
    /// The window of the app's pages.
    private weak var pages: UIWindow?
    /// The field that had the keys as the lock came, or asked for them under it. They go back to it.
    private weak var field: UIView?
    private let page: @MainActor () -> UIViewController
    /// Tells VoiceOver that the screen is another one, and which view to go to, if any.
    private let tell: @MainActor (UIView?) -> Void

    init(page: @escaping @MainActor () -> UIViewController = LockWindow.lockPage,
         tell: @escaping @MainActor (UIView?) -> Void = { UIAccessibility.post(notification: .screenChanged, argument: $0) }) {
        self.page = page
        self.tell = tell
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowTookKeys(_:)), name: UIWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(fieldTookKeys(_:)), name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(fieldTookKeys(_:)), name: UITextView.textDidBeginEditingNotification, object: nil)
    }

    func go(to place: Place) {
        guard place != self.place else { return }
        self.place = place
        settle()
    }

    /// Nil once the pages have left their window: then the lock's goes too, also where theirs is gone already.
    func stand(over pages: UIWindow?) {
        guard pages == nil || pages !== self.pages else { return }
        returnKeys()
        takeDown()
        self.pages = pages
        settle()
    }

    private func settle() {
        switch place {
        case .away:
            returnKeys()
            fade()
        case .over:
            show()
            returnKeys()
        case .inFront:
            show()
            takeKeys()
        }
    }

    // MARK: The window

    /// The cover comes first and needs only the pages' window. Only the lock's window needs a scene, and only to come: going
    /// never asks for one.
    private func show() {
        guard let pages else { return }
        let cover = self.cover ?? Cover(over: pages)
        self.cover = cover
        cover.sign.isHidden = place == .inFront
        guard let scene = pages.windowScene else { return }
        let window = self.window ?? makeWindow(in: scene)
        self.window = window
        // Gone again while it was fading: all there at once.
        window.layer.removeAllAnimations()
        window.alpha = 1
        window.isUserInteractionEnabled = true
        window.accessibilityElementsHidden = false
        window.isHidden = false
        window.layoutIfNeeded()
    }

    private func makeWindow(in scene: UIWindowScene) -> Window {
        let window = Window(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        let controller = page()
        controller.view.accessibilityViewIsModal = true
        window.rootViewController = controller
        return window
    }

    private func fade() {
        cover?.fade()
        cover = nil
        guard let window else { return }
        window.isUserInteractionEnabled = false
        // The pages and their field are back by now: VoiceOver finds only them from here on, and is told so.
        window.accessibilityElementsHidden = true
        if window.isAnnounced, let pages { tell(pages.viewWithKeys) }
        window.isAnnounced = false
        UIView.animate(withDuration: 0.25) {
            window.alpha = 0
        } completion: { [weak self] _ in
            guard let self, self.place == .away else { return }
            self.takeDown()
        }
    }

    /// The next time gets a page of its own, which puts the lock's question once.
    private func takeDown() {
        cover?.removeFromSuperview()
        cover = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    // MARK: The keys

    private func takeKeys() {
        guard let window, let pages else { return }
        let isNew = !window.hasKeys
        if isNew {
            window.hasKeys = true
            field = pages.viewWithKeys
        }
        // Each time: another lock over the same pages may have given them back.
        pages.accessibilityElementsHidden = true
        window.makeKey()
        window.becomeFirstResponder()
        if isNew {
            window.isAnnounced = true
            tell(nil)
        }
    }

    private func returnKeys() {
        guard let window, window.hasKeys else { return }
        window.resignFirstResponder()
        window.hasKeys = false
        defer { field = nil }
        guard let pages else { return }
        pages.accessibilityElementsHidden = false
        pages.makeKey()
        guard let field, field.window === pages else { return }
        // First responder all along, it only needs its keyboard again.
        if field.isFirstResponder { field.reloadInputViews() } else { field.becomeFirstResponder() }
    }

    /// The pages' window made key under the lock: the lock takes the keys again a turn later, once that's through.
    @objc private func windowTookKeys(_ note: Notification) {
        guard place == .inFront, let other = note.object as? UIWindow, other === pages else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.place == .inFront else { return }
            self.takeKeys()
        }
    }

    /// A field behind the lock that takes the keyboard: it has it once the app is open.
    @objc private func fieldTookKeys(_ note: Notification) {
        guard place == .inFront, let asked = note.object as? UIView, let pages, asked.window === pages else { return }
        DispatchQueue.main.async { [weak self] in
            // Only if it's still among these pages: they may have left since, with the keys given back to it.
            guard let self, self.place == .inFront, let pages = self.pages, asked.window === pages else { return }
            self.field = asked
            asked.resignFirstResponder()
            self.takeKeys()
        }
    }
}

private extension UIView {
    /// The first responder in this view, itself included.
    var viewWithKeys: UIView? {
        if isFirstResponder { return self }
        for view in subviews {
            if let found = view.viewWithKeys { return found }
        }
        return nil
    }
}

// MARK: - In the app

extension LockWindow {
    /// The lock's page in the app's colors.
    static func lockPage() -> UIViewController {
        let page = UIHostingController(rootView: Page().withAppModel())
        page.view.backgroundColor = .clear
        page.overrideUserInterfaceStyle = style
        return page
    }

    /// Light, dark or the system's, as the pages have it from `VoryApp`.
    private static var style: UIUserInterfaceStyle {
        switch UserDefaults.standard.string(forKey: "colorSchemePreference") {
        case "light": .light
        case "dark": .dark
        default: .unspecified
        }
    }

    private struct Page: View {
        @Environment(AppModel.self) private var model
        @AppStorage(AppTheme.accentKey) private var accentID = "blue"

        var body: some View {
            LockScreenView()
                .tint(AppTheme.accent(accentID).color)
                #if DEBUG
                // What UI tests read while the pages' window is out of reach.
                .overlay(alignment: .topLeading) {
                    if VoiceOverOracle.isOn { VoiceOverOracle.Probe().frame(width: 1, height: 1).allowsHitTesting(false) }
                    LockReadout()
                    if LockTest.isOn && ChatPathProbe.isOn {
                        Text((["count \(model.chatPath.count)"] + ChatPathProbe.shared.lines).joined(separator: "\n"))
                            .frame(width: 1, height: 1).allowsHitTesting(false)
                            .accessibilityIdentifier("debug.chatpath")
                    }
                }
                #endif
        }
    }

    /// Among the pages, without a size: it says which window is theirs.
    struct Anchor: UIViewRepresentable {
        let lockWindow: LockWindow
        let place: Place

        func makeUIView(context: Context) -> AnchorView {
            // A launch with the lock on: the lock is there as the pages come into their window.
            lockWindow.go(to: place)
            let view = AnchorView()
            view.lockWindow = lockWindow
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_ view: AnchorView, context: Context) {}
    }

    final class AnchorView: UIView {
        /// Held as long as this view is, so that its leaving always gives the pages back. Nothing in the lock holds the view.
        fileprivate var lockWindow: LockWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            lockWindow?.stand(over: window)
        }
    }
}

#if DEBUG
/// `-vory-lock-test`: how often the lock asked, and whether it and its cover are up. It's in the pages' window and in the
/// lock's, as a test reads the one in front.
struct LockReadout: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if LockTest.isOn {
            Text("asked \(LockTest.shared.asked) locked \(model.lock.isLocked ? "yes" : "no") covered \(model.lock.isCovered ? "yes" : "no")")
                .frame(width: 1, height: 1).allowsHitTesting(false)
                .accessibilityIdentifier("debug.lock")
        }
    }
}
#endif
#endif
