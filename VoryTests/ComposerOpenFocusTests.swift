import Foundation
import Testing
@testable import Vory

/// Which newly-opened chats take the cursor on the phone and the iPad (#969): a chat with nothing in it opens
/// ready to type when a hardware keyboard is attached (the Mac's rule, #212); nothing else steals it, and with no
/// keyboard attached opening a chat never pops the on-screen keyboard.
@Suite struct ComposerOpenFocusTests {
    typealias R = ComposerFocusRule

    @Test func aNewChatWithAHardwareKeyboardAttachedOpensFocused() {
        #expect(R.opensFocused(emptyChat: true, isDraft: false, hardwareKeyboard: true))
    }

    @Test func withoutAHardwareKeyboardOpeningAChatChangesNothing() {
        for empty in [false, true] {
            #expect(!R.opensFocused(emptyChat: empty, isDraft: false, hardwareKeyboard: false))
        }
    }

    @Test func aChatWithMessagesKeepsTheRememberedPath() {
        for keyboard in [false, true] {
            #expect(!R.opensFocused(emptyChat: false, isDraft: false, hardwareKeyboard: keyboard))
        }
    }

    @Test func theNewMessageSheetDrivesItsOwnFocus() {
        for keyboard in [false, true] {
            #expect(!R.opensFocused(emptyChat: true, isDraft: true, hardwareKeyboard: keyboard))
        }
    }
}
