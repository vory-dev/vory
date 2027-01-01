#if os(iOS)
import Foundation
import Testing
import UserNotifications
@testable import Vory
@testable import VoryCore

/// Which folder on the gateway this app's files for the Companion go to, when one gateway has several bots, and which of their
/// chats the app tells of by itself. The Companion reads one folder, whichever bot is in use here. The gateway is made up: its
/// calls and its files are answered in process.
@MainActor @Suite(.serialized, .timeLimit(.minutes(5))) struct CompanionFolderTests {
    nonisolated static let own = "/home/hermes/.hermes"
    nonisolated static let works = "/home/hermes/.hermes/profiles/work"

    /// This gateway's address, its backup address, and another gateway's.
    nonisolated static let here = "https://127.0.0.1:1", backup = "https://127.0.0.1:3", other = "https://127.0.0.1:5"

    /// Whose folder a gateway names when it's asked with a bot: that bot's, or one for all of them. Or "work" has a gateway of its
    /// own, and this one refuses it.
    enum Kind: Sendable { case eachItsOwn, oneForAll, refusesWork }

    /// The gateways by their port: their files by the whole path, and their lists. One is in use, the other for whoever switches.
    final class Gateway: URLProtocol {
        struct State {
            var files: [String: String] = [:]
            var bots = ["default", "work"]
            /// The bot the gateway runs as: its own plugins are in that one's folder.
            var runsAs = "default"
            /// Whether it names that bot, or that bot's folder, when it's asked.
            var saysItsBot = true
            /// Files that can't be read right now.
            var broken: Set<String> = []
            /// Files and routes that don't answer as long as they're in here. After that they do, or the call has run out of time.
            var silent: Set<String> = [], timesOut = false
            /// Every route asked for, and every file asked for by name.
            var routes: [String] = [], looked: [String] = []
            /// What was answered to the approval that waits in "chat-asks".
            var answered: [String] = []
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var states: [Int: State] = [:]
        static func with<T>(_ port: Int = 1, _ body: (inout State) -> T) -> T { lock.withLock { body(&states[port, default: State()]) } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!, port = url.port == 5 ? 5 : 1, method = request.httpMethod ?? "GET"
            let asked = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value
            let sent = try? JSONDecoder().decode(JSONValue.self, from: sentBody())
            let (status, answer) = Self.with(port) { Self.answer(method + " " + url.path, asked: asked, sent: sent, &$0) }
            let name = asked ?? url.path
            guard Self.with(port, { $0.silent.contains(name) }) else { return say(status, answer) }
            nonisolated(unsafe) let call = self
            DispatchQueue.global().async {
                while Gateway.with(port, { $0.silent.contains(name) }) { usleep(20_000) }
                if Gateway.with(port, { $0.timesOut }) {
                    call.client?.urlProtocol(call, didFailWithError: URLError(.timedOut))
                } else {
                    call.say(status, answer)
                }
            }
        }
        private func say(_ status: Int, _ answer: JSONValue) {
            let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: (try? JSONEncoder().encode(answer)) ?? Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}

        private static func answer(_ route: String, asked: String?, sent: JSONValue?, _ s: inout State) -> (Int, JSONValue) {
            s.routes.append(route)
            switch route {
            case "GET /api/profiles":
                let bots = s.bots.map { name in
                    JSONValue.object(["name": .string(name), "path": .string(CompanionFolderTests.folder(of: name)), "is_default": .bool(name == "default")])
                }
                return (200, ["profiles": .array(bots)])
            case "GET /api/profiles/active":
                return s.saysItsBot ? (200, ["active": "default", "current": .string(s.runsAs)]) : (500, ["detail": "Internal Server Error"])
            case "GET /api/files/read":
                let path = asked ?? ""
                s.looked.append(path)
                if s.broken.contains(path) { return (500, ["detail": "the file can't be read"]) }
                guard let text = s.files[path] else { return (404, ["detail": "File not found"]) }
                return (200, ["data_url": .string("data:text/plain;base64," + Data(text.utf8).base64EncodedString())])
            case "POST /api/files/upload":
                guard let path = sent?["path"]?.stringValue, let url = sent?["data_url"]?.stringValue, let comma = url.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(url[url.index(after: comma)...])) else { return (400, ["detail": "no file in it"]) }
                s.files[path] = String(decoding: data, as: UTF8.self)
                return (200, ["ok": true, "path": .string(path)])
            case "DELETE /api/files":
                guard let path = sent?["path"]?.stringValue, s.files.removeValue(forKey: path) != nil else { return (404, ["detail": "File not found"]) }
                return (200, ["ok": true])
            default:
                return (404, ["detail": "Not Found"])
            }
        }
        private func sentBody() -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            return data
        }
    }
    /// "custom" is what a gateway calls itself that runs from a folder of its own, outside its bots' folders.
    nonisolated static func folder(of bot: String) -> String {
        switch bot {
        case "default": own
        case "custom": "/srv/hermes"
        default: own + "/profiles/" + bot
        }
    }

    /// The connection. Each call is answered at once: the one for the folder by `kind`, the one for the Bot Chats with one for
    /// each bot, every other with nothing in it.
    final class Wire: GatewayFramePipe, @unchecked Sendable {
        private let line = LostAnswerTests.Line([LostAnswerTests.ready])
        private let kind: Kind, port: Int
        init(_ kind: Kind, port: Int) { self.kind = kind; self.port = port }
        func resume() {}
        func send(_ text: String) async throws {
            try await line.send(text)
            guard let call = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), let id = call["id"] else { return }
            // Not a call but an answer: the one to the approval.
            if let choice = call["result"]?["choice"]?.stringValue { Gateway.with(port) { $0.answered.append(choice) } }
            guard let method = call["method"]?.stringValue else { return }
            var result: JSONValue = .object([:]), refusal: JSONValue?
            if method == "config.get" {
                let bot = kind == .oneForAll ? nil : call["params"]?["profile"]?.stringValue
                result = ["home": .string(CompanionFolderTests.folder(of: bot ?? Gateway.with(port) { $0.runsAs }))]
                if kind == .refusesWork, bot == "work" { refusal = ["code": 4001, "message": "profile_mismatch", "data": ["reason": "profile_mismatch"]] }
                if bot == nil, !Gateway.with(port, { $0.saysItsBot }) { refusal = ["code": 5000, "message": "internal error"] }
            } else if method == "profiles.list" {
                let bots = ["default", "work"].map { name in
                    JSONValue.object(["name": .string(name), "canonical_session": ["id": .string("bot-chat-" + name), "title": "Bot Chat"]])
                }
                result = ["profiles": .array(bots)]
            } else if method == "session.resume", call["params"]?["session_id"]?.stringValue == "chat-asks" {
                let asks: JSONValue = ["session_id": "s1", "request_id": "ap-1", "command": "ls", "choices": ["once", "deny"]]
                result = ["session_id": "s1", "stored_session_id": "chat-asks", "running": true, "messages": [],
                          "open_requests": [["id": "srq-1", "method": "approval", "params": asks]]]
            }
            var answer: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
            if let refusal { answer["error"] = refusal } else { answer["result"] = result }
            line.say(String(decoding: try JSONEncoder().encode(answer), as: UTF8.self))
        }
        func receive() async throws -> String { try await line.receive() }
        func close() { line.close() }
        var closeInfo: (code: Int, reason: String) { line.closeInfo }
    }

    // MARK: A gateway and this device

    private let domain = "dev.vory.tests.companionfolder." + UUID().uuidString

    /// The Companion's files in `folder`, as one that runs leaves them. It names the gateway's address the app gave it at its install.
    private func companion(in folder: String, for gateway: String = Self.here, connected: Bool = true) -> [String: String] {
        let version = PushSetupModel.bundledPluginVersion, now = Date().timeIntervalSince1970
        return [folder + "/plugins/vory-push/plugin.yaml": "name: vory-push\nversion: \"\(version)\"\n",
                folder + "/push/status.json": #"{"version":"\#(version)","connected":\#(connected),"updated_at":\#(now),"gateway":"\#(gateway)"}"#]
    }

    /// A runtime for the gateway at `address`, not connected yet. The one in use has a backup address.
    private func runtime(_ kind: Kind, at address: String = Self.here, _ push: PushRegistrar) throws -> GatewayRuntime {
        let gateway = try GatewayConnection(name: "folders", gateway: GatewayURL.normalize(address), authMode: .sessionToken,
                                            alternate: address == Self.here ? GatewayURL.normalize(Self.backup) : nil)
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [], keepsNothing: true)
        let port = address == Self.other ? 5 : 1
        let rt = GatewayRuntime(connection: gateway, store: store, transport: GatewayTransport(makeHTTPSession: {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Gateway.self]
            return URLSession(configuration: cfg)
        }, makeFramePipe: { _, _ in Wire(kind, port: port) }))
        rt.pushRegistrar = push
        return rt
    }

    /// Runs `body` with this device connected to a gateway whose bots are "default" and "work", with `first` in use. The settings
    /// it reads are the test's own while it runs. With `opens` off, `body` opens the gateway itself.
    private func connected(_ kind: Kind, socket: Bool = true, opens: Bool = true, first: String = "default", _ state: Gateway.State,
                           _ body: (GatewayRuntime, PushRegistrar) async throws -> Void) async throws {
        try await SharedSessionGate.run {
        try await FirstUnlockSecretsTests.preserved {
            let settings = UserDefaults.standard
            let keys = [PushRegistrar.muteDesktopOriginKey, PushRegistrar.enabledKey, GatewayRuntime.defaultProfileKey]
            let before = keys.map { ($0, settings.object(forKey: $0)) }
            defer {
                for (key, value) in before { settings.set(value, forKey: key) }
                settings.removePersistentDomain(forName: domain)
                PushRegistrar.ownGatewaysForTests = nil
            }
            settings.set(true, forKey: PushRegistrar.muteDesktopOriginKey)
            settings.set(true, forKey: PushRegistrar.enabledKey)
            settings.set(first, forKey: GatewayRuntime.defaultProfileKey)
            // Another gateway of the person's own is saved, so the relay isn't asked for anything.
            PushRegistrar.ownGatewaysForTests = [UUID()]
            Gateway.with { $0 = state }

            let push = PushRegistrar(defaults: try #require(UserDefaults(suiteName: domain)))
            push.deviceToken = "made-up-device"
            let rt = try runtime(kind, push)
            rt.socketEnabled = socket
            var failure: (any Error)?
            do {
                if opens {
                    if socket {
                        await rt.socket.connect()
                        try await until("the connection is open") { rt.socketState == .open }
                    }
                    // The bots' list puts the first one in use, and the gateway is asked for the rest with that.
                    await rt.loadProfiles()
                    try await until("the first round of questions is over", since: (0, 0), rt)
                    try #require(rt.selectedProfile == first, "NOT TESTED: \(rt.selectedProfile ?? "no bot") is in use")
                }
                try await body(rt, push)
            } catch { failure = error }
            Gateway.with { $0.silent = [] }
            // A start writes the widgets' numbers a moment later: into this test's Keychain, as long as it's there.
            if !opens { try? await Task.sleep(for: .milliseconds(300)) }
            await rt.stop()
            forget(rt)
            if let failure { throw failure }
        }
        }
    }
    /// What a gateway's start leaves in this app's settings goes with it.
    private func forget(_ rt: GatewayRuntime) {
        let settings = UserDefaults.standard, id = rt.connection.id.uuidString
        for key in settings.dictionaryRepresentation().keys where key.contains(id) { settings.removeObject(forKey: key) }
    }
    /// Waits 10 s at most.
    private func until(_ what: String, must: Bool = true, _ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard must else { return }
        Issue.record("NOT TESTED: waited 10 s until \(what); asked \(Gateway.with { $0.routes })")
        throw CancellationError()
    }
    /// Whether it's so within 5 s.
    private func soon(_ done: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }
    /// How often the gateway was asked for everything there is to know of it, by the last thing it's asked each time, and how often
    /// something went up to it. This device's registration does each time.
    private func rounds() -> (asked: Int, sent: Int) {
        Gateway.with { s in (s.routes.filter { $0 == "GET /api/model/options" }.count, s.routes.filter { $0 == "POST /api/files/upload" }.count) }
    }
    /// Waits until a round more is over. A registration that never goes up isn't said here but by the test, which looks where it went.
    private func until(_ what: String, since before: (asked: Int, sent: Int), _ rt: GatewayRuntime) async throws {
        if rt.socketEnabled { try await until(what) { rounds().asked > before.asked } }
        try await until(what, must: false) { rounds().sent > before.sent }
    }
    /// Puts `bot` in use, as "Make active" or a chat of that bot does, and waits until the gateway was asked again.
    private func use(_ bot: String, _ rt: GatewayRuntime) async throws {
        guard rt.selectedProfile != bot else { return }
        let before = rounds()
        rt.selectedProfile = bot
        try await until("the gateway was asked again with \(bot) in use", since: before, rt)
    }
    /// How often a Companion's heartbeat was looked for.
    private func looks() -> Int { Gateway.with { s in s.looked.filter { $0.hasSuffix("/push/status.json") }.count } }
    private func paths(_ part: String) -> [String] { Gateway.with { s in s.files.keys.filter { $0.contains(part) }.sorted() } }
    private func file(_ path: String) -> JSONValue? {
        Gateway.with { $0.files[path] }.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    // MARK: What a person meets

    private func theRegistrationStays(_ rt: GatewayRuntime, _ push: PushRegistrar) async throws {
        let read = "\(Self.own)/push/devices/\(push.installID).json"
        // One chat's activity is up, and this device is quiet for a Mac's chats.
        push.liveActivities["chat-0"] = (token: "made-up-first", startedAt: 1)
        await push.syncRegistration(runtime: rt)
        try #require(activities(in: read) == ["made-up-first"] && file(read)?["mute_desktop_origin"]?.boolValue == true,
                     "NOT TESTED: the first registration isn't there; there are \(paths("/push/"))")
        try await use("work", rt)
        // That activity ends and another chat's begins, and the switch in Settings goes off: each sends the registration again.
        push.liveActivities["chat-0"] = nil
        push.liveActivities["chat-1"] = (token: "made-up-second", startedAt: 2)
        UserDefaults.standard.set(false, forKey: PushRegistrar.muteDesktopOriginKey)
        await push.syncRegistration(runtime: rt)
        #expect(activities(in: read) == ["made-up-second"], "the Companion reads \(activities(in: read))")
        let quiet = file(read)?["mute_desktop_origin"]?.boolValue
        #expect(quiet == false, "quiet for a Mac's chats reads \(quiet.map { "\($0)" } ?? "nothing")")
        // A message sent leaves its mark, which goes up by itself.
        push.noteSend(session: "chat-1", runtime: rt)
        try await until("a message's mark is there") { !paths("/push/origins/chat-1.json").isEmpty }
        #expect(paths("/push/origins/chat-1.json") == ["\(Self.own)/push/origins/chat-1.json"], "the mark is in \(paths("/push/origins/"))")
        #expect(paths(Self.works).isEmpty, "with the other bot lie \(paths(Self.works))")
    }
    private func activities(in path: String) -> [String] {
        (file(path)?["live_activities"]?.arrayValue ?? []).compactMap { $0["token"]?.stringValue }
    }

    private func theCompanionIsFound(_ rt: GatewayRuntime) async throws {
        try await use("work", rt)
        let page = PushSetupModel()
        await page.checkCompanion(runtime: rt)
        try #require(page.companionRead, "NOT TESTED: the check failed: \(page.companionCheckError ?? "no reason")")
        #expect(page.installedVersion == PushSetupModel.bundledPluginVersion, "the page says \(page.installedVersion ?? "Not installed")")
        #expect(page.heartbeat?.connected == true, "the page has \(page.heartbeat == nil ? "no heartbeat" : "a heartbeat, not connected")")
    }

    private func aRemovedGatewayForgetsThisDevice(_ rt: GatewayRuntime, _ push: PushRegistrar) async throws {
        try #require(paths("/push/devices/").contains { $0.hasPrefix(Self.own + "/push/") }, "NOT TESTED: no first registration")
        try await use("work", rt)
        await push.removeRegistration(runtime: rt, everywhere: false)
        #expect(paths("/push/devices/").isEmpty, "still there: \(paths("/push/devices/"))")
    }

    /// Another bot is picked. What this device registers goes on to where the Companion reads, and nothing comes to lie with
    /// that bot, where nobody would read it or take it away.
    @Test func theRegistrationStaysWhereTheCompanionReads() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own))) { try await theRegistrationStays($0, $1) }
    }

    /// The Companion's page says what's installed, whichever bot is in use. On "Not installed" this app puts up its own
    /// notifications beside the Companion's.
    @Test func theCompanionIsFoundWithAnotherBotInUse() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own))) { rt, _ in try await theCompanionIsFound(rt) }
    }

    /// With the registration left behind, a removed gateway's Companion would go on sending to this device.
    @Test func aGatewayRemovedWithAnotherBotInUseForgetsThisDevice() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own))) { try await aRemovedGatewayForgetsThisDevice($0, $1) }
    }

    /// The Watch often has no socket, and takes the folders from the list of bots. If the gateway can't name the bot it runs as,
    /// it's the default bot's. No Companion is there yet, so nothing but the gateway's word tells where a first one goes.
    @Test(arguments: [("default", "work", own), ("custom", "work", own), ("work", "default", works)])
    func withoutASocketItsTheSameFolder(runsAs name: String, inUse bot: String, folder: String) async throws {
        try await connected(.oneForAll, socket: false, .init(runsAs: name)) { rt, _ in
            try await use(bot, rt)
            let there = paths("/push/devices/")
            #expect(rt.profileHome == folder, "running as \(name) it takes \(rt.profileHome ?? "no folder")")
            #expect(there.count == 1 && there.allSatisfy { $0.hasPrefix(folder + "/push/") }, "running as \(name) it's registered in \(there)")
        }
    }

    /// The system can put the Watch to sleep once its opening is over. This device is registered by then, also when the look for the
    /// Companion takes a moment.
    @Test func withoutASocketTheOpeningWaitsForTheRegistration() async throws {
        let state = Gateway.State(files: companion(in: Self.own), silent: [Self.heartbeat])
        try await connected(.oneForAll, socket: false, opens: false, state) { rt, _ in
            let comesBack = Task {
                try? await Task.sleep(for: .milliseconds(400))
                Gateway.with { $0.silent = [] }
            }
            await rt.start()
            let there = paths("/push/devices/")
            await comesBack.value
            #expect(there.count == 1 && there.allSatisfy { $0.hasPrefix(Self.own + "/push/") }, "with the opening over it's registered in \(there)")
        }
    }

    /// A bot that was started from another one has a copy of the Companion's files. Nothing runs from there.
    @Test func aCopyOfItIsntTakenForTheCompanion() async throws {
        let copy = ["\(Self.works)/plugins/vory-push/plugin.yaml": "name: vory-push\nversion: \"1.0.0\"\n"]
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own).merging(copy) { $1 })) { rt, _ in
            try await theCompanionIsFound(rt)
            let there = paths("/push/devices/")
            #expect(there.count == 1 && there.allSatisfy { $0.hasPrefix(Self.own + "/push/") }, "registered in \(there)")
        }
    }

    /// A bot with a gateway of its own is refused here, and the folder stays. That goes for the first one in use after the start, too.
    @Test(arguments: ["default", "work"]) func aBotThatIsRefusedLeavesTheFolder(first bot: String) async throws {
        try await connected(.refusesWork, first: bot, .init(files: companion(in: Self.own))) { rt, _ in
            try await use("work", rt)
            #expect(rt.profileHome == Self.own, "with \(bot) in use first it's \(rt.profileHome ?? "no folder")")
        }
    }

    /// The control: a gateway that names one folder for all its bots, as Hermes's older protocol does. Nothing changes there.
    @Test func withOneFolderForAllBotsItsAsBefore() async throws {
        let files = companion(in: Self.own)
        try await connected(.oneForAll, .init(files: files)) { try await theRegistrationStays($0, $1) }
        try await connected(.oneForAll, .init(files: files)) { rt, _ in try await theCompanionIsFound(rt) }
        try await connected(.oneForAll, .init(files: files)) { try await aRemovedGatewayForgetsThisDevice($0, $1) }
    }

    // MARK: A Companion in another bot's folder

    /// Put in by hand while that bot was in use, it reads there and nowhere else. It's found by the gateway it names, at either
    /// address, and goes on getting what it reads.
    @Test(arguments: [("default", here), ("work", here), ("default", backup)])
    func oneInAnotherBotsFolderIsntLost(inUse bot: String, itsGateway: String) async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.works, for: itsGateway))) { rt, push in
            try await use(bot, rt)
            push.liveActivities["chat-1"] = (token: "made-up-activity", startedAt: 1)
            await push.syncRegistration(runtime: rt)
            let told = file("\(Self.works)/push/devices/\(push.installID).json")
            #expect(told?["live_activities"]?[0]?["token"]?.stringValue == "made-up-activity",
                    "with \(bot) in use the registration is in \(paths("/push/devices/"))")
            let page = PushSetupModel()
            await page.checkCompanion(runtime: rt)
            #expect(page.heartbeat?.connected == true, "with \(bot) in use the page says \(page.installedVersion ?? "Not installed")")
        }
    }

    /// A bot with a gateway of its own can have a Companion of its own. That one reads nothing of this gateway's, and says so by
    /// the address it names. One that couldn't be set up names none.
    @Test(arguments: ["https://127.0.0.1:2", ""]) func anotherGatewaysCompanionIsntTaken(itsGateway: String) async throws {
        try await connected(.refusesWork, .init(files: companion(in: Self.works, for: itsGateway))) { rt, _ in
            for bot in ["work", "default"] {
                try await use(bot, rt)
                let page = PushSetupModel()
                await page.checkCompanion(runtime: rt)
                try #require(page.companionRead, "NOT TESTED: the check failed: \(page.companionCheckError ?? "no reason")")
                #expect(page.installedVersion == nil, "with \(bot) in use the page names \(page.installedVersion ?? "none")")
            }
            #expect(rt.profileHome == Self.own, "it takes \(rt.profileHome ?? "no folder")")
            #expect(paths(Self.works + "/push/devices/").isEmpty, "with the other gateway's lie \(paths(Self.works + "/push/devices/"))")
        }
    }

    /// The bots' list can come after the gateway's folder. A Companion in another bot's folder is found then.
    @Test func aListThatComesLaterIsLookedThrough() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.works), bots: [])) { rt, _ in
            Gateway.with { $0.bots = ["default", "work"] }
            await rt.loadProfiles()
            for bot in ["work", "default"] { try await use(bot, rt) }
            #expect(rt.profileHome == Self.works, "it takes \(rt.profileHome ?? "no folder")")
        }
    }

    /// The gateway was started as "work" and loads that bot's plugins. A first install has to go there, or it's never loaded.
    @Test(arguments: ["default", "work"]) func aFirstInstallGoesWhereTheGatewayLoadsPlugins(inUse bot: String) async throws {
        try await connected(.eachItsOwn, .init(runsAs: "work")) { rt, _ in
            try await use(bot, rt)
            #expect(rt.profileHome == Self.works, "with \(bot) in use it goes to \(rt.profileHome ?? "no folder")")
        }
    }

    /// The gateway can't name the bot it runs as: its folder is what it answers without a bot's name, here one outside its bots' folders.
    @Test func aGatewayThatCantNameItsBotStillSaysItsFolder() async throws {
        let its = Self.folder(of: "custom")
        try await connected(.eachItsOwn, .init(files: companion(in: its), runsAs: "custom")) { rt, _ in
            try await use("work", rt)
            #expect(rt.profileHome == its, "it takes \(rt.profileHome ?? "none")")
        }
    }

    /// The gateway's own heartbeat can't be read just now, and another bot's folder has one too: that says nothing.
    @Test func whenItCantBeReadItsTheGatewaysOwn() async throws {
        let files = companion(in: Self.own).merging(companion(in: Self.works)) { $1 }
        try await connected(.eachItsOwn, .init(files: files, broken: ["\(Self.own)/push/status.json"])) { rt, _ in
            #expect(rt.profileHome == Self.own, "it takes \(rt.profileHome ?? "none")")
        }
    }

    /// Looked for once for each gateway, and not at all where there's one bot only.
    @Test func itsLookedForOnceAndOnlyAmongSeveral() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own))) { rt, _ in
            for bot in ["work", "default", "work"] { try await use(bot, rt) }
            #expect(looks() == 1, "several bots: looked \(looks()) times")
        }
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own), bots: ["default"])) { rt, _ in
            #expect(rt.profileHome == Self.own, "it takes \(rt.profileHome ?? "none")")
            #expect(looks() == 0, "one bot: looked \(looks()) times")
        }
    }

    // MARK: While it's looked for

    /// The heartbeat in the gateway's own folder, the first one that's read.
    nonisolated static let heartbeat = own + "/push/status.json"

    /// A model with this gateway saved and in use.
    private func app(with rt: GatewayRuntime) throws -> AppModel {
        let store = ConnectionStore(defaults: try #require(UserDefaults(suiteName: domain)), connections: [rt.connection], keepsNothing: true)
        store.remembered = RememberedSignInVault(backend: MemoryRememberedSignInBackend())
        let model = AppModel(store: store)
        model.useForTests(rt)
        return model
    }

    @MainActor private final class Flag { var isOn = false }

    /// An approval is answered on the Lock Screen with the app closed: the gateway is opened, then the answer goes out. With several
    /// bots the look for the Companion can be a read for each. Here the first one doesn't answer, and later it does, or runs out of time.
    @Test(arguments: [true, false]) func anAnswerDoesntWaitForTheLook(comesBack: Bool) async throws {
        let settings = UserDefaults.standard, confirmWas = settings.object(forKey: ApprovalConfirm.modeKey)
        settings.set("off", forKey: ApprovalConfirm.modeKey)
        defer { settings.set(confirmWas, forKey: ApprovalConfirm.modeKey) }
        let state = Gateway.State(files: companion(in: Self.own), silent: [Self.heartbeat], timesOut: !comesBack)
        try await connected(.eachItsOwn, opens: false, state) { rt, _ in
            let model = try app(with: rt)
            let open = Flag()
            // As the app does it: the answer waits for the start.
            let opening = Task {
                await rt.start()
                open.isOn = true
                let about = ["session_id": "chat-asks", "connection_id": rt.connection.id.uuidString, "profile": "default", "request_id": "ap-1"]
                model.route(from: ["hermes": about], action: LocalNotifier.approveOnceAction)
                await model.routing?.value
            }
            _ = await soon { !Gateway.with { $0.answered }.isEmpty }
            let answered = Gateway.with { $0.answered }
            #expect(open.isOn, "the opening waits for a read that doesn't answer")
            #expect(answered == ["once"], "the gateway was answered \(answered)")
            // The start asks for everything, and so does the bot that's put in use on the way. One look is enough for both.
            _ = await soon { rounds().asked > 1 }
            try await Task.sleep(for: .milliseconds(300))
            let looked = looks()
            #expect(looked == 1, "looked \(looked) times")
            Gateway.with { $0.silent = [] }
            await opening.value
            _ = await soon { !paths("/push/devices/").isEmpty }
            let there = paths("/push/devices/")
            #expect(there.count == 1 && there.allSatisfy { $0.hasPrefix(Self.own + "/push/") }, "registered in \(there)")
        }
    }

    /// The look begins ahead of the opening's other questions, so it's mostly over when an answer or a message goes out. Each leaves its
    /// mark in the Companion's folder: without it this device hears that its own answer was given on another one.
    @Test func theLookDoesntWaitForTheBoards() async throws {
        let boards = "/api/plugins/kanban/boards"
        try await connected(.eachItsOwn, opens: false, .init(files: companion(in: Self.own), silent: [boards])) { rt, _ in
            let opening = Task { await rt.start() }
            let there = await soon { !paths("/push/devices/").isEmpty }
            let asked = await soon { Gateway.with { $0.routes }.contains("GET " + boards) }
            Gateway.with { $0.silent = [] }
            await opening.value
            try #require(asked, "NOT TESTED: nobody asked for the boards")
            #expect(there, "not registered while the boards don't answer")
        }
    }

    enum Way: Sendable, CaseIterable { case anotherIsPicked, removed }

    /// Another gateway is picked during the look, or this one is removed. What the look finds is of no use then: this device isn't
    /// registered here any more, and the next gateway has its own folder.
    @Test(arguments: Way.allCases) func aGatewayLeftDuringTheLookIsntRegisteredWith(way: Way) async throws {
        try await connected(.eachItsOwn, opens: false, .init(files: companion(in: Self.own), silent: [Self.heartbeat])) { rt, push in
            Gateway.with(5) { $0 = .init(runsAs: "work") }
            let opening = Task { await rt.start() }
            guard await soon({ looks() > 0 }) else {
                Issue.record("nobody looked for the Companion's heartbeat")
                await opening.value
                return
            }
            var next: GatewayRuntime?
            switch way {
            case .anotherIsPicked:
                await rt.stop()
                next = try runtime(.eachItsOwn, at: Self.other, push)
                await next?.start()
                let met = await soon { !Gateway.with(5) { $0.files }.isEmpty }
                #expect(met, "the next one waits for the last one's look")
            case .removed:
                AppModel.activateStandInForTests = { _ in }
                let model = try app(with: rt)
                await model.deleteConnection(rt.connection.id)
                AppModel.activateStandInForTests = nil
            }
            Gateway.with { $0.silent = [] }
            await opening.value
            // Time for a registration behind it.
            try await Task.sleep(for: .milliseconds(500))
            #expect(paths("/push/devices/").isEmpty, "\(way): registered in \(paths("/push/devices/"))")
            if let next {
                let there = Gateway.with(5) { $0.files.keys.filter { $0.contains("/push/devices/") } }
                #expect(next.profileHome == Self.works, "the next one takes \(next.profileHome ?? "no folder")")
                #expect(there.count == 1 && there.allSatisfy { $0.hasPrefix(Self.works + "/push/") }, "at the next one: \(there)")
                await next.stop()
                forget(next)
            }
        }
    }

    // MARK: Who tells

    /// A chat, and who tells of its news while this app isn't in front.
    struct Told: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var bot = "default", chat = "chat-1", asked = "Clean the old logs"
        /// The bot that's in use in the app by then.
        var inUse = "default"
        /// Hermes's session authority, where the Companion hears of the gateway's own bot only.
        var newer = true
        /// What the Companion wrote last.
        var connected = true
        /// Whether the app's own notification comes for a reply, for a reply that failed, and for an approval. Where it doesn't,
        /// the Companion's does.
        var own: [Bool]
    }
    nonisolated static let told = [
        Told(testDescription: "the gateway's own bot", own: [false, false, false]),
        // With that one picked, the Companion and this device's file are still the gateway's.
        Told(testDescription: "the gateway's own bot, with another one in use", inUse: "work", own: [false, false, false]),
        Told(testDescription: "another bot", bot: "work", own: [true, true, true]),
        Told(testDescription: "another bot, older protocol", bot: "work", newer: false, own: [false, false, false]),
        // It finds a scheduled run's reply in any bot's Bot Chat by itself, but nothing else there.
        Told(testDescription: "another bot's scheduled run", bot: "work", chat: "bot-chat-work", asked: "[Cronjob \"Morning\" output]", own: [false, true, true]),
        Told(testDescription: "a message in another bot's Bot Chat", bot: "work", chat: "bot-chat-work", own: [true, true, true]),
        Told(testDescription: "a scheduled run outside a Bot Chat", bot: "work", asked: "[Cronjob \"Morning\" output]", own: [true, true, true]),
        Told(testDescription: "a Companion that was turned away", connected: false, own: [true, true, true]),
    ]

    /// Runs `body` with this gateway in use in the app, this device registered there, its Companion known, and the app not in front.
    private func away(_ rt: GatewayRuntime, _ body: () async throws -> Void) async throws {
        let model = AppModel.shared
        let gatewayWas = model.runtime, registeredWas = model.push.registeredAt, inFrontWas = LocalNotifier.isForeground
        let knownWas = (model.companionInstalledVersion, model.companionUpdateAvailable, model.companionConnected), relayWas = PushRelay.testURL
        defer {
            model.useForTests(gatewayWas)
            model.push.registeredAt = registeredWas
            (model.companionInstalledVersion, model.companionUpdateAvailable, model.companionConnected) = knownWas
            LocalNotifier.isForeground = inFrontWas
            PushRelay.testURL = relayWas
        }
        PushRelay.testURL = URL(string: "https://relay.test.invalid")
        model.useForTests(rt)
        model.push.registeredAt = Date()
        await model.refreshCompanionUpdateFlag()
        try #require(LocalNotifier.companionDelivers, "NOT TESTED: the app doesn't know of a Companion")
        LocalNotifier.isForeground = false
        try await body()
    }
    /// A chat of `bot`'s with one finished reply.
    private func conversation(_ id: String, of bot: String, asked: String = "Clean the old logs", _ rt: GatewayRuntime) -> ChatSession {
        let chat = ChatSession(runtime: rt, storedID: id, title: "Logs", profile: bot)
        chat.items = [TranscriptItem(id: "asked", kind: .user(text: asked, attachments: [])),
                      TranscriptItem(id: "said", kind: .assistant(text: "Done.", reasoning: nil, streaming: false))]
        return chat
    }
    /// Whether the app's own notification comes for a reply, for one that failed, or for an approval.
    private func tells(_ news: String, of chat: ChatSession) -> Bool {
        var posted: [String] = []
        LocalNotifier.postForTests = { posted.append($0.identifier) }
        defer { LocalNotifier.postForTests = nil }
        switch news {
        case "reply": LocalNotifier.turnFinished(chat: chat, error: nil)
        case "failed": LocalNotifier.turnFinished(chat: chat, error: "No quota left")
        default:
            let params: JSONValue = ["request_id": "a1", "session_id": .string(chat.storedID), "command": "ls"]
            LocalNotifier.cardArrived(PendingCard(id: "a1", method: "approval", params: params, viaApprovalRPC: true), chat: chat)
        }
        return !posted.isEmpty
    }

    /// Each piece of news is told once: by the Companion where it hears of the chat, else by this app.
    @Test(arguments: told) func eachPieceOfNewsIsToldOnce(_ row: Told) async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own, connected: row.connected))) { rt, _ in
            try await away(rt) {
                // Another bot is picked, and the app comes to the front once more: it looks for the Companion each time.
                if row.inUse != rt.selectedProfile {
                    try await use(row.inUse, rt)
                    await AppModel.shared.refreshCompanionUpdateFlag()
                }
                rt.botChats.refresh()
                try await until("the Bot Chats are known") { rt.botChats.bot(of: "bot-chat-work") == "work" }
                rt.sessionAuthority = row.newer
                let chat = conversation(row.chat, of: row.bot, asked: row.asked, rt)
                let came = [tells("reply", of: chat), tells("failed", of: chat), tells("approval", of: chat)]
                #expect(came == row.own, "\(row.testDescription): of a reply, a failed one and an approval the app told \(came)")
            }
        }
    }

    /// The Companion is found by the gateway it names, but the gateway doesn't say which bot it runs as. Whose chats the Companion hears of
    /// isn't known then, so this app tells: some news twice, but none by nobody. A card that's up is filed all the same, or the
    /// Companion would put up a second one for a chat it does hear of.
    @Test func withoutTheGatewaysWordThisAppTells() async throws {
        let state = Gateway.State(files: companion(in: Self.works), runsAs: "work", saysItsBot: false)
        try await connected(.eachItsOwn, first: "work", state) { rt, push in
            try await away(rt) {
                rt.sessionAuthority = true
                let chat = conversation("chat-1", of: "default", rt)
                let came = ["reply", "failed", "approval"].map { tells($0, of: chat) }
                #expect(came == [true, true, true], "of a reply, a failed one and an approval the app told \(came)")
                rt.registry.add(chat)
                push.liveActivities["chat-1"] = (token: "made-up-card", startedAt: 1)
                await push.syncRegistration(runtime: rt)
                let filed = activities(in: "\(Self.works)/push/devices/\(push.installID).json")
                #expect(filed == ["made-up-card"], "filed are \(filed)")
            }
        }
    }

    /// The Companion takes a chat it doesn't hear of for over, and ends its card on the Lock Screen in the middle of a turn. So another bot's
    /// card isn't filed for it. One whose chat isn't open here was put up by the Companion.
    @Test func onlyTheCardsItHearsOfAreFiled() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own))) { rt, push in
            let read = "\(Self.own)/push/devices/\(push.installID).json"
            for (id, bot) in [("own", "default"), ("another", "work")] { rt.registry.add(conversation(id, of: bot, rt)) }
            for id in ["own", "another", "closed"] { push.liveActivities[id] = (token: "made-up-" + id, startedAt: 1) }
            rt.sessionAuthority = true
            await push.syncRegistration(runtime: rt)
            let newer = activities(in: read).sorted()
            #expect(newer == ["made-up-closed", "made-up-own"], "filed are \(newer)")
            // On the older protocol it hears of every bot's.
            rt.sessionAuthority = false
            await push.syncRegistration(runtime: rt)
            let older = activities(in: read).sorted()
            #expect(older == ["made-up-another", "made-up-closed", "made-up-own"], "on the older protocol filed are \(older)")
        }
    }

    /// The app's last look fell into the Companion's start, and it has connected since. The first piece of news comes from both, and
    /// the app looks again beside it: a look that gets no answer doesn't hold the notification back. The next piece is the
    /// Companion's alone.
    @Test func aCompanionThatWasStartingIsLookedAtAgain() async throws {
        try await connected(.eachItsOwn, .init(files: companion(in: Self.own, connected: false))) { rt, _ in
            try await away(rt) {
                rt.sessionAuthority = true
                // A registration starts a look of its own the first time. By now that one is over, too.
                try await Task.sleep(for: .milliseconds(300))
                let running = companion(in: Self.own), before = looks()
                Gateway.with { s in
                    s.files.merge(running) { _, new in new }
                    s.silent = [Self.heartbeat]
                }
                let chat = conversation("chat-1", of: "default", rt)
                let first = tells("reply", of: chat)
                let asked = await soon { looks() > before }
                #expect(first, "the first piece of news isn't told while the look hangs")
                #expect(asked, "nobody looks again")
                Gateway.with { $0.silent = [] }
                // The heartbeat is the last thing a look reads. It's through a moment later.
                try await Task.sleep(for: .milliseconds(300))
                let next = tells("approval", of: chat)
                #expect([first, next] == [true, false], "of the first piece of news and the next one the app told \([first, next])")
                #expect(looks() == before + 1, "looked \(looks() - before) times")
            }
        }
    }
}
#endif
