import Foundation
import Testing
@testable import Vory

/// Answers the lock's question in the system's place, and counts how often it was put.
@MainActor final class LocksPerson {
    private var answers: [AppLock.Answer]
    private(set) var asked = 0
    /// Its lock's settings, taken away with it. The lock holds its person, so that's after the lock's last use, in a test
    /// that fails too.
    private let settings: String

    private init(_ answers: [AppLock.Answer], settings: String) {
        self.answers = answers
        self.settings = settings
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: settings) }

    func answer() -> AppLock.Answer {
        asked += 1
        return answers.isEmpty ? .no("No answer") : answers.removeFirst()
    }

    /// A lock with settings of its own, on or off, as a launch finds it.
    static func lock(on: Bool = true, _ answers: [AppLock.Answer] = []) throws -> (lock: AppLock, person: LocksPerson) {
        let settings = "dev.vory.tests.lock." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: settings))
        let person = LocksPerson(answers, settings: settings)
        defaults.set(on, forKey: AppLock.enabledKey)
        return (AppLock(defaults: defaults, ask: { person.answer() }), person)
    }

    /// On, and opened once by its person.
    static func openLock(_ answers: [AppLock.Answer] = []) async throws -> (lock: AppLock, person: LocksPerson) {
        let made = try lock([.yes] + answers)
        await made.lock.unlock()
        try #require(!made.lock.isLocked && made.person.asked == 1)
        return made
    }
}

/// The app's lock by its rules, on a clock of the test's own and without the system's question: the five seconds in which a
/// return opens by itself, and what an answer does.
@MainActor @Suite struct AppLockTests {
    private let left = ContinuousClock.now

    @Test func aLaunchIsLockedOnlyWithTheLockOn() throws {
        let on = try LocksPerson.lock().lock, off = try LocksPerson.lock(on: false).lock
        #expect(on.isLocked && !off.isLocked)
    }

    @Test(arguments: [0.0, 2, 5]) func backWithinFiveSecondsItOpensWithoutAQuestion(seconds: Double) async throws {
        let (lock, person) = try await LocksPerson.openLock()
        lock.didEnterBackground(at: left)
        // What goes on out of sight asks for `isLocked` too: an approval answered from its notification, a sign-in.
        #expect(!lock.isLocked)
        lock.willEnterForeground(at: left + .seconds(seconds))
        #expect(!lock.isLocked && person.asked == 1)
    }

