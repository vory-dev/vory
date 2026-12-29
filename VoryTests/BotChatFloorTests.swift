import Foundation
import Testing
@testable import VoryCore

/// From which Hermes on a tap on a bot opens its Bot Chat, and when the gateway is asked for its version.
@MainActor struct BotChatFloorTests {
    @Test(arguments: [("0.23.3", false), ("0.23", false), ("0.9.10", false), ("v0.23.3", false),
                      ("0.23.4", true), ("v0.23.4", true), ("0.23.4rc1", true), ("0.23.10", true), ("0.24", true), ("1.0", true),
                      ("unknown", true), ("", true), (" ", true)])
    func aVersionIsNewEnoughFromTheFloorOn(version: String, holds: Bool) {
        #expect(BotChatFloor.holds(version) == holds)
    }

    @Test func noVersionCountsAsNewEnough() { #expect(BotChatFloor.holds(nil)) }

    @Test func theLineNamesTheFloor() {
        #expect(BotChatFloor.line == "With Hermes 0.23.4 or newer, a tap on this bot opens its Bot Chat.")
        #expect(BotChatFloor.version.map(String.init).joined(separator: ".") == "0.23.4")
    }

    /// Answers when it's told to, so that a late answer can be made.
    @MainActor private final class Status {
        var asked: [CheckedContinuation<String?, Never>] = []
        /// How many questions are over, with an answer or without.
        private(set) var ended = 0
        func version() async -> String? {
            let version = await withCheckedContinuation { asked.append($0) }
            ended += 1
            return version
        }
        func answer(_ version: String?, last: Bool = false) { (last ? asked.removeLast() : asked.removeFirst()).resume(returning: version) }
    }

    private func store(_ status: Status) -> BotChats {
        let chats = BotChats()
        chats.gateway = BotChats.Gateway(list: { _ in .object(["profiles": .array([])]) }, get: { _, _ in .null }, isOpen: { true },
                                         version: { await status.version() })
        return chats
    }

    /// Ten seconds at most. The test ends where it runs out, with what was there by then.
    private func until(_ what: String, _ status: Status, _ chats: BotChats, _ holds: () -> Bool) async throws {
        for _ in 0..<1000 where !holds() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(holds(), "\(what) didn't come in 10 s: \(status.asked.count) asked, version '\(chats.hermes ?? "none")'")
    }

    @Test func theVersionIsAskedOncePerConnectionAndNobodyWaitsForIt() async throws {
        let status = Status(), chats = store(status)
        #expect(chats.opensAtATap)
        chats.noteConnected()
        try await until("the question", status, chats) { status.asked.count == 1 }
        #expect(chats.opensAtATap, "a tap before the answer goes by an old version")
        status.answer("0.23.3")
        try await until("the version", status, chats) { chats.hermes == "0.23.3" }
        #expect(!chats.opensAtATap)
        chats.noteChange()
        chats.refresh()
        try await Task.sleep(for: .milliseconds(200))
        #expect(status.asked.isEmpty, "asked again on the same connection")

        // The gateway was updated between two connections. What it said last stands until it answers.
        chats.noteDropped()
        chats.noteConnected()
        try await until("the second question", status, chats) { status.asked.count == 1 }
        #expect(!chats.opensAtATap)
        status.answer("0.23.4")
        try await until("the new version", status, chats) { chats.hermes == "0.23.4" }
        #expect(chats.opensAtATap)
    }

    @Test func anAnswerOfAnEarlierConnectionDoesNotCount() async throws {
        let status = Status(), chats = store(status)
        chats.noteConnected()
        try await until("the first question", status, chats) { status.asked.count == 1 }
        chats.noteDropped()
        chats.noteConnected()
        try await until("the second question", status, chats) { status.asked.count == 2 }
        // The new connection's answer first, then the old one's, which came late.
        status.answer("0.23.6", last: true)
        try await until("the version", status, chats) { chats.hermes == "0.23.6" }
        status.answer("0.23.3")
        try await Task.sleep(for: .milliseconds(200))
        #expect(chats.hermes == "0.23.6")
    }

    /// A call that fails after a reconnect says nothing about the gateway: an old Hermes stays an old one.
    @Test func aQuestionWithoutAnAnswerKeepsTheLastVersion() async throws {
        let status = Status(), chats = store(status)
        chats.noteConnected()
        try await until("the question", status, chats) { status.asked.count == 1 }
        status.answer("0.23.3")
        try await until("the version", status, chats) { chats.hermes == "0.23.3" }
        chats.noteDropped()
        chats.noteConnected()
        try await until("the second question", status, chats) { status.asked.count == 1 }
        status.answer(nil)
        try await until("the end of the second question", status, chats) { status.ended == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(chats.hermes == "0.23.3")
        #expect(!chats.opensAtATap, "a failed call made an old Hermes count as new enough")

        // An install from source can say "unknown". That's an answer, and it counts.
        chats.noteDropped()
        chats.noteConnected()
        try await until("the third question", status, chats) { status.asked.count == 1 }
        status.answer("unknown")
        try await until("the new version", status, chats) { chats.hermes == "unknown" }
        #expect(chats.opensAtATap)
    }
}
