#if os(iOS)
import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// Which gateways still have this device's file once they're removed here. With it they go on notifying this device. The gateway is
/// made up, on a port of the loopback: its bots, its files and its sign-in.
@MainActor @Suite(.serialized, .timeLimit(.minutes(5))) struct GatewayGoneTests {
    nonisolated static let own = "/home/hermes/.hermes"
    nonisolated static let works = "/home/hermes/.hermes/profiles/work"

    /// What the gateway has, and how it answers.
    final class Gateway: @unchecked Sendable {
        private let lock = NSLock()
        private var files: Set<String>
        private var bots = #"{"name":"default","path":"\#(GatewayGoneTests.own)","is_default":true},{"name":"work","path":"\#(GatewayGoneTests.works)"}"#
        private var token: String
        private var taken = 0, written = 0
        private let wait: TimeInterval
        private let runsAs: String
        /// `token`: the sign-in it takes. `wait`: how long it takes over each answer. `runsAs`: the bot whose folder its Companion reads,
        /// by its own word. Empty, it doesn't say.
        init(files: [String], token: String = "made-up", runsAs: String = "default", wait: TimeInterval = 0) {
            self.files = Set(files)
            self.token = token
            self.runsAs = runsAs
            self.wait = wait
        }
        var left: [String] { lock.withLock { files.sorted() } }
        var changes: (taken: Int, written: Int) { lock.withLock { (taken, written) } }
        /// From now on its list of bots comes back empty.
        func hasNoBots() { lock.withLock { bots = "" } }

        func answer(_ q: RecordedRequest) -> String {
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            return lock.withLock {
                let route = q.method + " " + q.path
                if route == "GET /api/status" {
                    return LoopbackHTTP.json(200, #"{"version":"1.0.8","auth_required":true,"gateway_running":true}"#)
                }
                if route == "POST /auth/native/refresh" {
                    token = "renewed"
                    return LoopbackHTTP.json(200, #"{"access_token":"renewed","refresh_token":"next","provider":"basic"}"#)
                }
                let given = q.headers["x-hermes-session-token"] ?? q.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
                guard given == token else { return LoopbackHTTP.json(401, #"{"detail":"Unauthorized"}"#) }
                switch route {
                case "GET /api/profiles":
                    return LoopbackHTTP.json(200, #"{"profiles":[\#(bots)]}"#)
                case "GET /api/profiles/active" where !runsAs.isEmpty:
                    return LoopbackHTTP.json(200, #"{"active":"default","current":"\#(runsAs)"}"#)
                case "DELETE /api/files":
                    let path = (try? JSONDecoder().decode(JSONValue.self, from: q.body))?["path"]?.stringValue ?? "no path"
                    guard files.remove(path) != nil else { return LoopbackHTTP.json(404, #"{"detail":"Path not found"}"#) }
                    taken += 1
                    return LoopbackHTTP.json(200, #"{"ok":true}"#)
                case "POST /api/files/upload":
                    let path = (try? JSONDecoder().decode(JSONValue.self, from: q.body))?["path"]?.stringValue ?? "no path"
                    files.insert(path)
                    written += 1
                    return LoopbackHTTP.json(200, #"{"ok":true,"path":"\#(path)"}"#)
                default:
                    return LoopbackHTTP.json(404, #"{"detail":"Not Found"}"#)
                }
            }
        }
    }

    /// Keeps an answer back until `end()`.
    final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var isOn = true
        func end() { lock.withLock { isOn = false } }
        func wait() { while lock.withLock({ isOn }) { usleep(20_000) } }
    }

    // MARK: This device

    private let domain = "dev.vory.tests.gatewaygone." + UUID().uuidString

    /// Runs `body` with a model that has nothing saved. Its Keychain is in memory, and no gateway is opened after a removal. The relay
    /// has another gateway of the person's own, so it's left alone.
    func onADevice(_ body: (AppModel) async throws -> Void) async throws {
        try await SharedSessionGate.run {
        try await FirstUnlockSecretsTests.preserved {
            let defaults = try #require(UserDefaults(suiteName: domain))
            AppModel.activateStandInForTests = { _ in }
            PushRegistrar.ownGatewaysForTests = [UUID()]
            defer {
                AppModel.activateStandInForTests = nil
                PushRegistrar.ownGatewaysForTests = nil
                defaults.removePersistentDomain(forName: domain)
            }
            let store = ConnectionStore(defaults: defaults, connections: [])
            store.remembered = RememberedSignInVault(backend: MemoryRememberedSignInBackend())
            try await body(AppModel(store: store))
        }
        }
    }

    func save(_ name: String, at port: UInt16, or other: UInt16? = nil, by mode: AuthMode = .sessionToken,
                      _ secrets: GatewaySecrets = GatewaySecrets(sessionToken: "made-up"), on m: AppModel) throws -> GatewayConnection {
        var saved = GatewayConnection(name: name, gateway: try GatewayURL.normalize("http://127.0.0.1:\(port)"), authMode: mode)
        if let other { saved.alternate = try GatewayURL.normalize("http://127.0.0.1:\(other)") }
        try m.store.upsert(saved, secrets: secrets)
        try #require(m.store.connection(id: saved.id) != nil && m.store.secrets(for: saved.id) == secrets, "NOT TESTED: \(name) isn't saved")
        return saved
    }
    /// In use, and never started: nothing connects by itself.
    func use(_ saved: GatewayConnection, on m: AppModel) -> GatewayRuntime {
        let rt = GatewayRuntime(connection: saved, store: m.store)
        rt.socketEnabled = false
        m.useForTests(rt)
        return rt
    }
    func mine(in folder: String, on m: AppModel) -> String { "\(folder)/push/devices/\(m.push.installID).json" }
    func others(in folder: String) -> String { "\(folder)/push/devices/another-device.json" }

    /// What's left at the gateway, once this device's file is gone or five seconds are over. This device's id reads "mine".
    private func left(at gateway: Gateway, on m: AppModel) async -> String {
        let end = Date().addingTimeInterval(5)
        while gateway.left.contains(where: { $0.contains(m.push.installID) }), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        return gateway.left.map { $0.replacingOccurrences(of: m.push.installID, with: "mine") }.joined(separator: ", ")
    }

    // MARK: The file at the gateway

    /// The control: one that's connected. Red here, and the gateway of these tests is wrong.
    @Test func aConnectedOneForgetsThisDevice() async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [mine(in: Self.own, on: m), others(in: Self.own)])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m), rt = use(saved, on: m)
            rt.profileHome = Self.own
            rt.socketState = .open
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == others(in: Self.own), "left there: \(there)")
            #expect(m.store.connections.isEmpty && m.runtime == nil, "\(m.store.connections.count) on the list, in use: \(m.runtime?.connection.name ?? "none")")
        }
    }

    /// A gateway can run from a folder that none of its bots has. It says so only while it's connected, and its file is there.
    @Test func aConnectedOnesOwnFolderIsRemembered() async throws {
        try await onADevice { m in
            let folder = "/srv/hermes"
            let gateway = Gateway(files: [mine(in: folder, on: m), others(in: folder)], runsAs: "custom")
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m), rt = use(saved, on: m)
            // As the opening does it with what the gateway says over its socket.
            let bots: ProfilesResponse = try await rt.api.get("/api/profiles")
            rt.profiles = bots.profiles
            await rt.findCompanionHome(orElse: folder)
            try #require(rt.profileHome == folder, "NOT TESTED: its folder is \(rt.profileHome ?? "not known")")
            rt.socketState = .open
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == others(in: folder), "left there: \(there)")
        }
    }

    /// Once the one in use is gone, this device counts as registered with none. Else the next one's notifications would be left to a
    /// Companion that doesn't know this device yet.
    @Test func afterThatThisDeviceCountsAsRegisteredWithNone() async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [mine(in: Self.own, on: m)])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m), rt = use(saved, on: m)
            rt.profileHome = Self.own
            rt.socketState = .open
            m.push.lastRegistrationPath = mine(in: Self.own, on: m)
            m.push.registeredAt = Date()
            await m.deleteConnection(saved.id)
            #expect(m.push.registeredAt == nil, "it still counts as registered: \(m.push.registeredAt?.description ?? "no")")
        }
    }

    /// One that isn't in use, whichever bot it runs as.
    @Test(arguments: ["default", "work"]) func oneThatIsntOpenForgetsThisDevice(runsAs bot: String) async throws {
        try await onADevice { m in
            let folder = bot == "work" ? Self.works : Self.own
            let gateway = Gateway(files: [mine(in: folder, on: m), others(in: folder)], runsAs: bot)
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let first = try save("first", at: 1, on: m), second = try save("second", at: server.port, on: m)
            _ = use(first, on: m)
            await m.deleteConnection(second.id)
            let there = await left(at: gateway, on: m)
            #expect(there == others(in: folder), "left there: \(there)")
            #expect(m.store.connections.map(\.name) == ["first"] && m.runtime != nil, "on the list: \(m.store.connections.map(\.name)), in use: \(m.runtime?.connection.name ?? "none")")
        }
    }

    /// "work" has a gateway of its own on that computer, and it's saved here too. Its file for this device lies in that bot's folder,
    /// under the same name. It stays, or that gateway would go quiet.
    @Test func anotherSavedGatewaysFileStays() async throws {
        try await onADevice { m in
            let first = mine(in: Self.own, on: m), works = mine(in: Self.works, on: m)
            let gateway = Gateway(files: [first, works])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m)
            _ = try save("work's own", at: 1, on: m)
            _ = use(try save("another computer's", at: 2, on: m), on: m)
            await m.deleteConnection(saved.id)
            let end = Date().addingTimeInterval(5)
            while gateway.left.contains(first), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            // Time for one more that would be taken after it.
            try? await Task.sleep(for: .milliseconds(300))
            let there = gateway.left.map { $0 == first ? "the removed one's" : "the other one's" }
            #expect(there == ["the other one's"], "left there: \(there)")
        }
    }

    /// The one in use, while this device isn't connected to it.
    @Test func oneInUseThatIsntConnectedForgetsThisDevice() async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [mine(in: Self.own, on: m), others(in: Self.own)])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m)
            _ = use(saved, on: m)
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == others(in: Self.own), "left there: \(there)")
            #expect(m.store.connections.isEmpty && m.runtime == nil, "\(m.store.connections.count) on the list, in use: \(m.runtime?.connection.name ?? "none")")
        }
    }

    /// The one in use is removed while the look for its Companion goes on, so its folder isn't known yet. The first address doesn't
    /// answer that look, the second one answers everything. It forgets this device, and isn't registered with once the look is over.
    @Test func oneRemovedDuringTheLookStaysForgotten() async throws {
        try await onADevice { m in
            let settings = UserDefaults.standard, was = settings.object(forKey: PushRegistrar.enabledKey)
            settings.set(true, forKey: PushRegistrar.enabledKey)
            defer { settings.set(was, forKey: PushRegistrar.enabledKey) }
            m.push.deviceToken = "made-up-device"
            let gateway = Gateway(files: [mine(in: Self.own, on: m), others(in: Self.own)]), hold = Hold()
            let slow = try LoopbackHTTP.redirector { q, _ in
                if q.path == "/api/files/read" { hold.wait() }
                return gateway.answer(q)
            }
            let quick = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { hold.end(); slow.stop(); quick.stop() }
            let saved = try save("first", at: slow.port, or: quick.port, on: m), rt = use(saved, on: m)
            rt.pushRegistrar = m.push
            rt.socketState = .open
            let opening = Task { await rt.refreshCapabilities() }
            func looks() -> Bool { slow.requests.contains { $0.path == "/api/files/read" } }
            let end = Date().addingTimeInterval(5)
            while !looks(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            try #require(looks() && rt.profileHome == nil, "NOT TESTED: no look for the Companion goes on")
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == others(in: Self.own), "left there: \(there)")
            hold.end()
            // The bot that's put in use on the way asks for a registration, too. Both are over behind this.
            await opening.value
            await rt.registering?.value
            let again = gateway.changes.written
            #expect(again == 0, "registered again \(again) times")
        }
    }

    /// Of two addresses the first is someone else's here. That one never sees the sign-in.
    @Test func atItsSecondAddressToo() async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [mine(in: Self.own, on: m)])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            let stranger = try LoopbackHTTP.redirector { _, _ in LoopbackHTTP.json(200, "{}") }
            defer { server.stop(); stranger.stop() }
            let saved = try save("first", at: stranger.port, or: server.port, on: m)
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == "", "left there: \(there)")
            let told = stranger.requests.filter { $0.description.contains("made-up") }
            #expect(told.isEmpty, "the other address was given the sign-in \(told.count) times")
        }
    }

    // MARK: The same gateway twice

    /// One gateway, saved at two addresses. It has one file for this device. The spare goes, and the one in use goes on notifying.
    @Test func theSameOneInUseGoesOnNotifying() async throws {
        try await onADevice { m in
            let settings = UserDefaults.standard, was = settings.object(forKey: PushRegistrar.enabledKey)
            settings.set(true, forKey: PushRegistrar.enabledKey)
            defer { settings.set(was, forKey: PushRegistrar.enabledKey) }
            m.push.deviceToken = "made-up-device"
            let gateway = Gateway(files: [mine(in: Self.own, on: m)])
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            let spare = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop(); spare.stop() }
            let first = try save("first", at: server.port, on: m), second = try save("second", at: spare.port, on: m)
            let rt = use(first, on: m)
            rt.profileHome = Self.own
            rt.socketState = .open
            await m.deleteConnection(second.id)
            // Where nothing takes the file away, nothing has to be written again.
            var end = Date().addingTimeInterval(5)
            while gateway.changes.taken == 0, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            end = Date().addingTimeInterval(5)
            while gateway.left.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            let did = gateway.changes
            #expect(gateway.left == [mine(in: Self.own, on: m)], "\(gateway.left.count) files there: taken away \(did.taken) times, written \(did.written) times")
            #expect(m.store.connections.map(\.name) == ["first"], "on the list: \(m.store.connections.map(\.name))")
        }
    }

    // MARK: The sign-in

    /// The sign-in has run out and is renewed on the way. The renewed one belongs to a removed gateway, so it isn't kept.
    @Test func aSignInRenewedOnTheWayIsntKept() async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [mine(in: Self.own, on: m)], token: "not this one")
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let old = GatewaySecrets(accessToken: "run-out", refreshToken: "once", provider: "basic")
            let saved = try save("first", at: server.port, by: .password, old, on: m)
            await m.deleteConnection(saved.id)
            let there = await left(at: gateway, on: m)
            #expect(there == "", "left there: \(there)")
            #expect(m.store.secrets(for: saved.id) == GatewaySecrets(), "a removed gateway's sign-in is kept")
        }
    }

    // MARK: How long it takes

    /// A gateway that takes four seconds over each answer. The removal is done long before.
    @Test(arguments: ["not open", "in use", "connected"]) func aSlowOneIsRemovedAtOnce(which: String) async throws {
        try await onADevice { m in
            let gateway = Gateway(files: [], wait: 4)
            let server = try LoopbackHTTP.redirector { q, _ in gateway.answer(q) }
            defer { server.stop() }
            let saved = try save("first", at: server.port, on: m)
            // In use, it was connected before, so its folder is known. A connected one still counts as that.
            if which != "not open" {
                let rt = use(saved, on: m)
                rt.profileHome = Self.own
                if which == "connected" { rt.socketState = .open }
            }
            let start = ContinuousClock.now
            await m.deleteConnection(saved.id)
            let took = ContinuousClock.now - start
            #expect(took < .seconds(2), "\(which): the removal took \(took)")
            #expect(m.store.connections.isEmpty, "\(m.store.connections.count) on the list")
        }
    }

    // MARK: The relay

    /// The last one of the person's own, and it isn't open: the relay forgets this device with it.
    @Test func theLastOneTakesTheRelayAlong() async throws {
        try await onADevice { m in
            typealias Watch = DemoNoTraceTests.SharedSessionWatch
            PushRelay.testURL = URL(string: "https://relay.test.invalid")
            URLProtocol.registerClass(Watch.self)
            defer {
                URLProtocol.unregisterClass(Watch.self)
                PushRelay.testURL = nil
            }
            _ = try PushRelay.loadOrMintCredentials()
            let saved = try save("first", at: 1, on: m)
            PushRegistrar.ownGatewaysForTests = [saved.id]
            Watch.reset()
            func told() -> Int { Watch.seen.filter { $0.hasPrefix("DELETE ") && $0.contains("relay.test.invalid") }.count }
            await m.deleteConnection(saved.id)
            let end = Date().addingTimeInterval(5)
            while told() == 0, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            #expect(told() > 0, "the relay wasn't told")
        }
    }
}
#endif
