import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// What's kept of a bot's unsaved words, and what's said about them (#725). The pages themselves are DuoUnsavedWordsUITests'.
@MainActor struct UnsavedWordsTests {
    /// Said only where words were brought back, and by the gateway's text as the typing began.
    @Test func theLineSaysWhatIsSo() {
        let key = Unsaved.key("instructions", of: "words-\(UUID().uuidString)", on: nil)
        defer { Unsaved.words[key] = nil }
        #expect(Unsaved.note(key, now: "Short.", changed: "changed") == nil)
        Unsaved.words[key] = (typed: "Short and kind.", over: "Short.")
        #expect(Unsaved.note(key, now: "Short.", changed: "changed") == "You have unsaved changes.")
        #expect(Unsaved.note(key, now: "Long.", changed: "changed") == "changed")
    }

    /// Each bot has its own, on each gateway, and its description isn't its instructions.
    @Test func eachBotAndFieldHasItsOwn() throws {
        let keys = [Unsaved.key("instructions", of: "quill", on: nil), Unsaved.key("instructions", of: "gizmo", on: nil), Unsaved.key("description", of: "quill", on: nil)]
        #expect(Set(keys).count == 3)
        let there = try ["Home", "Work"].map { name in
            let conn = GatewayConnection(name: name, gateway: try GatewayURL.normalize("https://127.0.0.1:1"), authMode: .sessionToken)
            return Unsaved.key("instructions", of: "default", on: GatewayRuntime(connection: conn, store: ConnectionStore()))
        }
        #expect(there[0] != there[1])
    }
}
