import AppKit
import SwiftUI

/// Force click: a firmer press on the trackpad. AppKit reports it as a pressure event to the
/// view under the pointer, which SwiftUI does not surface, so a local event monitor watches for
/// the second stage and looks the pointer up among the views that asked (`onForceClick`), by
/// the frames they last reported. One fire per press.
@MainActor
final class ForceClickMonitor {
    static let shared = ForceClickMonitor()
    private var targets: [UUID: (frame: CGRect, action: () -> Void)] = [:]
    private var monitor: Any?
    private var fired = false

    func register(_ id: UUID, frame: CGRect, action: @escaping () -> Void) {
        targets[id] = (frame, action)
        start()
    }

    func unregister(_ id: UUID) { targets[id] = nil }

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.pressure, .leftMouseUp]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return consumed ? nil : event
        }
    }

    /// True when the event is consumed: the mouse-up that ends a force click, so the row under
    /// it does not open as well.
    @discardableResult
    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseUp { defer { fired = false }; return fired }
        guard event.stage == 2, !fired, let window = event.window, let content = window.contentView else { return false }
        // SwiftUI's global frames hang from the window's top-left; AppKit's point is from the bottom-left.
        let inContent = content.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: inContent.x, y: content.isFlipped ? inContent.y : content.bounds.height - inContent.y)
        guard let action = action(at: point, in: window) else { return false }
        fired = true
        action()
        return false
    }

    /// What a press at `point` runs, in SwiftUI's global frame. The views that ask are the main window's: a sheet over it and
    /// the voice window have frames of their own, which mean nothing here.
    func action(at point: CGPoint, in window: NSWindow) -> (() -> Void)? {
        guard window.identifier?.rawValue.hasPrefix(MacWindow.main) == true else { return nil }
        return targets.values.first { $0.frame.contains(point) }?.action
    }
}

private struct ForceClickModifier: ViewModifier {
    let action: () -> Void
    @State private var id = UUID()
    @State private var frame: CGRect?
    /// A resting page stays mounted behind the one on show, and its views keep their frames: a press there isn't for them.
    @Environment(\.macPageShown) private var pageShown

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { now in
                frame = now
                listen(shown: pageShown)
            }
            .onChange(of: pageShown) { _, shown in listen(shown: shown) }
            .onDisappear { ForceClickMonitor.shared.unregister(id) }
    }

    private func listen(shown: Bool) {
        if shown, let frame { ForceClickMonitor.shared.register(id, frame: frame, action: action) } else { ForceClickMonitor.shared.unregister(id) }
    }
}

extension View {
    /// Runs `action` on a force click over this view.
    func onForceClick(perform action: @escaping () -> Void) -> some View { modifier(ForceClickModifier(action: action)) }
}
