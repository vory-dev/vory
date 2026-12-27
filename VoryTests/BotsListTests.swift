import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// The Bots tab's list: its order, its short time, a group's last message, and where its rows stand (#725).
@MainActor
@Suite struct BotsListTests {
    private func bot(_ name: String) -> BotsEntry { .bot(ProfileInfo(name: name)) }
    private func group(_ id: String, seq: Int? = nil) -> BotsEntry { .group(room(id, seq: seq)) }
    private func room(_ id: String = "r", seq: Int? = nil) -> Room {
        Room(roomId: id, name: id, members: [RoomMember(memberId: "m1", profile: "quill", handle: "quill", displayName: "Quill"),
                                             RoomMember(memberId: "m2", handle: "pixel")], updatedAt: 5, latestSeq: seq)
    }
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    // MARK: The order

    @Test func newestFirstAndThoseWithoutATimeAfterThem() {
        let times: [String: Date] = ["bot.a": at(10), "bot.c": at(30), "group.g": at(20), "bot.d": at(10)]
        let entries = [bot("a"), bot("b"), bot("c"), bot("d"), group("g"), group("h")]
        #expect(BotsEntry.newestFirst(entries) { times[$0.id] }.map(\.id) == ["bot.c", "group.g", "bot.a", "bot.d", "bot.b", "group.h"])
        #expect(BotsEntry.newestFirst(entries) { _ in nil } == entries)
    }

    /// The rows stay as they were set, whatever has come since. What's new goes under them.
    @Test func noRowMovesByItself() {
        let entries = [bot("new"), bot("c"), bot("b"), bot("a")]
        #expect(BotsEntry.rows(entries, order: ["bot.a", "bot.gone", "bot.b", "bot.c"]).map(\.id) == ["bot.a", "bot.b", "bot.c", "bot.new"])
        #expect(BotsEntry.rows(entries, order: []) == entries)
        #expect(BotsEntry.rows(entries, order: [], leavingOut: ["bot.c", "bot.a"]).map(\.id) == ["bot.new", "bot.b"])
        #expect(BotsEntry.rows(entries + [group("Band")], order: [], search: "B").map(\.id) == ["bot.b", "group.Band"])
    }

    /// A first start: nothing is known, and the bots, their times and the groups come one after another. The first ones there set the order, and
    /// what comes since goes under them. The answers sort it once, if no finger is on the list.
    @Test func theFirstOnesSetTheOrder() {
        var order = BotsOrder()
        order.cameToFront([])
        order.add(["ada", "gizmo"])
        #expect(order.ids == ["ada", "gizmo"], "nothing holds the rows")
        order.add(["gizmo", "ada", "group"])
        #expect(order.ids == ["ada", "gizmo", "group"], "a row moved by itself")
        #expect(order.isNew, "the first answer would move the rows")
        order.answered(["gizmo", "group", "ada"], isCalm: true)
        #expect(order.ids == ["gizmo", "group", "ada"])
        #expect(!order.isNew, "a later answer wouldn't move them")
        order.answered(["ada", "group", "gizmo"], isCalm: true)
        #expect(order.ids == ["gizmo", "group", "ada"], "sorted a second time")
    }

    /// The answers come while a finger is on the list, or it's scrolled: nothing moves until the list rests at its top. Then it's sorted, once.
    @Test(arguments: [false, true]) func nothingMovesUnderAFinger(byPull: Bool) {
        var order = BotsOrder()
        order.cameToFront(["ada", "gizmo"])
        if byPull { order.answered(["ada", "gizmo"], isCalm: true) }
        order.rested(["gizmo", "ada"])
        #expect(order.ids == ["ada", "gizmo"], "sorted without an answer")
        order.answered(["gizmo", "ada"], byPull: byPull, isCalm: false)
        #expect(order.ids == ["ada", "gizmo"], "a row moved under the finger")
        #expect(!order.isNew, "the rows would jump in front of the person")
        order.rested(["gizmo", "ada"])
        #expect(order.ids == ["gizmo", "ada"], "never sorted")
        order.rested(["ada", "gizmo"])
        #expect(order.ids == ["gizmo", "ada"], "sorted a second time")
    }

