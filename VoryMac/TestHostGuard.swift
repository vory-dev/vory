import Foundation
import VoryCore

#if DEBUG
/// #708: whether a unit-test host may go on. Pure, so every stop is unit-tested with fake inputs.
enum TestHostGuard {
    static let bundleID = "com.vorantx.vory.unittest"
    enum Verdict: Equatable { case notATestHost, proceed, stop(String) }

    /// Set once the guard has let a unit-test host on (VoryMacApp.checkTestHost): the app delegate then starts none of
    /// the app's own work. Never set in a normal launch, and nothing like it exists in a release build.
    nonisolated(unsafe) static var proceeded = false

    /// `temporary` is the TMPDIR the host was given, not FileManager's temporaryDirectory.
    static func verdict(isUnitTestHost: Bool, bundleID: String?, temporary: URL?, runRoot: URL?) -> Verdict {
        guard isUnitTestHost else { return .notATestHost }
        guard bundleID == Self.bundleID else { return .stop("unit-test host is \(bundleID ?? "unnamed"), not \(Self.bundleID)") }
        // Both sides resolved, so /tmp and /var match /private/tmp and /private/var.
        guard let runRoot else { return .stop("no VORY_TEST_RUN given") }
        guard let temporary else { return .stop("no TMPDIR given") }
        let tmp = temporary.resolvingSymlinksInPath().standardizedFileURL.path
        let run = runRoot.resolvingSymlinksInPath().standardizedFileURL.path
        guard tmp.hasPrefix(run + "/") else { return .stop("temporary folder outside the run folder") }
        return .proceed
    }

    /// The folder for the bots' photos, made inside the host's temporary one. None when it can't be made, or when what stands
    /// there leads out of it.
    static func photoFolder(in temporary: URL?) -> URL? {
        guard let temporary else { return nil }
        let folder = temporary.appending(path: "BotAvatars", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              FileManager.default.isWritableFile(atPath: folder.path) else { return nil }
        let tmp = temporary.resolvingSymlinksInPath().standardizedFileURL.path
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(tmp + "/") else { return nil }
        return folder
    }
}

extension VoryMacApp {
    /// #708, the app's first stored property: a unit-test host that isn't com.vorantx.vory.unittest, or has no run
    /// folder, or a TMPDIR outside it, or no folder there for the bots' photos, stops here with exit 78, before anything can
    /// write outside. One that may go on keeps its Keychain in memory and its photos in that folder, holds iCloud and the
    /// delegate's work, and says so.
    static func checkTestHost() {
        let env = ProcessInfo.processInfo.environment
        // Empty counts as missing, so URL(fileURLWithPath: "") never stands for the working folder.
        func given(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        let isHost = AppModel.isUnitTestHost || given("XCTestBundlePath") != nil
        let run = given("VORY_TEST_RUN"), tmpdir = given("TMPDIR")
        let verdict = TestHostGuard.verdict(isUnitTestHost: isHost, bundleID: Bundle.main.bundleIdentifier,
                                            temporary: tmpdir.map { URL(fileURLWithPath: $0, isDirectory: true) },
                                            runRoot: run.map { URL(fileURLWithPath: $0, isDirectory: true) })
        switch verdict {
        case .notATestHost:
            return
        case .stop(let reason):
            say("VORY-708 STOP: \(reason)")
            _exit(78)
        case .proceed:
            guard let photos = TestHostGuard.photoFolder(in: tmpdir.map({ URL(fileURLWithPath: $0, isDirectory: true) })) else {
                say("VORY-708 STOP: no folder for the bots' photos in the temporary folder")
                _exit(78)
            }
            BotAvatarStore.photosForTestHost = photos
            Keychain.memoryOnly = true
            CloudSync.heldForTestHost = true
            TestHostGuard.proceeded = true
            say("VORY-708 TMP: \(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path)")
            let proof = "VORY-708 PROCEED: \(TestHostGuard.bundleID) \(run ?? "")"
            if let tmpdir {
                let marker = URL(fileURLWithPath: tmpdir, isDirectory: true).appendingPathComponent("vory-708-proceed")
                try? Data(proof.utf8).write(to: marker, options: .withoutOverwriting)
            }
            say(proof)
        }
    }

    /// One line to standard error: a single write to fd 2, nothing buffered, so it's out before an _exit.
    private static func say(_ line: String) {
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }
}
#endif
