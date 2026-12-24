import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import VoryCore

/// The notification service extensions' push work (#455). `didReceive` hands the shared Keychain read and the decrypt
/// to PushIntake, and `begin` must come back at once while that work runs, so the extension answers the system before
/// a slow Keychain does: the first test. The other four hold what the work finds still while its thread changes.
@Suite struct PushIntakeTests {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: PushIntake.Outcome?
        private var calls = 0
        func set(_ value: PushIntake.Outcome) { lock.lock(); outcome = value; lock.unlock() }
        func get() -> PushIntake.Outcome? { lock.lock(); defer { lock.unlock() }; return outcome }
        func called() { lock.lock(); calls += 1; lock.unlock() }
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
    }

    private func keyBase64(_ key: SymmetricKey) -> String { key.withUnsafeBytes { Data($0) }.base64EncodedString() }
    private func credentials(_ key: SymmetricKey) -> PushRelay.Credentials {
        PushRelay.Credentials(installID: "test-install", secret: "test-secret", payloadKey: keyBase64(key))
    }
    /// A payload sealed as the gateway seals it: base64(nonce ‖ ciphertext ‖ tag) of the fields' JSON.
    private func sealed(_ fields: [String: JSONValue], with key: SymmetricKey) throws -> String {
        let plain = try JSONEncoder().encode(JSONValue.object(fields))
        return try #require(try AES.GCM.seal(plain, using: key).combined).base64EncodedString()
    }
    /// `begin`'s outcome, waited for up to 2 s.
    private func run(_ enc: String?, _ creds: PushRelay.Credentials?, box: Box = Box()) -> PushIntake.Outcome? {
        let finished = DispatchSemaphore(value: 0)
        PushIntake.begin(enc: enc, credentials: { box.called(); return creds }, done: { box.set($0); finished.signal() })
        _ = finished.wait(timeout: .now() + 2)
        return box.get()
    }

    @Test func beginReturnsBeforeTheCredentialsReadEnds() throws {
        let key = SymmetricKey(size: .bits256)
        let enc = try sealed(["title": .string("Build finished")], with: key)
        let creds = credentials(key)
        let gate = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        // The slow Keychain: its read waits for the gate, which another queue opens after 0.5 s either way.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { gate.signal() }
        let start = DispatchTime.now().uptimeNanoseconds
        PushIntake.begin(enc: enc, credentials: { gate.wait(); return creds }, done: { _ in finished.signal() })
        let returned = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
        #expect(returned < 0.1, "begin came back after \(returned) s: it waited for the credentials read")
        #expect(finished.wait(timeout: .now() + 2) == .success, "done never came")
    }

    @Test func aPlainPushIsPlain() {
        let box = Box()
        #expect(run(nil, nil, box: box) == .plain)
        #expect(box.callCount == 0, "a plain push read the credentials")
    }

    @Test func noCredentialsSaysSo() throws {
        let enc = try sealed(["title": .string("Build finished")], with: SymmetricKey(size: .bits256))
        #expect(run(enc, nil) == .noCredentials)
    }

    @Test func aSealedPayloadOpensWithItsKey() throws {
        let key = SymmetricKey(size: .bits256)
        let fields: [String: JSONValue] = ["title": .string("Build finished"), "body": .string("All green"),
                                           "category": .string("HERMES_TURN"), "thread_id": .string("t1")]
        #expect(run(try sealed(fields, with: key), credentials(key)) == .decrypted(fields))
    }

    @Test func aWrongKeyFails() throws {
        let enc = try sealed(["title": .string("Build finished")], with: SymmetricKey(size: .bits256))
        let outcome = run(enc, credentials(SymmetricKey(size: .bits256)))
        var failed = false
        if case .failed = outcome { failed = true }
        #expect(failed, "a payload sealed with another key gave \(String(describing: outcome))")
    }
}

/// The sealed part of a notification, put on the one the relay brought. The relay can't read that part, so each one comes with a
/// sound and as an ordinary one.
@Suite struct PushFillTests {
    private func filled(_ payload: [String: JSONValue]) -> (content: UNMutableNotificationContent, profile: String) {
        let content = UNMutableNotificationContent()
        content.title = "Vory"
        content.body = "New activity"
        content.categoryIdentifier = "HERMES_ENC"
        content.threadIdentifier = "thread"
        content.sound = .default
        content.interruptionLevel = .active
        return (content, PushIntake.fill(content, from: payload))
    }

    /// An approval answered elsewhere: its notification gives way to one that asks for nothing (#1017).
    @Test func aPassiveOneIsQuiet() {
        let quiet = filled(["title": "Sprout", "body": "Answered on another device", "category": "HERMES_INFO", "interruption": "passive",
                            "hermes": ["kind": "settled", "profile": "gizmo"]])
        #expect(quiet.content.body == "Answered on another device" && quiet.profile == "gizmo")
        #expect(quiet.content.interruptionLevel == .passive, "its level is \(quiet.content.interruptionLevel.rawValue)")
        #expect(quiet.content.sound == nil, "it has a sound")
    }

    @Test func oneThatWaitsForAnAnswerIsTimeSensitive() {
        let content = filled(["title": "Sprout · approval needed", "interruption": "time-sensitive"]).content
        #expect(content.interruptionLevel == .timeSensitive && content.sound == .default)
    }

    /// "active", nothing, or a word this version doesn't know.
    @Test(arguments: ["active", nil, "critical"] as [String?]) func anyOtherIsAsItCame(said: String?) {
        var payload: [String: JSONValue] = ["title": "Sprout"]
        if let said { payload["interruption"] = .string(said) }
        let content = filled(payload).content
        #expect(content.interruptionLevel == .active && content.sound == .default)
    }

    @Test func theFieldsAreTheSealedOnes() {
        let full = filled(["title": "Sprout", "subtitle": "Logs", "body": "Done", "category": "HERMES_TURN", "thread_id": "chat",
                           "hermes": ["kind": "turn", "profile": "gizmo"]])
        #expect([full.content.title, full.content.subtitle, full.content.body] == ["Sprout", "Logs", "Done"])
        #expect(full.content.categoryIdentifier == "HERMES_TURN" && full.content.threadIdentifier == "chat" && full.profile == "gizmo")
        #expect((full.content.userInfo["hermes"] as? [String: Any])?["kind"] as? String == "turn")
        // What it doesn't say stays as it came.
        let bare = filled(["title": "Sprout", "thread_id": ""])
        #expect(bare.content.body == "New activity" && bare.content.categoryIdentifier == "HERMES_ENC" && bare.content.threadIdentifier == "thread" && bare.profile == "")
    }
}
