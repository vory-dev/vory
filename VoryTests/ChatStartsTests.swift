#if os(iOS)
import Foundation
import SwiftUI
import Testing
@testable import Vory
@testable import VoryCore

/// #936: what is kept for a route while it stands on a path (`ChatStarts`), and when it goes. What the Chats page makes of it
/// is in `NewChatOnceTests`.
@MainActor @Suite(.serialized) struct ChatStartsTests {
    private final class Holder {}

    private let room = RoomRoute(room: Room(roomId: "ops", name: "Ops", members: [], updatedAt: 0), initialText: "go")

    /// `body` with a gateway inside the test and a path of its own, both gone after it.
    private func onAPath(_ body: (ChatStarts, Holder, GatewayRuntime, CountingGateway) async throws -> Void) async throws {
        let (runtime, gateway) = try await ChatsPage.gateway("first")
        let starts = ChatStarts(), holder = Holder()
        do { try await body(starts, holder, runtime, gateway) } catch { await runtime.stop(); throw error }
        await runtime.stop()
    }

    // MARK: On a path

    /// A row's link, the list's own push and a Duo tab's stack each put a route there in their own way.
    @Test func aRouteIsFoundHoweverItGotThere() {
        let route = ChatNavigation.tokened(ChatRoute(storedID: nil, profile: "work")), other = ChatNavigation.tokened(route.blank)
        var linked = NavigationPath(), pushed = NavigationPath(), selected = NavigationPath(), composed = NavigationPath()
        linked.append(route)
        ChatNavigation.push(route, onto: &pushed)
        ChatNavigation.select(route, in: &selected)
        composed.append(DuoState.ComposedChatRoute(route: route))
        for var path in [linked, pushed, selected, composed] {
            #expect(ChatNavigation.count(of: route, on: path) == 1)
            #expect(ChatNavigation.count(of: other, on: path) == 0)
            // Under what was opened over it too.
            path.append("something else")
            #expect(ChatNavigation.count(of: route, on: path) == 1)
        }
        #expect(ChatNavigation.count(of: route, on: NavigationPath()) == 0)

        var rooms = NavigationPath(), composedRoom = NavigationPath()
        ChatNavigation.push(room, onto: &rooms)
        composedRoom.append(DuoState.ComposedRoomRoute(route: room))
        #expect(ChatNavigation.count(of: room, on: rooms) == 1 && ChatNavigation.count(of: room, on: composedRoom) == 1)
        #expect(ChatNavigation.count(of: RoomRoute(room: room.room, initialText: nil), on: rooms) == 0)
    }

    @Test func aNewChatHasOneTokenHoweverItsOpened() {
        let fresh = ChatRoute(storedID: nil, profile: "work"), named = ChatNavigation.tokened(fresh)
        #expect(named.token != nil && ChatNavigation.tokened(named) == named, "a token that's there is kept")
        var path = NavigationPath()
        ChatNavigation.push(fresh, onto: &path)
        #expect(ChatNavigation.count(of: fresh, on: path) == 0, "pushed without a token")
        ChatNavigation.push(fresh, onto: &path)
        #expect(path.count == 2)
    }

    // MARK: What is kept

    @Test func whatIsKeptGoesWithItsRoute() async throws {
        try await onAPath { starts, holder, runtime, _ in
            let a = ChatNavigation.tokened(ChatRoute(storedID: nil)), b = ChatNavigation.tokened(ChatRoute(storedID: nil))
            #expect(starts.start(for: a, on: runtime) !== starts.start(for: a, on: runtime), "kept without a path")
            starts.path(of: holder, is: NavigationPath([a, b]))
            let one = starts.start(for: a, on: runtime), two = starts.start(for: b, on: runtime)
            #expect(one !== two && starts.kept(for: a) === one && starts.kept(for: b) === two)
            starts.path(of: holder, is: NavigationPath([a]))
            #expect(starts.kept(for: a) === one && starts.kept(for: b) == nil)
            // Another path going empty leaves this one's alone.
            starts.path(of: Holder(), is: NavigationPath())
            #expect(starts.kept(for: a) === one)
            starts.path(of: holder, is: NavigationPath())
            #expect(starts.kept(for: a) == nil)
        }
    }

