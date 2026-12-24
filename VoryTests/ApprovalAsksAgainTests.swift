#if os(iOS)
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// An Approve or Deny from outside the chat is asked about once more on the chat's page: at every press, and only while its
/// approval waits in the chat.
@MainActor @Suite(.serialized) struct ApprovalAsksAgainTests {
    @Test func noQuestionForAnApprovalThatsGone() async throws {
        try await ApprovalPage.run { p in
            try await p.open()
            try await p.put([ApprovalPage.restart])
            p.ask("once", ApprovalPage.clear)
            let seen = await p.watch()
            try #require(seen == [[]], "a question came up for an approval that isn't there: \(seen)")
            // The page does hear: about the one that waits it asks.
            p.ask("once", ApprovalPage.restart)
            _ = try await p.question("once", for: ApprovalPage.restart)
        }
    }

    @Test func theSameAnswerAsksOnceItsApprovalIsThere() async throws {
        try await ApprovalPage.run { p in
            try await p.open()
            p.ask("once", ApprovalPage.clear)
            let before = await p.watch()
            try #require(before == [[]], "a question came up for an approval that isn't there: \(before)")
            try await p.put([ApprovalPage.clear])
            try #require(ApprovalPage.up.isEmpty, "a question came up with nothing pressed: \(ApprovalPage.up)")
            p.ask("once", ApprovalPage.clear)
            _ = try await p.question("once", for: ApprovalPage.clear)
        }
    }

    @Test func theSameAnswerTwiceIsOneQuestion() async throws {
        try await ApprovalPage.run { p in
            try await p.open()
            try await p.put([ApprovalPage.clear])
            p.ask("once", ApprovalPage.clear)
            let question = try await p.question("once", for: ApprovalPage.clear)
            p.ask("once", ApprovalPage.clear)
            let seen = await p.watch()
            #expect(seen == [[question]], "pressed again, the question went from \(question) to \(seen)")
        }
    }

    @Test func aRequestMadeBeforeThePageIsAskedOnIt() async throws {
        try await ApprovalPage.run { p in
            try await p.put([ApprovalPage.clear])
            p.ask("once", ApprovalPage.clear)
            try #require(ApprovalPage.up.isEmpty, "a question came up with no page for it: \(ApprovalPage.up)")
            try await p.open()
            _ = try await p.question("once", for: ApprovalPage.clear)
        }
    }

    @MainActor private final class Told { var times = 0 }

    /// Without a page: the same answer again is told to whoever reads the request, and isn't the one before.
    @Test func theSameAnswerAgainIsAnotherRequest() {
        let model = AppModel()
        func press() { model.approvalConfirm = ApprovalConfirm(storedID: "s", cardID: "c", choice: "once") }
        let told = Told()
        press()
        let first = model.approvalConfirm
        withObservationTracking { _ = model.approvalConfirm } onChange: { MainActor.assumeIsolated { told.times += 1 } }
        press()
        #expect(told.times == 1, "the same answer again was told \(told.times) time(s)")
        #expect(model.approvalConfirm != first, "the same answer again is the request from before")
    }
}
#endif
