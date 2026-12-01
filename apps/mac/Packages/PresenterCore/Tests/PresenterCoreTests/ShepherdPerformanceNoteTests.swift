import Foundation
import Testing
@testable import PresenterCore

// Band directions written on lines of their own, as the church's charts
// carry them since Nov 30 ("(Piano and Pad, softly)"), stay off the slides.
struct ShepherdPerformanceNoteTests {

    let chart = """
    {comment: Intro}
    (Piano and Pad, softly)
    [1]  [5/7]  [4sus2]

    {comment: Verse 1}
    (All in, softly, Tom groove)
    [1]You have [5/7]been the [2m7]friend
    Who [4(2)]never [1]left
    (4 bars)

    {comment: Chorus}
    Holy
    (Holy)
    """

    @Test func directionsAreNotLyrics() {
        let parsed = ShepherdChart.parse(chart)
        #expect(parsed.hasPerformanceNotes)
        let words = parsed.sections.flatMap { parsed.cleanedStanzas($0).joined() }.joined(separator: " ")
        #expect(!words.contains("Piano"))
        #expect(!words.contains("groove"))
        #expect(!words.contains("bars"))
        #expect(words.contains("You have"))
    }

    @Test func anIntroOfDirectionAndChordsIsChordOnly() {
        let parsed = ShepherdChart.parse(chart)
        let intro = parsed.sections[0]
        #expect(intro.name == "Intro")
        #expect(!intro.hasLyrics)
        #expect(parsed.chordRows(intro) == ["[1][5/7][4sus2]"])
    }

    @Test func anEchoOfTheLineSungIsKept() {
        let parsed = ShepherdChart.parse(chart)
        let chorus = parsed.cleanedStanzas(parsed.sections[2]).joined()
        #expect(chorus.count == 2)
        #expect(ShepherdChart.isPerformanceNote("(Holy)", after: "Holy") == false)
        #expect(ShepherdChart.isPerformanceNote("(Build at last bar)", after: "That I [4]call on it"))
        #expect(ShepherdChart.isPerformanceNote("Holy (Holy)", after: nil) == false)
        #expect(ShepherdChart.isPerformanceNote("([1] [4])", after: nil) == false)
    }

    @Test func aChartWithoutDirectionsKeepsItsHash() {
        let plain = ShepherdChart.parse("{comment: Verse}\n[1]Amazing grace")
        #expect(!plain.hasPerformanceNotes)
    }
}
