#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Vory

/// A firm press on the trackpad goes to the row that's seen. The pages that were visited stay mounted behind the one on show,
/// and their rows keep their frames. The window is made here, off every display, and never key.
@MainActor @Suite struct MacFirmPressTests {
    @Observable @MainActor final class Page { var shown = true }

    private struct Row: View {
        let page: Page
        let x: CGFloat
        let pressed: () -> Void
        var body: some View {
            Color.clear.frame(width: 100, height: 100).onForceClick(perform: pressed).environment(\.macPageShown, page.shown)
                .padding(.leading, x).frame(width: 400, height: 100, alignment: .leading)
        }
    }

    private func window(_ id: String, _ content: NSView? = nil) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 400, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.identifier = NSUserInterfaceItemIdentifier(id)
        if let content { w.contentView = content }
        return w
    }

    /// Up to two seconds for something that comes a turn later.
    private func comes(_ what: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    /// The row doesn't move as its page rests and comes back, so nothing else tells where it is.
    @Test func aRowOnARestingPageTakesNoFirmPress() async throws {
        let page = Page(), monitor = ForceClickMonitor.shared, point = CGPoint(x: 50, y: 50)
        var presses = 0
        let main = window(MacWindow.main, NSHostingView(rootView: Row(page: page, x: 0) { presses += 1 }))
        main.orderBack(nil)
        defer { main.close() }
        let found = try await comes { monitor.action(at: point, in: main) != nil }
        try #require(found)
        monitor.action(at: point, in: main)?()
        #expect(presses == 1)
        page.shown = false
        let gone = try await comes { monitor.action(at: point, in: main) == nil }
        #expect(gone, "a row on a resting page takes a firm press")
        page.shown = true
        let back = try await comes { monitor.action(at: point, in: main) != nil }
        #expect(back, "a row that came back without moving takes no firm press")
    }

    /// A sheet and the voice window have frames of their own. The row stands beside the other test's: both are known to the one
    /// monitor.
    @Test func aPressInAnotherWindowIsNotForARow() async throws {
        let monitor = ForceClickMonitor.shared, point = CGPoint(x: 250, y: 50)
        let main = window(MacWindow.main, NSHostingView(rootView: Row(page: Page(), x: 200) {}))
        main.orderBack(nil)
        defer { main.close() }
        let found = try await comes { monitor.action(at: point, in: main) != nil }
        try #require(found)
        #expect(monitor.action(at: point, in: window(MacWindow.voice)) == nil, "a firm press in the voice window finds a row")
        let sheet = window("")
        sheet.identifier = nil
        #expect(monitor.action(at: point, in: sheet) == nil, "a firm press in a sheet finds a row")
    }
}
#endif
