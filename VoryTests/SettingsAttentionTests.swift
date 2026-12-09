import SwiftUI
import Testing
@testable import Vory

/// #824: the Settings badge's reasons, which the tab's badge counts and the top of Settings lists.
struct SettingsAttentionTests {
    @Test func nothingToDoListsNothing() {
        #expect(SettingsAttention.reasons(restartRequired: false, companionUpdate: false).isEmpty)
    }

    @Test func eachReasonAlone() {
        #expect(SettingsAttention.reasons(restartRequired: true, companionUpdate: false) == [.restartNeeded])
        #expect(SettingsAttention.reasons(restartRequired: false, companionUpdate: true) == [.companionUpdate])
    }

    /// The gateway's first, the Companion after; the badge's count is the number of rows.
    @Test func bothInOrder() {
        #expect(SettingsAttention.reasons(restartRequired: true, companionUpdate: true) == [.restartNeeded, .companionUpdate])
    }

    #if os(iOS)
    // DuoTabView is iOS-only (the iPhone Duo); VoryMacTests builds this file too.
    // The Duo's stock tab badge counts the same reasons. DuoTabView is generic and its static does not use its content:
    // EmptyView only fills the parameter.
    private static let both: [SettingsAttention.Reason] = [.restartNeeded, .companionUpdate]

    @MainActor @Test func theDuoSettingsBadgeCountsEveryReason() {
        #expect(DuoTabView<EmptyView>.badgeCount(for: .settings, chatsWaiting: 0, settingsReasons: Self.both) == 2)
        #expect(DuoTabView<EmptyView>.badgeCount(for: .settings, chatsWaiting: 0, settingsReasons: [.restartNeeded]) == 1)
        #expect(DuoTabView<EmptyView>.badgeCount(for: .settings, chatsWaiting: 0, settingsReasons: [.companionUpdate]) == 1)
        #expect(DuoTabView<EmptyView>.badgeCount(for: .settings, chatsWaiting: 0, settingsReasons: []) == 0)
    }

    @MainActor @Test func theDuoChatsBadgeCountsWaitingCardsOnly() {
        #expect(DuoTabView<EmptyView>.badgeCount(for: .chats, chatsWaiting: 3, settingsReasons: Self.both) == 3)
    }

    @MainActor @Test func anotherDuoTabHasNoBadge() {
        #expect(DuoTabView<EmptyView>.badgeCount(for: .bots, chatsWaiting: 3, settingsReasons: Self.both) == 0)
    }
    #endif
}
