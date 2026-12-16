import Testing
@testable import VoryCore

private func row(_ id: String, pinned: Bool? = false, archived: Bool? = false) -> StoredSession {
    StoredSession(id: id, title: id, pinned: pinned, archived: archived)
}

/// The fence (#963): edits made on this device the gateway has not been heard agreeing to.
/// A delete, a pin or a project move shows at once and survives however many answers taken
/// before the write arrive afterwards; an answer that agrees (or, for a delete, leaves the chat
/// out) proves the edit and ends the fence. Pure arithmetic on the register, no gateway, no clock.
@MainActor
@Suite("The mutation fence (#963)")
struct GhostRowFenceTests {
    private func register() -> PendingMutations { PendingMutations() }

    @Test func aStaleAnswerCannotReBakeADeletedChat() {
        let m = register()
        m.fenceDeletion("gone")
        let baked = PendingMutations.overlay(m.edits, on: [row("gone"), row("kept")])
        #expect(baked.map(\.id) == ["kept"], "the ghost of a chat deleted here drops out of even the stalest answer")
    }

    @Test func anAnswerThatLeavesTheChatOutIsTheProofAndHealsTheFence() {
        let m = register()
        m.fenceDeletion("gone")
        m.listProved(by: [row("kept")])
        #expect(m.edits.isEmpty, "an answer that left the chat out proves the delete")
        let after = PendingMutations.overlay(m.edits, on: [row("gone")])
        #expect(after.map(\.id) == ["gone"], "after the proof, a chat of that id in a later answer is the gateway's truth, and shows")
    }

    @Test func anAnswerThatStillListsTheChatKeepsTheFence() {
        let m = register()
        m.fenceDeletion("gone")
        m.listProved(by: [row("gone"), row("kept")])
        #expect(m.edits["gone"]?.deleted == true, "a list still holding the chat was taken before the delete: not proof")
    }

    @Test func aRefusedDeleteClearsAndTheRowIsTheServersAgain() {
        let m = register()
        m.fenceDeletion("x")
        m.undo("x")
        #expect(m.edits.isEmpty, "the gateway refused (#467): its answer wins and the row may show")
    }

    @Test func aClosingRowShowsTheChatAsItWas() {
        // The swipe or menu is still closing (#372): an answer that lands in the wait shows the
        // chat as it was, so the move plays out after the close, in one animated step.
        let m = register()
        m.beginClose("c", pinned: false, archived: false)
        let baked = PendingMutations.overlay(m.edits, on: [row("c", pinned: true)])
        #expect(baked.first?.pinned == false, "the pin holds until the row has moved (#372)")
        m.listProved(by: [row("c", pinned: true)])
        #expect(m.edits["c"]?.closing == true, "a row whose edit is not applied yet is not proof yet")
    }

    @Test func anAppliedEditShowsAgainstAStaleAnswer() {
        let m = register()
        m.commit("p", pinned: true, archived: nil)
        let baked = PendingMutations.overlay(m.edits, on: [row("p", pinned: false)])
        #expect(baked.first?.pinned == true, "the pin the person made shows, not the stale answer's")
    }

    @Test func anAgreeingAnswerClearsThePinAndTheServerWinsAfterwards() {
        let m = register()
        m.commit("p", pinned: true, archived: nil)
        m.listProved(by: [row("p", pinned: true)])
        #expect(m.edits.isEmpty, "an answer that agrees ends the fence")
        let later = PendingMutations.overlay(m.edits, on: [row("p", pinned: false)])
        #expect(later.first?.pinned == false, "a later answer (unpinned elsewhere, on another device) is the truth now")
    }

    @Test func aDisagreeingAnswerKeepsThePinAcrossTheCrossing() {
        let m = register()
        m.commit("p", pinned: true, archived: nil)
        m.listProved(by: [row("p", pinned: false)])
        #expect(m.edits["p"]?.pinned == true, "an answer taken before the write proves nothing")
        let again = PendingMutations.overlay(m.edits, on: [row("p", pinned: false)])
        #expect(again.first?.pinned == true, "and the fence paints the pin again: the one cached crossing is never shown")
    }

    @Test func anAnswerThatOmitsAnArchivedChatProvesNothing() {
        // A Hermes lists archived chats only when asked (#474): absence proves a delete, never a flag.
        let m = register()
        m.commit("a", pinned: nil, archived: true)
        m.listProved(by: [row("kept")])
        #expect(m.edits["a"]?.archived == true, "a chat the list hides while Archived is off is not proof")
    }

    @Test func anEditWithNoFieldToHoldArmsNothing() {
        let m = register()
        m.commit("t", pinned: nil, archived: nil)
        #expect(m.edits.isEmpty, "an edit that only renames cannot flip back and arms no fence")
    }

    @Test func aPatchedRowTheGatewayHasLostIsFencedLikeADeletedOne() {
        let m = register()
        m.beginClose("g", pinned: false, archived: false)
        m.fenceLoss("g")
        #expect(m.edits["g"] == PendingEdit(deleted: true), "a 404's row drops out of every later answer")
        #expect(PendingMutations.overlay(m.edits, on: [row("g")]).isEmpty)
    }

    @Test func aBatchArchiveFencesEveryRowOfTheBatch() {
        let m = register()
        for id in ["a", "b"] { m.commit(id, pinned: false, archived: true) }
        let baked = PendingMutations.overlay(m.edits, on: [row("a", pinned: true), row("b"), row("c")])
        #expect(baked.first { $0.id == "a" }?.archived == true, "the stale answer cannot un-archive the batch")
        #expect(baked.first { $0.id == "a" }?.pinned == false, "and cannot leave the batch's pin behind")
    }

    @Test func theTreeShowsAMoveUntilAGreeingReadClearsIt() {
        let m = register()
        m.fenceProject("s", to: "p2")
        let stale = PendingMutations.overlay(m.edits, on: ["s": "p1", "t": "p1"])
        #expect(stale["s"] == "p2", "a tree read taken before the move cannot flicker the chip back")
        m.treeProved(by: ["s": "p1"])
        #expect(m.edits["s"]?.placement == .project("p2"), "a read that disagrees proves nothing")
        m.treeProved(by: ["s": "p2"])
        #expect(m.edits.isEmpty, "a read that agrees clears it")
    }

    @Test func aMoveOutOfEveryProjectShowsAsUnfiledUntilTheTreeAgrees() {
        let m = register()
        m.fenceProject("s", to: nil)
        #expect(PendingMutations.overlay(m.edits, on: ["s": "p1"])["s"] == nil, "out of every project shows out")
        m.treeProved(by: ["s": "p1"])
        #expect(m.edits["s"]?.placement == .unfiled, "a tree still listing it is not proof")
        m.treeProved(by: ["t": "p1"])
        #expect(m.edits.isEmpty, "a tree that left it out agrees")
    }

    @Test func aDeletedChatLeavesTheTreeToo() {
        let m = register()
        m.fenceDeletion("d")
        #expect(PendingMutations.overlay(m.edits, on: ["d": "p1"])["d"] == nil)
    }

    @Test func aMoveTheGatewayUndidIsTheServersAnswer() {
        let m = register()
        m.fenceProject("s", to: nil)
        m.undoProject("s")
        #expect(m.edits.isEmpty, "the gateway said the chat stayed in its project: the server wins, and says so again")
    }

    @Test func theTreeAloneNeverProvesADelete() {
        // A chat absent from the tree is normal (auto groups and Home are not there), so only
        // list answers prove deletes.
        let m = register()
        m.fenceDeletion("d")
        m.treeProved(by: [:])
        #expect(m.edits["d"]?.deleted == true)
    }
}
