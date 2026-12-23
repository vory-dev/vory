#if os(macOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// #708's guard, with fake inputs: every stop, and the folders that do and don't count as inside the run.
@MainActor
@Suite struct TestHostGuardTests {
    static let id = TestHostGuard.bundleID
    static func dir(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    @Test func notATestHostIsLeftAlone() {
        #expect(TestHostGuard.verdict(isUnitTestHost: false, bundleID: "com.vorantx.vory", temporary: nil, runRoot: nil) == .notATestHost)
    }

    @Test func theInstalledIdStops() {
        let v = TestHostGuard.verdict(isUnitTestHost: true, bundleID: "com.vorantx.vory", temporary: Self.dir("/a/run/tmp"), runRoot: Self.dir("/a/run"))
        #expect(v == .stop("unit-test host is com.vorantx.vory, not com.vorantx.vory.unittest"))
    }

    @Test func noIdStops() {
        let v = TestHostGuard.verdict(isUnitTestHost: true, bundleID: nil, temporary: Self.dir("/a/run/tmp"), runRoot: Self.dir("/a/run"))
        #expect(v == .stop("unit-test host is unnamed, not com.vorantx.vory.unittest"))
    }

    @Test func noRunFolderStops() {
        #expect(TestHostGuard.verdict(isUnitTestHost: true, bundleID: Self.id, temporary: Self.dir("/a/run/tmp"), runRoot: nil) == .stop("no VORY_TEST_RUN given"))
    }

    @Test func noTMPDIRStops() {
        #expect(TestHostGuard.verdict(isUnitTestHost: true, bundleID: Self.id, temporary: nil, runRoot: Self.dir("/a/run")) == .stop("no TMPDIR given"))
    }

    @Test(arguments: ["/a/other/tmp", "/a/run2/tmp", "/a/run", "/a"])
    func aTMPDIROutsideTheRunFolderStops(_ tmp: String) {
        #expect(TestHostGuard.verdict(isUnitTestHost: true, bundleID: Self.id, temporary: Self.dir(tmp), runRoot: Self.dir("/a/run"))
                == .stop("temporary folder outside the run folder"))
    }

    @Test func allGoodProceeds() {
        #expect(TestHostGuard.verdict(isUnitTestHost: true, bundleID: Self.id, temporary: Self.dir("/a/run/tmp"), runRoot: Self.dir("/a/run")) == .proceed)
    }

    /// /var against /private/var, on real folders (symlinks resolve only on paths that exist): this account's per-user
    /// temporary folder, which is under /var/folders. The test's own folder is made and removed by it.
    @Test func theSameFolderByItsSymlinkProceeds() throws {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        try #require(n > 0, "no per-user temporary folder")
        let user = String(cString: buf)
        try #require(user.hasPrefix("/var/"), "NOT TESTED: the per-user folder isn't under /var: \(user)")
        let run = Self.dir(user).appendingPathComponent("vory-708-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: run.appendingPathComponent("tmp", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: run) }
        let viaPrivate = Self.dir("/private" + run.path + "/tmp")
        print("VORY-708 SYMLINK run=\(run.path) tmp=\(viaPrivate.path)")
        #expect(TestHostGuard.verdict(isUnitTestHost: true, bundleID: Self.id, temporary: viaPrivate, runRoot: run) == .proceed)
    }

    /// The photos' folder is made inside the temporary one. With a file in its place, with a link there that leads out, or with
    /// no temporary folder, there is none, and the guard stops the host.
    @Test func thePhotosFolderIsMadeInsideOrNotAtAll() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vory-708-photos-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        func temporary(_ name: String) throws -> URL {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let good = try temporary("good")
        #expect(TestHostGuard.photoFolder(in: good)?.path == good.path + "/BotAvatars")
        #expect(TestHostGuard.photoFolder(in: good) != nil, "a folder that is there already is as good")
        let file = try temporary("file")
        try Data().write(to: file.appendingPathComponent("BotAvatars"))
        #expect(TestHostGuard.photoFolder(in: file) == nil)
        let link = try temporary("link")
        try fm.createSymbolicLink(at: link.appendingPathComponent("BotAvatars"), withDestinationURL: try temporary("outside"))
        #expect(TestHostGuard.photoFolder(in: link) == nil)
        #expect(TestHostGuard.photoFolder(in: nil) == nil)
    }
}

/// #708 in the host the tests run in: what the guard and the holds did at launch. Each test holds the shared-session
/// gate, so no test that drives AppModel.shared through the demo runs at the same time.
@MainActor
@Suite struct MacTestHostLaunchTests {
    @Test func theGuardLetThisHostOnAsTheTestId() async throws {
        try await SharedSessionGate.run {
        #expect(Bundle.main.bundleIdentifier == TestHostGuard.bundleID)
        #expect(TestHostGuard.proceeded)
        }
    }

    @Test func theKeychainWasInMemoryAtTheLaunchsMigrate() async throws {
        try await SharedSessionGate.run {
        #expect(Keychain.memoryOnlyAtMigrate == true)
        }
    }

    @Test func theSavedConnectionIsSkipped() async throws {
        try await SharedSessionGate.run {
        await AppModel.shared.activateSavedConnection()
        #expect(AppModel.shared.savedConnectionSkipped)
        #expect(AppModel.shared.runtime == nil)
        }
    }

    /// DemoMode.addGateway returns at its first guard (DemoMode 52), since this id isn't the demo copy's.
    @Test func noDemoGatewayInTheHost() async throws {
        try await SharedSessionGate.run {
        #expect(!DemoMode.isOn)
        #expect(AppModel.shared.store.activeConnectionID != GatewayConnection.demoID)
        }
    }

    @Test func cloudSyncNeverStarted() async throws {
        try await SharedSessionGate.run {
        #expect(CloudSync.heldForTestHost)
        #expect(!CloudSync.shared.startedForTests)
        #expect(CloudSync.shared.cloudIsInMemoryForTests)
        }
    }

    /// The bots' photos of this host are in the temporary folder it was given, and a photo's file is too. The folder is looked
    /// at first: asking for a file makes the folder it's in.
    @Test func theBotsPhotosAreInTheRunsTemporaryFolder() async throws {
        try await SharedSessionGate.run {
        func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let given = try #require(ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 }, "no TMPDIR given")
        let tmp = resolved(URL(fileURLWithPath: given, isDirectory: true))
        let folder = try #require(BotAvatarStore.photoFolder)
        try #require(resolved(folder).hasPrefix(tmp + "/"), "the photos are in \(folder.path), not in \(tmp)")
        let file = try #require(BotAvatarStore.photoURL(forKey: "vory-708-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1]).write(to: file)
        #expect(resolved(file).hasPrefix(resolved(folder) + "/"))
        print("VORY-708 PHOTOS: \(resolved(folder))")
        }
    }

    @Test func theAppDelegateStartedNothing() async throws {
        try await SharedSessionGate.run {
        #expect(!BackupScheduler.isRunning)
        }
    }

    /// The canary: the host's own defaults are com.vorantx.vory.unittest's; the test never reads com.vorantx.vory's.
    @Test func theHostsDefaultsAreItsOwnDomain() async throws {
        try await SharedSessionGate.run {
        let key = "vory-708-canary-" + UUID().uuidString
        UserDefaults.standard.set("canary", forKey: key)
        UserDefaults.standard.synchronize()
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let domain = UserDefaults.standard.persistentDomain(forName: TestHostGuard.bundleID)
        #expect(domain?[key] as? String == "canary")
        }
    }
}
#endif