    /// Two pages of one stored chat can't be told from each other, so New Chat in one leaves the other as it is.
    @Test func nothingIsKeptForAChatThatsThereTwice() async throws {
        try await onAPath { starts, holder, runtime, _ in
            let stored = ChatRoute(storedID: "s1")
            starts.path(of: holder, is: NavigationPath([stored]))
            _ = starts.start(for: stored, on: runtime)
            #expect(starts.kept(for: stored) != nil)
            starts.path(of: holder, is: NavigationPath([stored, stored]))
            #expect(starts.kept(for: stored) == nil)
            _ = starts.start(for: stored, on: runtime)
            #expect(starts.kept(for: stored) == nil)
        }
    }

    @Test func aGroupsFirstMessageIsOneTaskPerRoute() async throws {
        let starts = ChatStarts(), holder = Holder(), sent = Sent(), again = RoomRoute(room: room.room, initialText: "more")
        starts.path(of: holder, is: NavigationPath([room, again]))
        for _ in 0..<2 { await starts.first(of: room) { sent.count += 1 }.value }
        #expect(sent.count == 1)
        await starts.first(of: again) { sent.count += 1 }.value
        #expect(sent.count == 2)
    }
    @MainActor private final class Sent { var count = 0 }

    // MARK: One route's chat

