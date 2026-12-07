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
}
