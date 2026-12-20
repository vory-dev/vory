import AppKit

/// Vory's other windows while the app is locked. This copy does nothing with them yet.
@MainActor final class LockedWindows {
    /// What a window is at the lock: the main one gets the lock's window over it, a spared one (voice mode's, the menu bar's) has
    /// hidden its own words, and every other one goes out of sight.
    enum Kind { case main, spared, other }

    /// The lock's own window, while it's locked and the main one is open.
    private(set) var page: NSWindow?

    init(lock: AppLock, windows: @escaping () -> [NSWindow] = { NSApp.windows }, kind: @escaping @MainActor (NSWindow) -> Kind,
         isActive: @escaping () -> Bool = { NSApp.isActive }, content: (() -> NSView)? = nil) {}

    /// The lock has closed or opened.
    func update() {}
    /// After each pass of events while it's locked: a window that has come up since goes out of sight too.
    func look() {}
    /// A key on its way to a window: the event itself if it may go on, else nil.
    func hand(_ event: NSEvent) -> NSEvent? { event }
    static func isQuitOrHide(_ event: NSEvent) -> Bool { false }
    /// Whether the lock's window takes the keys back from one that just got them.
    func takesTheKeys(from window: NSWindow) -> Bool { false }
    /// Ends the watching, with every window as it is now.
    func stop() {}

    /// Whether the sign-in sheet is asked for: today's condition, which closes it at the lock.
    static func asksForSignIn(isUp: Bool, owed: Bool, locked: Bool, another: Bool) -> Bool { owed && !locked && !another }
}
