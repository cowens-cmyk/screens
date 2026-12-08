import Foundation
import Testing
@testable import PresenterCore

@Suite struct LyricPhrasingTests {
    private func words(_ slide: Slide) -> String {
        slide.objects.filter { $0.objectKind == .text }.map(\.text).joined(separator: "\n")
    }

    @Test func aLineThatStartsLowerCaseFinishesTheOneBefore() {
        let stanza = ["[1]Seas that are [5]shaken and [6m]stirred", "Can be [1]calmed and broken for", "[5]my [6m]regard"]
        #expect(LyricPhrasing.joined(stanza) == [
            "[1]Seas that are [5]shaken and [6m]stirred", "Can be [1]calmed and broken for [5]my [6m]regard"])
    }

    @Test func aLineEndingOnALeadingWordTakesTheNext() {
        #expect(LyricPhrasing.joined(["I want to be close close to", "Your [1]side", "So Heaven is real"])
                == ["I want to be close close to Your [1]side", "So Heaven is real"])
        #expect(LyricPhrasing.joined(["The waves and wind still know His", "name"]) == ["The waves and wind still know His name"])
    }

    @Test func wholeLinesStayAsWritten() {
        let stanza = ["Through it all through it all", "My eyes are on You", "Through it all through it all", "It is well"]
        #expect(LyricPhrasing.joined(stanza) == stanza)
        #expect(LyricPhrasing.joined(["You have always been", "You will always be", "Emmanuel"])
                == ["You have always been", "You will always be", "Emmanuel"])
    }

    @Test func aJoinNeverMakesAnOverlongLine() {
        let long = "Lift up your heads O you ancient gates and be lifted up to"
        #expect(LyricPhrasing.joined([long, "the King"]) == [long, "the King"])
    }

    @Test func aChartInLowerCaseIsntJoinedOnCase() {
        let lines = ["you split the sea", "so i could walk right through it", "my fears were drowned in perfect love"]
        #expect(!LyricPhrasing.capitalizes(lines))
        #expect(LyricPhrasing.joined(lines, capitalizes: false) == lines)
    }

    @Test func aLongLineIsCutBetweenPhrases() {
        let line = Array("Yours is the kingdom Yours is the glory")
        let cut = try! #require(LyricPhrasing.cut(in: line))
        #expect(String(line[..<cut]) == "Yours is the kingdom")
        let other = Array("And I will sing of the goodness of my God")
        let at = try! #require(LyricPhrasing.cut(in: other))
        let left = String(other[..<at])
        #expect(!["the", "of", "my"].contains(left.split(separator: " ").last.map(String.init) ?? ""))
    }

    @Test func aPrepositionEndingAPhraseIsLeft() {
        #expect(LyricPhrasing.joined(["Remember who you're singing to", "Take heart hold on"])
                == ["Remember who you're singing to", "Take heart hold on"])
        #expect(LyricPhrasing.joined(["You're the One I hold onto", "For the beauty of Your name"])
                == ["You're the One I hold onto", "For the beauty of Your name"])
        #expect(LyricPhrasing.joined(["Glory to", "The newborn King"]) == ["Glory to the newborn King"])
    }

    @Test func linesTheChartPairsStayPaired() {
        let stanza = ["Close to", "Your side", "The One who opened", "Up the ocean"]
        #expect(LyricPhrasing.slides(stanza, perSlide: 2) == [["Close to Your side"], ["The One who opened", "Up the ocean"]])
        let plain = ["Way maker miracle worker", "Promise keeper", "Light in the darkness my God", "That is who You are"]
        #expect(LyricPhrasing.slides(plain, perSlide: 2) == [Array(plain[0...1]), Array(plain[2...3])])
    }

    @Test func aSlideNeverEndsMidPhrase() {
        // Paired as written, the first slide would end "broken for" and the
        // next start "my regard".
        let stanza = ["Grander earth has quaked before", "Seas that are shaken and stirred", "Can be calmed and broken for",
                      "my regard", "The waves and wind"]
        let slides = LyricPhrasing.slides(stanza, perSlide: 2)
        #expect(slides.allSatisfy { $0.count <= 2 })
        #expect(!slides.contains { $0.last == "Can be calmed and broken for" })
        #expect(!slides.contains { $0.first == "my regard" })
        #expect(slides.count == 2)
    }

    @Test func aJoinedLineReadsAsOneSentence() {
        #expect(LyricPhrasing.joined(["Glory to", "The newborn King"]) == ["Glory to the newborn King"])
        // A name or "You" keeps its capital.
        #expect(LyricPhrasing.joined(["I lift my eyes to", "You"]) == ["I lift my eyes to You"])
    }

    @Test func aShortLineIsntLeftAlone() {
        // "Holy holy" finishes the line before it, so no slide starts with it.
        let stanza = ["We lift Your name up high above all names", "Holy holy", "Forever You will reign", "Over all"]
        let slides = LyricPhrasing.slides(stanza, perSlide: 2)
        #expect(slides.allSatisfy { $0.count <= 2 })
        #expect(!slides.contains { $0.first == "Holy holy" })
    }

    @Test func aShortLineFinishingWithToStaysWithItsLine() {
        let chorus = ["Holy there is no one like You", "There is none beside You", "Open up my eyes in wonder",
                      "And show me who You are", "And fill me with Your heart", "And lead me in Your love", "To those around me"]
        let slides = LyricPhrasing.slides(chorus, perSlide: 2)
        #expect(slides.last == ["And lead me in Your love", "To those around me"])
        // "With angelic host proclaim" starts a phrase; the chart's pairs stay.
        let hark = ["Joyful all ye nations rise", "Join the triumph of the skies", "With angelic host proclaim",
                    "Christ is born in Bethlehem"]
        #expect(LyricPhrasing.slides(hark, perSlide: 2) == [Array(hark[0...1]), Array(hark[2...3])])
    }

    @Test func eachRoundOfAStanzaStartsASlide() {
        let chorus = ["O Christ be magnified", "Let His praise arise", "Christ be magnified in me",
                      "O Christ be magnified", "From the altar of my life", "Christ be magnified in me"]
        #expect(LyricPhrasing.slides(chorus, perSlide: 2) == [Array(chorus[0...1]), [chorus[2]], Array(chorus[3...4]), [chorus[5]]])
        let worthy = ["Worthy is Your name Jesus", "You deserve the praise", "Worthy is Your name",
                      "Worthy is Your name Jesus", "You deserve the praise", "Worthy is Your name"]
        #expect(LyricPhrasing.slides(worthy, perSlide: 2) == [Array(worthy[0...1]), [worthy[2]], Array(worthy[3...4]), [worthy[5]]])
        // A round brought in by a short call ("We say") keeps its call.
        let alleluia = ["Alle Alle Alleluia", "You get all the praise", "We say", "Alle Alle Alleluia",
                        "You get all the praise", "Always"]
        #expect(LyricPhrasing.slides(alleluia, perSlide: 2).contains(["We say", "Alle Alle Alleluia"]))
        // A line sung twice isn't a round of its own.
        let bridge = ["I won't stop singing", "Of all He's done for me", "I won't stop singing", "Of all He's done for me"]
        #expect(LyricPhrasing.slides(bridge, perSlide: 2).count == 1)
    }

    @Test func invisibleCharactersDontReachTheSlide() {
        #expect(LyricCleanup.cleanLine("Is [5]this\u{200B} the [1]God") == "Is [5]this the [1]God")
        #expect(LyricCleanup.cleanLine("Way\u{00A0}maker\u{FEFF}") == "Way maker")
        #expect(LyricCleanup.cleanLine("twenty-two years") == "twenty-two years")
    }

    @Test func aNumberKeepsItsHyphenBesideAChord() {
        #expect(LyricCleanup.cleanLine("Leaves the ninety-[1]nine", chart: true) == "Leaves the ninety-[1]nine")
        #expect(LyricCleanup.cleanLine("moun-[C]tain", chart: true) == "moun[C]tain")
    }

    @Test func aSyllableHeldOverChordsIsOneWord() {
        let line = LyricCleanup.cleanLine("Glo [1]- [2m11]- [1/3]- [5sus4]ria", chart: true)
        #expect(line == "Glo[1][2m11][1/3][5sus4]ria")
    }

    @Test func aChartWithInvisibleCharactersIsBuiltAgain() {
        let plain = ShepherdClient.SongDetail(id: "s", title: "T", chordChart: "{comment: Verse}\n[1]This is the day")
        let pasted = ShepherdClient.SongDetail(id: "s", title: "T", chordChart: "{comment: Verse}\n[1]This\u{200B} is the day")
        #expect(ShepherdSongImport.chartHash(song: plain, arrangement: nil)
                != ShepherdSongImport.chartHash(song: pasted, arrangement: nil))
    }

    @Test func aBandDirectionAfterChordsIsntSung() {
        let chart = ShepherdChart.parse("""
        {comment: Chorus}
        [1]What a beautiful Name it is

        {comment: Ending}
        [4]  (let ring)
        """)
        #expect(chart.hasChordedNotes)
        let ending = try! #require(chart.sections.first { $0.name == "Ending" })
        #expect(!ending.hasLyrics)
        #expect(chart.chordRows(ending) == ["[4]"])
    }

    @Test func importedSlidesHoldWholePhrases() throws {
        let chartText = """
        {title: Test Song}
        {key: G}

        {comment: Verse}
        [1]Grander earth has [5]quaked [6m]before
        [1]Moved by the [5]sound of His [6m]voice
        [1]Seas that are [5]shaken and [6m]stirred
        Can be [1]calmed and broken for
        [5]my [6m]regard
        """
        let song = ShepherdClient.SongDetail(id: "s", title: "Test Song", chordChart: chartText)
        let made = try #require(ShepherdSongImport.presentation(song: song, arrangement: nil))
        let texts = made.slides.map(words).filter { !$0.isEmpty }
        #expect(texts == [
            "Grander earth has quaked before\nMoved by the sound of His voice",
            "Seas that are shaken and stirred\nCan be calmed and broken for my regard",
        ])
        // The chords stay over their words.
        let second = try #require(made.slides.first { words($0).hasPrefix("Seas") })
        let box = try #require(second.objects.first { $0.objectKind == .text })
        let line = "Can be calmed and broken for my regard"
        let regard = line.distance(from: line.startIndex, to: line.range(of: "regard")!.lowerBound)
        #expect(box.chords?.contains(ChordPlacement(line: 1, column: regard, symbol: "6m")) == true)
    }
}
