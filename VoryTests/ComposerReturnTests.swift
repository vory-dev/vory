import Foundation
import Testing
@testable import Vory

/// What Return does in the composer (#816). The on-screen keyboard keeps its old rules: a line,
/// or a send when the Return key setting says so, and the chooser's item before both. The hardware
/// keyboard has its own, whichever the setting is: Return sends, or steers the turn in progress;
/// Option-Return queues behind it, or sends with none running; Shift-Return adds the line; Cmd-Return sends. A bare
/// hardware Return with the chooser open takes the item before any of that.
@Suite struct ComposerReturnTests {
    typealias R = ComposerReturnRule

    /// The on-screen keyboard, unchanged: a line, or a send when the setting says so; Shift and
    /// Option add a line either way; a running turn is none of its business (no steer).
    @Test func theOnScreenKeyboardKeepsItsRules() {
        for returnSends in [false, true] {
            for running in [false, true] {
                #expect(R.action(hardware: false, shift: false, option: false, command: false, pickerOpen: false, running: running, returnSends: returnSends)
                        == (returnSends ? .send : .newline), "returnSends \(returnSends) running \(running)")
                #expect(R.action(hardware: false, shift: true, option: false, command: false, pickerOpen: false, running: running, returnSends: returnSends) == .newline)
                #expect(R.action(hardware: false, shift: false, option: true, command: false, pickerOpen: false, running: running, returnSends: returnSends) == .newline)
            }
        }
    }

    /// The hardware keyboard, whichever the setting and whichever the turn's state: Option queues
    /// (or sends while idle), Shift is the line, Cmd sends; a bare Return sends while idle and steers while a turn runs.
    @Test func theHardwareKeysOf816() {
        for returnSends in [false, true] {
            // Idle: Return sends; Option has no turn to wait behind, so its words send too; Shift adds the
            // line; Cmd sends.
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .send)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .newline)
            #expect(R.action(hardware: true, shift: false, option: true, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .send)
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: false, running: false, returnSends: returnSends) == .send)
            // A turn running: Return steers into it, Option queues behind it, Shift still adds the line, Cmd sends anyway.
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: false, running: true, returnSends: returnSends) == .steer)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: false, running: true, returnSends: returnSends) == .newline)
            #expect(R.action(hardware: true, shift: false, option: true, command: false, pickerOpen: false, running: true, returnSends: returnSends) == .queue)
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: false, running: true, returnSends: returnSends) == .send)
            // Option comes before every other modifier, and before the chooser: queued with a turn running, sent with none.
            for (shift, command) in [(true, false), (false, true), (true, true)] {
                for running in [false, true] {
                    #expect(R.action(hardware: true, shift: shift, option: true, command: command, pickerOpen: true, running: running, returnSends: returnSends) == (running ? .queue : .send))
                }
            }
        }
    }

    /// A bare Return takes the chooser's item first; every modifier skips the chooser, as before,
    /// on either keyboard.
    @Test func theOpenChooserIsTakenByABareReturnOnly() {
        for running in [false, true] {
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: true, running: running, returnSends: false) == .pick)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: true, running: running, returnSends: false) == .newline)
            #expect(R.action(hardware: true, shift: false, option: true, command: false, pickerOpen: true, running: running, returnSends: false) == (running ? .queue : .send))
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: true, running: running, returnSends: false) == .send)
            for returnSends in [false, true] {
                #expect(R.action(hardware: false, shift: false, option: false, command: false, pickerOpen: true, running: running, returnSends: returnSends) == .pick)
                #expect(R.action(hardware: false, shift: true, option: false, command: false, pickerOpen: true, running: running, returnSends: returnSends) == .newline)
            }
        }
    }

    /// Every modifier and every pair and the three together on a hardware Return, with no turn running and with one, the
    /// chooser closed and open, whichever the setting. Only the bare Return asks the chooser.
    @Test func everyModifierOnAHardwareReturn() {
        let table: [(shift: Bool, option: Bool, command: Bool, idle: R.Action, running: R.Action)] = [
            (false, false, false, .send, .steer),
            (true, false, false, .newline, .newline),
            (false, true, false, .send, .queue),
            (false, false, true, .send, .send),
            (true, true, false, .send, .queue),
            (true, false, true, .newline, .newline),
            (false, true, true, .send, .queue),
            (true, true, true, .send, .queue),
        ]
        for returnSends in [false, true] {
            for pickerOpen in [false, true] {
                for running in [false, true] {
                    for t in table {
                        let bare = !t.shift && !t.option && !t.command
                        let wanted = bare && pickerOpen ? .pick : running ? t.running : t.idle
                        #expect(R.action(hardware: true, shift: t.shift, option: t.option, command: t.command, pickerOpen: pickerOpen,
                                         running: running, returnSends: returnSends) == wanted,
                                "shift \(t.shift) option \(t.option) command \(t.command) picker \(pickerOpen) running \(running) returnSends \(returnSends)")
                    }
                }
            }
        }
    }
}

/// When a hardware Return steers the running turn (#816): plain words in the chat's own
/// composer only. Everything the send path owns goes by it, and so does everything while idle.
@Suite struct ComposerSteerRuleTests {
    private func steers(running: Bool = true, newMessage: Bool = false, text: String = "keep it short", quote: String = "",
                        staged: Bool = false, editing: Bool = false) -> Bool {
        ComposerSteerRule.canSteer(running: running, newMessage: newMessage, text: text, quote: quote, staged: staged, editing: editing)
    }

    @Test func plainWordsWhileATurnRunsSteer() {
        #expect(steers())
        #expect(steers(text: "a / in the middle is still words"))
    }

    @Test func nothingSteersWhileIdle() {
        #expect(!steers(running: false))
    }

    /// A slash command is run (or sent) by the send path, never steered in as words, even with
    /// blanks before it.
    @Test func aSlashCommandIsNeverSteered() {
        #expect(!steers(text: "/model"))
        #expect(!steers(text: "  /stop"))
    }

    /// The New Message sheet's words start a chat of their own.
    @Test func theNewMessageSheetNeverSteers() {
        #expect(!steers(newMessage: true))
    }

    /// A quote, a staged file or an edit being redone belongs to the send path (a steer would drop it).
    @Test func whatTheSendPathOwnsIsNeverSteered() {
        #expect(!steers(quote: "an earlier answer"))
        #expect(!steers(staged: true))
        #expect(!steers(editing: true))
    }
}
