import Foundation
import Testing
@testable import VoryCore

/// The transcript cache's clears: everything, one gateway's folder, and one chat's files, each taking a chat's
/// transcript, settings and context fill together. Each test runs on a folder of its own, set as the cache's root for
/// its task alone, so a clear never reaches the test host's real cache.
@Suite struct TranscriptCacheClearTests {
    private let a = UUID()
    private let b = UUID()

    /// Runs `body` with the cache rooted in a new temporary folder, required to be the root before anything runs, and
    /// removed after the saves already asked for have landed.
    private func inOwnRoot(_ body: () throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            TranscriptCache.flush()
            try? FileManager.default.removeItem(at: dir)
        }
        try TranscriptCache.$testRoot.withValue(dir) {
            try #require(TranscriptCache.root() == dir)
            try body()
        }
    }

    /// A chat's three files: its transcript, its settings and its context fill.
    private func seed(_ connection: UUID, _ storedID: String) {
        TranscriptCache.save([], connection: connection, storedID: storedID)
        TranscriptCache.saveInfo(SessionLiveInfo(model: "demo/model"), connection: connection, storedID: storedID)
        TranscriptCache.saveFill(RememberedFill(percent: 23, used: 46_000, maximum: 200_000, model: "demo/model", compressions: 0),
                                 connection: connection, storedID: storedID, bot: nil)
    }

    /// The chat's three files, found through the cache's own paths.
    private func files(_ connection: UUID, _ storedID: String) throws -> [URL] {
        [try #require(TranscriptCache.url(connection: connection, storedID: storedID)),
         try #require(TranscriptCache.infoURL(connection: connection, storedID: storedID)),
         try #require(TranscriptCache.fillURL(connection: connection, storedID: storedID))]
    }

    private func present(_ urls: [URL]) -> [Bool] {
        urls.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// Whether all three of the chat's files load.
    private func loads(_ connection: UUID, _ storedID: String) -> Bool {
        TranscriptCache.load(connection: connection, storedID: storedID) != nil
            && TranscriptCache.loadInfo(connection: connection, storedID: storedID) != nil
            && TranscriptCache.loadFill(connection: connection, storedID: storedID) != nil
    }

    /// Whether none of the chat's three files loads.
    private func loadsNone(_ connection: UUID, _ storedID: String) -> Bool {
        TranscriptCache.load(connection: connection, storedID: storedID) == nil
            && TranscriptCache.loadInfo(connection: connection, storedID: storedID) == nil
            && TranscriptCache.loadFill(connection: connection, storedID: storedID) == nil
    }

    @Test func clearAllTakesBothConnections() throws {
        try inOwnRoot {
            seed(a, "c1"); seed(b, "c1")
            TranscriptCache.flush()
            let both = try files(a, "c1") + files(b, "c1")
            #expect(present(both) == Array(repeating: true, count: 6))
            #expect(loads(a, "c1") && loads(b, "c1"))

            TranscriptCache.clearAll()
            #expect(present(both) == Array(repeating: false, count: 6))
            #expect(loadsNone(a, "c1"))
            #expect(loadsNone(b, "c1"))
        }
    }

    @Test func clearConnectionStopsAtItsOwnFolder() throws {
        try inOwnRoot {
            seed(a, "c1"); seed(b, "c1")
            TranscriptCache.flush()
            let aFiles = try files(a, "c1"), bFiles = try files(b, "c1")
            #expect(present(aFiles + bFiles) == Array(repeating: true, count: 6))

            TranscriptCache.clear(connection: a)
            #expect(present(aFiles) == [false, false, false])
            #expect(loadsNone(a, "c1"))
            #expect(present(bFiles) == [true, true, true])
            #expect(loads(b, "c1"))
        }
    }

    @Test func removeStopsAtItsOwnChat() throws {
        try inOwnRoot {
            seed(a, "c1"); seed(a, "c2")
            TranscriptCache.flush()
            let gone = try files(a, "c1"), kept = try files(a, "c2")
            #expect(present(gone + kept) == Array(repeating: true, count: 6))

            TranscriptCache.remove(connection: a, storedID: "c1")
            #expect(present(gone) == [false, false, false])
            #expect(loadsNone(a, "c1"))
            #expect(present(kept) == [true, true, true])
            #expect(loads(a, "c2"))
        }
    }

    /// A save still queued when a clear comes runs first, so it can't put a file back. Run for both folder clears.
    @Test(arguments: ["all", "connection"])
    func aSaveQueuedBeforeAClearDoesNotComeBack(clear: String) throws {
        try inOwnRoot {
            // The control: a plain save and flush writes the file, so an absent file below means the clear took it.
            seed(a, "c1")
            TranscriptCache.flush()
            let chat = try files(a, "c1")
            #expect(present(chat) == [true, true, true])
            #expect(loads(a, "c1"))

            seed(a, "c1")
            if clear == "all" { TranscriptCache.clearAll() } else { TranscriptCache.clear(connection: a) }
            TranscriptCache.flush()
            #expect(present(chat) == [false, false, false])
            #expect(loadsNone(a, "c1"))
        }
    }

    /// With no test root, the paths are today's: Caches/transcripts/<connection>/<id>.json. Reads paths only.
    @Test func noTestRootIsTodaysPath() throws {
        #expect(TranscriptCache.testRoot == nil)
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let expected = caches.appending(path: "transcripts/\(a.uuidString)/c1.json")
        let actual = try #require(TranscriptCache.url(connection: a, storedID: "c1"))
        #expect(actual.standardizedFileURL.path(percentEncoded: false) == expected.standardizedFileURL.path(percentEncoded: false))
    }
}
