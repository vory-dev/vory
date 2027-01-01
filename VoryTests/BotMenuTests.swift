import Testing
@testable import Vory
@testable import VoryCore

/// The items of a bot's and a group's menu: which there are, their order and dividers, which are red and which can't be chosen. Rows, faces, cards,
/// VoiceOver's actions and the swipe are all made from them.
@MainActor
@Suite struct BotMenuTests {
    /// "/" stands before an item under a divider.
    private func words(_ lines: [MenuLine]) -> [String] {
        lines.map { ($0.beginsGroup ? "/ " : "") + $0.title + ($0.isDestructive ? ", red" : "") + ($0.isOff ? ", off" : "") }
    }
    private func pins(_ isPinned: Bool) -> [MenuLine] { MenuLine.pins(isPinned: isPinned) { _ in } }

    struct Case: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var name = "coder", isDefault: Bool?, isPinned = false, isInUse = false, isDemo = false, canRename = true, isGoing = false
        var items: [String]
    }
    #if os(macOS)
    nonisolated static let page = "Chats"
    #else
    nonisolated static let page = "Bot page"
    #endif
    nonisolated static let bots = [
        Case(testDescription: "a bot", items: ["New chat", page, "Make active", "Pin", "/ Edit bot…", "Rename bot…", "Bot settings", "/ Delete bot…, red"]),
        Case(testDescription: "a pinned bot", isPinned: true,
             items: ["New chat", page, "Make active", "Unpin", "Edit Pins…", "/ Edit bot…", "Rename bot…", "Bot settings", "/ Delete bot…, red"]),
        Case(testDescription: "the bot in use", isInUse: true, items: ["New chat", page, "Pin", "/ Edit bot…", "Rename bot…", "Bot settings", "/ Delete bot…, red"]),
        Case(testDescription: "the default bot", name: "main", isDefault: true, items: ["New chat", page, "Make active", "Pin", "/ Edit bot…", "Bot settings"]),
        Case(testDescription: "the default bot, in use", name: "default", isDefault: true, isInUse: true, items: ["New chat", page, "Pin", "/ Edit bot…", "Bot settings"]),
        Case(testDescription: "a bot being deleted", isGoing: true,
             items: ["New chat", page, "Make active", "Pin", "/ Edit bot…, off", "Rename bot…, off", "Bot settings", "/ Deleting…, red, off"]),
        Case(testDescription: "a gateway that can't rename", canRename: false,
             items: ["New chat", page, "Make active", "Pin", "/ Edit bot…", "Bot settings", "/ Delete bot…, red"]),
        Case(testDescription: "the demo", isDemo: true, canRename: false, items: ["New chat", page, "Make active", "Pin", "/ Bot settings"]),
    ]
    @Test(arguments: Self.bots) func aBotsMenuHasItsItemsInOrder(its: Case) {
        let bot = ProfileInfo(name: its.name, isDefault: its.isDefault)
        let lines = MenuLine.bot(bot, pins: pins(its.isPinned), isInUse: its.isInUse, isDemo: its.isDemo, canRename: its.canRename, isGoing: its.isGoing) { _ in }
        #expect(words(lines) == its.items)
        #expect(Set(lines.map(\.id)).count == lines.count, "two items are the same one to SwiftUI")
    }

    @Test(arguments: [false, true]) func aGroupsMenuHasItsItemsInOrder(isPinned: Bool) {
        let lines = MenuLine.group(pins: pins(isPinned)) { _ in }
        #expect(words(lines) == ["Open"] + (isPinned ? ["Unpin", "Edit Pins…"] : ["Pin"]) + ["Archive", "/ Delete, red"])
        #expect(Set(lines.map(\.id)).count == lines.count, "two items are the same one to SwiftUI")
    }

    @Test func aSwipeHasPinOrUnpinAlone() {
        #expect(words(MenuLine.pins(isPinned: false, inMenu: false) { _ in }) == ["Pin"])
        #expect(words(MenuLine.pins(isPinned: true, inMenu: false) { _ in }) == ["Unpin"])
    }

    /// Each item does its own thing: the words and what's done can't come apart.
    @Test func eachItemDoesWhatItSays() {
        var done: [MenuLine.What] = []
        let its = MenuLine.pins(isPinned: true) { done.append($0) }
        MenuLine.bot(ProfileInfo(name: "coder"), pins: its, isInUse: false, isDemo: false, canRename: true, isGoing: false) { done.append($0) }.forEach { $0.act() }
        #expect(done == [.chat, .page, .use, .unpin, .editPins, .edit, .rename, .settings, .delete])
        done = []
        MenuLine.group(pins: MenuLine.pins(isPinned: false) { done.append($0) }) { done.append($0) }.forEach { $0.act() }
        #expect(done == [.open, .pin, .archive, .delete])
    }
}
