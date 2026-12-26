import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A long group chat shows every message (#1073). The gateway gives a group's log oldest first and in pages; the page took the
/// first one and went on from the newest number, so what lay between was missing.
@MainActor @Suite struct GroupLogTests {
    /// A gateway's log: how long it is, and how many events fit into a page.
    private final class Log {
        var length: Int
        var fits: Int
        var asked: [Int] = []
        init(_ length: Int, fits: Int = 200) { self.length = length; self.fits = fits }

        func page(_ since: Int) -> GroupsLogResult {
            asked.append(since)
            let last = min(length, since + fits)
            return GroupsLogResult(events: GroupLogTests.events(since + 1, last), cursor: last, latestSeq: length, hasMore: last < length)
        }
    }

    nonisolated private static func events(_ first: Int, _ last: Int) -> [RoomEvent] {
        guard first <= last else { return [] }
        return (first...last).map {
            RoomEvent(roomId: "r", seq: $0, eventId: "e\($0)", kind: "message.member", actor: RoomActor(kind: "member", id: "m1"),
                      payload: ["text": .string("Message \($0)")], createdAt: Double($0))
        }
    }

    /// The numbers as runs, "1-200, 451-460": a gap, a repeat and a wrong order all show.
    private func runs(_ events: [RoomEvent]) -> String {
        var runs: [(Int, Int)] = []
        for e in events {
            if let last = runs.last, last.1 + 1 == e.seq { runs[runs.count - 1].1 = e.seq } else { runs.append((e.seq, e.seq)) }
        }
        return runs.map { "\($0.0)-\($0.1)" }.joined(separator: ", ")
    }

    @Test func aLongLogIsReadToItsEnd() async {
        let log = Log(450)
        let read = await RoomView.readOn(from: 0) { log.page($0) }
        #expect(runs(read.events) == "1-450")
        #expect(read.cursor == 450 && read.error == nil)
        #expect(log.asked == [0, 200, 400])
    }

    /// Ten pages, one after the other.
    @Test func twoThousandEventsTakeTenRequests() async {
        let log = Log(2000)
        let read = await RoomView.readOn(from: 0) { log.page($0) }
        #expect(runs(read.events) == "1-2000")
        #expect(log.asked == Array(stride(from: 0, to: 2000, by: 200)))
    }

    /// A gateway that leaves out where it came to, or whether there's more: its events count, and the next read goes on after them.
    @Test func anAnswerWithoutItsNumbersEndsIt() async throws {
        let events = try JSONValue.encode(Self.events(1, 3))
        let answers: [(String, JSONValue)] = [
            ("no has_more", ["events": events, "cursor": 3, "latest_seq": 9]),
            ("no cursor", ["events": events, "latest_seq": 9, "has_more": false]),
            ("neither", ["events": events, "latest_seq": 9]),
        ]
        for (what, answer) in answers {
            var asked = 0
            let read = await RoomView.readOn(from: 0) { _ in asked += 1; return try answer.decode() }
            #expect(runs(read.events) == "1-3" && read.cursor == 3 && asked == 1, "\(what): \(runs(read.events)), to \(read.cursor), \(asked) asked, \(read.error.map { "\($0)" } ?? "no error")")
        }
    }

    @Test func aMessageThatComesMeanwhileStandsOnce() async {
        let log = Log(450)
        let read = await RoomView.readOn(from: 0) { since in
            if since == 400 { log.length = 451 }
            return log.page(since)
        }
        let next = await RoomView.readOn(from: read.cursor) { log.page($0) }
        #expect(runs(RoomView.joined(read.events, next.events)) == "1-451")
    }

    /// A page also ends by its size, with fewer events than were asked for.
    @Test func aPageCutShortIsNotTheEnd() async {
        let log = Log(300, fits: 120)
        let read = await RoomView.readOn(from: 0) { log.page($0) }
        #expect(runs(read.events) == "1-300")
        #expect(log.asked == [0, 120, 240])
    }

    /// "There's more" with a number that stays where it was would be asked for without end.
    @Test func anAnswerThatDoesNotMoveOnEndsIt() async {
        var asked = 0
        let read = await RoomView.readOn(from: 40) { since in
            asked += 1
            // Past three it has failed, and has to end all the same.
            return GroupsLogResult(events: [], cursor: since, latestSeq: 40, hasMore: asked < 4)
        }
        #expect(asked == 1)
        #expect(read.cursor == 40 && read.events.isEmpty)
    }

    @Test func aFailureKeepsWhatCameAndTheNextReadGoesOn() async {
        let log = Log(450)
        let read = await RoomView.readOn(from: 0) { since in
            if since == 200 { throw URLError(.timedOut) }
            return log.page(since)
        }
        #expect(runs(read.events) == "1-200")
        #expect(read.cursor == 200)
        #expect(read.error != nil, "nothing says why the rest is missing")
        let next = await RoomView.readOn(from: read.cursor) { log.page($0) }
        #expect(runs(RoomView.joined(read.events, next.events)) == "1-450")
    }

    /// The poll and a send, both from the same place.
    @Test func twoReadsAtOnceShowEachEventOnce() async {
        let log = Log(12)
        let held = Self.events(1, 10)
        let poll = await RoomView.readOn(from: 10) { log.page($0) }, send = await RoomView.readOn(from: 10) { log.page($0) }
        #expect(runs(RoomView.joined(RoomView.joined(held, poll.events), send.events)) == "1-12")
    }

    @Test func aShortLogTakesOneRequest() async {
        for length in [0, 1, 200] {
            let log = Log(length)
            let read = await RoomView.readOn(from: 0) { log.page($0) }
            #expect(read.events.count == length && read.cursor == length)
            #expect(log.asked == [0], "\(length) events")
        }
    }
}
