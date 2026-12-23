import Foundation
import LocalAuthentication
import Security
import Testing
@testable import Vory
@testable import VoryCore

/// The guards' own answers while the Keychain can't be read, and how each settles once it can. In the same suite as
/// `FirstUnlockSecretsTests` (one serialized suite: every test there and here shares the in-memory Keychain).
extension FirstUnlockSecretsTests {
    @Test func theInstallIDWaitsForTheKeychainAndSettlesOnce() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            let suiteA = "first-unlock-installid-a-\(UUID().uuidString)", suiteB = "first-unlock-installid-b-\(UUID().uuidString)"
            let defaultsA = try #require(UserDefaults(suiteName: suiteA)), defaultsB = try #require(UserDefaults(suiteName: suiteB))
            defer { defaultsA.removePersistentDomain(forName: suiteA); defaultsB.removePersistentDomain(forName: suiteB) }
            let original = "preserved-install-id-\(UUID().uuidString.lowercased())"
            try Keychain.set(Data(original.utf8), account: PushRegistrar.installIDKey)

            // A reinstall, then a locked restart: the defaults are empty while the Keychain holds the id.
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            let registrar = PushRegistrar(defaults: defaultsA)
            #expect(registrar.isInstallIDUnreadable)
            #expect(defaultsA.string(forKey: PushRegistrar.installIDKey) == nil)
            #expect(!registrar.reloadInstallIDIfUnreadable())
            Keychain.forcedReadStatus = nil
            #expect(registrar.reloadInstallIDIfUnreadable())
            #expect(!registrar.isInstallIDUnreadable)
            #expect(registrar.installID == original)
            #expect(defaultsA.string(forKey: PushRegistrar.installIDKey) == original)

