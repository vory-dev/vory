import Foundation
import Testing

@testable import VoryCore

/// Which tree read answers a request, on a clock the test moves. A load (`refreshTree`, the chat list's and the
/// Projects tab's) shares the last read, running or finished, for `treeShare` after it began unless a change was
/// announced after it began or it failed; a broadcast (`requestTree`) always gets a read that begins after it, a
/// trailing one at the floor when a read ran or runs; a move's fresh read is never shared.
@MainActor
@Suite struct ProjectsStoreTreeJoinTests {
    typealias Fake = ProjectsStoreReadTests.FakeGateway

    /// Set once the call a task made has returned.
    @MainActor final class Returned { var yes = false }

    /// A store on the fake and the clock, with projects found and its first tree read done, begun at the clock's
    /// start.
    private func store(_ fake: Fake, _ clock: TestClock) async -> ProjectsStore {
        let s = ProjectsStore()
        s.gateway = fake.gateway
        s.now = { clock.now }
        s.sleep = { try await clock.sleep($0) }
        fake.lists[""] = ["projects": [["id": "p1", "name": "One"]], "active_id": nil]
        await s.refresh()
        return s
    }

    /// The gateway's grouping with one chat in one project.
    private func tree(_ chat: String, in project: String) -> JSONValue {
        .object(["projects": .array([.object(["id": .string(project), "sessionIds": .array([.string(chat)])])])])
    }

    // MARK: A load (A)

