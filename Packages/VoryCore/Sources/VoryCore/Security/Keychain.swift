import Foundation
import Security

/// Thin wrapper over the generic-password keychain. Items live in `accessGroup` when one is set,
/// which is how the app, its widgets and the watch app read the same gateways and the same
/// widget snapshot without an App Group.
public enum Keychain {
    /// Keyed on the app's bundle id even inside an extension (the notification service, widgets,
    /// the watch app), so every process reads the same items.
    public static let service = baseBundleID + ".gateways"

    /// The host app's bundle id, with any extension / companion suffix stripped.
    public static var baseBundleID: String {
        var base = Bundle.main.bundleIdentifier ?? "Vory"
        for marker in [".watchkitapp", ".LiveActivity", ".widgets", ".complications", ".notificationcontent", ".notificationservice", ".notifications"] {
            if let r = base.range(of: marker) { base = String(base[..<r.lowerBound]) }
        }
        return base
    }
    /// `TEAMID.com.vorantx.vory.shared` (from `keychain-access-groups`); nil keeps the default group.
    nonisolated(unsafe) public static var accessGroup: String?

    #if DEBUG
    /// The demo copy of the app (its own bundle id, ad-hoc signed) has no Keychain it may use:
    /// items live in memory for the life of the process instead. Never set in a release build.
    nonisolated(unsafe) public static var memoryOnly = false
    /// Tests only: every device-only read answers as if the Keychain had returned this status, as a phone that is still
    /// locked after a restart does (errSecInteractionNotAllowed). Nil reads normally.
    nonisolated(unsafe) public static var forcedReadStatus: OSStatus?
    /// Tests only: every synced read answers as if the Keychain had returned this status. Nil reads normally.
    nonisolated(unsafe) public static var forcedSyncedReadStatus: OSStatus?
    /// #708, tests only: memoryOnly as the launch's migrate found it; nil until it runs. The Mac unit-test host's guard
    /// sets memoryOnly first, so this reads true there.
    nonisolated(unsafe) public static var memoryOnlyAtMigrate: Bool?
    nonisolated(unsafe) private static var memory: [String: Data] = [:]
    private static let memoryLock = NSLock()
    /// Reads, writes (a value) or removes (nil) an in-memory item; returns what is there after.
    private static func inMemory(_ key: String, write: Data?? = nil) -> Data? {
        memoryLock.lock(); defer { memoryLock.unlock() }
        if let write { memory[key] = write }
        return memory[key]
    }
    #endif

    private static func base(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        return dataProtected(q)
    }

    /// On macOS `SecItem*` defaults to the legacy file keychain, where access groups and the
    /// accessibility class mean nothing; this flag selects the iOS-style keychain instead, so the
    /// Mac app and its extensions share items the same way the iPhone does. A no-op elsewhere.
    private static func dataProtected(_ q: [String: Any]) -> [String: Any] {
        #if os(macOS)
        var q = q
        q[kSecUseDataProtectionKeychain as String] = true
        return q
        #else
        return q
        #endif
    }

    public static func set(_ data: Data, account: String) throws {
        #if DEBUG
        if memoryOnly { _ = inMemory(account, write: .some(data)); return }
        #endif
        let query = base(account)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            let add = query.merging(attrs) { $1 }
            let s2 = SecItemAdd(add as CFDictionary, nil)
            guard s2 == errSecSuccess else { throw KeychainError(status: s2) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    /// What a read found: the item, no item, or a Keychain that couldn't be read.
    public enum Read: Equatable, Sendable {
        case data(Data)
        case absent
        case unreadable(OSStatus)
    }

    /// The item, or why there is none. Absent only when the Keychain says it isn't there (errSecItemNotFound); any other
    /// failure (a phone still locked after a restart answers errSecInteractionNotAllowed) is unreadable, never "none".
    public static func read(account: String) -> Read {
        #if DEBUG
        if let s = forcedReadStatus { return s == errSecItemNotFound ? .absent : .unreadable(s) }
        if memoryOnly { return inMemory(account).map(Read.data) ?? .absent }
        #endif
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess: return (out as? Data).map(Read.data) ?? .unreadable(errSecDecode)
        case errSecItemNotFound: return .absent
        default: return .unreadable(status)
        }
    }

    /// The item's data, for a caller to whom "unreadable" and "absent" are the same.
    public static func get(account: String) -> Data? {
        if case .data(let d) = read(account: account) { return d }
        return nil
    }

    public static func delete(account: String) {
        #if DEBUG
        if memoryOnly { _ = inMemory(account, write: .some(nil)); return }
        #endif
        SecItemDelete(base(account) as CFDictionary)
    }

    public static func setCodable<T: Encodable>(_ value: T, account: String) throws {
        try set(try JSONEncoder().encode(value), account: account)
    }

    public static func getCodable<T: Decodable>(_ type: T.Type, account: String) -> T? {
        get(account: account).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// Moves items written before `accessGroup` existed into the group so widgets can see them.
    /// Runs in a few milliseconds and is a no-op once everything has moved.
    public static func migrateToAccessGroupIfNeeded() {
        #if DEBUG
        memoryOnlyAtMigrate = memoryOnly
        if memoryOnly { return }
        #endif
        guard let group = accessGroup else { return }
        let q: [String: Any] = dataProtected([kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: service,
                                              kSecReturnAttributes as String: true,
                                              kSecReturnData as String: true,
                                              kSecMatchLimit as String: kSecMatchLimitAll])
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data else { continue }
            let oldGroup = item[kSecAttrAccessGroup as String] as? String
            switch migrationStep(oldGroup: oldGroup, group: group, inGroup: read(account: account)) {
            case .leave: continue
            case .deleteOld: break
            case .copyThenDeleteOld: guard (try? set(data, account: account)) != nil else { continue }
            }
            // The step is never a delete without the old item's own group, so this matches the old item alone.
            guard let oldGroup else { continue }
            let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                      kSecAttrAccount as String: account, kSecAttrAccessGroup as String: oldGroup]
            SecItemDelete(dataProtected(old) as CFDictionary)
        }
    }

