import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// A file still staging when its message is sent goes with that message. A large one stages off the main thread, so a
/// Return right after a drop or a paste could beat it: the message went without the file, which then sat staged for
/// the next one.
@MainActor @Suite struct StagedBeforeSendTests {
    @MainActor final class Calls { var names: [String] = [] }

    private static let attached: JSONValue = .object(["session_id": .string("rt1"), "stored_session_id": .string("s1"), "messages": .array([])])

    /// A chat attached through a stand-in for the gateway that keeps the name of every call, in order.
    private func attachedChat() async throws -> (ChatSession, Calls) {
        let conn = GatewayConnection(name: "unit", gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
        let c = ChatSession(runtime: GatewayRuntime(connection: conn, store: ConnectionStore()), storedID: "s1", title: nil)
        let calls = Calls()
        c.gatewayStandIn = { method, _ in
            calls.names.append(method)
            switch method {
            case "session.resume": return Self.attached
            case "file.attach": return .object(["ref_text": .string("[big.bin]")])
            default: return .object([:])
            }
        }
        c.beginResume()
        await c.awaitResume()
        return (c, calls)
    }

    @Test func aLargeFileStagedJustBeforeSendGoesWithTheMessage() async throws {
        let (c, calls) = try await attachedChat()
        c.stageAttachment(data: Data(count: 2 * 1024 * 1024), name: "big.bin", kind: .file)
        #expect(await c.barSend("here it is") == nil)
        let attach = try #require(calls.names.firstIndex(of: "file.attach"), "the file never went: \(calls.names)")
        let submit = try #require(calls.names.firstIndex(of: "prompt.submit"), "no message went: \(calls.names)")
        #expect(attach < submit, "the file went after its message: \(calls.names)")
        let sent = c.items.compactMap { if case .user(_, let attachments) = $0.kind { attachments } else { nil } }.last
        #expect(sent?.map(\.name) == ["big.bin"])
        #expect(c.staged.isEmpty, "the file was left staged for the next message")
    }

    /// A staging that never ends (a drop whose provider never answers) holds up one send, for its wait only.
    @Test func aStagingThatNeverEndsHoldsUpOneSendOnly() async throws {
        let (c, _) = try await attachedChat()
        c.stagingBegan()
        let first = Date()
        await c.stagingSettled(upTo: 0.2)
        let waited = Date().timeIntervalSince(first)
        // Well under the 60 s it has by itself, and long enough for a main thread that is busy.
        #expect(waited >= 0.15 && waited < 10, "the first wait took \(waited) s")
        let second = Date()
        await c.stagingSettled()
        let again = Date().timeIntervalSince(second)
        #expect(again < 5, "the next send waited for a staging already given up: \(again) s")
    }

    @Test func aMessageOfOnlyALargeFileStillStagingIsSent() async throws {
        let (c, calls) = try await attachedChat()
        c.stageAttachment(data: Data(count: 2 * 1024 * 1024), name: "big.bin", kind: .file)
        _ = await c.barSend("")
        #expect(calls.names.contains("file.attach") && calls.names.contains("prompt.submit"), "nothing went: \(calls.names)")
        #expect(c.staged.isEmpty, "the file was left staged for the next message")
    }

    // MARK: A send while a file uploads (#981)

    /// A stand-in for the gateway that holds every upload until `open`, and keeps what was asked of it.
    @MainActor final class SlowUploads {
        private(set) var uploads: [String] = []
        private(set) var submits: [String] = []
        var open = false
        var refusesUploads = false
        /// How many messages it refuses, from the next one on, each as wrong itself.
        var refusesSubmits = 0
        struct Refused: Error {}
        weak var chat: ChatSession?

        /// Waits up to 5 s for `done`. When that runs out it says what had gone out and what still waited by then.
        func until(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(done(), "never came: \(what); by then uploads \(uploads), submits \(submits), the queue \(chat?.queue.map(\.text) ?? [])", sourceLocation: sourceLocation)
        }

        func answer(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
            if method == "file.attach" {
                let name = params["name"]?.stringValue ?? "?"
                uploads.append(name)
                while !open { try await Task.sleep(for: .milliseconds(5)) }
                if refusesUploads { throw Refused() }
                return .object(["ref_text": .string("[\(name)]")])
            }
            if method == "prompt.submit" {
                submits.append(params["text"]?.stringValue ?? "?")
                if refusesSubmits > 0 { refusesSubmits -= 1; throw RPCError(code: 4001, message: "not now", data: ["reason": "invalid_params"]) }
            }
            return .object([:])
        }
    }

    private func chatWithSlowUploads() async throws -> (ChatSession, SlowUploads) {
        let (c, _) = try await attachedChat()
        let gateway = SlowUploads()
        gateway.chat = c
        c.gatewayStandIn = { try await gateway.answer($0, $1) }
        return (c, gateway)
    }

    private func sentFiles(_ c: ChatSession) -> [[String]] {
        c.items.compactMap { if case .user(_, let attachments) = $0.kind { attachments.map(\.name) } else { nil } }
    }

    /// Sends `words` with one file, taps Send again with `more` while it uploads, and lets the upload end.
    private func sendTwice(_ c: ChatSession, _ gateway: SlowUploads, _ words: String, then more: String) async throws {
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        let first = Task { await c.barSend(words) }
        try await gateway.until("the upload") { !gateway.uploads.isEmpty }
        let second = Task { await c.barSend(more) }
        // Time for a second upload to start, if one does.
        try await Task.sleep(for: .milliseconds(200))
        gateway.open = true
        _ = await first.value
        _ = await second.value
    }

    @Test func aSecondTapWhileAFileUploadsSendsItOnce() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        try await sendTwice(c, gateway, "here it is", then: "")
        #expect(gateway.uploads == ["a.txt"])
        #expect(gateway.submits == ["here it is\n[a.txt]"])
        #expect(sentFiles(c) == [["a.txt"]])
        #expect(c.queue.isEmpty)
        #expect(c.staged.isEmpty)
    }