    @Test func aLoadJustAfterAFinishedReadSharesIt() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0, finished
        #expect(fake.treeCalls == 1)
        await clock.advance(0.9)
        await s.refreshTree()                         // 0.9 s after it began, no change since: answered by it
        #expect(fake.treeCalls == 1)
        await clock.advance(3)
        #expect(fake.treeCalls == 1)                  // and no trailing read
    }

    @Test func aLoadDuringARunningReadSharesIt() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(3)
        fake.holdNext = 1
        s.requestTree()                               // read 2 begins at 3 (held)
        await clock.advance(0.5)                      // inside treeShare
        let load = Task { await s.refreshTree() }     // answered by read 2
        await clock.settle()
        fake.release()
        await load.value
        await clock.advance(3)
        #expect(fake.treeCalls == 2)                  // no trailing read
    }

    @Test func aLoadJustPastTheWindowGetsATrailingReadAtTheFloor() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(1.1)
        let returned = Returned()
        let load = Task { await s.refreshTree(); returned.yes = true }
        await clock.advance(0.8)                      // 1.9: inside the floor
        #expect(fake.treeCalls == 1)
        #expect(!returned.yes)
        await clock.advance(0.2)                      // 2.1: the trailing read
        await load.value
        #expect(fake.treeCalls == 2)
    }

    @Test func aLoadAfterABroadcastDoesNotShareTheReadBeforeIt() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0, without c1
        await clock.advance(0.2)
        fake.trees[""] = tree("c1", in: "p1")         // c1 joins p1 on the gateway
        s.requestTree()                               // its broadcast, after read 1 began: a trailing read at 2
        await clock.advance(0.3)                      // 0.5: inside treeShare
        let returned = Returned()
        let load = Task { await s.refreshTree(); returned.yes = true }
        await clock.advance(1.4)                      // 1.9
        #expect(fake.treeCalls == 1)
        #expect(!returned.yes)                        // not answered by read 1
        await clock.advance(0.2)                      // 2.1
        await load.value
        #expect(fake.treeCalls == 2)
        #expect(s.membership["c1"] == "p1")
    }

    @Test func aLoadDuringARunningReadAfterABroadcastWaitsForTheTrailingRead() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(3)
        fake.holdNext = 1
        s.requestTree()                               // read 2 begins at 3 (held), without c1
        await clock.advance(0.1)
        fake.trees[""] = tree("c1", in: "p1")         // c1 joins p1 on the gateway
        s.requestTree()                               // its broadcast, 0.1 s into read 2: a trailing read
        await clock.advance(0.1)                      // 3.2
        let returned = Returned()
        let load = Task { await s.refreshTree(); returned.yes = true }
        await clock.settle()
        fake.release()                                // read 2 ends at 3.2, without c1
        await clock.settle()
        #expect(fake.treeCalls == 2)
        #expect(!returned.yes)                        // not answered by read 2, which began before the change
        await clock.advance(1.7)                      // 4.9: inside the floor from read 2
        #expect(fake.treeCalls == 2)
        #expect(!returned.yes)
        await clock.advance(0.2)                      // 5.1: the trailing read
        await load.value
        #expect(fake.treeCalls == 3)
        #expect(s.membership["c1"] == "p1")
    }

    @Test func aLoadDoesNotShareAReadThatFailed() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(3)
        fake.failTrees = true
        s.requestTree()                               // read 2 begins at 3 and fails
        await clock.settle()
        #expect(fake.treeCalls == 2)
        fake.failTrees = false
        fake.trees[""] = tree("c1", in: "p1")
        await clock.advance(0.5)                      // 3.5: inside treeShare
        let returned = Returned()
        let load = Task { await s.refreshTree(); returned.yes = true }
        await clock.advance(1.4)                      // 4.9: inside the floor from read 2
        #expect(fake.treeCalls == 2)
        #expect(!returned.yes)                        // not answered by the failed read
        await clock.advance(0.2)                      // 5.1: the trailing read, a retry
        await load.value
        #expect(fake.treeCalls == 3)
        #expect(s.membership["c1"] == "p1")
    }

    // MARK: A broadcast

    @Test func aBroadcastJustAfterAFinishedReadStillGetsItsReadAtTheFloor() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0, finished
        await clock.advance(0.5)
        s.requestTree()                               // a trailing read at 2, not read 1
        await clock.advance(1.4)                      // 1.9
        #expect(fake.treeCalls == 1)
        await clock.advance(0.2)                      // 2.1
        #expect(fake.treeCalls == 2)
    }

    /// A3: a broadcast never joins a read under way; it began before the change.
    @Test func aBroadcastDuringARunningReadGetsATrailingReadAtTheFloor() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(3)
        fake.holdNext = 1
        s.requestTree()                               // read 2 begins at 3 (held), without c1
        await clock.advance(0.1)
        fake.trees[""] = tree("c1", in: "p1")         // c1 joins p1 on the gateway
        s.requestTree()                               // its broadcast, 0.1 s into read 2
        fake.release()
        await clock.settle()
        #expect(fake.treeCalls == 2)
        #expect(s.membership["c1"] == nil)            // read 2 began before the change
        await clock.advance(1.8)                      // 4.9: inside the floor from read 2
        #expect(fake.treeCalls == 2)
        await clock.advance(0.2)                      // 5.1: the trailing read
        #expect(fake.treeCalls == 3)
        #expect(s.membership["c1"] == "p1")
    }

    // MARK: `projects.changed` (A2: requestTree, then refresh())

    @Test func aProjectsChangePastTheFloorIsReadOnceAfterIt() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(3)
        fake.trees[""] = tree("c1", in: "p1")         // the change, before its broadcast
        s.requestTree()                               // read 2 begins now
        await s.refresh()                             // its load shares read 2
        #expect(fake.treeCalls == 2)
        #expect(s.membership["c1"] == "p1")
    }

    @Test func aProjectsChangeInsideTheFloorWaitsForTheTrailingRead() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0
        await clock.advance(0.5)
        fake.trees[""] = tree("c1", in: "p1")
        s.requestTree()                               // inside the floor: a trailing read at 2
        let returned = Returned()
        let refresh = Task { await s.refresh(); returned.yes = true }
        await clock.advance(1.4)                      // 1.9
        #expect(fake.treeCalls == 1)
        #expect(!returned.yes)                        // not answered by read 1
        await clock.advance(0.2)                      // 2.1
        await refresh.value
        #expect(fake.treeCalls == 2)
        #expect(s.membership["c1"] == "p1")
    }

    // MARK: A move

    @Test func aFreshRequestIsNeverShared() async {
        let clock = TestClock(), fake = Fake()
        let s = await store(fake, clock)              // read 1 at 0, finished
        await clock.advance(0.1)
        await s.refreshTreeFresh()                    // read at once: never shared, past the floor
        #expect(fake.treeCalls == 2)
    }
}