            // The first launch ever, locked: nothing saved yet, and the id is saved once the Keychain can be read.
            Keychain.delete(account: PushRegistrar.installIDKey)
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            let firstLaunch = PushRegistrar(defaults: defaultsB)
            #expect(firstLaunch.isInstallIDUnreadable)
            #expect(defaultsB.string(forKey: PushRegistrar.installIDKey) == nil)
            Keychain.forcedReadStatus = nil
            #expect(firstLaunch.reloadInstallIDIfUnreadable())
            let settled = firstLaunch.installID
            #expect(!settled.isEmpty)
            #expect(defaultsB.string(forKey: PushRegistrar.installIDKey) == settled)
            #expect(Keychain.get(account: PushRegistrar.installIDKey) == Data(settled.utf8))
        }
        }
    }

    @Test func theRelaysCredentialsThrowWhileLockedAndComeBackTheSame() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            PushRelay.testURL = URL(string: "https://relay.example.invalid")
            RelayWatch.reset()
            URLProtocol.registerClass(RelayWatch.self)
            defer { URLProtocol.unregisterClass(RelayWatch.self); PushRelay.testURL = nil }
            Keychain.delete(account: PushRelay.credentialsAccount)

            let seeded = try PushRelay.loadOrMintCredentials()
            #expect(PushRelay.credentials() == seeded)
            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            #expect(throws: KeychainError.self) { _ = try PushRelay.loadOrMintCredentials() }
            #expect(throws: KeychainError.self) { _ = try PushRelay.deviceFileFields() }
            #expect(PushRelay.credentials() == nil)
            await #expect(throws: KeychainError.self) {
                try await PushRelay.register(deviceToken: "00", platform: "ios", bundleID: "dev.vory.test", environment: "development")
            }
            #expect(RelayWatch.seen.isEmpty)
            Keychain.forcedReadStatus = nil
            #expect(try PushRelay.loadOrMintCredentials() == seeded)
            #expect(try PushRelay.deviceFileFields()["payload_key"] == .string(seeded.payloadKey))
        }
        }
    }

    @Test func theCompanionsBlockerNamesALockedSignInAndClearsOnceRead() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            PushRelay.testURL = URL(string: "https://relay.example.invalid")
            let suite = "first-unlock-companion-api-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let store = ConnectionStore(defaults: defaults, connections: [])
            let conn = GatewayConnection(name: "Primary", gateway: try GatewayURL.normalize("http://\(DemoGateway.host)"), authMode: .password, authProvider: "basic")
            let account = "companion-secrets." + conn.id.uuidString
            let rt = GatewayRuntime(connection: conn, store: store, transport: .demo(DemoGateway(pace: .quick)))
            rt.socketEnabled = false
            rt.profileHome = "/home/demo"
            defer { PushRelay.testURL = nil; Keychain.delete(account: account); defaults.removePersistentDomain(forName: suite); Task { await rt.stop() } }
            try Keychain.setCodable(GatewaySecrets(accessToken: "saved-bearer", refreshToken: "saved-refresh", provider: "basic"), account: account)
            let setup = PushSetupModel()
            setup.gatewayURL = "http://127.0.0.1:9119"

            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            setup.restore(for: rt)
            #expect(setup.companionSecrets == nil)
            #expect(setup.companionSecretsUnreadable)
            #expect(setup.uploadBlocker(for: rt) != nil)
            setup.signOutCompanion(runtime: rt)
            #expect(setup.error != nil)
            Keychain.forcedReadStatus = nil

            // The blocker reads nothing itself: the next restore (onAppear, the status check, an install) does.
            #expect(setup.companionSecretsUnreadable)
            setup.restore(for: rt)
            #expect(!setup.companionSecretsUnreadable)
            #expect(setup.companionSecrets?.accessToken == "saved-bearer")
            setup.error = nil
            #expect(setup.uploadBlocker(for: rt) == nil)
            let rendered = setup.configText(for: rt)
            #expect(rendered.contains("HERMES_PUSH_GATEWAY_BEARER=saved-bearer"))
            #expect(rendered.contains("HERMES_PUSH_GATEWAY_REFRESH_TOKEN=saved-refresh"))
        }
        }
    }

    @Test func aGatewaysSecretsAnswerNilWhileLockedAndTheWatchGetsNone() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            let suite = "first-unlock-secrets-api-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let store = ConnectionStore(defaults: defaults, connections: [])
            let conn = GatewayConnection(name: "Primary", gateway: try GatewayURL.normalize("https://primary.example.com"), authMode: .sessionToken)
            let account = "secrets." + conn.id.uuidString
            let saved = GatewaySecrets(sessionToken: "tok-secret", access: CloudflareAccess(clientId: "cf-id", clientSecret: "cf-secret"))
            try store.upsert(conn, secrets: saved)
            defer { Keychain.delete(account: account); defaults.removePersistentDomain(forName: suite) }

            Keychain.forcedReadStatus = errSecInteractionNotAllowed
            #expect(store.secretsIfReadable(for: conn.id) == nil)
            #expect(store.secrets(for: conn.id) == GatewaySecrets())
            #if os(iOS)
            #expect(WatchSync.contextSecretsIfReadable(store) == nil)
            #endif
            Keychain.forcedReadStatus = nil
            #expect(store.secretsIfReadable(for: conn.id) == saved)
            #if os(iOS)
            #expect(WatchSync.contextSecretsIfReadable(store)?[conn.id.uuidString]?.sessionToken == "tok-secret")
            #endif
        }
        }
    }

    @Test func aMemoryBackendThatCantBeReadThrowsAndTheSignInComesBackOnReturn() async throws {
        try await SharedSessionGate.run {
        try await Self.preserved {
            let backend = MemoryRememberedSignInBackend()
            let vault = RememberedSignInVault(backend: backend)
            let url = try GatewayURL.normalize("https://primary.example.com")
            let conn = GatewayConnection(name: "Primary", gateway: url, authMode: .password, authProvider: "basic")
            try vault.remember(RememberedSignIn(provider: "basic", username: "account-user", password: "account-password", gateway: url), for: conn.id)
            let coordinator = RememberedSignInCoordinator(vault: vault, authenticator: TestAuthenticator())
            coordinator.signIn = { _, _, _ in GatewaySecrets(accessToken: "renewed-token", refreshToken: "renewed-refresh", provider: "basic") }

            backend.unreadable = true
            #expect(throws: KeychainError.self) { _ = try backend.read(account: RememberedSignInVault.account(conn.id), context: LAContext()) }
            #expect(await coordinator.signInAgain(conn, access: CloudflareAccess()) == nil)
            #expect(!coordinator.declined.contains(conn.id))

            // Unlocked, a refused session signs in again by itself.
            backend.unreadable = false
            let suite = "first-unlock-remembered-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = ConnectionStore(defaults: defaults, connections: [])
            store.remembered = vault
            let rt = GatewayRuntime(connection: conn, store: store, transport: .demo(DemoGateway(pace: .quick)))
            rt.socketEnabled = false
            defer { Task { await rt.stop() } }
            _ = try? await rt.refreshSession()
            rt.socketState = .authRejected("4401")
            #expect(rt.refreshRefused)
            let renewed = await coordinator.signInAgainOnReturn(rt)
            #expect(renewed?.accessToken == "renewed-token")
        }
        }
    }
}
