import Testing
@testable import Vory

/// A cold launch with All bots on: the list is not asked for before the gateway has answered for
/// its bots, so an answer made of no bots cannot wipe it (feedback on 1.5 (20): no chats until
/// another page was picked).
struct ChatListLoadTests {
    @Test func allBotsWaitsForTheGatewaysAnswerAboutItsBots() {
        #expect(ListedBots(.all, bots: nil) == .waiting, "not answered yet: nothing to ask for, the cached list stays")
        #expect(ListedBots(.all, bots: ["ada", "bob"]) != .waiting, "answered: ask")
        #expect(ListedBots(.all, bots: []) != .waiting, "answered, with none: ask")
        #expect(ListedBots(.one("ada"), bots: nil) != .waiting, "one bot's list does not wait for the others")
        #expect(ListedBots(.one("ada"), bots: ["ada", "bob"]) != .waiting)
    }
}
