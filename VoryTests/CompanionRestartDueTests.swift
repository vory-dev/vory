import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// An update of the Companion whose restart never came (#901): this build's files are on the gateway and the old code still
/// runs. Software Update then offers the restart instead of "up to date", but never while a Companion is loading its new
/// files by itself, and never on the word of a check that failed. Read from a setup model set as a check leaves it, or from
/// checks of a gateway whose files are answered in process. The time limit leaves room to wait for the shared Keychain's turn.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct CompanionRestartDueTests {
    /// The gateway's files as a check reads them.
    final class Files: URLProtocol {
        struct State {
            /// What each file holds, by its name. One that isn't here isn't on the gateway.
            var text: [String: String] = [:]
            /// Files that can't be read right now.
            var broken: Set<String> = []
            /// The checks so far: each one begins with plugin.yaml.
            var checks = 0
            /// From this check on every file can be read again.
            var mendedAt: Int?
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var state = State()
        static func with<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let path = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value ?? ""
            let name = path.split(separator: "/").last.map(String.init) ?? ""
            let (status, body) = Self.with { s -> (Int, String) in
                if name == "plugin.yaml" {
                    s.checks += 1
                    if s.checks == s.mendedAt { s.broken = [] }
                }
                if s.broken.contains(name) { return (500, #"{"detail":"the file can't be read"}"#) }
                guard let text = s.text[name] else { return (404, #"{"detail":"no such file"}"#) }
                return (200, #"{"data_url":"data:text/plain;base64,\#(Data(text.utf8).base64EncodedString())"}"#)
            }
            let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let domain = "dev.vory.tests.companionrestart." + UUID().uuidString
    private func clear() { UserDefaults.standard.removePersistentDomain(forName: domain) }
    private let everyFile: Set<String> = ["plugin.yaml", "hermes_push.py", "status.json"]
    private var checks: Int { Files.with { $0.checks } }

    private static let home = "/home/hermes/.hermes"
    private func runtime(home: String? = Self.home, of gateway: GatewayConnection = .demo) -> GatewayRuntime {
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let rt = GatewayRuntime(connection: gateway, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Files.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { request, session in GatewayTransport.network.makeFramePipe(request, session) }))
        rt.socketEnabled = false
        rt.profileHome = home
        return rt
    }
    /// A gateway with this build's files on it and `running` in its heartbeat.
    private func answer(running: String, broken: Set<String> = [], mendedAt: Int? = nil) throws {
        let text = ["plugin.yaml": try bundled("plugin", "yaml", "hermes-push/plugin"), "hermes_push.py": try bundled("hermes_push", "py", "hermes-push"),
                    "status.json": String(decoding: try heartbeat(running), as: UTF8.self)]
        Files.with { $0 = Files.State(text: text, broken: broken, mendedAt: mendedAt) }
    }
    private func bundled(_ name: String, _ type: String, _ folder: String) throws -> String {
        let url = try #require(Bundle.main.url(forResource: name, withExtension: type, subdirectory: folder) ?? Bundle.main.url(forResource: name, withExtension: type))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// This build's files on the gateway, unless `files` says otherwise, and a heartbeat `age` seconds old from `running`.
    private func setup(running: String?, age: TimeInterval = 2, files: Bool = true) throws -> PushSetupModel {
        let s = PushSetupModel()
        s.installedVersion = files ? PushSetupModel.bundledPluginVersion : "1.0.11"
        s.installedScriptMatches = files
        try report(s, running, age: age)
        return s
    }
    private func report(_ s: PushSetupModel, _ running: String?, age: TimeInterval = 2) throws {
        guard let running else { s.heartbeat = nil; return }
        s.heartbeat = try JSONDecoder().decode(PushSetupModel.CompanionHeartbeat.self, from: heartbeat(running, age: age))
    }
    private func heartbeat(_ running: String, age: TimeInterval = 2) throws -> Data {
        let current = running == PushSetupModel.bundledPluginVersion
        let object: [String: Any] = ["version": running, "connected": true, "updated_at": Date().timeIntervalSince1970 - age,
                                     "script_sha256": current ? PushSetupModel.bundledScriptSHA256 : String(repeating: "0", count: 64)]
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test func softwareUpdateSaysWhichOfTheTwo() {
        #expect(CompanionUpdatePhase.of(available: false, updating: false, console: false, outcome: nil, restartDue: true) == .restartDue)
        #expect(CompanionUpdatePhase.of(available: false, updating: false, console: false, outcome: nil, restartDue: false) == .upToDate)
        // An update to install, one under way and one just done come first.
        #expect(CompanionUpdatePhase.of(available: true, updating: false, console: false, outcome: nil, restartDue: true) == .available)
        #expect(CompanionUpdatePhase.of(available: false, updating: true, console: true, outcome: nil, restartDue: true) == .working)
        #expect(CompanionUpdatePhase.of(available: false, updating: true, console: true, outcome: (true, "Updated"), restartDue: true) == .complete)
    }

    @Test func oneTooOldToReloadIsDueAtOnce() throws {
        let s = try setup(running: "1.0.11")
        s.noteRestart(now: start)
        #expect(s.restartDue)
        #expect(!s.reloadingItself)
        #expect(s.restartAdvice.contains("older companion"), "\(s.restartAdvice)")
        // Once the new one reports in, nothing is due.
        try report(s, PushSetupModel.bundledPluginVersion)
        s.noteRestart(now: start + 5)
        #expect(!s.restartDue)
        #expect(!s.reloadingItself)
    }

    /// From 1.0.12 on a Companion loads new files by itself: neither "up to date" nor a restart until it had half a minute.
    @Test func oneThatReloadsItselfGetsItsHalfMinute() throws {
        let s = try setup(running: "1.0.12")
        for seconds in [0.0, 3, 29] {
            s.noteRestart(now: start + seconds)
            #expect(!s.restartDue, "after \(seconds) s")
            #expect(s.reloadingItself, "after \(seconds) s")
        }
        s.noteRestart(now: start + 30)
        #expect(s.restartDue)
        #expect(!s.reloadingItself)
    }

    @Test func anUpdatePickedUpInPlaceNeverAsksForARestart() throws {
        let s = try setup(running: "1.0.12")
        s.noteRestart(now: start)
        try report(s, PushSetupModel.bundledPluginVersion)
        s.noteRestart(now: start + 6)
        #expect(!s.restartDue)
        #expect(!s.reloadingItself)
        // The next update gets a half minute of its own, however long ago the first was.
        try report(s, "1.0.12")
        s.noteRestart(now: start + 600)
        #expect(!s.restartDue)
        #expect(s.reloadingItself)
    }

    /// A Companion that has only stopped reporting gets words about that, and isn't called an older one.
    @Test func oneThatStoppedReportingGetsItsOwnWords() throws {
        let current = try setup(running: PushSetupModel.bundledPluginVersion, age: 3600)
        current.noteRestart(now: start)
        #expect(!current.restartDue)
        #expect(!current.reportsIn)
        #expect(current.restartAdvice.contains("stopped writing heartbeats"), "\(current.restartAdvice)")
        // With the old code last seen there, the files on it still wait for a restart.
        let older = try setup(running: "1.0.12", age: 3600)
        older.noteRestart(now: start)
        #expect(older.restartDue)
        #expect(older.restartAdvice.contains("stopped writing heartbeats"), "\(older.restartAdvice)")
        let silent = try setup(running: nil)
        silent.noteRestart(now: start)
        #expect(silent.restartDue)
        #expect(silent.restartAdvice.contains("No heartbeat yet"), "\(silent.restartAdvice)")
    }

    @Test func anUpdateThatIsntInstalledIsNoRestart() throws {
        let s = try setup(running: "1.0.11", files: false)
        s.noteRestart(now: start)
        #expect(s.updateAvailable)
        #expect(!s.restartDue)
        #expect(!s.reloadingItself)
    }

    /// The files match and the heartbeat can't be read. Taken by halves, that says "up to date" over whatever runs there.
    @Test func aCheckThatBreaksOffSaysNothing() async throws {
        defer { clear() }
        let s = PushSetupModel(), rt = runtime()
        #expect(s.stillChecking)
        try answer(running: "1.0.11", broken: ["status.json"])
        await s.checkCompanion(runtime: rt)
        #expect(s.companionCheckError != nil)
        #expect(!s.companionRead)
        #expect(!s.stillChecking)
        #expect(s.installedVersion == nil)
        #expect(!s.installedScriptMatches)
        // Once all of it can be read, the restart is due.
        try answer(running: "1.0.11")
        await s.checkCompanion(runtime: rt)
        #expect(s.companionCheckError == nil, "\(s.companionCheckError ?? "")")
        #expect(s.companionRead)
        #expect(!s.updateAvailable)
        #expect(s.restartDue)
        // A later check that breaks off leaves that as it was, though the script it did read is another one.
        Files.with { $0.text["hermes_push.py"] = "# another build"; $0.broken = ["status.json"] }
        await s.checkCompanion(runtime: rt)
        #expect(s.companionCheckError != nil)
        #expect(s.companionRead)
        #expect(!s.updateAvailable)
        #expect(s.restartDue)
    }

    /// A status.json that was left empty, as on a full disk, doesn't say what runs there. The files alone still tell that there
    /// is an update, and an old Companion that died that way needs it. With this build's files it is a check that failed.
    @Test func anEmptyStatusFileLeavesTheUpdateOffered() async throws {
        defer { clear() }
        let rt = runtime()
        try answer(running: "1.0.11")
        Files.with { $0.text["plugin.yaml"] = "version: \"1.0.11\"\n"; $0.text["hermes_push.py"] = "# an older build"; $0.text["status.json"] = "" }
        let older = PushSetupModel()
        await older.checkCompanion(runtime: rt)
        #expect(older.companionCheckError != nil)
        #expect(older.companionRead)
        #expect(older.installedVersion == "1.0.11")
        #expect(older.updateAvailable)
        #expect(!older.restartDue)
        #expect(!older.reloadingItself)
        // One that can't be fetched is a failed check, whatever the files.
        Files.with { $0.broken = ["status.json"] }
        let unanswered = PushSetupModel()
        await unanswered.checkCompanion(runtime: rt)
        #expect(unanswered.companionCheckError != nil)
        #expect(!unanswered.companionRead)
        #expect(unanswered.installedVersion == nil)
        // With this build's files it may have been read in the middle of a write: the next good check settles it.
        try answer(running: "1.0.11")
        Files.with { $0.text["status.json"] = "" }
        let current = PushSetupModel()
        await current.checkCompanion(runtime: rt)
        #expect(current.companionCheckError != nil)
        #expect(!current.companionRead)
        #expect(current.installedVersion == nil)
        #expect(!current.restartDue)
        try answer(running: "1.0.11")
        await current.checkCompanion(runtime: rt)
        #expect(current.companionRead)
        #expect(current.restartDue)
    }

    /// What the app knows of the Companion outlives a check that failed: its badges, About's line, and that the Companion sends
    /// the notifications, so that the app posts none of its own beside them.
    @Test func aFailedCheckChangesNothingKnown() async throws {
        defer { clear() }
        let rt = runtime()
        try answer(running: "1.0.11")
        Files.with { $0.text["plugin.yaml"] = "version: \"1.0.11\"\n"; $0.text["hermes_push.py"] = "# an older build" }
        let worked = PushSetupModel()
        await worked.checkCompanion(runtime: rt)
        let known = AppModel.companionKnown((false, nil), after: worked)
        #expect(known.update)
        #expect(known.version == "1.0.11")
        Files.with { $0.broken = everyFile }
        let failed = PushSetupModel()
        await failed.checkCompanion(runtime: rt)
        #expect(failed.companionCheckError != nil)
        let kept = AppModel.companionKnown(known, after: failed)
        #expect(kept.update)
        #expect(kept.version == "1.0.11")
        // One that worked and found none there does say so.
        Files.with { $0 = Files.State() }
        let none = PushSetupModel()
        await none.checkCompanion(runtime: rt)
        #expect(none.companionCheckError == nil, "\(none.companionCheckError ?? "")")
        let gone = AppModel.companionKnown(known, after: none)
        #expect(!gone.update)
        #expect(gone.version == nil)
    }

    /// This device's own file serves one line in Diagnostics. When it can't be read, that line stays and the check goes on. The
    /// registrar's id is in the in-memory Keychain and in this test's own defaults.
    @Test func thisDevicesFileDoesntStopACheck() async throws {
        defer { clear() }
        try await SharedSessionGate.run {
        try await FirstUnlockSecretsTests.preserved {
            let push = PushRegistrar(defaults: try #require(UserDefaults(suiteName: domain))), file = push.installID + ".json"
            let s = PushSetupModel(), rt = runtime()
            rt.pushRegistrar = push
            try answer(running: PushSetupModel.bundledPluginVersion)
            Files.with { $0.text[file] = #"{"live_activity_token":"made-up","live_activity_session_id":"chat-1"}"# }
            await s.checkCompanion(runtime: rt)
            #expect(s.companionRead)
            #expect(s.deviceFileLiveActivity?.contains("chat-1") == true, "\(s.deviceFileLiveActivity ?? "no line")")
            // It can't be read, and there is an update by now.
            Files.with { $0.broken = [file]; $0.text["plugin.yaml"] = "version: \"1.0.11\"\n"; $0.text["hermes_push.py"] = "# an older build" }
            await s.checkCompanion(runtime: rt)
            #expect(s.companionCheckError == nil, "\(s.companionCheckError ?? "")")
            #expect(s.updateAvailable)
            #expect(s.deviceFileLiveActivity?.contains("chat-1") == true, "\(s.deviceFileLiveActivity ?? "no line")")
            // Where it's gone, so is the line.
            Files.with { $0.broken = []; $0.text[file] = nil }
            await s.checkCompanion(runtime: rt)
            #expect(s.companionRead)
            #expect(s.deviceFileLiveActivity == nil, "\(s.deviceFileLiveActivity ?? "")")
        }
        }
    }

    /// The question after a first gateway: install the Companion, or the one that's there already. Neither on a failed check.
    @Test func aFailedCheckOffersNoInstall() async throws {
        defer { clear() }
        let rt = runtime()
        try answer(running: PushSetupModel.bundledPluginVersion, broken: ["plugin.yaml"])
        do {
            let found = try await CompanionPromptSheet.installedVersion(on: rt)
            Issue.record("a check that failed gave an answer: \(found ?? "not installed")")
        } catch {}
        Files.with { $0.broken = [] }
        #expect(try await CompanionPromptSheet.installedVersion(on: rt) == PushSetupModel.bundledPluginVersion)
        // An older one is there too, with nothing in its status.json.
        Files.with { $0.text["plugin.yaml"] = "version: \"1.0.11\"\n"; $0.text["status.json"] = "" }
        #expect(try await CompanionPromptSheet.installedVersion(on: rt) == "1.0.11")
        Files.with { $0 = Files.State() }
        #expect(try await CompanionPromptSheet.installedVersion(on: rt) == nil)
    }

    /// It is asked of a gateway of one's own, once that has said where its files are. Right after it was added there can be none
    /// in use yet, or still the demo.
    @Test func theOfferWaitsForAGatewayOfOnesOwn() async throws {
        defer { clear() }
        let store = ConnectionStore(defaults: UserDefaults(suiteName: domain)!, connections: [])
        let own = GatewayRuntime(connection: GatewayConnection(name: "Own", gateway: try GatewayURL.normalize("http://own.test"), authMode: .sessionToken), store: store)
        let demo = runtime()
        var looks = 0
        let asked = await CompanionPromptSheet.gatewayToAsk({
            looks += 1
            if looks == 1 { return nil }
            if looks == 2 { return demo }
            if looks == 4 { own.profileHome = "/home/hermes/.hermes" }
            return own
        }, every: .milliseconds(1))
        #expect(asked === own)
        #expect(looks == 4)
        // The demo alone is never asked, and the wait ends.
        let none = await CompanionPromptSheet.gatewayToAsk({ demo }, tries: 3, every: .milliseconds(1))
        #expect(none == nil)
    }

    /// "Check again" on a page that was read before: a check that fails says so, and its time isn't the button's.
    @Test func aFailedRecheckSaysSo() async throws {
        defer { clear() }
        let s = PushSetupModel(), rt = runtime()
        try answer(running: PushSetupModel.bundledPluginVersion, broken: everyFile)
        await s.checkCompanion(runtime: rt)
        // Never read: the page has nothing but that.
        #expect(!s.companionRead)
        #expect(!s.recheckFailed)
        #expect(s.checkFailure != nil)
        #expect(s.companionReadAt == nil)
        try answer(running: PushSetupModel.bundledPluginVersion)
        await s.checkCompanion(runtime: rt)
        #expect(!s.recheckFailed)
        #expect(s.checkFailure == nil)
        let read = try #require(s.companionReadAt)
        Files.with { $0.broken = everyFile }
        await s.checkCompanion(runtime: rt)
        #expect(s.recheckFailed)
        #expect(s.checkFailure != nil)
        #expect(s.companionReadAt == read)
        #expect(s.installedVersion == PushSetupModel.bundledPluginVersion)
        // An update or a restart under way has its own words.
        s.updating = true
        #expect(!s.recheckFailed)
        s.updating = false
        // So it is where the connection doesn't know its folder.
        rt.profileHome = nil
        await s.checkCompanion(runtime: rt)
        #expect(s.recheckFailed)
        #expect(s.checkFailure?.contains("home folder") == true, "\(s.checkFailure ?? "")")
        #expect(s.companionReadAt == read)
        rt.profileHome = "/home/hermes/.hermes"
        // An update that only its files tell, over an empty status.json, is a check that worked.
        try answer(running: "1.0.11")
        Files.with { $0.text["plugin.yaml"] = "version: \"1.0.11\"\n"; $0.text["hermes_push.py"] = "# an older build"; $0.text["status.json"] = "" }
        await s.checkCompanion(runtime: rt)
        #expect(s.updateAvailable)
        #expect(!s.recheckFailed)
        let readAgain = try #require(s.companionReadAt)
        #expect(readAgain > read)
    }

    /// The half minute is long over and the gateway doesn't answer at first, as after a while in the background: the old
    /// heartbeat alone asks for no restart. The first check that works says which it is.
    @Test func onlyACheckThatWorkedMakesARestartDue() async throws {
        defer { clear() }
        let rt = runtime()
        try answer(running: PushSetupModel.bundledPluginVersion, broken: everyFile, mendedAt: 3)
        let reloaded = try setup(running: "1.0.12")
        reloaded.noteRestart(now: Date() - 40)
        #expect(reloaded.reloadingItself)
        await reloaded.letItReload(runtime: rt, every: .milliseconds(10))
        #expect(checks == 3)
        #expect(reloaded.companionCheckError == nil, "\(reloaded.companionCheckError ?? "")")
        #expect(!reloaded.restartDue)
        #expect(!reloaded.reloadingItself)
        // With the old code still there at that check, the restart is due.
        try answer(running: "1.0.12", broken: everyFile, mendedAt: 3)
        let older = try setup(running: "1.0.12")
        older.noteRestart(now: Date() - 40)
        await older.letItReload(runtime: rt, every: .milliseconds(10))
        #expect(checks == 3)
        #expect(older.restartDue)
    }

    /// A gateway that stops answering ends the wait, as neither "up to date" nor a restart.
    @Test func checksThatKeepFailingEndTheWait() async throws {
        defer { clear() }
        let s = PushSetupModel(), rt = runtime()
        try answer(running: "1.0.12")
        await s.checkCompanion(runtime: rt)
        #expect(s.companionRead)
        #expect(s.reloadingItself)
        try answer(running: "1.0.12", broken: everyFile)
        await s.letItReload(runtime: rt, every: .milliseconds(10))
        #expect(checks == PushSetupModel.failedChecks)
        #expect(!s.reloadingItself)
        #expect(!s.restartDue)
        #expect(!s.companionRead)
        #expect(!s.stillChecking)
        // The next one that works starts the half minute anew.
        try answer(running: "1.0.12")
        await s.checkCompanion(runtime: rt)
        #expect(s.companionRead)
        #expect(s.reloadingItself)
    }

    // MARK: A connection that is new (#900)

    private static let address = "http://companion.test:9119"
    /// The address in the Companion's own settings on the gateway, which isn't the one Vory uses.
    private func saveTheAddress() { Files.with { $0.text["hermes-push.conf"] = "HERMES_PUSH_GATEWAY_URL=\(Self.address)\n" } }

    /// A connection learns the gateway's folder a moment after the page opens. The page waits for it, and then reads the
    /// address from there.
    @Test func aFolderThatComesLateIsWaitedFor() async throws {
        defer { clear() }
        try answer(running: PushSetupModel.bundledPluginVersion)
        saveTheAddress()
        let s = PushSetupModel(), rt = runtime(home: nil)
        let first = Task { await s.opened(runtime: rt) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(s.stillChecking)
        #expect(s.gatewayURL.isEmpty)
        // The folder coming ends the page's first run and starts the second.
        first.cancel()
        await first.value
        #expect(s.stillChecking)
        rt.profileHome = Self.home
        await s.opened(runtime: rt)
        #expect(s.companionCheckError == nil, "\(s.companionCheckError ?? "")")
        #expect(s.companionRead)
        #expect(s.gatewayURL == Self.address)
    }

    /// Where the folder doesn't come, the wait ends with the reason, and the address is still read if it comes after all.
    @Test func aFolderThatNeverComesEndsTheWait() async throws {
        defer { clear() }
        try answer(running: PushSetupModel.bundledPluginVersion)
        saveTheAddress()
        let s = PushSetupModel(), rt = runtime(home: nil)
        await s.opened(runtime: rt, patience: .milliseconds(10))
        #expect(checks == 0)
        #expect(!s.stillChecking)
        #expect(!s.companionRead)
        #expect(s.companionCheckError?.contains("home folder") == true, "\(s.companionCheckError ?? "")")
        #expect(s.gatewayURL.isEmpty)
        rt.profileHome = Self.home
        await s.opened(runtime: rt)
        #expect(s.companionRead)
        #expect(s.gatewayURL == Self.address)
    }

    /// Signing in to the same gateway again makes a new connection, whose folder comes late too. The setup is read again, and
    /// the address and the Companion's sign-in that were put in by then stay.
    @Test func signingInAgainKeepsWhatWasTyped() async throws {
        defer { clear() }
        try answer(running: PushSetupModel.bundledPluginVersion)
        saveTheAddress()
        let s = PushSetupModel()
        await s.opened(runtime: runtime())
        #expect(s.gatewayURL == Self.address)
        // The Companion was turned down, and has been signed in again on this page.
        let turnedDown: [String: Any] = ["version": PushSetupModel.bundledPluginVersion, "connected": false, "updated_at": Date().timeIntervalSince1970,
                                         "error": "HTTP 401 (sign-in rejected)", "script_sha256": PushSetupModel.bundledScriptSHA256]
        let status = String(decoding: try JSONSerialization.data(withJSONObject: turnedDown), as: UTF8.self)
        Files.with { $0.text["status.json"] = status; $0.checks = 0 }
        s.gatewayURL = "http://typed.test:9119"
        s.companionSecrets = GatewaySecrets(accessToken: "made-up")
        s.freshSignIn = true
        let again = runtime(home: nil)
        await s.opened(runtime: again, patience: .milliseconds(10))
        again.profileHome = Self.home
        await s.opened(runtime: again)
        #expect(checks == 1)
        #expect(s.heartbeat?.connected == false)
        #expect(s.freshSignIn)
        #expect(!s.signInRefused)
        #expect(s.companionSecrets?.accessToken == "made-up")
        #expect(s.gatewayURL == "http://typed.test:9119")
    }

    /// Whether a restart was asked for over this connection.
    private func restarted(_ rt: GatewayRuntime) -> Bool { rt.maintenance.phase != .idle }

    /// Signed in again during the countdown: the old connection is gone by its end, and the restart goes over the new one.
    @Test func theCountdownRestartsOverTheConnectionInUse() async throws {
        defer { clear() }
        try answer(running: "1.0.12")
        let s = PushSetupModel(), before = runtime(), now = runtime()
        s.inUse = { now }
        s.scheduleRestartCountdown(runtime: before, seconds: 0.1)
        for _ in 0..<100 where !restarted(before) && !restarted(now) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(restarted(now))
        #expect(!restarted(before))
        s.stopWaitingForRestart()
    }

    /// With no connection at the countdown's end, or another gateway's, nothing is restarted and the restart stays due.
    @Test func aCountdownWithoutItsGatewayLeavesTheRestartDue() async throws {
        defer { clear() }
        try answer(running: "1.0.12")
        let gateway = runtime(), other = runtime(of: GatewayConnection(name: "Other", gateway: try GatewayURL.normalize("http://other.test"), authMode: .sessionToken))
        for inUse in [nil, other] {
            let s = PushSetupModel()
            s.inUse = { inUse }
            s.scheduleRestartCountdown(runtime: gateway, seconds: 0.1)
            for _ in 0..<100 where s.restartCountdownEnd != nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(s.restartCountdownEnd == nil)
            // A tap on "Restart Gateway now" at that moment does nothing either.
            let tap = Task { await s.restartNow(runtime: gateway) }
            try await Task.sleep(for: .milliseconds(300))
            #expect(s.restartPending)
            #expect(!s.restarting)
            #expect(!restarted(gateway) && !restarted(other))
            s.stopWaitingForRestart()
            await tap.value
        }
    }

    /// Two taps at once, or a tap as the countdown ends: the second one ends there. A wait of its own would go on after
    /// "Finish later", which ends only the last one.
    @Test func aSecondTapStartsNoWaitOfItsOwn() async throws {
        defer { clear() }
        try answer(running: PushSetupModel.bundledPluginVersion)
        let s = PushSetupModel(), rt = runtime()
        s.inUse = { rt }
        s.restartPending = true
        let first = Task { await s.restartNow(runtime: rt) }
        // Whether the restart is still waited for as the second tap ends. It is only if that one had no wait.
        let second = Task { await s.restartNow(runtime: rt); return s.restarting }
        try await Task.sleep(for: .milliseconds(300))
        #expect(s.restarting)
        // The Companion reports in after the restart, which ends every wait.
        let back = String(decoding: try heartbeat(PushSetupModel.bundledPluginVersion, age: -60), as: UTF8.self)
        Files.with { $0.text["status.json"] = back }
        #expect(await second.value, "the second tap waited for a restart of its own")
        await first.value
        #expect(!s.restarting)
        #expect(!s.restartPending)
    }
}