    /// Each bot once and each group once: a group of the same bots adds one row, and a group can have a bot's name.
    @Test func eachIsThereOnce() async throws {
        let p = try TwoBots(answers: [ProfilesAnswer.self])
        p.rt.botsKept.attach(p.rt)
        #expect(BotsEntry.all(on: p.rt, archived: []).isEmpty, "bots that no answer has named")
        #expect(p.rt.botsKept.groups == nil)
        p.rt.botsKept.take(groups: [room("ada"), room("old")], driver: false)
        #expect(BotsEntry.all(on: p.rt, archived: ["old"]).map(\.id) == ["group.ada"])
        ProfilesAnswer.set(p.host, #"{"profiles": [{"name": "ada"}, {"name": "gizmo"}]}"#)
        await p.rt.loadProfiles()
        try #require(p.rt.profilesLoaded, "NOT TESTED: the bots never came")
        #expect(BotsEntry.all(on: p.rt, archived: ["old"]).map(\.id) == ["bot.ada", "bot.gizmo", "group.ada"])
        #expect(group("ada").time(on: p.rt) == at(5))
        p.rt.botsKept.take(.init(words: "Quill: Hi", at: at(3), seq: 2), of: room("ada"))
        #expect(group("ada").time(on: p.rt) == at(3), "a group goes by its last message")
    }

    // MARK: The time

    private func calendar() throws -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        return c
    }
    private func spaced(_ words: String) -> String { words.replacing("\u{202F}", with: " ") }

