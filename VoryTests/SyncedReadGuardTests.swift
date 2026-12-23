import Foundation
import Security
import Testing
@testable import Vory
@testable import VoryCore

/// The iCloud gateway pass when the synced Keychain can't be read (a phone still locked after a restart answers
/// errSecInteractionNotAllowed), and the removals a device keeps while iCloud sync is off. An unreadable synced item is
/// never an empty one: the pass leaves iCloud, the removals made here and what it remembers pushing as they are. While
/// sync is off no pass runs, so no removal is kept for one. The items live in the Keychain's in-memory store.
@MainActor
@Suite(.serialized) struct SyncedReadGuardTests {
    static let indexAccount = "connections.index"

    static func gateway(_ name: String, _ url: String) throws -> (GatewayConnection, GatewaySecrets) {
        (GatewayConnection(name: name, gateway: try GatewayURL.normalize(url, pathPrefix: nil), authMode: .sessionToken),
         GatewaySecrets(sessionToken: "t-\(name)"))
    }

    static func suite() throws -> (UserDefaults, String) {
        let name = "synced-read-guard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    /// Runs `body` on the in-memory Keychain with no synced gateway items, then puts back the mode, the forced
    /// status and every item it may have written.
    static func withMemoryKeychain(_ body: () throws -> Void) throws {
        let memoryWas = Keychain.memoryOnly
        Keychain.memoryOnly = true
        let indexWas = Keychain.get(account: indexAccount)
        let syncedWas = [CloudGateways.account, CloudAlternates.account].map { ($0, Keychain.getSynced(account: $0)) }
        for (account, _) in syncedWas { Keychain.deleteSynced(account: account) }
        defer {
            Keychain.forcedSyncedReadStatus = nil
            for (account, data) in syncedWas {
                if let data { try? Keychain.setSynced(data, account: account) } else { Keychain.deleteSynced(account: account) }
            }
            if let indexWas { try? Keychain.set(indexWas, account: indexAccount) } else { Keychain.delete(account: indexAccount) }
            Keychain.memoryOnly = memoryWas
        }
        try body()
    }

    /// The backups' item as the Keychain holds it, read past any forced status.
    static func savedBackups() -> [String: CloudAlternates.Entry] {
        Keychain.getSynced(account: CloudAlternates.account).flatMap { try? JSONDecoder().decode([String: CloudAlternates.Entry].self, from: $0) } ?? [:]
    }

    // MARK: Removals while sync is off

    @Test func aGatewayRemovedWhileSyncIsOffIsNotKeptForAPass() async throws {
        try await SharedSessionGate.run {
        try Self.withMemoryKeychain {
            let (defaults, name) = try Self.suite()
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(false, forKey: CloudSync.enabledKey)
            let (one, _) = try Self.gateway("One", "https://one.example.com")
            let (two, _) = try Self.gateway("Two", "https://two.example.com")
            let store = ConnectionStore(defaults: defaults, connections: [one, two])
            store.delete(id: one.id)
            store.delete(id: two.id)
            #expect(store.removedHere.isEmpty, "removals were kept while no pass could take them")
        }
        }
    }

    @Test func aGatewayRemovedWhileSyncIsOnIsKeptOnceForThePass() async throws {
        try await SharedSessionGate.run {
        try Self.withMemoryKeychain {
            let (defaults, name) = try Self.suite()
            defer { defaults.removePersistentDomain(forName: name) }
            let (one, _) = try Self.gateway("One", "https://one.example.com")
            let store = ConnectionStore(defaults: defaults, connections: [one])
            store.delete(id: one.id)
            store.delete(id: one.id)
            #expect(store.removedHere == [one.id])
            #expect(defaults.stringArray(forKey: "connections.removedHere") == [one.id.uuidString])
        }
        }
    }

    @Test func aLaunchWithSyncOffLetsAKeptRemovalGoOnceTheListCanBeRead() async throws {
        try await SharedSessionGate.run {
        let (defaults, name) = try Self.suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let kept = UUID()
        defaults.set(false, forKey: CloudSync.enabledKey)
        defaults.set([kept.uuidString], forKey: "connections.removedHere")
        // A launch that can't read the list writes nothing.
        let locked = ConnectionStore(defaults: defaults, connections: [], unreadable: true)
        #expect(locked.removedHere == [kept])
        let readable = ConnectionStore(defaults: defaults, connections: [])
        #expect(readable.removedHere.isEmpty, "a removal kept from before sync was turned off stayed")
        }
    }

    // MARK: A synced read that fails

    @Test func aFailedSyncedReadOnOneDeviceBringsNoRemovedGatewayBack() async throws {
        try await SharedSessionGate.run {
        try Self.withMemoryKeychain {
            let phone = CloudGatewayTests.FakeStore(), mac = CloudGatewayTests.FakeStore()
            let (phoneDefaults, phoneName) = try Self.suite(), (macDefaults, macName) = try Self.suite()
            defer { phoneDefaults.removePersistentDomain(forName: phoneName); macDefaults.removePersistentDomain(forName: macName) }
            let (keep, keepSecrets) = try Self.gateway("Keep", "https://keep.example.com")
            let (gone, goneSecrets) = try Self.gateway("Gone", "https://gone.example.com")
            try phone.upsert(keep, secrets: keepSecrets)
            try phone.upsert(gone, secrets: goneSecrets)
            CloudGateways.reconcile(store: phone, importNew: true, defaults: phoneDefaults, now: 10)
            CloudGateways.reconcile(store: mac, importNew: true, defaults: macDefaults, now: 11)
            #expect(Set(mac.connections.map(\.id)) == [keep.id, gone.id])

            // Removed on the phone, and the removal reaches iCloud.
            phone.remove(gone.id)
            CloudGateways.reconcile(store: phone, importNew: true, defaults: phoneDefaults, now: 20)
            #expect(CloudGateways.load().deleted[gone.id.uuidString] == 20)

            // The Mac's pass can't read the synced item; the phone's next pass can.
            Keychain.forcedSyncedReadStatus = errSecInteractionNotAllowed
            CloudGateways.reconcile(store: mac, importNew: true, defaults: macDefaults, now: 30)
            Keychain.forcedSyncedReadStatus = nil
            CloudGateways.reconcile(store: phone, importNew: true, defaults: phoneDefaults, now: 40)

            #expect(phone.connections.map(\.id) == [keep.id], "a gateway removed on the phone came back to it")
            #expect(CloudGateways.load().deleted[gone.id.uuidString] == 20, "the removal left iCloud")
            #expect(!CloudGateways.load().gateways.contains { $0.connection.id == gone.id })
        }
        }
    }

    @Test func aFailedSyncedReadKeepsTheRemovalMadeHereForTheNextPass() async throws {
        try await SharedSessionGate.run {
        try Self.withMemoryKeychain {
            let phone = CloudGatewayTests.FakeStore()
            let (defaults, name) = try Self.suite()
            defer { defaults.removePersistentDomain(forName: name) }
            let (only, secrets) = try Self.gateway("Only", "https://only.example.com")
            try phone.upsert(only, secrets: secrets)
            CloudGateways.reconcile(store: phone, importNew: true, defaults: defaults, now: 10)
            #expect(CloudGateways.load().gateways.map(\.connection.id) == [only.id])

            phone.remove(only.id)
            Keychain.forcedSyncedReadStatus = errSecInteractionNotAllowed
            CloudGateways.reconcile(store: phone, importNew: true, defaults: defaults, now: 20)
            Keychain.forcedSyncedReadStatus = nil
            #expect(phone.removedHere == [only.id], "a pass that couldn't read iCloud settled the removal")
            #expect(defaults.stringArray(forKey: CloudGateways.knownKey) == [only.id.uuidString], "a pass that couldn't read iCloud forgot what was pushed")

            CloudGateways.reconcile(store: phone, importNew: true, defaults: defaults, now: 30)
            #expect(CloudGateways.load().gateways.isEmpty)
            #expect(CloudGateways.load().deleted[only.id.uuidString] == 30)
            #expect(phone.removedHere.isEmpty)
        }
        }
    }

    @Test func aFailedSyncedReadLeavesEveryDevicesBackupAddresses() async throws {
        try await SharedSessionGate.run {
        try Self.withMemoryKeychain {
            let (defaults, name) = try Self.suite()
            defer { defaults.removePersistentDomain(forName: name) }
            var (here, _) = try Self.gateway("Here", "https://here.example.com")
            here.alternate = try GatewayURL.normalize("https://here-away.example.com", pathPrefix: nil)
            let (there, thereSecrets) = try Self.gateway("There", "https://there.example.com")
            // iCloud lists both gateways; only one is on this device. Each has its backup in iCloud.
            CloudGateways.Storage.keychain.save(CloudGatewayFile(gateways: [
                CloudGateway(connection: here, sessionToken: nil, access: GatewaySecrets().access, updatedAt: 10),
                CloudGateway(connection: there, sessionToken: thereSecrets.sessionToken, access: thereSecrets.access, updatedAt: 10),
            ]))
            let backups: [String: CloudAlternates.Entry] = [
                here.id.uuidString: .init(alternate: here.alternate?.description, updatedAt: 10),
                there.id.uuidString: .init(alternate: "https://there-away.example.com", updatedAt: 10),
            ]
            CloudAlternates.Storage.keychain.save(backups)
            let store = CloudGatewayTests.FakeStore()
            try store.upsert(here, secrets: GatewaySecrets())

            Keychain.forcedSyncedReadStatus = errSecInteractionNotAllowed
            #expect(CloudAlternates.reconcile(store: store, defaults: defaults, now: 20).isEmpty)
            Keychain.forcedSyncedReadStatus = nil
            #expect(Self.savedBackups() == backups, "a pass that couldn't read iCloud wrote the backups over")
        }
        }
    }
}
