import AppKit
import SwiftUI

/// The keyboard focus across page switches on the Mac. A page that hides gives the focus up: the pages stay mounted,
/// and a hidden one that kept it took keys and pastes out of sight and out of the accessibility tree (the window takes
/// it, as when a page was torn down). What a page had when it was left (its composer, its search field, a form's
/// field) is given back when that page shows again, if it is still in the window; a page with nothing kept gets
/// nothing, so a page's search never takes letters meant for a shortcut.
@MainActor
final class PageFocus {
    private final class Kept { weak var view: NSView? ; init(_ view: NSView) { self.view = view } }
    private var kept: [AnyHashable: Kept] = [:]

    /// The view that holds the focus for a responder: a text field for the field editor that edits it (the editor
    /// is the window's, shared by every field, so it can't be given back), the view itself otherwise; nothing for the
    /// window or anything that isn't a view.
    static func holder(of responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
        if responder is NSWindow { return nil }
        return responder as? NSView
    }

    /// The page hides: what had the focus is kept for it, and the window takes the focus. False when the window
    /// couldn't take it.
    @discardableResult
    func leave(_ page: AnyHashable, in window: NSWindow) -> Bool {
        // Behind the lock no page has it, and what the pages had stays kept.
        guard lockWatch == nil else { return true }
        if let view = Self.holder(of: window.firstResponder), view.window === window { kept[page] = Kept(view) } else { kept[page] = nil }
        guard window.firstResponder !== window else { return true }
        return window.makeFirstResponder(nil)
    }

    /// The page shows again: what it had gets the focus back, once, if it is still in this window.
    @discardableResult
    func back(_ page: AnyHashable, in window: NSWindow) -> Bool {
        guard lockWatch == nil, let view = kept.removeValue(forKey: page)?.view, view.window === window else { return false }
        return window.makeFirstResponder(view)
    }

    private var lockWatch: NSKeyValueObservation?

    /// Whether a view stands in one of the window's pages: each is a split view, and nothing else in the window is. The lock's
    /// button isn't, nor is the window's own root view, which holds the focus for it.
    static func standsInAPage(_ view: NSView) -> Bool {
        sequence(first: view, next: \.superview).contains { $0 is NSSplitView }
    }

    /// The app locks with `page` in front: it gives the focus up as on a page switch, and till `unlock` no page gets it. A chat
    /// opened behind the lock puts the cursor in its box, and Tab goes from field to field. The lock's button may have it.
    func lock(_ page: AnyHashable, in window: NSWindow) {
        guard lockWatch == nil else { return }
        leave(page, in: window)
        lockWatch = window.observe(\.firstResponder) { [weak self] window, _ in
            // After the change that's under way, not in the middle of it.
            Task { @MainActor [weak self] in
                guard self?.lockWatch != nil, let view = Self.holder(of: window.firstResponder), Self.standsInAPage(view) else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    /// The lock is gone: the page in front now gets back what it had, if it had the focus when it was left or locked.
    func unlock(_ page: AnyHashable, in window: NSWindow) {
        lockWatch?.invalidate()
        lockWatch = nil
        back(page, in: window)
    }
}

/// On the main window's pages: while `lock` is shut none of them has the keyboard focus, and the page in front gets its own
/// back as it opens.
struct FocusRestsWhileLocked: ViewModifier {
    let lock: AppLock
    let focus: PageFocus
    let page: () -> AnyHashable

    func body(content: Content) -> some View {
        content.background { if lock.isLocked { LockedFocus(lock: lock, focus: focus, page: page).accessibilityHidden(true) } }
    }
}

/// In the window for as long as the app is locked (`PageFocus.lock`).
private struct LockedFocus: NSViewRepresentable {
    let lock: AppLock
    let focus: PageFocus
    /// The page in front, asked as the lock comes and as it goes.
    let page: () -> AnyHashable

    func makeNSView(context: Context) -> Anchor { Anchor(lock: lock, focus: focus, page: page) }
    func updateNSView(_ view: Anchor, context: Context) {}
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.done() }

    final class Anchor: NSView {
        private let lock: AppLock
        private let focus: PageFocus
        private let page: () -> AnyHashable
        private weak var locked: NSWindow?

        init(lock: AppLock, focus: PageFocus, page: @escaping () -> AnyHashable) {
            self.lock = lock
            self.focus = focus
            self.page = page
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, locked == nil else { return }
            locked = window
            focus.lock(page(), in: window)
        }

        func done() {
            guard let window = locked else { return }
            // Once the page is on show again. Not if the app has locked again by then: the watch is that lock's now.
            Task { @MainActor [lock, focus, page] in if !lock.isLocked { focus.unlock(page(), in: window) } }
        }
    }
}
