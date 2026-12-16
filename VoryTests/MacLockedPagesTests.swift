#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Vory

/// The Mac's pages behind the app's lock: the lock lies over them and they stay mounted, so the keys have to be kept off them.
/// The windows are made here, off every display, behind all others and never key, and the lock is the test's own, with its
/// person. No key is pressed: words go in through the field's own editor.
@MainActor @Suite struct MacLockedPagesTests {
    private enum Page { case chats, board }

    private func shut(_ lock: AppLock) throws {
        lock.didEnterBackground(at: .now - .seconds(60))
        lock.willEnterForeground()
        try #require(lock.isLocked)
    }

    /// Up to two seconds for something that comes a turn later.
    private func comes(_ what: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }
    /// Time enough for a field to be turned away, when it should not be.
    private func aMoment() async throws { try await Task.sleep(for: .milliseconds(100)) }

    // MARK: A chat's composer

    @Observable @MainActor final class Words { var text = "" }

    /// A page as the window has them: a split view with the chat in it.
    private struct ChatPage: View {
        @Bindable var words: Words
        let lock: AppLock
        let focus: PageFocus
        var body: some View {
            NavigationSplitView {
                Text("Chats")
            } detail: {
                ComposerTextView(text: $words.text, placeholder: "Message", focused: .constant(false)).padding()
            }
            .modifier(FocusRestsWhileLocked(lock: lock, focus: focus, page: { Page.chats }))
        }
    }

    private func write(_ letters: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.insertText(letters, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func whatIsTypedAtTheLockStaysOutOfTheChat() async throws {
        let lock = try await LocksPerson.openLock().lock, words = Words()
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 800, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ChatPage(words: words, lock: lock, focus: PageFocus()))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let fields = try await ComposerCompositionTests.fields(in: host)
        let field = try #require(fields.first)
        #expect(PageFocus.standsInAPage(field), "a page's field isn't told from the lock's button")
        try #require(window.makeFirstResponder(field))
        write("hello", in: window)
        let written = try await comes { words.text == "hello" }
        try #require(written)

        try shut(lock)
        let left = try await comes { window.firstResponder === window }
        #expect(left, "the composer keeps the keys behind the lock")
        write(" there", in: window)
        try await aMoment()
        #expect(words.text == "hello", "typed into the chat behind the lock")

        lock.isEnabled = false
        let back = try await comes { PageFocus.holder(of: window.firstResponder) === field }
        #expect(back, "the composer didn't get the cursor back")
    }

    // MARK: The focus itself

    /// Two fields on a page, and one beside the pages, where the lock's button is.
    private func window() -> (window: NSWindow, a: NSTextField, b: NSTextField, beside: NSTextField) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let page = NSSplitView(frame: NSRect(x: 0, y: 0, width: 400, height: 150)), column = NSView(frame: page.bounds)
        let a = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24)), b = NSTextField(frame: NSRect(x: 10, y: 50, width: 200, height: 24))
        let beside = NSTextField(frame: NSRect(x: 10, y: 160, width: 200, height: 24))
        column.addSubview(a)
        column.addSubview(b)
        page.addArrangedSubview(column)
        w.contentView?.addSubview(page)
        w.contentView?.addSubview(beside)
        return (w, a, b, beside)
    }

    /// A chat opened by a link behind the lock puts the cursor in its box.
    @Test func aFieldThatAsksBehindTheLockIsTurnedAway() async throws {
        let (w, a, b, _) = window(), focus = PageFocus()
        #expect(w.makeFirstResponder(a))
        focus.lock(Page.chats, in: w)
        #expect(w.firstResponder === w)
        w.makeFirstResponder(b)
        let away = try await comes { w.firstResponder === w }
        #expect(away, "a page took the keys behind the lock")
        focus.unlock(Page.chats, in: w)
        #expect(PageFocus.holder(of: w.firstResponder) === a, "the page gets what it had, not what asked behind the lock")
    }

    /// The focus isn't taken from a view that's in none of the pages, as the lock's own button. Whether Tab gets there isn't
    /// tried here.
    @Test func whatIsNotOnAPageKeepsTheFocusAtTheLock() async throws {
        let (w, a, _, beside) = window(), focus = PageFocus()
        #expect(w.makeFirstResponder(a))
        focus.lock(Page.chats, in: w)
        #expect(w.makeFirstResponder(beside))
        try await aMoment()
        #expect(PageFocus.holder(of: w.firstResponder) === beside, "the focus was taken from a view in none of the pages")
        focus.unlock(Page.chats, in: w)
        #expect(PageFocus.holder(of: w.firstResponder) === a)
    }

    @Test func aPageThatHadNoFocusGetsNoneAsTheLockOpens() async throws {
        let (w, _, b, _) = window(), focus = PageFocus()
        focus.lock(Page.chats, in: w)
        w.makeFirstResponder(b)
        let away = try await comes { w.firstResponder === w }
        #expect(away, "a page took the keys behind the lock")
        focus.unlock(Page.chats, in: w)
        #expect(w.firstResponder === w, "a focus came back that nobody had")
        #expect(w.makeFirstResponder(b))
        try await aMoment()
        #expect(PageFocus.holder(of: w.firstResponder) === b, "the lock still holds the focus after it opened")
    }

    /// A notification can bring another page forward behind the lock. Each page still has what it had.
    @Test func anotherPageBehindTheLockTakesNobodysFocus() {
        let (w, a, _, _) = window(), focus = PageFocus()
        #expect(w.makeFirstResponder(a))
        focus.lock(Page.chats, in: w)
        #expect(focus.leave(Page.chats, in: w))
        #expect(!focus.back(Page.board, in: w))
        focus.unlock(Page.board, in: w)
        #expect(w.firstResponder === w)
        #expect(focus.leave(Page.board, in: w))
        #expect(focus.back(Page.chats, in: w))
        #expect(PageFocus.holder(of: w.firstResponder) === a)
    }
}
#endif
