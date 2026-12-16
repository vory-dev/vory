import Testing
@testable import Vory

/// A settings row's number: what the field shows for one, what it takes as one, and what it holds from typing to the save's
/// answer.
@MainActor
struct NumberFieldTests {
    /// A field that shows `saved`, with `text` typed over it.
    private func typed(_ text: String, over saved: Double) -> NumberField.Entry {
        var entry = NumberField.Entry()
        entry.show(saved, typing: false)
        entry.text = text
        return entry
    }

    @Test func aNumberIsShownAsItWouldBeTyped() {
        #expect(NumberField.shown(300) == "300")
        #expect(NumberField.shown(-1) == "-1")
        #expect(NumberField.shown(0.75) == "0.75")
        for decimal in [".", ","] {
            for value in [0, 300, -1, 0.75, 1e15, 2.5e20] { #expect(NumberField.number(NumberField.shown(value), decimal: decimal) == value) }
        }
    }

    @Test func onlyANumberIsTaken() {
        #expect(NumberField.number(" 120 ", decimal: ".") == 120)
        #expect(NumberField.number("-0.5", decimal: ".") == -0.5)
        for typed in ["", " ", "ten", "12 0", "nan", "inf", "-infinity", "1,000", "0,75"] { #expect(NumberField.number(typed, decimal: ".") == nil, "\(typed)") }
    }

    @Test func aCommaIsTheDecimalPointWhereTheRegionWritesItSo() {
        #expect(NumberField.number("0,75", decimal: ",") == 0.75)
        #expect(NumberField.number("0.75", decimal: ",") == 0.75)
        #expect(NumberField.number("1,000", decimal: ",") == 1)
        for typed in ["1.000,5", "1,000,000", ","] { #expect(NumberField.number(typed, decimal: ",") == nil, "\(typed)") }
    }

    @Test func aNumberThatComesInWaitsForTheTyping() {
        var entry = typed("12", over: 4242)
        entry.show(5151, typing: true)
        #expect(entry.text == "12")
        entry.show(5151, typing: false)
        #expect(entry.text == "5151")
    }

    @Test func aSentNumberStaysUntilItsAnswer() {
        var entry = typed(" 120 ", over: 4242)
        #expect(entry.submit(over: 4242) == 120)
        #expect(entry.text == "120")
        // The field loses the keyboard, and Return comes again.
        entry.show(4242, typing: false)
        #expect(entry.text == "120")
        #expect(entry.submit(over: 4242) == nil)
        #expect(entry.text == "120")
        entry.answered(with: 120)
        #expect(entry.text == "120")
        entry.show(5151, typing: false)
        #expect(entry.text == "5151")
    }

    @Test func aRefusedNumberGoesAndCanBeSentAgain() {
        var entry = typed("120", over: 4242)
        #expect(entry.submit(over: 4242) == 120)
        entry.answered(with: 4242)
        #expect(entry.text == "4242")
        entry.text = "120"
        #expect(entry.submit(over: 4242) == 120)
    }

    @Test func whatIsNoNewNumberShowsTheSavedOne() {
        for text in ["", "ten", " 4242 ", "4242.0", "4242"] {
            var entry = typed(text, over: 4242)
            #expect(entry.submit(over: 4242) == nil, "\(text)")
            #expect(entry.text == "4242", "\(text)")
        }
    }
}
