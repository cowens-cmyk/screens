import Foundation
import Testing
@testable import PresenterCore

@Suite struct ChordOnlyLineTests {

    @Test func typedChordsKeepTheirOrder() {
        #expect(ChordOnlyLine.symbols(from: " 1  4 | 6m7, 5sus ") == ["1", "4", "6m7", "5sus"])
        #expect(ChordOnlyLine.text(of: [ChordPlacement(line: 0, column: 0, symbol: "1"),
                                        ChordPlacement(line: 0, column: 0, symbol: "4")]) == "1 4")
    }

    @Test func aLineWithNoWordsIsWordless() {
        #expect(ChordOnlyLine.isWordless(""))
        #expect(ChordOnlyLine.isWordless("  "))
        #expect(!ChordOnlyLine.isWordless("Holy"))
    }

    /// An Interlude slide with nothing on it gets a Lyrics box holding the
    /// chords, in playing order, all at the line's start.
    @Test func aSlideWithNothingOnItTakesChords() {
        let slide = Slide(id: "s", name: "Interlude", objects: [])
        let out = ChordOnlyLine.setting(["1", "4", "6m", "5"], line: 0, in: slide) { "box" }
        let object = try! #require(out.objects.first)
        #expect(object.id == "box")
        #expect(object.objectKind == .text)
        #expect(object.text == "")
        #expect(object.chords?.map(\.symbol) == ["1", "4", "6m", "5"])
        #expect(object.chords?.allSatisfy { $0.line == 0 && $0.column == 0 } == true)
        // Nothing typed on an empty slide adds nothing.
        #expect(ChordOnlyLine.setting([], line: 0, in: slide) == slide)
    }

    @Test func otherLinesKeepTheirChords() {
        var slide = Slide(id: "s", name: "Outro", objects: [SlideObject(id: "t", objectKind: .text, name: "Lyrics", text: "\n")])
        slide.objects[0].chords = [ChordPlacement(line: 0, column: 0, symbol: "1"), ChordPlacement(line: 1, column: 0, symbol: "5")]
        let out = ChordOnlyLine.setting(["6m", "4"], line: 0, in: slide)
        #expect(out.objects[0].chords?.map { "\($0.line):\($0.symbol)" } == ["0:6m", "0:4", "1:5"])
        // Clearing a line takes only its chords off.
        let cleared = ChordOnlyLine.setting([], line: 0, in: out)
        #expect(cleared.objects[0].chords?.map(\.symbol) == ["5"])
    }

    /// A second line the slide doesn't have yet is added for the chords.
    @Test func aNewLineIsAdded() {
        let slide = Slide(id: "s", name: "Vamp", objects: [SlideObject(id: "t", objectKind: .text, name: "Lyrics", text: "")])
        let out = ChordOnlyLine.setting(["1"], line: 1, in: slide)
        #expect(out.objects[0].text == "\n")
        #expect(out.objects[0].chords?.first?.line == 1)
    }
}
