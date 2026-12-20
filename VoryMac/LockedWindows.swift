import AppKit
import SwiftUI

/// Vory's other windows while the app is locked. The lock's page stands in a window of its own over the main one, and has the
/// keys. Every other window (a sheet, a question, a panel) stays open as it is and goes out of sight until the lock opens. It
/// goes by what may stay, so a window nobody thought of is hidden too. While the lock is open none of this exists.
@MainActor final class LockedWindows {
    /// What a window is at the lock: the main one gets the lock's window over it, a spared one (voice mode's, the menu bar's) has
    /// hidden its own words, and every other one goes out of sight.
    enum Kind { case main, spared, other }

    static let shared = LockedWindows(lock: AppModel.shared.lock, kind: LockedWindows.kind(of:))

    /// The windows that hide their own words at the lock (`sparedAtTheLock`).
    private static let spared = NSHashTable<NSWindow>.weakObjects()
    static func spare(_ window: NSWindow) { spared.add(window) }
    private static func kind(of window: NSWindow) -> Kind {
        // The menu bar's own item is a window too.
        if spared.contains(window) || window.level == .statusBar { return .spared }
        return window.sheetParent == nil && window.identifier?.rawValue.hasPrefix(MacWindow.main) == true ? .main : .other
    }

    /// A window out of sight, and what it was before.
    @MainActor private final class Hidden {
        weak var window: NSWindow?
        /// Vory had it at no opacity itself, and nothing has asked for it since.
        var wasUnseen: Bool
        let ignoredTheMouse: Bool, wasHiddenToAccessibility: Bool
        var watch: NSKeyValueObservation?
        init(_ window: NSWindow) {
            self.window = window
            wasUnseen = window.alphaValue == 0
            ignoredTheMouse = window.ignoresMouseEvents
            wasHiddenToAccessibility = window.isAccessibilityHidden()
        }
    }
    /// The main window's name and its picture in the Dock, as its page wants them.
    @MainActor private final class Named {
        weak var window: NSWindow?
        var title: String, subtitle: String
        let picture: NSImage?
        var watches: [NSKeyValueObservation] = []
        init(_ window: NSWindow) {
            self.window = window
            title = window.title
            subtitle = window.subtitle
            picture = window.miniwindowImage
        }
    }

    private let lock: AppLock
    private let windows: () -> [NSWindow]
    private let kind: @MainActor (NSWindow) -> Kind
    private let isActive: () -> Bool
    private let content: () -> NSView

    /// The lock's own window, while it's locked and the main one is open.
    private(set) var page: NSWindow?
    private var isCovering = false
    private var hidden: [Hidden] = []
    private var named: Named?
    private var isNaming = false
    private weak var hadTheKeys: NSWindow?
    private var observers: [any NSObjectProtocol] = []
    private var keys: Any?
    private var follows = false
    private var menuObservers: [any NSObjectProtocol] = []
    private weak var openMenu: NSMenu?

    /// Tests give their own windows, and a page that asks nothing.
    init(lock: AppLock, windows: @escaping () -> [NSWindow] = { NSApp.windows }, kind: @escaping @MainActor (NSWindow) -> Kind,
         isActive: @escaping () -> Bool = { NSApp.isActive }, content: (() -> NSView)? = nil) {
        self.lock = lock
        self.windows = windows
        self.kind = kind
        self.isActive = isActive
        self.content = content ?? { NSHostingView(rootView: MacLockPage(lock: lock)) }
    }

    // MARK: The lock

    /// Follows the lock itself, so that it's heard with the main window closed.
    func start() {
        guard !follows else { return }
        follows = true
        followMenus()
        follow()
    }
    private func follow() {
        guard follows else { return }
        update()
        withObservationTracking { _ = lock.isLocked } onChange: { [weak self] in
            // Told before the change: asked again once it's made.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.follow() } }
        }
    }

    /// The lock has closed or opened.
    func update() {
        if lock.isLocked {
            if !isCovering { begin() }
            look()
        } else if isCovering {
            end()
        }
    }

