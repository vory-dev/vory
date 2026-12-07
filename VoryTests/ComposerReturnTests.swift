import Foundation
import Testing
@testable import Vory

/// What Return does in the composer (#816). The on-screen keyboard keeps its old rules — a line,
/// or a send when the Return key setting says so, and the chooser's item before both. The hardware
/// keyboard has its own, whichever the setting is: Return sends, or steers the turn in progress;
/// Shift-Return queues behind it; Option-Return adds the line; ⌘-Return sends. A bare hardware
/// Return with the chooser open takes the item before any of that.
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

    /// The hardware keyboard, whichever the setting and whichever the turn's state: Shift queues,
    /// Option is the line, ⌘ sends; a bare Return sends while idle and steers while a turn runs.
    @Test func theHardwareKeysOf816() {
        for returnSends in [false, true] {
            // Idle: Return sends; Shift queues (waiting behind a turn that is not there yet is
            // today's send path either way); Option adds the line; ⌘ sends.
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .send)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .queue)
            #expect(R.action(hardware: true, shift: false, option: true, command: false, pickerOpen: false, running: false, returnSends: returnSends) == .newline)
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: false, running: false, returnSends: returnSends) == .send)
            // A turn running: Return steers into it, Shift still queues behind it, ⌘ sends anyway.
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: false, running: true, returnSends: returnSends) == .steer)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: false, running: true, returnSends: returnSends) == .queue)
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: false, running: true, returnSends: returnSends) == .send)
            // Option's line outlasts every other modifier.
            for (shift, command) in [(true, false), (false, true), (true, true)] {
                #expect(R.action(hardware: true, shift: shift, option: true, command: command, pickerOpen: true, running: true, returnSends: returnSends) == .newline)
            }
        }
    }

    /// A bare Return takes the chooser's item first; every modifier skips the chooser, as before —
    /// on either keyboard.
    @Test func theOpenChooserIsTakenByABareReturnOnly() {
        for running in [false, true] {
            #expect(R.action(hardware: true, shift: false, option: false, command: false, pickerOpen: true, running: running, returnSends: false) == .pick)
            #expect(R.action(hardware: true, shift: true, option: false, command: false, pickerOpen: true, running: running, returnSends: false) == .queue)
            #expect(R.action(hardware: true, shift: false, option: false, command: true, pickerOpen: true, running: running, returnSends: false) == .send)
            for returnSends in [false, true] {
                #expect(R.action(hardware: false, shift: false, option: false, command: false, pickerOpen: true, running: running, returnSends: returnSends) == .pick)
                #expect(R.action(hardware: false, shift: true, option: false, command: false, pickerOpen: true, running: running, returnSends: returnSends) == .newline)
            }
        }
    }
}

/// Hardware Up/Down move the caret one line, in the same column (#816): the target sits a line
/// beyond the caret's rect at the caret's own x; the field reads it back as the nearest text
/// position, which clamps to the first and last lines on its own.
@Suite struct ComposerCaretRuleTests {
    @Test func oneLineBeyondAtTheCaretsColumn() {
        let caret = CGRect(x: 40, y: 100, width: 2, height: 20)
        #expect(ComposerCaretRule.target(caret: caret, lineHeight: 20, up: true) == CGPoint(x: 41, y: 90))
        #expect(ComposerCaretRule.target(caret: caret, lineHeight: 20, up: false) == CGPoint(x: 41, y: 130))
    }

    /// A taller caret (a bigger type size) moves by its own height: the target is one line
    /// beyond it, wherever the lines fall.
    @Test func aTallerLineMovesTheSameDistance() {
        let caret = CGRect(x: 0, y: 0, width: 1, height: 34)
        #expect(ComposerCaretRule.target(caret: caret, lineHeight: 34, up: false) == CGPoint(x: 0.5, y: 51))
    }
}
