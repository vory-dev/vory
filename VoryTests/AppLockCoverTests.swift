import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The lock's cover over the pages (`AppLock.isCovered`): there from the moment the app is in the background, gone by itself
/// with a return within the five seconds, and otherwise until its person opens the app.
@MainActor @Suite struct AppLockCoverTests {
    private let left = ContinuousClock.now

    @Test func aLaunchIsCoveredOnlyWithTheLockOn() throws {
        let on = try LocksPerson.lock().lock, off = try LocksPerson.lock(on: false).lock
        #expect(on.isCovered && !off.isCovered)
    }

    @Test func outOfSightThePagesAreCoveredAndNothingIsLockedYet() async throws {
        let (lock, _) = try await LocksPerson.openLock()
        #expect(!lock.isCovered)
        lock.didEnterBackground(at: left)
        #expect(lock.isCovered && !lock.isLocked)
    }

    /// Three trips in a row, each within the five seconds: covered each time, and open again each time.
    @Test func backWithinFiveSecondsItGoesByItself() async throws {
        let (lock, person) = try await LocksPerson.openLock()
        for (trip, seconds) in [0.0, 2, 5].enumerated() {
            let then = left + .seconds(trip * 100)
            lock.didEnterBackground(at: then)
            #expect(lock.isCovered)
            lock.willEnterForeground(at: then + .seconds(seconds))
            #expect(!lock.isCovered && !lock.isLocked)
        }
        #expect(person.asked == 1)
    }

    @Test func laterItStaysUntilItsPersonOpensTheApp() async throws {
        let (lock, _) = try await LocksPerson.openLock([.no("Canceled"), .yes])
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(60))
        #expect(lock.isCovered)
        await lock.unlock()
        #expect(lock.isCovered)
        await lock.unlock()
        #expect(!lock.isCovered)
    }

    /// The answer comes as the app has gone already: the pages stay covered out of sight.
    @Test(arguments: zip([2.0, 30], [false, true])) func openedOutOfSightItStaysCovered(away: Double, locks: Bool) async throws {
        let (lock, _) = try LocksPerson.lock([.yes])
        lock.didEnterBackground(at: left)
        await lock.unlock()
        #expect(!lock.isLocked && lock.isCovered)
        lock.willEnterForeground(at: left + .seconds(away))
        #expect(lock.isCovered == locks)
    }

    /// Turned on in Settings after a trip: the page it's turned on from isn't covered.
    @Test func turnedOnLaterItWaitsForTheNextTrip() throws {
        let (lock, _) = try LocksPerson.lock(on: false)
        lock.didEnterBackground(at: left)
        #expect(!lock.isCovered)
        lock.willEnterForeground(at: left + .seconds(60))
        lock.isEnabled = true
        #expect(!lock.isCovered)
        lock.didEnterBackground(at: left + .seconds(100))
        #expect(lock.isCovered)
    }

    @Test func turnedOffItGoes() throws {
        let (lock, _) = try LocksPerson.lock()
        lock.isEnabled = false
        #expect(!lock.isCovered)
    }
}

#if os(iOS)
/// The reply field's cursor on a return (`ComposerAwayFocus`), with the lock's cover over it. The scene comes to the front
/// and the cover goes in either order: the cursor comes back once, and never under the cover.
@MainActor @Suite(.serialized) struct CursorUnderTheCoverTests {
    /// Each test a time of its own, far after the last return that any other test or the app itself noted.
    private static var last = Date().addingTimeInterval(1_000_000)
    private let back: Date

    init() {
        Self.last += 1000
        back = Self.last
    }

    private func makeChat() throws -> ChatSession {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let rt = GatewayRuntime(connection: conn, store: ConnectionStore())
        return ChatSession(runtime: rt, storedID: "lock-" + UUID().uuidString, title: nil)
    }

