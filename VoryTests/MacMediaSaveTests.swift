#if os(macOS)
import AppKit
import Testing
@testable import Vory

/// Saving a picture to Downloads never writes over a file that is there. Saving over one the person chose keeps it until the new
/// one is whole.
@Suite struct MacMediaSaveTests {
    @Test func aTakenNameGetsANumberBeforeItsExtension() {
        let taken: Set<String> = ["shot.png", "shot 2.png", "notes", "notes 2"]
        #expect(MediaSave.uniqueName("fresh.png") { taken.contains($0) } == "fresh.png")
        #expect(MediaSave.uniqueName("shot.png") { taken.contains($0) } == "shot 3.png")
        #expect(MediaSave.uniqueName("notes") { taken.contains($0) } == "notes 3")
        #expect(MediaSave.uniqueName("a.b.jpg") { $0 == "a.b.jpg" } == "a.b 2.jpg")
    }

    @Test func savingTwiceMakesTwoFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vory-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png")
        try Data([1, 2, 3]).write(to: source)
        // The same rule the Downloads save uses, exercised against a folder of our own.
        let first = MediaSave.uniqueName("pic.png") { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
        try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(first))
        let second = MediaSave.uniqueName("pic.png") { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
        #expect(first == "pic.png" && second == "pic 2.png")
    }

    @Test func aFailedSaveNamesTheFileAndTheReason() {
        let full = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteOutOfSpace.rawValue,
                           userInfo: [NSLocalizedDescriptionKey: "The disk is full."])
        #expect(MediaSave.failureMessage(name: "shot.png", error: full) == "shot.png was not saved to Downloads. The disk is full.")
    }

    /// Runs `body` in a folder of its own, with the fetched file and the place to save it at.
    private func inAFolder(_ body: (_ fetched: URL, _ place: URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vory-save-\(UUID().uuidString)")
        let chosen = dir.appendingPathComponent("chosen")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir.appendingPathComponent("fetched.txt"), chosen.appendingPathComponent("notes.txt"))
    }
    private func names(beside place: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: place.deletingLastPathComponent().path).sorted()
    }

    @Test func aSaveThatFailsLeavesTheOldFile() throws {
        try inAFolder { fetched, place in
            try Data("old".utf8).write(to: place)
            // Nothing was fetched, so there's nothing to copy.
            #expect(throws: (any Error).self) { try MediaSave.put(fetched, at: place) }
            let left = try? String(contentsOf: place, encoding: .utf8)
            #expect(left == "old", "the file that was there is gone")
            #expect(try names(beside: place) == ["notes.txt"])
        }
    }

    /// The new file is whole, and the place doesn't let it in: its folder may not be written to.
    @Test func aPlaceThatTakesNothingKeepsTheOldFile() throws {
        try inAFolder { fetched, place in
            let folder = place.deletingLastPathComponent().path, files = FileManager.default
            try Data("new".utf8).write(to: fetched)
            try Data("old".utf8).write(to: place)
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
            defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
            try #require(!files.isWritableFile(atPath: folder))
            #expect(throws: (any Error).self, "the person isn't told") { try MediaSave.put(fetched, at: place) }
            #expect(try String(contentsOf: place, encoding: .utf8) == "old")
            #expect(try names(beside: place) == ["notes.txt"])
        }
    }

    @Test(arguments: [true, false]) func aSaveIsTheNewFileAlone(overAnOldOne: Bool) throws {
        try inAFolder { fetched, place in
            try Data("new".utf8).write(to: fetched)
            if overAnOldOne { try Data("the old one, longer".utf8).write(to: place) }
            try MediaSave.put(fetched, at: place)
            #expect(try String(contentsOf: place, encoding: .utf8) == "new")
            #expect(try names(beside: place) == ["notes.txt"])
            #expect(FileManager.default.fileExists(atPath: fetched.path), "the fetched file was moved, not copied")
        }
    }

    /// The window is off every screen, and never the key window.
    @MainActor @Test func aFailedSaveIsASheetAndStopsNothing() async throws {
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 500, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.close() }
        MediaSave.explainFailure(name: "shot.png", error: CocoaError(.fileWriteOutOfSpace), over: window)
        let sheet = try #require(window.attachedSheet, "the alert isn't a sheet of the window")
        #expect(NSApp.modalWindow == nil, "the alert stops the whole app")
        // What waits for the main queue goes on while it's up.
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        #expect(window.attachedSheet === sheet)
        window.endSheet(sheet)
    }
}
#endif