    private func begin() {
        isCovering = true
        NSApp.mainMenu?.cancelTracking()
        openMenu?.cancelTracking()
        hadTheKeys = NSApp.keyWindow.flatMap { kind($0) == .spared ? nil : $0 }
        hear(NSApplication.didUpdateNotification) { me, _ in me.look() }
        hear(NSWindow.didResizeNotification) { me, window in if let window, window === me.page?.parent { me.fit() } }
        hear(NSWindow.didBecomeKeyNotification) { me, window in if let window, me.takesTheKeys(from: window) { me.takeTheKeys() } }
        hear(NSApplication.didBecomeActiveNotification) { me, _ in
            if NSApp.keyWindow.map({ me.takesTheKeys(from: $0) }) ?? true { me.takeTheKeys() }
        }
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.hand(event)
        }
    }

    /// After each pass of events while it's locked: a window that has come up since goes out of sight too.
    func look() {
        guard isCovering else { return }
        hidden.removeAll { $0.window == nil }
        var main: NSWindow?
        for window in windows() where window !== page {
            switch kind(window) {
            // There's one. One that was closed may still be in the list beside it.
            case .main: if main?.isVisible != true { main = window }
            case .spared: break
            case .other: hide(window)
            }
        }
        if let main { name(main) }
        cover(main)
    }

    private func end() {
        unwatch()
        isCovering = false
        // Every window the app has, not only those on record: one that's left out of sight couldn't be found again.
        let all = windows().filter { $0 !== page && kind($0) == .other }
        for window in all + hidden.compactMap(\.window).filter({ w in !all.contains { $0 === w } }) { show(window) }
        hidden = []
        if let named, let window = named.window {
            window.title = named.title
            window.subtitle = named.subtitle
            window.miniwindowImage = named.picture
        }
        let main = named?.window
        named = nil
        uncover()
        if isActive(), let next = [hadTheKeys, main].compactMap({ $0 }).first(where: \.isVisible) {
            main?.makeMain()
            topSheet(of: next).makeKey()
        }
        hadTheKeys = nil
    }

    /// Ends the watching, with every window as it is now.
    func stop() {
        follows = false
        followMenus()
        unwatch()
        isCovering = false
        hidden = []
        named = nil
        uncover()
    }

    private func unwatch() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        for one in hidden { one.watch?.invalidate() }
        for watch in named?.watches ?? [] { watch.invalidate() }
    }

    /// Heard inside the notice itself, so nothing is drawn and no key handed out in between.
    private func hear(_ name: Notification.Name, _ then: @escaping @MainActor (LockedWindows, NSWindow?) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] notice in
            let window = notice.object as? NSWindow
            MainActor.assumeIsolated { if let self { then(self, window) } }
        })
    }

    // MARK: Out of sight

    private func hide(_ window: NSWindow) {
        if !hidden.contains(where: { $0.window === window }) {
            let one = Hidden(window)
            hidden.append(one)
            // Whoever gives it its opacity back (a sheet's own way in, say) doesn't bring it in sight.
            one.watch = window.observe(\.alphaValue) { [weak self, weak one] window, _ in
                MainActor.assumeIsolated {
                    guard let self, self.isCovering, window.alphaValue != 0 else { return }
                    one?.wasUnseen = false
                    window.alphaValue = 0
                }
            }
        }
        if window.alphaValue != 0 { window.alphaValue = 0 }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
        if !window.isAccessibilityHidden() { window.setAccessibilityHidden(true) }
    }

    /// Back as it was. A value from half way is never put back: Vory gives no window an opacity of its own.
    private func show(_ window: NSWindow) {
        let was = hidden.first { $0.window === window }
        guard was != nil || window.alphaValue == 0 else { return }
        if was?.wasUnseen != true { window.alphaValue = 1 }
        window.ignoresMouseEvents = was?.ignoredTheMouse ?? false
        window.setAccessibilityHidden(was?.wasHiddenToAccessibility ?? false)
    }

    /// The Window menu, the Dock and Mission Control show the window's title, and the Dock its picture.
    private func name(_ window: NSWindow) {
        if named?.window !== window {
            for watch in named?.watches ?? [] { watch.invalidate() }
            let new = Named(window)
            named = new
            // What the page behind wants meanwhile is kept for the unlock.
            let wants: @MainActor (NSWindow, Bool) -> Void = { [weak self, weak new] window, isTitle in
                guard let self, let new, self.isCovering, !self.isNaming else { return }
                if isTitle { new.title = window.title } else { new.subtitle = window.subtitle }
                self.rename(window)
            }
            new.watches = [window.observe(\.title) { window, _ in MainActor.assumeIsolated { wants(window, true) } },
                           window.observe(\.subtitle) { window, _ in MainActor.assumeIsolated { wants(window, false) } }]
            window.miniwindowImage = NSApp.applicationIconImage
        }
        rename(window)
    }
    private static let lockedTitle = "Vory"
    private func rename(_ window: NSWindow) {
        isNaming = true
        defer { isNaming = false }
        if window.title != Self.lockedTitle { window.title = Self.lockedTitle }
        if !window.subtitle.isEmpty { window.subtitle = "" }
    }

    // MARK: The lock's window

    private final class Page: NSWindow {
        // Without a title bar AppKit would give it no keys.
        override var canBecomeKey: Bool { true }
        // Copy and Paste look in the app's main window too.
        override var canBecomeMain: Bool { true }
        // An alert that stops the whole app doesn't stop the lock.
        override var worksWhenModal: Bool { true }
    }

    private func cover(_ main: NSWindow?) {
        guard let main, main.isVisible || (page?.parent === main && (main.isMiniaturized || NSApp.isHidden)) else { return uncover() }
        if page?.parent !== main {
            uncover()
            let new = Page(contentRect: place(over: main), styleMask: [.borderless], backing: .buffered, defer: false)
            new.isReleasedWhenClosed = false
            new.title = Self.lockedTitle
            new.appearance = main.appearance
            new.hasShadow = false
            new.isExcludedFromWindowsMenu = true
            // Clear, over the main window's own cover, so that window's corners stay as they are.
            new.isOpaque = false
            new.backgroundColor = .clear
            // Said outright, or a click on a clear part goes to the window below.
            new.ignoresMouseEvents = false
            new.collectionBehavior = [.fullScreenAuxiliary]
            new.contentView = content()
            main.addChildWindow(new, ordered: .above)
            page = new
            if NSApp.keyWindow.map({ takesTheKeys(from: $0) }) ?? true { takeTheKeys() }
        }
        fit()
    }
    private func uncover() {
        guard let page else { return }
        self.page = nil
        page.parent?.removeChildWindow(page)
        page.orderOut(nil)
        page.contentView = nil
    }
    /// Below the title bar, whose buttons still work.
    private func place(over main: NSWindow) -> NSRect { main.convertToScreen(main.contentLayoutRect) }
    private func fit() {
        guard let page, let main = page.parent, page.frame != place(over: main) else { return }
        page.setFrame(place(over: main), display: true)
    }

    // MARK: The keys

    /// Whether the lock's window takes the keys back from one that just got them: from Vory's own, with Vory in front. The
    /// system's question is another process's, and keeps them.
    func takesTheKeys(from window: NSWindow) -> Bool {
        isCovering && page != nil && window !== page && kind(window) != .spared && isActive()
    }
    private func takeTheKeys() {
        guard isActive(), let page else { return }
        page.makeKey()
        page.makeMain()
    }
    private func topSheet(of window: NSWindow) -> NSWindow {
        var top = window
        while let sheet = top.attachedSheet { top = sheet }
        return top
    }

    /// A key on its way to a window: the event itself if it may go on, else nil.
    func hand(_ event: NSEvent) -> NSEvent? {
        guard lock.isLocked else { return event }
        // To the menu bar itself: a window is asked for its shortcuts first, and one out of sight could take them.
        if Self.isQuitOrHide(event) {
            NSApp.mainMenu?.performKeyEquivalent(with: event)
            return nil
        }
        guard let window = event.window else { return nil }
        return window === page || kind(window) == .spared ? event : nil
    }
    static func isQuitOrHide(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch event.modifierFlags.intersection([.command, .option, .control, .shift]) {
        case .command: return key == "q" || key == "h"
        case [.command, .option]: return key == "h"
        default: return false
        }
    }

    // MARK: Open menus

    /// A menu that's open can only be closed by who has it in hand, so the one that opens is kept, weakly. Only with the lock
    /// turned on in Settings.
    func followMenus() {
        guard follows && lock.isEnabled else {
            for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
            menuObservers = []
            openMenu = nil
            return
        }
        guard menuObservers.isEmpty else { return }
        menuObservers = [true, false].map { opens in
            NotificationCenter.default.addObserver(forName: opens ? NSMenu.didBeginTrackingNotification : NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] notice in
                // Posted on the main thread, the only one the menu is used on.
                nonisolated(unsafe) let menu = notice.object as? NSMenu
                MainActor.assumeIsolated {
                    if opens { self?.openMenu = menu } else if self?.openMenu === menu { self?.openMenu = nil }
                }
            }
        }
    }

    // MARK: The sign-in a restore owes

    /// Whether the sign-in sheet is asked for. One that's up stays, with what was typed, and its window is out of sight like any
    /// other. One that isn't waits for the lock to open.
    static func asksForSignIn(isUp: Bool, owed: Bool, locked: Bool, another: Bool) -> Bool { owed && !another && (isUp || !locked) }
}

/// The lock's page: what it says and its one button. It asks once by itself, as it comes up.
private struct MacLockPage: View {
    let lock: AppLock

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 34, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Vory is locked").font(.headline)
            if let e = lock.lastError { Text(e).font(.footnote).foregroundStyle(.secondary) }
            Button("Unlock with \(lock.biometryName)") { Task { await lock.unlock() } }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await lock.unlock() }
    }
}

extension View {
    /// This view's window hides its own words at the app's lock, and stays in sight.
    func sparedAtTheLock() -> some View { background(SparesItsWindow()) }
}
private struct SparesItsWindow: NSViewRepresentable {
    private final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { LockedWindows.spare(window) }
        }
    }
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}
}