    nonisolated static let times: [(day: Int, hour: Int, minute: Int, american: String, german: String)] = [
        (24, 17, 44, "5:44 PM", "17:44"), (24, 0, 0, "12:00 AM", "00:00"), (23, 23, 59, "Yesterday", "Yesterday"),
        (22, 23, 59, "Tuesday", "Dienstag"), (18, 0, 1, "Friday", "Freitag"), (17, 23, 59, "12/17/26", "17.12.26"),
    ]
    /// December 24, 2026, is a Thursday.
    @Test(arguments: Self.times) func theTimeIsShort(one: (day: Int, hour: Int, minute: Int, american: String, german: String)) throws {
        for (locale, words) in [("en_US", one.american), ("de_DE", one.german)] {
            let c = try calendar()
            let now = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 18)))
            let then = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: one.day, hour: one.hour, minute: one.minute)))
            #expect(spaced(BotsEntry.short(then, now: now, in: c, for: Locale(identifier: locale))) == words)
        }
    }

    // MARK: A group's last message

    /// A gateway's log: oldest first after a number, at most `limit` events and `fits` of them in a page.
    @MainActor private final class Log {
        var kinds: [Int: String] = [:]
        let length: Int, fits: Int
        private(set) var asked: [String] = []
        init(_ length: Int, fits: Int = 500) { (self.length, self.fits) = (length, fits) }

        func page(_ since: Int, _ limit: Int) throws -> GroupsLogResult {
            asked.append("\(since)+\(limit)")
            if since > length || since < 0 { throw RPCError(code: 4000, message: "since_seq is out of range") }
            let last = min(length, since + min(limit, fits))
            let events = since < last ? (since + 1...last).map { n in
                RoomEvent(roomId: "r", seq: n, eventId: "e\(n)", kind: kinds[n] ?? "message.member", actor: RoomActor(kind: "member", id: "m1"),
                          payload: ["text": .string("Message \(n)")], createdAt: Double(n))
            } : []
            return GroupsLogResult(events: events, cursor: last, latestSeq: length, hasMore: last < length)
        }
        /// These hold no message.
        func quiet(_ numbers: ClosedRange<Int>) -> Log { for n in numbers { kinds[n] = "room.activity" }; return self }
    }

    @Test func aLongGroupShowsItsNewestMessage() async throws {
        let log = Log(60)
        #expect(try await room(seq: 60).lastMessage(log: log.page)?.seq == 60)
        #expect(log.asked == ["20+40"])
    }

    @Test func aShortOneIsReadFromItsStart() async throws {
        let log = Log(3).quiet(3...3)
        #expect(try await room(seq: 3).lastMessage(log: log.page)?.seq == 2)
        #expect(log.asked == ["0+40"])
        let none = Log(3).quiet(1...3)
        #expect(try await room(seq: 3).lastMessage(log: none.page) == nil)
        #expect(none.asked == ["0+40"], "a log that's here whole is asked for again")
    }

    /// The list doesn't give its newest number: the answer does.
    @Test func withoutItsNumberItAsksTwice() async throws {
        let log = Log(100)
        #expect(try await room().lastMessage(log: log.page)?.seq == 100)
        #expect(log.asked == ["0+40", "60+40"])
        let short = Log(12)
        #expect(try await room().lastMessage(log: short.page)?.seq == 12)
        #expect(short.asked == ["0+40"])
    }

    /// A page can end before the newest event. The one after it is asked for once, and if that ends early too, the reading was cut short.
    @Test func aPageThatEndsEarly() async throws {
        let two = Log(60, fits: 25)
        #expect(try await room(seq: 60).lastMessage(log: two.page)?.seq == 60)
        #expect(two.asked == ["20+40", "45+40"])
        let quiet = Log(60, fits: 25).quiet(46...60)
        #expect(try await room(seq: 60).lastMessage(log: quiet.page)?.seq == 45)
        let many = Log(60, fits: 10)
        await #expect(throws: LogCutShort.self) { try await room(seq: 60).lastMessage(log: many.page) }
        #expect(many.asked == ["20+40", "30+40"])
    }

    /// Forty events without a message: what's known stays, and nothing older is asked for.
    @Test func fortyEventsWithoutAMessage() async throws {
        let log = Log(300).quiet(200...300)
        #expect(try await room(seq: 300).lastMessage(log: log.page) == nil)
        #expect(log.asked == ["260+40"])
    }

    /// More events than two pages hold: the row keeps its words, and the group doesn't count as read. The next look asks again, once.
    @Test func aReadingCutShortIsTriedAgain() async throws {
        let p = try TwoBots(), kept = p.rt.botsKept, r = room(seq: 60), many = Log(60, fits: 10)
        kept.take(groups: [r], driver: nil)
        kept.take(.init(words: "Quill: Old words", at: at(3), seq: 5, upTo: 5), of: r)
        await kept.readLast(of: r, log: many.page)
        #expect(kept.groupSaid["r"] == .init(words: "Quill: Old words", at: at(3), seq: 5, upTo: 5))
        #expect(many.asked == ["20+40", "30+40"])
        // The gateway's pages hold more by now.
        let whole = Log(60)
        await kept.readLast(of: r, log: whole.page)
        #expect(whole.asked == ["20+40"] && kept.groupSaid["r"]?.words == "Quill: Message 60", "asked \(whole.asked), kept \(kept.groupSaid["r"]?.words ?? "nothing")")
        // That one was read to its end, so nothing is asked again.
        await kept.readLast(of: r, log: whole.page)
        #expect(whole.asked == ["20+40"] && kept.groupSaid["r"]?.upTo == 60, "asked \(whole.asked), up to \(kept.groupSaid["r"]?.upTo ?? -1)")
    }

    @Test func whoSaidIt() {
        func event(_ kind: String, _ who: String) -> RoomEvent {
            RoomEvent(roomId: "r", seq: 1, eventId: "e", kind: kind, actor: RoomActor(kind: "member", id: who), payload: [:], createdAt: 1)
        }
        #expect(room().speaker(of: event("message.user", "m1")) == "You")
        #expect(room().speaker(of: event("message.member", "m1")) == "Quill")
        #expect(room().speaker(of: event("message.member", "pixel")) == "pixel")
        #expect(room().memberNames == "Quill, pixel")
        #expect(room(seq: 7).since(last: 40) == 0 && room(seq: 70).since(last: 40) == 30 && room().since(last: 40) == 0)
    }

    // MARK: No groups, or none known

    /// Only a gateway that doesn't know the call, or an empty list, has no groups.
    @Test(arguments: ["groups.capabilities", "groups.list"], [RPCError.methodNotFound, 5000])
    func aFailureIsNotAnEmptyList(call: String, code: Int) async {
        var shown: [String] = []
        await BotsView.read(canRename: { false }, call: { method, _ in
            if method == call { throw RPCError(code: code, message: "It failed") }
            return ["driver": true]
        }, inUse: { true }) { part in
            switch part {
            case .canRename: break
            case .groups(let rooms, _): shown.append("groups \(rooms.count)")
            case .error(let words): shown.append(words ?? "no error")
            }
        }
        #expect(shown == (code == RPCError.methodNotFound ? ["groups 0", "no error"] : ["It failed"]))
    }

    #if os(iOS)
    // MARK: Where the rows stand

    /// The open Duo on its side with its strip, flat and half open, and an iPad: the room left and right is the same, and the strip and the
    /// fold are kept free.
    @Test func theRowsEndAtTheStripAndAtTheFold() {
        let duo = CGRect(x: 0, y: 0, width: 867, height: 669)
        let flat = BotsColumn.margins(frame: duo, strip: 84, wide: true, fold: nil)
        #expect(flat.leading == 73.5 && flat.trailing == 157.5)
        #expect(951 - flat.trailing <= 867)
        let book = BotsColumn.margins(frame: duo, strip: 84, wide: true, fold: CGRect(x: 456, y: 0, width: 39, height: 669))
        #expect(book.leading == 0 && 951 - book.trailing == 456)
        let phone = BotsColumn.margins(frame: CGRect(x: 0, y: 0, width: 402, height: 874), strip: 0, wide: false, fold: nil)
        #expect(phone == (0, 0))
    }
    #endif
}
