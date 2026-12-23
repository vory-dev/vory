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
    // Apple's tab bar is iOS-only here; VoryMacTests builds this file too.
    // Its badge on Settings counts the same reasons.
    private static let both: [SettingsAttention.Reason] = [.restartNeeded, .companionUpdate]

    @Test func theSettingsBadgeCountsEveryReason() {
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 0, settingsReasons: Self.both) == 2)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 0, settingsReasons: [.restartNeeded]) == 1)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 0, settingsReasons: [.companionUpdate]) == 1)
        #expect(AppModel.AppTab.settings.badgeCount(chatsWaiting: 0, settingsReasons: []) == 0)
    }

    @Test func theChatsBadgeCountsWaitingCardsOnly() {
        #expect(AppModel.AppTab.chats.badgeCount(chatsWaiting: 3, settingsReasons: Self.both) == 3)
    }

    @Test func anotherTabHasNoBadge() {
        #expect(AppModel.AppTab.bots.badgeCount(chatsWaiting: 3, settingsReasons: Self.both) == 0)
    }
    #endif
}
