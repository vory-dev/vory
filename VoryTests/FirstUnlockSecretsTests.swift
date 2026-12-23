import Foundation
import LocalAuthentication
import Security
import Testing
@testable import Vory
@testable import VoryCore

/// What a phone still locked after a restart must never do when the Keychain answers errSecInteractionNotAllowed:
/// mint a fresh push id or relay key over the saved one, write a Companion config without its sign-in, take a gateway's
/// saved tokens and Access headers for empty ones, or mark a remembered sign-in declined. The items live in the
/// Keychain's in-memory store, where a forced status answers every device-only read and writes still go through.
@MainActor
@Suite(.serialized) struct FirstUnlockSecretsTests {
    final class RelayWatch: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var requests: [String] = []
        static var seen: [String] { lock.withLock { requests } }
        static func reset() { lock.withLock { requests = [] } }
        override class func canInit(with request: URLRequest) -> Bool {
            guard request.url?.host == "relay.example.invalid" else { return false }
            lock.withLock { requests.append("\(request.httpMethod ?? "GET") \(request.url?.path ?? "")") }
            return true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    final class TestAuthenticator: DeviceOwnerAuthenticating {
        var canAuthenticate = true
        var methodName = "Face ID"
        private(set) var prompts = 0
        func authenticate(reason: String) async -> LAContext? {
            prompts += 1
            return LAContext()
        }
    }

    /// Runs `body` on the in-memory Keychain, then puts back the mode, the forced status, the items these tests write
    /// (the saved list, the push id, the relay's credentials) and the push id's default.
    static func preserved(_ body: () async throws -> Void) async throws {
        let memoryWas = Keychain.memoryOnly
        Keychain.memoryOnly = true
        Keychain.forcedReadStatus = nil
        let items = ["connections.index", PushRegistrar.installIDKey, PushRelay.credentialsAccount].map { ($0, Keychain.get(account: $0)) }
        let idDefault = UserDefaults.standard.object(forKey: PushRegistrar.installIDKey)
        defer {
            Keychain.forcedReadStatus = nil
            for (account, data) in items {
                if let data { try? Keychain.set(data, account: account) } else { Keychain.delete(account: account) }
            }
            UserDefaults.standard.set(idDefault, forKey: PushRegistrar.installIDKey)
            Keychain.memoryOnly = memoryWas
        }
        try await body()
    }

    @Test func aLockedLaunchWritesNoNewPushIDOverTheSavedOne() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            let defaults = UserDefaults.standard
            let original = "kept-install-id-\(UUID().uuidString.lowercased())"
            try Keychain.set(Data(original.utf8), account: PushRegistrar.installIDKey)
            // A reinstall, then a launch before the first unlock: the defaults have no id, the Keychain can't be read.
            defaults.removeObject(forKey: PushRegistrar.installIDKey)
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            let registrar = PushRegistrar()
            #expect(defaults.string(forKey: PushRegistrar.installIDKey) == nil, "a locked launch wrote a fresh push id to the defaults")
            Keychain.forcedReadStatus = nil
            #expect(Keychain.get(account: PushRegistrar.installIDKey) == Data(original.utf8), "a locked launch wrote a fresh push id over the saved one")
            _ = registrar
        }
        }
    }

    @Test func aLockedReadMintsNoRelayKeyAndUnregistersNothing() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            PushRelay.testURL = URL(string: "https://relay.example.invalid")
            RelayWatch.reset()
            URLProtocol.registerClass(RelayWatch.self)
            defer { URLProtocol.unregisterClass(RelayWatch.self); PushRelay.testURL = nil }

            // No credentials saved: forgetting this device at the relay makes none.
            Keychain.delete(account: PushRelay.credentialsAccount)
            await PushRelay.unregister()
            #expect(Keychain.read(account: PushRelay.credentialsAccount) == .absent, "unregistering minted relay credentials")

            // Saved while unlocked, then read while locked.
            _ = PushRelay.credentials()
            let kept = try #require(Keychain.get(account: PushRelay.credentialsAccount))
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            _ = PushRelay.credentials()
            await PushRelay.unregister()
            Keychain.forcedReadStatus = nil
            #expect(Keychain.get(account: PushRelay.credentialsAccount) == kept, "a locked read minted a relay key over the saved one")
            #expect(RelayWatch.seen.isEmpty, "the relay was called without credentials that could be read: \(RelayWatch.seen)")
        }
        }
    }

    @Test func aLockedCompanionSignInLeavesTheGatewaysConfigAndTheSavedSignIn() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            PushRelay.testURL = URL(string: "https://relay.example.invalid")
            let suite = "first-unlock-companion-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let store = ConnectionStore(defaults: defaults, connections: [])
            let conn = GatewayConnection(name: "Primary", gateway: try GatewayURL.normalize("http://\(DemoGateway.host)"), authMode: .password, authProvider: "basic")
            let account = "companion-secrets." + conn.id.uuidString
            let rt = GatewayRuntime(connection: conn, store: store, transport: .demo(DemoGateway(pace: .quick)))
            rt.socketEnabled = false
            rt.profileHome = "/home/demo"
            defer {
                PushRelay.testURL = nil
                Keychain.delete(account: account)
                defaults.removePersistentDomain(forName: suite)
                Task { await rt.stop() }
            }
            try Keychain.setCodable(GatewaySecrets(accessToken: "saved-bearer", refreshToken: "saved-refresh", provider: "basic"), account: account)

            // The Companion already serving, its config on the gateway holding its sign-in.
            let setup = PushSetupModel()
            setup.gatewayURL = "http://127.0.0.1:9119"
            setup.installedVersion = PushSetupModel.bundledPluginVersion
            setup.installedScriptMatches = true
            let heartbeat: [String: Any] = ["version": PushSetupModel.bundledPluginVersion, "script_sha256": PushSetupModel.bundledScriptSHA256,
                                            "updated_at": Date().timeIntervalSince1970, "connected": true]
            setup.heartbeat = try JSONDecoder().decode(PushSetupModel.CompanionHeartbeat.self, from: JSONSerialization.data(withJSONObject: heartbeat))
            #expect(setup.alreadyServing)
            let confPath = "\(setup.pushDir(for: rt))/hermes-push.conf"
            let conf = Data("HERMES_PUSH_GATEWAY_BEARER=existing-bearer\n".utf8)
            let seed: JSONValue = ["path": .string(confPath), "data_url": .string("data:text/plain;base64," + conf.base64EncodedString()), "overwrite": true]
            let _: ManagedUploadResult = try await rt.api.send("POST", "/api/files/upload", json: seed)

            // Locked: the saved sign-in can't be read. Install again, then sign out.
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            setup.restore(for: rt)
            await setup.upload(runtime: rt)
            setup.signOutCompanion(runtime: rt)
            Keychain.forcedReadStatus = nil

            let reply: GatewayMediaAPI.DataURLReply = try await rt.api.get("/api/files/read", query: [URLQueryItem(name: "path", value: confPath)])
            let dataURL = try #require(reply.data_url ?? reply.dataUrl)
            let comma = try #require(dataURL.firstIndex(of: ","))
            let onGateway = try #require(Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])))
            #expect(String(decoding: onGateway, as: UTF8.self).contains("HERMES_PUSH_GATEWAY_BEARER=existing-bearer"), "a locked install wrote the config without its sign-in")
            #expect(Keychain.getCodable(GatewaySecrets.self, account: account)?.accessToken == "saved-bearer", "a locked sign-out deleted the saved sign-in")
        }
        }
    }

    @Test func aGatewaysSecretsThatCantBeReadAreNeverTakenForEmptyOnes() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            let suite = "first-unlock-secrets-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let store = ConnectionStore(defaults: defaults, connections: [])
            let conn = GatewayConnection(name: "Primary", gateway: try GatewayURL.normalize("https://primary.example.com"), authMode: .sessionToken)
            let account = "secrets." + conn.id.uuidString
            let saved = GatewaySecrets(sessionToken: "tok-secret", access: CloudflareAccess(clientId: "cf-id", clientSecret: "cf-secret"))
            try store.upsert(conn, secrets: saved)
            defer { Keychain.delete(account: account); defaults.removePersistentDomain(forName: suite) }

            var cloud = CloudGatewayFile()
            let cloudStorage = CloudGateways.Storage(load: { cloud }, save: { cloud = $0 })
            CloudGateways.reconcile(store: store, importNew: false, storage: cloudStorage, defaults: defaults, now: 10)
            #expect(cloud.gateways.first?.sessionToken == "tok-secret")
            // A rename waiting in iCloud, and a backup address for the gateway.
            cloud.gateways[0].connection.name = "Renamed"
            cloud.gateways[0].updatedAt = 20
            var backups: [String: CloudAlternates.Entry] = [conn.id.uuidString: .init(alternate: "https://backup.example.com", updatedAt: 20)]
            let backupStorage = CloudAlternates.Storage(load: { backups }, save: { backups = $0 })

            // The list was read; then the gateway's own item can't be.
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            CloudGateways.reconcile(store: store, importNew: false, storage: cloudStorage, defaults: defaults, now: 30)
            CloudAlternates.reconcile(store: store, storage: backupStorage, listedIDs: [conn.id.uuidString], defaults: defaults, now: 30)
            Keychain.forcedReadStatus = nil

            #expect(cloud.gateways.first?.sessionToken == "tok-secret", "a locked pass put empty tokens in iCloud")
            #expect(cloud.gateways.first?.access.isConfigured == true, "a locked pass put empty Access headers in iCloud")
            #expect(Keychain.getCodable(GatewaySecrets.self, account: account) == saved, "a locked pass wrote empty secrets over the saved ones")
            #expect(store.connections.first?.hasAccessHeaders == true)
        }
        }
    }

    @Test func aLockedRememberedSignInIsNotMarkedDeclined() async throws {
        try await SharedSessionGate.run {
        let backend = MemoryRememberedSignInBackend()
        let vault = RememberedSignInVault(backend: backend)
        let url = try GatewayURL.normalize("https://primary.example.com")
        let conn = GatewayConnection(name: "Primary", gateway: url, authMode: .password, authProvider: "basic")
        try vault.remember(RememberedSignIn(provider: "basic", username: "account-user", password: "account-password", gateway: url), for: conn.id)
        let coordinator = RememberedSignInCoordinator(vault: vault, authenticator: TestAuthenticator())
        coordinator.signIn = { _, _, _ in GatewaySecrets(accessToken: "renewed-token", refreshToken: "renewed-refresh", provider: "basic") }

        // Known while unlocked; the device locks before the item is read.
        backend.unreadable = true
        #expect(await coordinator.signInAgain(conn, access: CloudflareAccess()) == nil, "a locked item was read and used")
        #expect(!coordinator.declined.contains(conn.id), "a locked item marked the gateway declined")
        #expect(vault.contains(conn.id))
        }
    }
}
