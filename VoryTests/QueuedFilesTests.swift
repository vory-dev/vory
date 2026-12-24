import Foundation
import Observation
import Testing
@testable import Vory
@testable import VoryCore

/// Which files the reply bar shows, and which stand with a message in the queue (#981).
@MainActor @Suite struct QueuedFilesTests {
    private func names(_ files: [AttachmentPreview]) -> [String] { files.map(\.name) }

    /// A chat with a reply running and one message queued behind it, with these files.
    private func queued(_ g: SendGateway, files: [String]) async throws -> ChatSession {
        let c = try await g.chat()
        _ = await c.barSend("start")
        for f in files { c.stageSmall(f) }
        _ = await c.barSend("with files")
        try #require(c.queue.map(\.text) == ["with files"])
        return c
    }

    @Test func aQueuedMessagesFilesAreOutOfTheBar() async throws {
        let c = try await queued(SendGateway(), files: ["a.txt", "b.txt"])
        #expect(c.queue[0].files.count == 2)
        #expect(c.barFiles.isEmpty && c.stagedForNext.isEmpty)
        let id = try #require(c.staged.first?.id)
        c.removeStaged(id)
        #expect(names(c.staged) == ["a.txt", "b.txt"], "a queued message lost its file")
    }

    @Test func deletingAQueuedMessageGivesItsFilesBack() async throws {
        let c = try await queued(SendGateway(), files: ["a.txt", "b.txt"])
        c.stageSmall("c.txt")
        c.removeQueued(c.queue[0].id)
        #expect(names(c.barFiles) == ["a.txt", "b.txt", "c.txt"])
        #expect(names(c.stagedForNext) == ["a.txt", "b.txt", "c.txt"])
        for f in c.barFiles {
            let url = try #require(f.localURL)
            #expect(FileManager.default.fileExists(atPath: url.path), "\(f.name) was deleted")
        }
    }

    @Test func aMessageWithFilesIsNotSteered() async throws {
        let g = SendGateway(), c = try await queued(g, files: ["a.txt"])
        #expect(await c.steerQueued(c.queue[0].id) == nil)
        #expect(!g.calls.contains("session.steer"))
        #expect(c.queue.map(\.text) == ["with files"])
    }

    @Test func aFileOnItsWayStaysInTheBarAndIsNotTakenOut() async throws {
        let g = SendGateway(), c = try await g.chat()
        g.holdsUploads = true
        c.stageSmall("a.txt")
        let first = await SendGateway.tap(c, "here it is")
        try await g.until("the upload") { !g.uploads.isEmpty }
        c.stageSmall("b.txt")
        #expect(names(c.barFiles) == ["a.txt", "b.txt"])
        #expect(names(c.stagedForNext) == ["b.txt"])
        let id = try #require(c.barFiles.first?.id)
        c.removeStaged(id)
        #expect(names(c.barFiles) == ["a.txt", "b.txt"])
        g.holdsUploads = false
        _ = await first.value
        #expect(names(c.barFiles) == ["b.txt"])
    }

    /// A queued message's files show in the bar again while they upload.
    @Test func aQueuedMessagesFilesShowWhileTheyUpload() async throws {
        let g = SendGateway(), c = try await queued(g, files: ["a.txt"])
        g.holdsUploads = true
        SendGateway.endReply(c)
        #expect(names(c.barFiles) == ["a.txt"] && c.stagedForNext.isEmpty)
        g.holdsUploads = false
        try await g.until("the queued message") { g.submits.count >= 2 }
        #expect(g.submits.last == "with files\n[a.txt]")
        #expect(c.staged.isEmpty)
    }

    /// Photos and dropped files begin staging before their bytes are here, and one staging can bring several files.
    @Test func everyFileOfAStagingUnderWayAtTheTapIsThatMessages() async throws {
        let g = SendGateway(), c = try await g.chat()
        let photos = c.stagingBegan()
        let one = await SendGateway.tap(c, "one")
        c.stageSmall("later.txt")
        await c.stageAttachmentAsync(data: Data("1".utf8), name: "photo-1.txt", kind: .file, within: photos)
        c.stageAttachment(data: Data(count: 2 * 1024 * 1024), name: "photo-2.bin", kind: .file, within: photos)
        c.stagingEnded(photos)
        _ = await one.value
        #expect(g.submits == ["one\n[photo-1.txt]\n[photo-2.bin]"])
        #expect(names(c.stagedForNext) == ["later.txt"])
    }

