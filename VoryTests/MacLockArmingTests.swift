#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// The Mac's lock arms with the screen and with sleep, whether a window is open or not. The notices come from the test's own
/// center and the clock is its own. The lock has the test's person in the system's place.
@MainActor @Suite struct MacLockArmingTests {
    private final class Clock { var now = ContinuousClock.now }
    private nonisolated static let dark = NSWorkspace.screensDidSleepNotification, light = NSWorkspace.screensDidWakeNotification
    private nonisolated static let asleep = NSWorkspace.willSleepNotification, awake = NSWorkspace.didWakeNotification

    /// Posts the notices one after another, `seconds` apart.
    private func post(_ names: [Notification.Name], every seconds: Double, on center: NotificationCenter, _ clock: Clock) {
        for name in names {
            center.post(name: name, object: nil)
            clock.now += .seconds(seconds)
        }
    }

    @Test(arguments: [[dark, light], [asleep, awake], [dark, asleep, awake, light]]) func itLocksWithNoWindowOpen(names: [Notification.Name]) async throws {
        let (lock, person) = try await LocksPerson.openLock()
        let center = NotificationCenter(), clock = Clock(), listener = MacSleepAway(lock: lock, away: { _ in }, now: { clock.now })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        post(names, every: 1, on: center, clock)
        #expect(!lock.isLocked, "locked within its five seconds")
        post(names, every: 60, on: center, clock)
        #expect(lock.isLocked, "nobody heard \(names.map(\.rawValue))")
        #expect(person.asked == 1, "asked with no window to ask in")
    }

    /// Posts each notice at its own second.
    private func post(_ notices: [(at: Double, name: Notification.Name)], on center: NotificationCenter, _ clock: Clock) {
        let start = clock.now
        for notice in notices {
            clock.now = start + .seconds(notice.at)
            center.post(name: notice.name, object: nil)
        }
    }

    /// The Mac wakes by itself within the five seconds, and its screen stays dark: nobody is back yet.
    @Test func awakeInTheDarkTheTripGoesOn() async throws {
        let (lock, _) = try await LocksPerson.openLock()
        let center = NotificationCenter(), clock = Clock(), listener = MacSleepAway(lock: lock, away: { _ in }, now: { clock.now })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        post([(0, Self.dark), (1, Self.asleep), (3, Self.awake)], on: center, clock)
        #expect(!lock.isLocked, "locked within its five seconds")
        post([(597, Self.light)], on: center, clock)
        #expect(lock.isLocked, "open after ten minutes with the screen dark")
    }

    /// Later than that it locks as the Mac wakes, with no word of the screen, and that was the trip: its person opens the app, and
    /// the screen's notice after it changes nothing.
    @Test func awakeInTheDarkLaterItLocksRightAway() async throws {
        let (lock, _) = try await LocksPerson.openLock([.yes])
        let center = NotificationCenter(), clock = Clock(), listener = MacSleepAway(lock: lock, away: { _ in }, now: { clock.now })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        post([(0, Self.dark), (1, Self.asleep), (60, Self.awake)], on: center, clock)
        #expect(lock.isLocked, "open in the dark after a minute")
        await lock.unlock()
        post([(60, Self.light)], on: center, clock)
        #expect(!lock.isLocked, "locked again after its person opened it")
    }

    /// The screen's notice never comes: the next dark doesn't start the time again, and the next light locks.
    @Test func theScreensNoticeMissingTheTimeGoesOn() async throws {
        let (lock, _) = try await LocksPerson.openLock()
        let center = NotificationCenter(), clock = Clock(), listener = MacSleepAway(lock: lock, away: { _ in }, now: { clock.now })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        post([(0, Self.dark), (1, Self.asleep), (3, Self.awake)], on: center, clock)
        post([(597, Self.dark), (599, Self.light)], on: center, clock)
        #expect(lock.isLocked, "the second dark started the time again")
    }

    /// The bots hold still while the screen is dark, and not for the Mac's sleep alone.
    @Test func theBotsRestWithTheScreen() {
        let center = NotificationCenter(), ambient = BotAmbient(), listener = MacSleepAway(ambient: ambient, away: { _ in })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        center.post(name: Self.asleep, object: nil)
        #expect(!ambient.displayAsleep)
        center.post(name: Self.dark, object: nil)
        #expect(ambient.displayAsleep)
        center.post(name: Self.awake, object: nil)
        #expect(ambient.displayAsleep)
        center.post(name: Self.light, object: nil)
        #expect(!ambient.displayAsleep)
    }

    /// The main window's own view, in a window off every display that's never key. The gateways can't be read, so it has no page
    /// of a gateway's and nothing connects.
    private func window(_ model: AppModel) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MacRootView().environment(model))
        window.orderBack(nil)
        return window
    }
    private func close(_ window: NSWindow) {
        window.close()
        window.contentView = nil
    }
    private func comes(_ what: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if what() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    /// The windows the test has open.
    @MainActor private final class Open { var windows: [NSWindow] = [] }

    /// Only the lock's own page asks by itself, as it comes up, and it stands in a window of its own over the main one. The
    /// main window's view asks nothing.
    @Test func lockedWithTheWindowClosedItsPageIsThereAsItOpens() async throws {
        let (lock, person) = try await LocksPerson.openLock(), domain = "dev.vory.tests.arming." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true, unreadable: true)
        let model = AppModel(store: store, lock: lock), opens = MacWindow.openMain
        defer { MacWindow.openMain = opens }
        let center = NotificationCenter(), clock = Clock(), listener = MacSleepAway(lock: lock, away: { _ in }, now: { clock.now })
        listener.start(center: center)
        defer { listener.stop(center: center) }
        // The lock's real page, which asks. Off, so that no window here is ever made the key one.
        let open = Open()
        let windows = LockedWindows(lock: lock, windows: { open.windows }, kind: { w in open.windows.last === w ? .main : .other }, isActive: { false })
        defer { windows.stop() }

        let first = window(model)
        open.windows = [first]
        windows.update()
        try await Task.sleep(for: .milliseconds(300))
        #expect(person.asked == 1, "asked while the lock is open")
        close(first)
        post([Self.dark, Self.light], every: 60, on: center, clock)
        #expect(lock.isLocked)
        windows.update()
        try await Task.sleep(for: .milliseconds(300))
        #expect(person.asked == 1, "asked with no window to ask in")
        #expect(windows.page == nil, "a lock's window with no window under it")

        let second = window(model)
        defer {
            MacLockedWindowsTests.offScreen([first, second, windows.page])
            close(second)
        }
        // Not in the list yet, so only the window's own view could ask.
        try await Task.sleep(for: .milliseconds(300))
        #expect(person.asked == 1, "the main window's view asked")
        open.windows = [first, second]
        windows.look()
        let page = try #require(windows.page, "no lock's window over the main one")
        #expect(page.parent === second)
        let asks = try await comes { person.asked == 2 }
        #expect(asks, "the window is open again without the lock's page")
        #expect(lock.isLocked)
    }
}
#endif
