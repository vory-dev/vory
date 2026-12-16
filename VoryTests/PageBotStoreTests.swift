import Foundation
import Testing
@testable import Vory
@testable import VoryCore

/// The bot chosen on a group of pages: where it starts, what it keeps apart, and what happens to it when the gateway's
/// bots are renamed or deleted.
@MainActor
@Suite struct PageBotStoreTests {
    private let center = NotificationCenter()
    private let home = UUID()
    private let work = UUID()
    private let bots = [ProfileInfo(name: "default", isDefault: true), ProfileInfo(name: "coder"), ProfileInfo(name: "writer")]

    private func rename(_ old: String, to new: String, on connectionID: UUID?) {
        var info: [String: Any] = ["old": old, "new": new]
        info["connectionID"] = connectionID
        center.post(name: .hermesBotRenamed, object: nil, userInfo: info)
    }

    @Test func aPageStartsAtTheCurrentBot() {
        let store = PageBotStore(scope: .more, center: center)
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "writer")
        // Nothing chosen yet, so it follows the current bot.
        #expect(store.bot(connectionID: home, selectedProfile: "coder", profiles: bots) == "coder")
        // No current bot, or one the gateway hasn't got: the default, then the first.
        #expect(store.bot(connectionID: home, selectedProfile: nil, profiles: bots) == "default")
        #expect(store.bot(connectionID: home, selectedProfile: "gone", profiles: [ProfileInfo(name: "coder")]) == "coder")
        // Before the gateway has listed its bots, the current one as it is.
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: []) == "writer")
        #expect(store.bot(connectionID: home, selectedProfile: nil, profiles: []) == nil)
    }

    @Test func aChoiceStaysWithItsPagesAndItsGateway() {
        let more = PageBotStore(scope: .more, center: center)
        let setup = PageBotStore(scope: .hermesSetup, center: center)
        more.select("coder", connectionID: home)
        #expect(more.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "coder")
        #expect(setup.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "writer")
        #expect(more.bot(connectionID: work, selectedProfile: "writer", profiles: bots) == "writer")
        // An empty pick is no pick.
        more.select("", connectionID: home)
        #expect(more.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "coder")
    }

    /// In the order the app does it (`BotRename.rename`): the new list first, read by the page, then the rename.
    @Test func aChoiceFollowsARenameThatComesAfterTheNewList() {
        let store = PageBotStore(scope: .more, center: center)
        store.select("coder", connectionID: home)
        let renamed = [ProfileInfo(name: "default", isDefault: true), ProfileInfo(name: "architect"), ProfileInfo(name: "writer")]
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: renamed) == "writer")
        rename("coder", to: "architect", on: home)
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: renamed) == "architect")
    }

    @Test func aRenameLeavesAnotherGatewaysBotOfThatNameAlone() {
        let store = PageBotStore(scope: .more, center: center)
        store.select("coder", connectionID: home)
        store.select("coder", connectionID: work)
        rename("coder", to: "architect", on: home)
        #expect(store.bot(connectionID: home, selectedProfile: nil, profiles: []) == "architect")
        #expect(store.bot(connectionID: work, selectedProfile: nil, profiles: []) == "coder")
        // One that doesn't say which gateway changes nothing.
        rename("coder", to: "planner", on: nil)
        #expect(store.bot(connectionID: work, selectedProfile: nil, profiles: []) == "coder")
    }

    @Test func aDeletedBotIsNotShown() {
        let store = PageBotStore(scope: .hermesSetup, center: center)
        store.select("coder", connectionID: home)
        let left = bots.filter { $0.name != "coder" }
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: left) == "writer")
    }

    /// A bot made later under the name isn't the one that was chosen, and another gateway's of that name is still there.
    @Test func aDeletedBotsPickIsForgottenOnItsGateway() {
        let store = PageBotStore(scope: .more, center: center)
        store.select("coder", connectionID: home)
        store.select("coder", connectionID: work)
        center.post(name: .hermesBotDeleted, object: nil, userInfo: ["name": "writer", "connectionID": home])
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "coder")
        center.post(name: .hermesBotDeleted, object: nil, userInfo: ["name": "coder", "connectionID": home])
        #expect(store.bot(connectionID: home, selectedProfile: "writer", profiles: bots) == "writer")
        #expect(store.bot(connectionID: work, selectedProfile: "writer", profiles: bots) == "coder")
    }

    @Test func theLabelIsTheBotsOwnNameWhenItHasOne() {
        let named = [ProfileInfo(name: "page-bot-store-test", displayName: "Code Helper")]
        #expect(PageBotStore.resolvedLabel(for: "page-bot-store-test", profiles: named) == "Code Helper")
        #expect(PageBotStore.resolvedLabel(for: "page-bot-store-test", profiles: []) == "page-bot-store-test")
        #expect(PageBotStore.resolvedLabel(for: nil, profiles: named) == "default")
    }
}