    @Test func messagesThatWaitForTheOpeningGoInTheirOrderWithTheirFiles() async throws {
        let g = SendGateway()
        g.holdsOpening = true
        let c = try await g.chat(opened: false)
        c.stageSmall("a.txt")
        let one = await SendGateway.tap(c, "one")
        c.stageSmall("b.txt")
        let two = await SendGateway.tap(c, "two"), three = await SendGateway.tap(c, "three")
        #expect(names(c.barFiles) == ["a.txt", "b.txt"] && c.stagedForNext.isEmpty)
        g.holdsOpening = false
        for sending in [one, two, three] { #expect(await sending.value == nil) }
        #expect(g.submits == ["one\n[a.txt]"])
        #expect(c.queue.map(\.text) == ["two", "three"])
        #expect(c.queue.map(\.files.count) == [1, 0])
        #expect(c.barFiles.isEmpty)
    }

    /// Given up on, a staging's file is nobody's any more, and the next message takes it.
    @Test func aFileThatComesAfterItsMessageGaveUpOnItIsTheNextOnes() async throws {
        let g = SendGateway(), c = try await g.chat()
        let lost = c.stagingBegan()
        let one = await SendGateway.tap(c, "one")
        await c.stagingSettled(upTo: 0.1)
        _ = await one.value
        #expect(g.submits == ["one"])
        c.stageAttachment(data: Data("x".utf8), name: "late.txt", kind: .file, within: lost)
        c.stagingEnded(lost)
        #expect(names(c.stagedForNext) == ["late.txt"])
    }

    /// The same while its message still waits for the chat to open.
    @Test func aFileGivenUpOnDoesNotJoinItsMessageWhileThatWaitsForTheOpening() async throws {
        let g = SendGateway()
        g.holdsOpening = true
        let c = try await g.chat(opened: false)
        let lost = c.stagingBegan()
        let one = await SendGateway.tap(c, "one")
        await c.stagingSettled(upTo: 0.1)
        c.stageAttachment(data: Data("x".utf8), name: "late.txt", kind: .file, within: lost)
        c.stagingEnded(lost)
        #expect(names(c.stagedForNext) == ["late.txt"])
        g.holdsOpening = false
        _ = await one.value
        #expect(g.submits == ["one"])
        #expect(names(c.stagedForNext) == ["late.txt"])
    }

    /// A tap with no words counts as sent behind the queue's message while its file is still on its way. The file never
    /// comes, so nothing goes for that tap, and the older message has had its turn all the same.
    @Test func aTapThatTurnsOutEmptyHasLetTheNextInTheQueueGo() async throws {
        let g = SendGateway(), c = try await g.chat()
        _ = await c.barSend("start")
        g.failures = [.refused]
        g.holdsUploads = true
        c.stageSmall("a.txt")
        _ = await c.barSend("one")
        _ = await c.barSend("two")
        SendGateway.endReply(c)
        try await g.until("the upload") { !g.uploads.isEmpty }
        let file = c.barPicks("c.txt")
        let empty = await SendGateway.tap(c, "")
        g.holdsUploads = false
        try await g.until("the next in the queue") { g.submits.count >= 3 }
        file(false)
        #expect(await empty.value == nil)
        #expect(g.submits == ["start", "one\n[a.txt]", "two"])
        #expect(c.queue.isEmpty)
        #expect(c.barFiles.isEmpty)
    }

    @Test func aQueuedMessageIsKeptWithoutTheSpacesAroundIt() async throws {
        let c = try await queued(SendGateway(), files: ["a.txt"])
        c.updateQueued(c.queue[0].id, text: "  said better\n")
        #expect(c.queue.map(\.text) == ["said better"])
        c.updateQueued(c.queue[0].id, text: "   ")
        #expect(c.queue.map(\.text) == [""], "a message of only its files still has words")
    }

    /// Save in "Edit queued message" with no words left. Without files the message stays as it was and goes out with its
    /// words; one with a file goes out with that alone. Neither takes the file that's in the bar by then.
    @Test(arguments: [false, true]) func aQueuedMessageSavedWithoutWordsStillGoes(hasFile: Bool) async throws {
        let g = SendGateway(), c = try await queued(g, files: hasFile ? ["a.txt"] : [])
        QueueStrip.save(" \n", for: c.queue[0], in: c)
        #expect(c.queue.map(\.text) == [hasFile ? "" : "with files"])
        #expect(c.queue.map(\.files.count) == [hasFile ? 1 : 0])
        c.stageSmall("b.txt")
        SendGateway.endReply(c)
        try await g.until("the queued message") { g.submits.count >= 2 }
        #expect(g.submits == ["start", hasFile ? "[a.txt]" : "with files"])
        #expect(names(c.stagedForNext) == ["b.txt"])
        #expect(c.queue.isEmpty)
    }

    @Test func aQueuedMessageSavedWithOtherWordsGoesWithThoseAndItsFile() async throws {
        let g = SendGateway(), c = try await queued(g, files: ["a.txt"])
        QueueStrip.save(" said better ", for: c.queue[0], in: c)
        SendGateway.endReply(c)
        try await g.until("the queued message") { g.submits.count >= 2 }
        #expect(g.submits == ["start", "said better\n[a.txt]"])
        #expect(c.queue.isEmpty)
    }

    /// The wait for the file goes on in a canceled task too, and leaves the main thread free for it.
    @Test func aCanceledSendStillWaitsForItsFile() async throws {
        let g = SendGateway(), c = try await g.chat()
        c.stageAttachment(data: Data(count: 2 * 1024 * 1024), name: "big.bin", kind: .file)
        let one = await SendGateway.tap(c, "one")
        one.cancel()
        _ = await one.value
        #expect(g.submits == ["one\n[big.bin]"])
        #expect(c.staged.isEmpty)
    }

    @Test func aMessageThatCannotGoGivesItsFilesBack() async throws {
        let g = SendGateway()
        g.holdsOpening = true
        g.failsOpening = true
        let c = try await g.chat(opened: false)
        c.stageSmall("a.txt")
        let sending = await SendGateway.tap(c, "one")
        #expect(names(c.barFiles) == ["a.txt"] && c.stagedForNext.isEmpty)
        g.holdsOpening = false
        if case .notSent? = await sending.value {} else { Issue.record("the message went, or said nothing") }
        #expect(names(c.stagedForNext) == ["a.txt"])
        #expect(g.submits.isEmpty)
    }

    private final class Told: @unchecked Sendable { var value = false }

    /// The bar isn't drawn again for files that didn't change.
    @Test func aMessageWithoutFilesChangesNothingInTheBar() async throws {
        let g = SendGateway(), c = try await g.chat()
        let told = Told()
        withObservationTracking { _ = c.barFiles; _ = c.stagedForNext } onChange: { told.value = true }
        _ = await c.barSend("only words")
        #expect(g.submits == ["only words"])
        #expect(!told.value)
        // It does hear of a file.
        c.stageSmall("a.txt")
        #expect(told.value)
    }
}