    @Test func aChatThatCouldntBeMadeIsAskedForAgain() async throws {
        try await onAPath { starts, _, runtime, gateway in
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil)), start = starts.start(for: route, on: runtime)
            gateway.refuseOnce("session.create")
            await #expect(throws: (any Error).self) { try await start.chat(for: route, on: runtime) }
            let chat = try await start.chat(for: route, on: runtime)
            #expect(try await start.chat(for: route, on: runtime) === chat)
            #expect(gateway.made == 2)
        }
    }

    /// Closed meanwhile, it's opened again by its id, not made again with its message in it.
    @Test func aChatClosedMeanwhileIsOpenedAgain() async throws {
        try await onAPath { starts, _, runtime, gateway in
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil, initialText: "go")), start = starts.start(for: route, on: runtime)
            let chat = try await start.chat(for: route, on: runtime)
            await start.begin(route, in: chat)
            runtime.closeChat(chat)
            #expect(start.chat(on: runtime) == nil)
            let back = try await start.chat(for: route, on: runtime)
            await start.begin(route, in: back)
            #expect(back.storedID == chat.storedID && gateway.made == 1 && gateway.sends == ["go"])
        }
    }

    /// Signed in again while the chat is being made: there's one chat, and the new connection opens it by its id.
    @Test func aChatStillBeingMadeIsOpenedOnTheNextConnection() async throws {
        try await onAPath { starts, _, runtime, gateway in
            let (again, its) = try await ChatsPage.gateway("first", as: runtime.connection)
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil)), start = starts.start(for: route, on: runtime)
            gateway.hold("session.create")
            let old = Task { try await start.chat(for: route, on: runtime) }
            for _ in 0..<100 where gateway.made == 0 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(gateway.made == 1)
            let new = Task { try await start.chat(for: route, on: again) }
            try await Task.sleep(for: .milliseconds(200))
            #expect(its.made == 0, "another chat was made")
            gateway.release()
            let first = try await old.value, second = try await new.value
            #expect(second !== first && second.runtime === again && second.storedID == first.storedID)
            #expect(start.chat(on: again) === second)
            #expect(gateway.made == 1 && its.made == 0)
            await again.stop()
        }
    }

    /// Signed in again while the chat is being made, and the default bot is in front on the new connection: the chat is opened
    /// with the bot it was made with. The gateway can't say whose it is, since nothing was said in it yet. It's asked only once
    /// it has no bot of that name any more. Then nobody has the chat, and it isn't opened with the one that's only in front (#991).
    @Test(arguments: [true, false]) func aChatIsOpenedAgainWithItsOwnBot(stillThere: Bool) async throws {
        try await onAPath { starts, _, runtime, gateway in
            let (again, its) = try await ChatsPage.gateway("first", as: runtime.connection)
            runtime.selectedProfile = "work"
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil)), start = starts.start(for: route, on: runtime)
            gateway.hold("session.create")
            let old = Task { try await start.chat(for: route, on: runtime) }
            for _ in 0..<100 where gateway.made == 0 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(gateway.bots(of: "session.create") == ["work"])
            again.profiles = [ProfileInfo(name: "home"), ProfileInfo(name: stillThere ? "work" : "jobs")]
            again.defaultProfileChoice = "home"
            again.returnToDefaultProfile()
            try #require(again.selectedProfile == "home")
            let new = Task { try await start.chat(for: route, on: again) }
            gateway.release()
            let first = try await old.value
            guard stillThere else {
                await #expect(throws: GatewayRuntime.NoOwner.self) { try await new.value }
                #expect(its.count("session.resume") == 0 && its.made == 0, "opened with another bot")
                await again.stop()
                return
            }
            let second = try await new.value
            #expect(second.runtime === again && second.storedID == first.storedID)
            for _ in 0..<100 where its.count("session.resume") == 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(Set(its.bots(of: "session.resume")) == ["work"], "opened with another bot")
            #expect(its.made == 0)
            await again.stop()
        }
    }

    /// New Chat put another chat into the page while this one was being made: whoever waited gets that one, the page that asked
    /// and the one that joined it, also when nothing came of this one.
    @Test(arguments: [true, false]) func aChatPutInDuringTheWaitIsTheRoutes(refused: Bool) async throws {
        try await onAPath { starts, _, runtime, gateway in
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil)), start = starts.start(for: route, on: runtime)
            let fresh = try await runtime.newChat()
            gateway.hold("session.create")
            if refused { gateway.refuseOnce("session.create") }
            let one = Task { try await start.chat(for: route, on: runtime) }, two = Task { try await start.chat(for: route, on: runtime) }
            for _ in 0..<100 where gateway.made == 1 { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(200))
            try #require(gateway.made == 2)
            start.put(fresh)
            gateway.release()
            #expect(try await one.value === fresh, "the page that asked got the first chat")
            #expect(try await two.value === fresh, "the page that joined it got the first chat")
            #expect(start.chat(on: runtime) === fresh && gateway.made == 2)
        }
    }

    /// The same, signed in again meanwhile: the new connection opens the one put in. The page of the connection before is gone
    /// by then and opens nothing there.
    @Test func aChatPutInDuringTheWaitIsTheOneOpenedNext() async throws {
        try await onAPath { starts, _, runtime, gateway in
            let (again, its) = try await ChatsPage.gateway("first", as: runtime.connection)
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil)), start = starts.start(for: route, on: runtime)
            gateway.hold("session.create")
            let old = Task { try await start.chat(for: route, on: runtime) }
            for _ in 0..<100 where gateway.made == 0 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(gateway.made == 1)
            let new = Task { try await start.chat(for: route, on: again) }
            try await Task.sleep(for: .milliseconds(200))
            let fresh = ChatSession(runtime: runtime, storedID: "put in", title: nil)
            start.put(fresh)
            old.cancel()
            gateway.release()
            await #expect(throws: CancellationError.self) { try await old.value }
            let second = try await new.value
            #expect(second.runtime === again && second.storedID == "put in", "the first chat was opened, not the one put in")
            #expect(start.chat(on: again) === second)
            #expect(gateway.made == 1 && its.made == 0 && gateway.count("session.resume") == 0)
            await again.stop()
        }
    }

    /// A blank one is simply a new chat on the gateway in use, as it was. Back on its own, each route has its own again.
    @Test func onlyAChatWithAFirstMessageStaysOnItsGateway() async throws {
        try await onAPath { starts, _, runtime, gateway in
            let (other, theirs) = try await ChatsPage.gateway("second")
            let blank = ChatNavigation.tokened(ChatRoute(storedID: nil)), written = ChatNavigation.tokened(ChatRoute(storedID: nil, initialText: "go"))
            let start = starts.start(for: written, on: runtime)
            _ = try await start.chat(for: written, on: runtime)
            await #expect(throws: ChatStart.OnAnotherGateway.self) { try await start.chat(for: written, on: other) }
            #expect(theirs.made == 0)
            let plain = starts.start(for: blank, on: runtime)
            let mine = try await plain.chat(for: blank, on: runtime)
            #expect(try await plain.chat(for: blank, on: other).runtime === other)
            #expect(theirs.made == 1)
            #expect(try await plain.chat(for: blank, on: runtime) === mine)
            #expect(gateway.made == 2 && theirs.made == 1)
            await other.stop()
        }
    }

    /// New Chat in the page: the chat it put there is the route's, and nothing of the sheet goes into it.
    @Test(arguments: [true, false]) func newChatInThePageStaysAfterATurn(wide: Bool) async throws {
        try await SharedSessionGate.run {
            let page = try await ChatsPage(wide: wide)
            do {
                let route = ChatNavigation.tokened(ChatRoute(storedID: nil, initialText: "go"))
                page.open(route)
                try await page.until("the first message") { page.gateway.sends == ["go"] }
                let fresh = try await page.runtime.newChat()
                try #require(ChatStarts.shared.kept(for: route), "nothing is kept for the route").put(fresh)
                try await page.turnToAPageMadeAnew()
                #expect(page.model.visibleChat === fresh, "the turn brought the one before back")
                #expect(page.gateway.made == 2 && page.gateway.sends == ["go"])
            } catch { await page.close(); throw error }
            await page.close()
        }
    }

    @Test func voiceModeIsTakenOnceAndNotAfterNewChat() async throws {
        try await onAPath { starts, _, runtime, _ in
            let route = ChatNavigation.tokened(ChatRoute(storedID: nil, startVoice: true))
            let start = starts.start(for: route, on: runtime)
            #expect(start.takeVoice())
            #expect(!start.takeVoice())
            let swapped = starts.start(for: ChatNavigation.tokened(ChatRoute(storedID: nil, startVoice: true)), on: runtime)
            swapped.put(try await runtime.newChat())
            #expect(!swapped.takeVoice() && swapped.hasBegun)
        }
    }

    /// "Start voice mode": one chat takes it, once, and only while it counts. One that couldn't be made in time doesn't start it.
    @Test func voiceModeAskedForCountsOnceAndForAMoment() async throws {
        try await onAPath { starts, _, runtime, _ in
            let model = AppModel()
            #expect(model.takeVoiceMode() == nil)
            model.requestVoiceMode()
            let until = try #require(model.takeVoiceMode())
            #expect(model.takeVoiceMode() == nil, "another chat got it too")
            let start = starts.start(for: ChatNavigation.tokened(ChatRoute(storedID: nil)), on: runtime)
            #expect(!start.takeVoiceAsked())
            start.voiceAskedUntil = until
            #expect(start.takeVoiceAsked(now: until.addingTimeInterval(-1)))
            #expect(!start.takeVoiceAsked(now: until.addingTimeInterval(-1)))
            start.voiceAskedUntil = until
            #expect(!start.takeVoiceAsked(now: until))
            start.voiceAskedUntil = until
            start.put(try await runtime.newChat())
            #expect(!start.takeVoiceAsked(now: until.addingTimeInterval(-1)))
        }
    }

    // MARK: What was written

    /// No page was left when it failed: the next one takes it, once, with what another one left there before and in front of
    /// what's typed. It's in the group's words at once, for a page that goes right after it.
    @Test func aGroupsFirstMessageThatDidntGoIsTakenOnce() async throws {
        try await onAPath { _, _, runtime, _ in
            ChatViewMemory.forgetWords()
            let (other, _) = try await ChatsPage.gateway("second")
            ChatViewMemory.setCameBack(.init(words: "one", why: "not now"), for: room.room, on: runtime)
            ChatViewMemory.setCameBack(.init(words: "two", why: "still not"), for: room.room, on: runtime)
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: other, typed: "half") == nil)
            let back = try #require(ChatViewMemory.takeCameBack(for: room.room, on: runtime, typed: "half"))
            #expect(back.words == "one\ntwo\nhalf" && back.why == "still not")
            #expect(ChatViewMemory.words(for: room.room, on: runtime) == back.words, "a page that goes now loses them")
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: runtime, typed: "half") == nil)
            ChatViewMemory.setCameBack(back, for: room.room, on: runtime)
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: runtime, typed: "")?.words == back.words)
            ChatViewMemory.setCameBack(back, for: room.room, on: runtime)
            ChatViewMemory.forgetWords()
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: runtime, typed: "") == nil)
            await other.stop()
        }
    }

    @Test func aQuoteAndAGroupsWordsAreKeptApartAndForgotten() async throws {
        try await onAPath { _, _, runtime, _ in
            let (other, _) = try await ChatsPage.gateway("second")
            let one = try await runtime.newChat(), two = try await runtime.newChat()
            ChatViewMemory.setQuote("as you said", for: one)
            #expect(ChatViewMemory.quote(for: one) == "as you said" && ChatViewMemory.quote(for: two).isEmpty)
            ChatViewMemory.setWords("half", for: room.room, on: runtime)
            #expect(ChatViewMemory.words(for: room.room, on: runtime) == "half" && ChatViewMemory.words(for: room.room, on: other).isEmpty)
            ChatViewMemory.setQuote("", for: one)
            #expect(ChatViewMemory.quote(for: one).isEmpty)
            ChatViewMemory.setQuote("again", for: two)
            ChatViewMemory.forgetWords()
            #expect(ChatViewMemory.quote(for: two).isEmpty && ChatViewMemory.words(for: room.room, on: runtime).isEmpty)
            await other.stop()
        }
    }

    /// What was typed in a gateway's groups goes with the gateway, and the places in them, and nobody else's do. By the removal itself.
    @Test func aRemovedGatewayTakesItsGroupsWordsAlong() async throws {
        try await onAPath { _, _, runtime, _ in
            ChatViewMemory.forgetWords()
            let (other, _) = try await ChatsPage.gateway("second")
            for gateway in [runtime, other] {
                ChatViewMemory.setCameBack(.init(words: "first", why: "not now"), for: room.room, on: gateway)
                ChatViewMemory.setWords("half", for: room.room, on: gateway)
                ChatViewMemory.setPlace(.init(message: "20", last: "60"), in: room.room, on: gateway)
            }
            let defaults = try #require(UserDefaults(suiteName: "dev.vory.tests.removed." + UUID().uuidString))
            await AppModel(store: ConnectionStore(defaults: defaults, connections: [], keepsNothing: true)).deleteConnection(runtime.connection.id)
            #expect(ChatViewMemory.words(for: room.room, on: runtime) == "", "the removed gateway's words are still there")
            #expect(ChatViewMemory.place(in: room.room, on: runtime) == nil, "the removed gateway's place is still there")
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: runtime, typed: "") == nil, "its message that didn't go is still there")
            #expect(ChatViewMemory.words(for: room.room, on: other) == "half", "the other gateway's words went too")
            #expect(ChatViewMemory.place(in: room.room, on: other) == .init(message: "20", last: "60"), "the other gateway's place went too")
            #expect(ChatViewMemory.takeCameBack(for: room.room, on: other, typed: "")?.words == "first", "its message that didn't go went too")
            ChatViewMemory.forgetWords()
            await other.stop()
        }
    }
}

private extension ChatRoute {
    /// The same without its token.
    var blank: ChatRoute {
        var route = self
        route.token = nil
        return route
    }
}
#endif