    /// The bar of `chat`, which had the cursor or not, as the app has gone to the background.
    private func makeAwayBar(of chat: ChatSession, focused: Bool = true) -> ComposerAwayFocus.Bar {
        var bar = ComposerAwayFocus.Bar()
        let shown = bar.appears(wantingCursor: false, inFront: true, covered: false); #expect(!shown)
        bar.leavesFront()
        ComposerAwayFocus.leaving(focused, for: chat)
        ComposerAwayFocus.wentToBackground()
        return bar
    }

    @Test func withoutACoverItComesBackWithTheScene() throws {
        let chat = try makeChat()
        var bar = makeAwayBar(of: chat)
        let comes = bar.comesToFront(chat, covered: false, at: back); #expect(comes)
    }

    @Test(arguments: [0.1, 60]) func underTheCoverItWaitsUntilThatHasGone(after: Double) throws {
        let chat = try makeChat()
        var bar = makeAwayBar(of: chat)
        let underCover = bar.comesToFront(chat, covered: true, at: back); #expect(!underCover)
        let afterCover = bar.coverGone(chat, at: back + after); #expect(afterCover)
        let again = bar.coverGone(chat, at: back + after + 0.1); #expect(!again, "it came twice")
    }

    @Test func theCoverGoneFirstItComesOnceWithTheScene() throws {
        let chat = try makeChat()
        var bar = makeAwayBar(of: chat)
        let coverFirst = bar.coverGone(chat, at: back); #expect(!coverFirst)
        let withScene = bar.comesToFront(chat, covered: false, at: back + 0.1); #expect(withScene)
        let again = bar.coverGone(chat, at: back + 0.2); #expect(!again, "it came twice")
    }

    /// The system's question takes the scene from the front, and the answer comes before the scene is back.
    @Test func afterTheSystemsQuestionItWaitsForTheSceneToo() throws {
        let chat = try makeChat()
        var bar = makeAwayBar(of: chat)
        let underCover = bar.comesToFront(chat, covered: true, at: back); #expect(!underCover)
        bar.leavesFront()
        let beforeScene = bar.coverGone(chat, at: back + 20); #expect(!beforeScene)
        let withScene = bar.comesToFront(chat, covered: false, at: back + 20.3); #expect(withScene)
    }

    /// A bar made anew under the cover (the Duo opened, an iPad's window made wide) for a chat that had the cursor.
    @Test func aBarThatAppearsUnderTheCoverWaitsAsWell() throws {
        let chat = try makeChat()
        _ = makeAwayBar(of: chat, focused: false)
        var bar = ComposerAwayFocus.Bar()
        let shown = bar.appears(wantingCursor: true, inFront: true, covered: true); #expect(!shown)
        let afterCover = bar.coverGone(chat, at: back); #expect(afterCover)
        var open = ComposerAwayFocus.Bar()
        let openShown = open.appears(wantingCursor: true, inFront: true, covered: false); #expect(openShown)
        let again = open.coverGone(chat, at: back + 0.1); #expect(!again, "it came twice")
    }

    /// The same with the cursor there as the app left: the new bar takes over what the old one was waiting for.
    @Test func aBarMadeAnewUnderTheCoverTakesOverTheReturn() throws {
        let chat = try makeChat()
        var old = makeAwayBar(of: chat)
        let underCover = old.comesToFront(chat, covered: true, at: back); #expect(!underCover)
        var bar = ComposerAwayFocus.Bar()
        let shown = bar.appears(wantingCursor: false, inFront: true, covered: true); #expect(!shown)
        let afterCover = bar.coverGone(chat, at: back + 10); #expect(afterCover)
    }

    @Test func aChatThatHadNoCursorGetsNone() throws {
        let chat = try makeChat(), other = try makeChat()
        var bar = makeAwayBar(of: chat, focused: false)
        let underCover = bar.comesToFront(chat, covered: true, at: back); #expect(!underCover)
        let afterCover = bar.coverGone(chat, at: back + 1); #expect(!afterCover)
        // Nor does another chat than the one that had it.
        var second = makeAwayBar(of: chat)
        let otherUnder = second.comesToFront(other, covered: true, at: back + 100); #expect(!otherUnder)
        let otherAfter = second.coverGone(other, at: back + 101); #expect(!otherAfter)
    }
}
#endif
