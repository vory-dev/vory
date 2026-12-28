#if os(iOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Vory
@testable import VoryCore

/// The bot a new chat starts with while a bot's page is open. A fold makes that page anew: the new one comes before the old one goes, and the old
/// one took the bot with it, so Command-N wrote to the bot last used (#1098).
@MainActor
@Suite(.serialized) struct BotPageInFrontTests {
    /// `tab`: what the page is told. Under Apple's tab bar, so on the Duo too, it's told none.
    struct Page: Identifiable, Equatable { let id: Int, bot: String; var tab: AppModel.AppTab? }

    /// The pages that are up, by number, and what they have reported. Each has its own stack, as on the two sides of a fold.
    @MainActor @Observable final class Pages {
        var up: [Page] = []
        @ObservationIgnored var came: [Int] = []
        @ObservationIgnored var gone: [Int] = []
    }

    private struct Stacks: View {
        let pages: Pages, model: AppModel
        var body: some View {
            VStack(spacing: 0) {
                ForEach(pages.up) { p in
                    NavigationStack { BotDetailView(profile: ProfileInfo(name: p.bot), runtime: model.runtime) }
                        .environment(\.pageTab, p.tab)
                        .onAppear { pages.came.append(p.id) }
                        .onDisappear { pages.gone.append(p.id) }
                }
            }
        }
    }

    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<500 where !holds() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(holds(), "NOT TESTED: \(what) in 10 s")
        // The page's own answer comes in the same pass as the stack's; a moment more, so that the order of the two doesn't matter.
        try await Task.sleep(for: .milliseconds(200))
    }

    private func withPages(_ body: @MainActor (AppModel, Pages) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), m = AppModel(), pages = Pages(), wasDuo = DuoState.shared.isDuo
        DuoState.shared.isDuo = false
        m.selectedTab = .bots
        defer {
            window.rootViewController = nil
            window.isHidden = true
            DuoState.shared.isDuo = wasDuo
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: Stacks(pages: pages, model: m).environment(m))
        window.isHidden = false
        try await body(m, pages)
    }

    /// As a fold does it: the new page comes, then the old one goes.
    @Test func theNewPageComesBeforeTheOldOneGoes() async throws {
        try await withPages { m, pages in
            pages.up = [Page(id: 1, bot: "quilltest")]
            try await until("the first page came") { pages.came == [1] }
            #expect(m.newChatBot == "quilltest")
            pages.up.append(Page(id: 2, bot: "quilltest"))
            try await until("the second page came") { pages.came == [1, 2] }
            #expect(m.newChatBot == "quilltest")
            pages.up.removeAll { $0.id == 1 }
            try await until("the first page went") { pages.gone == [1] }
            #expect(m.newChatBot == "quilltest", "the page that went took the bot of the one that's there with it")
            #expect(m.botInFront == "quilltest")
            // The last one takes its bot along.
            pages.up = []
            try await until("the second page went") { pages.gone == [1, 2] }
            #expect(m.botInFront == nil, "the bot of a closed page is still the one in front")
        }
    }

    /// The other order.
    @Test func theOldPageGoesBeforeTheNewOneComes() async throws {
        try await withPages { m, pages in
            pages.up = [Page(id: 1, bot: "quilltest")]
            try await until("the first page came") { pages.came == [1] }
            pages.up = []
            try await until("the first page went") { pages.gone == [1] }
            #expect(m.botInFront == nil)
            pages.up = [Page(id: 2, bot: "quilltest")]
            try await until("the second page came") { pages.came == [1, 2] }
            #expect(m.newChatBot == "quilltest")
        }
    }

    /// As one column turns to two, a page under the open one can come up after it and go again (#945). The open one's bot stays.
    @Test func aPageThatComesAndGoesLeavesTheOpenOnesBot() async throws {
        try await withPages { m, pages in
            pages.up = [Page(id: 1, bot: "quilltest")]
            try await until("the open page came") { pages.came == [1] }
            pages.up.append(Page(id: 2, bot: "sprouttest"))
            try await until("the other page came") { pages.came == [1, 2] }
            #expect(m.newChatBot == "sprouttest")
            pages.up.removeAll { $0.id == 2 }
            try await until("the other page went") { pages.gone == [2] }
            #expect(m.newChatBot == "quilltest", "the page that came and went took the open page's bot with it")
        }
    }

    /// Where pages stay up behind another tab (the Mac, Vory's own bars): a bot's page left open in Chats, over its Bot Chat, doesn't name the bot
    /// on the Bots tab, neither over a page there nor over its list.
    @Test func aPageOpenInChatsNamesNoBotOnTheBotsTab() async throws {
        try await withPages { m, pages in
            pages.up = [Page(id: 1, bot: "quilltest", tab: .bots)]
            try await until("the page on Bots came") { pages.came == [1] }
            #expect(m.newChatBot == "quilltest")
            pages.up.append(Page(id: 2, bot: "sprouttest", tab: .chats))
            try await until("the page in Chats came") { pages.came == [1, 2] }
            #expect(m.newChatBot == "quilltest", "the page open in Chats names the bot on the Bots tab")
            pages.up.removeAll { $0.id == 1 }
            try await until("the page on Bots went") { pages.gone == [1] }
            #expect(m.botInFront == nil, "over the Bots list the page open in Chats is still the one in front")
        }
    }
}
#endif