    /// What the migration does with one item it found.
    public enum MigrationStep: Equatable, Sendable {
        case leave
        case deleteOld
        case copyThenDeleteOld
    }

    /// The migration's choice for one item. Left: an item already in the group; an item whose group the Keychain didn't
    /// return (a delete without its group would match the shared copy too); an item whose shared copy can't be read.
    /// When the shared copy is there, it is the one every read finds, so only the old one goes. When it is absent, the
    /// old one is copied in first, and goes only once the copy is written.
    public static func migrationStep(oldGroup: String?, group: String, inGroup: Read) -> MigrationStep {
        guard let oldGroup, oldGroup != group else { return .leave }
        switch inGroup {
        case .data: return .deleteOld
        case .absent: return .copyThenDeleteOld
        case .unreadable: return .leave
        }
    }

    // MARK: iCloud Keychain

    /// The synced copies live under their own service, apart from the device-only items above:
    /// the running app, its extensions and the watch keep reading the local items, and nothing
    /// that queries `service` (the migration included) ever sees these.
    public static let cloudService = baseBundleID + ".cloud"

    private static func cloudBase(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: cloudService,
                                kSecAttrAccount as String: account,
                                kSecAttrSynchronizable as String: true]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        return dataProtected(q)
    }

    /// Writes an item that iCloud Keychain carries to the person's other devices (end-to-end
    /// encrypted by the system). With iCloud Keychain off it is simply a local item.
    public static func setSynced(_ data: Data, account: String) throws {
        #if DEBUG
        if memoryOnly { _ = inMemory("cloud:" + account, write: .some(data)); return }
        #endif
        let query = cloudBase(account)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            let s2 = SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil)
            guard s2 == errSecSuccess else { throw KeychainError(status: s2) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    /// The synced item, or why there is none: absent only on errSecItemNotFound, unreadable on any other failure.
    public static func readSynced(account: String) -> Read {
        #if DEBUG
        if let s = forcedSyncedReadStatus { return s == errSecItemNotFound ? .absent : .unreadable(s) }
        if memoryOnly { return inMemory("cloud:" + account).map(Read.data) ?? .absent }
        #endif
        var q = cloudBase(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess: return (out as? Data).map(Read.data) ?? .unreadable(errSecDecode)
        case errSecItemNotFound: return .absent
        default: return .unreadable(status)
        }
    }

    /// The synced item's data, for a caller to whom "unreadable" and "absent" are the same.
    public static func getSynced(account: String) -> Data? {
        if case .data(let d) = readSynced(account: account) { return d }
        return nil
    }

    public static func deleteSynced(account: String) {
        #if DEBUG
        if memoryOnly { _ = inMemory("cloud:" + account, write: .some(nil)); return }
        #endif
        SecItemDelete(cloudBase(account) as CFDictionary)
    }

    /// Resolves the shared group from the bundle: `<AppIdentifierPrefix><base bundle id>.shared`,
    /// where the base id strips `.watchkitapp…` / `.LiveActivity` / other extension suffixes.
    public static func sharedGroupFromBundle() -> String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else { return nil }
        return prefix + baseBundleID + ".shared"
    }
}

public struct KeychainError: LocalizedError {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
    public var errorDescription: String? { "Keychain error \(status)" }
}
