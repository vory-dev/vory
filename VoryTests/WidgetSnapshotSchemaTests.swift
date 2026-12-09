import Foundation
import Testing
@testable import VoryCore

/// The snapshot's schema mark: a snapshot written before the mark drops its context figure, which may have been an
/// estimate, and keeps the rest. Encodes and decodes only; never touches the Keychain.
@Suite struct WidgetSnapshotSchemaTests {
    private static func snapshot(contextPercent: Int?) -> WidgetSnapshot {
        let chat = WidgetSnapshot.Chat(id: "s1", title: "Chat", profile: "default", lastActive: 1_000, running: false, needsYou: false)
        let usage = WidgetSnapshot.Usage(days: [], sessions7: 1, sessions30: 2, tokens7: 3, tokens30: 4, messages30: 5,
                                         activeDays30: 6, peakHour: nil, topModel: "model", cost30: nil,
                                         updatedAt: Date(timeIntervalSince1970: 1_000))
        return WidgetSnapshot(gatewayName: "Workshop", connectionID: "c1", profile: "default", needsAttention: 0, chats: [chat],
                              contextPercent: contextPercent, updatedAt: Date(timeIntervalSince1970: 2_000), usage: usage)
    }

    @Test func anUnmarkedSnapshotDropsItsContextFigure() throws {
        // As an earlier build wrote it: the same fields, with no schema.
        let marked = try JSONEncoder().encode(Self.snapshot(contextPercent: 40))
        var object = try #require(try JSONSerialization.jsonObject(with: marked) as? [String: Any])
        object.removeValue(forKey: "schema")
        let unmarkedData = try JSONSerialization.data(withJSONObject: object)
        let unmarked = try JSONDecoder().decode(WidgetSnapshot.self, from: unmarkedData)
        #expect(unmarked.schema == nil)
        #expect(unmarked.contextPercent == 40)

        let dropped = unmarked.droppingUnmarkedContext()
        #expect(dropped.contextPercent == nil)
        #expect(dropped.chats == unmarked.chats)
        #expect(dropped.usage == unmarked.usage)
        #expect(dropped.gatewayName == unmarked.gatewayName)
    }

    @Test func aMarkedSnapshotKeepsItsFigure() throws {
        let data = try JSONEncoder().encode(Self.snapshot(contextPercent: 40))
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        #expect(decoded.schema == 1)
        #expect(decoded.contextPercent == 40)
        let kept = decoded.droppingUnmarkedContext()
        #expect(kept.schema == 1)
        #expect(kept.contextPercent == 40)
    }

    @Test func aFreshSnapshotIsMarked() {
        #expect(Self.snapshot(contextPercent: nil).schema == WidgetSnapshot.currentSchema)
    }
}
