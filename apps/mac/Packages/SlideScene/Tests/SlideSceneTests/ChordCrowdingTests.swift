import Foundation
import Testing
@testable import PresenterCore
@testable import SlideScene

@Suite struct ChordCrowdingTests {
    private func column(_ text: String, of word: String) -> Int {
        text.distance(from: text.startIndex, to: text.range(of: word)!.lowerBound)
    }

    /// "And wonders wonders [5sus4]of [5]His love": the wide 5sus4 pushed the
    /// 5 onto "love". "His" now moves right with its chord.
    @Test func aWordMovesWithAChordPushedOntoTheNextWord() {
        let text = "And wonders wonders of His love"
        let chords = [
            ChordPlacement(line: 0, column: column(text, of: "wonders"), symbol: "1/3"),
            ChordPlacement(line: 0, column: 12, symbol: "4(2)"),
            ChordPlacement(line: 0, column: column(text, of: "of"), symbol: "5sus4"),
            ChordPlacement(line: 0, column: column(text, of: "His"), symbol: "5"),
        ]
        let padded = ChordStackPadding.padded(text, chords: chords, fontName: nil, fontSize: 100)
        #expect(padded.text.replacingOccurrences(of: " +", with: " ", options: .regularExpression) == text)
        #expect(padded.text.contains("of  "))
        let five = padded.chords.first { $0.symbol == "5" }!
        #expect(Array(padded.text)[five.column] == "H")
        let sus = padded.chords.first { $0.symbol == "5sus4" }!
        #expect(Array(padded.text)[sus.column] == "o")
    }

    /// "Word of the [5(7sus4)]Fath[6m7]er": inside a word the gap is a
    /// hyphen, so the word reads as two sung syllables.
    @Test func aWordIsHyphenatedForAChordPushedPastItsSyllable() {
        let text = "Word of the Father"
        let chords = [
            ChordPlacement(line: 0, column: 12, symbol: "5(7sus4)"),
            ChordPlacement(line: 0, column: 16, symbol: "6m7"),
        ]
        let padded = ChordStackPadding.padded(text, chords: chords, fontName: nil, fontSize: 100)
        #expect(padded.text.hasPrefix("Word of the Fath- "))
        #expect(padded.text.hasSuffix(" er"))
        let six = padded.chords.first { $0.symbol == "6m7" }!
        #expect(Array(padded.text)[six.column] == "e")
    }

    /// Chords with room between them leave the words alone.
    @Test func chordsWithRoomLeaveTheWordsAlone() {
        let text = "Amazing grace how sweet the sound"
        let chords = [
            ChordPlacement(line: 0, column: 0, symbol: "1"),
            ChordPlacement(line: 0, column: column(text, of: "grace"), symbol: "4"),
            ChordPlacement(line: 0, column: column(text, of: "sound"), symbol: "5"),
        ]
        let padded = ChordStackPadding.padded(text, chords: chords, fontName: nil, fontSize: 100)
        #expect(padded.text == text)
        #expect(padded.chords == chords)
    }

    /// A chord after the last word has nothing under it to move.
    @Test func aChordAfterTheLastWordMovesNothing() {
        let text = "Holy forever"
        let chords = [
            ChordPlacement(line: 0, column: 11, symbol: "5sus4"),
            ChordPlacement(line: 0, column: 12, symbol: "5"),
        ]
        let padded = ChordStackPadding.padded(text, chords: chords, fontName: nil, fontSize: 100)
        #expect(padded.text == text)
    }
}