    @Test(arguments: [5.01, 60, 90_000]) func laterItsLockedUntilItsPersonOpensIt(seconds: Double) async throws {
        let (lock, _) = try await LocksPerson.openLock([.no("Canceled"), .yes])
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(seconds))
        #expect(lock.isLocked)
        await lock.unlock()
        #expect(lock.isLocked && lock.lastError == "Canceled")
        await lock.unlock()
        #expect(!lock.isLocked && lock.lastError == nil)
    }

    @Test func eachTripCountsByItself() async throws {
        let (lock, _) = try await LocksPerson.openLock()
        for trip in 0..<3 {
            let then = left + .seconds(trip * 100)
            lock.didEnterBackground(at: then)
            lock.willEnterForeground(at: then + .seconds(4))
            #expect(!lock.isLocked)
        }
    }

    @Test func leftWhileLockedItStaysLocked() throws {
        let (lock, _) = try LocksPerson.lock()
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(1))
        #expect(lock.isLocked)
    }

    /// The answer comes as the app has gone already: the trip counts all the same.
    @Test(arguments: zip([2.0, 30], [false, true])) func openedOutOfSightTheTripStillCounts(away: Double, locks: Bool) async throws {
        let (lock, _) = try LocksPerson.lock([.yes])
        lock.didEnterBackground(at: left)
        await lock.unlock()
        #expect(!lock.isLocked)
        lock.willEnterForeground(at: left + .seconds(away))
        #expect(lock.isLocked == locks)
    }

    @Test func withoutAPasscodeItOpens() async throws {
        let (lock, _) = try LocksPerson.lock([.unavailable("No passcode")])
        await lock.unlock()
        #expect(!lock.isLocked && lock.lastError == "No passcode")
    }

    @Test func withTheLockOffNothingIsLocked() throws {
        let (lock, person) = try LocksPerson.lock(on: false)
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(60))
        #expect(!lock.isLocked && person.asked == 0)
    }

    /// Turned on in Settings after a trip: the page it's turned on from stays, and the next trip counts.
    @Test func turnedOnLaterItWaitsForTheNextTrip() throws {
        let (lock, _) = try LocksPerson.lock(on: false)
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(60))
        lock.isEnabled = true
        #expect(!lock.isLocked)
        lock.didEnterBackground(at: left + .seconds(100))
        lock.willEnterForeground(at: left + .seconds(160))
        #expect(lock.isLocked)
    }

    /// A Mac's screen goes dark, and the Mac sleeps later: the trip began with the first of the two.
    @Test(arguments: zip([600.0, 2], [true, false])) func twoNoticesOfLeavingCountFromTheFirst(between: Double, locks: Bool) async throws {
        let (lock, person) = try await LocksPerson.openLock()
        lock.didEnterBackground(at: left)
        lock.didEnterBackground(at: left + .seconds(between))
        lock.willEnterForeground(at: left + .seconds(between + 2))
        #expect(lock.isLocked == locks, "away for \(between + 2) seconds")
        #expect(person.asked == 1)
    }

    /// A trip made with the lock off is over once the app is back, and doesn't count for one made after it's turned on.
    @Test func aTripWithTheLockOffIsOverOnReturn() throws {
        let (lock, _) = try LocksPerson.lock(on: false)
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(60))
        lock.isEnabled = true
        lock.didEnterBackground(at: left + .seconds(100))
        lock.willEnterForeground(at: left + .seconds(102))
        #expect(!lock.isLocked, "locked for the trip before")
    }

    /// The Mac wakes, and its screen a while after: nothing more to count from.
    @Test func aSecondNoticeOfReturningChangesNothing() async throws {
        let (lock, _) = try await LocksPerson.openLock([.yes])
        lock.didEnterBackground(at: left)
        lock.willEnterForeground(at: left + .seconds(2))
        lock.willEnterForeground(at: left + .seconds(60))
        #expect(!lock.isLocked, "locked by the second")
        lock.didEnterBackground(at: left + .seconds(100))
        lock.willEnterForeground(at: left + .seconds(160))
        try #require(lock.isLocked)
        lock.willEnterForeground(at: left + .seconds(220))
        #expect(lock.isLocked, "opened by the second")
        await lock.unlock()
        lock.willEnterForeground(at: left + .seconds(280))
        #expect(!lock.isLocked, "locked again after its person opened it")
    }

    // MARK: A question that stays up

    /// Questions that stay up until the test answers them, the oldest first.
    @MainActor private final class Questions {
        private var up: [CheckedContinuation<AppLock.Answer, Never>] = []
        private(set) var asked = 0
        func ask() async -> AppLock.Answer {
            asked += 1
            return await withCheckedContinuation { up.append($0) }
        }
        /// Answers the oldest one, and gives what follows its turn.
        func say(_ answer: AppLock.Answer) async throws {
            try #require(!up.isEmpty, "no question is up")
            up.removeFirst().resume(returning: answer)
            try await Task.sleep(for: .milliseconds(50))
        }
        /// So that none waits on after a test.
        func dismiss() {
            for question in up { question.resume(returning: .no("The test is over")) }
            up = []
        }
    }

    /// Runs `body` with a lock that's on and locked, and its questions.
    private func withQuestions(_ body: @MainActor (AppLock, Questions) async throws -> Void) async throws {
        let settings = "dev.vory.tests.lock." + UUID().uuidString, questions = Questions()
        let defaults = try #require(UserDefaults(suiteName: settings))
        defer { questions.dismiss(); UserDefaults.standard.removePersistentDomain(forName: settings) }
        defaults.set(true, forKey: AppLock.enabledKey)
        let lock = AppLock(defaults: defaults, ask: { await questions.ask() })
        try #require(lock.isLocked)
        try await body(lock, questions)
    }
    /// Puts the question and leaves it up.
    private func ask(_ lock: AppLock, _ questions: Questions) async throws {
        let before = questions.asked
        Task { await lock.unlock() }
        for _ in 0..<200 where questions.asked == before { try await Task.sleep(for: .milliseconds(5)) }
        try #require(questions.asked == before + 1)
    }
    /// Away for a minute, from `start` seconds on.
    private func away(_ lock: AppLock, from start: Double) {
        lock.didEnterBackground(at: left + .seconds(start))
        lock.willEnterForeground(at: left + .seconds(start + 60))
    }

    /// The question stays up while the app locks again: its yes isn't for this lock, and the question is put once more. With no
    /// passcode on the device it's the same.
    @Test(arguments: [AppLock.Answer.yes, .unavailable("No passcode")]) func anAnswerForAnEarlierLockAsksOnceMore(old: AppLock.Answer) async throws {
        try await withQuestions { lock, questions in
            try await ask(lock, questions)
            away(lock, from: 0)
            away(lock, from: 100)
            try await questions.say(old)
            #expect(lock.isLocked, "an answer from before opened a later lock")
            #expect(questions.asked == 2, "its person is left at the lock")
            guard questions.asked == 2 else { return }
            try await questions.say(old)
            #expect(!lock.isLocked && questions.asked == 2)
        }
    }

    @Test func aNoForAnEarlierLockIsDropped() async throws {
        try await withQuestions { lock, questions in
            try await ask(lock, questions)
            away(lock, from: 0)
            try await questions.say(.no("Canceled"))
            #expect(lock.isLocked && questions.asked == 1)
            #expect(lock.lastError == nil, "the words of an answer from before")
        }
    }

    /// Two questions are up, and the second is answered after the first has opened the app.
    @Test(arguments: [AppLock.Answer.no("Canceled"), .yes]) func anAnswerAfterItOpenedDoesNothing(second: AppLock.Answer) async throws {
        try await withQuestions { lock, questions in
            try await ask(lock, questions)
            try await ask(lock, questions)
            try await questions.say(.yes)
            try #require(!lock.isLocked)
            try await questions.say(second)
            #expect(!lock.isLocked && questions.asked == 2)
            #expect(lock.lastError == nil, "the next lock would show the words")
        }
    }

    /// The old answer comes while the app is out of sight again: nothing is asked there.
    @Test func outOfSightNothingIsAsked() async throws {
        try await withQuestions { lock, questions in
            try await ask(lock, questions)
            away(lock, from: 0)
            lock.didEnterBackground(at: left + .seconds(100))
            try await questions.say(.yes)
            #expect(lock.isLocked, "an answer from before opened a later lock")
            #expect(questions.asked == 1, "asked out of sight")
        }
    }

    @Test func turnedOffItOpens() throws {
        let (lock, _) = try LocksPerson.lock()
        lock.isEnabled = false
        #expect(!lock.isLocked)
    }
}
