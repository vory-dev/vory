import Testing
@testable import Vory
@testable import VoryCore

/// What the list on Settings › Bots offers.
struct YourBotsTests {
    private let home = ProfileInfo(name: "default", isDefault: true), scribe = ProfileInfo(name: "scribe")

    @Test func everyBotOpensAndTheDefaultOneToo() {
        let list = YourBots([home, scribe], isEphemeral: false) { _ in false }
        #expect(list.rows.map(\.id) == ["default", "scribe"])
        #expect(list.rows.map(\.use) == [.opens, .opens])
        #expect(list.makesNew && !list.isEmpty)
    }

    @Test func aBotBeingDeletedDoesNotOpen() {
        let list = YourBots([home, scribe], isEphemeral: false) { $0.name == "scribe" }
        #expect(list.rows.map(\.use) == [.opens, .deleting])
        #expect(list.makesNew)
    }

    @Test func withNoBotsANewOneIsStillOffered() {
        let list = YourBots([], isEphemeral: false) { _ in false }
        #expect(list.rows.isEmpty && list.makesNew && !list.isEmpty)
    }

    /// The sheet's look editor would write the person's own bot's look.
    @Test func theDemoOnlyShowsItsBots() {
        let list = YourBots([home, scribe], isEphemeral: true) { $0.name == "scribe" }
        #expect(list.rows.map(\.use) == [.shown, .shown])
        #expect(!list.makesNew)
        #expect(YourBots([], isEphemeral: true) { _ in false }.isEmpty)
    }
}
