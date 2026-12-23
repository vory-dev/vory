import Foundation
import Testing
@testable import Vory

/// The "Ask in a New Chat" Shortcut while the lock's cover is up: no chat is asked for and no words are handed over until the
/// cover has gone, and then only for a minute after the ask.
@MainActor @Suite(.serialized) struct AskInNewChatCoverTests {
    private func shut(_ lock: AppLock) throws {
        lock.didEnterBackground(at: .now - .seconds(60))
        lock.willEnterForeground()
        try #require(lock.isLocked)
    }

    @Test func wordsAskedForUnderTheCoverWaitForIt() async throws {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        model.selectedTab = .settings
        try shut(model.lock)
        model.requestNewChat(profile: "writer", message: "hello", sendImmediately: true)
        #expect(model.newChatAsk == nil, "a chat is asked for under the cover")
        #expect(model.selectedTab == .settings)
        model.coverGone()
        #expect(model.newChatAsk == nil, "the words come while the cover is still up")
        model.lock.isEnabled = false
        model.coverGone()
        #expect(model.newChatAsk?.profile == "writer", "what was asked for under the cover is gone")
        #expect(model.selectedTab == .chats)
        let handoff = try #require(model.takeNewChatHandoff())
        #expect(handoff.text == "hello" && handoff.sendImmediately)
    }

    @Test func wordsAskedForLongAgoOpenNoChat() async throws {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        try shut(model.lock)
        model.requestNewChat(profile: nil, message: "hello", sendImmediately: false)
        model.lock.isEnabled = false
        model.coverGone(at: .now + .seconds(61))
        #expect(model.newChatAsk == nil && model.takeNewChatHandoff() == nil, "a chat opens by itself long after it was asked for")
        model.coverGone()
        #expect(model.newChatAsk == nil)
    }

    /// Back within the lock's few seconds the cover goes by itself, and the words come then.
    @Test func wordsAskedForWhileAwayComeOnTheReturn() async throws {
        let model = AppModel(lock: try await LocksPerson.openLock().lock)
        let left = ContinuousClock.now
        model.lock.didEnterBackground(at: left)
        try #require(model.lock.isCovered && !model.lock.isLocked)
        model.requestNewChat(profile: "writer", message: "hello", sendImmediately: false)
        #expect(model.newChatAsk == nil, "a chat is asked for while the app is out of sight")
        model.lock.willEnterForeground(at: left + .seconds(1))
        try #require(!model.lock.isCovered)
        model.coverGone()
        #expect(model.newChatAsk?.profile == "writer")
        let handoff = try #require(model.takeNewChatHandoff())
        #expect(handoff.text == "hello" && !handoff.sendImmediately)
    }

    @Test func withNoCoverTheChatIsAskedForAtOnce() throws {
        let model = AppModel(lock: try LocksPerson.lock(on: false).lock)
        model.requestNewChat(profile: "writer", message: "hello", sendImmediately: true)
        #expect(model.newChatAsk?.profile == "writer")
        let handoff = try #require(model.takeNewChatHandoff())
        #expect(handoff.text == "hello" && handoff.sendImmediately)
    }
}