    @Test func aSecondTapOnAMessageOfOnlyAFileSendsItOnce() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        try await sendTwice(c, gateway, "", then: "")
        #expect(gateway.uploads == ["a.txt"])
        #expect(gateway.submits == ["[a.txt]"])
        #expect(c.queue.isEmpty, "an empty message waits")
    }

    /// Other words sent meanwhile wait behind the message with the file, without it.
    @Test func otherWordsDuringAnUploadWaitTheirTurn() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        try await sendTwice(c, gateway, "here it is", then: "and one more thing")
        #expect(gateway.uploads == ["a.txt"])
        #expect(gateway.submits == ["here it is\n[a.txt]"])
        #expect(c.queue.map(\.text) == ["and one more thing"])
    }

    /// With no turn started there's no turn's end to send them.
    @Test func wordsQueuedDuringAnUploadGoWhenItsMessageDoesNot() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        gateway.refusesSubmits = 1
        try await sendTwice(c, gateway, "here it is", then: "and one more thing")
        try await gateway.until("the second message") { gateway.submits.count >= 2 }
        #expect(gateway.submits.last == "and one more thing")
        #expect(c.queue.isEmpty)
    }

    @Test func aFileAddedDuringAnUploadStaysForTheNextMessage() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        let first = Task { await c.barSend("here it is") }
        try await gateway.until("the upload") { !gateway.uploads.isEmpty }
        c.stageAttachment(data: Data("b".utf8), name: "b.txt", kind: .file)
        gateway.open = true
        _ = await first.value
        #expect(sentFiles(c) == [["a.txt"]])
        #expect(c.staged.map(\.name) == ["b.txt"], "a file added meanwhile was lost")
    }

    @Test func sendWorksAgainAfterAFailedUpload() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        gateway.open = true
        gateway.refusesUploads = true
        gateway.refusesSubmits = 1
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        _ = await c.barSend("here it is")
        #expect(sentFiles(c) == [[]])
        gateway.refusesUploads = false
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        _ = await c.barSend("here it is again")
        #expect(gateway.uploads == ["a.txt", "a.txt"])
        #expect(gateway.submits.last == "here it is again\n[a.txt]")
        #expect(sentFiles(c) == [[], ["a.txt"]])
    }

    @Test func aFileAddedWhileAnotherUploadFailsStaysForTheNextMessage() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        let first = Task { await c.barSend("here it is") }
        try await gateway.until("the upload") { !gateway.uploads.isEmpty }
        c.stageAttachment(data: Data("b".utf8), name: "b.txt", kind: .file)
        gateway.refusesUploads = true
        gateway.open = true
        _ = await first.value
        #expect(c.staged.map(\.name) == ["b.txt"], "a file added meanwhile was lost")
        gateway.refusesUploads = false
        endReply(c)
        _ = await c.barSend("and this one")
        #expect(gateway.uploads == ["a.txt", "b.txt"])
        #expect(gateway.submits == ["here it is", "and this one\n[b.txt]"])
        #expect(sentFiles(c) == [[], ["b.txt"]])
    }

    // MARK: The queue beside an upload

    private func endReply(_ c: ChatSession) {
        c.handle(event: GatewayEvent(type: "message.complete", sessionID: c.runtimeID, payload: .object(["status": .string("complete")])))
    }

    /// A reply can end while a file uploads (another device's): what waits doesn't pass the message on its way.
    @Test func aReplysEndDuringAnUploadSendsNothingPastIt() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        c.queue = [QueuedMessage(text: "older")]
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        let first = Task { await c.barSend("here it is") }
        try await gateway.until("the upload") { !gateway.uploads.isEmpty }
        endReply(c)
        try await Task.sleep(for: .milliseconds(200))
        #expect(c.queue.map(\.text) == ["older"])
        gateway.open = true
        _ = await first.value
        #expect(gateway.uploads == ["a.txt"])
        #expect(gateway.submits == ["here it is\n[a.txt]"])
        endReply(c)
        try await gateway.until("the older message") { gateway.submits.count >= 2 }
        #expect(gateway.submits.last == "older")
    }

    /// With a gateway that's down, each failed send would use up one of them.
    @Test func aFailedSendUsesUpNoOlderMessage() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        c.queue = [QueuedMessage(text: "older")]
        gateway.refusesSubmits = 1
        _ = await c.barSend("hello")
        try await Task.sleep(for: .milliseconds(200))
        #expect(gateway.submits == ["hello"])
        #expect(c.queue.map(\.text) == ["older"])
    }

    @Test func onlyWordsQueuedDuringTheUploadGoWhenItsMessageDoesNot() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        c.queue = [QueuedMessage(text: "older")]
        gateway.refusesSubmits = 1
        try await sendTwice(c, gateway, "here it is", then: "and one more thing")
        try await gateway.until("the second message") { gateway.submits.count >= 2 }
        #expect(gateway.submits.last == "and one more thing")
        #expect(c.queue.map(\.text) == ["older"])
    }

    /// The message with the file was itself queued, so the reply's end sent it, not a tap on Send.
    @Test func wordsBehindAQueuedMessagesFileGoWhenItDoesNot() async throws {
        let (c, gateway) = try await chatWithSlowUploads()
        _ = await c.barSend("first")
        c.stageAttachment(data: Data("a".utf8), name: "a.txt", kind: .file)
        _ = await c.barSend("with the file")
        #expect(c.queue.map(\.text) == ["with the file"])
        endReply(c)
        try await gateway.until("the upload") { !gateway.uploads.isEmpty }
        let more = Task { await c.barSend("and one more thing") }
        try await Task.sleep(for: .milliseconds(200))
        gateway.refusesSubmits = 1
        gateway.open = true
        _ = await more.value
        try await gateway.until("the last message") { gateway.submits.count >= 3 }
        #expect(gateway.uploads == ["a.txt"])
        #expect(gateway.submits == ["first", "with the file\n[a.txt]", "and one more thing"])
        #expect(c.queue.isEmpty)
    }
}
